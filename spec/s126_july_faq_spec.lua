-- S126 -- the July 2026 FAQ entries the S125 engine check classed "DIFFERS (open)"
-- (docs/reference/faq_july2026_engine_check.md), worked through one by one.
-- Authority: card text > the official rulebook / FAQ (docs/reference/
-- faq_july2026.md) > the owner's rulings ("FAQ is above my rulings", owner
-- 2026-11-15) > older recorded rulings. One `describe` per entry; every unit is a
-- REAL CARD_DB row; each describe quotes the entry it pins (document + page).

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

local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2, Dash, Nimble
local DEATHS_CALL = "Death's Call" -- channel, 5 echo, no target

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

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

local KNIGHT = "Knight of Astaris" -- Protection 1, Shield Wall 1, HP 12
local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection 1, Resistance 1, RNG 8, POW 3/2
local CORPSE = "Stitched Corpse" -- Resistance 1, POW 2/1, DEF 8, HP 8

---Answer every damage_absorb with `absorb`, counting the offers.
local function absorb_all()
    local offers = {}
    State._decision_auto_resolver = function(d)
        if d.type == "damage_absorb" then
            table.insert(offers, d.unit_id)
            return { absorb = true }
        end
        return nil
    end
    return offers
end

-- ===========================================================================
describe("S126 RS -- RUSH OF SALVATION absorbs more than its health", function()
    -- July 2026 FAQ p22, RUSH OF SALVATION: "Q: If I play this spell, can the
    -- unit absorb more damage than its health? A: Yes."
    it("RS1. a 3-health absorber takes the whole critical 5 and the defender takes nothing", function()
        card_unit("A", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("D", "player2", { 9.4, 1, 0 }, RAIDER)
        card_unit("B", "player2", { 11, 1, 0 }, RAIDER, 3)
        assert.is_true(Combat.validate_ranged_attack("A", "D").valid, "fixture: the shot is legal")
        activate("A")
        State.players.player2.hand = { "Rush of Salvation" }
        State.players.player2.echo = 20
        die(20) -- a critical hit: 3 + 2 = 5
        local result
        Actions.perform_attack("A", "D", "ranged", function(r)
            result = r
        end)
        assert.is_table(State.pending_decision, "Rush offered: " .. chat())
        State.resolve_decision({ card_name = "Rush of Salvation" })
        State.resolve_decision({ target_id = "B" })
        State.resolve_decision({ destination = { 11.4, 1, 0 } })
        assert.is_table(result, chat())
        assert.are.equal(5, result.damage)
        assert.is_nil(State.units.B, "the absorber took all 5 and was defeated")
        assert.are.equal(12, State.units.D.health, "nothing overflowed to the defender: " .. chat())
        assert.is_falsy(chat():find("overflows", 1, true))
    end)
end)

-- ===========================================================================
describe("S126 TD -- THUNDEROUS DEVASTATION turns a critical graze into a hit", function()
    -- July 2026 FAQ p24, THUNDEROUS DEVASTATION: "Q: Does this spell turn a
    -- critical graze into a hit? A: Yes."
    it("TD1. a natural 1 under the buff is a plain hit: POW 4, not the critical graze's fixed damage", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("a")
        State.players.player1.hand = { "Thunderous Devastation" }
        State.players.player1.echo = 20
        local cast = Spells.play_spell("player1", "Thunderous Devastation", { "a" })
        assert.is_true(cast and cast.valid ~= false, chat())
        die(1)
        local result
        Actions.perform_attack("a", "d", "melee", function(r)
            result = r
        end)
        assert.is_table(result, chat())
        assert.are.equal("hit", result.result_type)
        assert.is_false(result.is_critical)
        assert.are.equal(4, result.damage)
        assert.are.equal(12 - 4, State.units.d.health)
    end)
end)

-- ===========================================================================
describe("S126 EB -- ENFORCE BALANCE's erratum: only on an opponent with more cards", function()
    -- July 2026 FAQ p5, ERRATA ENFORCE BALANCE: "Clarified that it may only be
    -- used on an opponent who has more cards in hand than you." Card image: "An
    -- opponent that has more cards in hand than you must discard one card at a
    -- time until they have the same number of cards in hand as you."
    local function setup(mine, theirs)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 8 }, RAIDER)
        activate("a")
        State.players.player1.echo = 20
        State.players.player1.hand = { "Enforce Balance" }
        for _ = 1, mine do
            table.insert(State.players.player1.hand, RAIDER)
        end
        State.players.player2.hand = {}
        for _ = 1, theirs do
            table.insert(State.players.player2.hand, RAIDER)
        end
    end

    it("EB1. the opponent holds the SAME number: it cannot be played, no echo spent", function()
        setup(2, 2)
        local chk = Spells.can_play_spell("player1", "Enforce Balance")
        assert.is_false(chk.valid)
        assert.are.equal("your opponent does not have more cards in hand than you", chk.reason)
        local res = Spells.play_spell("player1", "Enforce Balance", {})
        assert.is_false(res.valid)
        assert.are.equal(20, State.players.player1.echo)
    end)

    it("EB2. one card more: playable (the copy being cast does not count)", function()
        setup(2, 3)
        assert.is_true(Spells.can_play_spell("player1", "Enforce Balance").valid)
    end)
