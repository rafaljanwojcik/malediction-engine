-- S93 (Stage 3 M6, stage 2): the bot uses the relic actives (Fang of the
-- Damned, Spelleater Mask, Everkeep Reliquary), Spell Recall, Reforge and
-- Necromancy, and chooses WHICH relic (and which unit) it claims. Normal and
-- Hard only (owner ruling M6-own-2): an Easy seat's menu and prompts are
-- untouched. Every action through the seat's door (ruling M6-ctl-1): the menu
-- verbs, then the same prompts the HUD answers.
--
-- Rulings, as built (bot.lua's M6 S2 section names each):
--   M6-S2-a Fang: a likely kill (MAY_KILL_P), or the bearer keeps
--           FANG_MIN_HP_AFTER after the 3 and E[dealt] + P(hit)*heal - 3 > 0;
--           never a ranged Fang while engaged; kill first, then lowest HP.
--   M6-S2-b Spelleater: bearer damaged, a DEAD spell only (spell_exclusion,
--           never a reaction swift), the cheapest.
--   M6-S2-c Everkeep: a display relic beating Everkeep's own table value by
--           EVERKEEP_MARGIN, else the button is never opened.
--   M6-S2-e Spell Recall: plays a tier 0/1 spell the bot would cast now, from
--           either discard, the costliest first.
--   M6-S2-f Reforge: after the moves (idle value), never engaged.
--   M6-S2-g Necromancy: before the moves, never engaged, the costliest.
--   M6-S2-h relic claim: the value table x unit role; the deck only when no
--           display relic beats the deck's mean.
--   M6-S2-i Call Spellbound / Swap Spellbound stay excluded.
--   M6-S2-j the relic actives first in the menu (0 AP).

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
require("effects.active_relics")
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

local MAULER = "Cabra Mauler" -- melee, 12 HP, Wild Strike
local XBOW = "Citadel Crossbowman" -- ranged, RNG 8
local KINSHIP = "Disgraced Kinship" -- basic Fallen, 3 echo
local DEADARMS = "Dead-at-Arms" -- basic Fallen, 3 echo
local DEAD_SPELL = "Corpse Explosion" -- Bot.SPELL_EXCLUDED
local LIVE_SPELL = "Twin Flames" -- 2 damage to up to 2 enemies, tier 0

local said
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
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function equip(uid, name)
    assert(EffectRegistry.equip_attachment(uid, name), "equip refused: " .. name)
end

local function activate(uid)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function menu(uid)
    return {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
end

---The menu's answers as short words.
local function words(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        local v = a.value
        if type(v) == "table" and v.action == "relic" then
            table.insert(out, "relic:" .. v.relic_button)
        elseif type(v) == "table" and v.action == "legacy" then
            table.insert(out, "legacy:" .. v.legacy_name)
        elseif type(v) == "table" and v.action == "skill" then
            table.insert(out, "skill:" .. v.skill_name)
        elseif type(v) == "table" and v.action == "spell" then
            table.insert(out, "spell:" .. v.card_name)
        elseif type(v) == "table" and v.action == "attack" then
            table.insert(out, "attack:" .. v.target_id)
        elseif type(v) == "table" then
            table.insert(out, tostring(v.action))
        else
            table.insert(out, tostring(v))
        end
    end
    return out
end

local function index_of(list, w)
    for i, x in ipairs(list) do
        if x == w then
            return i
        end
    end
    return nil
end

local function has_prefix(list, prefix)
    for _, x in ipairs(list) do
        if x:sub(1, #prefix) == prefix then
            return true
        end
    end
    return false
end

---Tick the bot until the pending decision is of `type` (or `n` ticks).
local function tick_to(type_, n)
    for _ = 1, n or 6 do
        if State.pending_decision and State.pending_decision.type == type_ then
            return State.pending_decision
        end
        Bot.tick()
    end
    return State.pending_decision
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
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player2.echo = 10
    State.players.player1.echo = 0
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot._answer_counts = {}
    Bot._m6_plan = nil
    Bot.set_level("player2", "normal")
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "show_relic_display_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot.set_level("player2", "normal")
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
describe("S93 M6-S2-a -- Fang of the Damned", function()
    it("a likely kill: Fang FIRST, through the verb and the real picker; the kill lands", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("weak", "player1", { 1.6, 1, 0 }, MAULER, 2)
        equip(me, "Fang of the Damned")
        activate(me)
        local w = words(menu(me))
        assert.are.equal("relic:fang_melee", w[1])
        assert.is_truthy(index_of(w, "attack:weak"), "the plain attack stays behind it")
        Phases._prompt_action()
        assert.are.same({ action = "relic", relic_button = "fang_melee" }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_use_fang", picker.type)
        assert.are.same({ target_id = "weak" }, Bot.choose(picker))
        Bot.tick()
        tick_to("action_choose_action")
        assert.is_true(State.current_activation.fang_used)
        assert.is_nil(State.units.weak, "the free attack killed it")
        assert.are.equal(1, Bot._answer_counts["m6_relic:Fang of the Damned"])
        assert.are.equal(2, State.current_activation.ap, "Fang spent no AP")
    end)

    it("the KILL arm alone: a bearer too low for a plain use still takes the likely kill", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER, 7)
        card_unit("weak", "player1", { 1.6, 1, 0 }, MAULER, 2)
        equip(me, "Fang of the Damned")
        activate(me)
        assert.is_true(7 - Bot.FANG_COST < Bot.FANG_MIN_HP_AFTER, "fixture: the plain arm is shut")
        assert.are.equal("relic:fang_melee", words(menu(me))[1])
    end)

    it("no kill and the bearer would drop below FANG_MIN_HP_AFTER: no Fang", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER, 7)
        card_unit("tough", "player1", { 1.6, 1, 0 }, MAULER)
        equip(me, "Fang of the Damned")
        activate(me)
        assert.is_true(7 - Bot.FANG_COST < Bot.FANG_MIN_HP_AFTER, "fixture: 4 left after the cost")
        assert.is_false(has_prefix(words(menu(me)), "relic:"))
    end)

    it("no kill, healthy bearer, a worthwhile swing: Fang is used (the non-kill arm)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("tough", "player1", { 1.6, 1, 0 }, MAULER)
        equip(me, "Fang of the Damned")
        activate(me)
        local r = Bot._M6S2.fang_read(me, "tough", "melee")
        assert.is_true(r.p_kill < Bot.MAY_KILL_P, "fixture: not a kill")
        assert.is_true(r.e_dealt + r.p_hit * 3 - 3 > 0, "fixture: worth its cost")
        assert.are.equal("relic:fang_melee", words(menu(me))[1])
    end)

    it("a weak swing that is not worth its 3 is not used", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("tough", "player1", { 1.6, 1, 0 }, MAULER)
        equip(me, "Fang of the Damned")
        activate(me)
        stub(Bot._M6S2, "fang_read", function()
            return { p_kill = 0, p_hit = 0.2, e_dealt = 1.5 }
        end)
        assert.is_false(has_prefix(words(menu(me)), "relic:"))
    end)

    it("the target is the kill first, then the lowest health", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("a", "player1", { 1.6, 1, 0 }, MAULER, 9)
        card_unit("b", "player1", { -1.6, 1, 0 }, MAULER, 2)
        equip(me, "Fang of the Damned")
        activate(me)
        local fang = Bot._M6S2.fang_pick(me, ActiveRelics.get_available(me))
        assert.are.equal("b", fang.target_id)
    end)

    it("the picker answers the PLANNED target first, even when another ranks higher", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("a", "player1", { 1.6, 1, 0 }, MAULER, 9)
        card_unit("b", "player1", { -1.6, 1, 0 }, MAULER, 2)
        equip(me, "Fang of the Damned")
        activate(me)
        Bot._M6S2.arm("fang", "k", { target_id = "a", attack_type = "melee" })
        local picker = {
            type = "action_use_fang",
            player_key = "player2",
            context = { unit_id = me, attack_type = "melee", valid_targets = { { unit_id = "b" }, { unit_id = "a" } } },
        }
        assert.are.same({ target_id = "a" }, Bot.choose(picker))
        Bot._m6_plan = nil
        assert.are.same({ target_id = "b" }, Bot.choose(picker), "unplanned: kill first")
    end)

    it("a RANGED Fang while engaged is never used", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, XBOW)
        card_unit("near", "player1", { 1.4, 1, 0 }, MAULER)
        card_unit("far", "player1", { 0, 1, 6 }, XBOW, 2)
        equip(me, "Fang of the Damned")
        activate(me)
        assert.is_true(Engagement.is_engaged(me), "fixture: engaged")
        local fang = Bot._M6S2.fang_pick(me, {
            { button_id = "fang_ranged", relic_name = "Fang of the Damned", kind = "attack", attack_type = "ranged" },
        })
        assert.is_nil(fang)
    end)

    it("EASY never uses it (the menu is today's)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("weak", "player1", { 1.6, 1, 0 }, MAULER, 2)
        equip(me, "Fang of the Damned")
        activate(me)
        Bot.set_level("player2", "easy")
        assert.is_false(has_prefix(words(menu(me)), "relic:"))
        local picker = {
            type = "action_use_fang",
            player_key = "player2",
            context = { unit_id = me, attack_type = "melee", valid_targets = { { unit_id = "weak" } } },
        }
        assert.are.same({}, Bot._M6S2.use_fang(picker))
        assert.are.equal("cancel", Bot.choose(picker), "the generic cancel")
    end)

    it("HARD uses it too (the M6 actions sit after Hard's re-rank)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("weak", "player1", { 1.6, 1, 0 }, MAULER, 2)
        equip(me, "Fang of the Damned")
        activate(me)
        Bot.set_level("player2", "hard")
        assert.are.equal("relic:fang_melee", words(menu(me))[1])
    end)
end)

-- =========================================================================
describe("S93 M6-S2-b -- Spelleater Mask", function()
    it("damaged bearer + a dead spell: used, the dead spell discarded, +5", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER, 5)
        card_unit("e", "player1", { 20, 1, 20 }, MAULER)
        equip(me, "Spelleater Mask")
        State.players.player2.hand = { LIVE_SPELL, DEAD_SPELL }
        assert.is_not_nil(Bot.spell_exclusion(DEAD_SPELL), "fixture: the bot never casts it")
        activate(me)
        assert.are.equal("relic:spelleater", words(menu(me))[1])
        Phases._prompt_action()
        Bot.tick()
        local d = tick_to("action_use_spelleater")
        assert.are.equal("action_use_spelleater", d.type)
        assert.are.same({ spell_name = DEAD_SPELL }, Bot.choose(d))
        Bot.tick()
        assert.are.equal(10, State.units[me].health)
        assert.are.same({ LIVE_SPELL }, State.players.player2.hand)
        assert.are.equal(1, Bot._answer_counts["m6_relic:Spelleater Mask"])
    end)

    it("never a spell the bot could cast; never at full health", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER, 5)
        card_unit("e", "player1", { 20, 1, 20 }, MAULER)
        equip(me, "Spelleater Mask")
        State.players.player2.hand = { LIVE_SPELL }
        activate(me)
        assert.is_false(has_prefix(words(menu(me)), "relic:"))
        State.players.player2.hand = { DEAD_SPELL }
        State.units[me].health = State.units[me].max_health
        assert.is_false(has_prefix(words(menu(me)), "relic:"))
    end)

    -- M6 final fix round (verifier V61): the ORDER among dead spells.
    it(
        "two dead spells of different cost: the CHEAPER is discarded (hand order and name order both say otherwise)",
        function()
            local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER, 5)
            card_unit("e", "player1", { 20, 1, 20 }, MAULER)
            equip(me, "Spelleater Mask")
            local dear, cheap = "Corpse Explosion", "Raptor's Lift"
            assert.is_true(Bot._M6S2.dead_spell(dear) and Bot._M6S2.dead_spell(cheap), "fixture: both dead")
            assert.is_true(
                tonumber(CARD_DB[cheap].echo_cost) < tonumber(CARD_DB[dear].echo_cost),
                "fixture: " .. cheap .. " is cheaper"
            )
            assert.is_true(dear < cheap, "fixture: the dearer sorts first by name")
            State.players.player2.hand = { dear, cheap }
            assert.are.equal(cheap, Bot._M6S2.spelleater_pick(me, "player2"))
            assert.are.equal(cheap, Bot._M6S2.spelleater_pick(me, "player2", { dear, cheap }), "over the offered list")
            -- Through the real chain: the cheap one leaves the hand, the dear stays.
            activate(me)
            Phases._prompt_action()
            Bot.tick()
            local d = tick_to("action_use_spelleater")
            assert.are.equal("action_use_spelleater", d.type)
            assert.are.same({ spell_name = cheap }, Bot.choose(d))
            Bot.tick()
            assert.are.same({ dear }, State.players.player2.hand)
        end
    )

    it("never a reaction swift (the bot still answers windows with those)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER, 5)
        local ward = nil
        for name, cd in pairs(CARD_DB) do
            if cd.card_type == "swift" and SpellsSwift.is_reaction_only(name) and ward == nil then
                ward = name
            end
        end
        assert(ward, "fixture: a reaction swift exists")
        assert.is_false(Bot._M6S2.dead_spell(ward))
        assert.is_nil(Bot._M6S2.spelleater_pick(me, "player2", { ward }))
    end)
