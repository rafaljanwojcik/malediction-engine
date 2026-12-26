require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge") -- Spells._deploy_unit delegates to Bridge._map_card_stats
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
require("bidding") -- S51 CA-36: Seize routes through Bidding.set_initiative

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

---Play a reaction-only swift THE WAY A SEAT DOES: through its own timing
---window, answering the swift_reaction prompt that window raises.
---
---🔴 S32 STAGE D CLOSED THE PROACTIVE DOOR ON THESE CARDS. `Spells.can_play_spell`
---now refuses a reaction-only swift unless its own window is open, because a
---DRAGGED Curse of Lethargy resolved against `State.current_activation` -- the
---CASTER's own -- so 3 echo bought them -1 of their own AP. Every test in this
---file that reached a ward through `Spells.play_spell` was going through a door
---no seat has; left alone after the gate, the ones that assert an ABSENCE
---("no prevention", "cleaned at activation end") would have gone quietly green
---measuring nothing at all.
---
---`targets` rides in the answer envelope as the SCRIPTED SLICE -- the shape a
---bot, a replay driver or a spec supplies, and the one cast door 9 passes
---through untouched.
---@param player_key string the RESPONDER (the seat playing the reaction)
---@param card_name string
---@param targets? table the scripted target slice
---@param context? table trigger-context overrides; anything set here wins
---@return table|nil result {responded=bool, cancelled=bool}
local function react(player_key, card_name, targets, context)
    local def = Spells.DEFINITIONS[card_name]
    local window = def and def.timing and def.timing.window
    assert(window, "not a reaction swift: " .. tostring(card_name))
    local ctx = {}
    for k, v in pairs(context or {}) do
        ctx[k] = v
    end
    -- Enough context for check_timing_window to DERIVE `player_key` as the
    -- responder. The derivation is per window and it is not a free choice: the
    -- damage windows read `State.units[ctx.target_id].owner`, `spell_play` reads
    -- the opponent of `ctx.player_key`.
    if ctx.target_id == nil and targets and type(targets[1]) == "string" and State.units[targets[1]] then
        ctx.target_id = targets[1]
    end
    if window == "spell_play" and ctx.player_key == nil then
        ctx.player_key = (player_key == "player1") and "player2" or "player1"
    end
    if ctx.amount == nil then
        ctx.amount = 1
    end
    if ctx.source == nil then
        ctx.source = "attack"
    end
    -- 🔴 ANSWERED WITH State.resolve_decision, NOT WITH AN AUTO-RESOLVER, and
    -- the difference is measurable rather than stylistic. `set_pending_decision`
    -- short-circuits into `State._decision_auto_resolver` and RETURNS before
    -- `State._on_pending_decision` is ever called -- so installing one here
    -- would silently blind every census() and every simulated render fault in
    -- this file for the whole call, and those tests would go green having
    -- observed nothing.
    local got = nil
    SpellsSwift.check_timing_window(window, ctx, function(result)
        got = result
    end)
    -- 🔴 ASSERT THE OFFER, DO NOT MERELY ANSWER IT IF IT HAPPENED. Found by the
    -- S32 review: silently doing nothing when the window did not offer the card
    -- makes every ABSENCE-asserting test in this file vacuous ("cleaned at
    -- activation end", "no effect with 0 spells in discard" -- both of which pass
    -- just as well against a cast that never occurred). Stage D moved these sites
    -- onto a path that can no-op for four NEW reasons the old `Spells.play_spell`
    -- could not: the responder derivation landing on the wrong seat, the
    -- availability scan, `SpellsSwift.is_reaction_live`, and the per-seat
    -- `swift_prompts` toggle. The sibling conversion in legacies_spec asserts
    -- this; so does this one now.
    --
    -- ⚠️ IT IS A FENCE, AND IT EXEMPTS NOTHING TODAY -- said plainly rather than
    -- implied. Mutation testing: replacing this assertion with a silent early
    -- return leaves the whole suite green, because every card these tests react
    -- with IS currently offered. Its value is entirely in the future, which is
    -- exactly when a silent no-op would be cheapest to miss.
    assert.is_table(State.pending_decision, "the window never offered " .. card_name)
    assert.are.equal("swift_reaction", State.pending_decision.type)
    State.resolve_decision({ card_name = card_name, targets = targets })
    return got
end

