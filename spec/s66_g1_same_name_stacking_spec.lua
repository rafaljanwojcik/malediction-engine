-- S66 / critic row G1: SAME-NAME abilities do not stack (game_rules.md section
-- 5 "Stat Alteration Rules" and section 13 "Replacing / Stacking Abilities").
--
-- WHAT WAS WRONG. StatMods.create_handler added every registered effect's
-- level to the payload with no name key, so Defense from Great Shield AND
-- Defense from Reinforced Plate gave +3 where the rules give +2; the stat
-- auras, the spell buffs and Boosting added the same way (two Warfront
-- Commanders' Inspire 2 gave +4, Forced March cast twice gave +6);
-- EffectRegistry._sync_max_health SUMMED Max Health entries (Amulet of Vigor +
-- Everlasting Heart = +8, rule +5). A NON-stat skill held twice -- printed
-- Counterattack + Vengeance and Retribution, printed Regeneration + Ring of
-- Vitality -- registered two live handlers and fired twice: the defender was
-- appended to data.retaliators twice and retaliated twice; Regeneration
-- healed 2 + 3. has_skill returned the FIRST entry's level, not the highest.
--
-- OWNER RULINGS (S66 plan mode). Same name = the same skill / ability NAME,
-- whatever the sources: item + item, item + relic, printed + item, two
-- emitters' auras on one recipient, two casts of one spell -- only the
-- highest modifier applies; different names add. A NON-stat duplicate on ONE
-- unit fires once at the highest level (the copy whose condition passes);
-- non-stat AURAS from two different emitters (Noxious Fumes x2) apply per
-- emitter -- section 13 is per bearer. Great Shield's +1 bumps the PRINTED
-- Shield Wall copy. "Positives first, then negatives" is order-independent
-- (no clamp at any pipeline step) and is kept literal by the pos / neg slots.
--
-- WHAT THIS PINS.
--   S. The stat channel: StatMods.contribute keeps per name the largest
--      positive and the most negative value, folded by difference (the p4
--      replace and the p50 add still work); _sync_max_health takes the max.
--   A. Auras across emitters; P. spells; N. non-stat duplicates fire once at
--      the highest passing level, per-emitter auras stay per emitter.
--   H. has_skill is the max; Great Shield bumps the printed copy; U / R / T:
--      unequip, rehydrate, a granted copy.  F. Source fences.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    State.current_phase = "action"
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    _tts_mock.restore()
end)

local STATS = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 }

---A unit with its printed skills registered.
local function unit(id, owner, opts)
    opts = opts or {}
    local stats = {}
    for k, v in pairs(STATS) do
        stats[k] = v
    end
    for k, v in pairs(opts.stats or {}) do
        stats[k] = v
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        position = opts.position or { 0, 1, 0 },
        skills = opts.skills or {},
        attachments = {},
        stats = stats,
        max_health = opts.max_health or 10,
        health = opts.health,
        card_name = opts.card_name,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function equip(id, card)
    local ok, err = EffectRegistry.equip_attachment(id, card)
    assert.is_true(ok, "fixture: equip " .. card .. " -> " .. tostring(err))
end

local function stat(id, name, ctx)
    return Combat.effective_stat(id, name, ctx)
end

local function attack_event(attacker, target, opts)
    opts = opts or {}
    return {
        attacker_id = attacker,
        target_id = target,
        attack_type = opts.attack_type or "melee",
        result = { result_type = opts.result_type or "hit", damage = opts.damage or 3 },
        defeated = opts.defeated or false,
        retaliators = {},
        continuations = {},
    }
end

local function drain(list)
    local i = 0
    local function step()
        i = i + 1
        if list[i] then
            list[i](step)
        end
    end
    step()
    return i - 1
end

local function source(rel)
    local f = assert(io.open(rel, "r"))
    local s = f:read("*a")
    f:close()
    return s
end

local function function_body(src, header)
    local i = src:find(header, 1, true)
    assert.is_truthy(i, "fence: " .. header .. " not found")
    local j = src:find("\nend\n", i, true)
    assert.is_truthy(j, "fence: end of " .. header .. " not found")
    return src:sub(i, j + 4)
end

