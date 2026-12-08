-- S75 P1: three stat-path skills that were declared unimplemented (S34 pack
-- placeholders): Arcane Precision, Expertise, Aura of Swarm. All three live in
-- lua/effects/stat_mods.lua and are tested here through Combat.effective_stat /
-- Combat.resolve_attack / Combat.ranged_eligibility on REAL CARD_DB carriers.
--
-- Carriers (lua/cards.lua):
--   Arcane Precision 1 -- Thaumite Mercenary (unit, printed ACC 3, RNG 0) and the
--                         attachment Myrkosian Magnifier (+ Clean Strike 1).
--   Expertise 1        -- Thaumite Mercenary.
--   Aura of Swarm 1    -- Irynia and Aratan (unit, Primal Blood).
--
-- The Magnifier's grant was blocked by EffectRegistry.UNIMPLEMENTED_SKILLS when
-- this builder wrote it (it could not edit registry.lua); the line is deleted
-- since the S75 merge. The Magnifier examples still lift that ONE name in a
-- before_each and restore it in an after_each (now a no-op belt). A unit's own printed
-- skills are registered regardless of that table, so the Thaumite / Irynia
-- examples need no lift.
require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("engagement")
require("combat")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local THAUMITE = "Thaumite Mercenary"
local MAGNIFIER = "Myrkosian Magnifier"
local IRYNIA = "Irynia and Aratan"
local TAROK = "Tarok Beast" -- Clumsy, Swarm 1
local STITCHED = "Stitched Corpse" -- Swarm 2
local BONECLAW = "Boneclaw Raider" -- Dash, Nimble (no stat-path skill)
local SHAMAN = "Woe-Caster Shaman" -- printed RNG 4
local GOREHORN = "Paxos Gorehorn" -- printed RNG null
local CHANNEL = "Unmake" -- card_type channel
local SWIFT = "Endless Rage" -- card_type swift
local ITEM = "Scoundrel's Blade" -- attachment (item)
local RELIC = "Fang of the Damned" -- relic, no skills

