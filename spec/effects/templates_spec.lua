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
require("terrain")
require("phases")
require("effects.spells")
-- Required at file scope, not inside the Umbral Cloak / Ring of Time
-- before_each hooks where it used to live: `require` memoises, so only the
-- first hook run published _G.APSkills and the later tests in those describes
-- were relying on the global surviving from an earlier test.
require("effects.skills")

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

describe("Templates", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        State._decision_auto_resolver = nil
    end)

    -- Helper: create a unit, register skills, return unit_id
    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    -- Helper: set up alternating activation so player can activate
    local function allow_activation(player_key)
        State.activation_order = {
            last_player = (player_key == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
    end

    -- =========================================================
    -- Damage reduction pipeline
    -- =========================================================

    describe("damage reduction", function()
        it("Resistance reduces incoming damage by level", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Resistance", level = 2 } },
                max_health = 10,
            })
            Combat.apply_damage(uid, 5)
            assert.are.equal(7, State.units[uid].health) -- 10 - (5-2) = 7
        end)

        it("Resistance does not reduce damage below 0", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Resistance", level = 5 } },
                max_health = 10,
            })
            Combat.apply_damage(uid, 3)
            assert.are.equal(10, State.units[uid].health) -- 3-5 = -2 → 0 damage
        end)

        it("Shielded reduces damage when refreshed", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Shielded", level = 2 } },
                max_health = 10,
            })
            -- Unit is refreshed by default
            Combat.apply_damage(uid, 5)
            assert.are.equal(7, State.units[uid].health) -- 10 - (5-2) = 7
        end)

        it("Shielded has no effect when exhausted", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Shielded", level = 2 } },
                max_health = 10,
                exhausted = true,
            })
            Combat.apply_damage(uid, 5)
            assert.are.equal(5, State.units[uid].health) -- no reduction
        end)

        it("Resistance and Shielded stack", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = {
                    { name = "Resistance", level = 1 },
                    { name = "Shielded", level = 2 },
                },
                max_health = 10,
            })
            Combat.apply_damage(uid, 6)
            assert.are.equal(7, State.units[uid].health) -- 10 - (6-1-2) = 7
        end)

        it("fires on_damage_prevented when fully blocked", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Resistance", level = 5 } },
                max_health = 10,
            })
            local prevented = false
            Events.on("on_damage_prevented", function()
                prevented = true
            end)
            Combat.apply_damage(uid, 3)
            assert.is_true(prevented)
        end)

        it("Helm of Wrath conditional Resistance only at half HP", function()
            -- Simulate equipping Helm of Wrath
            local uid = make_unit({
                unit_id = "u1",
                max_health = 10,
                health = 10,
            })
            -- Register Resistance 2 with own_half_hp condition (like equip_attachment would)
            EffectRegistry.register({
                source_id = uid .. ":att:Helm of Wrath:Resistance",
                unit_id = uid,
                skill_name = "Resistance",
                level = 2,
                source_type = "relic",
                owner = "player1",
                condition = "own_half_hp",
            })
            -- At full health (10/10), condition not met
            Combat.apply_damage(uid, 3)
            assert.are.equal(7, State.units[uid].health) -- no reduction

            -- At 7/10 > half (5), still not met
            Combat.apply_damage(uid, 3)
            assert.are.equal(4, State.units[uid].health) -- no reduction

            -- At 4/10 ≤ half (5), condition met
            Combat.apply_damage(uid, 3)
            assert.are.equal(3, State.units[uid].health) -- 4 - (3-2) = 3
        end)
    end)

    -- =========================================================
    -- Graze immunity (Phasing)
    -- =========================================================

    describe("graze immunity (Phasing)", function()
        local function graze_ctx()
            return { source = "attack", source_unit_id = "atk", source_context = { attack_result = "graze" } }
        end

        it("prevents normal graze damage", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Phasing", level = 1 } },
                max_health = 10,
            })
            Combat.apply_damage(uid, 4, graze_ctx())
            assert.are.equal(10, State.units[uid].health) -- graze fully prevented
        end)

        it("does not prevent hit damage", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Phasing", level = 1 } },
                max_health = 10,
            })
            Combat.apply_damage(uid, 4, { source = "attack", source_context = { attack_result = "hit" } })
            assert.are.equal(6, State.units[uid].health) -- hit unaffected
        end)

        it("does not prevent critical graze damage", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Phasing", level = 1 } },
                max_health = 10,
            })
            -- Critical graze (nat 1) deals exactly 1; Phasing only blocks normal grazes.
            Combat.apply_damage(uid, 1, { source = "attack", source_context = { attack_result = "crit_graze" } })
            assert.are.equal(9, State.units[uid].health)
        end)

        it("only protects the bearer, not other units", function()
            make_unit({
                unit_id = "u1",
                skills = { { name = "Phasing", level = 1 } },
                max_health = 10,
            })
            local other = make_unit({ unit_id = "u2", max_health = 10 })
            Combat.apply_damage(other, 4, graze_ctx())
            assert.are.equal(6, State.units[other].health) -- no Phasing → graze lands
        end)

        -- The graze context must reach the damage pipeline on EVERY attack
        -- path, not just a unit's declared attack — retaliation, free-hit, and
        -- granted attacks all resolve through Combat.resolve_attack.
        it("prevents graze damage from a retaliation", function()
            make_unit({
                unit_id = "ret",
                owner = "player2",
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            local tgt = make_unit({
                unit_id = "tgt",
                owner = "player1",
                health = 10,
                max_health = 10,
                skills = { { name = "Phasing", level = 1 } },
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            Combat._die_override = 2 -- total 2 < def 10, not nat-1 → normal graze
            Combat.resolve_retaliation("ret", tgt, function() end)
            assert.are.equal(10, State.units[tgt].health) -- graze prevented
        end)

        it("prevents graze damage from a free-hit", function()
            make_unit({
                unit_id = "ret",
                owner = "player2",
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            local tgt = make_unit({
                unit_id = "tgt",
                owner = "player1",
                health = 10,
                max_health = 10,
                skills = { { name = "Phasing", level = 1 } },
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            Combat._die_override = 2
            Combat.resolve_retaliation("ret", tgt, function() end, "free_hit")
            assert.are.equal(10, State.units[tgt].health) -- graze prevented
        end)

        it("prevents graze damage from a granted attack", function()
            make_unit({
                unit_id = "atkr",
                owner = "player2",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            local tgt = make_unit({
                unit_id = "tgt",
                owner = "player1",
                position = { 0.5, 1, 0 }, -- within 1" melee range
                health = 10,
                max_health = 10,
                skills = { { name = "Phasing", level = 1 } },
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            -- Grant the attacker a melee attack so execute_granted_attack runs.
            State.current_activation = {
                unit_id = "atkr",
                granted_actions = { { unit_id = "atkr", action = "attack" } },
            }
            Combat._die_override = 2
            Actions.execute_granted_attack("atkr", tgt, "melee", function() end)
            assert.are.equal(10, State.units[tgt].health) -- graze prevented
        end)
    end)

    -- =========================================================
    -- Stat auras
    -- =========================================================

    describe("stat auras", function()
        it("Aura of Fear -2 ACC to enemies within 6 inches", function()
            local source = make_unit({
                unit_id = "aura_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Aura of Fear", level = 2 } },
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            assert.are.equal(3, Combat.effective_stat(enemy, "acc"))
            -- Source's own ACC should not be affected
            assert.are.equal(0, Combat.effective_stat(source, "acc"))
        end)

        it("Aura of Fear does not affect allies", function()
            make_unit({
                unit_id = "aura_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Aura of Fear", level = 2 } },
            })
            local ally = make_unit({
                unit_id = "ally1",
                owner = "player1",
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            assert.are.equal(5, Combat.effective_stat(ally, "acc"))
        end)

        it("Aura of Fear does not affect enemies beyond 6 inches", function()
            make_unit({
                unit_id = "aura_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Aura of Fear", level = 2 } },
            })
            local far_enemy = make_unit({
                unit_id = "enemy_far",
                owner = "player2",
                position = { 7, 1, 0 },
                stats = { acc = 5, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            assert.are.equal(5, Combat.effective_stat(far_enemy, "acc"))
        end)

        it("Inspire +2 ACC to other allies within 6 inches", function()
            local source = make_unit({
                unit_id = "inspire_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Inspire", level = 2 } },
                stats = { acc = 3, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            local ally = make_unit({
                unit_id = "ally1",
                owner = "player1",
                position = { 4, 1, 0 },
                stats = { acc = 3, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            assert.are.equal(5, Combat.effective_stat(ally, "acc")) -- 3+2
            -- Source does NOT get own Inspire (other_allies)
            assert.are.equal(3, Combat.effective_stat(source, "acc"))
        end)

        it("Shield Wall +1 DEF to other allies within 1 inch only", function()
            make_unit({
                unit_id = "sw_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Shield Wall", level = 1 } },
            })
            local near_ally = make_unit({
                unit_id = "near_ally",
                owner = "player1",
                position = { 0.8, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 5 },
            })
            local far_ally = make_unit({
                unit_id = "far_ally",
                owner = "player1",
                position = { 3, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 5 },
            })
            assert.are.equal(11, Combat.effective_stat(near_ally, "def")) -- 10+1
            assert.are.equal(10, Combat.effective_stat(far_ally, "def")) -- too far
        end)

        it("Aura of Fortitude +1 DEF to other allies within 6 inches", function()
            make_unit({
                unit_id = "fort_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Aura of Fortitude", level = 1 } },
            })
            local ally = make_unit({
                unit_id = "ally1",
                owner = "player1",
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 8, hp = 5 },
            })
            assert.are.equal(9, Combat.effective_stat(ally, "def")) -- 8+1
        end)

        it("aura deregisters correctly", function()
            local source = make_unit({
                unit_id = "aura_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Inspire", level = 1 } },
            })
            local ally = make_unit({
                unit_id = "ally1",
                owner = "player1",
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            assert.are.equal(6, Combat.effective_stat(ally, "acc")) -- 5+1
            EffectRegistry.deregister(source .. ":Inspire")
            assert.are.equal(5, Combat.effective_stat(ally, "acc")) -- back to base
        end)
    end)

    -- =========================================================
    -- On-activate triggers
    -- =========================================================

    describe("on-activate triggers", function()
        it("Regeneration recovers health on activation", function()
            local uid = make_unit({
                unit_id = "regen",
                owner = "player1",
                skills = { { name = "Regeneration", level = 2 } },
                max_health = 10,
                health = 6,
            })
            allow_activation("player1")
            Actions.begin_activation(uid)
            assert.are.equal(8, State.units[uid].health) -- 6+2
        end)

        it("Regeneration does not exceed max health", function()
            local uid = make_unit({
                unit_id = "regen",
                owner = "player1",
                skills = { { name = "Regeneration", level = 3 } },
                max_health = 10,
                health = 9,
            })
            allow_activation("player1")
            Actions.begin_activation(uid)
            assert.are.equal(10, State.units[uid].health) -- capped at max
        end)

        it("Decaying deals damage on activation", function()
            local uid = make_unit({
                unit_id = "decay",
                owner = "player1",
                skills = { { name = "Decaying", level = 2 } },
                max_health = 10,
            })
            allow_activation("player1")
            Actions.begin_activation(uid)
            assert.are.equal(8, State.units[uid].health) -- 10-2
        end)

        it("Dash sets dash_available flag", function()
            local uid = make_unit({
                unit_id = "dasher",
                owner = "player1",
                skills = { { name = "Dash", level = 1 } },
            })
            allow_activation("player1")
            Actions.begin_activation(uid)
            assert.is_true(State.current_activation.dash_available)
            assert.is_true(Actions.has_free_move())
        end)

        it("Single Minded sets single_minded flag", function()
            local uid = make_unit({
                unit_id = "sm",
                owner = "player1",
                skills = { { name = "Single Minded", level = 1 } },
            })
            allow_activation("player1")
            Actions.begin_activation(uid)
            assert.is_true(State.current_activation.single_minded)
        end)
    end)

    -- =========================================================
    -- On-activate auras
    -- =========================================================

    describe("on-activate auras", function()
        it("Bestow Regeneration heals allies within 6 on their activation", function()
            make_unit({
                unit_id = "bestow_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Bestow Regeneration", level = 2 } },
            })
            local ally = make_unit({
                unit_id = "ally1",
                owner = "player1",
                position = { 4, 1, 0 },
                max_health = 10,
                health = 5,
            })
            allow_activation("player1")
            Actions.begin_activation(ally)
            assert.are.equal(7, State.units[ally].health) -- 5+2
        end)

        it("Bestow Regeneration does not affect self", function()
            local src = make_unit({
                unit_id = "bestow_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Bestow Regeneration", level = 2 } },
                max_health = 10,
                health = 5,
            })
            allow_activation("player1")
            Actions.begin_activation(src)
            assert.are.equal(5, State.units[src].health) -- no self-heal
        end)

        it("Bestow Regeneration does not affect enemies", function()
            make_unit({
                unit_id = "bestow_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Bestow Regeneration", level = 2 } },
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 3, 1, 0 },
                max_health = 10,
                health = 5,
            })
            -- Enemy activates
            allow_activation("player2")
            Actions.begin_activation(enemy)
            assert.are.equal(5, State.units[enemy].health)
        end)

        it("Noxious Fumes damages enemies within 6 on their activation", function()
            make_unit({
                unit_id = "fumes_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Noxious Fumes", level = 2 } },
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 4, 1, 0 },
                max_health = 10,
            })
            allow_activation("player2")
            Actions.begin_activation(enemy)
            assert.are.equal(8, State.units[enemy].health) -- 10-2
        end)

        it("Noxious Fumes does not affect allies", function()
            local src = make_unit({
                unit_id = "fumes_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Noxious Fumes", level = 2 } },
                max_health = 10,
            })
            allow_activation("player1")
            Actions.begin_activation(src)
            assert.are.equal(10, State.units[src].health)
        end)

        it("Dire damages engaged enemies on their activation", function()
            local dire_unit = make_unit({
                unit_id = "dire_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Dire", level = 3 } },
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 10,
            })
            -- Establish engagement
            Engagement.update()
            assert.is_true(Engagement.is_engaged_with(dire_unit, enemy))

            allow_activation("player2")
            Actions.begin_activation(enemy)
            assert.are.equal(7, State.units[enemy].health) -- 10-3
        end)

        it("Dire does not trigger if not engaged", function()
            make_unit({
                unit_id = "dire_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Dire", level = 3 } },
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 5, 1, 0 }, -- beyond engagement range
                max_health = 10,
            })
            Engagement.update()
            allow_activation("player2")
            Actions.begin_activation(enemy)
            assert.are.equal(10, State.units[enemy].health)
        end)

        it("Draining Presence caps AP to 1 for engaged enemies", function()
            make_unit({
                unit_id = "drain_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Draining Presence", level = 1 } },
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 10,
            })
            Engagement.update()
            allow_activation("player2")
            Actions.begin_activation(enemy)
            assert.are.equal(1, State.current_activation.ap)
        end)
    end)

    -- =========================================================
    -- On-defeat triggers
    -- =========================================================

    describe("on-defeat triggers", function()
        it("Death Throes deals damage to all units within 3 inches", function()
            local doomed = make_unit({
                unit_id = "doomed",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Death Throes", level = 4 } },
                max_health = 10,
                health = 1,
            })
            local nearby_ally = make_unit({
                unit_id = "ally1",
                owner = "player1",
                position = { 2, 1, 0 },
                max_health = 10,
            })
            local nearby_enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 2.5, 1, 0 },
                max_health = 10,
            })
            local far_unit = make_unit({
                unit_id = "far1",
                owner = "player2",
                position = { 5, 1, 0 },
                max_health = 10,
            })
            -- Kill the doomed unit
            Combat.apply_damage(doomed, 10)
            Combat.process_defeat(doomed, "enemy1")
            -- Nearby units take 4 damage (Death Throes 4)
            assert.are.equal(6, State.units[nearby_ally].health)
            assert.are.equal(6, State.units[nearby_enemy].health)
            -- Far unit unaffected
            assert.are.equal(10, State.units[far_unit].health)
        end)

        -- =====================================================
        -- Jinx — "When this unit is defeated, each opponent discards a card."
        --
        -- The card names no chooser and grants no "may", so the OPPONENT
        -- picks (from their own hand) and the discard is MANDATORY. The old
        -- engine did `table.remove(hand)` with NO index: it silently took
        -- whatever the hand array happened to end with, with no prompt at all
        -- -- not random, not chosen.
        --
        -- Every assertion below is about the REACTION (a decision raised on
        -- the opponent's seat, the flow suspended behind it), never merely
        -- "a card left the hand" -- that held with the bug present.
        -- =====================================================
        describe("Jinx", function()
            local probe

            before_each(function()
                probe = { completed = 0, advanced = 0 }
                State.players.player2.hand = { "Card A", "Card B", "Card C" }
                State.players.player2.discard = {}
            end)

            ---Create a Jinx bearer and kill it through the ASYNC defeat
            ---pipeline -- process_defeat WITH an on_complete, the shape a real
            ---attack uses and the only one that seeds data.continuations.
            ---
            ---A priority-4 on_unit_defeated probe pushes a counting
            ---continuation BEHIND Jinx's (Templates registers on_defeat
            ---handlers at priority 3), so `probe.advanced` counts how many
            ---times the drain advanced past Jinx's entry directly, rather than
            ---inferring it from on_complete.
            ---@param uid? string
            ---@return string unit_id
            local function kill_bearer(uid)
                uid = uid or "jinx_unit"
                local doomed = make_unit({
                    unit_id = uid,
                    owner = "player1",
                    card_name = "Tragedy of Greed",
                    position = { 0, 1, 0 },
                    skills = { { name = "Jinx", level = 1 } },
                    max_health = 10,
                    health = 1,
                })
                Events.on("on_unit_defeated", function(data)
                    if data.continuations then
                        table.insert(data.continuations, function(done)
                            probe.advanced = probe.advanced + 1
                            done()
                        end)
                    end
                end, { source_id = "test:jinx_drain_probe", priority = 4 })
                Combat.apply_damage(doomed, 10)
                Combat.process_defeat(doomed, "enemy_killer", function()
                    probe.completed = probe.completed + 1
                end)
                return doomed
            end

            it("raises a jinx_discard decision on the OPPONENT's seat", function()
                kill_bearer()
                local d = State.pending_decision
                assert.is_not_nil(d, "no prompt at all -- the old code just took hand[#hand]")
                assert.are.equal("jinx_discard", d.type)
                assert.are.equal("player2", d.player_key, "the player DOING the discarding is the one who chooses")
                assert.are.same({ "Card A", "Card B", "Card C" }, d.context.hand, "their whole hand is offered")
                assert.are.equal("Tragedy of Greed", d.context.source_label)
            end)

            it("leaves the hand untouched while the prompt is open", function()
                kill_bearer()
                assert.are.equal("jinx_discard", State.pending_decision and State.pending_decision.type)
                assert.are.same(
                    { "Card A", "Card B", "Card C" },
                    State.players.player2.hand,
                    "the pick must WAIT -- nothing may be discarded behind an open prompt"
                )
                assert.are.same({}, State.players.player2.discard)
                assert.are.equal(0, probe.completed, "the defeat is suspended on the answer")
                assert.are.equal(0, probe.advanced)
            end)

            it("discards the card the opponent PICKED, not the last one in hand", function()
                kill_bearer()
                -- Slot 2. "Card C" is last, so a spec that picked the last
                -- card could not tell this fix from the bug it replaces.
                State.resolve_decision({ card_name = "Card B" })
                assert.are.same({ "Card A", "Card C" }, State.players.player2.hand)
                assert.are.same({ "Card B" }, State.players.player2.discard)
                assert.are.equal(1, probe.advanced, "the drain advanced exactly once")
                assert.are.equal(1, probe.completed)
                assert.is_nil(State.pending_decision, "no residue: pending_decision")
                assert.are.equal(0, #State._decision_queue, "no residue: decision queue")
            end)

            it("refusal still discards exactly one card and the defeat pipeline completes", function()
                -- A UI hook that cannot render this prompt -- the established
                -- way to reach the on_refused contract at engine level (Call
                -- the Fallen / Death's Whisper use the same shape).
                --
                -- `raised` is load-bearing: the fallback discards the LAST
                -- card, which is byte-identical to what the old bug did
                -- unconditionally. Without counting the raise, this spec would
                -- pass just as happily against `table.remove(hand)`.
                local raised = 0
                State._on_pending_decision = function(d)
                    if d.type == "jinx_discard" then
                        raised = raised + 1
                        error("UI hook blew up rendering the jinx_discard prompt")
                    end
                end
                kill_bearer()
                State._on_pending_decision = nil

                assert.are.equal(1, raised, "the prompt was genuinely raised, then refused -- not skipped")
                assert.are.same(
                    { "Card A", "Card B" },
                    State.players.player2.hand,
                    "MANDATORY -- a refused prompt still costs a card, it just stops being a choice"
                )
                assert.are.same(
                    { "Card C" },
                    State.players.player2.discard,
                    "with no pick, the fallback is the last card (the pre-choice behaviour)"
                )
                assert.are.equal(1, probe.advanced, "the drain advanced EXACTLY once on the refusal path")
                assert.are.equal(1, probe.completed, "on_complete fired exactly once")
                assert.is_nil(State.units["jinx_unit"], "the defeat still finalized")
                assert.is_nil(State.pending_decision, "no residue: pending_decision")
                assert.are.equal(0, #State._decision_queue, "no residue: decision queue")
                assert.is_false(State._draining_decision_queue, "no residue: drain latch")
            end)

            it("an opponent with an empty hand discards nothing and does not stall", function()
                State.players.player2.hand = {}
                kill_bearer()
                assert.is_nil(State.pending_decision, "nothing to choose between -- no prompt is raised")
                assert.are.same({}, State.players.player2.hand)
                assert.are.same({}, State.players.player2.discard)
                assert.are.equal(1, probe.advanced, "the drain advanced anyway -- an empty hand is not a stall")
                assert.are.equal(1, probe.completed)
                assert.is_nil(State.units["jinx_unit"], "the defeat still finalized")
            end)

            it("revalidate drops a stale entry through the REAL drain, without stranding it", function()
                -- _drain_decision_queue calls revalidate on a POPPED,
                -- not-yet-promoted entry -- it never calls it on the live entry
                -- sitting in State.pending_decision. Calling
                -- entry.revalidate(entry) by hand on an already-promoted entry
                -- (what this spec used to do) exercises a shape production
                -- never produces, so it could not tell a working drop path from
                -- a broken one. Occupy the slot first: with a decision already
                -- live, enqueue_decision queues Jinx WITHOUT promoting it, and
                -- the revalidate below runs exactly where it really runs.
                State.set_pending_decision({ type = "test_blocker", callback = function() end })
                kill_bearer()
                assert.are.equal(
                    "test_blocker",
                    State.pending_decision and State.pending_decision.type,
                    "precondition: the slot was busy, so Jinx queued behind it instead of promoting"
                )
                assert.are.equal(1, #State._decision_queue, "Jinx is on the QUEUE, not on screen")
                assert.are.equal(0, probe.advanced, "the defeat is suspended on the queued entry")

                -- The hand empties between the enqueue and the promotion (some
                -- other effect discarded it all).
                State.players.player2.hand = {}
                -- Releasing the slot is what drives the drain: pop -> revalidate
                -- -> false -> silent drop. Nothing here touches revalidate
                -- directly.
                State.resolve_decision(nil)

                assert.is_nil(State.pending_decision, "the stale entry was dropped, never shown")
                assert.are.equal(0, #State._decision_queue)
                assert.are.same({}, State.players.player2.discard, "an empty hand costs nothing")
                assert.are.equal(1, probe.advanced, "the drain's silent-drop path does not complete for us")
                assert.are.equal(1, probe.completed)
                assert.is_nil(State.units["jinx_unit"], "the defeat still finalized")
            end)

            -- G2: the entry is raised with State.enqueue_decision, not a plain
            -- State.set_pending_decision. Nothing else in the suite pins that
            -- choice -- swap the call and every other Jinx spec stays green,
            -- because they all either answer the prompt or refuse it by hand.
            -- The difference only shows when something DISPLACES a live entry:
            -- state.lua fires on_refused for `_queued` entries alone (the flag
            -- enqueue_decision stamps), so a plain-raised Jinx would be dropped
            -- with no chain-back at all -- done() never runs, the defeat drain
            -- stalls forever, and no card is discarded even though the effect
            -- is mandatory.
            it("a displaced ASYNC prompt refuses through the queue contract instead of stalling", function()
                kill_bearer()
                assert.are.equal("jinx_discard", State.pending_decision and State.pending_decision.type)

                -- Some unrelated flow raises its own prompt over ours.
                State.set_pending_decision({ type = "test_displacer", callback = function() end })

                assert.are.equal("test_displacer", State.pending_decision and State.pending_decision.type)
                assert.are.equal(
                    0,
                    #State._decision_queue,
                    "the ASYNC path must NOT opt into rescue_on_clobber -- the defeat is suspended behind it"
                )
                assert.are.same(
                    { "Card C" },
                    State.players.player2.discard,
                    "mandatory: a displaced pick still costs the fallback card"
                )
                assert.are.equal(1, probe.advanced, "the defeat drain advanced -- a plain raise would have stranded it")
                assert.are.equal(1, probe.completed)
                assert.is_nil(State.units["jinx_unit"], "the defeat finalized")
            end)

            it("the terminal is one-shot: a refused entry that also resolves cannot discard twice", function()
                kill_bearer()
                local entry = State.pending_decision
                assert.is_not_nil(entry)

                entry.on_refused(entry)
                assert.are.equal(1, probe.advanced)
                assert.are.same({ "Card C" }, State.players.player2.discard)

                -- A second refusal, a late revalidate and a late callback are
                -- all no-ops: a second done() would re-advance
                -- process_defeat's drain (running the next continuation AND
                -- _finalize_defeat again), and a second discard would cost the
                -- opponent a card they were never asked for.
                entry.on_refused(entry)
                entry.revalidate(entry)
                entry.callback({ card_name = "Card A" })
                assert.are.equal(1, probe.advanced, "done() must not re-advance the drain")
                assert.are.same({ "Card C" }, State.players.player2.discard, "the opponent loses ONE card, not three")
            end)

            ---Kill a Jinx bearer through the SYNC pipeline: 2-arg
            ---process_defeat, no on_complete, so data.continuations is nil and
            ---the handler takes its sync branch.
            ---@param uid string
            ---@return string unit_id
            local function kill_bearer_sync(uid)
                local doomed = make_unit({
                    unit_id = uid,
                    owner = "player1",
                    card_name = "Tragedy of Greed",
                    position = { 0, 1, 0 },
                    skills = { { name = "Jinx", level = 1 } },
                    max_health = 10,
                    health = 1,
                })
                Combat.apply_damage(doomed, 10)
                Combat.process_defeat(doomed, "enemy_killer")
                return doomed
            end

            it("still prompts on the SYNC defeat path (2-arg process_defeat)", function()
                -- No on_complete means no continuations channel, so there is
                -- no drain to hold open -- but the opponent must still choose.
                kill_bearer_sync("jinx_sync")
                assert.are.equal("jinx_discard", State.pending_decision and State.pending_decision.type)
                State.resolve_decision({ card_name = "Card A" })
                assert.are.same({ "Card B", "Card C" }, State.players.player2.hand)
                assert.are.same({ "Card A" }, State.players.player2.discard)
            end)

            -- The spec above, on its own, certified the broken half of this
            -- feature: it resolved the prompt with NOTHING in between, and no
            -- real 2-arg call site produces that gap. Every one of them returns
            -- into a tail that immediately raises its own prompt with a plain
            -- State.set_pending_decision -- terrain.lua's Hazardous kill at
            -- activation start is the proven one: _finalize_defeat nils
            -- State.current_activation, Phases._action_activate takes its
            -- "the activation vanished" branch (which sits AHEAD of the
            -- `if State.pending_decision then return` guard) and walks into
            -- _prompt_activate. Before rescue_on_clobber, that displacement
            -- refused the entry into finish_with(nil) and the engine took
            -- hand[#hand] -- the pre-choice behaviour, with a pick panel that
            -- flashed for one tick and could never be answered.
            it("SYNC path: the caller's own next prompt cannot steal the pick", function()
                local raised = {}
                State._on_pending_decision = function(d)
                    table.insert(raised, d.type)
                end
                kill_bearer_sync("jinx_sync_displaced")
                assert.are.equal("jinx_discard", State.pending_decision and State.pending_decision.type)

                -- The caller's tail, one statement after process_defeat returns.
                State.set_pending_decision({ type = "test_caller_tail", callback = function() end })
                State._on_pending_decision = nil

                assert.are.same({ "jinx_discard", "test_caller_tail" }, raised, "both prompts were genuinely raised")
                assert.are.same(
                    { "Card A", "Card B", "Card C" },
                    State.players.player2.hand,
                    "the pick was NOT stolen -- nothing may be discarded until the opponent answers"
                )
                assert.are.same({}, State.players.player2.discard)
                assert.are.equal(1, #State._decision_queue, "the displaced entry was rescued to the HEAD of the queue")
                assert.are.equal("jinx_discard", State._decision_queue[1].type)

                -- The displacer resolves; the rescued prompt comes back, and it
                -- is answerable -- with the opponent's own choice, not the last
                -- card, which is what makes this different from the fallback.
                State.resolve_decision(nil)
                assert.are.equal(
                    "jinx_discard",
                    State.pending_decision and State.pending_decision.type,
                    "the prompt resurfaced once the slot freed up"
                )
                State.resolve_decision({ card_name = "Card A" })
                assert.are.same({ "Card B", "Card C" }, State.players.player2.hand)
                assert.are.same(
                    { "Card A" },
                    State.players.player2.discard,
                    "the PICKED card -- 'Card C' here would mean the fallback fired"
                )
                assert.is_nil(State.pending_decision, "no residue: pending_decision")
                assert.are.equal(0, #State._decision_queue, "no residue: decision queue")
            end)

            it("SYNC path: a rescued entry whose hand emptied meanwhile costs nothing", function()
                kill_bearer_sync("jinx_sync_stale")
                State.set_pending_decision({ type = "test_caller_tail", callback = function() end })
                assert.are.equal(1, #State._decision_queue)

                -- Rescue re-runs revalidate on the way back in, and again at the
                -- next promotion. Both must see an empty hand and drop cleanly
                -- rather than promoting an unanswerable pick panel.
                State.players.player2.hand = {}
                State.resolve_decision(nil)

                assert.is_nil(State.pending_decision, "no prompt with nothing to pick")
                assert.are.equal(0, #State._decision_queue)
                assert.are.same({}, State.players.player2.discard)
            end)

            -- The logical discard alone leaves the physical card sitting in
            -- the opponent's hand zone. The on_card_discarded event Jinx fires
            -- has exactly one listener, Bridge._on_card_discarded_reactive_
            -- swift, which returns immediately unless source ==
            -- "reactive_swift" — so nothing ever moved the card. Demonstrated
            -- live 2026-08-03: after a Jinx defeat the hand read logical 0 /
            -- physical 1.
            it("moves the opponent's PHYSICAL card too, for the card they picked", function()
                local moved = {}
                local orig_bridge = _G.Bridge
                _G.Bridge = {
                    discard_hand_card_by_name = function(player_key, card_name)
                        table.insert(moved, { player_key = player_key, card_name = card_name })
                        return true
                    end,
                }
                kill_bearer("jinx_phys")
                State.resolve_decision({ card_name = "Card B" })
                _G.Bridge = orig_bridge
                assert.are.equal(1, #moved, "the physical card must be dispatched to the discard pile")
                assert.are.equal("player2", moved[1].player_key)
                assert.are.equal("Card B", moved[1].card_name, "the same card the engine removed from hand")
            end)

            it("a throwing physical mirror cannot strand the drain", function()
                -- G1: the terminal runs no matter what the discard does.
                local orig_bridge = _G.Bridge
                _G.Bridge = {
                    discard_hand_card_by_name = function()
                        error("Bridge blew up moving the physical card")
                    end,
                }
                kill_bearer("jinx_throw")
                State.resolve_decision({ card_name = "Card B" })
                _G.Bridge = orig_bridge
                assert.are.equal(1, probe.advanced, "the drain advanced despite the throw")
                assert.are.equal(1, probe.completed)
                assert.is_nil(State.units["jinx_throw"], "the defeat still finalized")
            end)
        end)

        it("Martyr's Blessing heals allies within 3 inches", function()
            local martyr = make_unit({
                unit_id = "martyr",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Martyr's Blessing", level = 5 } },
                max_health = 10,
                health = 1,
            })
            local ally = make_unit({
                unit_id = "ally1",
                owner = "player1",
                position = { 2, 1, 0 },
                max_health = 10,
                health = 3,
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 2, 1, 0 },
                max_health = 10,
                health = 3,
            })
            Combat.apply_damage(martyr, 10)
            Combat.process_defeat(martyr, "enemy1")
            assert.are.equal(8, State.units[ally].health) -- 3+5
            assert.are.equal(3, State.units[enemy].health) -- enemy not healed
        end)
    end)

    -- =========================================================
    -- Death Throes on-defeat AoE routed through the async
    -- process_defeat → a neighbor's Persist / Protection. When the
    -- defeat carries an on_complete the AoE flows through
    -- apply_damage_seq (seeding the continuations table per target),
    -- so a non-active neighbor's survive-prompt can fire. The 2-arg
    -- path keeps the bare-loop fallback (covered by "on-defeat
    -- triggers" above).
    -- =========================================================

    describe("Death Throes async on-defeat AoE (Persist routing)", function()
        it("routes the AoE through a neighbor's Persist (survives at 1 HP, exhausts)", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local doomed = make_unit({
                unit_id = "dt_doomed",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Death Throes", level = 4 } },
                max_health = 10,
                health = 0,
            })
            local persister = make_unit({
                unit_id = "dt_persist",
                owner = "player2",
                position = { 2, 1, 0 },
                max_health = 4, -- Death Throes 4 is otherwise lethal
                skills = { { name = "Persist", level = 1 } },
            })
            local completed = false
            Combat.process_defeat(doomed, "killer", function()
                completed = true
            end)
            assert.is_true(completed, "the defeat's on_complete must fire after the AoE resolves")
            assert.is_truthy(State.units[persister], "the Persist neighbor must survive the on-defeat AoE")
            assert.are.equal(1, State.units[persister].health)
            assert.is_true(State.units[persister].exhausted)
            State._decision_auto_resolver = nil
        end)

        -- 2026-08-03 second re-audit Item 1: measures c3 on the THIRD of
        -- combat.lua's three continuation drains, on_unit_defeated
        -- (combat.lua:1079/process_defeat), via a REAL raiser chain rather
        -- than a simulated harness: Death Throes' on-defeat AoE is itself a
        -- continuation on this drain (effects/templates.lua's
        -- _create_on_defeat_handler, routed through apply_damage_seq), and
        -- the neighbor's Persist prompt (a nested on_damage_about_to_be_
        -- dealt continuation, one level deeper) is what the render failure
        -- targets. process_defeat's own on_complete callback IS this
        -- drain's "c3" -- it must fire exactly once.
        it(
            "a render failure on a neighbor's Persist prompt still completes the on-defeat AoE exactly once "
                .. "(process_defeat's on_complete), and that neighbor dies instead of persisting",
            function()
                State._on_pending_decision = function(d)
                    if d.type == "persist" then
                        error("UI hook blew up rendering the persist prompt")
                    end
                end
                local doomed = make_unit({
                    unit_id = "dt_doomed_refused",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    skills = { { name = "Death Throes", level = 4 } },
                    max_health = 10,
                    health = 0,
                })
                local persister = make_unit({
                    unit_id = "dt_persist_refused",
                    owner = "player2",
                    position = { 2, 1, 0 },
                    max_health = 4, -- Death Throes 4 is otherwise lethal
                    skills = { { name = "Persist", level = 1 } },
                })
                local completed = 0
                Combat.process_defeat(doomed, "killer", function()
                    completed = completed + 1
                end)

                assert.are.equal(1, completed, "on_complete must fire exactly once")
                assert.is_nil(State.pending_decision)
                assert.is_nil(State.units[persister], "no on_refused undo -- the neighbor dies, same as answering No")
                State._on_pending_decision = nil
            end
        )

        it("prompts two Persist neighbors one at a time (single decision slot)", function()
            local doomed = make_unit({
                unit_id = "dt_doomed2",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Death Throes", level = 4 } },
                max_health = 10,
                health = 0,
            })
            local p1 = make_unit({
                unit_id = "dt_p1",
                owner = "player2",
                position = { 1.5, 1, 0 },
                max_health = 4,
                skills = { { name = "Persist", level = 1 } },
            })
            local p2 = make_unit({
                unit_id = "dt_p2",
                owner = "player2",
                position = { 2, 1, 0 },
                max_health = 4,
                skills = { { name = "Persist", level = 1 } },
            })
            local completed = false
            Combat.process_defeat(doomed, "killer", function()
                completed = true
            end)
            -- First neighbor's prompt is pending; second not yet resolved.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("persist", State.pending_decision.type)
            local first = State.pending_decision.unit_id
            assert.is_false(completed)
            State.resolve_decision({ persist = true })
            -- Second neighbor's prompt only now appears.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("persist", State.pending_decision.type)
            assert.are_not.equal(first, State.pending_decision.unit_id)
            assert.is_false(completed)
            State.resolve_decision({ persist = true })
            assert.is_true(completed)
            assert.are.equal(1, State.units[p1].health)
            assert.are.equal(1, State.units[p2].health)
            assert.is_true(State.units[p1].exhausted)
            assert.is_true(State.units[p2].exhausted)
        end)

        it("stays synchronous when no neighbor has Persist (no pending decision)", function()
            local doomed = make_unit({
                unit_id = "dt_doomed3",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Death Throes", level = 4 } },
                max_health = 10,
                health = 0,
            })
            local plain = make_unit({
                unit_id = "dt_plain",
                owner = "player2",
                position = { 2, 1, 0 },
                max_health = 10,
            })
            local completed = false
            Combat.process_defeat(doomed, "killer", function()
                completed = true
            end)
            assert.is_nil(State.pending_decision, "no coverage → no deferred prompt")
            assert.is_true(completed)
            assert.are.equal(6, State.units[plain].health) -- 10 - 4
        end)

        it("survives a nested chain X→Y→Z where Z has Persist (no deadlock)", function()
            -- X(DT) dies → kills Y(DT) → Y's AoE reaches Z(Persist), which
            -- survives at 1 HP. Y's AoE also re-touches the still-present dying
            -- X (Death Throes is fixed-range and symmetric, so a DT-kills-DT pair
            -- is always mutual); process_defeat's re-entrancy guard makes that
            -- re-touch a no-op instead of an infinite re-defeat. X is far enough
            -- that its own AoE never reaches Z.
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local x = make_unit({
                unit_id = "dtn_x",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Death Throes", level = 4 } },
                max_health = 10,
                health = 0,
            })
            local y = make_unit({
                unit_id = "dtn_y",
                owner = "player2",
                position = { 2.5, 1, 0 }, -- within 3 of X (killed) and of Z
                skills = { { name = "Death Throes", level = 4 } },
                max_health = 4,
            })
            local z = make_unit({
                unit_id = "dtn_z",
                owner = "player1",
                position = { 5, 1, 0 }, -- within 3 of Y, but 5 from X (out of X's AoE)
                max_health = 4,
                skills = { { name = "Persist", level = 1 } },
            })
            local completed = 0
            Combat.process_defeat(x, "killer", function()
                completed = completed + 1
            end)
            assert.are.equal(1, completed, "on_complete must fire exactly once")
            assert.is_nil(State.units[x], "X is removed")
            assert.is_nil(State.units[y], "Y is removed")
            assert.is_truthy(State.units[z], "Z survives via Persist")
            assert.are.equal(1, State.units[z].health)
            assert.is_true(State.units[z].exhausted)
            assert.is_nil(State.pending_decision, "no orphaned decision")
            State._decision_auto_resolver = nil
        end)

        it("2-arg process_defeat keeps Death Throes sync (no Persist prompt, neighbor dies)", function()
            -- The fire-and-forget defeat sites kept synchronous on purpose
            -- (Essence Burst, Divine Retribution, Dreadful Command, on-activate
            -- aura damage, bare on-attack fallbacks, Overwatch, Trapjaw Chain,
            -- reactive swift) all call process_defeat 2-arg. That path takes the
            -- bare-loop fallback, so a Death-Throes AoE never opens a neighbor's
            -- Persist prompt — the documented coverage boundary. This pins the
            -- shared invariant: no prompt is raised, and the neighbor dies.
            local decided = false
            State._decision_auto_resolver = function()
                decided = true
                return { persist = true }
            end
            local doomed = make_unit({
                unit_id = "dt_sync_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Death Throes", level = 4 } },
                max_health = 10,
                health = 0,
            })
            local persister = make_unit({
                unit_id = "dt_sync_persist",
                owner = "player2",
                position = { 2, 1, 0 },
                max_health = 4,
                skills = { { name = "Persist", level = 1 } },
            })
            Combat.process_defeat(doomed, "killer") -- 2-arg: sync fallback
            assert.is_false(decided, "a 2-arg defeat must not raise a Persist prompt")
            assert.is_nil(State.pending_decision)
            assert.is_nil(State.units[persister], "Persist cannot fire on the sync fallback; neighbor dies")
            State._decision_auto_resolver = nil
        end)

        it("does not double-run finalize (discard/mastery) when the async on_complete throws", function()
            -- _finalize_defeat is reached from INSIDE the continuation drain's
            -- pcall (the AoE continuation resolves synchronously and chains
            -- forward into _finalize → on_complete). If the caller's on_complete
            -- (a non-pcall'd on_attack_resolved / on_retaliation_resolved handler,
            -- or a heavy live Bridge/Endgame call) throws, the drain catches it
            -- and re-advances — so _finalize_defeat MUST be idempotent or the card
            -- is discarded twice and mastery double-awarded. Regression for the
            -- bug the async refactor introduced (the synchronous path could not
            -- double-run because _finalize ran inline, not inside a pcall'd drain).
            local doomed = make_unit({
                unit_id = "dt_throw_src",
                owner = "player1",
                card_name = "Akhenzan Shieldmage", -- echo_cost 7
                position = { 0, 1, 0 },
                skills = { { name = "Death Throes", level = 4 } },
                max_health = 10,
                health = 0,
            })
            -- A no-Persist bystander in the AoE so the continuation resolves
            -- synchronously and the drain advances into _finalize_defeat.
            make_unit({
                unit_id = "dt_throw_bystander",
                owner = "player2",
                position = { 2, 1, 0 },
                max_health = 10,
                health = 10,
            })
            State.players.player1.discard = {}
            State.players.player2.mastery = 0
            -- on_complete throws after the drain advanced into _finalize_defeat.
            pcall(Combat.process_defeat, doomed, "killer", function()
                error("boom from on_complete")
            end)
            local count = 0
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Akhenzan Shieldmage" then
                    count = count + 1
                end
            end
            assert.are.equal(1, count, "doomed card discarded exactly once despite the throw")
            assert.are.equal(7, State.players.player2.mastery, "mastery awarded exactly once")
        end)
    end)

    -- =========================================================
    -- On-attack-resolved triggers
    -- =========================================================

    describe("on-attack-resolved triggers", function()
        it("Cleave grants free melee attack on melee defeat", function()
            local attacker = make_unit({
                unit_id = "cleaver",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Cleave", level = 1 } },
                stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 1,
                health = 1,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 20 -- crit hit, guaranteed kill
            -- S132: July 2026 FAQ p27, CLEAVE: "The unit must perform their free
            -- attack action immediately after defeating said enemy." -- the grant
            -- is spent inside the attack (no enemy left: lost), never banked.
            local granted = 0
            Events.on("on_free_action_granted", function(d)
                if d.source == "Cleave" then
                    granted = granted + 1
                end
            end, { source_id = "s132_cleave_spy", priority = 1 })
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            Events.off("s132_cleave_spy")
            assert.are.equal(1, granted)
            assert.is_not_true(State.current_activation.free_melee_attack)
        end)

        it("Cleave does not trigger on ranged kill", function()
            local attacker = make_unit({
                unit_id = "cleaver",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Cleave", level = 1 } },
                stats = { acc = 20, pow = "10/5", rng = 12, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 5, 1, 0 },
                max_health = 1,
                health = 1,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 20
            Actions.perform_attack(attacker, "target1", "ranged", function() end)
            assert.is_false(State.current_activation.free_melee_attack)
        end)

        it("Hit and Run grants free move on any defeat", function()
            local attacker = make_unit({
                unit_id = "hnr",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Hit and Run", level = 1 } },
                stats = { acc = 20, pow = "10/5", rng = 12, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 5, 1, 0 },
                max_health = 1,
                health = 1,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 20
            Actions.perform_attack(attacker, "target1", "ranged", function() end)
            -- S130 amended: offered at the defeat, not banked (SKILL_DB "Whenever
            -- this unit defeats an enemy, it may perform a free move."; July 2026
            -- FAQ p34 ONSLAUGHT + HIT AND RUN). See spec/s130 HR.
            assert.are.equal("action_granted_move", State.pending_decision and State.pending_decision.type)
            assert.is_not_true(State.current_activation.free_move)
        end)

        it("Energy Drain recovers health on hit dealing damage", function()
            local attacker = make_unit({
                unit_id = "drain",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Energy Drain", level = 2 } },
                stats = { acc = 20, pow = "5/2", rng = 0, spd = 4, def = 3, hp = 10 },
                max_health = 10,
                health = 5,
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 20,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 20 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 15 -- hit
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.are.equal(7, State.units[attacker].health) -- 5+2
        end)

        it("Energy Drain does not trigger on graze", function()
            local attacker = make_unit({
                unit_id = "drain",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Energy Drain", level = 2 } },
                stats = { acc = 0, pow = "5/2", rng = 0, spd = 4, def = 3, hp = 10 },
                max_health = 10,
                health = 5,
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 20,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 20, hp = 20 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 5 -- graze (5+0 < 20)
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.are.equal(5, State.units[attacker].health) -- no recovery
        end)

        it("Devastate deals extra damage on critical hit", function()
            local attacker = make_unit({
                unit_id = "dev",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Devastate", level = 3 } },
                stats = { acc = 0, pow = "5/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 20,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 20 -- crit hit: 5+2=7 damage + 3 Devastate bonus
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.are.equal(10, State.units["target1"].health) -- 20 - 7 - 3 = 10
        end)

        it("Devastate bonus_damage triggers the defender's Persist (survive at 1 HP)", function()
            -- Same setup as "Devastate defeats a target" below, but the defender
            -- has Persist. The bonus now routes through the attack's continuations
            -- queue, so the (non-active) defender's Persist fires on the lethal
            -- bonus blow → survive at 1 instead of being defeated.
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local attacker = make_unit({
                unit_id = "dev",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Devastate", level = 3 } },
                stats = { acc = 0, pow = "5/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            local defender = make_unit({
                unit_id = "dev_persist",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 20,
                health = 9, -- survives the 7 crit, but 7 + 3 Devastate would defeat
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
                skills = { { name = "Persist", level = 1 } },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 20 -- crit: 7 primary (survives), then +3 bonus (lethal)
            Actions.perform_attack(attacker, defender, "melee", function() end)
            assert.is_not_nil(State.units[defender], "defender survived via Persist")
            assert.are.equal(1, State.units[defender].health)
            Combat._die_override = nil
            State._decision_auto_resolver = nil
        end)

        it("Devastate does not trigger on normal hit", function()
            local attacker = make_unit({
                unit_id = "dev",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Devastate", level = 3 } },
                stats = { acc = 20, pow = "5/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 20,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 10 -- normal hit: 10+20=30 >= 3 → hit, 5 damage
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.are.equal(15, State.units["target1"].health) -- 20-5, no Devastate
        end)

        it("Rend deals extra damage on second melee hit vs same target", function()
            local attacker = make_unit({
                unit_id = "rend",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Rend", level = 3 } },
                stats = { acc = 20, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 30,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 30 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)

            -- First melee hit: no Rend
            Combat._die_override = 10 -- hit
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.are.equal(27, State.units["target1"].health) -- 30-3

            -- Need more AP for second attack
            State.current_activation.ap = 1

            -- Second melee hit: Rend triggers (+3 bonus)
            Combat._die_override = 10 -- hit
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.are.equal(21, State.units["target1"].health) -- 27 - 3 - 3
        end)

        it("Rend does not trigger on first hit", function()
            local attacker = make_unit({
                unit_id = "rend",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Rend", level = 5 } },
                stats = { acc = 20, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 20,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 10
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.are.equal(17, State.units["target1"].health) -- 20-3, no Rend
        end)

        it("Counterattack triggers retaliation on hit against self", function()
            make_unit({
                unit_id = "attacker1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 20, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            local defender = make_unit({
                unit_id = "counter_unit",
                owner = "player2",
                position = { 0.5, 1, 0 },
                skills = { { name = "Counterattack", level = 1 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
                max_health = 20,
            })
            allow_activation("player1")
            Actions.begin_activation("attacker1")
            -- attacker hits defender, Counterattack retaliates
            Combat._die_override = 15 -- hit (15+20=35 >= 3)
            -- The retaliation die roll also needs an override
            local retaliation_happened = false
            local orig_resolve = Combat.resolve_retaliation
            Combat.resolve_retaliation = function(_retaliator_id, _target_id, callback)
                retaliation_happened = true
                if callback then
                    callback(nil)
                end
            end
            Actions.perform_attack("attacker1", defender, "melee", function() end)
            Combat.resolve_retaliation = orig_resolve
            assert.is_true(retaliation_happened)
        end)

        it("Riposte triggers retaliation on graze against self", function()
            make_unit({
                unit_id = "attacker1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            local defender = make_unit({
                unit_id = "riposte_unit",
                owner = "player2",
                position = { 0.5, 1, 0 },
                skills = { { name = "Riposte", level = 1 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 20, hp = 20 },
                max_health = 20,
            })
            allow_activation("player1")
            Actions.begin_activation("attacker1")
            local retaliation_happened = false
            local orig_resolve = Combat.resolve_retaliation
            Combat.resolve_retaliation = function(_retaliator_id, _target_id, callback)
                retaliation_happened = true
                if callback then
                    callback(nil)
                end
            end
            Combat._die_override = 5 -- graze (5+0=5 < 20)
            Actions.perform_attack("attacker1", defender, "melee", function() end)
            Combat.resolve_retaliation = orig_resolve
            assert.is_true(retaliation_happened)
        end)

        -- Per game_rules §15: Counterattack/Riposte do NOT trigger when the
        -- attacker is outside the defender's attack range. For melee defenders
        -- that means MELEE_RANGE (or REACH_RANGE with Reach); for ranged
        -- defenders, their effective rng stat. Reported live in 2H-35:
        -- Crossbowman ranged-hitting Armored Revenant was triggering CA.
        it("Counterattack does NOT trigger on ranged hit from outside defender's melee range", function()
            make_unit({
                unit_id = "rng_attacker",
                owner = "player1",
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "3/1", rng = 5, spd = 4, def = 3, hp = 20 },
            })
            local defender = make_unit({
                unit_id = "ca_melee_def",
                owner = "player2",
                position = { 0, 1, 0 },
                skills = { { name = "Counterattack", level = 1 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
                max_health = 20,
            })
            local data = {
                attacker_id = "rng_attacker",
                target_id = defender,
                attack_type = "ranged",
                result = { result_type = "hit" },
                retaliators = {},
            }
            Events.fire("on_attack_resolved", data)
            assert.are.equal(0, #data.retaliators)
        end)

        it("Counterattack DOES trigger when attacker is within defender's melee range", function()
            make_unit({
                unit_id = "adj_attacker",
                owner = "player1",
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            local defender = make_unit({
                unit_id = "ca_adj_def",
                owner = "player2",
                position = { 0, 1, 0 },
                skills = { { name = "Counterattack", level = 1 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
                max_health = 20,
            })
            local data = {
                attacker_id = "adj_attacker",
                target_id = defender,
                attack_type = "melee",
                result = { result_type = "hit" },
                retaliators = {},
            }
            Events.fire("on_attack_resolved", data)
            assert.are.equal(1, #data.retaliators)
            assert.are.equal(defender, data.retaliators[1])
        end)

        it("S121: Counterattack does NOT trigger for a ranged defender at 4 inches (RB p13 melee reach)", function()
            -- S121: July 2026 RB p13 "Retaliation is a melee attack"; RB p27 "Retaliation: A reactive melee attack."
            make_unit({
                unit_id = "atk_at_4",
                owner = "player1",
                position = { 4, 1, 0 },
                stats = { acc = 0, pow = "3/1", rng = 5, spd = 4, def = 3, hp = 20 },
            })
            local defender = make_unit({
                unit_id = "ca_ranged_def",
                owner = "player2",
                position = { 0, 1, 0 },
                skills = { { name = "Counterattack", level = 1 } },
                stats = { acc = 0, pow = "2/1", rng = 5, spd = 4, def = 3, hp = 20 },
                max_health = 20,
            })
            local data = {
                attacker_id = "atk_at_4",
                target_id = defender,
                attack_type = "ranged",
                result = { result_type = "hit" },
                retaliators = {},
            }
            Events.fire("on_attack_resolved", data)
            assert.are.equal(0, #data.retaliators)
        end)

        it("Counterattack honors Reach: triggers at REACH_RANGE for a Reach defender", function()
            make_unit({
                unit_id = "atk_at_25",
                owner = "player1",
                position = { 2.5, 1, 0 },
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            local defender = make_unit({
                unit_id = "ca_reach_def",
                owner = "player2",
                position = { 0, 1, 0 },
                skills = {
                    { name = "Counterattack", level = 1 },
                    { name = "Reach", level = 1 },
                },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
                max_health = 20,
            })
            local data = {
                attacker_id = "atk_at_25",
                target_id = defender,
                attack_type = "melee",
                result = { result_type = "hit" },
                retaliators = {},
            }
            Events.fire("on_attack_resolved", data)
            assert.are.equal(1, #data.retaliators)
        end)

        it("Riposte does NOT trigger on ranged graze from outside defender's melee range", function()
            make_unit({
                unit_id = "rng_attacker_g",
                owner = "player1",
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "3/1", rng = 5, spd = 4, def = 3, hp = 20 },
            })
            local defender = make_unit({
                unit_id = "riposte_melee_def",
                owner = "player2",
                position = { 0, 1, 0 },
                skills = { { name = "Riposte", level = 1 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
                max_health = 20,
            })
            local data = {
                attacker_id = "rng_attacker_g",
                target_id = defender,
                attack_type = "ranged",
                result = { result_type = "graze" },
                retaliators = {},
            }
            Events.fire("on_attack_resolved", data)
            assert.are.equal(0, #data.retaliators)
        end)

        it("Recoil deals 1 damage to self after any attack", function()
            local attacker = make_unit({
                unit_id = "recoil",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Recoil", level = 1 } },
                stats = { acc = 20, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
                max_health = 10,
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 20,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 10
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.are.equal(9, State.units[attacker].health) -- 10-1
        end)

        -- ===== Vengeance and Retribution relic (skill-bundle): equipping
        --       it must grant both Counterattack AND Riposte, so the bearer
        --       retaliates on hits AND grazes.
        describe("Vengeance and Retribution (relic equip path)", function()
            it("equip_attachment grants both Counterattack and Riposte", function()
                local uid = make_unit({
                    unit_id = "vr_bearer",
                    owner = "player2",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
                    max_health = 20,
                })
                EffectRegistry.equip_attachment(uid, "Vengeance and Retribution")
                assert.is_truthy(EffectRegistry.has_skill(uid, "Counterattack"))
                assert.is_truthy(EffectRegistry.has_skill(uid, "Riposte"))
            end)

            it("hit against V&R bearer queues retaliation (Counterattack)", function()
                make_unit({
                    unit_id = "vr_attacker",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 },
                })
                local defender = make_unit({
                    unit_id = "vr_def_hit",
                    owner = "player2",
                    position = { 0.5, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
                    max_health = 20,
                })
                EffectRegistry.equip_attachment(defender, "Vengeance and Retribution")
                local data = {
                    attacker_id = "vr_attacker",
                    target_id = defender,
                    attack_type = "melee",
                    result = { result_type = "hit" },
                    retaliators = {},
                }
                Events.fire("on_attack_resolved", data)
                assert.are.equal(1, #data.retaliators)
                assert.are.equal(defender, data.retaliators[1])
            end)

            it("graze against V&R bearer queues retaliation (Riposte)", function()
                make_unit({
                    unit_id = "vr_attacker_g",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 },
                })
                local defender = make_unit({
                    unit_id = "vr_def_graze",
                    owner = "player2",
                    position = { 0.5, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 20, hp = 20 },
                    max_health = 20,
                })
                EffectRegistry.equip_attachment(defender, "Vengeance and Retribution")
                local data = {
                    attacker_id = "vr_attacker_g",
                    target_id = defender,
                    attack_type = "melee",
                    result = { result_type = "graze" },
                    retaliators = {},
                }
                Events.fire("on_attack_resolved", data)
                assert.are.equal(1, #data.retaliators)
                assert.are.equal(defender, data.retaliators[1])
            end)

            it("unequip removes both Counterattack and Riposte (no retaliation after)", function()
                make_unit({
                    unit_id = "vr_attacker_u",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 },
                })
                local defender = make_unit({
                    unit_id = "vr_def_unequip",
                    owner = "player2",
                    position = { 0.5, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
                    max_health = 20,
                })
                EffectRegistry.equip_attachment(defender, "Vengeance and Retribution")
                EffectRegistry.unequip_attachment(defender, "Vengeance and Retribution")
                assert.is_falsy(EffectRegistry.has_skill(defender, "Counterattack"))
                assert.is_falsy(EffectRegistry.has_skill(defender, "Riposte"))
                local data = {
                    attacker_id = "vr_attacker_u",
                    target_id = defender,
                    attack_type = "melee",
                    result = { result_type = "hit" },
                    retaliators = {},
                }
                Events.fire("on_attack_resolved", data)
                assert.are.equal(0, #data.retaliators)
            end)
        end)

        -- ===== Umbral Cloak relic (skill-bundle, Phase 2H-41): equipping it
        --       must grant both Flying AND Teleport. Teleport is an AP-cost
        --       active skill — once equipped, APSkills.get_available_skills
        --       must list it, and the existing teleport resolver must move
        --       the bearer to the destination.
        describe("Umbral Cloak (relic equip path)", function()
            local saved_apskills
            before_each(function()
                saved_apskills = APSkills
            end)
            after_each(function()
                _G.APSkills = saved_apskills
            end)

            it("equip_attachment grants both Flying and Teleport", function()
                local uid = make_unit({
                    unit_id = "uc_bearer",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                    max_health = 10,
                })
                EffectRegistry.equip_attachment(uid, "Umbral Cloak")
                assert.is_truthy(EffectRegistry.has_skill(uid, "Flying"))
                assert.is_truthy(EffectRegistry.has_skill(uid, "Teleport"))
            end)

            it("unequipping removes both Flying and Teleport", function()
                local uid = make_unit({
                    unit_id = "uc_bearer_un",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                    max_health = 10,
                })
                EffectRegistry.equip_attachment(uid, "Umbral Cloak")
                EffectRegistry.unequip_attachment(uid, "Umbral Cloak")
                assert.is_falsy(EffectRegistry.has_skill(uid, "Flying"))
                assert.is_falsy(EffectRegistry.has_skill(uid, "Teleport"))
            end)

            it("bearer's available_skills lists Teleport while equipped", function()
                local uid = make_unit({
                    unit_id = "uc_bearer_avail",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                    max_health = 10,
                })
                EffectRegistry.equip_attachment(uid, "Umbral Cloak")
                Actions.begin_activation(uid)
                local available = APSkills.get_available_skills(uid)
                local found = false
                for _, entry in ipairs(available) do
                    if entry.skill_name == "Teleport" then
                        found = true
                        assert.are.equal(2, entry.ap_cost)
                        assert.are.equal(1, entry.level)
                        break
                    end
                end
                assert.is_true(found, "Teleport should be in available skills with Umbral Cloak equipped")
            end)

            it("Teleport resolves successfully with a destination payload", function()
                local uid = make_unit({
                    unit_id = "uc_bearer_tp",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                    max_health = 10,
                })
                EffectRegistry.equip_attachment(uid, "Umbral Cloak")
                Actions.begin_activation(uid)
                local result
                APSkills.use_skill(uid, "Teleport", { { 8, 1, 6 } }, function(r)
                    result = r
                end)
                assert.is_true(result.valid)
                -- A3 (S22 carry-over): Movement.teleport_unit now leaves the
                -- unit's position array-indexable.
                assert.are.equal(8, State.units[uid].position[1])
                assert.are.equal(6, State.units[uid].position[3])
            end)
        end)

        -- ===== Ring of Time relic (skill-bundle, Phase 2H-42): equipping
        --       it must grant Spell Recall. Spell Recall is an AP-cost
        --       active skill — once equipped, APSkills.get_available_skills
        --       must list it so the player can click it from the seat.
        describe("Ring of Time (relic equip path)", function()
            local saved_apskills
            before_each(function()
                saved_apskills = APSkills
            end)
            after_each(function()
                _G.APSkills = saved_apskills
            end)

            it("equip_attachment grants Spell Recall to the bearer", function()
                local uid = make_unit({
                    unit_id = "rot_bearer",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                    max_health = 10,
                })
                EffectRegistry.equip_attachment(uid, "Ring of Time")
                assert.is_truthy(EffectRegistry.has_skill(uid, "Spell Recall"))
            end)

            it("unequipping removes Spell Recall", function()
                local uid = make_unit({
                    unit_id = "rot_bearer_un",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                    max_health = 10,
                })
                EffectRegistry.equip_attachment(uid, "Ring of Time")
                EffectRegistry.unequip_attachment(uid, "Ring of Time")
                assert.is_falsy(EffectRegistry.has_skill(uid, "Spell Recall"))
            end)

            it("bearer's available_skills lists Spell Recall while equipped", function()
                local uid = make_unit({
                    unit_id = "rot_bearer_avail",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                    max_health = 10,
                })
                EffectRegistry.equip_attachment(uid, "Ring of Time")
                Actions.begin_activation(uid)
                local available = APSkills.get_available_skills(uid)
                local found = false
                for _, entry in ipairs(available) do
                    if entry.skill_name == "Spell Recall" then
                        found = true
                        assert.are.equal(2, entry.ap_cost)
                        assert.are.equal(1, entry.level)
                        break
                    end
                end
                assert.is_true(found, "Spell Recall should be in available skills with Ring of Time equipped")
            end)
        end)
    end)

    -- =========================================================
    -- Damage reduction aura (Guardian's Aegis)
    -- =========================================================

    describe("damage reduction aura", function()
        it("Guardian's Aegis aura reduces damage for nearby allies", function()
            make_unit({
                unit_id = "aegis_src",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            -- Register the synthetic aura skill directly
            EffectRegistry.register({
                source_id = "aegis_src:att:Guardian's Aegis:_GuardiansAegis_ResistAura",
                unit_id = "aegis_src",
                skill_name = "_GuardiansAegis_ResistAura",
                level = 1,
                source_type = "relic",
                owner = "player1",
            })
            local ally = make_unit({
                unit_id = "ally1",
                owner = "player1",
                position = { 0.5, 1, 0 },
                max_health = 10,
            })
            Combat.apply_damage(ally, 5)
            assert.are.equal(6, State.units[ally].health) -- 10 - (5-1) = 6
        end)

        it("Guardian's Aegis aura does not affect enemies", function()
            make_unit({
                unit_id = "aegis_src",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            EffectRegistry.register({
                source_id = "aegis_src:att:Guardian's Aegis:_GuardiansAegis_ResistAura",
                unit_id = "aegis_src",
                skill_name = "_GuardiansAegis_ResistAura",
                level = 1,
                source_type = "relic",
                owner = "player1",
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 10,
            })
            Combat.apply_damage(enemy, 5)
            assert.are.equal(5, State.units[enemy].health) -- no reduction
        end)

        it("Guardian's Aegis aura does not affect allies beyond 1 inch", function()
            make_unit({
                unit_id = "aegis_src",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            EffectRegistry.register({
                source_id = "aegis_src:att:Guardian's Aegis:_GuardiansAegis_ResistAura",
                unit_id = "aegis_src",
                skill_name = "_GuardiansAegis_ResistAura",
                level = 1,
                source_type = "relic",
                owner = "player1",
            })
            local far_ally = make_unit({
                unit_id = "ally_far",
                owner = "player1",
                position = { 3, 1, 0 },
                max_health = 10,
            })
            Combat.apply_damage(far_ally, 5)
            assert.are.equal(5, State.units[far_ally].health) -- no reduction
        end)
    end)

    -- =========================================================
    -- Free action API
    -- =========================================================

    describe("free action API", function()
        it("has_free_move returns false without activation", function()
            assert.is_false(Actions.has_free_move())
        end)

        it("use_free_move consumes dash", function()
            local uid = make_unit({
                unit_id = "dasher",
                owner = "player1",
                skills = { { name = "Dash", level = 1 } },
            })
            allow_activation("player1")
            Actions.begin_activation(uid)
            assert.is_true(Actions.has_free_move())
            assert.is_true(Actions.use_free_move())
            assert.is_false(Actions.has_free_move())
        end)

        it("use_free_melee_attack consumes Cleave grant", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
            })
            allow_activation("player1")
            Actions.begin_activation(uid)
            State.current_activation.free_melee_attack = true
            assert.is_true(Actions.has_free_melee_attack())
            assert.is_true(Actions.use_free_melee_attack())
            assert.is_false(Actions.has_free_melee_attack())
        end)
    end)

    -- =========================================================
    -- recover_health
    -- =========================================================

    describe("Combat.recover_health", function()
        it("recovers health up to max", function()
            local uid = make_unit({
                unit_id = "u1",
                max_health = 10,
                health = 3,
            })
            Combat.recover_health(uid, 5)
            assert.are.equal(8, State.units[uid].health)
        end)

        it("caps at max_health", function()
            local uid = make_unit({
                unit_id = "u1",
                max_health = 10,
                health = 8,
            })
            Combat.recover_health(uid, 5)
            assert.are.equal(10, State.units[uid].health)
        end)

        it("fires on_health_recovered event", function()
            local uid = make_unit({
                unit_id = "u1",
                max_health = 10,
                health = 5,
            })
            local recovered = nil
            Events.on("on_health_recovered", function(data)
                recovered = data
            end)
            Combat.recover_health(uid, 3)
            assert.is_not_nil(recovered)
            assert.are.equal(uid, recovered.unit_id)
            assert.are.equal(3, recovered.amount)
            assert.are.equal(8, recovered.health)
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Interactive passives
    -- =========================================================

    describe("Persist", function()
        -- Persist reacts on the on_damage_about_to_be_dealt pipeline (priority 4,
        -- after every reduction). When otherwise-lethal damage would land on its
        -- bearer, it queues a continuation that prompts the owner to exhaust and
        -- survive at 1 HP. The reduction (payload.amount = health - 1) MUST land
        -- BEFORE damage is applied, so the prompt is a continuation on
        -- payload.continuations — the Protection / Distract defer pattern.
        -- Calling set_pending_decision inline (the old on_lethal_damage handler)
        -- let the caller's defeat check race past the prompt and kill the unit
        -- before the answer arrived. Driving apply_damage with an on_complete
        -- callback seeds that continuations table — the live async damage path
        -- used by attacks. (A unit only takes retaliation / free-hit damage as
        -- the active unit, which begin_activation has already exhausted, so the
        -- "already exhausted" case below also characterizes that path: Persist
        -- correctly does not fire.) The choice envelope is { persist =
        -- true|false } so the No button maps to a truthy value (onDecisionBtn2
        -- ignores a falsy choices[2]).
        it("survives lethal damage at 1 HP and exhausts when decision is yes", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({
                unit_id = "persister",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            Combat.apply_damage(uid, 10, {
                source = "attack",
                source_unit_id = "enemy",
                source_context = { attack_result = "hit" },
            }, function() end)
            assert.are.equal(1, State.units[uid].health)
            assert.is_true(State.units[uid].exhausted)
            State._decision_auto_resolver = nil
        end)

        it("allows defeat (health 0, not exhausted) when decision is no", function()
            State._decision_auto_resolver = function()
                return { persist = false }
            end
            local uid = make_unit({
                unit_id = "persister_no",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            Combat.apply_damage(uid, 10, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function() end)
            assert.are.equal(0, State.units[uid].health)
            assert.is_falsy(State.units[uid].exhausted)
            State._decision_auto_resolver = nil
        end)

        it("does not prompt when the bearer is already exhausted; dies at full damage", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return { persist = true }
            end
            local uid = make_unit({
                unit_id = "persister_exh",
                owner = "player1",
                max_health = 10,
                exhausted = true,
                skills = { { name = "Persist", level = 1 } },
            })
            Combat.apply_damage(uid, 10, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function() end)
            assert.is_false(decision_called)
            assert.are.equal(0, State.units[uid].health)
            State._decision_auto_resolver = nil
        end)

        it("does not prompt for non-lethal damage", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return { persist = true }
            end
            local uid = make_unit({
                unit_id = "persister_nonlethal",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            Combat.apply_damage(uid, 3, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function() end)
            assert.is_false(decision_called)
            assert.are.equal(7, State.units[uid].health)
            State._decision_auto_resolver = nil
        end)

        it("defers damage via continuations — survives only after the decision resolves", function()
            local uid = make_unit({
                unit_id = "persister_defer",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            local completed = false
            Combat.apply_damage(uid, 10, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function()
                completed = true
            end)
            -- Continuation queued the prompt; damage NOT applied yet.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("persist", State.pending_decision.type)
            assert.are.equal(10, State.units[uid].health)
            assert.is_false(completed)
            -- Yes → survive at 1 HP + exhaust; drain completes, on_complete fires.
            State.resolve_decision({ persist = true })
            assert.are.equal(1, State.units[uid].health)
            assert.is_true(State.units[uid].exhausted)
            assert.is_true(completed)
        end)

        it("does not fire without on_complete (Stage-1 coverage limit) — dies", function()
            -- The bare apply_damage path seeds no continuations table, so the
            -- prompt could only resolve after the defeat check; Persist is
            -- intentionally skipped (mirrors Protection / Distract). Full
            -- coverage of the non-attack damage paths is staged for later.
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return { persist = true }
            end
            local uid = make_unit({
                unit_id = "persister_sync",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            Combat.apply_damage(uid, 10)
            assert.is_false(decision_called)
            assert.are.equal(0, State.units[uid].health)
            State._decision_auto_resolver = nil
        end)

        -- 2026-08-03 second re-audit Item 1 Part B: Persist runs as a
        -- continuation under combat.lua's on_damage_about_to_be_dealt drain
        -- and calls done() ONLY from inside its decision callback
        -- (effects/templates.lua:~853-867). If the UI hook fails to render
        -- the prompt (a plain Lua error -- State._on_pending_decision throws),
        -- the drain must still advance EXACTLY ONCE (the on_complete callback
        -- fires once, not zero times -- frozen -- and not twice -- the
        -- original S19 double-application bug).
        it("a render failure (on_refused) still completes the damage exactly once, as if the answer was No", function()
            State._on_pending_decision = function(d)
                if d.type == "persist" then
                    error("UI hook blew up rendering the persist prompt")
                end
            end
            local uid = make_unit({
                unit_id = "persister_refused",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            local completed = 0
            Combat.apply_damage(uid, 10, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "on_complete must fire exactly once")
            assert.is_nil(State.pending_decision)
            -- on_refused only calls done(); it must not apply the "Yes"
            -- mutation (the callback that does that never ran) -- the
            -- lethal damage lands normally, same as if the player had
            -- answered No.
            assert.are.equal(0, State.units[uid].health)
            assert.is_falsy(State.units[uid].exhausted)
            State._on_pending_decision = nil
        end)

        -- S25 A1: DISPLACEMENT, not a render failure. state.lua owes
        -- on_refused only to an ENQUEUED entry -- the `_queued` stamp, written
        -- by State.enqueue_decision alone (state.lua:359 gates the whole
        -- rescue/refuse block on it, :392 computes the refusal). A prompt
        -- raised with a plain State.set_pending_decision and then displaced by
        -- an unrelated plain raiser is therefore dropped with NO chain-back:
        -- done() never runs, the on_damage_about_to_be_dealt drain stalls
        -- forever, and NOTHING is printed. Persist is mid-drain, so it must
        -- refuse-and-advance rather than be rescued (see the rescue_on_clobber
        -- doc block at effects/templates.lua:~550).
        it("a displaced prompt still completes the damage exactly once (S25 A1)", function()
            local uid = make_unit({
                unit_id = "persister_displaced",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            local completed = 0
            Combat.apply_damage(uid, 10, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function()
                completed = completed + 1
            end)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("persist", State.pending_decision.type)
            assert.are.equal(0, completed, "precondition: the drain is suspended behind the prompt")

            -- Any unrelated PLAIN raiser taking the slot: Phases._prompt_action,
            -- Soul Tethering (effects/legacies.lua:1875), a Last Wail on the
            -- same fire, ...
            local displacer_answered = 0
            State.set_pending_decision({
                type = "a1_displacer",
                callback = function()
                    displacer_answered = displacer_answered + 1
                end,
            })

            assert.are.equal(1, completed, "the damage drain must advance exactly ONCE -- not 0 (freeze), not 2")
            assert.are.equal("a1_displacer", State.pending_decision.type, "the displacer keeps the slot")
            assert.are.equal(0, #State._decision_queue, "async drain: Persist must NOT be rescued back onto the queue")
            -- A refusal is not an acceptance: the lethal damage lands and the
            -- holder is not spent, exactly as if the answer had been No.
            assert.are.equal(0, State.units[uid].health)
            assert.is_falsy(State.units[uid].exhausted)

            -- Decline path leaves no residue.
            State.resolve_decision(nil)
            assert.are.equal(1, displacer_answered)
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
        end)
    end)

    describe("Protection", function()
        it("absorbs damage for nearby ally", function()
            State._decision_auto_resolver = function()
                return { absorb = true }
            end
            -- Set up activation for protection_uses tracking
            Actions.begin_activation(make_unit({
                unit_id = "dummy_active",
                owner = "player1",
                position = { 100, 1, 100 },
            }))
            local protector_id = make_unit({
                unit_id = "protector",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Protection", level = 2 } },
            })
            local ally_id = make_unit({
                unit_id = "ally",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            Combat.apply_damage(ally_id, 4, nil, function() end)
            -- Protector should have absorbed 4 damage
            assert.are.equal(6, State.units[protector_id].health)
            -- Ally should be unharmed (overflow = 0)
            assert.are.equal(10, State.units[ally_id].health)
            State._decision_auto_resolver = nil
        end)

        it("overflow goes to original target", function()
            State._decision_auto_resolver = function()
                return { absorb = true }
            end
            Actions.begin_activation(make_unit({
                unit_id = "dummy_active2",
                owner = "player1",
                position = { 100, 1, 100 },
            }))
            local protector_id = make_unit({
                unit_id = "protector2",
                owner = "player1",
                max_health = 3,
                position = { 0, 1, 0 },
                skills = { { name = "Protection", level = 2 } },
            })
            local ally_id = make_unit({
                unit_id = "ally2",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            Combat.apply_damage(ally_id, 5, nil, function() end)
            -- Protector took 3 (all HP), ally takes overflow of 2. S110
            -- amendment: the zeroed protector is DEFEATED now; this pinned it
            -- on the board at 0 HP (the play-test defect).
            assert.is_nil(State.units[protector_id])
            assert.are.equal(8, State.units[ally_id].health)
            State._decision_auto_resolver = nil
        end)

        it("respects uses cap per level", function()
            local decision_count = 0
            State._decision_auto_resolver = function()
                decision_count = decision_count + 1
                return { absorb = true }
            end
            Actions.begin_activation(make_unit({
                unit_id = "dummy_active3",
                owner = "player1",
                position = { 100, 1, 100 },
            }))
            make_unit({
                unit_id = "protector3",
                owner = "player1",
                max_health = 20,
                position = { 0, 1, 0 },
                skills = { { name = "Protection", level = 1 } },
            })
            local ally_id = make_unit({
                unit_id = "ally3",
                owner = "player1",
                max_health = 20,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            Combat.apply_damage(ally_id, 2, nil, function() end) -- uses 1 of 1
            Combat.apply_damage(ally_id, 2, nil, function() end) -- cap reached, no protection
            -- First time: protector took 2, ally took 0
            -- Second time: ally took 2 (no protection)
            assert.are.equal(18, State.units["protector3"].health) -- only absorbed once
            assert.are.equal(18, State.units[ally_id].health) -- took 2 from second hit
            assert.are.equal(1, decision_count) -- only prompted once
            State._decision_auto_resolver = nil
        end)

        it("does not protect enemies", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return { absorb = true }
            end
            Actions.begin_activation(make_unit({
                unit_id = "dummy_active4",
                owner = "player1",
                position = { 100, 1, 100 },
            }))
            make_unit({
                unit_id = "protector4",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Protection", level = 2 } },
            })
            local enemy_id = make_unit({
                unit_id = "enemy4",
                owner = "player2",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            Combat.apply_damage(enemy_id, 3, nil, function() end)
            assert.is_false(decision_called)
            assert.are.equal(7, State.units[enemy_id].health)
            State._decision_auto_resolver = nil
        end)

        it("decision no skips protection", function()
            State._decision_auto_resolver = function()
                return { absorb = false }
            end
            Actions.begin_activation(make_unit({
                unit_id = "dummy_active5",
                owner = "player1",
                position = { 100, 1, 100 },
            }))
            make_unit({
                unit_id = "protector5",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Protection", level = 2 } },
            })
            local ally_id = make_unit({
                unit_id = "ally5",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            Combat.apply_damage(ally_id, 3, nil, function() end)
            assert.are.equal(10, State.units["protector5"].health)
            assert.are.equal(7, State.units[ally_id].health)
            State._decision_auto_resolver = nil
        end)

        it("queues continuation on damage_about_to_be_dealt and defers absorb", function()
            Actions.begin_activation(make_unit({
                unit_id = "dummy_active_cont",
                owner = "player1",
                position = { 100, 1, 100 },
            }))
            make_unit({
                unit_id = "protector_cont",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Protection", level = 2 } },
            })
            make_unit({
                unit_id = "ally_cont",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            local payload = Events.fire_pipeline("on_damage_about_to_be_dealt", {
                target_id = "ally_cont",
                amount = 4,
                original_amount = 4,
                continuations = {},
            })
            assert.is_table(payload.continuations)
            assert.are.equal(1, #payload.continuations)
            assert.is_function(payload.continuations[1])
            -- Protector still untouched until drained
            assert.are.equal(10, State.units["protector_cont"].health)
        end)

        it("uses generic damage_absorb decision type", function()
            local seen_type = nil
            State._decision_auto_resolver = function(d)
                seen_type = d.type
                return { absorb = true }
            end
            Actions.begin_activation(make_unit({
                unit_id = "dummy_active_type",
                owner = "player1",
                position = { 100, 1, 100 },
            }))
            make_unit({
                unit_id = "protector_type",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Protection", level = 2 } },
            })
            local ally_id = make_unit({
                unit_id = "ally_type",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            Combat.apply_damage(ally_id, 3, nil, function() end)
            assert.are.equal("damage_absorb", seen_type)
            State._decision_auto_resolver = nil
        end)

        -- 2026-08-03 second re-audit Item 1 Part B: Protection runs as a
        -- continuation under combat.lua's on_damage_about_to_be_dealt drain
        -- and calls done() ONLY from inside its decision callback
        -- (effects/templates.lua:~918-957). A render failure must still
        -- advance the drain exactly once.
        it("a render failure (on_refused) still completes the damage exactly once, with no absorb applied", function()
            State._on_pending_decision = function(d)
                if d.type == "damage_absorb" then
                    error("UI hook blew up rendering the damage_absorb prompt")
                end
            end
            Actions.begin_activation(make_unit({
                unit_id = "dummy_active_refused",
                owner = "player1",
                position = { 100, 1, 100 },
            }))
            local protector_id = make_unit({
                unit_id = "protector_refused",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Protection", level = 2 } },
            })
            local ally_id = make_unit({
                unit_id = "ally_refused",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            local completed = 0
            Combat.apply_damage(ally_id, 4, nil, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "on_complete must fire exactly once")
            assert.is_nil(State.pending_decision)
            assert.are.equal(10, State.units[protector_id].health, "no absorb must have been applied")
            assert.are.equal(6, State.units[ally_id].health, "full damage must land on the original target")
            State._on_pending_decision = nil
        end)

        -- S25 A1: see the twin spec in the Persist block for the mechanism.
        -- Protection's damage_absorb prompt suspends the same
        -- on_damage_about_to_be_dealt drain, so a plain raise that gets
        -- displaced froze the attack permanently with no diagnostic.
        it("a displaced prompt still completes the damage exactly once (S25 A1)", function()
            Actions.begin_activation(make_unit({
                unit_id = "dummy_active_displaced",
                owner = "player1",
                position = { 100, 1, 100 },
            }))
            local protector_id = make_unit({
                unit_id = "protector_displaced",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Protection", level = 2 } },
            })
            local ally_id = make_unit({
                unit_id = "ally_displaced",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            local completed = 0
            Combat.apply_damage(ally_id, 4, nil, function()
                completed = completed + 1
            end)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("damage_absorb", State.pending_decision.type)
            assert.are.equal(0, completed, "precondition: the drain is suspended behind the prompt")

            local displacer_answered = 0
            State.set_pending_decision({
                type = "a1_displacer",
                callback = function()
                    displacer_answered = displacer_answered + 1
                end,
            })

            assert.are.equal(1, completed, "the damage drain must advance exactly ONCE -- not 0 (freeze), not 2")
            assert.are.equal("a1_displacer", State.pending_decision.type, "the displacer keeps the slot")
            assert.are.equal(0, #State._decision_queue, "async drain: Protection must NOT be rescued onto the queue")
            assert.are.equal(10, State.units[protector_id].health, "a refusal must not absorb")
            assert.are.equal(6, State.units[ally_id].health, "full damage lands on the original target")

            State.resolve_decision(nil)
            assert.are.equal(1, displacer_answered)
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
        end)

        -- S25 A1 review round 2, SHOULD-FIX 4. The one-shot terminal guarantees
        -- done() runs at most ONCE; it does not guarantee it runs at all. The
        -- callback puts finish() LAST, after the mutating work, and
        -- State.resolve_decision sets _resolved BEFORE it pcalls the callback
        -- (state.lua:643-655) -- so on_refused can never fire afterwards. A
        -- throw inside the callback therefore skips finish() entirely and the
        -- damage drain stalls forever with nothing printed. This is reachable:
        -- Protection's callback fires on_lethal_damage for the protector it just
        -- zeroed, and Events.fire runs handlers BARE (events.lua:130) -- any
        -- Death Throes / Last Wail / legacy handler that throws unwinds past
        -- finish().
        it("a throwing on_lethal_damage handler must still advance the damage drain", function()
            Actions.begin_activation(make_unit({
                unit_id = "dummy_active_throw",
                owner = "player1",
                position = { 100, 1, 100 },
            }))
            local protector_id = make_unit({
                unit_id = "protector_throw",
                owner = "player1",
                max_health = 3,
                position = { 0, 1, 0 },
                skills = { { name = "Protection", level = 2 } },
            })
            local ally_id = make_unit({
                unit_id = "ally_throw",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            Events.on("on_lethal_damage", function()
                error("an on_lethal_damage handler blew up")
            end, { source_id = "a1_throwing_lethal" })

            local completed = 0
            Combat.apply_damage(ally_id, 5, nil, function()
                completed = completed + 1
            end)

            assert.is_not_nil(State.pending_decision, "precondition: the absorb prompt is live")
            assert.are.equal("damage_absorb", State.pending_decision.type)
            assert.are.equal(0, completed, "precondition: the drain is suspended behind the prompt")

            -- Absorb all 3 of the protector's HP: that is what drives the
            -- on_lethal_damage fire inside the callback, which throws.
            State.resolve_decision({ absorb = true })

            assert.are.equal(1, completed, "the damage drain must advance exactly ONCE despite the throw")
            -- S110 amendment: the absorb happened AND the zeroed protector is
            -- defeated despite the throw (it used to be pinned at 0 HP).
            assert.is_nil(State.units[protector_id], "the absorb itself still happened")
            assert.are.equal(8, State.units[ally_id].health, "overflow of 2 still lands on the original target")
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
        end)
    end)

    describe("Overwatch", function()
        it("triggers on enemy move nearby and attacks with +2 POW", function()
            -- S21 Part 3: the accept envelope is {overwatch=true}, not any
            -- truthy table. (This used to read {absorb=true} — a copy-paste
            -- from the Protection block above — which only "worked" because the
            -- handler accepted on a bare `if choice then`. That same bug made
            -- the No button fire the shot; see "No ({overwatch=false}) neither
            -- exhausts the holder nor damages the mover" below.) Assertions
            -- below are unchanged.
            State._decision_auto_resolver = function()
                return { overwatch = true }
            end
            Combat._die_override = 15
            local holder_id = make_unit({
                unit_id = "ow_holder",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = { { name = "Overwatch", level = 2 } },
            })
            local enemy_id = make_unit({
                unit_id = "ow_enemy",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 }, -- within 1" melee range and within 6"
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            -- Simulate enemy move resolved nearby
            Events.fire("on_move_resolved", { unit_id = enemy_id, destination = { 0.5, 1, 0 } })
            -- Holder should be exhausted, enemy should have taken damage
            assert.is_true(State.units[holder_id].exhausted)
            -- With die 15 + acc 3 = 18 vs def 10 = hit, pow_hit 4+2=6
            assert.are.equal(14, State.units[enemy_id].health)
            State._decision_auto_resolver = nil
        end)

        -- S96: the three negatives below stood their mover 2" from an RNG-0
        -- holder -- inside the old hard-coded 6" band. The band is now "nearby
        -- or within RNG" (card text), i.e. 1" here, so at 2" the RANGE gate
        -- would refuse first and shadow the gate each test names. Movers now
        -- stand 0.5" away (nearby), so only the named gate can refuse.
        it("does not trigger if holder is exhausted", function()
            -- S96: also record whether a prompt was raised at all. The old
            -- resolver answered {absorb=true} -- a DECLINE for Overwatch -- so
            -- the health check alone stayed green with every exhausted gate
            -- deleted (measured).
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return { absorb = true }
            end
            make_unit({
                unit_id = "ow_holder2",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                exhausted = true,
                skills = { { name = "Overwatch", level = 2 } },
            })
            local enemy_id = make_unit({
                unit_id = "ow_enemy2",
                owner = "player2",
                max_health = 10,
                position = { 0, 1, 0.5 },
            })
            Events.fire("on_move_resolved", { unit_id = enemy_id, destination = { 0, 1, 0.5 } })
            assert.are.equal(10, State.units[enemy_id].health) -- no damage
            assert.is_false(decision_called, "an exhausted holder is never offered")
            State._decision_auto_resolver = nil
        end)

        it("ignores ally moves", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return true
            end
            make_unit({
                unit_id = "ow_holder3",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Overwatch", level = 2 } },
            })
            local ally_id = make_unit({
                unit_id = "ow_ally",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0.5 },
            })
            Events.fire("on_move_resolved", { unit_id = ally_id, destination = { 0, 1, 0.5 } })
            assert.is_false(decision_called)
            State._decision_auto_resolver = nil
        end)

        it("ignores forced moves", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return true
            end
            make_unit({
                unit_id = "ow_holder4",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Overwatch", level = 2 } },
            })
            local enemy_id = make_unit({
                unit_id = "ow_enemy4",
                owner = "player2",
                max_health = 10,
                position = { 0, 1, 0.5 },
            })
            Events.fire("on_move_resolved", { unit_id = enemy_id, destination = { 0, 1, 0.5 }, forced = true })
            assert.is_false(decision_called)
            State._decision_auto_resolver = nil
        end)
    end)

    -- =========================================================
    -- Overwatch prompt wiring (S21 Part 3)
    -- =========================================================
    -- Overwatch raises its decision from inside on_move_resolved, i.e. on the
    -- NON-active player's behalf, in the middle of the mover's action. That
    -- makes it the first on_move_resolved raiser that has to satisfy the whole
    -- prompt contract:
    --   * player_key — main.lua only hot-seats the HUD when the decision names
    --     a seat; without it the holder never sees the prompt.
    --   * resumes_flow — Phases._resume_after_move yields only to decisions
    --     that promise to resume the move flow themselves (the opt-in guard).
    --     Raisers with no UI and no resume path (Last Wail) stay unmarked and
    --     keep getting clobbered: losing an unwired reaction beats a freeze.
    --   * table choice envelopes — DECISION_BTN_CHOICES hands back
    --     {overwatch=true|false}; a bare `if choice then` fires the shot on No
    --     because {overwatch=false} is truthy in Lua.
    --   * every branch (Yes / No / no-legal-attack) must resume the mover's
    --     flow exactly once, on the MOVER's seat, and must leave no temporary
    --     +2 POW listener behind.
    describe("Overwatch prompt wiring (S21 Part 3)", function()
        local saved_resume
        local saved_get_object
        local saved_events_on
        local resume_calls
        local pow_registrations

        before_each(function()
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            Combat._die_override = nil

            resume_calls = {}
            saved_resume = Phases._resume_after_move
            Phases._resume_after_move = function(owner)
                table.insert(resume_calls, owner)
            end

            saved_get_object = _G.getObjectFromGUID

            -- Record every Overwatch +2 POW registration so a test can assert
            -- the modifier was never installed (not merely removed later).
            pow_registrations = {}
            saved_events_on = Events.on
            Events.on = function(event_name, handler_fn, opts)
                if opts and opts.source_id and tostring(opts.source_id):find("overwatch_pow", 1, true) then
                    table.insert(pow_registrations, opts.source_id)
                end
                return saved_events_on(event_name, handler_fn, opts)
            end
        end)

        after_each(function()
            Events.on = saved_events_on
            Phases._resume_after_move = saved_resume
            _G.getObjectFromGUID = saved_get_object
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            Combat._die_override = nil
            Combat._die_override_persist = false
        end)

        ---S96: an Overwatch holder that can make NO attack on a nearby mover:
        ---Ranged Only forbids melee and its RNG 0 gives no ranged fallback.
        local NO_ATTACK_HOLDER_SKILLS = { { name = "Overwatch", level = 2 }, { name = "Ranged Only", level = 1 } }

        ---Holder (player1) + mover (player2). Default 0.5" apart: inside melee
        ---reach and inside Overwatch's trigger band (nearby -- the holder's
        ---RNG is 0, so since S96 the band is exactly 1": "nearby or within RNG").
        ---@param opts table|nil {mover_health?, mover_position?, holder_skills?}
        ---@return string holder_id
        ---@return string mover_id
        local function setup_pair(opts)
            opts = opts or {}
            local mover_hp = opts.mover_health or 20
            local holder_id = make_unit({
                unit_id = "ow3_holder",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = opts.holder_skills or { { name = "Overwatch", level = 2 } },
            })
            local mover_id = make_unit({
                unit_id = "ow3_mover",
                owner = "player2",
                max_health = mover_hp,
                position = opts.mover_position or { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = mover_hp },
            })
            return holder_id, mover_id
        end

        ---@param mover_id string
        local function fire_move(mover_id)
            Events.fire("on_move_resolved", {
                unit_id = mover_id,
                destination = State.units[mover_id].position,
            })
        end

        ---@param event_name string
        ---@param source_id string
        ---@return boolean
        local function has_listener(event_name, source_id)
            for _, entry in ipairs(Events._handlers[event_name] or {}) do
                if entry.source_id == source_id then
                    return true
                end
            end
            return false
        end

        it("routes the decision to the holder's seat, not the mover's", function()
            local holder_id, mover_id = setup_pair()

            fire_move(mover_id)

            assert.is_not_nil(State.pending_decision)
            assert.are.equal("overwatch", State.pending_decision.type)
            assert.are.equal(
                State.units[holder_id].owner,
                State.pending_decision.player_key,
                "main.lua only hot-seats to the non-active holder when the decision names a seat"
            )
        end)

        it("marks the decision resumes_flow so the move tail yields to it", function()
            local _, mover_id = setup_pair()

            fire_move(mover_id)

            assert.is_not_nil(State.pending_decision)
            assert.is_true(
                State.pending_decision.resumes_flow,
                "_resume_after_move only yields to decisions that promise to resume the flow"
            )
        end)

        it("No ({overwatch=false}) neither exhausts the holder nor damages the mover", function()
            Combat._die_override = 20
            local holder_id, mover_id = setup_pair()

            fire_move(mover_id)
            assert.is_not_nil(State.pending_decision)
            State.resolve_decision({ overwatch = false })

            assert.is_falsy(State.units[holder_id].exhausted, "declining must not spend the holder")
            assert.are.equal(20, State.units[mover_id].health, "declining must not fire the shot")
        end)

        it("No never installs the temporary +2 POW modifier", function()
            local holder_id, mover_id = setup_pair()

            fire_move(mover_id)
            State.resolve_decision({ overwatch = false })

            assert.are.equal(0, #pow_registrations, "the No branch must not register the +2 POW listener")
            assert.is_false(has_listener("on_compute_stat", "overwatch_pow:" .. holder_id))
        end)

        it("Yes exhausts through the HUD flag rather than tipping the standee", function()
            Combat._die_override = 15
            local obj_calls = { rotate = 0, called = {} }
            _G.getObjectFromGUID = function(guid)
                return {
                    getGUID = function()
                        return guid
                    end,
                    getRotation = function()
                        return { x = 0, y = 0, z = 0 }
                    end,
                    setRotation = function()
                        obj_calls.rotate = obj_calls.rotate + 1
                    end,
                    call = function(fn_name, args)
                        table.insert(obj_calls.called, { fn = fn_name, args = args })
                    end,
                }
            end
            local holder_id, mover_id = setup_pair()

            fire_move(mover_id)
            State.resolve_decision({ overwatch = true })

            assert.is_true(State.units[holder_id].exhausted)
            -- die 15 + acc 3 = 18 vs def 10 → hit; pow_hit 4 + 2 (Overwatch) = 6.
            assert.are.equal(14, State.units[mover_id].health)
            assert.are.equal(0, obj_calls.rotate, "tipping the standee over is a retired anti-pattern")
            local activated = nil
            for _, c in ipairs(obj_calls.called) do
                if c.fn == "ModifyCondition" and c.args and c.args.name == "Activated" then
                    activated = c.args.amount
                end
            end
            assert.are.equal(1, activated, "expected HudCompat.set_activated(obj, true)")
        end)

        it("Yes resumes the mover's flow exactly once, on the mover's seat", function()
            Combat._die_override = 15
            local _, mover_id = setup_pair()

            fire_move(mover_id)
            State.resolve_decision({ overwatch = true })

            assert.are.equal(1, #resume_calls, "the accepted branch must resume the move flow exactly once")
            assert.are.equal("player2", resume_calls[1])
        end)

        it("No resumes the mover's flow exactly once, on the mover's seat", function()
            local _, mover_id = setup_pair()

            fire_move(mover_id)
            State.resolve_decision({ overwatch = false })

            assert.are.equal(1, #resume_calls, "the declined branch must resume the move flow exactly once")
            assert.are.equal("player2", resume_calls[1])
        end)

        it("with no legal attack: drops the +2 POW listener and still resumes the mover", function()
            -- S96: this used to stand the mover 5" away -- inside the old
            -- hard-coded 6" band, outside melee reach. The band is now "nearby
            -- or within RNG" (card text), and with RNG 0 that is 1": a 5" mover
            -- never prompts at all. A mover IN the band with no legal attack is
            -- now a RANGED ONLY holder with RNG 0 and the mover nearby: melee is
            -- forbidden, and there is no ranged capability to fall back on.
            local holder_id, mover_id = setup_pair({ holder_skills = NO_ATTACK_HOLDER_SKILLS })

            fire_move(mover_id)
            assert.is_not_nil(State.pending_decision, "Overwatch still prompts; the shot only fizzles on accept")
            State.resolve_decision({ overwatch = true })

            assert.is_false(
                has_listener("on_compute_stat", "overwatch_pow:" .. holder_id),
                "the +2 POW listener must be removed on the invalid-attack path too"
            )
            assert.are.equal(20, State.units[mover_id].health)
            assert.are.equal(1, #resume_calls, "an unresolvable shot must not strand the mover's flow")
            assert.are.equal("player2", resume_calls[1])
        end)

        -- The exhaust is the cost of the reaction, so it may only be paid once
        -- a shot is known to be possible. Committing it before validation burns
        -- the holder's entire activation for nothing whenever the answer is Yes
        -- but the shot cannot be made (out of melee reach with no RNG, obscured
        -- by terrain, ...) — and _resolve_free_attack just returns {valid=false}.
        it("with no legal attack: never spends the holder", function()
            -- S96: same fixture change as the test above. At the old 5" the
            -- mover is now out of the band, nothing prompts, and every
            -- assertion below would pass vacuously -- so pin the prompt first.
            local holder_id, mover_id = setup_pair({ holder_skills = NO_ATTACK_HOLDER_SKILLS })

            fire_move(mover_id)
            assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ overwatch = true })

            assert.is_falsy(
                State.units[holder_id].exhausted,
                "a shot that cannot be made must not cost the holder its activation"
            )
            assert.are.equal(0, #pow_registrations, "nothing to modify — the +2 POW listener is never installed")
        end)

        -- State.pending_decision is a single slot (state.lua:131). Two holders in
        -- range of the same move both raise from inside the SAME
        -- Events.fire("on_move_resolved"), so the second used to overwrite the
        -- first: one Sentinel silently lost its reaction and the player saw one
        -- prompt flash into another. Serialise the chain instead — holder N's
        -- callback raises holder N+1's prompt, and only the last one resumes.
        describe("multiple holders in range of the same move", function()
            ---@return string h1
            ---@return string h2
            ---@return string mover_id
            local function setup_two_holders(mover_hp)
                local h1 = make_unit({
                    unit_id = "ow3_h1",
                    owner = "player1",
                    max_health = 10,
                    position = { 0, 1, 0 },
                    stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
                    skills = { { name = "Overwatch", level = 2 } },
                })
                local h2 = make_unit({
                    unit_id = "ow3_h2",
                    owner = "player1",
                    max_health = 10,
                    position = { 1, 1, 0 },
                    stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
                    skills = { { name = "Overwatch", level = 2 } },
                })
                local mover_id = make_unit({
                    unit_id = "ow3_mv",
                    owner = "player2",
                    max_health = mover_hp or 20,
                    position = { 0.5, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = mover_hp or 20 },
                })
                return h1, h2, mover_id
            end

            it("prompts both holders instead of racing for the decision slot", function()
                -- Two shots resolve in this chain, and Combat._die_override is
                -- one-shot unless pinned.
                Combat._die_override_persist = true
                Combat._die_override = 15
                local h1, h2, mover_id = setup_two_holders()

                fire_move(mover_id)
                assert.are.equal("overwatch", State.pending_decision.type)
                local first = State.pending_decision.unit_id
                State.resolve_decision({ overwatch = true })

                assert.is_not_nil(State.pending_decision, "the second holder must get its own prompt")
                assert.are.equal("overwatch", State.pending_decision.type)
                assert.are_not.equal(first, State.pending_decision.unit_id, "the queued holder, not a repeat")
                assert.are.equal(0, #resume_calls, "the mover resumes only after the last holder has answered")

                State.resolve_decision({ overwatch = true })

                assert.is_true(State.units[h1].exhausted)
                assert.is_true(State.units[h2].exhausted)
                assert.are.equal(8, State.units[mover_id].health, "20 HP - two 6-damage shots")
                assert.are.equal(1, #resume_calls, "exactly one resume for the whole chain")
                assert.are.equal("player2", resume_calls[1])
            end)

            it("offers the second holder even when the first declines", function()
                Combat._die_override = 15
                local h1, h2, mover_id = setup_two_holders()

                fire_move(mover_id)
                State.resolve_decision({ overwatch = false })

                assert.is_not_nil(State.pending_decision, "declining must not cancel the other holder's reaction")
                State.resolve_decision({ overwatch = true })

                local exhausted = (State.units[h1].exhausted and 1 or 0) + (State.units[h2].exhausted and 1 or 0)
                assert.are.equal(1, exhausted, "only the accepting holder pays")
                assert.are.equal(1, #resume_calls)
            end)

            it("skips a queued holder whose target the first shot already killed", function()
                Combat._die_override = 20
                local _, _, mover_id = setup_two_holders(4)

                fire_move(mover_id)
                State.resolve_decision({ overwatch = true })

                assert.is_nil(State.units[mover_id], "precondition: the first shot killed the mover")
                assert.is_nil(State.pending_decision, "there is nothing left to shoot at")
                assert.are.equal(1, #resume_calls, "the chain still resumes the mover's flow exactly once")
                assert.are.equal("player2", resume_calls[1])
            end)
        end)

        -- S25 A1: DISPLACEMENT. Overwatch's chain-back (_overwatch_next ->
        -- Phases._resume_after_move) is reachable ONLY from inside its decision
        -- callback, and state.lua owes on_refused to ENQUEUED entries only (the
        -- `_queued` stamp, written by State.enqueue_decision alone --
        -- state.lua:359/:392). A plain-raised Overwatch prompt that got
        -- displaced was therefore dropped with no chain-back: the mover's flow
        -- never resumed, current_activation stayed set, and NOTHING printed.
        --
        -- Overwatch does NOT set rescue_on_clobber, and the S25 A1 review round
        -- 2 reproduction is why. A rescued entry only ever gets back on screen
        -- if some later resolve_decision leaves the slot EMPTY -- the drain
        -- early-returns on a non-nil slot (state.lua:860) -- and every
        -- production callback re-prompts, so a rescued reaction surfaces rounds
        -- later or never (measured for Divine Retribution, combat.lua:455-464).
        -- Meanwhile `resumes_flow` does not mean "nothing is suspended": it
        -- means the MOVE flow is suspended with its outstanding work stashed in
        -- Phases._move_continuation (phases.lua:974, :1370) -- a charge's
        -- bundled attack, execute_granted_move's drain, Trample Through's
        -- resolver_done. That is the SUSPENDED-pipeline case the rule at
        -- effects/templates.lua:~550 says must not rescue: drop and refuse, so
        -- the chain-back runs NOW and the mover's turn is never stranded.
        it("a displaced prompt is dropped and still resumes the mover exactly once (S25 A1)", function()
            local _, mover_id = setup_pair()

            fire_move(mover_id)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("overwatch", State.pending_decision.type)

            local displacer_answered = 0
            State.set_pending_decision({
                type = "a1_displacer",
                callback = function()
                    displacer_answered = displacer_answered + 1
                end,
            })

            assert.are.equal("a1_displacer", State.pending_decision.type, "the displacer took the slot")
            assert.are.equal(
                0,
                #State._decision_queue,
                "no rescue: a rescued entry has no guaranteed promotion point, so it would strand the move flow"
            )
            assert.are.equal(1, #resume_calls, "on_refused chains back immediately -- exactly ONE resume")
            assert.are.equal("player2", resume_calls[1])

            -- The displacer keeps the slot and resolves normally; nothing of
            -- Overwatch's is left behind to resurface later.
            State.resolve_decision(nil)
            assert.are.equal(1, displacer_answered)
            assert.is_nil(State.pending_decision, "the dropped Overwatch prompt must NOT come back")
            assert.are.equal(1, #resume_calls, "the move flow must resume exactly ONCE -- not 0 (freeze), not 2")
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
        end)

        -- S25 A1 review round 2, BLOCKER 2. Reachable only WITH
        -- rescue_on_clobber: state.lua runs a rescued entry's revalidate from
        -- INSIDE set_pending_decision (state.lua:361-370), BEFORE the displacing
        -- decision has had its hook call. Overwatch's revalidate chains back on
        -- failure, and in production that chain-back ends in
        -- Phases._prompt_action() -- another plain set_pending_decision, which
        -- renders and slots ITS decision. The outer call then fires its own hook
        -- with the STALE displacer, painting a prompt the slot no longer holds:
        -- the player sees A while every click resolves B. Dropping the rescue
        -- removes the path structurally (revalidate is never called on
        -- displacement any more) -- this pins that it stays removed.
        it("never renders a prompt that disagrees with the slot when displaced (S25 A1)", function()
            local holder_id, mover_id = setup_pair()

            local renders = {}
            State._on_pending_decision = function(d)
                table.insert(renders, {
                    rendered = d.type,
                    slotted = State.pending_decision and State.pending_decision.type,
                })
            end
            -- Model production's chain-back: _resume_after_move ends in
            -- Phases._prompt_action(), i.e. a plain set_pending_decision.
            Phases._resume_after_move = function(owner)
                table.insert(resume_calls, owner)
                State.set_pending_decision({ type = "a1_next_prompt", callback = function() end })
            end

            fire_move(mover_id)
            -- Stale by the time the displacer arrives: this is what would have
            -- driven the rescue path's revalidate.
            State.units[holder_id].exhausted = true
            State.set_pending_decision({
                type = "a1_displacer",
                callback = function() end,
            })

            -- Detach the hook BEFORE asserting so a failure cannot leak it.
            State._on_pending_decision = nil

            assert.is_true(#renders > 0, "precondition: something rendered")
            for i, r in ipairs(renders) do
                assert.are.equal(
                    r.slotted,
                    r.rendered,
                    "render #" .. i .. ": the painted prompt must be the one in the slot"
                )
            end
            assert.are.equal(1, #resume_calls, "the move flow resumes exactly once")
        end)

        -- S25 A1 review round 2, cross-item drift. A1 taught
        -- _overwatch_prompt_outstanding to read State._decision_queue because
        -- "a plain raise always lands in the slot synchronously" stopped being
        -- true once this prompt enqueued. Phases._yield_after_move rests on the
        -- SAME assumption (it reads State.pending_decision.resumes_flow and
        -- nothing else) and has to learn the same lesson: when the slot is
        -- already occupied as the handler runs, the entry stays QUEUED, the
        -- yield fails, the emitter's tail resumes the mover -- and the
        -- later-promoted prompt's continue_chain() resumes it a SECOND time.
        --
        -- Independent of the rescue_on_clobber removal above: this is the
        -- slot-occupied-at-ENQUEUE case, not the displaced case.
        it("the move emitter yields to a QUEUED Overwatch prompt, not just a slotted one (S25 A1)", function()
            local _, mover_id = setup_pair()

            -- Something unrelated already owns the slot when the handler runs,
            -- so enqueue_decision cannot promote: the entry stays on the queue.
            State.set_pending_decision({
                type = "a1_slot_holder",
                callback = function() end,
            })

            local tail_calls = 0
            local function tail()
                tail_calls = tail_calls + 1
                -- Verbatim: the real move tail ends in _resume_after_move
                -- (phases.lua:932-941), which is stubbed to record here.
                Phases._resume_after_move("player2")
            end

            fire_move(mover_id)
            assert.are.equal("a1_slot_holder", State.pending_decision.type, "precondition: the slot was already taken")
            assert.are.equal(1, #State._decision_queue, "precondition: Overwatch is queued, not live")
            assert.is_true(State._decision_queue[1].resumes_flow, "precondition: the queued entry carries resumes_flow")

            -- Verbatim shape of every on_move_resolved emitter (phases.lua:974,
            -- :1370): yield if a raiser owns the flow, else run the tail now.
            if not Phases._yield_after_move(tail) then
                tail()
            end

            assert.are.equal(0, tail_calls, "the emitter must yield -- the reaction is still owed an answer")
            assert.are.equal(tail, Phases._move_continuation, "the outstanding work must be stashed for the resume")
            assert.are.equal(0, #resume_calls)

            -- Answering the slot holder promotes the queued Overwatch prompt.
            State.resolve_decision(nil)
            assert.are.equal("overwatch", State.pending_decision.type)
            assert.are.equal(0, #resume_calls)

            -- Decline: continue_chain -> _resume_after_move, ONE resume total.
            State.resolve_decision({ overwatch = false })
            assert.are.equal(1, #resume_calls, "the mover must resume exactly ONCE -- not twice")
            assert.are.equal("player2", resume_calls[1])
        end)

        -- The one path where revalidate's OWN continue_chain() is load-bearing:
        -- the DRAIN's revalidate-false drop (state.lua:893). That path fires no
        -- on_refused and no callback -- the entry is simply removed from the
        -- queue -- so if revalidate does not chain back, the mover's flow is
        -- stranded with nothing printed.
        --
        -- The displacement path does NOT exercise it (S25 A1 review round 2,
        -- SHOULD-FIX 3): a dropped displaced entry reaches
        -- should_refuse_displaced (state.lua:392) and gets its on_refused, which
        -- is the same terminal by another road. This spec must reach the drain
        -- instead, so the entry is enqueued while the slot is ALREADY occupied
        -- and never promotes at all.
        it("a queued entry dropped by the drain's revalidate still resumes the mover once (S25 A1)", function()
            local holder_id, mover_id = setup_pair()

            -- Occupy the slot BEFORE the move fires, so the Overwatch entry
            -- goes onto the queue unpromoted (never live, never displaced).
            State.set_pending_decision({
                type = "a1_slot_holder",
                callback = function() end,
            })

            fire_move(mover_id)
            assert.are.equal("a1_slot_holder", State.pending_decision.type, "precondition: the slot was already taken")
            assert.are.equal(1, #State._decision_queue, "precondition: Overwatch is queued, not live")
            assert.are.equal("overwatch", State._decision_queue[1].type)
            assert.are.equal(0, #resume_calls)

            -- Spent by something else (another carrier, a retaliation cost)
            -- while it waited in the queue: the entry is now stale.
            State.units[holder_id].exhausted = true

            -- Answering the slot holder runs the drain, which revalidates and
            -- DROPS the entry. Nothing but revalidate's terminal can resume.
            State.resolve_decision(nil)

            assert.are.equal(0, #State._decision_queue, "a stale entry must not be promoted")
            assert.is_nil(State.pending_decision, "nothing renders for a dropped entry")
            assert.are.equal(1, #resume_calls, "the move flow must resume exactly ONCE, from revalidate's terminal")
            assert.are.equal("player2", resume_calls[1])
            assert.is_false(State._draining_decision_queue)
        end)

        -- S25 A1 review round 2, SHOULD-FIX 4, the Overwatch instance. The
        -- chain-back used to sit AFTER the mutating work with nothing above it:
        -- State.resolve_decision has already set _resolved when it pcalls this
        -- callback (state.lua:643-655), so on_refused can no longer cover a
        -- throw, and continue_chain() would run ZERO times -- the mover's turn
        -- frozen, current_activation still set, nothing printed. The +2 POW
        -- listener must not survive the throw either.
        it("a throw inside the accept branch still resumes the mover exactly once (S25 A1)", function()
            local holder_id, mover_id = setup_pair()

            fire_move(mover_id)
            assert.are.equal("overwatch", State.pending_decision.type)

            Combat.validate_melee_attack = function()
                error("validate blew up mid-reaction")
            end

            State.resolve_decision({ overwatch = true })

            assert.are.equal(1, #resume_calls, "the move flow must resume exactly ONCE despite the throw")
            assert.are.equal("player2", resume_calls[1])
            assert.is_false(
                has_listener("on_compute_stat", "overwatch_pow:" .. holder_id),
                "a throw must not strand the temporary +2 POW listener"
            )
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
        end)

        it("a mover killed by the Overwatch shot still resumes on its own seat", function()
            Combat._die_override = 20
            local _, mover_id = setup_pair({ mover_health = 3 })

            fire_move(mover_id)
            State.resolve_decision({ overwatch = true })

            assert.is_nil(State.units[mover_id], "the +2 POW shot must have defeated the mover")
            assert.are.equal(1, #resume_calls)
            assert.are.equal(
                "player2",
                resume_calls[1],
                "the mover's owner must be captured BEFORE the attack — State.units entry is gone by now"
            )
        end)
    end)

    -- =========================================================
    -- Overwatch on the non-tail on_move_resolved emitters
    -- =========================================================
    -- S21 wired the yield into the three Phases action tails only. The event
    -- has three more non-forced emitters that continue SYNCHRONOUSLY the moment
    -- Events.fire returns — Actions.execute_granted_move, the move branch of
    -- Actions.execute_granted_ap_action, and the Trample Through resolver — and
    -- each of them overwrote the Overwatch prompt one statement after it was
    -- raised. Since the decision now carries player_key, the holder is
    -- physically hot-seated in (main.lua -> Bridge.switch_seat_for_player) and
    -- straight back out for a prompt nobody can click, and their free attack is
    -- silently dropped. (Movement.force_push / force_pull / teleport_unit are
    -- NOT affected: all three set forced = true and the handler early-returns.)
    describe("Overwatch on granted moves (S21 follow-up)", function()
        local function ow_holder(id, pos)
            return make_unit({
                unit_id = id,
                owner = "player2",
                position = pos,
                max_health = 10,
                stats = { acc = 6, pow = "4/2", rng = 10, spd = 4, def = 0, hp = 10 },
                skills = { { name = "Overwatch", level = 2 } },
            })
        end

        local function ally(id, pos)
            return make_unit({
                unit_id = id,
                owner = "player1",
                position = pos,
                max_health = 20,
                stats = { acc = 4, pow = "4/2", rng = 0, spd = 6, def = 0, hp = 20 },
            })
        end

        before_each(function()
            allow_activation("player1")
            State.active_player = "player1"
            Combat._die_override = nil
        end)

        it("execute_granted_move defers its callback to the reaction prompt", function()
            local granter = ally("X", { 0, 1, 0 })
            local mover = ally("Y", { 0, 1, 3 })
            ow_holder("H", { 6, 1, 0 })
            Actions.begin_activation(granter)
            State.current_activation.granted_actions = { { unit_id = mover, action = "move" } }

            local callbacks = 0
            Actions.execute_granted_move(mover, { 4, 1, 0 }, function()
                callbacks = callbacks + 1
            end)

            assert.is_not_nil(State.pending_decision, "the holder must get a prompt")
            assert.are.equal("overwatch", State.pending_decision.type)
            assert.are.equal(0, callbacks, "the granted-move flow must yield, not run on top of the prompt")
            assert.is_not_nil(Phases._move_continuation, "the outstanding work must be stashed for the resume")

            State.resolve_decision({ overwatch = false })

            assert.are.equal(1, callbacks, "declining must resume the granted-move flow exactly once")
            assert.is_nil(Phases._move_continuation)
        end)

        it("execute_granted_ap_action('move') defers its callback to the reaction prompt", function()
            local granter = ally("X", { 0, 1, 0 })
            local mover = ally("Y", { 0, 1, 3 })
            ow_holder("H", { 6, 1, 0 })
            Actions.begin_activation(granter)
            State.current_activation.granted_actions = {
                { unit_id = mover, action = "ap_action", ap_budget = 2 },
            }

            local callbacks = 0
            Actions.execute_granted_ap_action(mover, "move", { destination = { 4, 1, 0 } }, function()
                callbacks = callbacks + 1
            end)

            assert.is_not_nil(State.pending_decision)
            assert.are.equal("overwatch", State.pending_decision.type)
            assert.are.equal(0, callbacks, "the sub-activation must yield, not run on top of the prompt")

            State.resolve_decision({ overwatch = false })

            assert.are.equal(1, callbacks)
        end)

        -- End to end through the real drain, which is where the clobber was
        -- observed: _prompt_granted_move -> execute_granted_move ->
        -- _drain_granted_actions -> _prompt_action, all in one synchronous stack.
        it("survives the granted-action drain instead of being clobbered by _prompt_action", function()
            local granter = ally("X", { 0, 1, 0 })
            local mover = ally("Y", { 0, 1, 3 })
            local holder = ow_holder("H", { 6, 1, 0 })
            Actions.begin_activation(granter)
            State.current_activation.granted_actions = { { unit_id = mover, action = "move" } }

            local raised = {}
            local orig_set = State.set_pending_decision
            State.set_pending_decision = function(d)
                table.insert(raised, tostring(d and d.type))
                return orig_set(d)
            end

            Phases._drain_granted_actions(function()
                Phases._prompt_action()
            end)
            State.resolve_decision({ destination = { 4, 1, 0 } })

            State.set_pending_decision = orig_set

            assert.are.equal(
                "overwatch",
                State.pending_decision and State.pending_decision.type,
                "raised: " .. table.concat(raised, " | ")
            )
            assert.are.equal("player2", State.pending_decision.player_key)

            -- Answering resumes the drain, which then re-prompts the granter.
            Combat._die_override = 20
            State.resolve_decision({ overwatch = true })

            assert.is_true(State.units[holder].exhausted, "the holder must actually get its shot")
            assert.are.equal(
                "action_choose_action",
                State.pending_decision and State.pending_decision.type,
                "the granted drain must resume once the reaction chain ends"
            )
        end)

        it("does not yield when no reaction prompt was raised", function()
            local granter = ally("X", { 0, 1, 0 })
            local mover = ally("Y", { 0, 1, 3 })
            Actions.begin_activation(granter)
            State.current_activation.granted_actions = { { unit_id = mover, action = "move" } }

            local callbacks = 0
            Actions.execute_granted_move(mover, { 4, 1, 0 }, function()
                callbacks = callbacks + 1
            end)

            assert.are.equal(1, callbacks, "the ordinary path must stay synchronous")
            assert.is_nil(Phases._move_continuation)
        end)
    end)

    describe("Distract", function()
        -- Distract reacts on the on_damage_about_to_be_dealt pipeline. The
        -- conversion to a critical graze (1 dmg) MUST happen before damage is
        -- applied, so the handler queues a continuation on payload.continuations
        -- (the Protection / damage_absorb defer pattern) instead of calling
        -- set_pending_decision inline. Driving apply_damage with an on_complete
        -- callback seeds that continuations table — the live async attack path.
        -- The choice envelope is { distract = true|false } so the No button maps
        -- to a truthy value (onDecisionBtn2 ignores a falsy choices[2]).
        it("converts hit damage to 1 on self (Yes)", function()
            State._decision_auto_resolver = function()
                return { distract = true }
            end
            local holder_id = make_unit({
                unit_id = "distract_holder",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
            })
            Combat.apply_damage(holder_id, 7, {
                source = "attack",
                source_unit_id = "enemy",
                source_context = { attack_result = "hit" },
            }, function() end)
            assert.are.equal(9, State.units[holder_id].health) -- only 1 damage
            assert.is_true(State.units[holder_id].exhausted)
            State._decision_auto_resolver = nil
        end)

        it("converts hit damage to 1 on nearby ally (Yes)", function()
            State._decision_auto_resolver = function()
                return { distract = true }
            end
            make_unit({
                unit_id = "distract_holder2",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
            })
            local ally_id = make_unit({
                unit_id = "distract_ally",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            Combat.apply_damage(ally_id, 7, {
                source = "attack",
                source_unit_id = "enemy",
                source_context = { attack_result = "crit_hit" },
            }, function() end)
            assert.are.equal(9, State.units[ally_id].health)
            State._decision_auto_resolver = nil
        end)

        it("No leaves full damage and does not exhaust", function()
            State._decision_auto_resolver = function()
                return { distract = false }
            end
            local holder_id = make_unit({
                unit_id = "distract_holder_no",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
            })
            Combat.apply_damage(holder_id, 7, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function() end)
            assert.are.equal(3, State.units[holder_id].health) -- full 7
            assert.is_falsy(State.units[holder_id].exhausted)
            State._decision_auto_resolver = nil
        end)

        it("does not trigger on graze", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return { distract = true }
            end
            make_unit({
                unit_id = "distract_holder4",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
            })
            local ally_id = make_unit({
                unit_id = "distract_ally2",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 }, -- S103: nearby is 1" (was 2, inside the old 6")
            })
            Combat.apply_damage(ally_id, 3, {
                source = "attack",
                source_context = { attack_result = "graze" },
            }, function() end)
            assert.is_false(decision_called)
            assert.are.equal(7, State.units[ally_id].health)
            State._decision_auto_resolver = nil
        end)

        it("does not trigger when the holder is already exhausted", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return { distract = true }
            end
            local holder_id = make_unit({
                unit_id = "distract_holder_exh",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
            })
            State.units[holder_id].exhausted = true
            Combat.apply_damage(holder_id, 7, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function() end)
            assert.is_false(decision_called)
            assert.are.equal(3, State.units[holder_id].health) -- full damage
            State._decision_auto_resolver = nil
        end)

        it("defers damage via continuations — applied only after the decision resolves", function()
            -- Latent-bug regression: the old handler called set_pending_decision
            -- directly, so the empty continuations list drained immediately and
            -- the hit landed at full strength before the player could answer.
            local holder_id = make_unit({
                unit_id = "distract_defer",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
            })
            local completed = false
            Combat.apply_damage(holder_id, 7, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function()
                completed = true
            end)
            -- Continuation queued the prompt; damage NOT applied yet.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("distract", State.pending_decision.type)
            assert.are.equal(10, State.units[holder_id].health)
            assert.is_false(completed)
            -- Yes → critical graze (1 dmg); drain completes, on_complete fires.
            State.resolve_decision({ distract = true })
            assert.are.equal(9, State.units[holder_id].health)
            assert.is_true(State.units[holder_id].exhausted)
            assert.is_true(completed)
        end)

        -- Regression: main.lua's _on_pending_decision only hot-seats to the
        -- decision's owner when d.player_key is truthy (main.lua:95-97).
        -- Distract is a reactive prompt raised on the DEFENDER's behalf, not
        -- the active/attacking player's -- Persist and Protection both set
        -- player_key = holder.owner for the same reason (templates.lua:856,
        -- :921). Without it, the seat never hands off and the attacker
        -- answers the defender's Distract prompt.
        it(
            "raises the decision with player_key = the Distract bearer's (defender's) owner, not the attacker's",
            function()
                local attacker_id = make_unit({
                    unit_id = "distract_attacker",
                    owner = "player2",
                    max_health = 10,
                    position = { 0, 1, 5 },
                })
                local holder_id = make_unit({
                    unit_id = "distract_pk_holder",
                    owner = "player1",
                    max_health = 10,
                    position = { 0, 1, 0 },
                    skills = { { name = "Distract", level = 1 } },
                })
                Combat.apply_damage(holder_id, 7, {
                    source = "attack",
                    source_unit_id = attacker_id,
                    source_context = { attack_result = "hit" },
                }, function() end)
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("distract", State.pending_decision.type)
                assert.are.equal("player1", State.pending_decision.player_key) -- defender's seat
                assert.are_not.equal("player2", State.pending_decision.player_key) -- NOT the attacker's seat
                State.resolve_decision({ distract = false })
            end
        )

        it("skips the prompt when damage is already fully prevented", function()
            -- Resistance (priority 2) zeroes the hit before the distract
            -- continuation runs; converting to a 1-dmg crit graze would
            -- resurrect prevented damage, so the prompt is skipped.
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return { distract = true }
            end
            local holder_id = make_unit({
                unit_id = "distract_prevented",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 }, { name = "Resistance", level = 9 } },
            })
            Combat.apply_damage(holder_id, 5, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function() end)
            assert.is_false(decision_called)
            assert.are.equal(10, State.units[holder_id].health) -- 5-9 → 0
            State._decision_auto_resolver = nil
        end)

        it("only one of several carriers is prompted once a hit is converted (Yes suppresses the rest)", function()
            -- Two Distract carriers both able to react to the same hit. Once one
            -- accepts and turns it into a critical graze, it is no longer "a hit",
            -- so the others must NOT be prompted again.
            local prompts = 0
            State._decision_auto_resolver = function()
                prompts = prompts + 1
                return { distract = true }
            end
            make_unit({
                unit_id = "dc1",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
            })
            make_unit({
                unit_id = "dc2",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 },
                skills = { { name = "Distract", level = 1 } },
            })
            local tgt = make_unit({
                unit_id = "dmulti_tgt",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0.5 }, -- S103: nearby BOTH carriers (1", was 6")
            })
            Combat.apply_damage(tgt, 7, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function() end)
            assert.are.equal(1, prompts) -- only ONE carrier prompted
            assert.are.equal(9, State.units[tgt].health) -- converted to 1
            State._decision_auto_resolver = nil
        end)

        it("a declining carrier still lets the next carrier be prompted", function()
            local prompts = 0
            State._decision_auto_resolver = function()
                prompts = prompts + 1
                return { distract = prompts >= 2 } -- first No, second Yes
            end
            make_unit({
                unit_id = "dc1b",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
            })
            make_unit({
                unit_id = "dc2b",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 },
                skills = { { name = "Distract", level = 1 } },
            })
            local tgt = make_unit({
                unit_id = "dmulti_tgt2",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0.5 }, -- S103: nearby BOTH carriers (1", was 6")
            })
            Combat.apply_damage(tgt, 7, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function() end)
            assert.are.equal(2, prompts) -- first declined → second still prompted
            assert.are.equal(9, State.units[tgt].health) -- second converted
            State._decision_auto_resolver = nil
        end)

        -- 2026-08-03 second re-audit Item 1 Part B: Distract runs as a
        -- continuation under combat.lua's on_damage_about_to_be_dealt drain
        -- and calls done() ONLY from inside its decision callback
        -- (effects/templates.lua:~1256-1286, currently ~1268). A render
        -- failure must still advance the drain exactly once.
        it("a render failure (on_refused) still completes the damage exactly once, with no graze conversion", function()
            State._on_pending_decision = function(d)
                if d.type == "distract" then
                    error("UI hook blew up rendering the distract prompt")
                end
            end
            local holder_id = make_unit({
                unit_id = "distract_holder_refused",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
            })
            local completed = 0
            Combat.apply_damage(holder_id, 7, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "on_complete must fire exactly once")
            assert.is_nil(State.pending_decision)
            assert.are.equal(3, State.units[holder_id].health, "full damage must land, not the 1-dmg graze")
            assert.is_falsy(State.units[holder_id].exhausted)
            State._on_pending_decision = nil
        end)

        -- S25 A1: see the twin spec in the Persist block for the mechanism.
        -- Distract's prompt suspends the same on_damage_about_to_be_dealt
        -- drain, so a plain raise that got displaced froze the attack
        -- permanently with no diagnostic.
        it("a displaced prompt still completes the damage exactly once (S25 A1)", function()
            local holder_id = make_unit({
                unit_id = "distract_displaced",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
            })
            local completed = 0
            Combat.apply_damage(holder_id, 7, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function()
                completed = completed + 1
            end)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("distract", State.pending_decision.type)
            assert.are.equal(0, completed, "precondition: the drain is suspended behind the prompt")

            local displacer_answered = 0
            State.set_pending_decision({
                type = "a1_displacer",
                callback = function()
                    displacer_answered = displacer_answered + 1
                end,
            })

            assert.are.equal(1, completed, "the damage drain must advance exactly ONCE -- not 0 (freeze), not 2")
            assert.are.equal("a1_displacer", State.pending_decision.type, "the displacer keeps the slot")
            assert.are.equal(0, #State._decision_queue, "async drain: Distract must NOT be rescued onto the queue")
            assert.are.equal(3, State.units[holder_id].health, "full damage lands, not the 1-dmg graze")
            assert.is_falsy(State.units[holder_id].exhausted)

            State.resolve_decision(nil)
            assert.are.equal(1, displacer_answered)
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
        end)
    end)

    describe("Pull", function()
        local function dist(a, b)
            local ax = a[1] or a.x
            local az = a[3] or a.z
            local bx = b[1] or b.x
            local bz = b[3] or b.z
            return math.sqrt((ax - bx) * (ax - bx) + (az - bz) * (az - bz))
        end

        -- Build a typical ranged-hit event payload. Real Actions.perform_attack
        -- includes `continuations = {}` and the post-event flow drains it
        -- before the action's callback; we mirror that here via fire_and_drain
        -- so the Pull handler can use the continuations pattern (deferring
        -- the prompt past the next-action set_pending_decision clobber).
        local function ranged_hit_event(attacker_id, target_id)
            return {
                attacker_id = attacker_id,
                target_id = target_id,
                attack_type = "ranged",
                result = { result_type = "hit", damage = 1, is_critical = false },
                defeated = false,
                retaliators = {},
                continuations = {},
            }
        end

        local function fire_and_drain(ev)
            Events.fire("on_attack_resolved", ev)
            for _, cont in ipairs(ev.continuations or {}) do
                cont(function() end)
            end
        end

        -- Real Pull goes through UI_Decision.show_pull_prompt (lua/ui.lua),
        -- which raises a pull_decision via State.set_pending_decision so the
        -- _decision_auto_resolver can drive it. ui.lua isn't loaded in this
        -- spec, so install a stub that mirrors the real wrapper exactly
        -- (same as registry_spec does for show_knockback_prompt).
        before_each(function()
            _G.UI_Decision = _G.UI_Decision or {}
            _G.UI_Decision.show_pull_prompt = function(opts)
                local bearer = opts.bearer_id and State.units[opts.bearer_id]
                local owner = (bearer and bearer.owner) or State.active_player
                State.set_pending_decision({
                    type = "pull_decision",
                    player_key = owner,
                    unit_id = opts.bearer_id,
                    context = {
                        bearer_id = opts.bearer_id,
                        target_id = opts.target_id,
                        max_inches = opts.max_inches or 1,
                        standoff = opts.standoff,
                    },
                    callback = function(choice)
                        local distance = 0
                        if type(choice) == "number" then
                            distance = choice
                        elseif type(choice) == "table" and type(choice.distance) == "number" then
                            distance = choice.distance
                        end
                        opts.on_resolve(distance)
                    end,
                })
            end
        end)

        after_each(function()
            if _G.UI_Decision then
                _G.UI_Decision.show_pull_prompt = nil
            end
        end)

        it("pulls target toward bearer on a ranged hit", function()
            State._decision_auto_resolver = function()
                return 6
            end
            local bearer_id = make_unit({
                unit_id = "pull_bearer",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Pull", level = 6 } },
            })
            local enemy_id = make_unit({
                unit_id = "pull_enemy",
                owner = "player2",
                max_health = 10,
                position = { 4, 1, 0 },
            })
            local start_d = dist(State.units[enemy_id].position, State.units[bearer_id].position)
            fire_and_drain(ranged_hit_event(bearer_id, enemy_id))
            local end_d = dist(State.units[enemy_id].position, State.units[bearer_id].position)
            assert.is_true(end_d < start_d - 0.001)
            State._decision_auto_resolver = nil
        end)

        it("also triggers on crit_hit", function()
            State._decision_auto_resolver = function()
                return 6
            end
            local bearer_id = make_unit({
                unit_id = "pull_bearer_crit",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Pull", level = 6 } },
            })
            local enemy_id = make_unit({
                unit_id = "pull_enemy_crit",
                owner = "player2",
                max_health = 10,
                position = { 4, 1, 0 },
            })
            local start_d = dist(State.units[enemy_id].position, State.units[bearer_id].position)
            local ev = ranged_hit_event(bearer_id, enemy_id)
            ev.result.result_type = "crit_hit"
            fire_and_drain(ev)
            local end_d = dist(State.units[enemy_id].position, State.units[bearer_id].position)
            assert.is_true(end_d < start_d - 0.001)
            State._decision_auto_resolver = nil
        end)

        it("does not trigger on melee hit", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return true
            end
            local bearer_id = make_unit({
                unit_id = "pull_bearer_melee",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Pull", level = 4 } },
            })
            local enemy_id = make_unit({
                unit_id = "pull_enemy_melee",
                owner = "player2",
                max_health = 10,
                position = { 3, 1, 0 },
            })
            local start_pos = { State.units[enemy_id].position[1], State.units[enemy_id].position[3] }
            local ev = ranged_hit_event(bearer_id, enemy_id)
            ev.attack_type = "melee"
            fire_and_drain(ev)
            assert.is_false(decision_called)
            local now_pos = { State.units[enemy_id].position[1], State.units[enemy_id].position[3] }
            assert.are.equal(start_pos[1], now_pos[1])
            assert.are.equal(start_pos[2], now_pos[2])
            State._decision_auto_resolver = nil
        end)

        it("does not trigger on ranged miss", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return true
            end
            local bearer_id = make_unit({
                unit_id = "pull_bearer_miss",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Pull", level = 4 } },
            })
            local enemy_id = make_unit({
                unit_id = "pull_enemy_miss",
                owner = "player2",
                max_health = 10,
                position = { 3, 1, 0 },
            })
            local ev = ranged_hit_event(bearer_id, enemy_id)
            ev.result.result_type = "miss"
            fire_and_drain(ev)
            assert.is_false(decision_called)
            State._decision_auto_resolver = nil
        end)

        it("does not trigger on ranged graze", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return true
            end
            local bearer_id = make_unit({
                unit_id = "pull_bearer_graze",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Pull", level = 4 } },
            })
            local enemy_id = make_unit({
                unit_id = "pull_enemy_graze",
                owner = "player2",
                max_health = 10,
                position = { 3, 1, 0 },
            })
            local ev = ranged_hit_event(bearer_id, enemy_id)
            ev.result.result_type = "graze"
            fire_and_drain(ev)
            assert.is_false(decision_called)
            State._decision_auto_resolver = nil
        end)

        it("does not trigger when bearer is not the attacker", function()
            local decision_called = false
            State._decision_auto_resolver = function()
                decision_called = true
                return true
            end
            make_unit({
                unit_id = "pull_bearer_other",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Pull", level = 4 } },
            })
            local enemy_id = make_unit({
                unit_id = "pull_enemy_other",
                owner = "player2",
                max_health = 10,
                position = { 3, 1, 0 },
            })
            local other_attacker = make_unit({
                unit_id = "pull_other_attacker",
                owner = "player1",
                max_health = 10,
                position = { 5, 1, 0 },
            })
            fire_and_drain(ranged_hit_event(other_attacker, enemy_id))
            assert.is_false(decision_called)
            State._decision_auto_resolver = nil
        end)

        it("declined decision (distance=0) leaves target in place", function()
            State._decision_auto_resolver = function()
                return 0
            end
            local bearer_id = make_unit({
                unit_id = "pull_bearer_decline",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Pull", level = 6 } },
            })
            local enemy_id = make_unit({
                unit_id = "pull_enemy_decline",
                owner = "player2",
                max_health = 10,
                position = { 4, 1, 0 },
            })
            local start_pos = { State.units[enemy_id].position[1], State.units[enemy_id].position[3] }
            fire_and_drain(ranged_hit_event(bearer_id, enemy_id))
            local now_pos = { State.units[enemy_id].position[1], State.units[enemy_id].position[3] }
            assert.are.equal(start_pos[1], now_pos[1])
            assert.are.equal(start_pos[2], now_pos[2])
            State._decision_auto_resolver = nil
        end)

        it("Trapjaw Chain: ranged hit + accepted pull deals 3 damage to pulled enemy", function()
            _G.CARD_DB["Trapjaw Chain"] = {
                card_type = "relic",
                skills = { { name = "Pull", level = 6 }, { name = "Range", level = 6 } },
            }
            -- The Pull handler now stops the pulled unit at rim-to-rim plus a
            -- small visual gap (~1.75" centers for default standees), which is
            -- still within engagement range RIM-to-rim. In live TTS, Bridge
            -- implements rim distance; here we install a minimal mock so the
            -- engagement detection in Engagement.update sees the post-pull
            -- distance as engaged, mirroring real behavior.
            local saved_bridge = _G.Bridge
            _G.Bridge = {
                get_base_radius = function()
                    return 0.75
                end,
                within_rim = function(uid_a, uid_b, range_inches)
                    local ua = State.units[uid_a]
                    local ub = State.units[uid_b]
                    if not ua or not ub then
                        return false
                    end
                    local center = Movement.to_inches(Movement.distance(ua.position, ub.position))
                    local rim = math.max(0, center - 0.75 - 0.75)
                    return rim <= range_inches + 0.001
                end,
                rim_distance_inches = function(uid_a, uid_b)
                    local ua = State.units[uid_a]
                    local ub = State.units[uid_b]
                    if not ua or not ub then
                        return math.huge
                    end
                    local center = Movement.to_inches(Movement.distance(ua.position, ub.position))
                    return math.max(0, center - 0.75 - 0.75)
                end,
            }
            State._decision_auto_resolver = function()
                return 6
            end
            local bearer_id = make_unit({
                unit_id = "trapjaw_pull_bearer",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
            })
            EffectRegistry.equip_attachment(bearer_id, "Trapjaw Chain")
            local enemy_id = make_unit({
                unit_id = "trapjaw_pull_enemy",
                owner = "player2",
                max_health = 10,
                position = { 3, 1, 0 },
            })
            Engagement.update()
            fire_and_drain(ranged_hit_event(bearer_id, enemy_id))
            assert.are.equal(7, State.units[enemy_id].health)
            State._decision_auto_resolver = nil
            _G.Bridge = saved_bridge
        end)

        it("defers the prompt via data.continuations (not synchronous set_pending_decision)", function()
            local resolver_called = false
            State._decision_auto_resolver = function()
                resolver_called = true
                return 6
            end
            local bearer_id = make_unit({
                unit_id = "pull_bearer_defer",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Pull", level = 6 } },
            })
            local enemy_id = make_unit({
                unit_id = "pull_enemy_defer",
                owner = "player2",
                max_health = 10,
                position = { 4, 1, 0 },
            })
            local ev = ranged_hit_event(bearer_id, enemy_id)
            Events.fire("on_attack_resolved", ev)
            -- Prompt has NOT been shown yet — Pull handler queued a
            -- continuation instead. This is what survives the next-action
            -- set_pending_decision clobber in the live action flow.
            assert.is_false(resolver_called)
            assert.are.equal(1, #ev.continuations)
            -- Now drain (mirroring Actions.perform_attack's drain) → prompt fires.
            for _, cont in ipairs(ev.continuations) do
                cont(function() end)
            end
            assert.is_true(resolver_called)
            State._decision_auto_resolver = nil
        end)

        it("pull stops with rim gap inside engagement range (no base overlap)", function()
            State._decision_auto_resolver = function()
                return 10
            end
            local bearer_id = make_unit({
                unit_id = "pull_bearer_rim",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Pull", level = 10 } }, -- big pull to ensure cap kicks in
            })
            local enemy_id = make_unit({
                unit_id = "pull_enemy_rim",
                owner = "player2",
                max_health = 10,
                position = { 5, 1, 0 },
            })
            fire_and_drain(ranged_hit_event(bearer_id, enemy_id))
            local end_d = dist(State.units[enemy_id].position, State.units[bearer_id].position)
            -- Standoff = r_a + r_b + 0.25 = 0.75 + 0.75 + 0.25 = 1.75" centers.
            -- That leaves a 0.25" rim gap (still within ENGAGEMENT_RANGE=1).
            assert.is_near(1.75, end_d, 0.1)
            -- And must NOT overlap the bearer's base (centers > sum of radii).
            assert.is_true(end_d > 1.5 - 0.001)
            State._decision_auto_resolver = nil
        end)

        it("partial-distance pick pulls by exactly the chosen amount (not the full level)", function()
            -- Pull-5 carrier; player picks 2". Target starts 5" away → should
            -- end ~3" away (centers moved by 2"), not pulled all the way in.
            State._decision_auto_resolver = function()
                return 2
            end
            local bearer_id = make_unit({
                unit_id = "pull_bearer_partial",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                skills = { { name = "Pull", level = 5 } },
            })
            local enemy_id = make_unit({
                unit_id = "pull_enemy_partial",
                owner = "player2",
                max_health = 10,
                position = { 5, 1, 0 },
            })
            fire_and_drain(ranged_hit_event(bearer_id, enemy_id))
            local end_d = dist(State.units[enemy_id].position, State.units[bearer_id].position)
            assert.is_near(3.0, end_d, 0.1)
            State._decision_auto_resolver = nil
        end)

        it("Trapjaw Chain: partial-distance pull that ends inside engagement still triggers trap", function()
            _G.CARD_DB["Trapjaw Chain"] = {
                card_type = "relic",
                skills = { { name = "Pull", level = 6 }, { name = "Range", level = 6 } },
            }
            local saved_bridge = _G.Bridge
            _G.Bridge = {
                get_base_radius = function()
                    return 0.75
                end,
                within_rim = function(uid_a, uid_b, range_inches)
                    local ua = State.units[uid_a]
                    local ub = State.units[uid_b]
                    if not ua or not ub then
                        return false
                    end
                    local center = Movement.to_inches(Movement.distance(ua.position, ub.position))
                    local rim = math.max(0, center - 0.75 - 0.75)
                    return rim <= range_inches + 0.001
                end,
                rim_distance_inches = function(uid_a, uid_b)
                    local ua = State.units[uid_a]
                    local ub = State.units[uid_b]
                    if not ua or not ub then
                        return math.huge
                    end
                    local center = Movement.to_inches(Movement.distance(ua.position, ub.position))
                    return math.max(0, center - 0.75 - 0.75)
                end,
            }
            -- Target starts 3" away. Player picks a partial pull of 2" → target
            -- ends at center distance 1" (well inside engagement RIM ≤ 1"
            -- with radii 0.75+0.75=1.5 ... wait: with center=1 and radii sum
            -- 1.5 the rim is 0, so it's still engaged). Trap should fire.
            State._decision_auto_resolver = function()
                return 2
            end
            local bearer_id = make_unit({
                unit_id = "trapjaw_partial_bearer",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
            })
            EffectRegistry.equip_attachment(bearer_id, "Trapjaw Chain")
            local enemy_id = make_unit({
                unit_id = "trapjaw_partial_enemy",
                owner = "player2",
                max_health = 10,
                position = { 3, 1, 0 },
            })
            Engagement.update()
            fire_and_drain(ranged_hit_event(bearer_id, enemy_id))
            assert.are.equal(7, State.units[enemy_id].health)
            State._decision_auto_resolver = nil
            _G.Bridge = saved_bridge
        end)
    end)

    -- =========================================================
    -- Spell Immunity -- the TEMPLATES-side contract, and only that.
    --
    -- What used to sit here were three specs calling a two-arg SYNCHRONOUS
    -- Spells.check_spell_immunity(uid, spell_name) and asserting on its return
    -- value. They were green against a function that could not work: it raised
    -- a decision and then returned an upvalue the player had not answered yet,
    -- so in production (State._decision_auto_resolver == nil, callback fired
    -- later from State.resolve_decision) it could only ever return false. And
    -- it had ZERO callers -- the prompt was decorative. The specs passed only
    -- because they set the auto-resolver themselves, which makes
    -- State.set_pending_decision invoke the callback inline. Setting the
    -- auto-resolver to test a decision-raising function is exactly how a spec
    -- stops testing production; nothing here does it any more.
    --
    -- The rebuilt CPS primitive (S24 Stage 6) is covered against the REAL
    -- decision slot, with no auto-resolver, in spec/effects/spells_spec.lua
    -- ("Spell Immunity" -- prompt shape, defender's seat, envelope field,
    -- sequential walk, anchor abort). Re-testing it from this file would just
    -- be spells.lua covered from the wrong seat, so it is deliberately absent.
    --
    -- What IS a templates concern -- and what those three specs never touched
    -- -- is the registration contract: this skill installs NO event handler,
    -- and the only thing that makes it reachable at all is that
    -- EffectRegistry.has_skill can see it. If a future refactor "helpfully"
    -- gave it an on_damage_about_to_be_dealt handler like its interactive_*
    -- neighbours, or renamed the skill so has_skill stopped matching, the
    -- spells.lua gate would go quiet with every spells_spec test still green.
    -- =========================================================

    describe("Spell Immunity (registration contract)", function()
        it("installs NO event handler -- the check is resolution-time, not event-driven", function()
            local uid = make_unit({
                unit_id = "immune_unit",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Spell Immunity", level = 1 } },
            })
            -- Every other interactive_* template registers at least one
            -- Events.on under "<unit_id>:<skill_name>" (Persist and Distract on
            -- on_damage_about_to_be_dealt, Overwatch on on_move_resolved, Pull
            -- on on_attack_resolved). Spell Immunity registers nothing on
            -- purpose: there is no event to hang "a spell is about to affect
            -- you" on, so spells.lua asks at resolution time instead.
            assert.is_nil(Events._handlers_by_source[uid .. ":Spell Immunity"])
        end)

        it("is discoverable through EffectRegistry.has_skill -- spells.lua's only hook", function()
            local uid = make_unit({
                unit_id = "immune_unit2",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Spell Immunity", level = 1 } },
            })
            -- has_skill returns the LEVEL, never the boolean `true`. The gate in
            -- Spells.check_spell_immunity is a truthiness test for exactly this
            -- reason -- written as `== true` it would never match, and the skill
            -- would be silently inert again.
            assert.are.equal(1, EffectRegistry.has_skill(uid, "Spell Immunity"))
            assert.are_not.equal(true, EffectRegistry.has_skill(uid, "Spell Immunity"))
        end)

        it("reports false for a unit that does not have it", function()
            local uid = make_unit({
                unit_id = "normal_unit",
                owner = "player1",
                max_health = 10,
                skills = {},
            })
            assert.is_false(EffectRegistry.has_skill(uid, "Spell Immunity"))
        end)
    end)

    -- =========================================================
    -- Skill damage must defeat units it drops to <= 0 HP.
    -- Regression: template handlers called Combat.apply_damage with no
    -- check_defeat/process_defeat follow-up, so a unit dropped to <= 0 by a
    -- skill stayed on the table (Session 2 Bug 1, recurring). See
    -- project_apply_damage_no_defeat memory.
    -- =========================================================

    describe("skill damage defeats units (apply_damage + defeat)", function()
        it("Dire defeats an engaged enemy it drops to <= 0", function()
            local dire_unit = make_unit({
                unit_id = "dire_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Dire", level = 3 } },
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 10,
                health = 2, -- Dire 3 is lethal
            })
            Engagement.update()
            assert.is_true(Engagement.is_engaged_with(dire_unit, enemy))
            allow_activation("player2")
            Actions.begin_activation(enemy)
            assert.is_nil(State.units[enemy]) -- defeated and removed
        end)

        it("Noxious Fumes defeats an enemy it drops to <= 0", function()
            make_unit({
                unit_id = "fumes_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Noxious Fumes", level = 2 } },
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 4, 1, 0 },
                max_health = 10,
                health = 2, -- Noxious Fumes 2 is lethal
            })
            allow_activation("player2")
            Actions.begin_activation(enemy)
            assert.is_nil(State.units[enemy])
        end)

        it("Death Throes defeats nearby units it drops to <= 0", function()
            local doomed = make_unit({
                unit_id = "doomed",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Death Throes", level = 4 } },
                max_health = 10,
                health = 1,
            })
            local nearby_enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 2.5, 1, 0 },
                max_health = 10,
                health = 3, -- Death Throes 4 is lethal
            })
            Combat.apply_damage(doomed, 10)
            Combat.process_defeat(doomed, "enemy1")
            assert.is_nil(State.units[nearby_enemy]) -- killed by the death burst
        end)

        it("Death Throes damage is measured rim-to-rim, not center-to-center", function()
            local saved_bridge = _G.Bridge
            _G.Bridge = {
                get_base_radius = function()
                    return 0.75
                end,
                within_rim = function(uid_a, uid_b, range_inches)
                    local ua = State.units[uid_a]
                    local ub = State.units[uid_b]
                    if not ua or not ub then
                        return false
                    end
                    local center = Movement.to_inches(Movement.distance(ua.position, ub.position))
                    return math.max(0, center - 0.75 - 0.75) <= range_inches + 0.001
                end,
            }
            local doomed = make_unit({
                unit_id = "dt_rim_doomed",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Death Throes", level = 4 } },
                max_health = 10,
                health = 1,
            })
            -- Center 4.5" from the doomed unit → outside 3" center-to-center, but
            -- rim-to-rim (4.5 - 0.75 - 0.75 = 3.0") is within 3" → must take damage.
            local rim_enemy = make_unit({
                unit_id = "dt_rim_enemy",
                owner = "player2",
                position = { 4.5, 1, 0 },
                max_health = 10,
                health = 10,
            })
            Combat.apply_damage(doomed, 10)
            Combat.process_defeat(doomed, "dt_rim_enemy")
            _G.Bridge = saved_bridge
            assert.are.equal(6, State.units[rim_enemy].health) -- 10 - 4 death burst
        end)

        it("Devastate defeats a target the crit bonus drops to <= 0", function()
            local attacker = make_unit({
                unit_id = "dev",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Devastate", level = 3 } },
                stats = { acc = 0, pow = "5/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 20,
                health = 9, -- survives the 7 hit but not 7 + 3 Devastate
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 20 -- crit: 5+2=7 damage + 3 Devastate bonus = 10
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.is_nil(State.units["target1"])
        end)

        it("Rend defeats a target the second-hit bonus drops to <= 0", function()
            local attacker = make_unit({
                unit_id = "rend",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Rend", level = 5 } },
                stats = { acc = 20, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 30,
                health = 7, -- first hit 3 -> 4; second hit 3 + Rend 5 = 8 is lethal
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 30 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 10
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.are.equal(4, State.units["target1"].health) -- survived first hit
            State.current_activation.ap = 1
            Combat._die_override = 10
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.is_nil(State.units["target1"]) -- killed by the Rend bonus
        end)

        it("Decaying defeats the unit when self-damage drops it to <= 0", function()
            local uid = make_unit({
                unit_id = "decay",
                owner = "player1",
                skills = { { name = "Decaying", level = 2 } },
                max_health = 10,
                health = 2, -- Decaying 2 is lethal
            })
            allow_activation("player1")
            Actions.begin_activation(uid)
            assert.is_nil(State.units[uid]) -- self-defeated on activation
        end)

        it("Recoil defeats the attacker when self-damage drops it to <= 0", function()
            local attacker = make_unit({
                unit_id = "recoil",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Recoil", level = 1 } },
                stats = { acc = 20, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
                max_health = 10,
                health = 1, -- Recoil 1 is lethal
            })
            make_unit({
                unit_id = "target1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 20,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            allow_activation("player1")
            Actions.begin_activation(attacker)
            Combat._die_override = 10
            Actions.perform_attack(attacker, "target1", "melee", function() end)
            assert.is_nil(State.units[attacker]) -- self-defeated by recoil
        end)
    end)

    -- =========================================================
    -- Turn flow: a unit defeated AT its own activation-start (Dire /
    -- Noxious Fumes / Decaying) must hand off the turn, not freeze. The
    -- engine (process_defeat) clears current_activation, but the Phases UI
    -- driver previously called _prompt_action() on the now-nil activation,
    -- which silently returned -> no next-player prompt -> soft-lock.
    -- Live-reported 2026-06-03 (Dire kill froze the UI). Twin of the
    -- move/retaliation free-hit fix at phases.lua after_retaliation.
    -- =========================================================

    describe("defeat at activation-start hands off the turn (no freeze)", function()
        it("Dire killing the activating enemy advances active_player", function()
            State.initiative = "player1"
            make_unit({
                unit_id = "dire_src",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Dire", level = 3 } },
            })
            local enemy = make_unit({
                unit_id = "enemy1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 10,
                health = 2, -- Dire 3 is lethal
            })
            Engagement.update()
            assert.is_true(Engagement.is_engaged_with("dire_src", enemy))
            -- player2's turn to activate its own (doomed) unit
            State.active_player = "player2"
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }

            Phases._action_activate("player2", enemy)

            assert.is_nil(State.units[enemy]) -- defeated by Dire at activation-start
            assert.is_nil(State.current_activation) -- activation torn down
            -- Turn handed off to the other player instead of freezing on player2.
            assert.are.equal("player1", State.active_player)
        end)

        it("Decaying self-killing at activation-start advances active_player", function()
            State.initiative = "player1"
            local doomed = make_unit({
                unit_id = "decay",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Decaying", level = 3 } },
                max_health = 10,
                health = 2, -- Decaying 3 is lethal
            })
            make_unit({
                unit_id = "p2unit",
                owner = "player2",
                position = { 6, 1, 0 },
                max_health = 10,
            })
            State.active_player = "player1"
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }

            Phases._action_activate("player1", doomed)

            assert.is_nil(State.units[doomed]) -- self-defeated on activation
            assert.is_nil(State.current_activation)
            assert.are.equal("player2", State.active_player) -- handed off
        end)
    end)

    -- =========================================================
    -- Cleave immediate free-attack flow (TODO 6, S13)
    -- =========================================================
    -- Cleave's grant (free_melee_attack) is consumed by an immediate prompt
    -- after the triggering attack resolves (game_rules §15: "immediately — not
    -- deferred"). Phases._drain_cleave_attacks drives it: prompt a melee target
    -- or Decline; a picked target fires a 0-AP melee attack; chains on re-kill;
    -- a grant with no reachable melee enemy is dropped (not banked).

    describe("Cleave immediate free-attack flow", function()
        -- A Cleave carrier + two enemies in melee reach: "victim" (1 HP, killed
        -- by the triggering attack) and "bystander" (20 HP, the free-attack
        -- target offered by the prompt; survives so chaining doesn't fire).
        local function setup_cleaver_and_two_enemies()
            local cleaver = make_unit({
                unit_id = "cleaver",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Cleave", level = 1 } },
                stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "victim",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 1,
                health = 1,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
            })
            make_unit({
                unit_id = "bystander",
                owner = "player2",
                position = { 0, 1, 0.5 },
                max_health = 20,
                health = 20,
                stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
            })
            allow_activation("player1")
            Actions.begin_activation(cleaver)
            return cleaver
        end

        it("_drain_cleave_attacks with no grant calls after_fn and sets no decision", function()
            local cleaver = make_unit({ unit_id = "cleaver", owner = "player1" })
            allow_activation("player1")
            Actions.begin_activation(cleaver)
            local after_called = false
            Phases._drain_cleave_attacks(cleaver, function()
                after_called = true
            end)
            assert.is_true(after_called)
            assert.is_nil(State.pending_decision)
        end)

        it("_drain_cleave_attacks with a grant + melee target prompts cleave_attack", function()
            local cleaver = setup_cleaver_and_two_enemies()
            State.units["victim"] = nil -- victim already defeated
            State.current_activation.free_melee_attack = true
            Phases._drain_cleave_attacks(cleaver, function() end)
            assert.is_truthy(State.pending_decision)
            assert.are.equal("cleave_attack", State.pending_decision.type)
            local found = false
            for _, t in ipairs(State.pending_decision.context.targets) do
                if t.unit_id == "bystander" then
                    found = true
                end
            end
            assert.is_true(found)
        end)

        it("_drain_cleave_attacks with a grant but no melee target drops the grant", function()
            local cleaver = make_unit({
                unit_id = "cleaver",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({ -- far enemy, out of melee reach
                unit_id = "faraway",
                owner = "player2",
                position = { 30, 1, 0 },
                max_health = 10,
            })
            allow_activation("player1")
            Actions.begin_activation(cleaver)
            State.current_activation.free_melee_attack = true
            local after_called = false
            Phases._drain_cleave_attacks(cleaver, function()
                after_called = true
            end)
            assert.is_true(after_called)
            assert.is_false(Actions.has_free_melee_attack()) -- grant dropped, not banked
            assert.is_nil(State.pending_decision)
        end)

        it("cleave_attack decline drops the grant and calls after_fn", function()
            local cleaver = setup_cleaver_and_two_enemies()
            State.units["victim"] = nil
            State.current_activation.free_melee_attack = true
            local after_called = false
            Phases._drain_cleave_attacks(cleaver, function()
                after_called = true
            end)
            State.pending_decision.callback("decline")
            assert.is_true(after_called)
            assert.is_false(Actions.has_free_melee_attack())
        end)

        it("cleave_attack target pick fires a 0-AP free melee attack", function()
            local cleaver = setup_cleaver_and_two_enemies()
            State.units["victim"] = nil
            State.current_activation.free_melee_attack = true
            local ap_before = State.current_activation.ap
            Phases._drain_cleave_attacks(cleaver, function() end)
            Combat._die_override = 5 -- non-lethal: 20-HP bystander survives, no chain
            State.pending_decision.callback({ target_id = "bystander", attack_type = "melee" })
            assert.are.equal(ap_before, State.current_activation.ap) -- AP unchanged (free)
            assert.is_false(Actions.has_free_melee_attack()) -- grant consumed
            assert.is_truthy(State.units["bystander"]) -- survived
            assert.is_true(State.units["bystander"].health < 20) -- took damage
        end)

        it("a Cleave melee kill prompts the free attack instead of the normal menu", function()
            local cleaver = setup_cleaver_and_two_enemies()
            Combat._die_override = 20 -- crit, kills the 1-HP victim
            Phases._action_attack(cleaver, "victim", "melee")
            -- The regression that proves the no-op is gone: after the kill the
            -- immediate Cleave prompt is up, NOT the normal action menu.
            assert.is_truthy(State.pending_decision)
            assert.are.equal("cleave_attack", State.pending_decision.type)
        end)
    end)
end)