end)

-- =========================================================================
describe("S93 M6-S2-c -- Everkeep Reliquary", function()
    it("a clearly better display relic: swapped through the seat's prompt", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, XBOW)
        card_unit("e", "player1", { 20, 1, 20 }, MAULER)
        equip(me, "Everkeep Reliquary")
        State.relic_display = { "Martyr's Vexillum", "Veilpiercer" }
        State.relic_deck = { "Ring of Time" }
        activate(me)
        assert.are.equal("relic:everkeep", words(menu(me))[1])
        Phases._prompt_action()
        Bot.tick()
        local d = tick_to("everkeep_reliquary")
        assert.are.same({ relic_name = "Veilpiercer" }, Bot.choose(d))
        Bot.tick()
        assert.is_true(Bot._M6S2.has(me, "Veilpiercer"))
        assert.is_false(Bot._M6S2.has(me, "Everkeep Reliquary"))
        assert.are.equal(1, Bot._answer_counts["m6_relic:Everkeep Reliquary"])
    end)

    it("nothing clearly better: the button is never opened (a pass would spend it)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("e", "player1", { 20, 1, 20 }, MAULER)
        equip(me, "Everkeep Reliquary")
        State.relic_display = { "Martyr's Vexillum", "Veilpiercer", "Guardian's Aegis" }
        activate(me)
        assert.is_false(has_prefix(words(menu(me)), "relic:"))
    end)