---A unit built from its CARD_DB entry: printed stats, printed skills.
local function card_unit(id, card_name, owner, pos)
    local c = CARD_DB[card_name]
    assert(c and c.card_type == "unit", card_name .. " is a CARD_DB unit")
    local s = c.stats
    local skills = {}
    for _, sk in ipairs(c.skills or {}) do
        table.insert(skills, { name = sk.name, level = sk.level })
    end
    State.add_test_unit({
        unit_id = id,
        card_name = card_name,
        owner = owner,
        position = pos or { 0, 1, 0 },
        max_health = s.health,
        stats = {
            acc = s.accuracy or 0,
            pow = tostring(s.power_hit or 0) .. "/" .. tostring(s.power_graze or 0),
            rng = s.range or 0,
            spd = s.speed,
            def = s.defense,
            hp = s.health,
        },
        skills = skills,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function reset_world()
    State.init()
    State.current_phase = "action"
    Events.reset()
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
end

-- =========================================================================
describe("S75 P1 -- CARD_DB carriers are what the spec assumes", function()
    it("the four carriers print the skill at level 1, and the fixture card types hold", function()
        local function lvl(card, name)
            for _, sk in ipairs(CARD_DB[card].skills) do
                if sk.name == name then
                    return sk.level
                end
            end
        end
        assert.are.equal(1, lvl(THAUMITE, "Arcane Precision"))
        assert.are.equal(1, lvl(THAUMITE, "Expertise"))
        assert.are.equal(1, lvl(MAGNIFIER, "Arcane Precision"))
        assert.are.equal(1, lvl(IRYNIA, "Aura of Swarm"))
        assert.are.equal(1, lvl(TAROK, "Swarm"))
        assert.are.equal(2, lvl(STITCHED, "Swarm"))
        assert.are.equal(0, CARD_DB[THAUMITE].stats.range)
        assert.is_nil(CARD_DB[GOREHORN].stats.range)
        assert.are.equal("channel", CARD_DB[CHANNEL].card_type)
        assert.are.equal("swift", CARD_DB[SWIFT].card_type)
        assert.are.equal("attachment", CARD_DB[ITEM].card_type)
        assert.are.equal("relic", CARD_DB[RELIC].card_type)
    end)
end)

-- =========================================================================
describe("S75 P1 / S211 -- Arcane Precision (+X ACC, X = spells in your discard)", function()
    -- S211 (Mad Jonru stage 0, ruling 1): the card face prints the Accuracy icon
    -- ("This unit gets +X Accuracy, where X is the number of spells in your discard
    -- pile"); until S211 the engine gave +X RNG.
    before_each(reset_world)

    it("AP1. Thaumite Mercenary: an empty discard reads its printed ACC 3 and RNG 0", function()
        card_unit("tm", THAUMITE, "player1")
        assert.are.equal(3, Combat.effective_stat("tm", "acc"))
        assert.are.equal(0, Combat.effective_stat("tm", "rng"))
    end)

    it("AP2. counts channel AND swift cards in the owner's discard, nothing else", function()
        card_unit("tm", THAUMITE, "player1")
        State.players.player1.discard = { CHANNEL, SWIFT, CHANNEL, TAROK, ITEM, RELIC, "Not A Card" }
        assert.are.equal(3 + 3, Combat.effective_stat("tm", "acc"))
    end)

    it("AP3. the OPPONENT's discard does not count ('your discard pile')", function()
        card_unit("tm", THAUMITE, "player1")
        State.players.player2.discard = { CHANNEL, SWIFT, CHANNEL }
        assert.are.equal(3, Combat.effective_stat("tm", "acc"))
        State.players.player1.discard = { SWIFT }
        assert.are.equal(4, Combat.effective_stat("tm", "acc"))
    end)

    it("AP4. a player2 Thaumite reads player2's discard (the controller's)", function()
        card_unit("tm", THAUMITE, "player2")
        State.players.player1.discard = { CHANNEL, CHANNEL }
        State.players.player2.discard = { SWIFT }
        assert.are.equal(4, Combat.effective_stat("tm", "acc"))
    end)

    it("AP5. it is live: the value follows the discard as it changes", function()
        card_unit("tm", THAUMITE, "player1")
        State.players.player1.discard = { CHANNEL }
        assert.are.equal(4, Combat.effective_stat("tm", "acc"))
        table.insert(State.players.player1.discard, SWIFT)
        assert.are.equal(5, Combat.effective_stat("tm", "acc"))
        State.players.player1.discard = {}
        assert.are.equal(3, Combat.effective_stat("tm", "acc"))
    end)

    it("AP6. a printed-0 RNG unit stays melee-only however many spells are discarded", function()
        card_unit("tm", THAUMITE, "player1")
        State.players.player1.discard = { CHANNEL, SWIFT }
        assert.are.equal(0, Combat.effective_stat("tm", "rng"))
        local elig = Combat.ranged_eligibility("tm")
        assert.is_false(elig.valid)
        assert.are.equal("no ranged capability", elig.reason)
    end)

    it("AP7. only acc moves: rng / def / spd / pow_mod are untouched", function()
        card_unit("tm", THAUMITE, "player1")
        State.players.player1.discard = { CHANNEL, SWIFT, CHANNEL }
        assert.are.equal(6, Combat.effective_stat("tm", "acc"))
        assert.are.equal(0, Combat.effective_stat("tm", "rng"))
        assert.are.equal(12, Combat.effective_stat("tm", "def"))
        assert.are.equal(6, Combat.effective_stat("tm", "spd"))
        assert.are.equal(0, Combat.effective_stat("tm", "pow_mod"))
    end)

    it("AP7b. the +X reaches an attack roll (die 10 + ACC 3 + 2 hits DEF 15 only with the bonus)", function()
        card_unit("tm", THAUMITE, "player1")
        card_unit("en", BONECLAW, "player2", { 0.5, 1, 0 })
        local def = Combat.effective_stat("en", "def")
        -- the die that misses by exactly the bonus without it
        local die = def - 3 - 1
        assert.is_true(die >= 2 and die <= 19, "die " .. die)
        local without = Combat.resolve_attack("tm", "en", "melee", die)
        State.players.player1.discard = { CHANNEL }
        local with = Combat.resolve_attack("tm", "en", "melee", die)
        assert.are_not.equal(without.result_type, with.result_type)
    end)

    describe("on the attachment Myrkosian Magnifier", function()
        local saved
        before_each(function()
            -- LIFT the registry's declaration for this one name (see the file
            -- header; a no-op since the S75 merge deleted the line).
            saved = EffectRegistry.UNIMPLEMENTED_SKILLS["Arcane Precision"]
            EffectRegistry.UNIMPLEMENTED_SKILLS["Arcane Precision"] = nil
        end)
        after_each(function()
            EffectRegistry.UNIMPLEMENTED_SKILLS["Arcane Precision"] = saved
        end)

        it("AP8. the bearer's ACC rises by X and its RNG stays 4; unequipping drops ACC back", function()
            card_unit("ws", SHAMAN, "player1")
            local acc = CARD_DB[SHAMAN].stats.accuracy
            State.players.player1.discard = { CHANNEL, SWIFT }
            assert.are.equal(acc, Combat.effective_stat("ws", "acc"), "before the equip")
            assert.is_true((EffectRegistry.equip_attachment("ws", MAGNIFIER)))
            assert.are.equal(1, EffectRegistry.has_skill("ws", "Arcane Precision"))
            assert.are.equal(acc + 2, Combat.effective_stat("ws", "acc"))
            assert.are.equal(4, Combat.effective_stat("ws", "rng"))
            EffectRegistry.unequip_attachment("ws", MAGNIFIER)
            assert.are.equal(acc, Combat.effective_stat("ws", "acc"))
        end)

        it("AP9. a printed-NULL RNG bearer (Paxos Gorehorn) gains ACC and stays at RNG 0", function()
            card_unit("pg", GOREHORN, "player1")
            local acc = CARD_DB[GOREHORN].stats.accuracy
            State.players.player1.discard = { CHANNEL, SWIFT, CHANNEL }
            assert.is_true((EffectRegistry.equip_attachment("pg", MAGNIFIER)))
            assert.are.equal(acc + 3, Combat.effective_stat("pg", "acc"))
            assert.are.equal(0, Combat.effective_stat("pg", "rng"))
        end)

        it("AP10. G34: Magnifier on a Thaumite does not stack with its printed copy -- X, not 2X", function()
            card_unit("tm", THAUMITE, "player1")
            State.players.player1.discard = { CHANNEL, SWIFT }
            assert.is_true((EffectRegistry.equip_attachment("tm", MAGNIFIER)))
            assert.are.equal(3 + 2, Combat.effective_stat("tm", "acc"))
        end)
    end)
end)

-- =========================================================================
describe("S75 P1 -- Expertise (+1 POW per equipped attachment)", function()
    before_each(reset_world)

    it("EX1. no attachments: +0", function()
        card_unit("tm", THAUMITE, "player1")
        assert.are.equal(0, Combat.effective_stat("tm", "pow_mod"))
    end)

    it("EX2. one item: +1; item + relic: +2 (a relic is an attachment)", function()
        card_unit("tm", THAUMITE, "player1")
        assert.is_true((EffectRegistry.equip_attachment("tm", ITEM)))
        assert.are.equal(1, Combat.effective_stat("tm", "pow_mod"))
        assert.is_true((EffectRegistry.equip_attachment("tm", RELIC)))
        assert.are.equal(2, Combat.effective_stat("tm", "pow_mod"))
    end)

    it("EX3. a relic alone counts: +1", function()
        card_unit("tm", THAUMITE, "player1")
        assert.is_true((EffectRegistry.equip_attachment("tm", RELIC)))
        assert.are.equal(1, Combat.effective_stat("tm", "pow_mod"))
    end)

    it("EX4. it is live: unequipping takes the bonus away", function()
        card_unit("tm", THAUMITE, "player1")
        EffectRegistry.equip_attachment("tm", ITEM)
        EffectRegistry.equip_attachment("tm", RELIC)
        assert.are.equal(2, Combat.effective_stat("tm", "pow_mod"))
        EffectRegistry.unequip_attachment("tm", ITEM)
        assert.are.equal(1, Combat.effective_stat("tm", "pow_mod"))
    end)

    it("EX5. POW lands on pow_mod (R-S52-5): hit, graze, and ONCE on a crit; pow_hit / pow_graze unchanged", function()
        card_unit("tm", THAUMITE, "player1")
        card_unit("en", BONECLAW, "player2", { 0.5, 1, 0 })
        EffectRegistry.equip_attachment("tm", ITEM)
        EffectRegistry.equip_attachment("tm", RELIC)
        assert.are.equal(3, Combat.effective_stat("tm", "pow_hit"))
        assert.are.equal(2, Combat.effective_stat("tm", "pow_graze"))
        -- Thaumite ACC 3; Boneclaw DEF read from its card
        local def = CARD_DB[BONECLAW].stats.defense
        -- a hit: die + 3 >= def + 5 is not guaranteed; pick a die that hits
        local hit = Combat.resolve_attack("tm", "en", "melee", 19)
        assert.are.equal("hit", hit.result_type, "die 19 + 3 vs DEF " .. def)
        assert.are.equal(3 + 2, hit.damage)
        local crit = Combat.resolve_attack("tm", "en", "melee", 20)
        assert.are.equal(3 + 2 + 2, crit.damage)
    end)

    it("EX6. a unit WITHOUT Expertise gains nothing from its attachments", function()
        card_unit("br", BONECLAW, "player1")
        EffectRegistry.equip_attachment("br", ITEM)
        EffectRegistry.equip_attachment("br", RELIC)
        assert.are.equal(0, Combat.effective_stat("br", "pow_mod"))
    end)

    it("EX7. an attachment on ANOTHER unit does not count", function()
        card_unit("tm", THAUMITE, "player1")
        card_unit("br", BONECLAW, "player1", { 5, 1, 0 })
        EffectRegistry.equip_attachment("br", ITEM)
        assert.are.equal(0, Combat.effective_stat("tm", "pow_mod"))
    end)
end)

-- =========================================================================
describe("S75 P1 -- Aura of Swarm (other allies within 6 inches gain Swarm 1)", function()
    before_each(reset_world)

    -- The board: ally attacker `a1` at the origin swings at enemy `en`, which
    -- is also engaged by a second ally `a2`. Irynia stands `d` inches from a1
    -- on the -x axis, out of everyone's engagement.
    local function board(d, attacker_card, a2_card)
        card_unit("a1", attacker_card or BONECLAW, "player1", { 0, 1, 0 })
        card_unit("en", BONECLAW, "player2", { 0.5, 1, 0 })
        card_unit("a2", a2_card or BONECLAW, "player1", { 0.5, 1, 0.5 })
        card_unit("ia", IRYNIA, "player1", { -d, 1, 0 })
        Engagement.update()
    end
    local function swing(attacker, defender)
        return Combat.effective_stat(
            attacker,
            "pow_mod",
            { attack_type = "melee", attacker_id = attacker, defender_id = defender }
        )
    end

    it("AS1. an ally within 6 swinging at a target engaged by another ally gains +1", function()
        board(3)
        assert.are.equal(1, swing("a1", "en"))
    end)

    it("AS2. boundary: exactly 6 inches is within; just past 6 is not", function()
        board(6)
        assert.are.equal(1, swing("a1", "en"), "at 6.0")
        reset_world()
        board(6.05)
        assert.are.equal(0, swing("a1", "en"), "at 6.05")
    end)

    it("AS3. Swarm's own condition still governs: no other ally engaged with the target -> 0", function()
        card_unit("a1", BONECLAW, "player1", { 0, 1, 0 })
        card_unit("en", BONECLAW, "player2", { 0.5, 1, 0 })
        card_unit("ia", IRYNIA, "player1", { -3, 1, 0 })
        Engagement.update()
        assert.are.equal(0, swing("a1", "en"))
    end)

    it("AS4. outside an attack (no context) the granted Swarm adds nothing", function()
        board(3)
        assert.are.equal(0, Combat.effective_stat("a1", "pow_mod"))
    end)

    it("AS5. the bearer itself does NOT gain Swarm ('Other allies')", function()
        -- Irynia swings at en while a1 is engaged with it
        card_unit("ia", IRYNIA, "player1", { 0, 1, 0 })
        card_unit("en", BONECLAW, "player2", { 0.5, 1, 0 })
        card_unit("a1", BONECLAW, "player1", { 0.5, 1, 0.5 })
        Engagement.update()
        assert.are.equal(0, swing("ia", "en"))
    end)

    it("AS6. an ENEMY within 6 does not gain Swarm", function()
        -- player2's eb swings at player1's p1 which is engaged by player2's eb2,
        -- all within 6 of Irynia (player1)
        card_unit("eb", BONECLAW, "player2", { 0, 1, 0 })
        card_unit("p1", BONECLAW, "player1", { 0.5, 1, 0 })
        card_unit("eb2", BONECLAW, "player2", { 0.5, 1, 0.5 })
        card_unit("ia", IRYNIA, "player1", { -3, 1, 0 })
        Engagement.update()
        assert.are.equal(0, swing("eb", "p1"))
    end)

    it("AS7. G34: an ally with its own Swarm 1 (Tarok Beast) reads 1, not 2", function()
        board(3, TAROK)
        assert.are.equal(1, swing("a1", "en"))
    end)

    it("AS8. G34: an ally with its own Swarm 2 (Stitched Corpse) keeps the max, 2", function()
        board(3, STITCHED)
        assert.are.equal(2, swing("a1", "en"))
    end)

    it("AS9. control: without Irynia on the board the same swing reads 0", function()
        card_unit("a1", BONECLAW, "player1", { 0, 1, 0 })
        card_unit("en", BONECLAW, "player2", { 0.5, 1, 0 })
        card_unit("a2", BONECLAW, "player1", { 0.5, 1, 0.5 })
        Engagement.update()
        assert.are.equal(0, swing("a1", "en"))
    end)

    it("AS10. two Irynias in range give ONE Swarm 1 (same-name, highest)", function()
        board(3)
        card_unit("ia2", IRYNIA, "player1", { -2, 1, 2 })
        assert.are.equal(1, swing("a1", "en"))
    end)

    it("AS11. the granted Swarm reaches resolve_attack damage", function()
        board(3)
        local hit = Combat.resolve_attack("a1", "en", "melee", 19)
        local s = CARD_DB[BONECLAW].stats
        assert.are.equal("hit", hit.result_type)
        assert.are.equal(s.power_hit + 1, hit.damage)
    end)

    it("AS12. a removed Irynia stops granting (deregister)", function()
        board(3)
        assert.are.equal(1, swing("a1", "en"))
        EffectRegistry.deregister_unit("ia")
        State.units.ia = nil
        assert.are.equal(0, swing("a1", "en"))
    end)
end)