end)

-- ===========================================================================
describe("S126 PR -- PROTECTION: one absorber; Resistance on each side", function()
    it("PR1. two protectors: after one absorbs, the second is NOT offered the overflow", function()
        -- July 2026 FAQ p30, PROTECTION: "When an ally suffers damage but is
        -- nearby to 2 other allies with Protection, can they both use
        -- Protection and split the damage among themselves? A: No, all damage
        -- must be absorbed by one single unit."
        card_unit("t", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("k1", "player2", { 1.6, 1, 0 }, KNIGHT, 2)
        card_unit("k2", "player2", { -1.6, 1, 0 }, KNIGHT, 2)
        card_unit("e", "player1", { 0, 1, 8 }, RAIDER)
        local offers = absorb_all()
        Combat.apply_damage("t", 6, { source = "attack", source_unit_id = "e" }, function() end)
        assert.are.equal(1, #offers, "one Protection offer: " .. chat())
        assert.are.equal(12 - 4, State.units.t.health, "the 4 beyond the absorber's health hit the target")
        local survivor = offers[1] == "k1" and "k2" or "k1"
        assert.are.equal(2, State.units[survivor].health, "the other protector absorbed nothing")
    end)

    it("PR2. a protector WITH Resistance reduces the damage it absorbs", function()
        -- July 2026 FAQ p34, PROTECTION + RESISTANCE: "If a unit with
        -- Protection also has Resistance, does it reduce the damage it absorbs?
        -- A: Yes."
        card_unit("t", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("p", "player2", { 1.6, 1, 0 }, SHIELDMAGE)
        card_unit("e", "player1", { 0, 1, 8 }, RAIDER)
        absorb_all()
        Combat.apply_damage("t", 4, { source = "attack", source_unit_id = "e" }, function() end)
        assert.are.equal(12, State.units.t.health)
        assert.are.equal(12 - 3, State.units.p.health, "4 absorbed, Resistance 1 -> 3 suffered: " .. chat())
    end)

    it("PR3. absorbing for a target WITH Resistance takes the damage before that reduction", function()
        -- July 2026 FAQ p34, PROTECTION + RESISTANCE: "If a unit with
        -- Protection absorbs damage from a unit with Resistance, does it absorb
        -- the already reduced damage? A: No."
        card_unit("t", "player2", { 0, 1, 0 }, CORPSE)
        card_unit("k", "player2", { 1.6, 1, 0 }, KNIGHT)
        card_unit("e", "player1", { 0, 1, 8 }, RAIDER)
        absorb_all()
        Combat.apply_damage("t", 4, { source = "attack", source_unit_id = "e" }, function() end)
        assert.are.equal(8, State.units.t.health)
        assert.are.equal(12 - 4, State.units.k.health, "the unreduced 4, not 3: " .. chat())
    end)
end)

-- ===========================================================================
describe("S126 TS -- TRIAL OF STONE counts damage after reduction / prevention", function()
    -- July 2026 FAQ p24, TRIAL OF STONE: "Q: When determining the attack with the
    -- highest damage, do I count the damage before or after it is reduced and/or
    -- prevented? A: After the damage is reduced/prevented. Follow-up Question: If
    -- damage is absorbed, does it still count to determine the highest damage?
    -- A: Yes."
    local function trial(ally_card, enemy_card)
        card_unit("a", "player1", { 0, 1, 0 }, ally_card)
        card_unit("d", "player2", { 1.6, 1, 0 }, enemy_card)
        activate("a")
        State.players.player1.hand = { "Trial of Stone" }
        State.players.player1.echo = 20
        State.players.player1.deck = { RAIDER, RAIDER }
        State.players.player2.deck = { RAIDER, RAIDER }
    end

    it("TS1. raw 2 vs raw 2, the ally's 2 fully reduced, the defender's reduced to 1: the DEFENDER draws", function()
        trial(CORPSE, CORPSE)
        -- the defending Corpse gains a second Resistance: 2 - 2 = 0 lands on it.
        table.insert(State.units.d.skills, { name = "Shielded", level = 1 })
        EffectRegistry.register_unit_skills("d")
        die(15) -- 15 + 2 vs DEF 8: both hit for 2
        local p1_hand, p2_hand = #State.players.player1.hand, #State.players.player2.hand
        local res = Spells.play_spell("player1", "Trial of Stone", { "a", "d" })
        assert.is_true(res and res.valid ~= false, chat())
        assert.are.equal(8, State.units.d.health, "the ally's 2 was reduced to 0: " .. chat())
        assert.are.equal(8 - 1, State.units.a.health, "the defender's 2 was reduced to 1")
        assert.are.equal(p1_hand - 1, #State.players.player1.hand, "the caster drew nothing")
        assert.are.equal(p2_hand + 1, #State.players.player2.hand, "the defender's owner drew: " .. chat())
    end)

    it("TS2. an ABSORBED hit still counts: the ally's absorbed 4 beats the defender's 1", function()
        trial(RAIDER, CORPSE)
        card_unit("k", "player2", { 1.6, 1, 1.6 }, KNIGHT) -- nearby the defender
        absorb_all()
        die(15)
        local p1_hand, p2_hand = #State.players.player1.hand, #State.players.player2.hand
        Spells.play_spell("player1", "Trial of Stone", { "a", "d" })
        assert.are.equal(8, State.units.d.health, "the Knight absorbed the ally's 4: " .. chat())
        assert.are.equal(12 - 4, State.units.k.health)
        assert.are.equal(12 - 2, State.units.a.health)
        assert.are.equal(p1_hand - 1 + 1, #State.players.player1.hand, "4 absorbed > 2: the caster drew")
        assert.are.equal(p2_hand, #State.players.player2.hand)
    end)
end)

local GRIZA = "Griza, Lingering Wound" -- Spirit Master 1, POW 5/3, HP 14 (a Spirit)
local REVENANT_SPIRIT = "Armored Revenant" -- a Spirit, HP 12
local OSKARITE = "Oskarite Blade" -- attachment: Power 1, Reap 2
local AMULET = "Amulet of Vigor" -- attachment: Max Health 3
local FLESHRIPPER = "Fleshripper" -- DEF 12, HP 18

local function add_skill(uid, name, level)
    table.insert(State.units[uid].skills, { name = name, level = level })
    EffectRegistry.register_unit_skills(uid)
end

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert.is_true(ok and true or false, "fixture: equip " .. item .. ": " .. tostring(why))
end

-- ===========================================================================
describe("S126 SB -- SPIRIT MASTER + BERSERK follows the Spirit's health", function()
    -- July 2026 FAQ p32, SPIRIT MASTER + BERSERK: "If a unit with Spirit Master
    -- and Berserk has less health than half its [HP] and uses its Spirit Master
    -- ability on another Spirit with health greater than half its [HP], does
    -- that other Spirit gain the increase in [POW] from Berserk? A: No.
    -- Follow-up Question: ... its health greater than half its [HP] and uses its
    -- Spirit Master ability on another Spirit with less health than half its
    -- [HP] ... A: Yes."
    local function board(master_hp, spirit_hp)
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA, master_hp)
        add_skill("M", "Berserk", 2)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT_SPIRIT, spirit_hp)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.card_has_subtype(REVENANT_SPIRIT, "Spirit"), "fixture: a Spirit")
        activate("M")
        die(15) -- 15 + 4 vs DEF 12: a hit, POW 5
    end

    it("SB1. master below half, Spirit above half: no +2 (5 damage)", function()
        board(5, 12)
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 5, State.units.A.health, chat())
    end)

    it("SB2. master above half, Spirit below half: +2 (7 damage)", function()
        board(14, 5)
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 7, State.units.A.health, chat())
    end)
end)

-- ===========================================================================
describe("S126 WF -- WILL OF THE FORGE (Caldera's Fist, Hammerhaft's Heritage)", function()
    ---Answer the first Caldera's Fist offer with option `key` (cf1 = +2 on our
    ---own attack, cf2 = -2), every other prompt with nothing.
    local function caldera(key)
        local offers = 0
        State._decision_auto_resolver = function(d)
            if d.type == "calderas_fist" then
                offers = offers + 1
                return { card_name = key }
            end
            return nil
        end
        return function()
            return offers
        end
    end

    it("WF1. a destroyed item's POW no longer applies: 4 + 1 (Power) + 2 -> 4 + 2 = 6", function()
        -- FAQ p24-25: "If a unit is equipped with an item that grants an effect
        -- that increases [POW] or damage has that item destroyed by the
        -- Caldera's Fist ability, does the increase in [POW] or damage still
        -- apply? A: No."
        Legacies.register("player1", "Caldera's Fist")
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", OSKARITE)
        card_unit("d", "player2", { 1.6, 1, 0 }, FLESHRIPPER)
        activate("a")
        local offers = caldera("cf1")
        die(15)
        local result
        Actions.perform_attack("a", "d", "melee", function(r)
            result = r
        end)
        assert.is_table(result, chat())
        assert.are.equal(5, result.damage, "PRECONDITION: the roll counted the Blade's Power 1")
        assert.are.equal(1, offers())
        assert.are.equal(18 - 6, State.units.d.health, chat())
    end)

    it("WF2. an [HP] item destroyed to 0 health: the ATTACKER is defeated and deals no damage", function()
        -- FAQ p25 (magenta): "... decreasing its health to 0 or less, is the unit
        -- defeated? A: Yes. Follow-up Question: If this unit is attacking, since
        -- it was defeated, does it deal damage? A: No." RB p27: "Health: A
        -- unit's health is their [HP] minus the damage they have suffered."
        Legacies.register("player1", "Caldera's Fist")
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", AMULET)
        assert.are.equal(15, State.units.a.max_health, "fixture: Max Health 3")
        State.units.a.health = 3 -- 12 damage suffered
        card_unit("d", "player2", { 1.6, 1, 0 }, FLESHRIPPER)
        activate("a")
        caldera("cf1")
        die(15)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.is_nil(State.units.a, "15 - 12 = 3 health; losing 3 HP leaves 0: defeated: " .. chat())
        assert.are.equal(18, State.units.d.health, "the defeated attacker dealt nothing")
    end)

    it("WF3. Rebounding Throw: Caldera's Fist is offered; the destroyed item is NOT returned", function()
        -- FAQ p34, WILL OF THE FORGE + REBOUNDING THROW: "If I play Rebounding
        -- Throw, can I destroy the item with the Caldera's Fist ability? A:
        -- Yes. Follow-up Question: If I do destroy the item, does it return to
        -- my hand? A: No."
        Legacies.register("player1", "Caldera's Fist")
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", OSKARITE)
        card_unit("d", "player2", { 4, 1, 0 }, FLESHRIPPER)
        activate("a")
        State.players.player1.hand = { "Rebounding Throw" }
        State.players.player1.echo = 20
        local offers = caldera("cf1")
        die(15)
        Spells.play_spell("player1", "Rebounding Throw", { "a", "d", OSKARITE })
        assert.are.equal(1, offers(), "Caldera's Fist answered the throw: " .. chat())
        assert.are.equal(0, count(State.players.player1.hand, OSKARITE), "not returned to hand")
        assert.are.equal(1, count(State.players.player1.discard, OSKARITE), "destroyed: in the discard")
    end)

    it("WF4. deploy phase: Hammerhaft's draws wait until the seat has played all its cards", function()
        -- FAQ p24: "During the deploy phase, if I play multiple items, when do I
        -- draw the cards granted by the Hamerhaft's Heritage ability? A: After
        -- all cards have been played (meaning, after staging)."
        Legacies.register("player1", "Hammerhaft's Heritage")
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 3, 1, 0 }, RAIDER)
        State.current_phase = "deploy"
        State.deploy_state = {
            active_deployer = "player1",
            sub_phase = "staging",
            staged = { player1 = {}, player2 = {} },
            done = { player1 = false, player2 = true },
            swapped = { player1 = {}, player2 = {} },
        }
        State.players.player1.deck = { RAIDER, RAIDER, RAIDER }
        EffectRegistry.equip_attachment("a", OSKARITE, nil, { reason = "play" })
        EffectRegistry.equip_attachment("b", AMULET, nil, { reason = "play" })
        assert.is_falsy(
            State.pending_decision and State.pending_decision.type == "hammerhafts_heritage_draw",
            "no offer while the seat is still playing cards"
        )
        local hand0 = #State.players.player1.hand
        pcall(Phases._deploy_player_done, "player1")
        assert.are.equal("hammerhafts_heritage_draw", State.pending_decision and State.pending_decision.type)
        assert.are.equal(OSKARITE, State.pending_decision.context.item_name, "in play order")
        pcall(State.resolve_decision, { draw = true })
        assert.are.equal("hammerhafts_heritage_draw", State.pending_decision and State.pending_decision.type)
        assert.are.equal(AMULET, State.pending_decision.context.item_name)
        pcall(State.resolve_decision, { draw = true })
        assert.are.equal(hand0 + 2, #State.players.player1.hand, "one offer per item, after staging")
        assert.is_true(State.deploy_state == nil or State.deploy_state.done.player1 == true, "then the seat is done")
    end)
end)

