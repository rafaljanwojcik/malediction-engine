-- S272 item 3 (triage #10, latent): a Last Wail sub-activation reset the
-- per-activation Protection counter, so Protection could absorb twice in what
-- is one activation.
--
-- Text: Protection 1 "Once per activation, this unit may absorb damage that
-- would be dealt to a nearby ally." Last Wail: "Whenever a Spirit ally you own
-- is defeated, before removing it from the battlefield, you may have it perform
-- an action that costs up to 2 AP." -- an action, not an activation. The July
-- FAQ erratum on the other sub-activation, ENTRAP THE MIND (p5): "Clarified that
-- the spell does not create a separate activation." docs/decisions.md (Stance):
-- "Last Wail's and Entrap the Mind's sub-activations are granted actions, not
-- activations".
--
-- So an absorb in the outer activation and one during the sub-activation it
-- opens count against the same "once per activation".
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

describe("S272 -- a Last Wail sub-activation does not reset Protection's once per activation", function()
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

    it("P1. absorbed in the activation, then not again during the Last Wail action inside it", function()
        hit_rogarth(2)
        assert.are.equal(1, offers, "first hit: offered")
        assert.is_true(Actions.begin_sub_activation("SP", 2, { controlled_by = "player1" }))
        hit_rogarth(2)
        assert.are.equal(0, offers, "the Last Wail action is part of EN's activation: not offered again")
        Actions.end_sub_activation()
        hit_rogarth(2)
        assert.are.equal(0, offers, "and still not after it")
    end)

    it("P2. absorbed during the Last Wail action, then not again in the rest of the activation", function()
        assert.is_true(Actions.begin_sub_activation("SP", 2, { controlled_by = "player1" }))
        hit_rogarth(2)
        assert.are.equal(1, offers, "offered inside the Last Wail action")
        Actions.end_sub_activation()
        hit_rogarth(2)
        assert.are.equal(0, offers, "the use counts for the activation it happened in")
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
