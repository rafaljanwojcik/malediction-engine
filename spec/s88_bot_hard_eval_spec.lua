-- S88 (Stage 3 milestone 4, policy stage P1): the Hard evaluator -- analytic
-- one-ply attack odds. Nothing is wired into a decision yet; these examples
-- pin the evaluator itself against the ENGINE (Combat.resolve_attack's
-- classifier, the real skill resolvers, process_defeat's mastery award).
--
-- The engine's classifier (lua/combat.lua, Combat.resolve_attack), mirrored:
--   die 20 -> crit_hit   (pow_hit + pow_graze + pow_mod + bonus)
--   die 1  -> crit_graze (Config.CRIT_GRAZE_DAMAGE + bonus; with Clean Strike
--             a GRAZE instead: pow_graze + pow_mod + bonus)
--   2..19  -> hit when die + ACC >= DEF (pow_hit + pow_mod + bonus), else graze
--             (pow_graze + pow_mod + bonus).
--
-- Every unit is a REAL CARD_DB row (stats through Bridge._map_card_stats):
--   Cabra Mauler      ACC 3, POW 3/2, HP 12, echo 4 (Wild Strike)
--   Boneclaw Raider   ACC 2, DEF 12, POW 4/2, HP 12, echo 6 (Dash, Nimble)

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
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider"
local MAULER = "Cabra Mauler"

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = math.max(stats.hp, health or 0),
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function near(expected, actual, msg)
    assert(math.abs(expected - actual) < 1e-9, (msg or "") .. ": expected " .. expected .. ", got " .. actual)
end

---The class the MODEL gives die `d`, from the profile's own ACC / DEF.
local function model_class(prof, d)
    if d == 20 then
        return "crit_hit"
    elseif d == 1 then
        return "crit_graze"
    elseif d + prof.acc >= prof.def then
        return "hit"
    end
    return "graze"
end

before_each(function()
    _tts_mock.snapshot()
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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player2"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    Bot.stop()
    UI_Decision.hide()
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bot.eval_reset()
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot.eval_reset()
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
describe("S88 P1 -- attack_profile mirrors the engine's d20 classifier", function()
    it("Cabra Mauler (ACC 3, POW 3/2) vs Boneclaw Raider (DEF 12): exact odds and damage", function()
        -- Hit when d + 3 >= 12, d in 9..19 = 11 faces; graze d in 2..8 = 7
        -- faces; one face each for 20 and 1.
        -- crit_hit 3+2 = 5, hit 3, graze 2, crit_graze 1.
        -- E[dmg] = (5 + 11*3 + 7*2 + 1) / 20 = 53/20.
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        local p = Bot.attack_profile("me", "foe", "melee")
        assert.is_table(p)
        near(1 / 20, p.p.crit_hit, "p crit_hit")
        near(11 / 20, p.p.hit, "p hit")
        near(7 / 20, p.p.graze, "p graze")
        near(1 / 20, p.p.crit_graze, "p crit_graze")
        assert.are.same({ crit_hit = 5, hit = 3, graze = 2, crit_graze = 1 }, p.dmg)
        near(53 / 20, p.e_dmg, "e_dmg")
        near(0, p.p_kill, "a 12-HP target cannot die to one 5-damage swing")
        assert.are.equal(3, p.acc)
        assert.are.equal(12, p.def)
    end)

    it("p_kill sums the classes whose damage reaches the target's CURRENT health", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 3)
        local p = Bot.attack_profile("me", "foe", "melee")
        near(12 / 20, p.p_kill, "crit_hit (5) + hit (3) reach 3 HP")
        assert.are.equal(3, p.hp)
    end)

    it("each face is classified exactly as Combat.preview_attack classifies it", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        local p = Bot.attack_profile("me", "foe", "melee")
        for d = 1, 20 do
            local r = Combat.preview_attack("me", "foe", "melee", d)
            assert.are.equal(r.result_type, model_class(p, d), "face " .. d)
            assert.are.equal(r.damage, p.dmg[model_class(p, d)], "face " .. d .. " damage")
        end
    end)

    it("Clean Strike (Myrkosian Magnifier) turns the natural-1 face into a graze", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        assert.are.equal(1, Bot.attack_profile("me", "foe", "melee").dmg.crit_graze)
        assert.is_true((EffectRegistry.equip_attachment("me", "Myrkosian Magnifier")))
        assert.is_true(Combat.has_clean_strike("me"), "PRECONDITION: the bearer has Clean Strike")
        Bot.eval_reset()
        local p = Bot.attack_profile("me", "foe", "melee")
        assert.are.equal(2, p.dmg.crit_graze, "a graze: POW graze 2, not the flat 1")
        assert.are.equal(Combat.preview_attack("me", "foe", "melee", 1).damage, p.dmg.crit_graze)
    end)

    it(
        "a stat aura / item buff reaches the profile (Feral Gauntlets ACC+2, Horned Helmet POW+1, Great Shield DEF+1)",
        function()
            card_unit("me", "player2", { 0, 1, 0 }, MAULER)
            card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
            assert.is_true((EffectRegistry.equip_attachment("me", "Feral Gauntlets")))
            local p = Bot.attack_profile("me", "foe", "melee")
            -- ACC 5: hit when d >= 7, faces 7..19 = 13.
            near(13 / 20, p.p.hit, "ACC +2 widens the hit band")
            EffectRegistry.unequip_attachment("me", "Feral Gauntlets")
            assert.is_true((EffectRegistry.equip_attachment("me", "Horned Helmet")))
            Bot.eval_reset()
            p = Bot.attack_profile("me", "foe", "melee")
            assert.are.same({ crit_hit = 6, hit = 4, graze = 3, crit_graze = 1 }, p.dmg, "POW +1, not on the natural 1")
            near(11 / 20, p.p.hit, "back to ACC 3")
            assert.is_true((EffectRegistry.equip_attachment("foe", "Great Shield")))
            Bot.eval_reset()
            p = Bot.attack_profile("me", "foe", "melee")
            -- DEF 13 vs ACC 3: hit when d >= 10, faces 10..19 = 10.
            near(10 / 20, p.p.hit, "DEF +1 narrows it")
        end
    )

    it("the natural 1 never hits, even when ACC clears DEF on every other face", function()
        -- Sigrith Andravos ACC 5, Smite +2 = 7, vs Stitched Corpse DEF 8:
        -- every face 2..19 hits (d + 7 >= 8), face 1 is still the crit graze.
        card_unit("me", "player2", { 0, 1, 0 }, "Sigrith Andravos")
        card_unit("foe", "player1", { 1.6, 1, 0 }, "Stitched Corpse")
        local p = Bot.attack_profile("me", "foe", "melee", "Smite")
        assert.are.equal(7, p.acc)
        assert.are.equal(8, p.def, "PRECONDITION: the printed DEF reaches the profile")
        near(18 / 20, p.p.hit, "faces 2..19")
        near(0, p.p.graze, "no graze face left")
        near(1 / 20, p.p.crit_graze, "the natural 1")
        near(1, p.p.crit_hit + p.p.hit + p.p.graze + p.p.crit_graze, "a distribution")
    end)

    it("every stat read the evaluator makes carries preview = true", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        local reads, unflagged = 0, {}
        Events.on("on_compute_stat", function(payload)
            reads = reads + 1
            if not (payload.context and payload.context.preview) then
                table.insert(unflagged, payload.stat_name)
            end
        end, { source_id = "s88_preview_probe", priority = 1 })
        Bot.attack_profile("me", "foe", "melee")
        Events.off("s88_preview_probe")
        assert.is_true(reads >= 6, "PRECONDITION: the probe saw the reads")
        assert.are.same({}, unflagged)
    end)

    it("a missing unit has no profile", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        assert.is_nil(Bot.attack_profile("me", "ghost", "melee"))
        assert.is_nil(Bot.attack_profile("ghost", "me", "melee"))
    end)

    it("never touches math.random", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 3)
        stub(math, "random", function()
            error("the evaluator must be deterministic")
        end)
        local a = Bot.attack_profile("me", "foe", "melee")
        Bot.eval_reset()
        local b = Bot.attack_profile("me", "foe", "melee")
        assert.are.same(a, b)
        assert.is_number(Bot.two_attack_p_kill("me", "foe", "melee"))
        assert.is_number(Bot.attack_score("me", "foe", "melee"))
    end)
end)