end)

-- =========================================================================
describe("S93 M6-S2-e -- Spell Recall (Ring of Time)", function()
    it("recalls the best castable spell from EITHER discard, before the moves, through the real chain", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player1", { 0, 1, 7 }, MAULER)
        equip(me, "Ring of Time")
        State.players.player1.discard = { LIVE_SPELL }
        activate(me)
        local w = words(menu(me))
        local at = index_of(w, "skill:Spell Recall")
        assert.is_truthy(at, "offered")
        local mv = index_of(w, "move")
        if mv then
            assert.is_true(at < mv, "before the moves")
        end
        -- Drive it: the menu -> the discard picker -> the target picker.
        Phases._prompt_action()
        local d = State.pending_decision
        local pick = nil
        for i, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.skill_name == "Spell Recall" then
                pick = i
            end
        end
        Bot._act({ decision = d, pk = "player2" }, Bot.decision_answers(d)[pick])
        local ds = State.pending_decision
        assert.are.equal("action_select_skill_discard_spell", ds.type)
        assert.are.same({ choice = LIVE_SPELL, from_player = "player1" }, Bot.choose(ds))
        Bot.tick()
        local dt = tick_to("action_select_spell_target")
        assert.are.equal("action_select_spell_target", dt.type)
        Bot.tick()
        assert.are.equal(State.units.foe.max_health - 2, State.units.foe.health, "Twin Flames' 2 landed")
        assert.are.same({ LIVE_SPELL }, State.players.player1.banish, "banished from its owner's pile")
        assert.are.equal(0, State.current_activation.ap, "2 AP spent")
        assert.are.equal(1, Bot._answer_counts.m6_spell_recall)
    end)

    it("no spell worth recalling: never offered", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player1", { 0, 1, 30 }, MAULER)
        equip(me, "Ring of Time")
        State.players.player1.discard = { DEAD_SPELL, "Writhing Pain" }
        activate(me)
        assert.is_nil(index_of(words(menu(me)), "skill:Spell Recall"))
    end)

    it("Easy: never offered, and its picker answer is the generic cancel", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player1", { 0, 1, 7 }, MAULER)
        equip(me, "Ring of Time")
        State.players.player1.discard = { LIVE_SPELL }
        activate(me)
        Bot.set_level("player2", "easy")
        assert.is_nil(index_of(words(menu(me)), "skill:Spell Recall"))
        local d = {
            type = "action_select_skill_discard_spell",
            player_key = "player2",
            context = {
                unit_id = me,
                skill_name = "Spell Recall",
                valid_spells = { { name = LIVE_SPELL, from_player = "player1" } },
            },
        }
        assert.are.same({ choice = "cancel" }, Bot.choose(d))
    end)
end)