-- ===========================================================================
describe("S126 DW -- EFFIGY OF CHAOS: Death's Whisper resolves BEFORE Chaotic Impulse", function()
    -- July 2026 FAQ p20, EFFIGY OF CHAOS: "If a unit is defeated within 6" of a
    -- unit with Death's Whisper (such as In'Gor), do I resolve this ability
    -- before or after resolving Chaotic Impulse? A: Before."
    it("DW1. no order prompt; Death's Whisper's bottom placement changes what Chaotic Impulse reveals", function()
        Legacies.register("player2", "Chaotic Impulse")
        Legacies.register("player2", "Death's Whisper")
        card_unit("ig", "player2", { 0, 1, 0 }, "In'Gor, the Spiritbound")
        card_unit("v", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("atk", "player1", { 3, 1, 8 }, RAIDER)
        State.players.player2.deck = { DEATHS_CALL, RAIDER }
        State.players.player2.echo = 20
        local seen = {}
        State._decision_auto_resolver = function(d)
            table.insert(seen, d.type)
            if d.type == "deaths_whisper" then
                return { place = "bottom" }
            end
            if d.type == "chaotic_impulse" then
                return { play = false }
            end
            return nil
        end
        activate("atk")
        State.units.v.health = 0
        Combat.process_defeat("v", "atk", function() end)
        assert.are.equal(
            0,
            count(seen, "concurrent_trigger_order"),
            "the FAQ fixes the order: " .. table.concat(seen, ",")
        )
        local dw_i, ci_i = nil, nil
        for i, t in ipairs(seen) do
            dw_i = dw_i or (t == "deaths_whisper" and i or nil)
            ci_i = ci_i or (t == "chaotic_impulse" and i or nil)
        end
        assert.is_truthy(dw_i, table.concat(seen, ","))
        assert.is_truthy(ci_i, table.concat(seen, ","))
        assert.is_true(dw_i < ci_i, "Death's Whisper first: " .. table.concat(seen, ","))
    end)
end)