describe("SpellsSwift", function()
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
    end)

    -- Helper: create a unit, register skills, return unit_id
    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    -- Helper: set up activation for a unit
    local function activate_unit(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    -- Helper: give player a card in hand and enough echo
    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 10
    end

    -- =========================================================
    -- Ward of Valcaris
    -- =========================================================

    describe("Ward of Valcaris", function()
        it("prevents up to 5 damage from a single source", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Ward of Valcaris", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            react("player1", "Ward of Valcaris", { ally })

            -- 3 damage — fully prevented
            Combat.apply_damage(ally, 3)
            assert.equals(10, State.units[ally].health)
        end)

        it("prevents partial damage when exceeding cap", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Ward of Valcaris", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            react("player1", "Ward of Valcaris", { ally })

            -- 8 damage — 5 prevented, 3 passes through
            Combat.apply_damage(ally, 8)
            assert.equals(7, State.units[ally].health)
        end)

        it("is one-shot: only prevents first damage source", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Ward of Valcaris", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 20 })

            react("player1", "Ward of Valcaris", { ally })

            -- First damage — prevented
            Combat.apply_damage(ally, 3)
            assert.equals(20, State.units[ally].health)

            -- Second damage — not prevented (ward is consumed)
            Combat.apply_damage(ally, 3)
            assert.equals(17, State.units[ally].health)
        end)

        it("can be played during opponent's activation", function()
            local enemy = make_unit({ unit_id = "e1", owner = "player2" })
            activate_unit(enemy)
            give_spell("player1", "Ward of Valcaris", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            local result = react("player1", "Ward of Valcaris", { ally })
            assert.is_true(result.responded, "a reaction does not care whose activation it interrupts")
            assert.are.equal(7, State.players.player1.echo, "and it really was cast")
        end)

        it("costs 3 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Ward of Valcaris", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            react("player1", "Ward of Valcaris", { ally })
            assert.equals(7, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- Shield of Andravos
    -- =========================================================

    describe("Shield of Andravos", function()
        it("prevents up to 10 damage", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Shield of Andravos", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 15 })

            react("player1", "Shield of Andravos", { ally })

            Combat.apply_damage(ally, 8)
            assert.equals(15, State.units[ally].health) -- fully prevented

            -- One-shot: second hit goes through
            Combat.apply_damage(ally, 5)
            assert.equals(10, State.units[ally].health)
        end)

        it("costs 4 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Shield of Andravos", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            react("player1", "Shield of Andravos", { ally })
            assert.equals(6, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- Diehard
    -- =========================================================

    describe("Diehard", function()
        it("prevents health from going below 1", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Diehard", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 5 })

            react("player1", "Diehard", { ally })

            -- 10 damage — would kill, but capped
            Combat.apply_damage(ally, 10)
            assert.equals(1, State.units[ally].health)
        end)

        it("persists for multiple damage sources in same activation", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Diehard", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            react("player1", "Diehard", { ally })

            Combat.apply_damage(ally, 7) -- health = 3
            assert.equals(3, State.units[ally].health)

            Combat.apply_damage(ally, 5) -- would go to -2, capped to 1
            assert.equals(1, State.units[ally].health)

            Combat.apply_damage(ally, 100) -- still can't go below 1
            assert.equals(1, State.units[ally].health)
        end)

        it("cleaned at activation end", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Diehard", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 5 })

            react("player1", "Diehard", { ally })
            Actions.end_activation()

            -- After activation ends, Diehard is gone — normal damage
            Combat.apply_damage(ally, 10)
            assert.equals(0, State.units[ally].health)
        end)

        it("interacts correctly with Resistance (prevention first, then floor)", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Diehard", 10)
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                health = 3,
                skills = { { name = "Resistance", level = 2 } },
            })

            react("player1", "Diehard", { ally })

            -- 10 damage: 10 - 2 (Resist) = 8, but Diehard caps at health-1 = 2
            Combat.apply_damage(ally, 10)
            assert.equals(1, State.units[ally].health)
        end)
    end)

    -- =========================================================
    -- Endless Rage
    -- =========================================================

    describe("Endless Rage", function()
        -- Phase A2: standee rotation is dead weight — HudCompat.set_activated
        -- is the only exhaust signal now. Prove the getRotation/setRotation
        -- un-rotate pair is genuinely gone (not just unused) by handing the
        -- resolver a standee mock with NO getRotation method at all: if the
        -- resolver still calls it, this throws.
        it("does not require getRotation on the standee", function()
            local activated_calls = {}
            local orig = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid ~= "guid_er_no_rot" then
                    return orig(guid)
                end
                return {
                    getGUID = function()
                        return guid
                    end,
                    call = function(fn_name, params)
                        table.insert(activated_calls, { fn_name, params })
                    end,
                }
            end

            -- ⚠️ THE ENEMY ACTIVATES, not the caster. Endless Rage's window is
            -- `action_phase_any`, whose responder is derived as the opponent of
            -- the currently-activating unit's owner -- so player1 can only
            -- answer it while player2 is activating. Activating player1's own
            -- unit here would derive player2 as the responder and the card
            -- would never be offered.
            local enemy = make_unit({ unit_id = "e1", owner = "player2" })
            activate_unit(enemy)
            give_spell("player1", "Endless Rage", 10)
            local ally = make_unit({
                unit_id = "ally",
                guid = "guid_er_no_rot",
                owner = "player1",
                exhausted = true,
            })

            -- S79 F1 (R28-h): Endless Rage is PROACTIVE now -- cast it
            -- straight, during the enemy's activation.
            Spells.play_spell("player1", "Endless Rage", { ally })
            _G.getObjectFromGUID = orig

            assert.is_false(State.units[ally].exhausted)
            assert.is_true(#activated_calls > 0, "HudCompat.set_activated must still fire")
        end)
    end)

    -- =========================================================
    -- Brutal Outburst
    -- =========================================================

    describe("Brutal Outburst", function()
        it("deals 2 damage and grants +3 ACC", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Brutal Outburst", 10)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                stats = { acc = 2, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })

            Spells.play_spell("player1", "Brutal Outburst", { target })

            -- 2 damage dealt
            assert.equals(8, State.units[target].health)

            -- +3 ACC buff active
            local payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = target,
                stat_name = "acc",
                value = 2,
            })
            assert.equals(5, payload.value) -- 2 + 3
        end)

        it("ACC buff cleaned at activation end", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Brutal Outburst", 10)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                stats = { acc = 2, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })

            Spells.play_spell("player1", "Brutal Outburst", { target })
            Actions.end_activation()

            local payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = target,
                stat_name = "acc",
                value = 2,
            })
            assert.equals(2, payload.value) -- back to base
        end)

        it("costs 2 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Brutal Outburst", 10)
            local target = make_unit({ unit_id = "t1", owner = "player2", health = 10 })

            Spells.play_spell("player1", "Brutal Outburst", { target })
            assert.equals(8, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- Somber Surrender
    -- =========================================================

    describe("Somber Surrender", function()
        it("deals damage to ally A and heals ally B for same amount", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Somber Surrender", 10)
            local source = make_unit({
                unit_id = "src",
                owner = "player1",
                health = 10,
                max_health = 10,
            })
            local beneficiary = make_unit({
                unit_id = "ben",
                owner = "player1",
                health = 3,
                max_health = 10,
            })

            -- targets = {source_id, beneficiary_id, amount}
            Spells.play_spell("player1", "Somber Surrender", { source, beneficiary, "5" })

            assert.equals(5, State.units[source].health) -- 10 - 5
            assert.equals(8, State.units[beneficiary].health) -- 3 + 5
        end)

        it("caps damage at source's current health", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Somber Surrender", 10)
            local source = make_unit({
                unit_id = "src",
                owner = "player1",
                health = 3,
                max_health = 10,
            })
            local beneficiary = make_unit({
                unit_id = "ben",
                owner = "player1",
                health = 2,
                max_health = 10,
            })

            -- Try to transfer 10, but source only has 3 health
            Spells.play_spell("player1", "Somber Surrender", { source, beneficiary, "10" })

            -- S34 fix round [0]: a transfer capped at the source's FULL
            -- health is lethal, and a lethal sacrifice now defeats the source
            -- properly (removed from State.units) instead of leaving it at 0
            -- health, activatable and targetable. The cap itself is what the
            -- beneficiary's +3 (not +10) pins.
            assert.is_nil(State.units[source]) -- capped at 3 -- all it had
            assert.equals(5, State.units[beneficiary].health) -- 2 + 3
        end)

        it("costs 3 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Somber Surrender", 10)
            local source = make_unit({ unit_id = "src", owner = "player1", health = 10 })
            local beneficiary = make_unit({
                unit_id = "ben",
                owner = "player1",
                health = 3,
                max_health = 10,
            })

            Spells.play_spell("player1", "Somber Surrender", { source, beneficiary, "5" })
            assert.equals(7, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- Death Undone
    -- =========================================================

    describe("Death Undone", function()
        it("returns a defeated ally from discard to hand", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Death Undone", 10)

            -- Simulate ally was defeated this activation
            State.current_activation.defeated_allies = {
                { unit_id = "fallen1", card_name = "Dead-at-Arms", owner = "player1" },
            }
            -- Card should be in discard
            table.insert(State.players.player1.discard, "Dead-at-Arms")

            Spells.play_spell("player1", "Death Undone", { "Dead-at-Arms" })

            -- Dead-at-Arms moved from discard to hand
            -- Discard now contains only "Death Undone" (the spell card itself)
            assert.equals(1, #State.players.player1.discard)
            assert.equals("Death Undone", State.players.player1.discard[1])
            -- Dead-at-Arms should be in hand
            local found_in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Dead-at-Arms" then
                    found_in_hand = true
                    break
                end
            end
            assert.is_true(found_in_hand)
        end)

        it("does nothing if ally was not defeated this activation", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Death Undone", 10)

            -- No defeated allies this activation
            table.insert(State.players.player1.discard, "Dead-at-Arms")

            Spells.play_spell("player1", "Death Undone", { "Dead-at-Arms" })

            -- Dead-at-Arms still in discard (unchanged count, plus Death Undone card added)
            local found_in_discard = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Dead-at-Arms" then
                    found_in_discard = true
                    break
                end
            end
            assert.is_true(found_in_discard)
        end)

        it("costs 2 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Death Undone", 10)

            State.current_activation.defeated_allies = {
                { unit_id = "fallen1", card_name = "Dead-at-Arms", owner = "player1" },
            }
            table.insert(State.players.player1.discard, "Dead-at-Arms")

            Spells.play_spell("player1", "Death Undone", { "Dead-at-Arms" })
            assert.equals(8, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- Disembody
    -- =========================================================

    describe("Disembody", function()
        it("converts hit to graze with reduced damage and grants free move", function()
            -- Attacker hits target; target's owner plays Disembody reactively
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "6/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Disembody")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Disembody" }
                end
                return nil
            end

            -- Die 15 + ACC 5 = 20 ≥ DEF 10 → hit → pow_hit=6, pow_mod=0 → 6 damage normally
            -- With Disembody: converted to graze → pow_graze=2, pow_mod=0 → 2 damage
            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            assert.equals(18, State.units[target].health) -- 20 - 2 (graze damage)

            -- Free move should be granted
            local ga = Spells.has_granted_action(target, "move")
            assert.is_not_nil(ga)
            assert.is_true(ga.no_retaliation)
        end)

        it("does not fire on graze result", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 0, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 15, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Disembody")
            State.players.player2.echo = 10

            local prompted = false
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    prompted = true
                    return { card_name = "Disembody" }
                end
                return nil
            end

            -- Die 5 + ACC 0 = 5 < DEF 15 → graze (hit_scored window won't fire)
            Combat._die_override = 5
            Actions.perform_attack(uid, target, "melee", function() end)

            -- Should not have been prompted (hit_scored only fires on hit/crit_hit)
            assert.is_false(prompted)
        end)

        it("costs 2 echo", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Disembody")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Disembody" }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)
            assert.equals(8, State.players.player2.echo) -- 10 - 2
        end)
    end)

    -- =========================================================
    -- Swift spell does not set channel_played flag
    -- =========================================================

    describe("swift flag behavior", function()
        it("swift does not set channel_played", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Ward of Valcaris", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            react("player1", "Ward of Valcaris", { ally })
            assert.is_false(State.current_activation.channel_played)
            assert.is_true(State.current_activation.spell_played)
        end)

        it("swift can be played after a channel", function()
            -- ⚠️ THE PROBE IS A PROACTIVE SWIFT, and that is not a substitution
            -- of convenience. The rule under test is "one channel per
            -- activation does not bind swifts"; after S32 Stage D a
            -- REACTION-ONLY swift is refused for an entirely different reason
            -- (its window is not open), so using one here would have measured
            -- the new gate and called it the old rule. Brutal Outburst carries
            -- no `timing` at all, so it is proactive and the channel rule is
            -- the only thing that could stop it.
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            give_spell("player1", "Brutal Outburst", 10)
            give_spell("player1", "Ward of Valcaris", 10)
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                health = 3,
                max_health = 10,
            })

            -- Play channel first
            Spells.play_spell("player1", "Healing Light", { ally })
            assert.is_true(State.current_activation.channel_played)

            -- Swift should still be valid
            local check = Spells.can_play_spell("player1", "Brutal Outburst")
            assert.is_true(check.valid, tostring(check.reason))

            -- And the reaction-only swift beside it is refused for the WINDOW,
            -- not for the channel -- the two rules must stay distinguishable.
            local reaction = Spells.can_play_spell("player1", "Ward of Valcaris")
            assert.is_false(reaction.valid)
            assert.truthy(reaction.reason:find("reaction", 1, true), reaction.reason)
        end)
    end)

    -- =========================================================
    -- Phase 2F-1: Timing Framework
    -- =========================================================

    describe("check_timing_window", function()
        it("returns responded=false when no swifts in hand", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)

            local result = SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
            })
            assert.is_false(result.responded)
        end)

        it("returns responded=false when insufficient echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            -- Give opponent a counter-spell but not enough echo
            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 1 -- Runefold Ward costs 4

            local result = SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
            })
            assert.is_false(result.responded)
        end)

        it("returns responded=false when filter rejects all swifts", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            -- Neutralizing Ward only counters channels; this is a swift
            table.insert(State.players.player2.hand, "Neutralizing Ward")
            State.players.player2.echo = 10

            local result = SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Ward of Valcaris",
                card_type = "swift",
            })
            assert.is_false(result.responded)
        end)

        it("prompts decision when playable swift available", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10

            local prompted = false
            State._decision_auto_resolver = function(decision)
                prompted = true
                assert.equals("swift_reaction", decision.type)
                return nil -- pass
            end

            SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
            })
            assert.is_true(prompted)
        end)

        it("returns responded=false when player passes", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return nil -- pass
            end

            local result = SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
            })
            assert.is_false(result.responded)
        end)

        -- 2026-08-04 Phase C Task 4 fix round 1, finding 2: a caller that
        -- passes on_done runs this window as a genuine live (CPS) decision.
        -- Before this fix the swift_reaction set_pending_decision call had
        -- no on_refused -- a render failure (hook throw) cleared the slot
        -- and dropped the callback, so on_done never fired. Any caller
        -- raising this window from inside a continuation drain (e.g.
        -- Liastrum Transmuter's Spells.play_spell(..., on_done) call) would
        -- have its own done() stranded forever.
        it(
            "a refused swift_reaction window calls on_done with responded=false instead of stranding it "
                .. "(finding 2, fix round 1)",
            function()
                local uid = make_unit({ unit_id = "u1", owner = "player1" })
                activate_unit(uid)
                table.insert(State.players.player2.hand, "Runefold Ward")
                State.players.player2.echo = 10

                -- _decision_auto_resolver is a bare module-level global, not
                -- reset by before_each, and a preceding test in this file
                -- leaves one installed -- without clearing it here,
                -- set_pending_decision's auto-resolver branch answers this
                -- decision FIRST and _on_pending_decision (the hook this
                -- test means to exercise) is never even consulted.
                State._decision_auto_resolver = nil
                State._on_pending_decision = function(d)
                    if d.type == "swift_reaction" then
                        error("UI hook blew up rendering the swift_reaction prompt")
                    end
                end

                local delivered = nil
                SpellsSwift.check_timing_window("spell_play", {
                    player_key = "player1",
                    card_name = "Twin Flames",
                    card_type = "channel",
                }, function(result)
                    delivered = result
                end)

                assert.is_not_nil(delivered, "on_done must fire exactly once despite the refused prompt")
                assert.is_false(delivered.responded)
                assert.equals(10, State.players.player2.echo, "a refusal must not deduct echo")

                State._on_pending_decision = nil
            end
        )

        it("deducts echo and discards swift when played reactively", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Runefold Ward" }
            end

            SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
            })

            assert.equals(6, State.players.player2.echo) -- 10 - 4
            -- Card moved from hand to discard
            local in_hand = false
            for _, c in ipairs(State.players.player2.hand) do
                if c == "Runefold Ward" then
                    in_hand = true
                end
            end
            assert.is_false(in_hand)
            local in_discard = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "Runefold Ward" then
                    in_discard = true
                end
            end
            assert.is_true(in_discard)
        end)

        it("ResolutionStack.MAX_DEPTH blocks further nesting", function()
            -- Fill the stack to max
            for i = 1, ResolutionStack.MAX_DEPTH do
                ResolutionStack.push({ type = "test", source_id = tostring(i), context = {} })
            end

            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10

            local result = SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
            })
            assert.is_false(result.responded)
        end)

        it("survives a bare string answer in a spell_play window instead of throwing (S32)", function()
            -- 🔴 A CRASH REACHABLE BY A DRIVER, NOT BY A CLICK.
            -- `DECISION_BTN_CHOICES.swift_reaction` is `{ nil, "pass" }`, so
            -- the bare string "pass" is a LEGAL answer shape for this decision
            -- type even though onDecisionBtn2 special-cases the seat's Pass
            -- into a nil. `Spells.DEFINITIONS["pass"]` is nil, and the
            -- counter-spell / reversion branch of this callback dereferenced
            -- `chosen_def` bare while the branch three lines above it has
            -- always carried a guard.
            --
            -- MEASURED without the guard, on exactly this fixture:
            -- `attempt to index a nil value (local 'chosen_def')`, escaping the
            -- decision callback into State._last_decision_drain_error, with the
            -- caller's result nil rather than a window outcome. Reachable by
            -- Stage 3's bot, a replay driver, or any spec composing its own
            -- answers -- which is precisely the caller least able to notice.
            --
            -- ⚠️ THE ANSWER IS GIVEN ONCE, THEN nil, AND THAT IS NOT COSMETIC.
            -- The guard stops the throw but does NOT close the window: with no
            -- def to play, `_play_reactive_swift` finds nothing, reports
            -- `cancelled = false`, and the chain re-check RE-OPENS the same
            -- window. An auto-resolver that answers "pass" forever therefore
            -- recurses until state.lua's own cap stops it
            -- ("auto-resolve recursion cap (24) hit on swift_reaction") -- a
            -- bounded livelock rather than a crash, but still not a pass. That
            -- gap is a separate change and is recorded, not fixed here; this
            -- test pins only that the THROW is gone.
            --
            -- Neutralizing Ward, not Runefold Ward: its timing filter accepts a
            -- CHANNEL, which is what makes this a live `spell_play` window
            -- rather than a filtered-out one.
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            table.insert(State.players.player2.hand, "Neutralizing Ward")
            State.players.player2.echo = 10

            local answers = 0
            State._decision_auto_resolver = function()
                answers = answers + 1
                if answers == 1 then
                    return "pass"
                end
                return nil
            end

            local result = SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
            })

            assert.is_true(answers >= 1, "fixture: the swift_reaction window must have opened")
            assert.is_nil(
                State._last_decision_drain_error,
                "the callback must not throw on an answer naming no swift: "
                    .. tostring(State._last_decision_drain_error)
            )
            assert.is_not_nil(result, "and the caller must get a window outcome, not nil from a swallowed throw")
        end)
    end)

    -- =========================================================
    -- Phase 2F-1: Neutralizing Ward
    -- =========================================================

    describe("Neutralizing Ward", function()
        it("cancels a channel spell", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            -- Give opponent counter-spell
            table.insert(State.players.player2.hand, "Neutralizing Ward")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Neutralizing Ward" }
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })

            -- Damage should NOT have been dealt (spell cancelled)
            assert.equals(10, State.units[enemy].health)
        end)

        it("cannot cancel a swift spell (filter)", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Brutal Outburst", 10)
            local target = make_unit({ unit_id = "t1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Neutralizing Ward")
            State.players.player2.echo = 10

            -- Auto-resolver won't be called since filter rejects swift
            local prompted = false
            State._decision_auto_resolver = function()
                prompted = true
                return { card_name = "Neutralizing Ward" }
            end

            Spells.play_spell("player1", "Brutal Outburst", { target })

            -- Swift was NOT countered (Neutralizing Ward can't counter swifts)
            assert.equals(8, State.units[target].health) -- 2 damage applied
            assert.is_false(prompted)
        end)

        it("costs 3 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Neutralizing Ward")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Neutralizing Ward" }
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })
            assert.equals(7, State.players.player2.echo) -- 10 - 3
        end)

        it("cancelled spell is discarded normally", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Neutralizing Ward")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Neutralizing Ward" }
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })

            -- Twin Flames should still be in player1's discard (cast but countered)
            local found = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Twin Flames" then
                    found = true
                end
            end
            assert.is_true(found)
        end)
    end)

    -- =========================================================
    -- Phase 2F-1: Runefold Ward
    -- =========================================================

    describe("Runefold Ward", function()
        it("cancels a channel spell", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            local ally = make_unit({ unit_id = "a1", owner = "player1", health = 3, max_health = 10 })

            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Runefold Ward" }
            end

            Spells.play_spell("player1", "Healing Light", { ally })
            assert.equals(3, State.units[ally].health) -- heal was countered
        end)

        it("cancels a swift spell (no filter)", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Brutal Outburst", 10)
            local target = make_unit({ unit_id = "t1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Runefold Ward" }
            end

            Spells.play_spell("player1", "Brutal Outburst", { target })

            -- 2 damage was NOT dealt (swift was countered by Runefold Ward)
            assert.equals(10, State.units[target].health)
        end)

        it("costs 4 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Runefold Ward" }
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })
            assert.equals(6, State.players.player2.echo) -- 10 - 4
        end)

        it("counter-counter: opponent can counter the counter-spell", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            -- P2 has Runefold Ward to counter; P1 has Runefold Ward to counter-counter
            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10
            table.insert(State.players.player1.hand, "Runefold Ward")
            State.players.player1.echo = 10

            local call_count = 0
            State._decision_auto_resolver = function()
                call_count = call_count + 1
                if call_count == 1 then
                    -- P2 counters Twin Flames
                    return { card_name = "Runefold Ward" }
                elseif call_count == 2 then
                    -- P1 counter-counters P2's Runefold Ward
                    return { card_name = "Runefold Ward" }
                end
                return nil -- pass on any further prompts
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })

            -- P2's counter was counter-countered, so Twin Flames resolves
            assert.equals(8, State.units[enemy].health) -- 2 damage dealt
            -- Both Runefold Wards should be in discard
            local p1_rw = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Runefold Ward" then
                    p1_rw = true
                end
            end
            local p2_rw = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "Runefold Ward" then
                    p2_rw = true
                end
            end
            assert.is_true(p1_rw)
            assert.is_true(p2_rw)
        end)
    end)

    -- =========================================================
    -- Phase 2F-1: Reversion
    -- =========================================================

    describe("Reversion", function()
        it("cancels a spell", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Reversion")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Reversion" }
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })
            assert.equals(10, State.units[enemy].health)
        end)

        it("returns cancelled spell to caster hand at activation end", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Reversion")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Reversion" }
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })

            -- S318 (triage7 M26): Reversion -- "Instead of placing that spell in the discard pile, return it to its
            -- owner's hand at the end of the activation": it is NOT in the discard meanwhile (held out of every pile)
            local in_discard = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Twin Flames" then
                    in_discard = true
                end
            end
            assert.is_false(in_discard)

            -- End activation triggers reversion handler
            Actions.end_activation()

            -- Twin Flames should now be in hand
            local in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Twin Flames" then
                    in_hand = true
                end
            end
            assert.is_true(in_hand)

            -- And removed from discard
            in_discard = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Twin Flames" then
                    in_discard = true
                end
            end
            assert.is_false(in_discard)
        end)

        it("costs 3 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Reversion")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Reversion" }
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })
            assert.equals(7, State.players.player2.echo) -- 10 - 3
        end)

        it("Reversion itself is discarded normally", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Reversion")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function()
                return { card_name = "Reversion" }
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })

            local found = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "Reversion" then
                    found = true
                end
            end
            assert.is_true(found)
        end)
    end)

    -- =========================================================
    -- Phase 2F-1: Resonant Guard
    -- =========================================================

    describe("Resonant Guard", function()
        it("prevents X damage where X = spell count in discard", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Resonant Guard", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            -- Put 3 spell cards in discard
            table.insert(State.players.player1.discard, "Twin Flames")
            table.insert(State.players.player1.discard, "Healing Light")
            table.insert(State.players.player1.discard, "Ward of Valcaris")

            react("player1", "Resonant Guard", { ally })

            -- 5 damage, 3 prevented (from 3 spell cards in discard)
            Combat.apply_damage(ally, 5)
            assert.equals(8, State.units[ally].health) -- 10 - (5-3)
        end)

        it("gains X echo equal to spell count", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            State.players.player1.echo = 10
            give_spell("player1", "Resonant Guard")

            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            table.insert(State.players.player1.discard, "Twin Flames")
            table.insert(State.players.player1.discard, "Healing Light")

            react("player1", "Resonant Guard", { ally })

            -- 10 - 3 (cost) + 2 (echo gain from 2 spells in discard) = 9
            -- Note: Resonant Guard itself was added to discard AFTER resolution
            assert.equals(9, State.players.player1.echo)
        end)

        it("no effect with 0 spells in discard", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Resonant Guard", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            -- No spells in discard (only non-spell cards)
            table.insert(State.players.player1.discard, "TestUnit")

            react("player1", "Resonant Guard", { ally })

            -- No prevention effect
            Combat.apply_damage(ally, 5)
            assert.equals(5, State.units[ally].health)
        end)

        it("counts both channel and swift cards in discard", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Resonant Guard", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            -- Mix of channel and swift
            table.insert(State.players.player1.discard, "Twin Flames") -- channel
            table.insert(State.players.player1.discard, "Diehard") -- swift

            react("player1", "Resonant Guard", { ally })

            -- 5 damage, 2 prevented
            Combat.apply_damage(ally, 5)
            assert.equals(7, State.units[ally].health)
        end)
    end)

    -- =========================================================
    -- Phase 2F-1: Price of Devotion
    -- =========================================================

    describe("Price of Devotion", function()
        it("sacrifices ally to save target from lethal damage + heal 5", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            make_unit({
                unit_id = "t1",
                owner = "player1",
                health = 5,
                max_health = 15,
                position = { 0, 0, 0 },
            })
            make_unit({
                unit_id = "sac1",
                owner = "player1",
                health = 8,
                position = { 2, 0, 0 }, -- within 6" of target
            })

            table.insert(State.players.player1.hand, "Price of Devotion")
            State.players.player1.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return {
                        card_name = "Price of Devotion",
                        targets = { "t1", "sac1", 5 },
                    }
                end
                return nil
            end

            -- Deal 10 damage to target (lethal: 5 health)
            Combat.apply_damage("t1", 10)

            -- Sacrifice should be defeated (removed from State.units)
            assert.is_nil(State.units["sac1"])

            -- Target should be alive: pre_damage_health(5) restored + heal 5 = 10
            assert.is_not_nil(State.units["t1"])
            assert.equals(10, State.units["t1"].health)
        end)

        it("requires sacrifice within 6 inches", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            make_unit({
                unit_id = "t1",
                owner = "player1",
                health = 5,
                max_health = 15,
                position = { 0, 0, 0 },
            })
            -- Sacrifice too far away (>6")
            make_unit({
                unit_id = "sac1",
                owner = "player1",
                health = 8,
                position = { 100, 0, 0 },
            })

            table.insert(State.players.player1.hand, "Price of Devotion")
            State.players.player1.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return {
                        card_name = "Price of Devotion",
                        targets = { "t1", "sac1", 5 },
                    }
                end
                return nil
            end

            Combat.apply_damage("t1", 10)

            -- Sacrifice should NOT have been defeated (out of range)
            assert.is_not_nil(State.units["sac1"])
        end)

        it("requires different units for target and sacrifice", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            make_unit({
                unit_id = "t1",
                owner = "player1",
                health = 5,
                max_health = 15,
                position = { 0, 0, 0 },
            })

            table.insert(State.players.player1.hand, "Price of Devotion")
            State.players.player1.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return {
                        card_name = "Price of Devotion",
                        targets = { "t1", "t1", 5 }, -- same unit
                    }
                end
                return nil
            end

            Combat.apply_damage("t1", 10)

            -- Can't sacrifice self — should not have intervened
            assert.equals(0, State.units["t1"].health)
        end)

        it("costs 2 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            make_unit({
                unit_id = "t1",
                owner = "player1",
                health = 5,
                max_health = 15,
                position = { 0, 0, 0 },
            })
            make_unit({
                unit_id = "sac1",
                owner = "player1",
                health = 8,
                position = { 2, 0, 0 },
            })

            table.insert(State.players.player1.hand, "Price of Devotion")
            State.players.player1.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return {
                        card_name = "Price of Devotion",
                        targets = { "t1", "sac1", 5 },
                    }
                end
                return nil
            end

            Combat.apply_damage("t1", 10)
            assert.equals(8, State.players.player1.echo) -- 10 - 2
        end)
    end)

    -- =========================================================
    -- Phase 2F-1: Drown in Oblivion
    -- =========================================================

    describe("Drown in Oblivion", function()
        it("discards a random card from opponent hand", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Drown in Oblivion", 10)

            -- Give opponent some cards
            table.insert(State.players.player2.hand, "TestCard1")
            table.insert(State.players.player2.hand, "TestCard2")

            math.randomseed(42) -- deterministic
            Spells.play_spell("player1", "Drown in Oblivion", {})

            -- One card should have been removed from opponent's hand
            assert.equals(1, #State.players.player2.hand)
        end)

        it("loses 2 echo if discarded card is a spell", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Drown in Oblivion", 10)

            -- Opponent has only spell cards
            table.insert(State.players.player2.hand, "Twin Flames")
            State.players.player2.echo = 5

            Spells.play_spell("player1", "Drown in Oblivion", {})

            assert.equals(3, State.players.player2.echo) -- 5 - 2
        end)

        it("no echo loss if discarded card is not a spell", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Drown in Oblivion", 10)

            -- Opponent has only non-spell cards
            table.insert(State.players.player2.hand, "TestUnit")
            State.players.player2.echo = 5

            Spells.play_spell("player1", "Drown in Oblivion", {})

            assert.equals(5, State.players.player2.echo)
        end)

        it("no effect on empty opponent hand", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Drown in Oblivion", 10)

            -- Opponent has no cards
            State.players.player2.echo = 5

            Spells.play_spell("player1", "Drown in Oblivion", {})

            assert.equals(0, #State.players.player2.hand)
            assert.equals(5, State.players.player2.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-1: Enforce Balance
    -- =========================================================

    describe("Enforce Balance", function()
        it("discards from opponent until hand sizes match", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Enforce Balance", 10)
            -- S79 F1 (EB-a): the opponent CHOOSES each discard; Auto = first.
            State._decision_auto_resolver = function(decision)
                if decision.type == "enforce_balance_discard" then
                    return { auto = true }
                end
                return nil
            end

            -- Player1 hand = {"Enforce Balance"} (1 card at resolution time)
            -- Opponent has 3 cards
            table.insert(State.players.player2.hand, "C1")
            table.insert(State.players.player2.hand, "C2")
            table.insert(State.players.player2.hand, "C3")

            Spells.play_spell("player1", "Enforce Balance", {})

            -- EB-b (S79): "you" leaves out the cast card -- p1 counts 0, so p2
            -- discards from 3 down to 0 (was 1 while the card itself counted).
            assert.equals(0, #State.players.player2.hand)
        end)

        it("no discard if opponent has equal or fewer cards", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Enforce Balance", 10)
            -- S79 F1 (EB-a): the opponent CHOOSES each discard; Auto = first.
            State._decision_auto_resolver = function(decision)
                if decision.type == "enforce_balance_discard" then
                    return { auto = true }
                end
                return nil
            end

            -- Give player1 extra cards
            table.insert(State.players.player1.hand, "Extra1")
            table.insert(State.players.player1.hand, "Extra2")

            -- Opponent has fewer cards
            table.insert(State.players.player2.hand, "C1")

            Spells.play_spell("player1", "Enforce Balance", {})

            -- Opponent still has their card (player1 had more)
            assert.equals(1, #State.players.player2.hand)
        end)

        it("multiple discards in one resolution", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Enforce Balance", 10)
            -- S79 F1 (EB-a): the opponent CHOOSES each discard; Auto = first.
            State._decision_auto_resolver = function(decision)
                if decision.type == "enforce_balance_discard" then
                    return { auto = true }
                end
                return nil
            end

            -- Give p1 one extra card: hand = {"Enforce Balance", "KeepMe"} (2 at resolution)
            table.insert(State.players.player1.hand, "KeepMe")
            -- p2 has 5 cards
            for i = 1, 5 do
                table.insert(State.players.player2.hand, "D" .. tostring(i))
            end

            Spells.play_spell("player1", "Enforce Balance", {})

            -- EB-b (S79): p1 counts {"KeepMe"} only (the cast card is left out),
            -- so p2 discards from 5 down to 1 (was 2).
            assert.equals(1, #State.players.player2.hand)
        end)

        it("costs 3 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Enforce Balance", 10)
            -- S126: July 2026 FAQ p5 errata ENFORCE BALANCE -- "it may only be
            -- used on an opponent who has more cards in hand than you" -- so the
            -- opponent holds a card the caster does not.
            State.players.player2.hand = { "Twin Flames" }
            -- S79 F1 (EB-a): the opponent CHOOSES each discard; Auto = first.
            State._decision_auto_resolver = function(decision)
                if decision.type == "enforce_balance_discard" then
                    return { auto = true }
                end
                return nil
            end

            Spells.play_spell("player1", "Enforce Balance", {})
            assert.equals(7, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-1: Integration Tests
    -- =========================================================

    describe("counter-spell integration", function()
        it("counter window fires between on_spell_played and resolution", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Neutralizing Ward")
            State.players.player2.echo = 10

            -- Track event ordering
            local events_seen = {}
            Events.on("on_spell_played", function(data)
                if data.card_name == "Twin Flames" then
                    table.insert(events_seen, "played")
                end
            end, { source_id = "test_played", priority = 99 })

            Events.on("on_spell_resolved", function(data)
                if data.card_name == "Twin Flames" then
                    table.insert(events_seen, "resolved")
                end
            end, { source_id = "test_resolved", priority = 99 })

            State._decision_auto_resolver = function()
                table.insert(events_seen, "counter_prompted")
                return { card_name = "Neutralizing Ward" }
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })

            -- played → counter_prompted → resolved (cancelled)
            assert.equals("played", events_seen[1])
            assert.equals("counter_prompted", events_seen[2])
            assert.equals("resolved", events_seen[3])
        end)

        it("damage window fires before prevention pipeline", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            make_unit({ unit_id = "ally", owner = "player1", health = 10 })

            -- Give Ward of Valcaris for reactive play
            table.insert(State.players.player1.hand, "Ward of Valcaris")
            State.players.player1.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Ward of Valcaris", targets = { "ally" } }
                end
                return nil
            end

            Combat.apply_damage("ally", 8)

            -- Ward prevents 5, so 3 passes through: 10 - 3 = 7
            assert.equals(7, State.units["ally"].health)
        end)

        it("nested resolution stack tracks correctly", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            table.insert(State.players.player2.hand, "Runefold Ward")
            State.players.player2.echo = 10

            local max_depth_seen = 0
            State._decision_auto_resolver = function()
                local d = ResolutionStack.depth()
                if d > max_depth_seen then
                    max_depth_seen = d
                end
                return { card_name = "Runefold Ward" }
            end

            Spells.play_spell("player1", "Twin Flames", { enemy })

            -- Stack should be clean after resolution
            assert.equals(0, ResolutionStack.depth())
            -- Should have gone at least 1 deep (spell pushed)
            assert.is_true(max_depth_seen >= 1)
        end)

        it("activation end cleans up all resolution state", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local enemy = make_unit({ unit_id = "e1", owner = "player2", health = 10 })

            Spells.play_spell("player1", "Twin Flames", { enemy })
            Actions.end_activation()

            assert.equals(0, ResolutionStack.depth())
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Curse of Lethargy
    -- =========================================================

    describe("Curse of Lethargy", function()
        it("reduces activated unit AP by 1", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })

            -- Give opponent the swift
            table.insert(State.players.player2.hand, "Curse of Lethargy")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Curse of Lethargy" }
                end
                return nil
            end

            activate_unit(uid)

            -- Unit should have AP_PER_ACTIVATION - 1
            assert.equals(Config.AP_PER_ACTIVATION - 1, State.current_activation.ap)
        end)

        it("does not reduce AP below 0", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })

            -- Give opponent two Curse of Lethargy cards and auto-resolve both
            table.insert(State.players.player2.hand, "Curse of Lethargy")
            table.insert(State.players.player2.hand, "Curse of Lethargy")
            State.players.player2.echo = 20

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Curse of Lethargy" }
                end
                return nil
            end

            activate_unit(uid)

            -- Even with 2 casts, AP should not go below 0
            assert.is_true(State.current_activation.ap >= 0)
        end)

        it("costs 3 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })

            table.insert(State.players.player2.hand, "Curse of Lethargy")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Curse of Lethargy" }
                end
                return nil
            end

            activate_unit(uid)
            assert.equals(7, State.players.player2.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Dreadheart's Presence
    -- =========================================================

    describe("Dreadheart's Presence", function()
        it("sets cannot_attack flag on activation", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })

            table.insert(State.players.player2.hand, "Dreadheart's Presence")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Dreadheart's Presence" }
                end
                return nil
            end

            activate_unit(uid)
            assert.is_true(State.current_activation.cannot_attack)
        end)

        it("effect is scoped to activation", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })

            table.insert(State.players.player2.hand, "Dreadheart's Presence")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Dreadheart's Presence" }
                end
                return nil
            end

            activate_unit(uid)
            assert.is_true(State.current_activation.cannot_attack)

            -- End activation, start new one
            Actions.end_activation()
            local u2 = make_unit({ unit_id = "u2", owner = "player2" })
            activate_unit(u2)

            -- New activation should NOT have cannot_attack
            assert.is_nil(State.current_activation.cannot_attack)
        end)

        it("costs 4 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })

            table.insert(State.players.player2.hand, "Dreadheart's Presence")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Dreadheart's Presence" }
                end
                return nil
            end

            activate_unit(uid)
            assert.equals(6, State.players.player2.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Endless Rage
    -- =========================================================

    describe("Endless Rage", function()
        it("refreshes an exhausted ally", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            local ally = make_unit({ unit_id = "ally1", owner = "player2" })

            -- Exhaust the ally
            State.units[ally].exhausted = true

            table.insert(State.players.player2.hand, "Endless Rage")
            State.players.player2.echo = 10

            -- S79 F1 (R28-h): a PROACTIVE swift now -- cast during the
            -- enemy's activation instead of answering action_phase_any.
            activate_unit(uid)
            Spells.play_spell("player2", "Endless Rage", { ally })
            assert.is_false(State.units[ally].exhausted)
        end)

        it("rejects non-exhausted target", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            local ally = make_unit({ unit_id = "ally1", owner = "player2" })

            -- Ally is NOT exhausted
            State.units[ally].exhausted = false

            table.insert(State.players.player2.hand, "Endless Rage")
            State.players.player2.echo = 10

            -- S79 F1 (R28-h): a PROACTIVE swift now -- cast during the
            -- enemy's activation instead of answering action_phase_any.
            activate_unit(uid)
            Spells.play_spell("player2", "Endless Rage", { ally })

            -- Ally should still be not exhausted (resolver rejected)
            assert.is_false(State.units[ally].exhausted)
        end)

        it("costs 5 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            local ally = make_unit({ unit_id = "ally1", owner = "player2" })
            State.units[ally].exhausted = true

            table.insert(State.players.player2.hand, "Endless Rage")
            State.players.player2.echo = 10

            -- S79 F1 (R28-h): a PROACTIVE swift now -- cast during the
            -- enemy's activation instead of answering action_phase_any.
            activate_unit(uid)
            Spells.play_spell("player2", "Endless Rage", { ally })
            assert.equals(5, State.players.player2.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Seize the Initiative
    -- =========================================================

    describe("Seize the Initiative", function()
        it("swaps initiative to non-initiative player", function()
            State.initiative = "player1"
            local uid = make_unit({ unit_id = "u1", owner = "player1" })

            table.insert(State.players.player2.hand, "Seize the Initiative")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Seize the Initiative" }
                end
                return nil
            end

            local result = Actions.begin_activation(uid)

            -- Activation should be aborted
            assert.is_false(result.valid)
            assert.is_true(result.seized)
            assert.equals("player2", result.new_initiative)
            assert.equals("player2", State.initiative)
        end)

        -- THE assertion that discriminates. `State.initiative` alone stopped
        -- deciding who activates first the moment D5 landed: the initiative
        -- holder's answer is recorded in `State.activation_order.first_activator`
        -- and `Actions.get_next_activating_player` reads
        -- `first_activator or State.initiative` (actions.lua:75), so a seize
        -- that only writes `State.initiative` is SHADOWED and changes nothing
        -- about the turn order. `first_activator` is written on every path out
        -- of the D5 prompt (callback AND on_refused, phases.lua:342-351), so it
        -- is non-nil in 100% of real games by the time anyone activates -- the
        -- pre-D5 specs below, which leave it nil, cannot see this at all.
        it("redirects the first activation to the seizer, not just the initiative token", function()
            State.initiative = "player1"
            -- D5 has already resolved this round: the initiative holder chose
            -- itself. This is the shape every real game is in here.
            State.activation_order.first_activator = "player1"

            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            make_unit({ unit_id = "u2", owner = "player2" })

            table.insert(State.players.player2.hand, "Seize the Initiative")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Seize the Initiative" }
                end
                return nil
            end

            local result = Actions.begin_activation(uid)

            assert.is_false(result.valid)
            assert.is_true(result.seized)
            assert.equals("player2", State.initiative)
            assert.equals(
                "player2",
                Actions.get_next_activating_player(),
                "the seizer took the initiative token but the first activation still went to the opponent"
            )
        end)

        it("aborts activation cleanly (no state mutation)", function()
            State.initiative = "player1"
            local uid = make_unit({ unit_id = "u1", owner = "player1" })

            table.insert(State.players.player2.hand, "Seize the Initiative")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Seize the Initiative" }
                end
                return nil
            end

            Actions.begin_activation(uid)

            -- Unit should NOT be exhausted (abort happened before mutation)
            assert.is_false(State.units[uid].exhausted)
            -- No current activation
            assert.is_nil(State.current_activation)
        end)

        it("only fires on first activation of the round", function()
            State.initiative = "player1"
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            local uid2 = make_unit({ unit_id = "u2", owner = "player2" })

            -- First activation: seized
            table.insert(State.players.player2.hand, "Seize the Initiative")
            State.players.player2.echo = 10

            local resolve_count = 0
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    resolve_count = resolve_count + 1
                    return { card_name = "Seize the Initiative" }
                end
                return nil
            end

            Actions.begin_activation(uid)
            -- Seized on first activation
            assert.equals(1, resolve_count)

            -- Now p2 activates (last_player is nil still since seizure aborted)
            -- Set last_player to simulate a completed activation
            State.activation_order.last_player = "player2"
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    resolve_count = resolve_count + 1
                    return { card_name = "Seize the Initiative" }
                end
                return nil
            end

            -- Give another Seize the Initiative
            table.insert(State.players.player1.hand, "Seize the Initiative")
            State.players.player1.echo = 10

            Actions.begin_activation(uid2)
            -- Should NOT have prompted (last_player is set, not first activation)
            assert.equals(1, resolve_count)
        end)

        it("costs 3 echo", function()
            State.initiative = "player1"
            local uid = make_unit({ unit_id = "u1", owner = "player1" })

            table.insert(State.players.player2.hand, "Seize the Initiative")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Seize the Initiative" }
                end
                return nil
            end

            Actions.begin_activation(uid)
            assert.equals(7, State.players.player2.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Shifting Winds
    -- =========================================================

    describe("Shifting Winds", function()
        it("redirects a ranged attack to a different unit", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 3, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                max_health = 10,
                position = { 5, 0, 0 },
            })
            local redirect = make_unit({
                unit_id = "r1",
                owner = "player2",
                health = 10,
                max_health = 10,
                -- within 6" of t1; S65 (CA-14): off the attacker's line to the original
                -- target -- units screen LoS now
                position = { 7, 0, 3 },
            })

            table.insert(State.players.player2.hand, "Shifting Winds")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Shifting Winds", targets = { redirect } }
                end
                return nil
            end

            Combat._die_override = 15
            local result_data
            Actions.perform_attack(uid, target, "ranged", function(r)
                result_data = r
            end)

            assert.is_true(result_data.valid)
            -- Original target should be undamaged, redirect target took damage
            assert.equals(10, State.units[target].health)
            assert.is_true(State.units[redirect].health < 10)
        end)

        it("rejects melee attacks (filter)", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                position = { 0.5, 0, 0 }, -- engaged
            })

            table.insert(State.players.player2.hand, "Shifting Winds")
            State.players.player2.echo = 10

            local prompted = false
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    prompted = true
                    return { card_name = "Shifting Winds" }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- Should not have been prompted (melee filtered out)
            assert.is_false(prompted)
        end)

        it("rejects redirect target out of 6 inch range", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 3, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                max_health = 10,
                position = { 5, 0, 0 },
            })
            local redirect = make_unit({
                unit_id = "r1",
                owner = "player2",
                health = 10,
                max_health = 10,
                position = { 200, 0, 0 }, -- far from t1
            })

            table.insert(State.players.player2.hand, "Shifting Winds")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Shifting Winds", targets = { redirect } }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "ranged", function() end)

            -- Redirect should have failed; original target took damage
            assert.is_true(State.units[target].health < 10)
            assert.equals(10, State.units[redirect].health)
        end)

        it("costs 2 echo", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 3, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                max_health = 10,
                position = { 5, 0, 0 },
            })
            local redirect = make_unit({
                unit_id = "r1",
                owner = "player2",
                health = 10,
                max_health = 10,
                -- S65 (CA-14): off the attacker's line to the original target -- units screen LoS now
                position = { 7, 0, 3 },
            })

            table.insert(State.players.player2.hand, "Shifting Winds")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Shifting Winds", targets = { redirect } }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "ranged", function() end)
            assert.equals(8, State.players.player2.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Rush of Salvation
    -- =========================================================

    describe("Rush of Salvation", function()
        -- S34 Stage H: the card's `position` picker landed, its
        -- SUPPRESSED_REACTIONS line is deleted, and the S33 unsuppress hook
        -- that used to bracket these tests went with it (its own comment said
        -- to remove the pair together). The offers below now come through the
        -- GENUINE availability scan -- is_reaction_live probing the def's
        -- slot-1 candidates -- and the scripted `targets` slices short-circuit
        -- the walk at door 9 exactly as before, so these remain resolver pins.
        -- The walk/filter half lives in spec/s34_position_defs_spec.lua.
        -- S55 / R-S55-1: the absorber takes the DAMAGE; the attack itself stays
        -- on the defender. spec/s55_rush_damage_absorb_spec.lua pins the split.
        it("moves absorber and the damage lands on it, not the defender", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                position = { 0.5, 0, 0 },
            })
            local absorber = make_unit({
                unit_id = "a1",
                owner = "player2",
                health = 15,
                position = { 2, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Rush of Salvation")
            State.players.player2.echo = 10

            -- S24 Stage 3: this destination used to be { 0.8, 0, 0 } against a
            -- defender at { 0.5, 0, 0 } -- 0.3" apart, i.e. near-total BASE
            -- OVERLAP, a placement no player could physically make. The
            -- placement check was centre-to-centre against a raw 1", and base
            -- radius is 0.75", so two merely TOUCHING standees already sit 1.5"
            -- apart: every legal drop was rejected and the card was unplayable.
            -- Only a physically-impossible destination could pass, which is why
            -- the spec was green. Same class as the invented CARD_DB fixtures,
            -- applied to geometry.
            --
            -- 1.9" apart: rims 1.9 - 0.75 - 0.75 = 0.4" apart, so the standees
            -- are adjacent-but-not-overlapping. Legal, and centre-to-centre
            -- would reject it.
            local dest = { 2.4, 0, 0 }
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Rush of Salvation", targets = { absorber, dest } }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- Target should be undamaged, absorber took damage
            assert.equals(10, State.units[target].health, "the absorb must happen at a physically legal placement")
            assert.is_true(State.units[absorber].health < 15)
            assert.are.same({ 2.4, 0, 0 }, State.units[absorber].position, "the absorber actually moved")
        end)

        it("rejects absorber finishing too far from defender", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                position = { 0.5, 0, 0 },
            })
            local absorber = make_unit({
                unit_id = "a1",
                owner = "player2",
                health = 15,
                position = { 2, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Rush of Salvation")
            State.players.player2.echo = 10

            -- Destination too far from defender
            local dest = { 100, 0, 0 }
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Rush of Salvation", targets = { absorber, dest } }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- Absorb refused: original target took damage
            assert.is_true(State.units[target].health < 10)
            assert.equals(15, State.units[absorber].health)
        end)

        it("costs 3 echo", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                position = { 0.5, 0, 0 },
            })
            local absorber = make_unit({
                unit_id = "a1",
                owner = "player2",
                health = 15,
                position = { 2, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Rush of Salvation")
            State.players.player2.echo = 10

            -- S35 fix round (GM-2): this destination was { 0.8, 0, 0 } --
            -- 0.3" from the defender's centre, near-total base overlap, and
            -- the run sweeps the defender's base -- so S35 4c's
            -- validate_move clause silently refuses it and the spec was
            -- charging echo for a cast that never resolved (dead geometry,
            -- the same invented-fixture class the sibling spec above
            -- documents). Moved to the sibling's legal point, with the move
            -- asserted so the echo is charged for a cast that HAPPENS.
            local dest = { 2.4, 0, 0 }
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Rush of Salvation", targets = { absorber, dest } }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)
            assert.are.same(dest, State.units[absorber].position, "the cast being charged for must also resolve")
            assert.equals(7, State.players.player2.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Brewing Fate
    -- =========================================================

    describe("Brewing Fate", function()
        it("+3 ACC can convert graze to hit", function()
            -- Set up attacker with ACC=5, target with DEF=14
            -- Die roll 8 → total 13 < 14 → graze. With +3 ACC → total 16 ≥ 14 → hit.
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 14, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Brewing Fate")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Brewing Fate", targets = { "plus" } }
                end
                return nil
            end

            Combat._die_override = 8
            Actions.perform_attack(uid, target, "melee", function() end)

            -- With +3 ACC: 8+8=16 ≥ 14 → hit → pow_hit damage
            -- damage = pow_hit(4) + pow_mod(0) = 4
            assert.equals(16, State.units[target].health)
        end)

        it("-3 ACC can convert hit to graze", function()
            -- ACC=5, DEF=12, die=8 → total 13 ≥ 12 → hit. With -3 ACC → total 10 < 12 → graze.
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Brewing Fate")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Brewing Fate", targets = { "minus" } }
                end
                return nil
            end

            Combat._die_override = 8
            Actions.perform_attack(uid, target, "melee", function() end)

            -- With -3 ACC: 8+2=10 < 12 → graze → pow_graze damage
            -- damage = pow_graze(2) + pow_mod(0) = 2
            assert.equals(18, State.units[target].health)
        end)

        it("costs 2 echo", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Brewing Fate")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Brewing Fate", targets = { "plus" } }
                end
                return nil
            end

            Combat._die_override = 10
            Actions.perform_attack(uid, target, "melee", function() end)
            assert.equals(8, State.players.player2.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Fortune's Favor
    -- =========================================================

    describe("Fortune's Favor", function()
        -- S34 Stage G: the card's roll-then-offer picker landed, its
        -- SUPPRESSED_REACTIONS line is deleted, and the S33 unsuppress hook
        -- that used to bracket these tests went with it (its own comment said
        -- to remove the pair together). The offers below now come through the
        -- GENUINE availability scan -- is_reaction_live probing the def's
        -- slot-1 roll arm -- and the scripted `targets` slices short-circuit
        -- the walk at door 9 exactly as before, so these remain resolver
        -- pins, in the NEW positional shape: targets[1] = the rolled extra
        -- die, targets[2] = "original"/"new". The walk/def half (the real
        -- mid-walk roll, the offer, cancel teardown) lives in
        -- spec/s34_roll_number_defs_spec.lua.
        it("substitutes a chosen die value", function()
            -- Die roll 5, choose to use 15 instead
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Fortune's Favor")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    -- The extra die came up 15; the player keeps it.
                    return { card_name = "Fortune's Favor", targets = { 15, "new" } }
                end
                return nil
            end

            Combat._die_override = 5
            Actions.perform_attack(uid, target, "melee", function() end)

            -- With die=15, acc=5: total=20 ≥ 12 → hit → 4 damage
            assert.equals(16, State.units[target].health)
        end)

        it("can choose a worse die value", function()
            -- Die roll 15, choose to use 2 instead
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Fortune's Favor")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    -- The extra die came up 2 -- and the player takes it anyway.
                    return { card_name = "Fortune's Favor", targets = { 2, "new" } }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- With die=2, acc=5: total=7 < 12 → graze → 2 damage
            assert.equals(18, State.units[target].health)
        end)

        it("costs 2 echo", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Fortune's Favor")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Fortune's Favor", targets = { 10, "new" } }
                end
                return nil
            end

            Combat._die_override = 10
            Actions.perform_attack(uid, target, "melee", function() end)
            assert.equals(8, State.players.player2.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Retribution
    -- =========================================================

    describe("Retribution", function()
        it("reflects attack damage back to attacker", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                health = 20,
                max_health = 20,
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 20 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Retribution")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Retribution" }
                end
                return nil
            end

            -- Hit: pow_hit=4 + pow_mod=0 = 4 damage to target; Retribution reflects 4 back
            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            assert.equals(16, State.units[target].health) -- 20 - 4
            assert.equals(16, State.units[uid].health) -- 20 - 4 reflected
        end)

        it("does not trigger on spell damage", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                position = { 5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Retribution")
            State.players.player2.echo = 10

            local prompted = false
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    prompted = true
                    return { card_name = "Retribution" }
                end
                return nil
            end

            -- Spell damage (not attack) — Retribution filter should reject
            Combat.apply_damage(target, 5, { source = "spell" })

            -- Should not have been prompted for Retribution (filter rejects non-attack)
            assert.is_false(prompted)
        end)

        it("no recursive retribution on reflected damage", function()
            -- Retribution deals spell damage, so a second Retribution won't trigger
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                health = 20,
                max_health = 20,
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 20 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            -- Give both players Retribution
            table.insert(State.players.player2.hand, "Retribution")
            State.players.player2.echo = 10
            table.insert(State.players.player1.hand, "Retribution")
            State.players.player1.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Retribution" }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- P2's Retribution fires (4 reflected to attacker).
            -- P1's Retribution does NOT trigger on reflected damage (source="spell").
            assert.equals(16, State.units[target].health) -- 20 - 4
            assert.equals(16, State.units[uid].health) -- 20 - 4 reflected, no double-reflect
        end)

        it("costs 3 echo", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                health = 20,
                max_health = 20,
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 20 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Retribution")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Retribution" }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)
            assert.equals(7, State.players.player2.echo) -- 10 - 3
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Arcane Mirroring
    -- =========================================================

    describe("Arcane Mirroring", function()
        -- S57 / CA-39 (R-S57-1 §2): the mirrored attack is the CASTER's pick
        -- among the ally's legal targets of the same type, raised as an
        -- action_granted_attack_target prompt on the caster's seat. Picking
        -- the attacker here keeps the original arithmetic.
        it("mirrors a melee attack via an ally at the caster's pick (the attacker here)", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                health = 20,
                max_health = 20,
                position = { 0, 0, 0 },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 5, hp = 20 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 30,
                max_health = 30,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 5, hp = 30 },
                position = { 0.5, 0, 0 },
            })
            -- P2 ally that can melee the attacker (u1)
            local ally = make_unit({
                unit_id = "a1",
                owner = "player2",
                health = 10,
                max_health = 10,
                stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
                position = { 0.3, 0, 0 }, -- engaged with u1 (attacker)
            })

            table.insert(State.players.player2.hand, "Arcane Mirroring")
            State.players.player2.echo = 10

            -- The hook retires once it has taken the offer: a hook that is
            -- still installed answers the mirror's own target prompt with nil,
            -- which is a decline.
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    State._decision_auto_resolver = nil
                    return { card_name = "Arcane Mirroring", targets = { ally } }
                end
                return nil
            end

            Combat._die_override = 15
            Combat._die_override_persist = true
            Actions.perform_attack(uid, target, "melee", function() end)

            -- Original: u1→t1, die15+acc3=18 ≥ def5 → hit, pow_hit=4 → 4 damage to t1
            assert.equals(26, State.units[target].health) -- 30 - 4
            -- The mirror asks the caster which enemy a1 attacks.
            assert.is_table(State.pending_decision)
            assert.equals("action_granted_attack_target", State.pending_decision.type)
            assert.equals("player2", State.pending_decision.player_key)
            assert.equals(ally, State.pending_decision.context.unit_id)
            assert.equals(20, State.units[uid].health, "nothing is mirrored before the pick")

            State.resolve_decision({ target_id = uid, attack_type = "melee" })
            Combat._die_override_persist = false
            Combat._die_override = nil

            -- Mirror: a1→u1, die15+acc3=18 ≥ def5 → hit, pow_hit=3 → 3 damage to u1
            assert.equals(17, State.units[uid].health) -- 20 - 3
        end)

        it("rejects if ally cannot reach attacker", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                health = 20,
                max_health = 20,
                position = { 0, 0, 0 },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 20 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 30,
                max_health = 30,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 5, hp = 30 },
                position = { 0.5, 0, 0 },
            })
            -- Ally too far to melee the attacker
            local ally = make_unit({
                unit_id = "a1",
                owner = "player2",
                health = 10,
                max_health = 10,
                position = { 100, 0, 0 },
            })

            table.insert(State.players.player2.hand, "Arcane Mirroring")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Arcane Mirroring", targets = { ally } }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- Only original attack damage, attacker undamaged
            assert.equals(26, State.units[target].health) -- 30 - 4
            assert.equals(20, State.units[uid].health)
        end)

        it("only mirrors 1AP actions", function()
            -- The filter requires ap_cost == 1. S57 / CA-39: the emitters now
            -- report the REAL spend (0 for a free attack, 2 for a charge --
            -- spec/s57_ca39_mirror_spec.lua), and the filter also needs a
            -- live activation to park the mirror's grant in.
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            local def = Spells.DEFINITIONS["Arcane Mirroring"]
            assert.is_not_nil(def.timing.filter)
            assert.is_true(def.timing.filter({ ap_cost = 1 }))
            assert.is_falsy(def.timing.filter({ ap_cost = 2 }))
            assert.is_falsy(def.timing.filter({ ap_cost = 0 }))
        end)

        it("costs 3 echo", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                health = 20,
                max_health = 20,
                position = { 0, 0, 0 },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 5, hp = 20 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 30,
                max_health = 30,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 5, hp = 30 },
                position = { 0.5, 0, 0 },
            })
            local ally = make_unit({
                unit_id = "a1",
                owner = "player2",
                health = 10,
                max_health = 10,
                stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
                position = { 0.3, 0, 0 }, -- engaged with attacker
            })

            table.insert(State.players.player2.hand, "Arcane Mirroring")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Arcane Mirroring", targets = { ally } }
                end
                return nil
            end

            Combat._die_override = 15
            Combat._die_override_persist = true
            Actions.perform_attack(uid, target, "melee", function() end)
            Combat._die_override_persist = false
            Combat._die_override = nil

            assert.equals(7, State.players.player2.echo) -- 10 - 3
        end)

        -- Reaction-channel audit (Stage 1). The mirrored attack called the
        -- 3-arg Combat.apply_damage. apply_damage seeds its `continuations`
        -- table only when an on_complete is supplied (`async_ok = on_complete
        -- ~= nil`, combat.lua:397), and that table is the ONLY channel the
        -- defer-pattern reactive skills suspend on — so the mirror target's
        -- Persist / Protection / Distract short-circuited and the prompt was
        -- never raised. No error, no warning: indistinguishable from the
        -- defender declining. These specs assert the REACTION is raised, not
        -- that the mirrored attack resolved — asserting the latter is exactly
        -- how the same defect survived the suite twice before
        -- (_resolve_free_attack S21, execute_granted_ap_action S23).
        describe("reaction channel", function()
            after_each(function()
                State._decision_auto_resolver = nil
                State._on_pending_decision = nil
                State.pending_decision = nil
                Combat._die_override = nil
                State.current_activation = nil
            end)

            ---S57 / CA-39 reshaped this fixture. The mirror used to be forced
            ---at the ACTOR, and the actor is the activated unit -- exhausted at
            ---activation START (actions.lua begin_activation) -- so its Persist
            ---could never pay in production; the old fixture left the actor
            ---un-activated to reach the prompt at all. Now the caster PICKS the
            ---target (R-S57-1 §2), so a refreshed non-active enemy with
            ---Persist is the honest mirror target: `am_victim`, adjacent to the
            ---ally, while `am_actor` is the activated unit whose attack opened
            ---the window. The mirroring ally deals exactly the victim's full HP
            ---on a hit, so Persist is the only thing between it and defeat.
            ---@return table listener {count=number, health_at_fire=number|nil, exhausted_at_fire=boolean|nil}
            local function setup_mirrored_persist()
                make_unit({
                    unit_id = "am_actor",
                    owner = "player1",
                    max_health = 10,
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                make_unit({
                    unit_id = "am_victim",
                    owner = "player1",
                    max_health = 10,
                    position = { 1, 1, 1 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                    skills = { { name = "Persist", level = 1 } },
                })
                make_unit({
                    unit_id = "am_ally",
                    owner = "player2",
                    max_health = 10,
                    position = { 0.5, 1, 0 },
                    stats = { acc = 5, pow = "10/2", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                activate_unit("am_actor")

                table.insert(State.players.player2.hand, "Arcane Mirroring")
                State.players.player2.echo = 10

                -- Observe the mirrored attack's own on_attack_resolved: how
                -- many times it fired, and what the mirror target looked like
                -- at that moment. Pre-fix the event fired while the target was
                -- already removed by process_defeat (health_at_fire == nil).
                -- S57: the mirror resolves through the granted-attack core, so
                -- the payload is `granted = true` from the ally.
                local listener = { count = 0 }
                Events.on("on_attack_resolved", function(data)
                    if not data.granted or data.attacker_id ~= "am_ally" then
                        return
                    end
                    listener.count = listener.count + 1
                    local tgt = State.units["am_victim"]
                    listener.health_at_fire = tgt and tgt.health or nil
                    listener.exhausted_at_fire = tgt and tgt.exhausted or nil
                end, { source_id = "am_spec_listener" })

                return listener
            end

            ---Fire the action_resolved window the way Actions.perform_attack
            ---does, electing Arcane Mirroring, then answer the mirror's own
            ---target prompt with the victim. The auto-resolver retires itself
            ---the moment it has answered the swift_reaction prompt, so the
            ---granted-attack target prompt -- and then the Persist decision
            ---raised INSIDE the mirrored attack -- land in
            ---State.pending_decision for real instead of being auto-answered.
            ---@param opts table|nil {prompt_die = boolean} -- with prompt_die
            ---  set, no Combat._die_override is installed, so Combat.roll_die
            ---  raises a real die_roll decision instead of short-circuiting to
            ---  its callback. The refusal spec needs that prompt to exist in
            ---  order to make it fail to render.
            local function trigger_mirror(opts)
                State._decision_auto_resolver = function(decision)
                    if decision.type == "swift_reaction" then
                        State._decision_auto_resolver = nil
                        return { card_name = "Arcane Mirroring", targets = { "am_ally" } }
                    end
                    return nil
                end

                if not (opts and opts.prompt_die) then
                    Combat._die_override = 18
                    Combat._die_override_persist = true
                end
                SpellsSwift.check_timing_window("action_resolved", {
                    actor_id = "am_actor",
                    action_type = "attack",
                    attack_type = "melee",
                    target_id = "am_ally",
                    result = {},
                    ap_cost = 1,
                })
                assert.is_table(State.pending_decision, "the mirror must ask the caster for a target")
                assert.are.equal("action_granted_attack_target", State.pending_decision.type)
                State.resolve_decision({ target_id = "am_victim", attack_type = "melee" })
                Combat._die_override_persist = false
            end

            it("lets the mirror target's Persist fire against the mirrored attack", function()
                setup_mirrored_persist()

                trigger_mirror()

                assert.is_not_nil(
                    State.pending_decision,
                    "a 3-arg apply_damage leaves payload.continuations nil, so Persist never prompts"
                )
                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal("am_victim", State.pending_decision.unit_id)

                State.resolve_decision({ persist = true })

                assert.is_not_nil(State.units["am_victim"], "Persist must keep the mirror target alive")
                assert.are.equal(1, State.units["am_victim"].health)
                assert.is_true(State.units["am_victim"].exhausted)
            end)

            it("fires the mirrored on_attack_resolved once, only after the reaction resolves", function()
                local listener = setup_mirrored_persist()

                trigger_mirror()

                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal(0, listener.count, "on_attack_resolved must not fire while Persist is still pending")

                State.resolve_decision({ persist = true })

                assert.are.equal(1, listener.count, "the mirrored on_attack_resolved must fire exactly once")
                assert.are.equal(
                    1,
                    listener.health_at_fire,
                    "it must fire AFTER Persist reduced the damage, not before"
                )
                assert.is_true(listener.exhausted_at_fire)
            end)

            -- The die callback is the ONLY terminal on the granted-attack core
            -- (_resolve_free_attack): when State.set_pending_decision cannot
            -- render the prompt it clears the slot and calls on_refused, which
            -- prints the beacon and calls back { valid = false }. S57: the
            -- mirror reaches that core through _prompt_granted_attack, whose
            -- callback must then complete the SWIFT -- the grant is already
            -- consumed, so it continues rather than re-prompting.
            --
            -- There is no residue to unwind here — the echo and the card were
            -- spent by the driver before the resolver ran — which is exactly
            -- why the beacon is the whole point: the player paid 3 echo,
            -- watched their swift go to the discard, and otherwise sees
            -- nothing whatsoever happen.
            it("reports the lost mirrored attack when the die prompt cannot be rendered", function()
                local listener = setup_mirrored_persist()

                local captured = {}
                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        captured.decision = d
                        error("simulated HUD render failure")
                    end
                end

                local msgs = {}
                local saved_print = _G.printToAll
                _G.printToAll = function(m)
                    table.insert(msgs, m)
                end

                trigger_mirror({ prompt_die = true })

                _G.printToAll = saved_print
                State._on_pending_decision = nil

                assert.is_not_nil(captured.decision, "the die prompt must have been attempted")
                assert.is_function(
                    captured.decision.on_refused,
                    "callback is the ONLY terminal on this path, so the refusal branch must be wired"
                )

                local beacons = 0
                for _, m in ipairs(msgs) do
                    if
                        type(m) == "string" and m:find("(arcane_mirroring): die roll could not be prompted", 1, true)
                    then
                        beacons = beacons + 1
                    end
                end
                assert.are.equal(
                    1,
                    beacons,
                    "the card is spent either way — a silently lost mirror is indistinguishable from a miss"
                )

                assert.is_nil(State.pending_decision, "the unrenderable prompt must not stay slotted")
                assert.are.equal(0, #State._decision_queue, "nothing may be stranded in the queue")
                assert.are.equal(0, listener.count, "no roll happened, so the mirrored attack must not resolve")
                assert.are.equal(10, State.units["am_victim"].health)
                assert.are.equal(7, State.players.player2.echo, "the swift completed: charged once")
                local in_discard = 0
                for _, c in ipairs(State.players.player2.discard) do
                    if c == "Arcane Mirroring" then
                        in_discard = in_discard + 1
                    end
                end
                assert.are.equal(1, in_discard, "the swift completed: the card reached the discard")
            end)
        end)
    end)

    -- =========================================================
    -- Phase 2F-2: Echo of Sarstan
    -- =========================================================

    describe("Echo of Sarstan", function()
        it("searches deck, adds spell to hand, plays it free", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            -- Put a basic spell in p2's deck
            table.insert(State.players.player2.deck, "Ward of Valcaris")
            -- Give p2 Echo of Sarstan in hand
            table.insert(State.players.player2.hand, "Echo of Sarstan")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return {
                        card_name = "Echo of Sarstan",
                        targets = { "Ward of Valcaris", target },
                    }
                end
                return nil
            end

            -- Attack that triggers damage_about_to_be_dealt
            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- Echo of Sarstan should have been played (cost 3 echo)
            -- Ward of Valcaris should have been played for free (prevents 5 damage)
            -- Ward of Valcaris is now in discard
            local ward_in_discard = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "Ward of Valcaris" then
                    ward_in_discard = true
                end
            end
            assert.is_true(ward_in_discard)

            -- Ward of Valcaris no longer in deck
            local ward_in_deck = false
            for _, c in ipairs(State.players.player2.deck) do
                if c == "Ward of Valcaris" then
                    ward_in_deck = true
                end
            end
            assert.is_false(ward_in_deck)
        end)

        it("shuffles deck after removing spell", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            -- Put multiple cards in deck
            for i = 1, 5 do
                table.insert(State.players.player2.deck, "Card" .. i)
            end
            table.insert(State.players.player2.deck, "Ward of Valcaris")

            table.insert(State.players.player2.hand, "Echo of Sarstan")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return {
                        card_name = "Echo of Sarstan",
                        targets = { "Ward of Valcaris", target },
                    }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- Deck should have 5 remaining cards (Ward removed)
            assert.equals(5, #State.players.player2.deck)
        end)

        it("only finds basic/elite spells", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            -- Deck has only non-spell cards and no matching spells
            table.insert(State.players.player2.deck, "TestUnit")

            table.insert(State.players.player2.hand, "Echo of Sarstan")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return { card_name = "Echo of Sarstan", targets = { "TestUnit" } }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- No spell found in deck, so nothing happens (Echo of Sarstan still fires but no-ops)
            -- TestUnit should still be in deck (not a spell)
            local in_deck = false
            for _, c in ipairs(State.players.player2.deck) do
                if c == "TestUnit" then
                    in_deck = true
                end
            end
            assert.is_true(in_deck)
        end)

        it("spell played for free costs 0 echo", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            -- Put Ward (echo_cost=3) in deck
            table.insert(State.players.player2.deck, "Ward of Valcaris")

            table.insert(State.players.player2.hand, "Echo of Sarstan")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return {
                        card_name = "Echo of Sarstan",
                        targets = { "Ward of Valcaris", target },
                    }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- Echo of Sarstan costs 3, Ward of Valcaris played free: 10 - 3 = 7
            assert.equals(7, State.players.player2.echo)
        end)

        it("costs 3 echo for Echo of Sarstan itself", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                position = { 0.5, 0, 0 },
            })

            table.insert(State.players.player2.deck, "Ward of Valcaris")
            table.insert(State.players.player2.hand, "Echo of Sarstan")
            State.players.player2.echo = 3 -- exactly enough for Echo of Sarstan

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    return {
                        card_name = "Echo of Sarstan",
                        targets = { "Ward of Valcaris", target },
                    }
                end
                return nil
            end

            Combat._die_override = 15
            Actions.perform_attack(uid, target, "melee", function() end)

            -- 3 - 3 = 0 (Ward played free)
            assert.equals(0, State.players.player2.echo)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3: Back for More
    -- =========================================================

    -- Back for More: "Select Fallen unit from discard, deploy in the defeated
    -- enemy's place, equip any relic it had" (card_effects_tier_d.md). `Fallen`
    -- is a SUBTYPE (card.subtypes), never a faction (G5) -- the old
    -- `string.find(card.faction, "Fallen")` gate matched the FACTION "Legion of
    -- the Fallen", so any Legion unit in the discard could be brought back.
    --
    -- Fixtures are REAL production CARD_DB entries (require("cards") loads the
    -- generated database) -- see "Fixture Shape Must Match CARD_DB". The old
    -- fabricated ones here carried FLAT hp/acc/pow/spd fields and
    -- `faction = "Fallen"` with no `subtypes` -- two shapes no real card has.
    -- Real cards used:
    --   Disgraced Kinship      unit / basic / Legion / subtypes {Fallen}
    --   Dead-at-Arms           unit / basic / Legion / subtypes {Fallen}  (no Clumsy -> can equip)
    --   Disciple of Anush-Vah  unit / basic / Legion / subtypes {Human}  <- Legion, NOT Fallen
    describe("Back for More", function()
        it("deploys a Fallen-subtype unit from discard at enemy position", function()
            local uid = make_unit({ unit_id = "bfm_c", owner = "player1" })
            activate_unit(uid)

            -- Simulate Back for More via resolver directly (it's a reactive swift)
            table.insert(State.players.player2.discard, "Disgraced Kinship")
            State.players.player2.echo = 10

            local trigger_context = {
                position = { 5, 1, 5 },
                owner = "player1", -- enemy's owner (the defeated unit)
                attachments = {},
            }

            give_spell("player2", "Back for More", 10)
            table.insert(State.players.player2.hand, "Back for More")
            -- The resolver needs trigger_context, so test via decision auto-resolve
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    decision.callback({
                        card_name = "Back for More",
                        targets = { "Disgraced Kinship" },
                    })
                end
            end

            SpellsSwift.check_timing_window("enemy_defeated", trigger_context)

            -- Fallen unit deployed
            local found = false
            for _, u in pairs(State.units) do
                if u.card_name == "Disgraced Kinship" and u.owner == "player2" then
                    found = true
                end
            end
            assert.is_true(found)
            -- Removed from discard
            local in_discard = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "Disgraced Kinship" then
                    in_discard = true
                end
            end
            assert.is_false(in_discard)

            State._decision_auto_resolver = nil
        end)

        it("REJECTS a Legion unit that lacks the Fallen subtype", function()
            -- Disciple of Anush-Vah is faction "Legion of the Fallen" with
            -- subtypes {Human}: it clears the card_type gate, so the subtype
            -- predicate is the only thing standing between it and a free
            -- redeploy out of the discard.
            local uid = make_unit({ unit_id = "bfm2_c", owner = "player1" })
            activate_unit(uid)
            table.insert(State.players.player2.discard, "Disciple of Anush-Vah")
            table.insert(State.players.player2.hand, "Back for More")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    decision.callback({
                        card_name = "Back for More",
                        targets = { "Disciple of Anush-Vah" },
                    })
                end
            end

            SpellsSwift.check_timing_window("enemy_defeated", {
                position = { 5, 1, 5 },
                owner = "player1",
                attachments = {},
            })

            -- Non-Fallen should NOT be deployed
            local found = false
            for _, u in pairs(State.units) do
                if u.card_name == "Disciple of Anush-Vah" then
                    found = true
                end
            end
            assert.is_false(found)
            -- ...and it stays in the discard
            local in_discard = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "Disciple of Anush-Vah" then
                    in_discard = true
                end
            end
            assert.is_true(in_discard)

            State._decision_auto_resolver = nil
        end)

        -- ⚠️ S32: THE CONTEXT GAINED A `unit_id` AND A REAL DYING UNIT, and that
        -- is a fixture repair rather than an accommodation. This test used to
        -- pass a context with no `unit_id` at all and a relic NAME in
        -- `attachments` belonging to nobody -- a shape no emitter produces
        -- (`Combat.process_defeat` always sends `unit_id`, and the unit is still
        -- in `State.units` while the window is open, because removal is on the
        -- far side of it). Since S32 the relic is TRANSFERRED off the dying unit
        -- rather than copied, so "which unit is it coming from" is now a real
        -- question and the old fixture had no answer to it: the transfer
        -- correctly declines to conjure a relic out of a context field.
        it("equips enemy relic on deployed unit", function()
            CARD_DB["Enemy Relic BFM"] = { card_type = "relic", skills = {}, echo_cost = 3 }

            local uid = make_unit({ unit_id = "bfm3_c", owner = "player1" })
            activate_unit(uid)
            local victim = make_unit({ unit_id = "bfm3_v", owner = "player1", max_health = 10 })
            assert.is_true(EffectRegistry.equip_attachment(victim, "Enemy Relic BFM", "bfm3_relic_guid"))
            table.insert(State.players.player2.discard, "Dead-at-Arms")
            table.insert(State.players.player2.hand, "Back for More")
            State.players.player2.echo = 10

            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    decision.callback({
                        card_name = "Back for More",
                        targets = { "Dead-at-Arms" },
                    })
                end
            end

            SpellsSwift.check_timing_window("enemy_defeated", {
                unit_id = victim,
                position = { 5, 1, 5 },
                owner = "player1",
                attachments = State.units[victim].attachments,
            })

            -- Find deployed unit and check relic
            local deployed = nil
            for _, u in pairs(State.units) do
                if u.card_name == "Dead-at-Arms" then
                    deployed = u
                end
            end
            assert.is_not_nil(deployed)
            assert.equals(1, #deployed.attachments)
            assert.equals("Enemy Relic BFM", deployed.attachments[1])
            -- TRANSFERRED, not copied: the dying unit no longer holds it.
            assert.equals(0, #State.units[victim].attachments)

            State._decision_auto_resolver = nil
        end)
    end)
end)

-- =========================================================
-- Back for More: the summoned unit's physical card (S25 Stage D, gap 2)
--
-- Back for More is the one _deploy_unit call site whose card comes out of the
-- DISCARD rather than a hand or the deck, so it is the spec that pins the
-- source routing to something observable. Before this change
-- Spells._deploy_unit set no card_guid at all, and Combat.process_defeat's
-- move_card_to_discard is a no-op on a nil guid -- so a Fallen unit raised by
-- this spell could be re-raised from the discard forever while its physical
-- card sat on the table, and dying never put it back.
-- =========================================================

describe("SpellsSwift Back for More physical card binding", function()
    local original_getObjectFromGUID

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
        original_getObjectFromGUID = _G.getObjectFromGUID
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
        State._decision_auto_resolver = nil
    end)

    local function make_card(guid, name, pos)
        local moves = {}
        local card = _tts_mock.make_object({
            guid = guid,
            tag = "Card",
            getName = function()
                return name
            end,
            getData = function()
                return {}
            end,
            getPosition = function()
                return pos
            end,
            setPosition = function(p)
                table.insert(moves, p)
            end,
            setPositionSmooth = function(p)
                table.insert(moves, p)
            end,
            setRotation = function() end,
            setLock = function() end,
        })
        card._moves = moves
        return card
    end

    local function raised_unit_id()
        for uid, u in pairs(State.units) do
            if u.card_name == "Disgraced Kinship" and uid:find("^deployed_") then
                return uid
            end
        end
        return nil
    end

    it("binds the raised unit to the card that was lying on the DISCARD pile", function()
        -- DISCARD_POSITIONS.player2 = { -20, 1.05, 13 }
        local card = make_card("bfmcard01", "Disgraced Kinship", { x = -20, y = 1.05, z = 13 })
        -- A SECOND copy of the same card in player2's hand. Without it the
        -- discard routing would be unfalsifiable: the default source order
        -- starts at the hand, finds nothing, and reaches the discard anyway.
        -- With it, only a discard-sourced take can pick the right one.
        local hand_copy = make_card("bfmhandcopy01", "Disgraced Kinship", { x = 0, y = 1, z = 0 })
        _G.Player = setmetatable({}, {
            __index = function(_, color)
                return {
                    color = color,
                    getHandObjects = function()
                        if color == "Blue" then
                            return { hand_copy }
                        end
                        return {}
                    end,
                }
            end,
        })
        _G.getAllObjects = function()
            return { card }
        end
        _G.getObjectFromGUID = function(g)
            if g == "bfmcard01" then
                return card
            end
            return nil
        end

        local uid = State.add_test_unit({ unit_id = "bfm_caster", owner = "player1" })
        EffectRegistry.register_unit_skills(uid)
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Actions.begin_activation(uid)

        table.insert(State.players.player2.discard, "Disgraced Kinship")
        table.insert(State.players.player2.hand, "Back for More")
        State.players.player2.echo = 10

        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                decision.callback({
                    card_name = "Back for More",
                    targets = { "Disgraced Kinship" },
                })
            end
        end
        SpellsSwift.check_timing_window("enemy_defeated", {
            position = { 5, 1, 5 },
            owner = "player1",
            attachments = {},
        })
        State._decision_auto_resolver = nil

        local new_id = raised_unit_id()
        assert.is_string(new_id, "Back for More did not raise the unit at all")
        assert.are.equal("bfmcard01", State.units[new_id].card_guid)
        assert.are.equal(0, #hand_copy._moves, "the hand copy must never be touched by a discard-sourced summon")
        -- Parked in player2's deployed-card area: { 14, 1.05, 19.5 }.
        local parked = card._moves[#card._moves]
        assert.is_table(parked)
        assert.are.equal(19.5, parked.z)

        -- And now the half that was a silent no-op: killing it must send the
        -- same physical card back to the discard slot at z = 13.
        Combat.apply_damage(new_id, 999)
        assert.is_true(Combat.check_defeat(new_id))
        Combat.process_defeat(new_id)

        assert.is_nil(State.units[new_id])
        local resting = card._moves[#card._moves]
        assert.are.equal(-20, resting.x)
        assert.are.equal(13, resting.z)
    end)
end)

-- =========================================================
-- Spell Immunity on SWIFT spells (S25 Stage E, gap 7)
--
-- SpellsSwift._register_resolvers monkey-patches Spells.play_spell and diverts
-- every card whose effect has a _swift_resolvers entry into its own branch --
-- a branch that never called Spells._filter_immune_targets. So NO swift spell
-- had ever offered a Spell-Immune target the prompt, proactively or reactively
-- (_play_reactive_swift is a second entry point with the same shape).
--
-- These specs drive the REAL decision slot. They must never let
-- State._decision_auto_resolver answer a spell_immunity prompt: an
-- auto-resolver returns nil for a type it does not handle,
-- Spells.check_spell_immunity reads nil as "not immune", and the spec would
-- then pass against an engine that never asked at all. Assert on the REACTION
-- (State.pending_decision.type == "spell_immunity"), never on the outcome.
-- =========================================================

describe("SpellsSwift Spell Immunity", function()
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
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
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

    local function activate_unit(unit_id)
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
        State.players[player_key].echo = echo or 10
    end

    local function holds(list, name)
        for _, c in ipairs(list) do
            if c == name then
                return true
            end
        end
        return false
    end

    -- Records every spell_immunity prompt raised, WITHOUT answering any of
    -- them -- the census that separates "asked once, under the right name"
    -- from "asked twice" and from "never asked".
    local function census()
        local seen = {}
        State._on_pending_decision = function(d)
            if d.type == "spell_immunity" then
                table.insert(seen, d.context.spell_name)
            end
        end
        return seen
    end

    -- 🔴 S32 STAGE D: THE PROBE CHANGED FROM Ward of Valcaris TO Somber
    -- Surrender, and the block stayed PROACTIVE on purpose -- there is already a
    -- `reactive swift` block below, and what this one exists to test is
    -- `_gate_swift_immunity` on the PROACTIVE swift dispatch, which is a
    -- SEPARATE implementation from `Spells.gate_channel_immunity` and needs its
    -- own cover. Ward of Valcaris was only ever "the smallest one-target swift";
    -- it is reaction-only, and after Stage D `Spells.play_spell` refuses one
    -- outside its window -- so left alone, every test here would have gone green
    -- against a cast that never happened.
    --
    -- ⚠️ THE REPLACEMENT HAD TO CLEAR TWO BARS, NOT ONE, AND THE OBVIOUS
    -- CANDIDATE ONLY CLEARS THE FIRST. Brutal Outburst is a proactive swift with
    -- a one-unit target -- and its effect `damage_and_buff` has NO entry in
    -- `_swift_resolvers`, so `Spells.play_spell`'s override falls straight
    -- through to the original and the cast never touches the swift gate at all.
    -- The tests would still have passed, measuring the CHANNEL gate under a
    -- block named "proactive swift". `assert_routes_through_swift_gate` below is
    -- the drift guard for exactly that, and it is why the probe is Somber
    -- Surrender: proactive (no `timing` table), unit targets, AND
    -- `sacrifice_heal` is in `_swift_resolvers`.
    --
    -- Its targets are positional -- {source, beneficiary, amount} -- so the
    -- did-the-effect-land assertions read as "the source paid 5 and the
    -- beneficiary gained 5" instead of "the ward prevented". Only the SOURCE is
    -- made immune in the single-prompt tests; the two-immune case has its own
    -- tests at the end of this block.
    local PROBE = "Somber Surrender"

    ---A probe that does not route through the swift dispatch is not testing the
    ---swift gate, and nothing else in the assertions can tell.
    local function assert_routes_through_swift_gate()
        local def = Spells.DEFINITIONS[PROBE]
        assert.is_not_nil(def, PROBE .. " is not a spell")
        assert.is_nil(def.timing, PROBE .. " must be castable proactively")
        assert.is_not_nil(
            SpellsSwift._swift_resolvers[def.effect],
            PROBE .. " must route through the SWIFT dispatch, or this block tests the channel gate"
        )
    end

    local function cast_probe(source, beneficiary, callback)
        return Spells.play_spell("player1", PROBE, { source, beneficiary, "5" }, callback)
    end

    describe("proactive swift", function()
        before_each(assert_routes_through_swift_gate)
        it("offers the prompt to a Spell-Immune target, before the effect lands", function()
            local caster = make_unit({ unit_id = "si_sw_caster", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", PROBE, 10)
            local ally = make_immune({ unit_id = "si_sw_ally", owner = "player1", health = 10, max_health = 10 })
            local ben = make_unit({ unit_id = "si_sw_ben0", owner = "player1", health = 3, max_health = 10 })

            local result = cast_probe(ally, ben)

            assert.is_table(State.pending_decision, "the swift never asked its immune target")
            assert.are.equal("spell_immunity", State.pending_decision.type)
            assert.are.equal(ally, State.pending_decision.unit_id)
            assert.are.equal("player1", State.pending_decision.player_key, "prompt belongs to the target owner")
            assert.are.equal(PROBE, State.pending_decision.context.spell_name)

            -- Genuinely suspended MID-resolution, not asked-then-resolved: the
            -- documented nil return, and the card is not yet discarded because
            -- the discard tail runs downstream of the gate. S138 (owner ruling):
            -- it is out of the hand while it resolves (it used to read "still in
            -- hand").
            assert.is_nil(result, "a suspended swift must not claim a synchronous result")
            assert.is_false(holds(State.players.player1.hand, PROBE))
            assert.is_false(holds(State.players.player1.discard, PROBE))
        end)

        it("takes no effect on a target that ignores it, and still spends the card", function()
            local caster = make_unit({ unit_id = "si_sw_caster2", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", PROBE, 10)
            local ally = make_immune({ unit_id = "si_sw_ally2", owner = "player1", health = 10, max_health = 10 })
            local ben = make_unit({ unit_id = "si_sw_ben2", owner = "player1", health = 3, max_health = 10 })

            cast_probe(ally, ben)
            State.resolve_decision({ ignore = true })

            assert.is_nil(State.pending_decision)
            assert.are.equal(10, State.units[ally].health, "an ignored source pays nothing")
            assert.are.equal(3, State.units[ben].health, "and nothing is transferred")
            -- The CAST still happened -- only the effect was ignored.
            assert.is_true(holds(State.players.player1.discard, PROBE))
            assert.are.equal(7, State.players.player1.echo)
        end)

        it("resolves normally for { ignore = false } -- the envelope FIELD, not truthiness", function()
            local caster = make_unit({ unit_id = "si_sw_caster3", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", PROBE, 10)
            local ally = make_immune({ unit_id = "si_sw_ally3", owner = "player1", health = 10, max_health = 10 })
            local ben = make_unit({ unit_id = "si_sw_ben3", owner = "player1", health = 3, max_health = 10 })

            cast_probe(ally, ben)
            State.resolve_decision({ ignore = false })

            assert.are.equal(5, State.units[ally].health, "an accepted spell must still land")
            assert.are.equal(8, State.units[ben].health)
        end)

        -- The return contract is the whole difficulty of this item. The gate
        -- suspends on a real prompt; if it were awaited unconditionally,
        -- `sync_result` would still be nil at `return sync_result` and EVERY
        -- caller that reads the return value instead of passing a callback
        -- would silently break.
        it("keeps the swift cast SYNCHRONOUS when no target has the skill", function()
            local caster = make_unit({ unit_id = "si_sw_caster4", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", PROBE, 10)
            local ally = make_unit({ unit_id = "si_sw_plain", owner = "player1", health = 10, max_health = 10 })
            local ben = make_unit({ unit_id = "si_sw_plain_ben", owner = "player1", health = 3, max_health = 10 })

            local result = cast_probe(ally, ben)

            assert.is_table(result, "the gate must not make every swift cast async")
            assert.is_true(result.valid)
            assert.is_nil(State.pending_decision, "an unprompted cast must raise nothing")
            -- ...and the effect landed on the caller own straight line.
            assert.are.equal(5, State.units[ally].health)
            assert.are.equal(8, State.units[ben].health)
        end)

        it("fires the caller callback exactly once, and only after the player answers", function()
            local caster = make_unit({ unit_id = "si_sw_caster5", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", PROBE, 10)
            local ally = make_immune({ unit_id = "si_sw_ally5", owner = "player1", health = 10, max_health = 10 })
            local ben = make_unit({ unit_id = "si_sw_ben5", owner = "player1", health = 3, max_health = 10 })

            local calls = 0
            cast_probe(ally, ben, function()
                calls = calls + 1
            end)
            assert.are.equal(0, calls, "must not answer before the player does")

            State.resolve_decision({ ignore = true })
            assert.are.equal(1, calls)
        end)

        -- G4/G2: main.lua treats a false return from UI_Decision.show as a
        -- REFUSAL, and a throwing hook takes the same branch. `attempted`
        -- discriminates "no prompt was raised" from "a prompt was raised and
        -- could not be drawn" -- from outside, a spec without it passes
        -- vacuously against an engine with no gate at all.
        it("resolves normally, without stranding, when the prompt cannot be rendered", function()
            local caster = make_unit({ unit_id = "si_sw_caster6", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", PROBE, 10)
            local ally = make_immune({ unit_id = "si_sw_ally6", owner = "player1", health = 10, max_health = 10 })
            local ben = make_unit({ unit_id = "si_sw_ben6", owner = "player1", health = 3, max_health = 10 })

            local attempted = 0
            State._on_pending_decision = function(d)
                if d.type == "spell_immunity" then
                    attempted = attempted + 1
                    error("simulated HUD render failure")
                end
            end
            local calls = 0
            cast_probe(ally, ben, function()
                calls = calls + 1
            end)
            State._on_pending_decision = nil

            assert.are.equal(1, attempted, "the swift must still ASK, even if the HUD cannot draw it")
            assert.are.equal(1, calls, "0 = the cast is stranded mid-resolution")
            assert.is_nil(State.pending_decision)
            assert.is_true(holds(State.players.player1.discard, PROBE))
            -- A refusal means "not immune", so the spell landed.
            assert.are.equal(5, State.units[ally].health)
            assert.are.equal(8, State.units[ben].health)
        end)

        -- Gate PLACEMENT: after the counter-spell window, before the resolver.
        -- A countered spell must never prompt anybody.
        it("never asks when the swift itself was countered", function()
            local caster = make_unit({ unit_id = "si_sw_caster7", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", PROBE, 10)
            local ally = make_immune({ unit_id = "si_sw_ally7", owner = "player1", health = 10, max_health = 10 })
            local ben = make_unit({ unit_id = "si_sw_ben7", owner = "player1", health = 3, max_health = 10 })
            give_spell("player2", "Runefold Ward", 10)

            local seen = census()
            local calls = 0
            cast_probe(ally, ben, function()
                calls = calls + 1
            end)

            assert.are.equal("swift_reaction", State.pending_decision.type)
            State.resolve_decision({ card_name = "Runefold Ward" })

            assert.are.equal(0, #seen, "a countered swift must not ask its target anything")
            assert.are.equal(1, calls)
            assert.are.equal(10, State.units[ally].health, "the countered spell must not land")
            assert.are.equal(3, State.units[ben].health)
        end)

        -- Multi-slot swift. Somber Surrender targets are POSITIONAL --
        -- {source, beneficiary, amount} -- so the walk has to visit slot 2 as
        -- well, one prompt at a time on the single decision slot, and the
        -- resolver has to receive an array whose slots are still where it left
        -- them after two suspensions.
        it("walks every unit slot SEQUENTIALLY and hands the resolver an intact array", function()
            local caster = make_unit({ unit_id = "si_sw_caster8", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Somber Surrender", 10)
            local source = make_immune({ unit_id = "si_sw_src", owner = "player1", health = 10, max_health = 10 })
            local beneficiary = make_immune({ unit_id = "si_sw_ben", owner = "player1", health = 3, max_health = 10 })

            Spells.play_spell("player1", "Somber Surrender", { source, beneficiary, "5" })

            -- Only the SOURCE prompt exists. Raising both in one tick would
            -- have clobbered the first in the single slot.
            assert.are.equal("spell_immunity", State.pending_decision.type)
            assert.are.equal(source, State.pending_decision.unit_id)
            State.resolve_decision({ ignore = false })

            assert.are.equal(beneficiary, State.pending_decision.unit_id, "slot 2 was never walked")
            State.resolve_decision({ ignore = false })

            assert.is_nil(State.pending_decision)
            assert.are.equal(5, State.units[source].health, "10 - 5")
            assert.are.equal(8, State.units[beneficiary].health, "3 + 5")
        end)

        -- game_rules.md:530 -- "Must ignore the ENTIRE effect (including being
        -- a reference point)." Somber Surrender source is the reference
        -- point for the transfer: if it ignores, the beneficiary gets nothing.
        it("voids the whole effect when a reference-point slot ignores", function()
            local caster = make_unit({ unit_id = "si_sw_caster9", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Somber Surrender", 10)
            local source = make_immune({ unit_id = "si_sw_src9", owner = "player1", health = 10, max_health = 10 })
            local beneficiary = make_unit({ unit_id = "si_sw_ben9", owner = "player1", health = 3, max_health = 10 })

            Spells.play_spell("player1", "Somber Surrender", { source, beneficiary, "5" })
            State.resolve_decision({ ignore = true })

            assert.are.equal(10, State.units[source].health, "an ignoring source takes no damage")
            assert.are.equal(3, State.units[beneficiary].health, "and nothing is transferred to the beneficiary")
            assert.is_true(holds(State.players.player1.discard, "Somber Surrender"))
        end)

        -- Echo of Sarstan hands its tail target to a NESTED play_spell, which
        -- reaches the gate under the name of the spell actually resolving.
        -- Walking those targets here too would ask the defender twice and name
        -- the wrapper -- the DELEGATING_TARGET_EFFECTS problem, on the swift
        -- side of the monkey-patch.
        -- ⚠️ ECHO OF SARSTAN IS REACTION-ONLY, so after S32 Stage D it can only
        -- be reached through its own `damage_about_to_be_dealt` window -- which
        -- is where it actually lives. Driven through `react`, the delegation
        -- under test is unchanged: Echo hands its tail target to a NESTED
        -- play_spell, and the gate must fire under the name of the spell
        -- actually resolving rather than the wrapper's.
        it("does not double-ask for a swift that delegates its targets", function()
            local caster = make_unit({ unit_id = "si_sw_eos", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Echo of Sarstan", 10)
            local victim = make_unit({ unit_id = "si_sw_eos_ally", owner = "player1", max_health = 10 })
            local enemy = make_immune({ unit_id = "si_sw_eos_enemy", owner = "player2", max_health = 10 })
            State.players.player1.deck = { "Twin Flames" }

            local seen = census()
            react("player1", "Echo of Sarstan", { "Twin Flames", enemy }, { target_id = victim })

            assert.are.same({ "Twin Flames" }, seen, "the wrapper must not ask under its own name as well")
        end)
    end)

    describe("reactive swift (_play_reactive_swift)", function()
        -- Shifting Winds redirects a declared ranged attack onto another unit
        -- within 6". game_rules.md:536 -- "Cannot redirect an attack ... to a
        -- Spell Immune unit (unless that unit allows it)."
        local function open_redirect_window()
            local attacker = make_unit({ unit_id = "si_rx_attacker", owner = "player1" })
            -- S54 R-S54-2: a redirect must be a unit the attacker could shoot,
            -- so the attacker needs a real RNG (the default 0 can shoot nothing).
            State.units[attacker].stats.rng = 20
            activate_unit(attacker)
            local defender = make_unit({ unit_id = "si_rx_defender", owner = "player2" })
            local redirect = make_immune({ unit_id = "si_rx_new", owner = "player1" })
            give_spell("player2", "Shifting Winds", 10)
            return {
                attacker = attacker,
                defender = defender,
                redirect = redirect,
                ctx = { target_id = defender, attacker_id = attacker, attack_type = "ranged" },
            }
        end

        it("offers the prompt to the redirect target before the resolver runs", function()
            local s = open_redirect_window()
            local calls = 0
            SpellsSwift.check_timing_window("attack_declared", s.ctx, function()
                calls = calls + 1
            end)

            assert.are.equal("swift_reaction", State.pending_decision.type)
            State.resolve_decision({ card_name = "Shifting Winds", targets = { s.redirect } })

            assert.is_table(State.pending_decision, "the reactive swift never asked its target")
            assert.are.equal("spell_immunity", State.pending_decision.type)
            assert.are.equal(s.redirect, State.pending_decision.unit_id)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal("Shifting Winds", State.pending_decision.context.spell_name)
            assert.is_nil(s.ctx.new_target_id, "the resolver must not have run yet")
            assert.are.equal(0, calls, "the window must not close before the target answers")
        end)

        it("voids the redirect when the target ignores, and closes the window exactly once", function()
            local s = open_redirect_window()
            local calls, final = 0, nil
            SpellsSwift.check_timing_window("attack_declared", s.ctx, function(r)
                calls = calls + 1
                final = r
            end)
            State.resolve_decision({ card_name = "Shifting Winds", targets = { s.redirect } })
            State.resolve_decision({ ignore = true })

            assert.is_nil(s.ctx.new_target_id, "an ignoring unit cannot be redirected onto")
            assert.are.equal(1, calls)
            assert.is_true(final.responded)
            assert.is_false(final.cancelled)
            -- The reactive cast still happened: card spent, echo spent.
            assert.is_true(holds(State.players.player2.discard, "Shifting Winds"))
            assert.are.equal(8, State.players.player2.echo)
        end)

        it("redirects normally when the target accepts", function()
            local s = open_redirect_window()
            SpellsSwift.check_timing_window("attack_declared", s.ctx, function() end)
            State.resolve_decision({ card_name = "Shifting Winds", targets = { s.redirect } })
            State.resolve_decision({ ignore = false })

            assert.are.equal(s.redirect, s.ctx.new_target_id)
        end)

        it("keeps the reactive window SYNCHRONOUS when the target has no skill", function()
            local s = open_redirect_window()
            -- Same window, but the redirect target is an ordinary unit.
            local plain = make_unit({ unit_id = "si_rx_plain", owner = "player1" })
            local calls = 0
            SpellsSwift.check_timing_window("attack_declared", s.ctx, function()
                calls = calls + 1
            end)
            State.resolve_decision({ card_name = "Shifting Winds", targets = { plain } })

            assert.are.equal(1, calls, "an unprompted reactive swift must close in the same tick")
            assert.is_nil(State.pending_decision)
            assert.are.equal(plain, s.ctx.new_target_id)
        end)
    end)
end)