-- =========================================================================
describe("S93 M6-S2-g / M6-S2-f -- Necromancy and Reforge", function()
    it("Necromancy: the costliest basic Fallen from the discard, raised through the real chain", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, "Countess Morrida Umberland")
        card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
        State.players.player2.discard = { "Stitched Corpse", KINSHIP }
        activate(me)
        local w = words(menu(me))
        local at = index_of(w, "skill:Necromancy")
        assert.is_truthy(at)
        local mv = index_of(w, "move")
        if mv then
            assert.is_true(at < mv, "before the moves")
        end
        Phases._prompt_action()
        local d = State.pending_decision
        local pick = nil
        for i, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.skill_name == "Necromancy" then
                pick = i
            end
        end
        Bot._act({ decision = d, pk = "player2" }, Bot.decision_answers(d)[pick])
        local dn = State.pending_decision
        assert.are.equal("action_select_skill_necromancy", dn.type)
        assert.are.same({ choice = KINSHIP }, Bot.choose(dn))
        Bot.tick()
        local raised = 0
        for _, u in pairs(State.units) do
            if u.card_name == KINSHIP and u.owner == "player2" then
                raised = raised + 1
            end
        end
        assert.are.equal(1, raised)
        assert.are.equal(1, Bot._answer_counts.m6_necromancy)
    end)

    it("Necromancy is never offered while engaged (it provokes)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, "Countess Morrida Umberland")
        card_unit("foe", "player1", { 1.6, 1, 0 }, MAULER)
        State.players.player2.discard = { DEADARMS }
        activate(me)
        assert.is_true(Engagement.is_engaged(me), "fixture: engaged")
        assert.is_nil(index_of(words(menu(me)), "skill:Necromancy"))
    end)

    it("Reforge: after the moves, the costliest item onto the costliest ally, through the real chain", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, "Auric Evenhand")
        card_unit("ally", "player2", { 2.5, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
        State.players.player2.discard = { "Great Shield", "Scout's Boots" }
        activate(me)
        local w = words(menu(me))
        local at = index_of(w, "skill:Reforge")
        assert.is_truthy(at)
        assert.are.equal(index_of(w, "end") - 1, at, "the last answer before End, after the moves")
        assert.is_true(index_of(w, "move") < at)
        local plan = Bot._M6S2.reforge_pick(me, "player2")
        assert.are.equal("Scout's Boots", plan.item)
        Phases._prompt_action()
        local d = State.pending_decision
        local pick = nil
        for i, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.skill_name == "Reforge" then
                pick = i
            end
        end
        Bot._act({ decision = d, pk = "player2" }, Bot.decision_answers(d)[pick])
        assert.are.equal("action_select_skill_reforge_item", State.pending_decision.type)
        assert.are.same({ choice = "Scout's Boots" }, Bot.choose(State.pending_decision))
        Bot.tick()
        local dt = State.pending_decision
        assert.are.equal("action_select_skill_reforge_target", dt.type)
        assert.are.same({ target_id = plan.target_id, confirmed = true }, Bot.choose(dt))
        Bot.tick()
        assert.is_true(Bot._M6S2.has(plan.target_id, "Scout's Boots"))
        assert.are.equal(1, Bot._answer_counts.m6_reforge)
    end)
end)

