-- S53 Stage 3: CA-31 + RP-7 -- named bonus damage, and two +4-on-crit leaks.
--
-- Rules (game_rules.md §6.3, :245 and :249): a natural 1 is "always exactly 1
-- damage. No power modifiers from abilities apply. BUT effects that say 'deal
-- bonus damage' (Smite, Rites of Might) DO still apply." Rites of Might: "an
-- ally's next attack deals X extra damage" -- on EVERY result, consumed once.
-- POW modifiers apply ONCE to a crit (crit = pow_hit + pow_graze + pow_mod),
-- ruling R-S52-5 (the Brutal Charge fix).
--
-- The engine channel this pins: Combat.resolve_attack classifies the die from
-- acc/def/pow_hit/pow_graze/pow_mod, THEN reads ONE virtual stat
-- `bonus_damage` (base 0) and adds it to all four results, crit_graze
-- included. Rites of Might registers on that stat only. Overwatch and
-- Rebounding Throw give their +2 through `pow_mod`. The three out-of-resolver
-- recalcs (Disembody hit->graze, Thunderous Devastation graze->hit and
-- hit->crit) re-add `result.bonus_damage` instead of dropping it.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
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
require("placement")
require("phases")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S53 bonus damage channel (CA-31 / RP-7)", function()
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
        State.pending_decision = nil
        Combat._die_override = nil
        Combat._die_override_persist = false
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        Combat._die_override = nil
        Combat._die_override_persist = false
    end)

    local function make_unit(opts)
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

    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 20
    end

    ---How many of `player_key`'s units are engaged -- Rites of Might's X.
    local function engaged_allies(player_key)
        local n = 0
        for uid, u in pairs(State.units) do
            if u.owner == player_key and #Engagement.get_engaged_enemies(uid) > 0 then
                n = n + 1
            end
        end
        return n
    end

    local function cast(card_name, targets)
        give_spell("player1", card_name, 20)
        local res = Spells.play_spell("player1", card_name, targets)
        assert.is_table(res)
        assert.is_true(res.valid, "PRECONDITION: " .. card_name .. " must cast (" .. tostring(res.reason) .. ")")
        return res
    end

    -- =====================================================================
    -- Rites of Might through Combat.resolve_attack (a)-(f), and the no-op
    -- guard (k). Attacker pow "4/2", acc 5; defender def 10:
    --   die 20 -> crit_hit, die 15 -> hit (20 >= 10), die 3 -> graze (8 < 10),
    --   die 1 -> crit_graze. Two engaged player1 units -> N = 2.
    -- =====================================================================

    local N = 2

    ---Seed the attacker, a second engaged ally, the enemy and (optionally)
    ---cast Rites of Might on the attacker.
    ---@return string ally, string enemy
    local function seed(with_rites)
        local caster = make_unit({ unit_id = "bd_caster", owner = "player1", position = { -8, 1, 0 } })
        activate(caster)
        local ally = make_unit({
            unit_id = "bd_ally",
            owner = "player1",
            position = { 0, 1, 0 },
            stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
        })
        make_unit({
            unit_id = "bd_ally2",
            owner = "player1",
            position = { 1, 1, 0 },
            stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 10 },
        })
        local enemy = make_unit({
            unit_id = "bd_enemy",
            owner = "player2",
            position = { 0.5, 1, 0 },
            max_health = 40,
            stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 40 },
        })
        Engagement.update()
        assert.are.equal(N, engaged_allies("player1"), "PRECONDITION: two engaged allies, so X = 2")
        if with_rites then
            cast("Rites of Might", { ally })
        end
        return ally, enemy
    end

    describe("Rites of Might rides bonus_damage", function()
        it("(a) a natural 1 deals 1 + X, and the latch is consumed", function()
            local ally, enemy = seed(true)
            local r = Combat.resolve_attack(ally, enemy, "melee", 1)
            assert.are.equal("crit_graze", r.result_type)
            assert.are.equal(1 + N, r.damage, "a natural 1 still takes named bonus damage (FAQ, §6.3)")
            assert.are.equal(N, r.bonus_damage)
            local again = Combat.resolve_attack(ally, enemy, "melee", 15)
            assert.are.equal(4, again.damage, "the natural 1 spent the buff -- the next attack deals base")
        end)

        it("(b) a graze deals pow_graze + X (RP-7)", function()
            local ally, enemy = seed(true)
            local r = Combat.resolve_attack(ally, enemy, "melee", 3)
            assert.are.equal("graze", r.result_type)
            assert.are.equal(2 + N, r.damage, "the graze must not be starved of the bonus")
            assert.are.equal(2, Combat.resolve_attack(ally, enemy, "melee", 3).damage, "and it is spent")
        end)

        it("(c) a hit deals pow_hit + X, once", function()
            local ally, enemy = seed(true)
            local r = Combat.resolve_attack(ally, enemy, "melee", 15)
            assert.are.equal("hit", r.result_type)
            assert.are.equal(4 + N, r.damage)
            assert.are.equal(4, Combat.resolve_attack(ally, enemy, "melee", 15).damage, "spent after one attack")
        end)

        it("(d) a crit deals pow_hit + pow_graze + X -- X once, not 2X", function()
            local ally, enemy = seed(true)
            local r = Combat.resolve_attack(ally, enemy, "melee", 20)
            assert.are.equal("crit_hit", r.result_type)
            assert.are.equal(4 + 2 + N, r.damage)
            assert.are.equal(6, Combat.resolve_attack(ally, enemy, "melee", 20).damage, "spent after one attack")
        end)

        it("(e) a natural-1 preview reports 1 + X and leaves the latch up", function()
            local ally, enemy = seed(true)
            local p1 = Combat.preview_attack(ally, enemy, "melee", 1)
            local p2 = Combat.preview_attack(ally, enemy, "melee", 1)
            assert.are.equal(1 + N, p1.damage)
            assert.are.equal(1 + N, p2.damage, "a preview consumes nothing")
            local real = Combat.resolve_attack(ally, enemy, "melee", 15)
            assert.are.equal(4 + N, real.damage, "the real attack still gets the bonus the previews reported")
            assert.are.equal(4, Combat.resolve_attack(ally, enemy, "melee", 15).damage)
        end)

        it("(f) bonus_damage is read exactly once per resolve_attack, after every pow read", function()
            local ally, enemy = seed(true)
            local reads = {}
            local bonus_rt_at_read
            local orig = Events.fire_pipeline
            finally(function()
                Events.fire_pipeline = orig
            end)
            Events.fire_pipeline = function(event_name, payload, ...)
                if event_name == "on_compute_stat" and payload and payload.unit_id == ally then
                    table.insert(reads, payload.stat_name)
                    if payload.stat_name == "bonus_damage" then
                        -- SNAPSHOT at the read: the context table is shared
                        -- with resolve_attack and is mutated afterwards.
                        bonus_rt_at_read = payload.context and payload.context.result_type
                    end
                end
                return orig(event_name, payload, ...)
            end
            local r = Combat.resolve_attack(ally, enemy, "melee", 15)

            local idx = {}
            local bonus_reads = 0
            for i, name in ipairs(reads) do
                idx[name] = idx[name] or i
                if name == "bonus_damage" then
                    bonus_reads = bonus_reads + 1
                end
            end
            assert.are.equal(1, bonus_reads, "one read, so a latching handler cannot double-dip")
            assert.is_not_nil(idx.pow_hit)
            assert.is_not_nil(idx.pow_graze)
            assert.is_not_nil(idx.pow_mod)
            assert.is_true(idx.bonus_damage > idx.pow_hit, "bonus read after pow_hit")
            assert.is_true(idx.bonus_damage > idx.pow_graze, "bonus read after pow_graze")
            assert.is_true(idx.bonus_damage > idx.pow_mod, "bonus read after pow_mod")
            assert.are.equal("hit", bonus_rt_at_read, "the classification is known at the read")
            assert.are.equal(4 + N, r.damage)
        end)

        -- Fix round 3: the snapshot, per class. The natural 1 is the CA-31
        -- case -- the read must come AFTER the die is classified crit_graze.
        it("(f2) at the bonus_damage read, context.result_type already equals the returned class", function()
            local ally, enemy = seed(false)
            local at_read
            local orig = Events.fire_pipeline
            finally(function()
                Events.fire_pipeline = orig
            end)
            Events.fire_pipeline = function(event_name, payload, ...)
                if
                    event_name == "on_compute_stat"
                    and payload
                    and payload.unit_id == ally
                    and payload.stat_name == "bonus_damage"
                then
                    at_read = payload.context and payload.context.result_type
                end
                return orig(event_name, payload, ...)
            end
            for _, case in ipairs({ { 15, "hit" }, { 1, "crit_graze" }, { 3, "graze" }, { 20, "crit_hit" } }) do
                at_read = "<no read>"
                local r = Combat.resolve_attack(ally, enemy, "melee", case[1])
                assert.are.equal(case[2], r.result_type, "PRECONDITION: die " .. case[1])
                assert.are.equal(r.result_type, at_read, "die " .. case[1] .. ": classified before the bonus read")
            end
        end)
    end)

    -- =====================================================================
    -- (m) The Stage 1 x Stage 3 firewall on a REAL CARD_DB unit. Every other
    -- example uses ids whose card_name is not in CARD_DB, and
    -- Combat.printed_stat_is_null only consults the printed card for a unit
    -- that IS in CARD_DB -- so a `bonus_damage` entry in PRINTED_STAT_KEY
    -- (which no printed card carries) would zero Rites of Might on every real
    -- unit while leaving every fixture here green.
    -- =====================================================================
    describe("(m) Rites of Might on a real CARD_DB unit", function()
        it("a Knight of Astaris hit deals pow_hit + X -- bonus_damage is never judged printed-null", function()
            local caster = make_unit({ unit_id = "bd_caster", owner = "player1", position = { -8, 1, 0 } })
            activate(caster)
            local knight = make_unit({
                unit_id = "bd_knight",
                owner = "player1",
                card_name = "Knight of Astaris",
                position = { 0, 1, 0 },
                skills = {},
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "bd_ally2",
                owner = "player1",
                position = { 1, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            local enemy = make_unit({
                unit_id = "bd_enemy",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 40,
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 40 },
            })
            Engagement.update()
            assert.are.equal("Knight of Astaris", State.units[knight].card_name, "PRECONDITION: a real card")
            assert.is_table(CARD_DB["Knight of Astaris"].stats, "PRECONDITION: the printed row has a stats table")
            assert.are.equal(N, engaged_allies("player1"), "PRECONDITION: X = 2")
            cast("Rites of Might", { knight })

            assert.is_false(Combat.printed_stat_is_null(knight, "bonus_damage"))
            local r = Combat.resolve_attack(knight, enemy, "melee", 15)
            assert.are.equal("hit", r.result_type)
            assert.are.equal(N, r.bonus_damage, "the named bonus reached the real unit")
            assert.are.equal(4 + N, r.damage)
        end)
    end)

    describe("(k) no bonus handler: the new read is a no-op", function()
        it("crit 4+2, hit 4, graze 2, natural 1 -> 1, bonus_damage 0", function()
            local ally, enemy = seed(false)
            local crit = Combat.resolve_attack(ally, enemy, "melee", 20)
            local hit = Combat.resolve_attack(ally, enemy, "melee", 15)
            local graze = Combat.resolve_attack(ally, enemy, "melee", 3)
            local one = Combat.resolve_attack(ally, enemy, "melee", 1)
            assert.are.same(
                { 6, 4, 2, 1 },
                { crit.damage, hit.damage, graze.damage, one.damage },
                "crit, hit, graze, natural 1"
            )
            assert.are.same(
                { 0, 0, 0, 0 },
                { crit.bonus_damage, hit.bonus_damage, graze.bonus_damage, one.bonus_damage }
            )
        end)

        it("a live pow_mod still skips the natural 1 and lands once on a crit", function()
            local ally, enemy = seed(false)
            Events.on("on_compute_stat", function(p)
                if p.unit_id == ally and p.stat_name == "pow_mod" then
                    p.value = p.value + 3
                end
            end, { source_id = "spec:s53_pow_mod", priority = 3 })
            assert.are.equal(1, Combat.resolve_attack(ally, enemy, "melee", 1).damage, "no POW modifier on a 1")
            assert.are.equal(4 + 2 + 3, Combat.resolve_attack(ally, enemy, "melee", 20).damage)
        end)
    end)

    -- =====================================================================
    -- (g) Overwatch -- the templates_spec "Overwatch prompt wiring" driver.
    -- =====================================================================
    describe("(g) Overwatch's +2 POW is a pow_mod", function()
        local saved_resume

        before_each(function()
            saved_resume = Phases._resume_after_move
            Phases._resume_after_move = function() end
        end)

        after_each(function()
            Phases._resume_after_move = saved_resume
        end)

        local function overwatch_shot(die)
            Combat._die_override = die
            local holder_id = make_unit({
                unit_id = "ow_holder",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = { { name = "Overwatch", level = 2 } },
            })
            local mover_id = make_unit({
                unit_id = "ow_mover",
                owner = "player2",
                max_health = 30,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            Events.fire("on_move_resolved", { unit_id = mover_id, destination = State.units[mover_id].position })
            assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ overwatch = true })
            assert.is_true(State.units[holder_id].exhausted, "PRECONDITION: the shot was taken")
            return 30 - State.units[mover_id].health
        end

        it("a crit deals pow_hit + pow_graze + 2, not + 4", function()
            assert.are.equal(4 + 2 + 2, overwatch_shot(20))
        end)

        it("a hit still deals pow_hit + 2", function()
            assert.are.equal(4 + 2, overwatch_shot(15))
        end)

        -- Fix round 1: a crit and a hit read identically whether the +2 sits
        -- on pow_mod or on pow_hit; only a graze tells them apart.
        it("a graze deals pow_graze + 2", function()
            assert.are.equal(2 + 2, overwatch_shot(5)) -- 5 + 3 = 8 < 10
        end)

        it("a natural 1 deals exactly 1 -- the +2 is a POW modifier, not bonus damage", function()
            assert.are.equal(1, overwatch_shot(1))
        end)
    end)

    -- =====================================================================
    -- (h) Rebounding Throw -- the spells_spec driver.
    -- =====================================================================
    describe("(h) Rebounding Throw's +2 POW is a pow_mod", function()
        after_each(function()
            CARD_DB["S53 RT Item"] = nil
        end)

        local function throw(die)
            Combat._die_override = die
            Combat._die_override_persist = true
            CARD_DB["S53 RT Item"] = { card_type = "attachment", echo_cost = 1, skills = {} }
            local caster = make_unit({ unit_id = "rt_caster", owner = "player1", position = { -8, 1, 0 } })
            local thrower = make_unit({
                unit_id = "rt_thrower",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            EffectRegistry.equip_attachment(thrower, "S53 RT Item")
            local target = make_unit({
                unit_id = "rt_target",
                owner = "player2",
                max_health = 20,
                position = { 4, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(caster)
            cast("Rebounding Throw", { thrower, target, "S53 RT Item" })
            return 20 - State.units[target].health
        end

        it("a crit deals pow_hit + pow_graze + 2, not + 4", function()
            assert.are.equal(3 + 1 + 2, throw(20))
        end)

        it("a hit still deals pow_hit + 2", function()
            assert.are.equal(3 + 2, throw(18))
        end)

        -- Fix round 1: only a graze separates pow_mod from pow_hit.
        it("a graze deals pow_graze + 2", function()
            assert.are.equal(1 + 2, throw(3)) -- 3 + 5 = 8 < 10
        end)

        it("a natural 1 deals exactly 1 -- the +2 is a POW modifier, not bonus damage", function()
            assert.are.equal(1, throw(1))
        end)
    end)

    -- =====================================================================
    -- R-S53-5: a Spirit Master proxy attack is the MASTER's attack ("this
    -- unit's ACC, POW, and abilities"). The proxy's bonus_damage (additive)
    -- and pow_mod (replacement) forward to the master LAZILY, inside the
    -- read, so a preview stays a preview and the master's one-shot is spent
    -- once, by the read the result uses. The skills_spec "Spirit Master"
    -- driver: master acc 8 pow "6/3"; enemy def 15 -> die 18 hits (26),
    -- die 3 grazes (11), die 20 crits, die 1 is a natural 1.
    -- =====================================================================
    describe("R-S53-5 Spirit Master forwards bonus_damage and pow_mod to the master", function()
        local SOURCES = {
            "spirit_master_acc:sm_master",
            "spirit_master_pow_hit:sm_master",
            "spirit_master_pow_graze:sm_master",
            "spirit_master_pow_mod:sm_master",
            "spirit_master_bonus_damage:sm_master",
        }

        before_each(function()
            CARD_DB["S53 Spirit"] = { card_type = "unit", rank = "basic", echo_cost = 2, subtypes = { "Spirit" } }
        end)

        after_each(function()
            CARD_DB["S53 Spirit"] = nil
            State._on_pending_decision = nil
        end)

        local function live_sources()
            local found = {}
            for _, entry in ipairs(Events._handlers["on_compute_stat"] or {}) do
                for _, sid in ipairs(SOURCES) do
                    if entry.source_id == sid then
                        table.insert(found, sid)
                    end
                end
            end
            return found
        end

        ---@param opts table {rites?, master_skills?, spirit_skills?}
        local function seed_sm(opts)
            local master_skills = { { name = "Spirit Master", level = 1 } }
            for _, s in ipairs(opts.master_skills or {}) do
                table.insert(master_skills, s)
            end
            make_unit({
                unit_id = "sm_master",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = master_skills,
                stats = { acc = 8, pow = "6/3", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "sm_spirit",
                owner = "player1",
                card_name = "S53 Spirit",
                position = { 3, 1, 0 },
                skills = opts.spirit_skills,
                stats = { acc = 1, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            -- A second engaged ally: Rites' X = 2 (spirit + this one).
            if not opts.no_second_ally then
                make_unit({
                    unit_id = "sm_ally",
                    owner = "player1",
                    position = { 4, 1, 0 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 10 },
                })
            end
            make_unit({
                unit_id = "sm_enemy",
                owner = "player2",
                max_health = 40,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 15, hp = 40 },
            })
            Engagement.update()
            activate("sm_master")
            if opts.rites then
                assert.are.equal(N, engaged_allies("player1"), "PRECONDITION: X = 2")
                cast("Rites of Might", { "sm_master" })
            end
        end

        local function proxy_attack(die)
            Combat._die_override = die
            local before = State.units["sm_enemy"].health
            local result
            APSkills.use_skill("sm_master", "Spirit Master", { "sm_spirit", "sm_enemy" }, function(r)
                result = r
            end)
            assert.is_table(result)
            assert.is_true(result.valid, "PRECONDITION: the proxy attack resolved (" .. tostring(result.reason) .. ")")
            return before - State.units["sm_enemy"].health, result
        end

        ---The master's own Rites latch, read without spending it.
        local function master_bonus_up()
            return Combat.effective_stat("sm_master", "bonus_damage", { preview = true }) > 0
        end

        it("Rites on the master: a proxy hit deals pow_hit + X, and the latch is spent once", function()
            seed_sm({ rites = true })
            local dmg, r = proxy_attack(18)
            assert.are.equal("hit", r.result_type)
            assert.are.equal(6 + N, dmg)
            assert.is_false(master_bonus_up(), "the proxy attack spent the master's one-shot")
        end)

        it("Rites on the master: a proxy graze deals pow_graze + X", function()
            seed_sm({ rites = true })
            local dmg, r = proxy_attack(3)
            assert.are.equal("graze", r.result_type)
            assert.are.equal(3 + N, dmg)
        end)

        it("Rites on the master: a proxy crit deals pow_hit + pow_graze + X", function()
            seed_sm({ rites = true })
            local dmg, r = proxy_attack(20)
            assert.are.equal("crit_hit", r.result_type)
            assert.are.equal(6 + 3 + N, dmg)
        end)

        it("Rites on the master: a proxy natural 1 deals 1 + X", function()
            seed_sm({ rites = true })
            local dmg, r = proxy_attack(1)
            assert.are.equal("crit_graze", r.result_type)
            assert.are.equal(1 + N, dmg)
        end)

        it("a preview of the proxy's attack reports the bonus and leaves the master's latch up", function()
            seed_sm({ rites = true })
            local previewed
            local orig = Combat.resolve_attack
            finally(function()
                Combat.resolve_attack = orig
            end)
            Combat.resolve_attack = function(attacker_id, target_id, attack_type, die_value, o)
                if attacker_id == "sm_spirit" and not (o and o.preview) and previewed == nil then
                    previewed = Combat.preview_attack(attacker_id, target_id, attack_type, die_value).damage
                    assert.is_true(master_bonus_up(), "the preview must not spend the master's one-shot")
                end
                return orig(attacker_id, target_id, attack_type, die_value, o)
            end
            local dmg = proxy_attack(18)
            assert.are.equal(6 + N, previewed, "the preview sees the forwarded bonus")
            assert.are.equal(6 + N, dmg, "and the real attack still gets it")
            assert.is_false(master_bonus_up())
        end)

        it("the master's Power applies to the proxy's swing", function()
            seed_sm({ master_skills = { { name = "Power", level = 2 } } })
            assert.are.equal(6 + 2, (proxy_attack(18)))
        end)

        it("the master's Melee Expert applies to the proxy's swing", function()
            seed_sm({ master_skills = { { name = "Melee Expert", level = 1 } } })
            assert.are.equal(6 + 1, (proxy_attack(18)))
        end)

        it("the proxy's own pow_mod does NOT apply -- the attack uses the master's abilities", function()
            seed_sm({ spirit_skills = { { name = "Power", level = 3 } } })
            assert.are.equal(6, (proxy_attack(18)))
        end)

        -- R-S53-5 addendum (fix round 2): the proxy is the attacking body, not
        -- "another ally" -- the master's Swarm must not count it.
        it("the master's Swarm does NOT count the proxy as the other engaged ally", function()
            seed_sm({ no_second_ally = true, master_skills = { { name = "Swarm", level = 1 } } })
            assert.are.same(
                { "sm_spirit" },
                Engagement.get_engaged_enemies("sm_enemy"),
                "PRECONDITION: only the proxy is engaged with the target"
            )
            assert.are.equal(6, (proxy_attack(18)))
        end)

        it("CONTROL: the master's Swarm applies when a second ally is engaged with the target", function()
            seed_sm({ master_skills = { { name = "Swarm", level = 1 } } })
            assert.are.equal(6 + 1, (proxy_attack(18)))
        end)

        it("all five overrides are torn down after the attack", function()
            seed_sm({ rites = true })
            proxy_attack(18)
            assert.are.same({}, live_sources())
        end)

        it("all five overrides are torn down by on_refused", function()
            seed_sm({ rites = true })
            State._on_pending_decision = function(d)
                if d.type == "die_roll" then
                    error("UI hook blew up rendering the die_roll prompt")
                end
            end
            local result
            APSkills.use_skill("sm_master", "Spirit Master", { "sm_spirit", "sm_enemy" }, function(r)
                result = r
            end)
            assert.is_table(result)
            assert.is_false(result.valid)
            assert.are.same({}, live_sources())
            assert.is_true(master_bonus_up(), "a refused roll must not spend the master's one-shot")
        end)
    end)

    -- =====================================================================
    -- (i) Disembody's hit->graze recalc keeps the bonus -- the
    -- s35_disembody_drain_spec driver (real perform_attack, real swift prompt).
    -- =====================================================================
    describe("(i) Disembody converting a Rites-buffed hit", function()
        it("deals pow_graze + X: the bonus survives the recalc", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 5, 1, 5 },
                health = 10,
                max_health = 10,
                stats = { acc = 5, pow = "6/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            -- A second player1 unit engaged with the defender: X = 2.
            State.add_test_unit({
                unit_id = "atk2",
                owner = "player1",
                position = { 7, 1, 7 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 7, 1, 5 },
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "6/2", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            State.add_test_unit({
                unit_id = "p2b",
                owner = "player2",
                position = { 20, 1, 5 },
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            State.players.player2.echo = 10
            table.insert(State.players.player2.hand, "Disembody")
            State.initiative = "player1"
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Engagement.update()
            Actions.begin_activation("atk")
            assert.are.equal(N, engaged_allies("player1"), "PRECONDITION: X = 2")
            cast("Rites of Might", { "atk" })

            Combat._die_override = 15 -- 15 + 5 = 20 >= 10: a hit
            local result
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end)
            assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ card_name = "Disembody" })
            if State.pending_decision and State.pending_decision.type == "swift_reaction" then
                State.resolve_decision("pass")
            end
            assert.is_table(result)
            assert.is_true(result.converted_to_graze, "PRECONDITION: Disembody fired")
            assert.are.equal("graze", result.result_type)
            assert.are.equal(2 + N, result.damage, "pow_graze 2 + Rites X -- the attack still happened")
            assert.are.equal(20 - (2 + N), State.units["def"].health)
        end)
    end)

    -- =====================================================================
    -- (j) Thunderous Devastation on a Rites-buffed attack -- the
    -- s35_thunderous_devastation_spec driver. Both are channels, so the
    -- attacker carries Dual Spell (the only way one activation holds both).
    -- =====================================================================
    describe("(j) Thunderous Devastation keeps the bonus through its recalcs", function()
        before_each(function()
            State._decision_auto_resolver = function(d)
                if d.type == "knockback_decision" then
                    return 0
                end
                return nil
            end
            make_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 5, 1, 5 },
                health = 10,
                max_health = 10,
                stats = { acc = 3, pow = "5/2", rng = 0, spd = 4, def = 10, hp = 10 },
                skills = { { name = "Dual Spell", level = 1 } },
            })
            make_unit({
                unit_id = "def",
                owner = "player2",
                position = { 5.5, 1, 5 },
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            make_unit({
                unit_id = "ally2",
                owner = "player1",
                position = { 6, 1, 5 },
                health = 10,
                max_health = 10,
                stats = { acc = 3, pow = "4/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            State.initiative = "player1"
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Engagement.update()
            Actions.begin_activation("atk")
            assert.are.equal(N, engaged_allies("player1"), "PRECONDITION: X = 2")
            cast("Rites of Might", { "atk" })
            cast("Thunderous Devastation", { "atk" })
        end)

        local function attack(die)
            Combat._die_override = die
            local result
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end)
            assert.is_table(result)
            return result
        end

        it("hit -> crit deals pow_hit + pow_graze + pow_mod + X", function()
            local r = attack(15) -- 18 >= 10: a hit, upgraded
            assert.are.equal("crit_hit", r.result_type)
            assert.are.equal(5 + 2 + 0 + N, r.damage)
            assert.are.equal(20 - (5 + 2 + N), State.units["def"].health)
        end)

        it("graze -> hit deals pow_hit + pow_mod + X", function()
            local r = attack(5) -- 8 < 10: a graze, upgraded
            assert.are.equal("hit", r.result_type)
            assert.are.equal(5 + 0 + N, r.damage)
        end)
    end)
end)