-- =========================================================================
describe("S88 P1 -- profiling is PURE (one-shot buffs survive it)", function()
    it("Rites of Might: 50 profiles, State and Events unchanged, the real attack still gets the bonus", function()
        card_unit("caster", "player1", { -8, 1, 0 }, RAIDER)
        activate("caster")
        card_unit("me", "player1", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER, 40)
        Engagement.update()
        table.insert(State.players.player1.hand, "Rites of Might")
        State.players.player1.echo = 20
        local res = Spells.play_spell("player1", "Rites of Might", { "me" })
        assert.is_true(res and res.valid, "PRECONDITION: Rites of Might casts (" .. tostring(res and res.reason) .. ")")
        local x = Combat.effective_stat("me", "bonus_damage", { preview = true, defender_id = "foe" })
        assert.is_true(x > 0, "PRECONDITION: the latch is up")

        local state_before = State.serialize()
        local events_before = Events.snapshot()
        local p
        for _ = 1, 50 do
            Bot.eval_reset()
            p = Bot.attack_profile("me", "foe", "melee")
        end
        assert.are.equal(3 + x, p.dmg.hit, "the profile REPORTS the bonus")
        assert.are.equal(1 + x, p.dmg.crit_graze, "named bonus lands on the natural 1 too")
        assert.are.same(state_before, State.serialize(), "profiling wrote nothing to State")
        assert.are.same(events_before, Events.snapshot(), "profiling registered / removed no handler")

        local real = Combat.resolve_attack("me", "foe", "melee", 15)
        assert.are.equal("hit", real.result_type)
        assert.are.equal(3 + x, real.damage, "the real attack still gets the one-shot")
        assert.are.equal(3, Combat.resolve_attack("me", "foe", "melee", 15).damage, "and spends it")
    end)
end)