-- =========================================================================
describe("S93 M6-S2-i -- Call Spellbound / Swap Spellbound stay excluded", function()
    it("Nariev's two skills are never offered, and the picker keeps the generic decline", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, "Nariev, Master of the Grotesque")
        card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
        activate(me)
        local w = words(menu(me))
        assert.is_nil(index_of(w, "skill:Call Spellbound"))
        assert.is_nil(index_of(w, "skill:Swap Spellbound"))
        assert.is_string(Bot.M6_EXCLUDED_SKILLS["Call Spellbound"])
        assert.is_string(Bot.M6_EXCLUDED_SKILLS["Swap Spellbound"])
        assert.are.equal(
            "decline",
            Bot.choose({
                type = "action_select_skill_call_spellbound",
                player_key = "player2",
                context = { matches = { "Spellbound Gargoyle" } },
            })
        )
    end)
end)

-- =========================================================================
describe("S93 M6-S2-h -- which relic, and which unit, the bot claims", function()
    local function claim(display, claimable, deck)
        return {
            type = "relic_claim",
            player_key = "player2",
            context = { claimable = claimable, available_relics = display, deck_has_cards = deck ~= false },
        }
    end

    it("the best (unit, relic) pair by the table: the ranged unit takes Veilpiercer", function()
        card_unit("melee", "player2", { 0, 1, 0 }, MAULER)
        card_unit("shooter", "player2", { 3, 1, 0 }, XBOW)
        local d = claim({ "Spelleater Mask", "Veilpiercer" }, {
            { unit_id = "melee", husk_id = "h1" },
            { unit_id = "shooter", husk_id = "h2" },
        })
        assert.are.same(
            { unit_id = "shooter", husk_id = "h2", source = { type = "display", relic_name = "Veilpiercer" } },
            Bot.choose(d)
        )
        local first = Bot.decision_answers(d)[1]
        assert.are.equal("m6_claim_other", first.count_tag, "differs from the first offered")
    end)

    it("a melee unit takes Reaper's Edge over Veilpiercer", function()
        card_unit("melee", "player2", { 0, 1, 0 }, MAULER)
        local d = claim({ "Veilpiercer", "Reaper's Edge" }, { { unit_id = "melee", husk_id = "h" } })
        assert.are.equal("Reaper's Edge", Bot.choose(d).source.relic_name)
    end)

    it("the deck only when no display relic beats the deck's mean", function()
        card_unit("melee", "player2", { 0, 1, 0 }, MAULER)
        local low = claim({ "Spelleater Mask", "Martyr's Vexillum" }, { { unit_id = "melee", husk_id = "h" } })
        assert.are.same({ type = "deck" }, Bot.choose(low).source)
        local high = claim({ "Spelleater Mask", "Everlasting Heart" }, { { unit_id = "melee", husk_id = "h" } })
        assert.are.equal("Everlasting Heart", Bot.choose(high).source.relic_name)
        local empty = claim({ "Spelleater Mask" }, { { unit_id = "melee", husk_id = "h" } }, false)
        assert.are.equal("Spelleater Mask", Bot.choose(empty).source.relic_name, "no deck: the display")
    end)

    it("a display relic only TIED with the deck's mean loses to the deck (the brief's literal rule)", function()
        card_unit("melee", "player2", { 0, 1, 0 }, MAULER)
        stub(Bot._M6S2, "deck_value", function()
            return 4
        end)
        local d = claim({ "Guardian's Aegis" }, { { unit_id = "melee", husk_id = "h" } })
        assert.are.equal(4, Bot._M6S2.relic_value("Guardian's Aegis", "melee"), "fixture: a tie")
        assert.are.same({ type = "deck" }, Bot.choose(d).source)
    end)

    it("a Seeker reads Everlasting Heart one point lower (its return-to-hand never applies)", function()
        card_unit("seek", "player2", { 0, 1, 0 }, "Auric Evenhand")
        card_unit("melee", "player2", { 3, 1, 0 }, MAULER)
        assert.are.equal(4, Bot._M6S2.relic_value("Everlasting Heart", "seek"))
        assert.are.equal(5, Bot._M6S2.relic_value("Everlasting Heart", "melee"))
    end)

    it("the deck's mean leaves out the display and every relic already on a unit", function()
        local m = card_unit("melee", "player2", { 0, 1, 0 }, MAULER)
        local base = Bot._M6S2.deck_value(m, {})
        equip(m, "Everlasting Heart")
        local without = Bot._M6S2.deck_value(m, { "Reaper's Edge" })
        assert.is_true(without < base, "two 5s left the pool")
    end)

    it("an identical first pick carries no counter tag; Easy keeps the S81 answers", function()
        card_unit("melee", "player2", { 0, 1, 0 }, MAULER)
        local d = claim({ "Everlasting Heart", "Spelleater Mask" }, { { unit_id = "melee", husk_id = "h" } })
        assert.is_nil(Bot.decision_answers(d)[1].count_tag)
        Bot.set_level("player2", "easy")
        local d2 = claim({ "Spelleater Mask", "Everlasting Heart" }, { { unit_id = "melee", husk_id = "h" } })
        assert.are.equal("Spelleater Mask", Bot.choose(d2).source.relic_name)
    end)

    it("the value table covers all 15 relics in CARD_DB", function()
        local n = 0
        for name, cd in pairs(CARD_DB) do
            if cd.card_type == "relic" then
                n = n + 1
                assert.is_table(Bot.RELIC_VALUES[name], "no row for " .. name)
            end
        end
        assert.are.equal(15, n)
    end)
end)

