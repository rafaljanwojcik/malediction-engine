-- S272 / S276: the Last Wail action and the activation it happens in.
--
-- Owner ruling 2026-12-21: "the Last Wail action is an action, not an activation". Protection 1: "Once per
-- activation, this unit may absorb damage that would be dealt to a nearby ally"; Last Wail: a defeated Spirit may
-- "perform an action that costs up to 2 AP". So Protection's per-activation count is SHARED with the activation
-- the Last Wail happens in (S272 fix round 5 kept it fresh until the owner ruled; P1/P2 flipped in S276), and so
-- are Stone's Dominance's per-activation latches (kept per seat on the record). `skill_usage` stays the dying
-- Spirit's own: it is keyed by skill name only and belongs to the acting unit, so sharing it would let the
-- activating enemy's Curse or Pray use up the Spirit's own once-per-activation skill.
-- Every unit is its REAL CARD_DB row (the s123 Protection board).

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
require("hud_compat")
require("bridge")
require("ui")

local function card_unit(id, owner, card_name, pos)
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
        max_health = stats.hp,
        health = stats.hp,
        attachments = {},
        base_radius = 0.5,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

describe("S276 -- the Last Wail action shares the activation's Protection count (owner ruling 2026-12-21)", function()
    local offers

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        APSkills.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = function() end
        State.current_phase = "action"
        State.initiative = "player2"
        State.active_player = "player2"
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        _G.printToAll = function() end
        -- Knight (KN, Protection 1) nearby Rogarth (RG); the enemy Truestone (EN)
        -- activates; the Spirit (SP, player1's Tragedy of Greed) is the Last Wail unit.
        card_unit("KN", "player1", "Knight of Astaris", { 0, 1, 0 })
        card_unit("RG", "player1", "Rogarth, the Breaker", { 1.5, 1, 0 })
        card_unit("EN", "player2", "Truestone Exemplar", { 2.6, 1, 0 })
        card_unit("SP", "player1", "Tragedy of Greed", { -6, 1, 0 })
        assert.is_true(Movement.is_within("KN", "RG", 1), "PRECONDITION: the Knight is nearby Rogarth")
        State.units.KN.exhausted = true
        assert.is_true(Actions.begin_activation("EN").valid, "fixture: EN activates")
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        _tts_mock.restore()
    end)

    local function hit_rogarth(amount)
        offers = 0
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" then
                offers = offers + 1
                return { absorb = true }
            end
            return nil
        end
        Combat.apply_damage("RG", amount, { source = "attack", source_unit_id = "EN" }, function() end)
    end

    it("P1. absorbed in the activation: not offered again during the Last Wail action", function()
        hit_rogarth(2)
        assert.are.equal(1, offers, "first hit: offered")
        assert.is_true(Actions.begin_sub_activation("SP", 2, { controlled_by = "player1" }))
        hit_rogarth(2)
        assert.are.equal(0, offers, "the Last Wail action is part of EN's activation: the use is spent")
        Actions.end_sub_activation()
        hit_rogarth(2)
        assert.are.equal(0, offers, "back in EN's activation: still spent")
    end)

    it("P2. absorbed during the Last Wail action: not offered again in the rest of the activation", function()
        assert.is_true(Actions.begin_sub_activation("SP", 2, { controlled_by = "player1" }))
        hit_rogarth(2)
        assert.are.equal(1, offers, "offered inside the Last Wail action")
        Actions.end_sub_activation()
        hit_rogarth(2)
        assert.are.equal(0, offers, "the Last Wail action's use counts for EN's activation")
    end)

    it("P2b. an Undo inside the Last Wail action keeps the sharing (State.pop_undo)", function()
        assert.is_true(Actions.begin_sub_activation("SP", 2, { controlled_by = "player1" }))
        State.push_undo("SP")
        assert.is_true(State.pop_undo(), "fixture: the undo restores")
        hit_rogarth(2)
        assert.are.equal(1, offers, "offered inside the Last Wail action")
        Actions.end_sub_activation()
        hit_rogarth(2)
        assert.are.equal(0, offers, "the use still counts for EN's activation after the undo")
    end)

    it("P4. Stone's Dominance's per-activation latches are shared too (per seat, on the record)", function()
        local outer = State.current_activation
        local latch = Legacies.stones_dominance_latch("player1", outer)
        latch.echo = true
        assert.is_true(Actions.begin_sub_activation("SP", 2, { controlled_by = "player1" }))
        local inner = Legacies.stones_dominance_latch("player1", State.current_activation)
        assert.is_true(inner.echo == true, "the half used in the activation is used in its Last Wail action")
        inner.draw = true
        Actions.end_sub_activation()
        assert.is_true(Legacies.stones_dominance_latch("player1", outer).draw == true, "and back")
    end)

    it(
        "P6. the Spirit dying in ITS OWN activation: its Last Wail action shares that activation's skill_usage",
        function()
            -- S276 fix round (B-4): "an action, not an activation" -- the outer record is the same unit's, so a
            -- once-per-activation skill it used is used in the Last Wail action too (and the other way round).
            State.current_activation = { unit_id = "SP", ap = 0, skill_usage = { Curse = { uses = 1 } } }
            assert.is_true(Actions.begin_sub_activation("SP", 2, { controlled_by = "player1" }))
            assert.are.equal(1, State.current_activation.skill_usage.Curse.uses, "the Spirit's own use is spent")
            State.current_activation.skill_usage["Pray"] = { uses = 1 }
            State.push_undo("SP")
            State.pop_undo()
            State.current_activation.skill_usage["Heal"] = { uses = 1 }
            Actions.end_sub_activation()
            assert.are.equal(1, State.current_activation.skill_usage.Pray.uses, "and the Last Wail action's counts")
            assert.are.equal(1, State.current_activation.skill_usage.Heal.uses, "also after an Undo inside it")
        end
    )

    it("P5. skill_usage stays the acting unit's own: fresh in the Last Wail action", function()
        State.current_activation.skill_usage["Curse"] = { uses = 1 }
        assert.is_true(Actions.begin_sub_activation("SP", 2, { controlled_by = "player1" }))
        assert.is_nil(State.current_activation.skill_usage["Curse"], "the enemy's Curse use is not the Spirit's")
        State.current_activation.skill_usage["Pray"] = { uses = 1 }
        Actions.end_sub_activation()
        assert.is_nil(State.current_activation.skill_usage["Pray"], "nor the other way round")
        assert.are.equal(1, State.current_activation.skill_usage["Curse"].uses)
    end)

    it("P3. control: the next activation is a new one", function()
        hit_rogarth(2)
        assert.are.equal(1, offers)
        State.current_activation = nil
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        card_unit("EN2", "player2", "Truestone Exemplar", { 2.6, 1, 2 })
        assert.is_true(Actions.begin_activation("EN2").valid)
        hit_rogarth(2)
        assert.are.equal(1, offers, "a new activation: offered again")
    end)
end)