-- ===========================================================================
describe("S126 PD -- PRICE OF DEVOTION + DEATH THROES: Death Throes before the heal", function()
    -- July 2026 FAQ p32, PRICE OF DEVOTION + DEATH THROES: "Follow-up Question:
    -- Does Death Throes trigger before or after the first unit recovers health?
    -- A: Before."
    it("PD1. the sacrifice's Death Throes splash lands before the saved ally's 5", function()
        card_unit("s", "player2", { 0, 1, 0 }, RAIDER, 5) -- the saved ally (5 health)
        card_unit("b", "player2", { 1.6, 1, 0 }, "Cursehost Boar") -- Death Throes 3, the sacrifice
        card_unit("e", "player1", { 0, 1, 8 }, RAIDER)
        local order = {}
        Events.on("on_health_recovered", function(d)
            table.insert(order, "heal:" .. tostring(d.unit_id or d.target_id))
        end, { source_id = "s126_spy", priority = 1 })
        Events.on("on_damage_dealt", function(d)
            table.insert(order, "damage:" .. tostring(d.target_id))
        end, { source_id = "s126_spy", priority = 1 })
        local ctx = { target_id = "s" }
        SpellsSwift._swift_resolvers["price_of_devotion"](nil, { "s", "b", 5 }, "player2", ctx, function() end)
        assert.is_nil(State.units.b, "the sacrifice was defeated")
        local dmg_i, heal_i = nil, nil
        for i, o in ipairs(order) do
            if o == "damage:s" and not dmg_i then
                dmg_i = i
            end
            if o == "heal:s" and not heal_i then
                heal_i = i
            end
        end
        assert.is_truthy(dmg_i, "Death Throes splashed the saved ally: " .. table.concat(order, ","))
        assert.is_truthy(heal_i, table.concat(order, ","))
        assert.is_true(dmg_i < heal_i, "Death Throes BEFORE the heal: " .. table.concat(order, ","))
        assert.are.equal(5 - 3 + 5, State.units.s.health, chat())
    end)
end)

