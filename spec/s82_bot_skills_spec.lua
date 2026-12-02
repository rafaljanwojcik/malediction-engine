-- S82 (Stage 3 milestone 2): the bot uses AP skills on its own activation.
--
-- Delegated rulings, as built (owner brief S82; recorded here by id):
--   BOT2-e  Door: `{ action = "skill", skill_name = <display name> }` from the
--           unit's available skills (context.available_skills, else
--           APSkills.get_available_skills), gated by APSkills.can_use_skill;
--           targets only from the picker's own list
--           (Phases._get_valid_skill_targets; for a slot-walk skill the walk's
--           unit rule, APSkills.is_valid_target).
--           INCLUDED (Bot.SKILL_KINDS): attack -- Smite, Wild Strike, Onslaught,
--           Sweep, Bombardment, Overwhelm, Focused Blast, Feign Opening, Fervor,
--           Spirit Master; heal -- Heal; utility -- Curse, Pray, Spell Focus,
--           Soul Tithe; point (S92 Stage 3a) -- Teleport, Overrun, Relocate.
--           EXCLUDED (absent from the table): Spell Recall, Reforge,
--           Necromancy, Call Spellbound, Swap Spellbound (card chains); and
--           Battle Cry -- the
--           brief listed it, but its effect is a granted attack-or-move that
--           drains as an action_granted_choose prompt, which Bot.GENERIC
--           declines, so the AP would be wasted.
--           POLICY: per target (kill first, then lowest HP -- BOT-g), the
--           attack skills aimed at it rank ABOVE the plain attack on it; a
--           charge only when no attack and no attack skill is offered; Heal only
--           with a damaged ally among its valid targets, BEFORE moves; the
--           utility skills only when no attack, attack skill or charge is
--           offered, and AFTER the moves (leftover AP: they never cost an
--           approach), before End. Never under Single Minded (the engine refuses
--           skills) or the Frenzied compulsion; an attack skill not when the
--           activation `cannot_attack`; Fervor only while echo - echo_min keeps
--           the echo reserve. Same per-activation tried set as spells: a skill
--           chosen once is not offered again that activation.
--           action_select_skill_target: only from context.valid_targets, filled
--           min..max honouring `distinct` (Sweep: 2 distinct; Onslaught: up to
--           3 with repeats -- focus the best target, the rest to the next once
--           the best is a likely kill; Spirit Master: a proxy + the enemy it can
--           reach, APSkills.spirit_master_second_targets). `{ target_id }` on a
--           single pick, `{ targets }` on a multi pick (Phases._skill_answer_
--           refusal's shapes). The slot walks (Fervor, Soul Tithe) are answered
--           by the BOT2-c spell-slot answers; Soul Tithe's ally is a COST slot
--           (the healthiest, never at 1 HP) and its amount leaves that ally
--           alive; Fervor's amount keeps the echo reserve.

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

local RAIDER = "Boneclaw Raider" -- no AP skills
local MAULER = "Cabra Mauler" -- Wild Strike
local COMMANDER = "Warfront Commander" -- Battle Cry
local EPHER = "Epher, the Setting Sun" -- Sweep, Reach 3
local SIRO = "Siro, Hand of Law" -- Fervor 2, Soul Tithe 3
local PRIEST = "Valcarist Priest" -- Heal 2, Pray 3
local KINSHIP = "Disgraced Kinship" -- Onslaught
local DISCIPLE = "Disciple of Anush-Vah" -- Curse 3

local said
local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

---S82 F-12: sync the bot's activation identity, so a plan set next survives
---the first slot answer (a changed activation drops every plan).
local function sync()
    Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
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

---The menu's answers as short words: "skill:<name>", "attack:<id>", "move",
---"charge:<n>", "end" (tried ones included).
local function words(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        local v = a.value
        if type(v) == "table" and v.action == "skill" then
            table.insert(out, "skill:" .. v.skill_name)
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

---Spy APSkills.use_skill, still running the real one.
local function spy_use_skill()
    local calls = {}
    local real = APSkills.use_skill
    stub(APSkills, "use_skill", function(uid, name, targets, cb)
        table.insert(calls, { uid = uid, name = name, targets = targets })
        return real(uid, name, targets, cb)
    end)
    return calls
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
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    -- S106: the per-test key switches below never leak.
    Bot.TUNE_OFF = {}
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
describe("S82 BOT2-e -- attack skills rank above the plain attack on their target", function()
    it("Wild Strike (one enemy): the skill, then the plain attack; driven through the picker", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        assert.is_true(Combat.validate_melee_attack("me", "foe").valid, "fixture: in reach")
        local w = words(menu("me"))
        assert.are.equal("skill:Wild Strike", w[1])
        assert.are.equal("attack:foe", w[2])
        local calls = spy_use_skill()
        Phases._prompt_action()
        assert.are.same({ action = "skill", skill_name = "Wild Strike" }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_select_skill_target", picker.type)
        assert.are.same({ target_id = "foe" }, Bot.choose(picker))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, #calls)
        assert.are.same({ "foe" }, calls[1].targets)
    end)

    it("per target: the kill target's skill and attack come before the other target's", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("tough", "player1", { 1.6, 1, 0 }, RAIDER, 12)
        card_unit("weak", "player1", { -1.6, 1, 0 }, RAIDER, 3)
        activate("me")
        local w = words(menu("me"))
        assert.are.equal("skill:Wild Strike", w[1])
        assert.are.equal("attack:weak", w[2])
        assert.are.equal("attack:tough", w[3])
        -- The skill's planned target is the one the picker answers first.
        Bot.decision_answers(menu("me"))[1].before()
        local picker = {
            type = "action_select_skill_target",
            player_key = "player2",
            context = {
                unit_id = "me",
                skill_name = "Wild Strike",
                valid_targets = { { unit_id = "tough" }, { unit_id = "weak" } },
                max_targets = 1,
                min_targets = 1,
            },
        }
        assert.are.same({ target_id = "weak" }, Bot.choose(picker))
    end)

    it("Sweep: two DISTINCT enemies, through the real picker; with one enemy it is not offered", function()
        card_unit("me", "player2", { 0, 1, 0 }, EPHER)
        card_unit("a", "player1", { 1.8, 1, 0 }, RAIDER, 12)
        card_unit("b", "player1", { -1.8, 1, 0 }, RAIDER, 5)
        activate("me")
        assert.is_true(Combat.validate_melee_attack("me", "a").valid, "fixture: a in reach")
        assert.is_true(Combat.validate_melee_attack("me", "b").valid, "fixture: b in reach")
        local calls = spy_use_skill()
        Phases._prompt_action()
        assert.are.same({ action = "skill", skill_name = "Sweep" }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_select_skill_target", picker.type)
        assert.is_true(picker.context.distinct)
        assert.are.same({ targets = { "b", "a" } }, Bot.choose(picker))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, #calls)
        assert.are.same({ "b", "a" }, calls[1].targets)
    end)

    it("Sweep with ONE enemy in reach cannot be filled, so it is never offered", function()
        card_unit("me", "player2", { 0, 1, 0 }, EPHER)
        card_unit("a", "player1", { 1.8, 1, 0 }, RAIDER, 12)
        activate("me")
        local avail = {}
        for _, s in ipairs(APSkills.get_available_skills("me")) do
            avail[s.skill_name] = true
        end
        assert.is_true(avail.Sweep, "fixture: the engine lists it")
        assert.is_true(Combat.validate_melee_attack("me", "a").valid, "fixture: a in reach")
        local w = words(menu("me"))
        assert.is_nil(index_of(w, "skill:Sweep"))
        assert.are.equal("attack:a", w[1])
    end)

    it("the picker answers the skill's PLANNED target first, even when another ranks higher", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("tough", "player1", { 1.6, 1, 0 }, RAIDER, 12)
        card_unit("weak", "player1", { -1.6, 1, 0 }, RAIDER, 3)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Wild Strike", target_id = "tough" }
        local picker = {
            type = "action_select_skill_target",
            player_key = "player2",
            context = {
                unit_id = "me",
                skill_name = "Wild Strike",
                valid_targets = { { unit_id = "tough" }, { unit_id = "weak" } },
                max_targets = 1,
                min_targets = 1,
            },
        }
        assert.are.same({ target_id = "tough" }, Bot.choose(picker))
    end)

    it("an attack skill with no plain attack beside it: no charge is offered ahead of or beside it", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Athan, Prime Decimator")
        card_unit("foe", "player1", { 0, 1, 14 }, RAIDER)
        activate("me")
        assert.are.equal(0, #Phases._get_valid_attack_targets("me"), "fixture: out of plain range")
        -- A charge the engine would accept (stubbed: Athan's 10in charge cannot
        -- reach a target Focused Blast's 18in shot can).
        stub(Movement, "validate_charge", function()
            return { valid = true }
        end)
        stub(Movement, "charge_landing_point", function()
            return { 0, 1, 12 }
        end)
        local w = words(menu("me"))
        assert.are.equal("skill:Focused Blast", w[1])
        assert.is_nil(index_of(w, "charge"))
    end)

    it("Onslaught: up to 3 with repeats -- the best target, the rest to the next once it is a likely kill", function()
        card_unit("me", "player2", { 0, 1, 0 }, KINSHIP)
        card_unit("a", "player1", { 1.6, 1, 0 }, RAIDER, 10)
        card_unit("b", "player1", { -1.6, 1, 0 }, RAIDER, 8)
        activate("me")
        sync() -- S82 F-7: the bot's own skill (its plan) is what the picker answers
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Onslaught" }
        local d = {
            type = "action_select_skill_target",
            player_key = "player2",
            context = {
                unit_id = "me",
                skill_name = "Onslaught",
                valid_targets = { { unit_id = "a" }, { unit_id = "b" } },
                max_targets = 3,
                min_targets = 1,
                distinct = false,
            },
        }
        assert.are.same({ targets = { "b", "b", "b" } }, Bot.choose(d))
        State.units.b.health = 2 -- a likely kill on the first swing (POW 3)
        assert.are.same({ targets = { "b", "a", "a" } }, Bot.choose(d))
    end)

    it("Spirit Master: a proxy + the enemy it reaches, through the real picker", function()
        card_unit("me", "player2", { -10, 1, -10 }, "Griza, Lingering Wound")
        card_unit("spirit", "player2", { -8, 1, -10 }, "Armored Revenant")
        card_unit("foe", "player1", { -6.4, 1, -10 }, RAIDER)
        activate("me")
        assert.is_true(APSkills.spirit_proxy_ok("me", "spirit"), "fixture: a Spirit proxy in 6in")
        assert.is_true(Combat.validate_melee_attack("spirit", "foe").valid, "fixture: the proxy reaches")
        local calls = spy_use_skill()
        Phases._prompt_action()
        assert.are.same({ action = "skill", skill_name = "Spirit Master" }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_select_skill_target", picker.type)
        assert.are.same({ targets = { "spirit", "foe" } }, Bot.choose(picker))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, #calls)
        assert.are.same({ "spirit", "foe" }, calls[1].targets)
    end)
end)

-- =========================================================================
describe("S82 BOT2-e -- Heal and the utility skills", function()
    it("Heal only with a damaged ally: the most damaged, driven through the picker", function()
        card_unit("me", "player2", { -10, 1, -10 }, PRIEST)
        card_unit("hurt", "player2", { -8, 1, -10 }, RAIDER, 5)
        card_unit("graze", "player2", { -10, 1, -8 }, RAIDER, 10)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        local w = words(menu("me"))
        local heal, move = index_of(w, "skill:Heal"), index_of(w, "move")
        assert.is_not_nil(heal)
        assert.is_true(move == nil or heal < move, "Heal before the moves")
        local calls = spy_use_skill()
        Phases._prompt_action()
        assert.are.same({ action = "skill", skill_name = "Heal" }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ target_id = "hurt" }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ "hurt" }, calls[1].targets)
        assert.are.equal(7, State.units.hurt.health, "Heal level 2")
    end)

    it("no damaged ally: Heal is never offered", function()
        card_unit("me", "player2", { -10, 1, -10 }, PRIEST)
        card_unit("ok", "player2", { -8, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        assert.is_nil(index_of(words(menu("me")), "skill:Heal"))
    end)

    it("a no-target utility (Curse) comes after the moves and before End, never beside an attack", function()
        card_unit("me", "player2", { -10, 1, -10 }, DISCIPLE)
        -- S82 F-8: Curse needs an enemy within its 6in; the activation may not
        -- attack, else the Disciple's RNG 6 shot is the answer.
        card_unit("foe", "player1", { -5, 1, -10 }, RAIDER)
        State.players.player1.echo = 5
        activate("me")
        State.current_activation.cannot_attack = true
        local w = words(menu("me"))
        local curse = index_of(w, "skill:Curse")
        assert.is_not_nil(curse)
        assert.are.equal(index_of(w, "end") - 1, curse, "just before End")
        assert.is_not_nil(index_of(w, "move"), "fixture: moves exist")
        assert.is_true(index_of(w, "move") < curse)

        -- An enemy in reach: the attack is taken, the utility is not offered.
        State.units.foe.position = { -8.4, 1, -10 }
        State.current_activation.cannot_attack = nil
        Bot._tried = nil
        assert.is_true(Combat.validate_melee_attack("me", "foe").valid, "fixture: in reach")
        assert.is_nil(index_of(words(menu("me")), "skill:Curse"))
    end)

    it("the utility is used through the real door when nothing else is left", function()
        card_unit("me", "player2", { -10, 1, -10 }, DISCIPLE)
        card_unit("foe", "player1", { -5, 1, -10 }, RAIDER) -- S82 F-8: within Curse's 6in
        State.players.player1.echo = 5
        activate("me")
        State.current_activation.cannot_attack = true -- no RNG 6 shot instead
        stub(Movement, "validate_move", function()
            return { valid = false, reason = "spec: boxed in" }
        end)
        local calls = spy_use_skill()
        Phases._prompt_action()
        assert.are.same({ action = "skill", skill_name = "Curse" }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, #calls)
        assert.are.equal("Curse", calls[1].name)
        assert.are.equal(1, State.current_activation.ap)
        assert.are.equal(4, State.players.player1.echo, "one enemy in range: 1 echo drained")
        -- S82 F-10: tried means refused, not used. The Curse succeeded (AP 2 -> 1)
        -- and its cap (level 3) is open, so it is chosen again at 1 AP; with the
        -- AP spent, the menu after it ends.
        assert.are.same({ action = "skill", skill_name = "Curse" }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(3, State.players.player1.echo)
        assert.are.equal("end", Bot.choose(State.pending_decision))
    end)
end)

-- =========================================================================
describe("S82 BOT2-e -- the slot-walk skills reuse the BOT2-c spell-slot answers", function()
    it("Fervor: the enemy slot, then the largest amount, through the real walk", function()
        card_unit("me", "player2", { 0, 1, 0 }, SIRO)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.echo = 5
        activate("me")
        local w = words(menu("me"))
        assert.are.equal("skill:Fervor", w[1], "an attack skill before the plain attack")
        assert.are.equal("attack:foe", w[2])
        local calls = spy_use_skill()
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        local slot1 = State.pending_decision
        assert.are.equal("action_select_spell_target", slot1.type)
        assert.are.equal("Fervor", slot1.context.card_name)
        assert.are.same({ target_id = "foe" }, Bot.choose(slot1))
        assert.are.equal("acted", Bot.tick())
        local slot2 = State.pending_decision
        assert.are.equal("action_select_spell_slot_number", slot2.type)
        assert.are.same({ card_name = 2 }, Bot.choose(slot2))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, #calls)
        assert.are.same({ "foe", 2 }, calls[1].targets)
    end)

    it("Fervor keeps the echo reserve: the amount is capped, and with no room it is not offered", function()
        card_unit("me", "player2", { 0, 1, 0 }, SIRO)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.hand = { "Cursehost Boar" } -- a 2-echo unit card
        State.players.player2.echo = 3
        activate("me")
        -- S82 V-a (verifier): the amount answers the bot's OWN skill (its plan).
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Fervor" }
        local d = {
            type = "action_select_spell_slot_number",
            player_key = "player2",
            context = { card_name = "Fervor", options = { { value = 1 }, { value = 2 } } },
        }
        assert.are.same({ card_name = 1 }, Bot.choose(d), "3 - 2 = 1 spendable")
        State.players.player2.echo = 2
        assert.is_nil(index_of(words(menu("me")), "skill:Fervor"), "2 - 1 < 2: no room")
    end)

    it("Soul Tithe: the healthiest other ally, and an amount that leaves it alive", function()
        card_unit("me", "player2", { 0, 1, 0 }, SIRO)
        card_unit("frail", "player2", { 2, 1, 0 }, RAIDER, 3)
        card_unit("stout", "player2", { -2, 1, 0 }, RAIDER, 2)
        activate("me")
        sync() -- S82 F-7: the bot's own skill (its plan) is what the walk answers
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Soul Tithe" }
        local slot1 = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = {
                card_name = "Soul Tithe",
                valid_targets = { { unit_id = "frail" }, { unit_id = "stout" } },
                max_targets = 1,
            },
        }
        local first = Bot.decision_answers(slot1)[1]
        assert.are.same({ target_id = "frail" }, first.value, "3 HP beats 2 HP")
        first.before()
        local slot2 = {
            type = "action_select_spell_slot_number",
            player_key = "player2",
            context = { card_name = "Soul Tithe", options = { { value = 1 }, { value = 2 }, { value = 3 } } },
        }
        assert.are.same({ card_name = 2 }, Bot.choose(slot2), "3 HP: at most 2, never the kill")
        -- A 1-HP ally is never the price.
        State.units.frail.health = 1
        State.units.stout.health = 1
        assert.are.equal("cancel", Bot.choose(slot1))
    end)
end)

-- =========================================================================
describe("S82 BOT2-e -- what the bot never uses, and when it uses nothing", function()
    -- S85 (BOT3-h): Battle Cry left this list -- it is kind "grant" now
    -- (spec/s85_bot_granted_spec.lua pins when it is offered).
    it("excluded skills are absent from the table", function()
        -- S92 (Stage 3a): Teleport / Overrun / Relocate left this list -- they
        -- are kind "point" now (spec/s92_bot_position_spec.lua).
        for _, name in ipairs({
            "Spell Recall",
            "Reforge",
            "Necromancy",
            "Call Spellbound",
            "Swap Spellbound",
        }) do
            assert.is_not_nil(APSkills.DEFINITIONS[name], "fixture drift: " .. name)
            assert.is_nil(Bot.SKILL_KINDS[name], name)
        end
        for name in pairs(Bot.SKILL_KINDS) do
            assert.is_not_nil(APSkills.DEFINITIONS[name], "a kind for a skill the engine does not define: " .. name)
        end
        assert.are.equal("grant", Bot.SKILL_KINDS["Battle Cry"])
    end)

    -- S85 fix round 1 (drift MINOR-5): this fixture used to pin "Battle Cry is
    -- never offered". Battle Cry is offered now; here its ally has only a
    -- MOVE to make, so it ranks with the utilities (S82 F-9): after the
    -- commander's own moves at 2 AP, before them at its last AP.
    it("a move-only Battle Cry ranks with the utilities", function()
        card_unit("me", "player2", { -10, 1, -10 }, COMMANDER)
        card_unit("pal", "player2", { -8, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        -- S106 amendment: with key "post" the Commander's role post is where
        -- it stands (its ally is 2" away), so there is no move to rank
        -- against; the ranking is pinned with the post off.
        Bot.TUNE_OFF.player2 = { post = true }
        local w = words(menu("me"))
        local bc, mv = index_of(w, "skill:Battle Cry"), index_of(w, "move")
        assert.is_not_nil(bc, table.concat(w, ","))
        assert.is_not_nil(mv, table.concat(w, ","))
        assert.is_true(mv < bc, "2 AP: approach first: " .. table.concat(w, ","))
        State.current_activation.ap = 1
        w = words(menu("me"))
        assert.are.equal("skill:Battle Cry", w[1], "1 AP: the utility first: " .. table.concat(w, ","))
    end)

    it("the Frenzied compulsion and Single Minded: no skill is offered", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        assert.are.equal("skill:Wild Strike", words(menu("me"))[1], "fixture: offered when free")
        State.current_activation.single_minded = true
        for _, w in ipairs(words(menu("me"))) do
            assert.is_nil(w:find("^skill:"), "single minded: " .. w)
        end
        State.current_activation.single_minded = nil
        stub(Actions, "frenzied_charge_required", function()
            return true
        end)
        for _, w in ipairs(words(menu("me"))) do
            assert.is_nil(w:find("^skill:"), "frenzied: " .. w)
        end
    end)

    it("an activation that cannot attack offers no attack skill", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        State.current_activation.cannot_attack = true
        assert.is_nil(index_of(words(menu("me")), "skill:Wild Strike"))
    end)

    it("a refused skill is not chosen again: the next answer is the plain attack (no spin)", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        local uses = 0
        stub(Phases, "_action_skill", function()
            uses = uses + 1
            Phases._prompt_action() -- refused, the same menu again
        end)
        local attacked = {}
        stub(Phases, "_action_attack", function(_, tid)
            table.insert(attacked, tid)
        end)
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, uses)
        assert.are.same({ "foe" }, attacked)
    end)
end)
