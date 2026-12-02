-- S131 -- the owner-approved builds of 2026-11-15 left unbuilt by S128 and S130
-- (docs/reference/faq_july2026_engine_check.md sections 1c, 1d). Authority: card
-- text > the official rulebook / FAQ (docs/reference/faq_july2026.md) > the
-- owner's rulings ("FAQ is above my rulings", owner 2026-11-15) > older recorded
-- rulings. One `describe` per item; every unit, item and relic is a REAL CARD_DB
-- row; each describe quotes the text it pins.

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
require("effects.pack_spells_a")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite, echo 6, HP 12
local AMULET = "Amulet of Vigor" -- item, Max Health 3
local HEART = "Everlasting Heart" -- relic, Max Health 5
local EVERKEEP = "Everkeep Reliquary" -- relic, no Max Health
local R = 0.75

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
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_print
local real_process_defeat

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Bridge.get_base_radius = function()
        return R
    end
    said = {}
    real_print = _G.printToAll
    real_process_defeat = Combat.process_defeat
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat.process_defeat = real_process_defeat
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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
        guid = "standee_" .. id,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

---Wrap Combat.process_defeat so the defeat's own completion is HELD until the
---test releases it -- a defeat that waits on a prompt (Death Throes, a swift
---window) looks exactly like this. Returns a function that releases it.
local function hold_defeat_completion()
    local held = {}
    Combat.process_defeat = function(uid, killer, on_complete, opts)
        return real_process_defeat(uid, killer, function()
            held[#held + 1] = on_complete
        end, opts)
    end
    return function()
        local list = held
        held = {}
        for _, f in ipairs(list) do
            if f then
                f()
            end
        end
        return #list
    end
end

-- ===========================================================================
-- Item 1 -- the +HP lost at an unequip site other than Shatter / swap / Barter
-- ===========================================================================
describe("S131 item 1 -- a defeat by lost +HP runs the normal defeat path at every site", function()
    -- July 2026 rulebook p27: "Health: A unit's health is their [HP] minus the
    -- damage they have suffered." FAQ p25 WILL OF THE FORGE: "... decreasing its
    -- health to 0 or less, is the unit defeated? A: Yes." RB p16: "When a unit is
    -- defeated, the opponent gains mastery equal to the defeated unit's cost."

    it("L1. Decree of Valcaris: the returned ally LEAVES play -- the +HP its kit carries off defeats nobody", function()
        -- Card text: "Return a non-Seeker ally you own to your hand and deploy
        -- another unit ... in its place ... The deployed unit equips any
        -- attachments the returned unit had." The ally is returned, not defeated.
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("A", AMULET))
        State.units.A.health = 2 -- 13 damage suffered of 15
        State.players.player1.hand = { RAIDER }
        local m2 = State.players.player2.mastery
        Spells._resolvers["decree_of_valcaris"](Spells.DEFINITIONS["Decree of Valcaris"], { "A", RAIDER }, "player1")
        assert.is_falsy(chat():find("loses its bonus HP", 1, true), chat())
        assert.are.equal(m2, State.players.player2.mastery, "no defeat, so no mastery for the opponent")
        assert.are.equal(0, #State.players.player1.discard, "the returned card is not in the discard")
        local replacement
        for uid, u in pairs(State.units) do
            if uid ~= "A" and u.owner == "player1" then
                replacement = u
            end
        end
        assert.is_table(replacement, "the replacement was deployed")
        assert.are.same({ AMULET }, replacement.attachments, "and it equips the returned unit's item")
    end)

    it("L2. Deadly Bargain: the banished ally leaves play -- banished, not defeated, no mastery", function()
        -- Card text: "Banish a basic or elite ally you own."
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("A", AMULET))
        State.units.A.health = 1
        local m2 = State.players.player2.mastery
        Spells._resolvers["deadly_bargain"](Spells.DEFINITIONS["Deadly Bargain"], { "A" }, "player1")
        assert.is_falsy(chat():find("loses its bonus HP", 1, true), chat())
        assert.are.equal(m2, State.players.player2.mastery)
        assert.are.same({ RAIDER }, State.players.player1.banish, "the card is banished, once")
        for _, c in ipairs(State.players.player1.discard) do
            assert.are_not.equal(RAIDER, c, "the unit card is not ALSO discarded by a defeat")
        end
    end)

    it("L3. Rebounding Throw: returning the thrown +HP item defeats the thrower, and the spell ends AFTER", function()
        -- Card text: "After resolving the attack, return the equipped item to its
        -- owner's hand." The thrower stays in play, so its health follows.
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 3, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("A", AMULET))
        State.units.A.health = 2
        activate("A")
        Combat._die_override = 1 -- a miss: the target is untouched
        local release = hold_defeat_completion()
        local done = false
        local m2 = State.players.player2.mastery
        Spells._resolvers["rebounding_throw"](
            Spells.DEFINITIONS["Rebounding Throw"],
            { "A", "E", AMULET },
            "player1",
            function()
                done = true
            end
        )
        assert.is_nil(State.units.A, "defeated by the lost +HP: " .. chat())
        assert.are.equal(m2 + Combat.defeat_mastery(RAIDER), State.players.player2.mastery, "mastery = unit cost")
        assert.is_nil(State.current_activation, "the active unit's activation ended with it")
        assert.is_false(done, "the spell's tail waits for the defeat to finish")
        assert.are.equal(1, release())
        assert.is_true(done, "and runs once it has")
        assert.are.equal(1, #(function()
            local n = {}
            for _, c in ipairs(State.players.player1.hand) do
                if c == AMULET then
                    n[#n + 1] = c
                end
            end
            return n
        end)(), "the item went to the owner's hand, once")
    end)

    it("L4. Ymirian Rage: the Heart goes, the drawn relic is claimed, THEN the unit is defeated", function()
        -- Card text: "Deal 5 damage to a unit. Return any of its equipped relics
        -- to the bottom of the relic deck. If you do, that unit claims and equips
        -- a relic from the top of the relic deck." The swap is one step; health
        -- is judged when it is done (as the deploy swap's is, S128).
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("V", "player2", { 3, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("V", HEART))
        State.units.V.health = 8 -- max 17; 5 damage -> 3; losing the Heart's 5 -> -2
        State.relic_deck = { EVERKEEP }
        activate("C")
        local release = hold_defeat_completion()
        local done = false
        Spells._resolvers["ymirian_rage"](Spells.DEFINITIONS["Ymirian Rage"], { "V", HEART }, "player1", function()
            done = true
        end)
        assert.is_nil(State.units.V, "defeated by the lost +HP: " .. chat())
        assert.is_falsy(chat():find("could not equip a relic", 1, true), "the claim happened first: " .. chat())
        assert.are.same(
            { HEART, EVERKEEP },
            State.relic_deck,
            "the Heart went to the bottom; the CLAIMED relic followed it there through the defeat (a defeated "
                .. "carrier's relic returns to the relic deck) -- not put back on top as an unclaimed draw"
        )
        assert.is_false(done, "the spell's tail waits for the defeat")
        release()
        assert.is_true(done)
    end)
end)