-- ===========================================================================
describe("S126 BM -- BACK FOR MORE: the unit's echo is spent; a relic equip grants mastery", function()
    -- July 2026 FAQ p16, BACK FOR MORE: "Q: Do I still have to spend echo to
    -- play the unit? A: Yes. Q: Does equipping a relic with this spell grant
    -- mastery? A: Yes."
    local DEAD = "Dead-at-Arms" -- Fallen, 3 echo, no Clumsy
    it("BM1. the redeployed Fallen unit costs its echo, and equipping the relic pays +10 mastery", function()
        assert.is_true(EffectRegistry.card_has_subtype(DEAD, "Fallen"), "fixture: a Fallen unit")
        card_unit("dead", "player1", { 0, 1, 6 }, RAIDER)
        State.units.dead.attachments = { "Trapjaw Chain" }
        State.players.player2.discard = { DEAD }
        State.players.player2.echo = 10
        State.players.player2.mastery = 0
        local ctx = { unit_id = "dead", position = { 0, 1, 6 }, attachments = State.units.dead.attachments }
        SpellsSwift._swift_resolvers["back_for_more"](nil, { DEAD }, "player2", ctx)
        assert.are.equal(10 - CARD_DB[DEAD].echo_cost, State.players.player2.echo, "the unit's echo was spent")
        assert.are.equal(Config.RELIC_CLAIM_MASTERY_BONUS, State.players.player2.mastery, chat())
    end)

    it("BM2. a seat that cannot pay the unit plays nothing; the card stays in the discard", function()
        card_unit("dead", "player1", { 0, 1, 6 }, RAIDER)
        State.players.player2.discard = { DEAD }
        State.players.player2.echo = CARD_DB[DEAD].echo_cost - 1
        local before = 0
        for _ in pairs(State.units) do
            before = before + 1
        end
        SpellsSwift._swift_resolvers["back_for_more"](
            nil,
            { DEAD },
            "player2",
            { unit_id = "dead", position = { 0, 1, 6 } }
        )
        assert.are.same({ DEAD }, State.players.player2.discard)
        local after = 0
        for _ in pairs(State.units) do
            after = after + 1
        end
        assert.are.equal(before, after)
    end)
end)