-- =========================================================================
describe("S88 P1 -- SKILL_MODEL drift fence: the real skill deals what the model says", function()
    -- { skill, attacker card, position of the target, kind, extra targets }
    local CASES = {
        { "Wild Strike", MAULER, { 1.6, 1, 0 }, "melee" },
        { "Smite", "Sigrith Andravos", { 1.6, 1, 0 }, "melee" },
        { "Sweep", "Epher, the Setting Sun", { 1.6, 1, 0 }, "melee", second = { -1.6, 1, 0 } },
        { "Onslaught", "Astaris Battlemaster", { 1.6, 1, 0 }, "melee" },
        { "Focused Blast", "Athan, Prime Decimator", { 8, 1, 0 }, "ranged" },
        { "Fervor", "Siro, Hand of Law", { 1.6, 1, 0 }, "melee", fervor = 2 },
        -- S200: Fervor 1 (Knight of the Takras): the model and the engine both stop at the level.
        { "Fervor", "Knight of the Takras", { 1.6, 1, 0 }, "melee", fervor = 1 },
        { "Overwhelm", "Reckless Researcher", { 3.5, 1, 0 }, "ranged" },
        { "Bombardment", "Sek'Takar, Scarred Arsonist", { 6, 1, 0 }, "ranged" },
        -- S205: Demand Spell against an empty hand (the seed's): the model's +2, the engine's decline (+2).
        { "Demand Spell", "Helena, Bane of the Striga", { 1.6, 1, 0 }, "melee" },
    }

    it("every attack skill the bot uses is either modelled or named plain", function()
        for name, kind in pairs(Bot.SKILL_KINDS) do
            if kind == "attack" then
                local m = Bot.SKILL_MODEL[name]
                assert.is_table(m, name .. " has a SKILL_MODEL row")
            end
        end
    end)

    for _, c in ipairs(CASES) do
        local name, card, tpos, kind = c[1], c[2], c[3], c[4]
        it(name .. " (" .. card .. "): crit_hit, hit, graze and crit_graze faces", function()
            local function seed()
                State.init()
                State.current_phase = "action"
                State.players.player2.hand = {}
                State.players.player1.hand = {}
                State.players.player2.echo = 10
                EffectRegistry.reset()
                Events.restore(PRISTINE_EVENTS)
                Engagement.reset()
                Combat.reset()
                Actions.reset()
                APSkills.reset()
                card_unit("me", "player2", { 0, 1, 0 }, card)
                card_unit("foe", "player1", tpos, RAIDER, 40)
                if c.second then
                    card_unit("foe2", "player1", c.second, RAIDER, 40)
                end
                activate("me")
                Bot.eval_reset()
            end
            seed()
            assert.is_truthy(EffectRegistry.has_skill("me", name), "PRECONDITION: " .. card .. " has " .. name)
            local prof = Bot.attack_profile("me", "foe", kind, name)
            assert.is_table(prof)
            -- The faces: 20, 1, the lowest hitting face and the face below it.
            local d_hit = math.max(2, prof.def - prof.acc)
            assert.is_true(d_hit >= 3 and d_hit <= 19, "fixture: both a hit and a graze face exist")
            local faces = { 20, d_hit, d_hit - 1, 1 }
            for _, d in ipairs(faces) do
                seed()
                prof = Bot.attack_profile("me", "foe", kind, name)
                Combat._die_override = d
                Combat._die_override_persist = true
                local targets = { "foe" }
                if c.second then
                    targets = { "foe", "foe2" }
                elseif c.fervor then
                    assert.are.equal(c.fervor, Bot.SKILL_MODEL.Fervor.extra_for("me"), "the bot spends the level")
                    targets = { "foe", c.fervor }
                end
                local before = State.units.foe.health
                local out
                APSkills.use_skill("me", name, targets, function(r)
                    out = r
                end)
                -- A post-damage prompt (Athan's Repelled push) is declined:
                -- the damage under test has already landed by then.
                local guard = 0
                while out == nil and State.pending_decision and guard < 5 do
                    guard = guard + 1
                    State.resolve_decision(nil)
                end
                assert.is_table(out, name .. " resolved")
                assert.is_true(out.valid ~= false, name .. " was refused: " .. tostring(out.reason))
                local cls = model_class(prof, d)
                assert.are.equal(
                    prof.dmg[cls],
                    before - State.units.foe.health,
                    name .. " face " .. d .. " (" .. cls .. ")"
                )
            end
        end)
    end
end)

-- =========================================================================
describe("S88 P1 -- kill_value mirrors process_defeat's mastery award", function()
    it("a plain unit: its echo cost, plus half its hit damage as threat", function()
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        -- echo 6 + 0.5 * POW hit 4
        assert.are.equal(8, Bot.kill_value("foe", "player2"))
    end)

    -- S122 amendment (engine S121): July 2026 rulebook p16 "When a unit is
    -- defeated, the opponent gains mastery equal to the defeated unit's
    -- cost." -- Combat.defeat_mastery, no attachment term (it was + 1).
    it("an equipped attachment adds nothing (Great Shield; July RB p16)", function()
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        assert.is_true((EffectRegistry.equip_attachment("foe", "Great Shield")))
        assert.are.equal(Combat.defeat_mastery(State.units.foe.card_name), 6)
        assert.are.equal(8, Bot.kill_value("foe", "player2"))
    end)

    it("a relic carrier is worth the owner's carrier penalty more (+10)", function()
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        assert.is_true((EffectRegistry.equip_attachment("foe", "Everkeep Reliquary")))
        State.players.player1.mastery = 15 -- enough to lose the whole penalty
        assert.are.equal(8 + Config.RELIC_CARRIER_MASTERY_PENALTY, Bot.kill_value("foe", "player2"))
    end)

    it("the game-winning bonus only with a strict lead at MASTERY_TO_WIN", function()
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.mastery = 34 -- + 6 = 40
        State.players.player1.mastery = 10
        assert.are.equal(8 + Bot.KILL_WIN_BONUS, Bot.kill_value("foe", "player2"))
        State.players.player1.mastery = 40 -- 40 vs 40: a tie, no winner
        assert.are.equal(8, Bot.kill_value("foe", "player2"))
        State.players.player2.mastery = 33 -- 39: short of the threshold
        State.players.player1.mastery = 0
        assert.are.equal(8, Bot.kill_value("foe", "player2"))
    end)

    it("the carrier penalty counts toward the lead (opponent 45 - 10 = 35 < 40)", function()
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        assert.is_true((EffectRegistry.equip_attachment("foe", "Everkeep Reliquary")))
        State.players.player2.mastery = 34
        State.players.player1.mastery = 45
        assert.are.equal(18 + Bot.KILL_WIN_BONUS, Bot.kill_value("foe", "player2"))
    end)

    it("for_pk defaults to the target owner's opponent", function()
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        assert.are.equal(Bot.kill_value("foe", "player2"), Bot.kill_value("foe"))
    end)
end)

-- =========================================================================
describe("S88 P1 -- attack_score and the two-attack convolution", function()
    it("attack_score = p_kill*V + (1-p_kill)*0.3*V*E[min(dmg, hp)]/max_hp", function()
        -- 3 HP: E[min(dmg, 3)] = (3 + 11*3 + 7*2 + 1) / 20 = 51/20 (uncapped 53/20).
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 3)
        local p = Bot.attack_profile("me", "foe", "melee")
        near(53 / 20, p.e_dmg, "uncapped")
        near(51 / 20, p.e_dealt, "capped at the target's health")
        local v = Bot.kill_value("foe", "player2", "me")
        local expected = 0.6 * v + 0.4 * 0.3 * v * (51 / 20) / 12
        near(expected, Bot.attack_score("me", "foe", "melee"), "score")
    end)

    it("Onslaught scores all three swings on its target; Sweep scores one", function()
        -- Astaris Battlemaster ACC 3, POW 4/2 vs a 9-HP Raider (DEF 12).
        card_unit("me", "player2", { 0, 1, 0 }, "Astaris Battlemaster")
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 9)
        local prof = Bot.attack_profile("me", "foe", "melee", "Onslaught")
        assert.are.same({ crit_hit = 6, hit = 4, graze = 2, crit_graze = 1 }, prof.dmg, "Onslaught swings are plain")
        -- Brute force over the 4^3 swing sequences: damage stops once the
        -- target is dead (the Onslaught resolver stops at a dead target).
        local cls = { "crit_hit", "hit", "graze", "crit_graze" }
        local bk, bd = 0, 0
        for _, c1 in ipairs(cls) do
            for _, c2 in ipairs(cls) do
                for _, c3 in ipairs(cls) do
                    local pr = prof.p[c1] * prof.p[c2] * prof.p[c3]
                    local left, dealt = 9, 0
                    for _, c in ipairs({ c1, c2, c3 }) do
                        if left > 0 then
                            local d = math.min(prof.dmg[c], left)
                            dealt, left = dealt + d, left - d
                        end
                    end
                    bd = bd + pr * dealt
                    if left <= 0 then
                        bk = bk + pr
                    end
                end
            end
        end
        local pk3 = Bot.attacks_p_kill("me", "foe", "melee", 3, "Onslaught")
        near(bk, pk3, "three-swing p_kill")
        assert.is_true(pk3 > prof.p_kill, "three swings kill more often than one")
        local v = Bot.kill_value("foe", nil, "me")
        near(bk * v + (1 - bk) * 0.3 * v * bd / 12, Bot.attack_score("me", "foe", "melee", "Onslaught"), "Onslaught")
        local sw = Bot.attack_profile("me", "foe", "melee", "Sweep")
        near(
            sw.p_kill * v + (1 - sw.p_kill) * 0.3 * v * sw.e_dealt / 12,
            Bot.attack_score("me", "foe", "melee", "Sweep")
        )
    end)

    it("two attacks on a 5-HP Raider: 314/400, hand-convolved", function()
        -- Single swing: crit 5 (1/20), hit 3 (11/20), graze 2 (7/20), nat-1 1 (1/20).
        -- crit first: 20/400; hit first then >= 2: 11*19; graze first then
        -- >= 3: 7*12; natural 1 first then >= 4: 1*1. (20+209+84+1)/400.
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 5)
        near(314 / 400, Bot.two_attack_p_kill("me", "foe", "melee"), "two-attack p_kill")
        near(1 / 20, Bot.attack_profile("me", "foe", "melee").p_kill, "one attack")
    end)
