-- S35 pre-Stage-3 rules repairs.
--
-- Two independent items, both measured against the real CARD_DB rather than
-- invented fixtures (the S31 "fixture shape must match CARD_DB" lesson — a
-- synthetic card with an invented rank tests the code against itself):
--
--  F10  Five local rank tables hard-coded { basic, elite, champion, seeker }.
--       The real vocabulary is basic 58 / elite 71 / unique 44 / legendary 24 —
--       "champion" and "seeker" name NO card, and "unique"/"legendary" were
--       absent, so every unique or legendary card fell through the `or` tail.
--       Converged on Config.RANK_ORDER.
--
--  B-1  Combat.resolve_attack was documented "pure function — no side effects"
--       and is not: it fires on_compute_stat, and Rites of Might's one-shot
--       latch is consumed by that READ. A speculative evaluator therefore ate
--       the buff it was only asking about.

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

describe("S35 pre-Stage-3 rules repairs", function()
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

    -- Real rows, read straight out of cards.lua. Ranks measured 2026-09-06:
    --   Tarok Beast      unit    basic
    --   Duskwood Prowler unit    elite
    --   Barrow Defiler   unit    unique
    --   Thundersteps     seeker  legendary
    -- Every one of the 66 unit rows carries a rank; the only 15 rankless rows
    -- in CARD_DB are relics, which none of these five comparisons can see.
    local BASIC = "Tarok Beast"
    local BASIC2 = "Dead-at-Arms"
    local ELITE = "Duskwood Prowler"
    local UNIQUE = "Barrow Defiler"
    local LEGENDARY = "Thundersteps"

    -- =====================================================================
    -- F10 — the rank vocabulary
    -- =====================================================================

    it("CARD_DB uses exactly the Config.RANK_ORDER vocabulary — no champion, no seeker", function()
        -- The premise the five stale tables violated. If a future card pack
        -- introduces a rank Config.RANK_ORDER does not know, this goes red
        -- FIRST, before any of the gates below silently score it as basic.
        local seen = {}
        for _, card in pairs(CARD_DB) do
            if card.rank then
                seen[card.rank] = (seen[card.rank] or 0) + 1
            end
        end
        for rank in pairs(seen) do
            assert.is_not_nil(Config.RANK_ORDER[rank], "CARD_DB rank '" .. rank .. "' is absent from Config.RANK_ORDER")
        end
        assert.is_nil(seen.champion, "no card is rank 'champion'")
        assert.is_nil(seen.seeker, "no card is rank 'seeker' — Seekers are rank 'legendary'")
        -- S200: + Knight; S202/S203: + Anga Pummeler, Hunter's Scenthound; S208: + Warana, Break the Striga
        -- S212: + Corpseleech, Abyssal Hybrid; S213: + Jonru's Collector; S218: + Chimer Improvement, Body Harvest
        assert.are.equal(68, seen.basic)
        -- S198: + Anga-Kith Fangs; S200: + Anga Ravager; S206: + Striga Hunter; S208: + Ritual of the Bloodfruit,
        -- Speak no Evil; S211: + Liastrum Mindcage; S212: + Preserved Atrocity; S216: + Chimer Fleshgrafter;
        -- S221: + Whispers from the Epitaph; S222: + Lobotomy
        assert.are.equal(81, seen.elite)
        -- S199: + Intemerate Charm; S204: + Ka'Raa; S205: + Helena; S209: + For Hate's Sake, Triumph Over Weakness;
        -- S211: + Tormented Head; S214: + Experiment 2, Alekia; S215: + Epitaph Librarian; S223: + Expropriate;
        -- S224: + Jonru's Mastercraft
        assert.are.equal(54, seen.unique)
        -- S201: + Nar'Tak Bluebane; S207: + Guise of the Videre; S216: + Mad Jonru, Starving Maw;
        -- S217: + Malwat Cauldron
        assert.are.equal(28, seen.legendary)
    end)

    describe("Pact of Demise — 'enemy rank <= ally rank'", function()
        ---Seed ally + engaged enemy and cast. Returns both unit ids.
        local function pact(ally_card, enemy_card)
            local caster = make_unit({ unit_id = "pd_caster", owner = "player1", position = { -5, 1, 0 } })
            activate(caster)
            give_spell("player1", "Pact of Demise", 20)
            local ally = make_unit({
                unit_id = "pd_ally",
                owner = "player1",
                card_name = ally_card,
                position = { 0, 1, 0 },
            })
            local enemy = make_unit({
                unit_id = "pd_enemy",
                owner = "player2",
                card_name = enemy_card,
                position = { 0.5, 1, 0 },
            })
            Engagement.update()
            Spells.play_spell("player1", "Pact of Demise", { ally, enemy })
            return ally, enemy
        end

        it("a basic ally still takes a basic enemy with it", function()
            local ally, enemy = pact(BASIC, BASIC2)
            assert.is_nil(State.units[ally])
            assert.is_nil(State.units[enemy])
        end)

        it("a basic ally may NOT take a UNIQUE enemy", function()
            -- 'unique' was absent from the stale table, so `or 1` scored a
            -- unique enemy as BASIC and this trade was accepted.
            local ally, enemy = pact(BASIC, UNIQUE)
            assert.is_not_nil(State.units[ally], "the ally must survive a refused pact")
            assert.is_not_nil(State.units[enemy])
        end)

        it("a basic ally may NOT take a LEGENDARY enemy Seeker", function()
            -- The headline: a 6-echo basic chump traded for an enemy Seeker.
            local ally, enemy = pact(BASIC, LEGENDARY)
            assert.is_not_nil(State.units[ally])
            assert.is_not_nil(State.units[enemy], "an enemy Seeker must not die to a basic sacrifice")
        end)

        it("an elite ally may NOT take a unique enemy, but a unique ally may", function()
            local ally, enemy = pact(ELITE, UNIQUE)
            assert.is_not_nil(State.units[ally])
            assert.is_not_nil(State.units[enemy])

            State.init()
            State.current_phase = "action"
            Events.reset()
            EffectRegistry.reset()
            Engagement.reset()
            Combat.reset()
            Actions.reset()
            Spells.reset()
            SpellsSwift.reset()

            local ally2, enemy2 = pact(UNIQUE, UNIQUE)
            assert.is_nil(State.units[ally2])
            assert.is_nil(State.units[enemy2])
        end)

        it("the slot-2 picker agrees with the resolver about a legendary enemy", function()
            -- The picker mirror (_rank_value) reproduced the resolver's map
            -- byte for byte, hole and all. Converging one without the other
            -- would paint targets the resolver then silently refuses.
            local ally =
                make_unit({ unit_id = "pk_ally", owner = "player1", card_name = BASIC, position = { 0, 1, 0 } })
            local seeker = make_unit({
                unit_id = "pk_seeker",
                owner = "player2",
                card_name = LEGENDARY,
                position = { 0.5, 1, 0 },
            })
            local basic_foe = make_unit({
                unit_id = "pk_basic",
                owner = "player2",
                card_name = BASIC2,
                position = { 0.5, 1, 0.2 },
            })
            Engagement.update()

            local slot = Spells.DEFINITIONS["Pact of Demise"].target_slots[2]
            assert.is_false(slot.candidate_filter(seeker, { ally }), "a legendary enemy must not be painted")
            assert.is_true(slot.candidate_filter(basic_foe, { ally }), "a basic enemy still is")
        end)
    end)

    describe("Battle Cry — 'target rank <= user rank', both directions", function()
        local function pair_up(user_card, target_card)
            local cmd = make_unit({
                unit_id = "bc_user",
                owner = "player1",
                card_name = user_card,
                position = { 0, 1, 0 },
                skills = { { name = "Battle Cry", level = 1 } },
            })
            local ally = make_unit({
                unit_id = "bc_ally",
                owner = "player1",
                card_name = target_card,
                position = { 2, 1, 0 },
            })
            activate(cmd)
            return cmd, ally
        end

        it("a UNIQUE user may rally a basic ally (the stale `or 0` inverted this)", function()
            -- 'unique' was absent, so `or 0` scored the USER as rank 0 and a
            -- basic ally (1) read as higher — a unique commander could rally
            -- nobody at all.
            local cmd, ally = pair_up(UNIQUE, BASIC)
            assert.is_true(APSkills.is_valid_target(cmd, "Battle Cry", ally))
        end)

        it("a basic user may NOT rally a UNIQUE ally", function()
            -- The other half of the same inversion: a unique target scored 0
            -- and always passed.
            local cmd, ally = pair_up(BASIC, UNIQUE)
            assert.is_false(APSkills.is_valid_target(cmd, "Battle Cry", ally))
        end)

        it("an elite user may rally a basic ally and not a unique one", function()
            local cmd, ally = pair_up(ELITE, BASIC)
            assert.is_true(APSkills.is_valid_target(cmd, "Battle Cry", ally))

            State.units["bc_ally"].card_name = UNIQUE
            assert.is_false(APSkills.is_valid_target(cmd, "Battle Cry", "bc_ally"))
        end)
    end)

    describe("Overwhelm — 'exhaust if defender rank <= own rank'", function()
        local function overwhelm(user_card, target_card)
            Combat._die_override = 18
            local uid = make_unit({
                unit_id = "ow_user",
                owner = "player1",
                card_name = user_card,
                position = { 0, 1, 0 },
                skills = { { name = "Overwhelm", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "ow_target",
                owner = "player2",
                card_name = target_card,
                position = { 5, 1, 0 },
                max_health = 30,
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate(uid)
            APSkills.use_skill(uid, "Overwhelm", { "ow_target" }, function() end)
            return State.units["ow_target"] and State.units["ow_target"].exhausted
        end

        it("a basic attacker does NOT exhaust a unique defender", function()
            assert.is_false(overwhelm(BASIC, UNIQUE))
        end)

        it("a unique attacker DOES exhaust a basic defender", function()
            -- The `or 0` inversion again: a unique attacker scored 0 and could
            -- exhaust nothing.
            assert.is_true(overwhelm(UNIQUE, BASIC2))
        end)
    end)

    describe("Decree of Valcaris — 'replacement rank <= ally rank'", function()
        local function decree(ally_card, replacement_card)
            local caster = make_unit({ unit_id = "dv_caster", owner = "player1", position = { -5, 1, 0 } })
            activate(caster)
            give_spell("player1", "Decree of Valcaris", 20)
            table.insert(State.players.player1.hand, replacement_card)
            local ally = make_unit({
                unit_id = "dv_ally",
                owner = "player1",
                card_name = ally_card,
                position = { 0, 1, 0 },
            })
            Spells.play_spell("player1", "Decree of Valcaris", { ally, replacement_card })
            return ally
        end

        it("a basic ally may NOT be swapped for a UNIQUE replacement", function()
            local ally = decree(BASIC, UNIQUE)
            assert.is_not_nil(State.units[ally], "the ally must stay on the board when the rank gate refuses")
        end)

        it("a unique ally may be swapped for a basic replacement", function()
            local ally = decree(UNIQUE, BASIC2)
            assert.is_nil(State.units[ally], "the ally is returned when the swap is legal")
        end)
    end)

    -- =====================================================================
    -- B-1 — Combat.resolve_attack is not pure, and a preview must not
    --       consume a one-shot buff.
    -- =====================================================================

    describe("Combat.resolve_attack preview safety", function()
        ---Seed a Rites of Might buff on `ally` worth +1 (one engaged ally).
        ---@return string ally, string enemy
        local function seed_rites()
            local caster = make_unit({ unit_id = "rm_caster", owner = "player1", position = { -8, 1, 0 } })
            activate(caster)
            give_spell("player1", "Rites of Might", 20)
            local ally = make_unit({
                unit_id = "rm_ally",
                owner = "player1",
                card_name = BASIC,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            local enemy = make_unit({
                unit_id = "rm_enemy",
                owner = "player2",
                card_name = BASIC2,
                position = { 0.5, 1, 0 },
                max_health = 40,
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 40 },
            })
            Engagement.update()
            Spells.play_spell("player1", "Rites of Might", { ally })
            return ally, enemy
        end

        it("a preview reads the buff and does NOT consume it, twice running", function()
            local ally, enemy = seed_rites()
            local baseline = 4 -- pow_hit
            local p1 = Combat.resolve_attack(ally, enemy, "melee", 15, { preview = true })
            local p2 = Combat.resolve_attack(ally, enemy, "melee", 15, { preview = true })
            assert.are.equal(baseline + 1, p1.damage, "the first preview must see the buff")
            assert.are.equal(baseline + 1, p2.damage, "and so must the second — a preview consumes nothing")
        end)

        it("a real attack still consumes it exactly once, after any number of previews", function()
            local ally, enemy = seed_rites()
            Combat.resolve_attack(ally, enemy, "melee", 15, { preview = true })
            Combat.resolve_attack(ally, enemy, "melee", 15, { preview = true })
            local real1 = Combat.resolve_attack(ally, enemy, "melee", 15)
            local real2 = Combat.resolve_attack(ally, enemy, "melee", 15)
            assert.are.equal(5, real1.damage, "the real attack still gets the buff the previews reported")
            assert.are.equal(4, real2.damage, "and it is spent")
        end)

        it("Combat.preview_attack is the named, side-effect-free entry point", function()
            local ally, enemy = seed_rites()
            local a = Combat.preview_attack(ally, enemy, "melee", 15)
            local b = Combat.preview_attack(ally, enemy, "melee", 15)
            assert.are.equal(5, a.damage)
            assert.are.equal(5, b.damage)
            assert.are.equal(5, Combat.resolve_attack(ally, enemy, "melee", 15).damage)
            assert.are.equal(4, Combat.resolve_attack(ally, enemy, "melee", 15).damage)
        end)

        it("without the buff a preview and a real resolve agree exactly", function()
            local ally = make_unit({
                unit_id = "pv_ally",
                owner = "player1",
                card_name = BASIC,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            local enemy = make_unit({
                unit_id = "pv_enemy",
                owner = "player2",
                card_name = BASIC2,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            local preview = Combat.preview_attack(ally, enemy, "melee", 15)
            local real = Combat.resolve_attack(ally, enemy, "melee", 15)
            assert.are.equal(real.damage, preview.damage)
            assert.are.equal(real.result_type, preview.result_type)
            assert.are.equal(real.total, preview.total)
            assert.are.equal(real.def, preview.def)
        end)
    end)
end)