-- ===========================================================================
describe("S126 CI -- Chaotic Impulse: an unplayed spell STAYS ON TOP (owner ruling 2026-11-15)", function()
    -- Card: "Whenever a defeated unit enters your discard pile, reveal the top
    -- card of your deck. If it is a spell, you may play it. Otherwise, discard
    -- it." Owner ruling 2026-11-15: a revealed spell that is not played stays
    -- on top of the deck; only a non-spell is discarded.
    local function defeat_v(echo)
        Legacies.register("player2", "Chaotic Impulse")
        card_unit("atk", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("v", "player2", { 0, 1, 6 }, RAIDER)
        State.players.player2.deck = { DEATHS_CALL, RAIDER }
        State.players.player2.echo = echo
        activate("atk")
        State.units.v.health = 0
        Combat.process_defeat("v", "atk", function() end)
    end

    it("CI1. declined: the spell stays on top, nothing discarded", function()
        defeat_v(20)
        assert.are.equal("chaotic_impulse", State.pending_decision and State.pending_decision.type, chat())
        State.resolve_decision({ play = false })
        assert.are.equal(DEATHS_CALL, State.players.player2.deck[1], chat())
        assert.are.equal(0, count(State.players.player2.discard, DEATHS_CALL))
        assert.is_truthy(chat():find("stays on top of the deck", 1, true), chat())
    end)

    it("CI2. unaffordable: not offered, and it stays on top", function()
        defeat_v(2)
        assert.are.equal(DEATHS_CALL, State.players.player2.deck[1], chat())
        assert.are.equal(0, count(State.players.player2.discard, DEATHS_CALL))
        assert.is_truthy(chat():find("insufficient echo", 1, true), chat())
        assert.is_truthy(chat():find("stays on top of the deck", 1, true), chat())
    end)

    it("CI3. control: a revealed NON-spell is still discarded", function()
        Legacies.register("player2", "Chaotic Impulse")
        card_unit("atk", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("v", "player2", { 0, 1, 6 }, RAIDER)
        State.players.player2.deck = { RAIDER, DEATHS_CALL }
        activate("atk")
        State.units.v.health = 0
        Combat.process_defeat("v", "atk", function() end)
        assert.are.equal(DEATHS_CALL, State.players.player2.deck[1])
    end)
end)

-- ===========================================================================
describe("S126 X -- X COST CARDS (RB p5 row 13; owner ruling 2026-11-15)", function()
    -- RB July 2026 p5: "Before playing an X cost card, its player must define a
    -- value for it, then spend echo to play it ... If an ability or effect
    -- causes an X cost card to be played without spending echo, the value of X
    -- is 0." Owner ruling 2026-11-15: a PAID X is at least 1 ("Just to waste a
    -- card?").
    it("X1. a paid X of 0 is refused before any payment; the number slot starts at 1", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 8 }, RAIDER)
        activate("a")
        State.players.player1.hand = { "Liastrum Decimation" }
        State.players.player1.echo = 10
        local res = Spells.play_spell("player1", "Liastrum Decimation", { "e", 0 })
        assert.is_false(res.valid)
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(1, Spells.DEFINITIONS["Liastrum Decimation"].target_slots[2].min)
    end)

    it("X2. no free-cast door reaches the engine's only X card (it is UNIQUE; every door is basic/elite)", function()
        assert.are.equal("X", CARD_DB["Liastrum Decimation"].echo_cost)
        assert.are.equal("unique", CARD_DB["Liastrum Decimation"].rank)
        local x_cards = 0
        for _, c in pairs(CARD_DB) do
            if c.echo_cost == "X" then
                x_cards = x_cards + 1
            end
        end
        assert.are.equal(1, x_cards, "a second X card would need the free-cast X = 0 rule wired")
        for _, door in ipairs({ "Spell Plunder", "Rippling Potential", "Echo of Sarstan" }) do
            assert.is_truthy(CARD_DB[door].ability_text:find("basic or elite", 1, true), door)
        end
        assert.is_truthy(SKILL_DB["Spell Recall"].levels[1]:find("asic", 1, true) ~= nil, "Spell Recall")
    end)
end)