end)

-- =========================================================================
describe("S88 P1 -- the per-decision cache and the profile cap", function()
    it("a repeated (a, t, kind, skill) is a cache hit; eval_reset clears it", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        Bot.attack_profile("me", "foe", "melee")
        Bot.attack_profile("me", "foe", "melee")
        Bot.attack_profile("me", "foe", "melee", "Wild Strike")
        assert.are.same({ profiles = 2, cache_hits = 1 }, Bot._last_eval)
        Bot.eval_reset()
        assert.are.same({ profiles = 0, cache_hits = 0 }, Bot._last_eval)
    end)

    it("past HARD_PROFILE_CAP new profiles the evaluator returns nil; cached ones still answer", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        assert.are.equal(40, Bot.HARD_PROFILE_CAP)
        for i = 1, Bot.HARD_PROFILE_CAP do
            assert.is_table(Bot.attack_profile("me", "foe", "melee", "plain" .. i), "profile " .. i)
        end
        assert.is_nil(Bot.attack_profile("me", "foe", "melee", "plain41"))
        assert.is_nil(Bot.attack_score("me", "foe", "melee", "plain42"))
        assert.is_table(Bot.attack_profile("me", "foe", "melee", "plain1"), "a cached key is free")
        assert.are.equal(Bot.HARD_PROFILE_CAP, Bot._last_eval.profiles)
    end)
end)