-- =========================================================================
-- S93 fix round (review findings #1-#5, #8)
-- =========================================================================
describe("S93 fix round -- the review's findings", function()
    it("#1 (S309) an enemy arriving after the activation began engages the Frenzied unit: no charge duty", function()
        -- Was "a Frenzied unit still compelled to charge gets NO relic entry": the compulsion used to be re-read
        -- without engagement, so the unit engaged here stayed compelled. SKILL_DB Frenzied: "During its activation,
        -- if this unit is not engaged, it must charge an enemy if able." -- engaged, it owes no charge (S309,
        -- Actions.frenzied_charge_required re-reads Engagement). The only Frenzied card (Paxos Gorehorn) attacks in
        -- melee only, so a still-compelled unit with a Fang target where it stands cannot be built any more.
        local me = card_unit("me", "player2", { 0, 1, 0 }, "Paxos Gorehorn")
        card_unit("far", "player1", { 0, 1, 9 }, MAULER)
        equip(me, "Fang of the Damned")
        activate(me)
        assert.is_true(Bot.frenzied(me), "fixture: compelled at the start (not engaged, a charge on FAR)")
        card_unit("near", "player1", { 1.6, 1, 0 }, MAULER, 2)
        Engagement.update()
        assert.is_true(Engagement.is_engaged(me), "fixture: engaged now")
        assert.is_false(Bot.frenzied(me))
        assert.is_true(#ActiveRelics.get_available(me) > 0, "fixture: the engine offers Fang")
        local w = words(menu(me))
        assert.is_true(has_prefix(w, "relic:"), table.concat(w, ", "))
    end)

    it("#2 Reforge is never offered while the caster is engaged (it provokes)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, "Auric Evenhand")
        card_unit("ally", "player2", { 0, 1, 2.5 }, MAULER)
        card_unit("foe", "player1", { 1.8, 1, 0 }, MAULER)
        State.players.player2.discard = { "Scout's Boots" }
        activate(me)
        assert.is_true(Engagement.is_engaged(me), "fixture: engaged")
        assert.is_true(Bot._M6S2.skill_ok(me, "Reforge", {}), "fixture: the engine allows it")
        assert.is_nil(Bot._M6S2.reforge_pick(me, "player2"))
        assert.is_nil(index_of(words(menu(me)), "skill:Reforge"))
    end)

    it("#2 the deck's mean drops when a high relic is ON A UNIT (display unchanged)", function()
        local m = card_unit("melee", "player2", { 0, 1, 0 }, MAULER)
        local other = card_unit("other", "player1", { 9, 1, 0 }, MAULER)
        local before = Bot._M6S2.deck_value(m, {})
        equip(other, "Reaper's Edge")
        assert.is_true(Bot._M6S2.deck_value(m, {}) < before)
    end)

    it("#2 Spell Recall: the same spell in BOTH discards comes from the bot's own pile", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player1", { 0, 1, 7 }, MAULER)
        equip(me, "Ring of Time")
        State.players.player1.discard = { LIVE_SPELL }
        State.players.player2.discard = { LIVE_SPELL }
        activate(me)
        assert.are.equal("player2", Bot._M6S2.recall_pick(me, "player2").from_player)
    end)

    it("#3 Single Minded: no Spell Recall (the engine refuses skills there)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player1", { 0, 1, 7 }, MAULER)
        equip(me, "Ring of Time")
        State.players.player1.discard = { LIVE_SPELL }
        activate(me)
        assert.is_truthy(index_of(words(menu(me)), "skill:Spell Recall"), "fixture: offered")
        State.current_activation.single_minded = true
        assert.is_false(Bot._M6S2.skill_ok(me, "Spell Recall", {}))
        assert.is_nil(index_of(words(menu(me)), "skill:Spell Recall"))
    end)

    it("#4 Single Minded locked to MOVE: no Fang (an attack); locked to ATTACK: Fang still used", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("weak", "player1", { 1.6, 1, 0 }, MAULER, 2)
        equip(me, "Fang of the Damned")
        activate(me)
        local act = State.current_activation
        act.single_minded = true
        act.sm_choice = "move"
        assert.is_false(has_prefix(words(menu(me)), "relic:"))
        act.sm_choice = "attack"
        assert.are.equal("relic:fang_melee", words(menu(me))[1])
        act.sm_choice = nil
        assert.are.equal("relic:fang_melee", words(menu(me))[1], "not yet locked: allowed")
    end)

    it("#4 Single Minded locked to either kind: no Spelleater / Everkeep (neither a move nor an attack)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER, 5)
        card_unit("e", "player1", { 20, 1, 20 }, MAULER)
        equip(me, "Spelleater Mask")
        State.players.player2.hand = { DEAD_SPELL }
        activate(me)
        local act = State.current_activation
        act.single_minded = true
        act.sm_choice = nil
        assert.are.equal("relic:spelleater", words(menu(me))[1], "not yet locked: allowed")
        act.sm_choice = "attack"
        assert.is_false(has_prefix(words(menu(me)), "relic:"))
        act.sm_choice = "move"
        assert.is_false(has_prefix(words(menu(me)), "relic:"))
    end)

    it("#4 Everkeep under a Single Minded lock: not opened; unlocked: swapped as usual", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, XBOW)
        card_unit("e", "player1", { 20, 1, 20 }, MAULER)
        equip(me, "Everkeep Reliquary")
        State.relic_display = { "Veilpiercer" }
        activate(me)
        local act = State.current_activation
        act.single_minded = true
        assert.are.equal("relic:everkeep", words(menu(me))[1], "not yet locked: allowed")
        act.sm_choice = "attack"
        assert.is_false(has_prefix(words(menu(me)), "relic:"))
    end)

    it("#5 Reforge's item picker is answered ONCE per plan: a re-opened picker gets the cancel", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, "Auric Evenhand")
        card_unit("ally", "player2", { 2.5, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
        State.players.player2.discard = { "Scout's Boots" }
        activate(me)
        Bot._M6S2.arm("reforge", "k", { item = "Scout's Boots", target_id = "ally" })
        local picker = {
            type = "action_select_skill_reforge_item",
            player_key = "player2",
            context = { unit_id = me, skill_name = "Reforge", valid_items = { { name = "Scout's Boots" } } },
        }
        local first = Bot.decision_answers(picker)[1]
        assert.are.same({ choice = "Scout's Boots" }, first.value)
        first.before()
        -- The target picker cancelled (the engine re-opens the ITEM picker):
        assert.are.same({ choice = "cancel" }, Bot.choose(picker))
    end)

    it("#5 the loop shape, driven: a refused target ends at the menu, not in an item <-> target loop", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, "Auric Evenhand")
        card_unit("ally", "player2", { 2.5, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
        State.players.player2.discard = { "Scout's Boots" }
        activate(me)
        Phases._prompt_action()
        local d = State.pending_decision
        local pick = nil
        for i, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.skill_name == "Reforge" then
                pick = i
            end
        end
        Bot._act({ decision = d, pk = "player2" }, Bot.decision_answers(d)[pick])
        assert.are.equal("action_select_skill_reforge_item", State.pending_decision.type)
        Bot._m6_plan.target_id = "nobody" -- the planned ally is no longer painted
        local seen = {}
        for _ = 1, 30 do
            local t = State.pending_decision and State.pending_decision.type
            if t == "action_choose_action" then
                break
            end
            seen[#seen + 1] = t
            Bot.tick()
        end
        assert.are.equal("action_choose_action", State.pending_decision.type)
        assert.is_true(#seen <= 6, "bounded: " .. table.concat(seen, ","))
        assert.is_false(Bot._M6S2.has("ally", "Scout's Boots"))
    end)

    it("#8 the role reads EFFECTIVE range: a melee unit with Tempest Scepter is a ranged unit", function()
        local m = card_unit("melee", "player2", { 0, 1, 0 }, MAULER)
        assert.are.equal("melee", Bot._M6S2.role(m))
        equip(m, "Tempest Scepter")
        assert.are.equal("ranged", Bot._M6S2.role(m))
    end)
end)

-- =========================================================================
-- M6 final fix round (verifier #5): every M6 counter counts an answer the
-- engine ACCEPTED. Each example answers a REAL prompt with the bot's own
-- answer, after the table changed under it so the engine refuses it; the
-- matching positive examples above count 1.
describe("S93 M6 counters -- a REFUSED answer is not counted", function()
    ---The bot's first answer to `d`, then `perturb()`, then delivery.
    local function stale(d, perturb)
        local ans = Bot.decision_answers(d)[1]
        assert.is_string(ans and ans.count_tag, "fixture: the bot answers with a counted answer")
        perturb()
        assert.is_true(Bot._act({ decision = d, pk = d.player_key }, ans), "delivered without a fault")
        return ans
    end

    it("Fang: the target left reach (Actions.use_fang refuses, nothing spent)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("weak", "player1", { 1.6, 1, 0 }, MAULER, 2)
        equip(me, "Fang of the Damned")
        activate(me)
        Phases._prompt_relic_attack_target(me, "Fang of the Damned", "melee")
        local d = State.pending_decision
        assert.are.equal("action_use_fang", d.type)
        stale(d, function()
            State.units.weak.position = { 20, 1, 20 }
            Engagement.update()
        end)
        assert.is_false(State.current_activation.fang_used == true, "refused")
        assert.is_not_nil(State.units.weak)
        assert.is_nil(Bot._answer_counts["m6_relic:Fang of the Damned"])
    end)

    it("Spelleater: the spell left the hand (Actions.use_spelleater refuses)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER, 5)
        card_unit("e", "player1", { 20, 1, 20 }, MAULER)
        equip(me, "Spelleater Mask")
        State.players.player2.hand = { DEAD_SPELL }
        activate(me)
        Phases._prompt_relic_spell_pick(me, "Spelleater Mask")
        local d = State.pending_decision
        assert.are.equal("action_use_spelleater", d.type)
        stale(d, function()
            State.players.player2.hand = {}
        end)
        assert.is_false(State.current_activation.spelleater_used == true, "refused")
        assert.are.equal(5, State.units[me].health)
        assert.is_nil(Bot._answer_counts["m6_relic:Spelleater Mask"])
    end)

    it("Everkeep: the relic left the display (the prompt re-raises)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, XBOW)
        card_unit("e", "player1", { 20, 1, 20 }, MAULER)
        equip(me, "Everkeep Reliquary")
        State.relic_display = { "Martyr's Vexillum", "Veilpiercer" }
        activate(me)
        Phases._prompt_relic_swap(me, "Everkeep Reliquary")
        local d = State.pending_decision
        assert.are.equal("everkeep_reliquary", d.type)
        local ans = stale(d, function()
            State.relic_display = { "Martyr's Vexillum" }
        end)
        assert.are.same({ relic_name = "Veilpiercer" }, ans.value)
        assert.are.equal("everkeep_reliquary", State.pending_decision.type, "re-raised")
        assert.is_true(Bot._M6S2.has(me, "Everkeep Reliquary"), "nothing swapped")
        assert.is_nil(Bot._answer_counts["m6_relic:Everkeep Reliquary"])
    end)

    it("Necromancy (the AP readers: Spell Recall, Reforge too): no AP left, nothing raised", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, "Countess Morrida Umberland")
        card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
        State.players.player2.discard = { "Stitched Corpse", KINSHIP }
        activate(me)
        Phases._prompt_action()
        local d = State.pending_decision
        local pick = nil
        for i, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.skill_name == "Necromancy" then
                pick = i
            end
        end
        Bot._act({ decision = d, pk = "player2" }, Bot.decision_answers(d)[pick])
        local dn = State.pending_decision
        assert.are.equal("action_select_skill_necromancy", dn.type)
        local act = State.current_activation
        stale(dn, function()
            act.ap = 0
        end)
        assert.are.equal(0, act.ap)
        for _, u in pairs(State.units) do
            assert.is_false(u.card_name == KINSHIP, "nothing raised")
        end
        assert.is_nil(Bot._answer_counts.m6_necromancy)
    end)

    it("relic claim: the relic left the display (claim_relic refuses, the husk stays)", function()
        card_unit("shooter", "player2", { 0, 1, 0 }, XBOW)
        Engagement.update()
        State.relic_display = { "Spelleater Mask", "Veilpiercer" }
        State.relic_deck = { "Ring of Time" }
        local h = Endgame.spawn_husk({ 1.2, 1, 0 }, "x")
        assert.are.equal(1, #Endgame._find_valid_claims("player2"), "fixture: one claim")
        Endgame._claiming_round("player2", "player1", false, false, function() end)
        local d = State.pending_decision
        assert.are.equal("relic_claim", d.type)
        local ans = stale(d, function()
            State.relic_display = { "Spelleater Mask" }
        end)
        assert.are.equal("m6_claim_other", ans.count_tag)
        assert.are.equal("Veilpiercer", ans.value.source.relic_name)
        assert.is_not_nil(State.husks[h], "the husk stays")
        assert.are.equal("relic_claim", State.pending_decision.type, "re-raised")
        assert.is_nil(Bot._answer_counts.m6_claim_other)
    end)

    it("relic claim positive control: the same claim, unperturbed, counts once and takes the husk", function()
        card_unit("shooter", "player2", { 0, 1, 0 }, XBOW)
        Engagement.update()
        State.relic_display = { "Spelleater Mask", "Veilpiercer" }
        State.relic_deck = { "Ring of Time" }
        local h = Endgame.spawn_husk({ 1.2, 1, 0 }, "x")
        Endgame._claiming_round("player2", "player1", false, false, function() end)
        stale(State.pending_decision, function() end)
        assert.is_nil(State.husks[h], "claimed")
        assert.is_true(Bot._M6S2.has("shooter", "Veilpiercer"))
        assert.are.equal(1, Bot._answer_counts.m6_claim_other)
    end)
end)