-- ===========================================================================
describe("S126 RT -- RETRIBUTION is played after the damage is suffered", function()
    -- July 2026 FAQ p22, RETRIBUTION: "Q: Can I play Retribution before
    -- suffering damage? A: No." / "If a unit suffers more damage than its
    -- health, does this spell deal to the attacker the full damage inflicted or
    -- only their remaining health? A: The full damage inflicted."
    it("RT1. offered in damage_suffered with the damage already on the defender; the full 4 goes back", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER, 3)
        activate("a")
        State.players.player2.hand = { "Retribution" }
        State.players.player2.echo = 20
        local offers = {}
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                local w = d.context and d.context.window_type
                table.insert(offers, { window = w, d_health = State.units.d and State.units.d.health })
                if w == "damage_suffered" then
                    return { card_name = "Retribution" }
                end
                return { decline = true }
            end
            return nil
        end
        die(15)
        Actions.perform_attack("a", "d", "melee", function() end)
        local hit = nil
        for _, o in ipairs(offers) do
            if o.window == "damage_suffered" then
                hit = o
            end
            assert.are_not.equal("damage_about_to_be_dealt", o.window, "never before the damage")
        end
        assert.is_table(hit, "Retribution was offered after the damage: " .. chat())
        assert.are.equal(0, hit.d_health, "the defender had already suffered the 4")
        assert.are.equal(12 - 4, State.units.a.health, "the full 4 (overkill included) back: " .. chat())
    end)
end)

-- ===========================================================================
describe("S126 CP -- CLEAVE + PROTECTION: a nearby absorber defeated by the absorb grants Cleave", function()
    -- July 2026 FAQ p35, CLEAVE + PROTECTION: "Follow-up Question: If a unit
    -- with Cleave attacks an enemy, and another enemy that is nearby the
    -- attacker is defeated as a result of using Protection to absorb the
    -- damage, does the attacker gain a free melee attack from its Cleave
    -- ability? A: Yes." (not nearby: "A: No.")
    local function board(knight_pos)
        card_unit("c", "player1", { 0, 1, 0 }, "Rogarth, the Breaker") -- Cleave, POW 6/2
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("k", "player2", knight_pos, KNIGHT, 2)
        activate("c")
        absorb_all()
        die(15)
    end

    local function spy_cleave()
        local n = { count = 0 }
        Events.on("on_free_action_granted", function(d)
            if d.source == "Cleave" then
                n.count = n.count + 1
            end
        end, { source_id = "s126_cleave_spy", priority = 1 })
        return n
    end

    it("CP1. the Knight, nearby the attacker, absorbs and is defeated: Cleave's free attack", function()
        board({ 1.0, 1, 1.4 }) -- nearby both the defender and the attacker
        assert.is_true(Movement.is_within("c", "k", 1), "fixture: nearby the attacker")
        local cleaves = spy_cleave()
        Actions.perform_attack("c", "d", "melee", function() end)
        assert.is_nil(State.units.k, "the Knight's absorb defeated it: " .. chat())
        assert.are.equal(1, cleaves.count, "Cleave triggered: " .. chat())
    end)

    it("CP2. control: an absorber NOT nearby the attacker grants nothing", function()
        board({ 3.1, 1, 0 })
        assert.is_false(Movement.is_within("c", "k", 1), "fixture: not nearby the attacker")
        local cleaves = spy_cleave()
        Actions.perform_attack("c", "d", "melee", function() end)
        assert.is_nil(State.units.k, chat())
        assert.are.equal(0, cleaves.count)
    end)
end)

-- ===========================================================================
describe("S126 RV -- SPELL IMMUNITY + RAVENOUS SWARM: an ignoring ally does not stop the 4", function()
    -- July 2026 FAQ p37, SPELL IMMUNITY + RAVENOUS SWARM: "If I play Ravenous
    -- Swarm, can I deal 2 damage to an ally with Spell Immunity? A: Yes.
    -- Follow-up question: If the ally with the Spell Immunity ability decides to
    -- ignore the spell (to not suffer 2 damage), will the spell still resolve
    -- its effect and deal 4 damage to the enemy unit? A: Yes."
    it("RV1. the Gateway Guardian ignores: no 2 on it, the enemy still takes 4", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("g", "player1", { 3, 1, 0 }, "Gateway Guardian") -- Spell Immunity 1
        card_unit("e", "player2", { 0, 1, 8 }, RAIDER)
        activate("c")
        State.players.player1.hand = { "Ravenous Swarm" }
        State.players.player1.echo = 20
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "spell_immunity" then
                asked = asked + 1
                return { ignore = true }
            end
            return nil
        end
        Spells.play_spell("player1", "Ravenous Swarm", { "e", "g" })
        assert.are.equal(1, asked, "the immune ally was asked: " .. chat())
        assert.are.equal(16, State.units.g.health, "it ignored the 2")
        assert.are.equal(12 - 4, State.units.e.health, "the 4 still landed: " .. chat())
    end)
end)