-- =========================================================================
-- Fix round 1 (M-1): automatic damage-time effects, measured against the
-- REAL attack path (Actions.perform_attack / APSkills.use_skill) per face.
-- =========================================================================

---Reset the engine and seed one fence case: `me` (player2, activated) and
---`foe` (player1), then the case's own setup.
local function seed_case(c)
    State.init()
    State.current_phase = "action"
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    EffectRegistry.reset()
    Events.restore(PRISTINE_EVENTS)
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Combat._die_override = nil
    Combat._die_override_persist = false
    card_unit("me", "player2", { 0, 1, 0 }, c.attacker)
    card_unit("foe", "player1", c.tpos or { 1.6, 1, 0 }, c.target, c.health or 40)
    for _, att in ipairs(c.equip or {}) do
        assert.is_true((EffectRegistry.equip_attachment("me", att)), "equip " .. att)
    end
    activate("me")
    if c.setup then
        c.setup()
    end
    Bot.eval_reset()
end

---Decline any prompt the attack raises after its damage (a push, a reaction
---offer); the dealt damage under test has landed by then.
local function settle(get_out)
    local guard = 0
    while get_out() == nil and State.pending_decision and guard < 8 do
        guard = guard + 1
        State.resolve_decision(nil)
    end
end

---Run the real attack (plain or the case's skill) at face `d`; returns the
---damage dealt to `foe` and whether `foe` was defeated.
local function real_attack(c, d)
    Combat._die_override = d
    Combat._die_override_persist = true
    local before = State.units.foe.health
    local out
    if c.skill then
        APSkills.use_skill("me", c.skill, c.targets or { "foe" }, function(r)
            out = r
        end)
    else
        Actions.perform_attack("me", "foe", c.kind or "melee", function(r)
            out = r
        end)
    end
    settle(function()
        return out
    end)
    assert.is_table(out, "the attack resolved")
    assert.is_true(out.valid ~= false, "the attack was refused: " .. tostring(out.reason))
    local foe = State.units.foe
    local dead = foe == nil or (foe.health or 0) <= 0
    return before - ((foe and math.max(0, foe.health)) or 0), dead
end

local function fence_faces(prof)
    local d_hit = math.max(2, prof.def - prof.acc)
    local faces = { 20, 1 }
    if d_hit <= 19 then
        table.insert(faces, d_hit)
    end
    if d_hit - 1 >= 2 then
        table.insert(faces, d_hit - 1)
    end
    return faces
end

local CORPSE = "Stitched Corpse" -- Resistance 1, DEF 8
local SHADE = "Umberland Shade" -- Phasing, DEF 11
local BERSERKER = "Bloodfrenzy Berserker" -- Wild Strike, Devastate 2

local function cast_writhing_pain()
    table.insert(State.players.player2.hand, "Writhing Pain")
    local res = Spells.play_spell("player2", "Writhing Pain", { "foe" })
    assert.is_true(res and res.valid, "PRECONDITION: Writhing Pain casts")
end

local MITIGATION_CASES = {
    { name = "plain vs Stitched Corpse (Resistance 1)", attacker = MAULER, target = CORPSE },
    { name = "Wild Strike vs Stitched Corpse", attacker = MAULER, target = CORPSE, skill = "Wild Strike" },
    { name = "plain vs Umberland Shade (Phasing)", attacker = MAULER, target = SHADE },
    { name = "Wild Strike vs Umberland Shade", attacker = MAULER, target = SHADE, skill = "Wild Strike" },
    {
        name = "Clean Strike natural 1 vs Phasing (a graze: prevented)",
        attacker = MAULER,
        target = SHADE,
        equip = { "Myrkosian Magnifier" },
    },
    {
        name = "plain vs a Writhing Pain target (Frailty 2)",
        attacker = MAULER,
        target = RAIDER,
        setup = cast_writhing_pain,
    },
    {
        name = "Wild Strike vs Frailty on a Resistance target",
        attacker = MAULER,
        target = CORPSE,
        skill = "Wild Strike",
        setup = cast_writhing_pain,
    },
    { name = "plain vs Kar-Mamok (Shielded 2, refreshed)", attacker = MAULER, target = "Kar-Mamok" },
    {
        name = "plain vs an EXHAUSTED Kar-Mamok (Shielded off)",
        attacker = MAULER,
        target = "Kar-Mamok",
        setup = function()
            State.units.foe.exhausted = true
        end,
    },
    {
        name = "plain vs a Raider beside a Guardian's Aegis bearer (-1 aura)",
        attacker = MAULER,
        target = RAIDER,
        setup = function()
            card_unit("bearer", "player1", { 1.6, 1, 1.7 }, RAIDER, 40)
            assert.is_true((EffectRegistry.equip_attachment("bearer", "Guardian's Aegis")))
            assert.is_true(Movement.is_within("bearer", "foe", 1), "PRECONDITION: within the aura")
        end,
    },
    {
        name = "Wild Strike + Devastate 2 vs an armed Ward of Valcaris (one-shot 5)",
        attacker = BERSERKER,
        target = RAIDER,
        skill = "Wild Strike",
        setup = function()
            Spells.arm_activation_effect("prevent_damage", { target_id = "foe", prevention = 5 })
        end,
    },
    {
        name = "Wild Strike + Devastate 2 vs Resistance 1",
        attacker = BERSERKER,
        target = CORPSE,
        skill = "Wild Strike",
    },
    {
        name = "plain vs an armed Diehard (floor 1) at 3 HP",
        attacker = MAULER,
        target = RAIDER,
        health = 3,
        setup = function()
            Spells.arm_activation_effect("floor_health", { target_id = "foe", floor = 1 })
        end,
    },
    {
        name = "Rend 5 on the second melee hit (Muq'Tovor)",
        attacker = "Muq'Tovor, Bodybreaker",
        target = RAIDER,
        setup = function()
            Combat._die_override = 15
            Combat._die_override_persist = true
            local out
            Actions.perform_attack("me", "foe", "melee", function(r)
                out = r
            end)
            settle(function()
                return out
            end)
            assert.are.equal(1, Actions.melee_hits_by("me", "foe"), "PRECONDITION: one melee hit so far")
            Combat._die_override = nil
            Combat._die_override_persist = false
        end,
    },
}

describe("S88 P1 fix 1 -- damage-time effects: the real attack deals what the profile says", function()
    for _, c in ipairs(MITIGATION_CASES) do
        it(c.name, function()
            seed_case(c)
            local prof = Bot.attack_profile("me", "foe", c.kind or "melee", c.skill)
            assert.is_table(prof)
            for _, d in ipairs(fence_faces(prof)) do
                seed_case(c)
                prof = Bot.attack_profile("me", "foe", c.kind or "melee", c.skill)
                local cls = model_class(prof, d)
                local dealt = real_attack(c, d)
                assert.are.equal(prof.dmg[cls], dealt, c.name .. ": face " .. d .. " (" .. cls .. ")")
            end
        end)
    end

    it("the measured numbers: Wild Strike vs Stitched Corpse deals 6/4/1/0", function()
        seed_case(MITIGATION_CASES[2])
        local p = Bot.attack_profile("me", "foe", "melee", "Wild Strike")
        assert.are.same({ crit_hit = 6, hit = 4, graze = 1, crit_graze = 0 }, p.dmg)
    end)

    it("Phasing zeroes the graze: Umberland Shade takes 0 from a POW 3/2 graze", function()
        seed_case(MITIGATION_CASES[3])
        local p = Bot.attack_profile("me", "foe", "melee")
        assert.are.same({ crit_hit = 5, hit = 3, graze = 0, crit_graze = 1 }, p.dmg)
    end)

    -- S289 (December 2026 FAQ, ATTACK p12; owner): was "separate instances, each mitigated on its own".
    it("Devastate is part of the attack's damage: mitigated once with it", function()
        seed_case(MITIGATION_CASES[12])
        local p = Bot.attack_profile("me", "foe", "melee", "Wild Strike")
        -- crit: (4+2+2+2) - 1 = 9; hit: 4+2-1 = 5.
        assert.are.same({ crit_hit = 9, hit = 5, graze = 1, crit_graze = 0 }, p.dmg)
    end)

    ---P(kill) measured by running the real attack on every face.
    local function real_p_kill(c)
        local kills = 0
        for d = 1, 20 do
            seed_case(c)
            local _, dead = real_attack(c, d)
            if dead then
                kills = kills + 1
            end
        end
        return kills / 20
    end

    it("p_kill matches the real attack on all 20 faces: plain vs a 3-HP Stitched Corpse (0.05)", function()
        local c = { attacker = MAULER, target = CORPSE, health = 3 }
        seed_case(c)
        local p = Bot.attack_profile("me", "foe", "melee")
        near(1 / 20, p.p_kill, "only the crit (5 - 1 = 4) reaches 3 HP")
        near(real_p_kill(c), p.p_kill, "measured")
    end)

    it("p_kill matches the real attack: Wild Strike vs a 3-HP Stitched Corpse (0.70)", function()
        local c = { attacker = MAULER, target = CORPSE, health = 3, skill = "Wild Strike" }
        seed_case(c)
        local p = Bot.attack_profile("me", "foe", "melee", "Wild Strike")
        near(14 / 20, p.p_kill, "crit 6 and hit 4 (faces 7..19 at ACC 1 vs DEF 8)")
        near(real_p_kill(c), p.p_kill, "measured")
    end)

    it("p_kill matches the real attack: an armed Diehard makes the kill impossible", function()
        local c = MITIGATION_CASES[13]
        seed_case(c)
        near(0, Bot.attack_profile("me", "foe", "melee").p_kill)
        near(0, real_p_kill(c), "measured")
    end)

    it("Rend waits for the SECOND melee hit; an armed Diehard holds over two swings too", function()
        seed_case({ attacker = "Muq'Tovor, Bodybreaker", target = RAIDER })
        assert.are.equal(0, Actions.melee_hits_by("me", "foe"), "PRECONDITION: no hit yet")
        local p = Bot.attack_profile("me", "foe", "melee")
        assert.are.same({ crit_hit = 8, hit = 5, graze = 3, crit_graze = 1 }, p.dmg, "no Rend on the first hit")
        local c = MITIGATION_CASES[13]
        seed_case(c)
        near(0, Bot.two_attack_p_kill("me", "foe", "melee"), "the floor caps the running total")
    end)

    it("a one-shot Ward covers only the first swing of a multi-swing skill", function()
        seed_case({
            attacker = "Astaris Battlemaster",
            target = RAIDER,
            setup = function()
                Spells.arm_activation_effect("prevent_damage", { target_id = "foe", prevention = 5 })
            end,
        })
        local p = Bot.attack_profile("me", "foe", "melee", "Onslaught")
        assert.are.same({ crit_hit = 1, hit = 0, graze = 0, crit_graze = 0 }, p.dmg, "first swing: 6/4/2/1 - 5")
        assert.are.same({ crit_hit = 6, hit = 4, graze = 2, crit_graze = 1 }, p.dmg_next, "later swings: unprevented")
    end)
end)

-- =========================================================================
describe("S88 P1 fix 1 -- opts.charging (Brutal Charge, M-2)", function()
    it("+2 POW (not on the natural 1) only for a Storm's Eye seat; cached separately", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        local plain = Bot.attack_profile("me", "foe", "melee")
        local ch = Bot.attack_profile("me", "foe", "melee", nil, { charging = true })
        assert.are.same(plain.dmg, ch.dmg, "no Brutal Charge legacy: the flag changes nothing")
        EffectRegistry.register_legacy("player2", "Storm's Eye")
        Bot.eval_reset()
        plain = Bot.attack_profile("me", "foe", "melee")
        ch = Bot.attack_profile("me", "foe", "melee", nil, { charging = true })
        assert.are.same({ crit_hit = 5, hit = 3, graze = 2, crit_graze = 1 }, plain.dmg, "not charging: no +2")
        assert.are.same({ crit_hit = 7, hit = 5, graze = 4, crit_graze = 1 }, ch.dmg, "charging: +2 POW")
        assert.are.equal(2, Bot._last_eval.profiles, "two cache keys")
        -- The engine agrees once the charge is real (and nothing is added twice).
        State.current_activation.is_charging = true
        Bot.eval_reset()
        local live = Bot.attack_profile("me", "foe", "melee", nil, { charging = true })
        assert.are.same(ch.dmg, live.dmg, "no double count while the charge is live")
        assert.are.equal(Combat.preview_attack("me", "foe", "melee", 15).damage, live.dmg.hit)
        State.current_activation.is_charging = nil
    end)

    it("an opponent's Storm's Eye gives this attacker nothing", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        EffectRegistry.register_legacy("player1", "Storm's Eye")
        local ch = Bot.attack_profile("me", "foe", "melee", nil, { charging = true })
        assert.are.equal(3, ch.dmg.hit)
    end)
end)

-- =========================================================================
describe("S88 P1 fix 1 -- kill_value: the clamped relic swing and Reap", function()
    it("the relic swing is what the owner actually loses (mastery 4 -> 0 is a swing of 4)", function()
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        assert.is_true((EffectRegistry.equip_attachment("foe", "Everkeep Reliquary")))
        State.players.player1.mastery = 4
        assert.are.equal(8 + 4, Bot.kill_value("foe", "player2"))
    end)

    it("Reap (Oskarite Blade, 2) on the killer adds its mastery, to the value and the win check", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        assert.is_true((EffectRegistry.equip_attachment("me", "Oskarite Blade")))
        assert.are.equal(2, EffectRegistry.has_skill("me", "Reap"), "PRECONDITION: Reap 2")
        assert.are.equal(8, Bot.kill_value("foe", "player2"), "no killer named: no Reap")
        assert.are.equal(10, Bot.kill_value("foe", "player2", "me"))
        State.players.player2.mastery = 32 -- 32 + 6 + 2 = 40
        assert.are.equal(10 + Bot.KILL_WIN_BONUS, Bot.kill_value("foe", "player2", "me"))
        assert.are.equal(8, Bot.kill_value("foe", "player2"), "without Reap 38 < 40")
    end)

    it("for_pk defaults to the owner's opponent, and the seat matters", function()
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.mastery = 36
        State.players.player1.mastery = 30
        assert.are.equal(8 + Bot.KILL_WIN_BONUS, Bot.kill_value("foe"), "player2: 42 >= 40 and leads 30")
        assert.are.equal(Bot.kill_value("foe", "player2"), Bot.kill_value("foe"))
        assert.are.equal(8, Bot.kill_value("foe", "player1"), "read for player1: 36 < 40")
    end)
end)

-- =========================================================================
describe("S88 P1 fix 1 -- skill extras: Fervor near the reserve, Feign Opening, Sweep", function()
    it("Fervor spends what the bot's amount answer would: echo 7, reserve 6 -> 1", function()
        seed_case({ attacker = "Siro, Hand of Law", target = RAIDER })
        State.players.player2.hand = { RAIDER } -- the reserve: a 6-echo unit card
        State.players.player2.echo = 7
        assert.are.equal(6, Bot.echo_reserve("player2"), "PRECONDITION")
        assert.are.equal(1, Bot.SKILL_MODEL.Fervor.extra_for("me"))
        local p = Bot.attack_profile("me", "foe", "melee", "Fervor")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local before = State.units.foe.health
        local out
        APSkills.use_skill("me", "Fervor", { "foe", 1 }, function(r)
            out = r
        end)
        settle(function()
            return out
        end)
        assert.is_true(out and out.valid ~= false, "PRECONDITION: Fervor resolved")
        assert.are.equal(p.dmg.crit_hit, before - State.units.foe.health, "crit with 1 echo spent")
        State.players.player2.echo = 8
        assert.are.equal(2, Bot.SKILL_MODEL.Fervor.extra_for("me"), "echo 8: two above the reserve")
    end)

    it("Feign Opening adds the target's expected retaliation damage on the attacker", function()
        -- Champion of Drav (DEF 13) Feigns at a Stitched Corpse (ACC 2, POW
        -- 2/1): the Corpse hits on 11..19 (9 faces), grazes on 2..10 (9):
        -- E = (3 + 9*2 + 9*1 + 1) / 20 = 31/20 = 1.55 -> rounded 2.
        card_unit("me", "player2", { 0, 1, 0 }, "Champion of Drav")
        card_unit("foe", "player1", { 1.6, 1, 0 }, CORPSE, 40)
        local rev = Bot.attack_profile("foe", "me", "melee")
        near(31 / 20, rev.e_dealt, "the Corpse's swing at the Champion")
        local plain = Bot.attack_profile("me", "foe", "melee")
        local feign = Bot.attack_profile("me", "foe", "melee", "Feign Opening")
        for _, cls in ipairs({ "crit_hit", "hit", "graze", "crit_graze" }) do
            -- + 2 inside the same instance (the Corpse's Resistance 1 is paid
            -- once either way; plain is 5/3/1/0 here, every raw amount >= 1).
            assert.are.equal(plain.dmg[cls] + 2, feign.dmg[cls], cls)
        end
    end)

    it("Sweep's score is per target; sweep_score sums the two", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Epher, the Setting Sun")
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 5)
        card_unit("foe2", "player1", { -1.6, 1, 0 }, CORPSE)
        local s1 = Bot.attack_score("me", "foe", "melee", "Sweep")
        local s2 = Bot.attack_score("me", "foe2", "melee", "Sweep")
        near(s1 + s2, Bot.sweep_score("me", "foe", "foe2"))
    end)

    it("no modelled skill gives a graze and a natural 1 different extras (Clean Strike reuses the slot)", function()
        for name, m in pairs(Bot.SKILL_MODEL) do
            local e = m.extra or {}
            assert.are.equal(e.graze or 0, e.crit_graze or 0, name)
        end
    end)
end)