describe("S66 G1 -- same-name abilities do not stack", function()
    -- =====================================================================
    describe("S. the stat channel", function()
        it("S1. a printed conditional skill + a relic with it: Ranged Expert 2 + Veilpiercer 2 -> +2 ranged", function()
            unit("A", "player1", { skills = { { name = "Ranged Expert", level = 2 } }, stats = { rng = 8 } })
            equip("A", "Veilpiercer")
            assert.are.equal(2, EffectRegistry.has_skill("A", "Ranged Expert"))
            local ranged = { attack_type = "ranged", attacker_id = "A" }
            assert.are.equal(2, stat("A", "pow_mod", ranged), "the two Ranged Expert 2 give +2, not +4")
            assert.are.equal(0, stat("A", "pow_mod", { attack_type = "melee", attacker_id = "A" }))
        end)

        it("S2. item + relic: Reinforced Plate Defense 2 + Everkeep Reliquary Defense 2 -> def +2", function()
            unit("A", "player1")
            equip("A", "Reinforced Plate")
            equip("A", "Everkeep Reliquary")
            assert.are.equal(12, stat("A", "def"))
            -- Everkeep's Accuracy 2 is a different name: it still lands
            assert.are.equal(5, stat("A", "acc"))
        end)

        it("S3. two items under Man-at-Arms: Great Shield Defense 1 + Reinforced Plate Defense 2 -> def +2", function()
            unit("A", "player1", { skills = { { name = "Man-at-Arms", level = 1 } } })
            equip("A", "Great Shield")
            equip("A", "Reinforced Plate")
            assert.are.equal(12, stat("A", "def"), "Defense 1 + Defense 2 = +2 (the highest), not +3")
        end)

        it("S4. a printed Ironclad 2 + Reinforced Plate's Ironclad 2 -> +2 vs ranged, Defense 2 on top", function()
            unit("A", "player1", { skills = { { name = "Ironclad", level = 2 } } })
            equip("A", "Reinforced Plate")
            assert.are.equal(12, stat("A", "def"), "plain: Defense 2 only")
            local vs_ranged = { attack_type = "ranged", defender_id = "A" }
            assert.are.equal(14, stat("A", "def", vs_ranged), "Ironclad 2 (once) + Defense 2")
        end)

        it("S5. Max Health: Amulet of Vigor 3 + Everlasting Heart 5 -> +5 on max_health AND on the hp stat", function()
            unit("A", "player1")
            equip("A", "Amulet of Vigor")
            assert.are.equal(13, State.units.A.max_health)
            equip("A", "Everlasting Heart")
            assert.are.equal(15, State.units.A.max_health, "the highest Max Health applies, not the sum")
            assert.are.equal(15, State.units.A.health)
            assert.are.equal(15, stat("A", "hp"))
            EffectRegistry.unequip_attachment("A", "Everlasting Heart")
            assert.are.equal(13, State.units.A.max_health, "the Amulet's 3 is live again")
        end)

        it("S6. different names add: Defense 2 + an adjacent ally's Shield Wall 1 -> +3", function()
            unit("A", "player1")
            unit("B", "player1", { position = { 1, 1, 0 }, skills = { { name = "Shield Wall", level = 1 } } })
            equip("A", "Reinforced Plate")
            assert.are.equal(13, stat("A", "def"))
        end)

        it(
            "S7. StatMods.contribute keeps the largest positive and the most negative per name, folded by difference",
            function()
                local p = { value = 5 }
                StatMods.contribute(p, "X", 2)
                assert.are.equal(7, p.value)
                StatMods.contribute(p, "X", 3)
                assert.are.equal(8, p.value, "3 replaces 2, the difference is folded")
                StatMods.contribute(p, "X", 1)
                assert.are.equal(8, p.value, "a smaller same-name value changes nothing")
                StatMods.contribute(p, "Y", -2)
                StatMods.contribute(p, "Y", -1)
                assert.are.equal(6, p.value, "the most negative Y applies once")
                StatMods.contribute(p, "X", -1)
                assert.are.equal(5, p.value, "a negative X sits beside the positive X (positives, then negatives)")
                assert.are.equal(3, p.named.X.pos)
                assert.are.equal(-1, p.named.X.neg)
            end
        )

        it("S8. the pipeline: a p4 replace still wins over contributed values, a p50 add still lands on top", function()
            unit("A", "player1")
            EffectRegistry.register({
                source_id = "a:1",
                unit_id = "A",
                skill_name = "Power",
                level = 2,
                owner = "player1",
            })
            EffectRegistry.register({
                source_id = "a:2",
                unit_id = "A",
                skill_name = "Power",
                level = 1,
                owner = "player1",
            })
            assert.are.equal(2, stat("A", "pow_mod"))
            Events.on("on_compute_stat", function(payload)
                if payload.unit_id == "A" and payload.stat_name == "pow_mod" then
                    payload.value = 9
                end
            end, { source_id = "replace", priority = 4 })
            assert.are.equal(9, stat("A", "pow_mod"), "the replace is the last word")
            Events.on("on_compute_stat", function(payload)
                if payload.unit_id == "A" and payload.stat_name == "pow_mod" then
                    payload.value = payload.value + 3
                end
            end, { source_id = "late", priority = 50 })
            assert.are.equal(12, stat("A", "pow_mod"))
        end)
    end)

    -- =====================================================================
    describe("A. auras across emitters", function()
        it("A1. two Warfront Commanders' Inspire 2 on one ally -> acc +2", function()
            unit("R", "player1")
            unit("C1", "player1", { position = { 2, 1, 0 }, skills = { { name = "Inspire", level = 2 } } })
            assert.are.equal(5, stat("R", "acc"))
            unit("C2", "player1", { position = { -2, 1, 0 }, skills = { { name = "Inspire", level = 2 } } })
            assert.are.equal(5, stat("R", "acc"), "the second Inspire is the same name: +2, not +4")
            -- a Primal Totem's Inspire 1 beside them (the printed levels are 1 and 2)
            unit("C3", "player1", { position = { 0, 1, 2 }, skills = { { name = "Inspire", level = 1 } } })
            assert.are.equal(5, stat("R", "acc"), "the highest Inspire applies, the lower adds nothing")
        end)

        it("A2. two enemies' Aura of Fear on one unit -> acc -2, once", function()
            unit("R", "player1")
            unit("E1", "player2", { position = { 2, 1, 0 }, skills = { { name = "Aura of Fear", level = 2 } } })
            unit("E2", "player2", { position = { -2, 1, 0 }, skills = { { name = "Aura of Fear", level = 2 } } })
            assert.are.equal(1, stat("R", "acc"), "-2 (the level since S211), once")
        end)

        it("A3. Inspire 2 + Aura of Fear -2 are different names: they add to 0", function()
            unit("R", "player1")
            unit("C1", "player1", { position = { 2, 1, 0 }, skills = { { name = "Inspire", level = 2 } } })
            -- S211: Aura of Fear reads its level; the fixture prints Vorendal's 2 (it was a level 1 no card prints)
            unit("E1", "player2", { position = { -2, 1, 0 }, skills = { { name = "Aura of Fear", level = 2 } } })
            assert.are.equal(3, stat("R", "acc"))
        end)
    end)

    -- =====================================================================
    describe("P. spells", function()
        it("P1. Forced March cast twice on one unit -> spd +3, not +6", function()
            unit("C", "player1")
            unit("T", "player2", { position = { 3, 1, 0 }, max_health = 20, health = 20 })
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation("C")
            State.players.player1.hand = { "Forced March", "Forced March" }
            State.players.player1.echo = 20
            local r1 = Spells.play_spell("player1", "Forced March", { "T" })
            assert.is_true(r1 and r1.valid, "fixture: first cast " .. tostring(r1 and r1.reason))
            assert.are.equal(8, stat("T", "spd"))
            -- The printed door to a second channel in one activation: Dual
            -- Spell (the review: "two casts are unreachable" was wrong -- Dual
            -- Spell, and the swift Brutal Outburst with no cap, reach it).
            EffectRegistry.grant_skill("C", { source_id = "dual", skill_name = "Dual Spell", level = 1 })
            local r2 = Spells.play_spell("player1", "Forced March", { "T" })
            assert.is_true(r2 and r2.valid, "fixture: second cast " .. tostring(r2 and r2.reason))
            assert.are.equal(16, State.units.T.health, "both casts dealt their damage")
            assert.are.equal(8, stat("T", "spd"), "the same spell's buff applies once")
        end)

        it(
            "P2. Rites of Might channelled twice through Dual Spell -> the bonus damage once (the review's M1)",
            function()
                unit("C", "player1")
                unit("E", "player2", { position = { 1, 1, 0 } })
                Engagement.update()
                State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
                Actions.begin_activation("C")
                EffectRegistry.grant_skill("C", { source_id = "dual", skill_name = "Dual Spell", level = 1 })
                State.players.player1.hand = { "Rites of Might", "Rites of Might" }
                State.players.player1.echo = 20
                local r1 = Spells.play_spell("player1", "Rites of Might", { "C" })
                assert.is_true(r1 and r1.valid, "fixture: first cast " .. tostring(r1 and r1.reason))
                local preview = { preview = true }
                assert.are.equal(1, stat("C", "bonus_damage", preview), "one engaged ally: +1")
                local r2 = Spells.play_spell("player1", "Rites of Might", { "C" })
                assert.is_true(r2 and r2.valid, "fixture: second cast " .. tostring(r2 and r2.reason))
                assert.are.equal(1, stat("C", "bonus_damage", preview), "the same spell's bonus once, not +2")
            end
        )
    end)

    -- =====================================================================
    describe("S9. terrain", function()
        it("S9. a base on TWO Boosting pieces gets +2 once (the review's m2)", function()
            unit("A", "player1", { position = { 5, 1, 5 } })
            for i = 1, 2 do
                Terrain.register_terrain({
                    guid = "boost" .. i,
                    card_name = "Test Terrain",
                    position = { 5, 0, 5 },
                    skills = { { name = "Boosting", level = 1 } },
                })
            end
            assert.are.equal(2, #State.terrain_pieces, "fixture: two pieces")
            assert.is_true(Terrain.is_on_terrain("A", State.terrain_pieces[1]), "fixture: on the first piece")
            assert.is_true(Terrain.is_on_terrain("A", State.terrain_pieces[2]), "fixture: on the second piece")
            assert.are.equal(7, stat("A", "spd"), "5 + 2, not 5 + 4")
        end)
    end)

    -- =====================================================================
    describe("N. non-stat duplicates on one unit", function()
        it("N1. printed Counterattack + Vengeance and Retribution -> ONE retaliator", function()
            unit("A", "player1", { position = { 1, 1, 0 } })
            unit("D", "player2", { skills = { { name = "Counterattack", level = 1 } } })
            equip("D", "Vengeance and Retribution")
            local ev = attack_event("A", "D")
            Events.fire("on_attack_resolved", ev)
            assert.are.equal(1, #ev.retaliators, "two Counterattack entries, one retaliation")
            assert.are.equal("D", ev.retaliators[1])
        end)

        it("N2. printed Riposte + Vengeance and Retribution -> one retaliator on a graze", function()
            unit("A", "player1", { position = { 1, 1, 0 } })
            unit("D", "player2", { skills = { { name = "Riposte", level = 1 } } })
            equip("D", "Vengeance and Retribution")
            local ev = attack_event("A", "D", { result_type = "graze" })
            Events.fire("on_attack_resolved", ev)
            assert.are.equal(1, #ev.retaliators)
        end)

        it("N3. printed Hit and Run + Scout's Boots -> one free move granted", function()
            unit("A", "player1", { skills = { { name = "Hit and Run", level = 1 } } })
            equip("A", "Scout's Boots")
            unit("D", "player2", { position = { 1, 1, 0 } })
            local grants = 0
            Events.on("on_free_action_granted", function(d)
                if d.unit_id == "A" and d.action == "move" then
                    grants = grants + 1
                end
            end, { source_id = "spy" })
            Events.fire("on_attack_resolved", attack_event("A", "D", { defeated = true }))
            assert.are.equal(1, grants)
        end)

        it("N4. printed Regeneration 2 + Ring of Vitality's Regeneration 3 -> heals 3, once", function()
            unit("A", "player1", { skills = { { name = "Regeneration", level = 2 } }, health = 2 })
            equip("A", "Ring of Vitality")
            Events.fire("on_activation_start", { unit_id = "A" })
            assert.are.equal(5, State.units.A.health, "the highest Regeneration heals once (2 + 3 = 7 was wrong)")
        end)

        -- S289 (December 2026 FAQ, ATTACK p12): Rend is part of the attack's damage (Templates.attack_riders), read
        -- at the damage site with the hit counter still at the hits before this one.
        it("N5. printed Rend 5 + Feral Gauntlets' Rend 3 -> 5 bonus damage, once", function()
            unit("A", "player1", { skills = { { name = "Rend", level = 5 } } })
            equip("A", "Feral Gauntlets")
            unit("D", "player2", { position = { 1, 1, 0 }, max_health = 20, health = 20 })
            State.current_activation = { unit_id = "A", melee_hits = { D = 1 }, ap = 2 }
            local extra = Templates.attack_riders("A", "D", "melee", { result_type = "hit", damage = 4 })
            assert.are.equal(5, extra, "Rend 5 once, not 5 + 3")
        end)

        it("N6. printed Pull 5 + Trapjaw Chain's Pull 6 -> one prompt, max 6 inches", function()
            unit("A", "player1", { skills = { { name = "Pull", level = 5 } }, stats = { rng = 10 } })
            equip("A", "Trapjaw Chain")
            unit("D", "player2", { position = { 6, 1, 0 } })
            local prompts, max_inches = 0, nil
            UI_Decision.show_pull_prompt = function(o)
                prompts = prompts + 1
                max_inches = o.max_inches
                o.on_resolve(0)
            end
            local ev = attack_event("A", "D", { attack_type = "ranged" })
            Events.fire("on_attack_resolved", ev)
            drain(ev.continuations)
            assert.are.equal(1, prompts)
            assert.are.equal(6, max_inches, "the highest Pull is the live one")
        end)

        it("N7. printed Essence Binder 3 + Reaper's Edge's Essence Binder 3 -> +3 echo, once", function()
            unit("A", "player1", { skills = { { name = "Essence Binder", level = 3 } } })
            equip("A", "Reaper's Edge")
            State.current_activation = { unit_id = "A", ap = 2 }
            State.players.player1.echo = 0
            Events.fire("on_unit_defeated", { unit_id = "X", owner = "player2" })
            assert.are.equal(3, State.players.player1.echo)
        end)

        it(
            "N8. Helm of Wrath's conditional Resistance 2 does not silence a printed Resistance 1 above half HP",
            function()
                unit("A", "player1", { skills = { { name = "Resistance", level = 1 } }, health = 10 })
                equip("A", "Helm of Wrath")
                local function reduced(amount)
                    local p = { target_id = "A", amount = amount }
                    return Events.fire_pipeline("on_damage_about_to_be_dealt", p).amount
                end
                assert.are.equal(4, reduced(5), "at full HP the Helm's copy does not pass: the printed 1 applies")
                State.units.A.health = 5
                assert.are.equal(3, reduced(5), "at half HP the Helm's 2 is the live copy")
            end
        )

        it("N9. Protection held twice -> one damage_absorb prompt per hit", function()
            unit("P", "player1", { skills = { { name = "Protection", level = 1 } } })
            EffectRegistry.grant_skill("P", { source_id = "P:att:x:Protection", skill_name = "Protection", level = 1 })
            unit("T", "player1", { position = { 1, 1, 0 } })
            local prompts = 0
            State.enqueue_decision = function(entry)
                if entry.type == "damage_absorb" then
                    prompts = prompts + 1
                end
                if entry.on_refused then
                    entry.on_refused()
                end
            end
            local payload = { target_id = "T", amount = 3, continuations = {} }
            Events.fire_pipeline("on_damage_about_to_be_dealt", payload)
            drain(payload.continuations)
            assert.are.equal(1, prompts)
        end)

        it("N10. by ruling: Noxious Fumes from TWO emitters ticks twice (section 13 is per bearer)", function()
            unit("V", "player1", { health = 10 })
            unit("E1", "player2", { position = { 2, 1, 0 }, skills = { { name = "Noxious Fumes", level = 2 } } })
            unit("E2", "player2", { position = { -2, 1, 0 }, skills = { { name = "Noxious Fumes", level = 2 } } })
            Events.fire("on_activation_start", { unit_id = "V" })
            assert.are.equal(6, State.units.V.health, "2 + 2: per emitter")
        end)
    end)

    -- =====================================================================
    describe("H. has_skill and Great Shield", function()
        it("H1. has_skill returns the HIGHEST level across entries, whichever registered first", function()
            unit("A", "player1", { skills = { { name = "Shield Wall", level = 1 } } })
            EffectRegistry.register({
                source_id = "A:att:x:Shield Wall",
                unit_id = "A",
                skill_name = "Shield Wall",
                level = 2,
            })
            assert.are.equal(2, EffectRegistry.has_skill("A", "Shield Wall"))
            unit("B", "player1", { skills = { { name = "Pray", level = 3 } } })
            EffectRegistry.register({ source_id = "B:att:x:Pray", unit_id = "B", skill_name = "Pray", level = 1 })
            assert.are.equal(3, EffectRegistry.has_skill("B", "Pray"))
        end)

        it("H1b. has_skill's FALLBACK (a unit with no registry entries) is the highest record too", function()
            -- the re-mutation round: first-found in the fallback stayed green
            State.add_test_unit({
                unit_id = "U",
                owner = "player1",
                skills = { { name = "Shield Wall", level = 1 }, { name = "Shield Wall", level = 2, granted_by = "x" } },
            })
            assert.is_nil(EffectRegistry._by_unit.U, "fixture: nothing registered")
            assert.are.equal(2, EffectRegistry.has_skill("U", "Shield Wall"))
            assert.is_false(EffectRegistry.has_skill("U", "Clumsy"))
        end)

        it(
            "H2. Great Shield bumps the PRINTED Shield Wall copy; stored and live levels agree; unequip reverses it",
            function()
                unit("K", "player1", { skills = { { name = "Shield Wall", level = 1 } } })
                equip("K", "Guardian's Aegis") -- Shield Wall 2 (relic)
                assert.are.equal(2, EffectRegistry.has_skill("K", "Shield Wall"))
                equip("K", "Great Shield")
                assert.are.equal(
                    2,
                    EffectRegistry._effects["K:Shield Wall"].level,
                    "the printed entry is bumped 1 -> 2"
                )
                local printed
                for _, s in ipairs(State.units.K.skills) do
                    if s.name == "Shield Wall" and not s.granted_by then
                        printed = s
                    end
                end
                assert.are.equal(2, printed.level, "the stored record agrees with the live entry")
                local aegis_sid
                for sid, eff in pairs(EffectRegistry._effects) do
                    if eff.unit_id == "K" and eff.skill_name == "Shield Wall" and sid ~= "K:Shield Wall" then
                        aegis_sid = sid
                    end
                end
                assert.are.equal(2, EffectRegistry._effects[aegis_sid].level, "the Aegis copy is untouched")
                assert.are.equal(2, EffectRegistry.has_skill("K", "Shield Wall"))
                -- an adjacent ally reads ONE Shield Wall 2
                unit("B", "player1", { position = { 1, 1, 0 } })
                assert.are.equal(12, stat("B", "def"))
                assert.is_true(EffectRegistry.unequip_attachment("K", "Great Shield"))
                assert.are.equal(
                    1,
                    EffectRegistry._effects["K:Shield Wall"].level,
                    "the bump is reversed on the same record"
                )
                assert.are.equal(1, printed.level)
                assert.are.equal(2, EffectRegistry._effects[aegis_sid].level)
                assert.are.equal(12, stat("B", "def"))
            end
        )

        it("H2b. Great Shield on a bare Shield Wall 1 still bumps it (today's behaviour)", function()
            unit("K", "player1", { skills = { { name = "Shield Wall", level = 1 } } })
            equip("K", "Great Shield")
            assert.are.equal(2, EffectRegistry.has_skill("K", "Shield Wall"))
            assert.is_true(EffectRegistry.unequip_attachment("K", "Great Shield"))
            assert.are.equal(1, EffectRegistry.has_skill("K", "Shield Wall"))
        end)

        it("H2c. Great Shield bumps the printed copy even after a reload rebuilt the entries", function()
            unit("K", "player1", { skills = { { name = "Shield Wall", level = 1 } } })
            equip("K", "Guardian's Aegis")
            equip("K", "Great Shield")
            EffectRegistry.rehydrate_after_load()
            assert.are.equal(2, EffectRegistry._effects["K:Shield Wall"].level)
            assert.is_true(EffectRegistry.unequip_attachment("K", "Great Shield"))
            assert.are.equal(1, EffectRegistry._effects["K:Shield Wall"].level)
            assert.are.equal(2, EffectRegistry.has_skill("K", "Shield Wall"), "the Aegis copy still rules")
        end)

        it(
            "H2d. a bearer whose only Shield Wall is the Aegis copy: Great Shield bumps it, unequip reverses it",
            function()
                -- the verifier (6b): without the record marker the Aegis copy stayed at 3 after Great Shield left
                unit("K", "player1")
                equip("K", "Guardian's Aegis")
                assert.are.equal(2, EffectRegistry.has_skill("K", "Shield Wall"))
                equip("K", "Great Shield")
                assert.are.equal(3, EffectRegistry.has_skill("K", "Shield Wall"), "the first granted copy is bumped")
                assert.is_true(EffectRegistry.unequip_attachment("K", "Great Shield"))
                assert.are.equal(
                    2,
                    EffectRegistry.has_skill("K", "Shield Wall"),
                    "the bump is reversed on the marked record"
                )
                local marked = 0
                for _, sk in ipairs(State.units.K.skills) do
                    if sk.great_shield_bumped then
                        marked = marked + 1
                    end
                end
                assert.are.equal(0, marked, "the marker is cleared")
            end
        )

        it("H3. Fevered Surge bumps the entry it finds by ITS level, not by has_skill's max", function()
            unit(
                "A",
                "player1",
                { skills = { { name = "Spell Strike", level = 1 } }, card_name = "Conclave Artillerist" }
            )
            EffectRegistry.register({
                source_id = "A:att:x:Spell Strike",
                unit_id = "A",
                skill_name = "Spell Strike",
                level = 3,
            })
            EffectRegistry._register_fevered_surge("player1")
            Events.fire("on_unit_deployed", { unit_id = "A", owner = "player1" })
            local bumped = EffectRegistry._effects["A:Spell Strike"].level
            assert.are.equal(2, bumped, "the printed copy is 1 + 1, never 3 + 1")
            local record
            for _, sk in ipairs(State.units.A.skills) do
                if sk.name == "Spell Strike" and not sk.granted_by then
                    record = sk
                end
            end
            assert.are.equal(2, record.level, "the record agrees")
            assert.are.equal("A:legacy:Fevered Surge:Spell Strike", record.upgraded_by)
            assert.are.equal(3, EffectRegistry._effects["A:att:x:Spell Strike"].level)
        end)
    end)

    -- =====================================================================
    describe("U / R / T. unequip, rehydrate, a granted copy", function()
        it(
            "U1. unequipping the live copy makes the other copy live: Ring of Vitality off -> Regeneration 2 heals",
            function()
                unit("A", "player1", { skills = { { name = "Regeneration", level = 2 } }, health = 1 })
                equip("A", "Ring of Vitality")
                Events.fire("on_activation_start", { unit_id = "A" })
                assert.are.equal(4, State.units.A.health)
                assert.is_true(EffectRegistry.unequip_attachment("A", "Ring of Vitality"))
                Events.fire("on_activation_start", { unit_id = "A" })
                assert.are.equal(6, State.units.A.health, "the printed 2 is live again")
            end
        )

        it("R1. rehydrate_after_load keeps one retaliation", function()
            unit("A", "player1", { position = { 1, 1, 0 } })
            unit("D", "player2", { skills = { { name = "Counterattack", level = 1 } } })
            equip("D", "Vengeance and Retribution")
            EffectRegistry.rehydrate_after_load()
            local n = 0
            for _, sid in ipairs(EffectRegistry._by_unit.D) do
                if EffectRegistry._effects[sid].skill_name == "Counterattack" then
                    n = n + 1
                end
            end
            assert.are.equal(2, n, "fixture: both entries came back")
            local ev = attack_event("A", "D")
            Events.fire("on_attack_resolved", ev)
            assert.are.equal(1, #ev.retaliators)
        end)

        it(
            "T1. a granted copy of a printed skill fires once while held; the printed copy fires once it is ungranted",
            function()
                unit("A", "player1", { position = { 1, 1, 0 } })
                unit("D", "player2", { skills = { { name = "Counterattack", level = 1 } } })
                EffectRegistry.grant_skill("D", { source_id = "tether:D", skill_name = "Counterattack", level = 1 })
                local ev = attack_event("A", "D")
                Events.fire("on_attack_resolved", ev)
                assert.are.equal(1, #ev.retaliators)
                EffectRegistry.ungrant_skill("D", "tether:D")
                ev = attack_event("A", "D")
                Events.fire("on_attack_resolved", ev)
                assert.are.equal(1, #ev.retaliators)
            end
        )

        it("T2. primary_source: the highest passing entry, ties to the earliest; is_primary fails open", function()
            unit("A", "player1", { skills = { { name = "Resistance", level = 1 } } })
            assert.are.equal("A:Resistance", EffectRegistry.primary_source("A", "Resistance"))
            EffectRegistry.register({
                source_id = "A:x:Resistance",
                unit_id = "A",
                skill_name = "Resistance",
                level = 1,
            })
            assert.are.equal(
                "A:Resistance",
                EffectRegistry.primary_source("A", "Resistance"),
                "tie -> the earlier entry"
            )
            EffectRegistry.register({
                source_id = "A:y:Resistance",
                unit_id = "A",
                skill_name = "Resistance",
                level = 2,
            })
            assert.are.equal("A:y:Resistance", EffectRegistry.primary_source("A", "Resistance"))
            assert.is_nil(EffectRegistry.primary_source("A", "Cleave"))
            assert.is_true(
                EffectRegistry.is_primary({ source_id = "nowhere", unit_id = "A", skill_name = "Resistance" })
            )
            assert.is_false(EffectRegistry.is_primary(EffectRegistry._effects["A:Resistance"]))
        end)
    end)

    -- =====================================================================
    describe("F. fences", function()
        it("F1. Templates.register_effect registers through ONE gated wrapper", function()
            local body = function_body(source("lua/effects/templates.lua"), "function Templates.register_effect(")
            local n = select(2, body:gsub("Events%.on%(", ""))
            assert.are.equal(1, n, "exactly one Events.on( inside register_effect (the local wrapper)")
            assert.is_truthy(body:find("is_primary", 1, true))
        end)

        it("F2. the same-name registrars contribute by name instead of adding to payload.value", function()
            local sm = function_body(source("lua/effects/stat_mods.lua"), "function StatMods.create_handler(")
            assert.is_nil(sm:find("payload.value = payload.value +", 1, true))
            assert.is_truthy(sm:find("StatMods.contribute(", 1, true))
            local aura = function_body(source("lua/effects/templates.lua"), "local function _create_stat_aura_handler(")
            assert.is_nil(aura:find("payload.value = payload.value +", 1, true))
            -- the spell buff and Boosting keep a bare-add fallback for the
            -- specs that load them without StatMods; the contribute path is
            -- the one that runs in the build (P1 and S9 pin the behaviour)
            -- S69: the buff closure moved into its activation-effect builder
            -- (D-23), which reads the name from the serialized record
            local buff = function_body(
                source("lua/effects/spells.lua"),
                'Spells._effect_builders["damage_and_buff"] = function('
            )
            assert.is_truthy(buff:find("StatMods.contribute(payload, d.spell_name", 1, true))
            local boost = function_body(source("lua/terrain.lua"), "function Terrain._register_boosting(")
            assert.is_truthy(boost:find('StatMods.contribute(payload, "Boosting"', 1, true))
            local mh = function_body(source("lua/effects/registry.lua"), "function EffectRegistry._sync_max_health(")
            assert.is_nil(mh:find("bonus + eff.level", 1, true))
            assert.is_truthy(mh:find("math.max(", 1, true))
        end)
    end)
end)