-- ===========================================================================
describe("S126 SW -- SHIFTING WINDS: any unit within 6 of the target, range and LoS ignored", function()
    -- July 2026 FAQ p23, SHIFTING WINDS: "Q: Can I redirect the attack to any
    -- unit (allies or enemies)? A: Yes. Follow-up Question: Can I redirect the
    -- attack to the attacker? A: Yes. Q: Does the new target of the attack have
    -- to be within range and LoS from the attacker? A: No. Follow-up Question:
    -- ... the attack would still be performed against the new target (meaning I
    -- would still conclude all the steps of the attack)? A: Yes."
    local function board()
        card_unit("A", "player1", { 0, 1, 0 }, SHIELDMAGE) -- RNG 8
        card_unit("D", "player2", { 7.4, 1, 0 }, RAIDER)
        card_unit("C", "player1", { 13, 1, 0 }, RAIDER) -- within 6 of D, beyond RNG 8 of A
        assert.is_true(Movement.is_within("D", "C", 6), "fixture: C within 6 of D")
        assert.is_false(Combat.validate_ranged_attack("A", "C").valid, "fixture: A cannot shoot C")
    end

    it("SW1. the slot offers a unit beyond the attacker's range, and the attacker itself", function()
        board()
        local filter = Spells.DEFINITIONS["Shifting Winds"].target_slots[1].candidate_filter
        local ctx = { attacker_id = "A", target_id = "D", attack_type = "ranged" }
        assert.is_true(filter("C", {}, {}, "player2", ctx), "beyond range: still a legal redirect")
        assert.is_true(Movement.is_within("D", "A", 6), "fixture: the attacker is within 6 of D")
        assert.is_true(filter("A", {}, {}, "player2", ctx), "the attacker itself")
    end)

    it("SW2. the redirected attack is performed against the out-of-range unit", function()
        board()
        activate("A")
        State.players.player2.hand = { "Shifting Winds" }
        State.players.player2.echo = 20
        die(15) -- 15 + 2 vs DEF 12: a hit, POW 3
        Actions.perform_attack("A", "D", "ranged", function() end)
        assert.is_table(State.pending_decision, "Shifting Winds offered: " .. chat())
        State.resolve_decision({ card_name = "Shifting Winds" })
        State.resolve_decision({ target_id = "C" })
        assert.are.equal(12, State.units.D.health, "the declared target is no longer hit")
        assert.are.equal(12 - 3, State.units.C.health, "the attack concluded against C: " .. chat())
    end)
end)

-- ===========================================================================
describe("S126 TP -- SHIFTING WINDS + TEMPEST SCEPTER: the line stays on the declared target", function()
    -- July 2026 FAQ p33, SHIFTING WINDS + TEMPEST SCEPTER: "Which unit is used to
    -- determine where LoS is traced through for this attack sequence? A: Unit B.
    -- ... would unit D be attacked by unit A, due to the Tempest Scepter's
    -- ability, since when LoS was traced to unit B, it went through unit D ...?
    -- A: Yes. ... unit A would attack exclusively units C and D? A: Yes."
    it("TP1. D (on the line to B) is attacked; B (the declared target) is not", function()
        Legacies.register("player1", "Tempest Scepter")
        card_unit("A", "player1", { 0, 1, 0 }, SHIELDMAGE)
        State.units.A.attachments = { "Tempest Scepter" }
        card_unit("Dl", "player2", { 4, 1, 0 }, RAIDER) -- on the A-B line
        card_unit("B", "player2", { 8, 1, 0 }, RAIDER) -- declared target
        card_unit("C", "player2", { 8, 1, 4 }, RAIDER) -- the redirect
        activate("A")
        die(15)
        local ev = {
            attacker_id = "A",
            target_id = "C",
            attack_type = "ranged",
            result = { result_type = "hit", damage = 3 },
            redirected_from = "B",
            retaliators = {},
            continuations = {},
        }
        Events.fire("on_attack_resolved", ev)
        Events.drain_continuations(ev.continuations, function() end)
        assert.is_true(State.units.Dl.health < 12, "D on the line to B was attacked: " .. chat())
        assert.are.equal(12, State.units.B.health, "B is not attacked")
    end)
end)
