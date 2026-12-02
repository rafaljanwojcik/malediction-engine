-- S82 (Stage 3 milestone 2) fix round: the review findings on the bot's
-- spells and AP skills, one example (or more) per fix id.
--
-- Delegated rulings (owner brief, S82 fixer; recorded here by id):
--   F-1  Bombardment splashes 3 on EVERY unit within 3" of the defender: an
--        enemy with a bot-owned unit within 3" (rim to rim) is never its target
--        -- in the menu or at the picker; the plain attack takes that target.
--   F-2  Duplicate only when one of the bot's own allies has its card_name in
--        the bot's OWN deck; at the prompt those allies rank first.
--   F-3  Dark Bindings (exhaust_target) skips enemies already exhausted, in the
--        menu and at the prompt; not offered when every enemy is exhausted.
--   F-4  Rewrite Destiny is excluded (its first option changes nothing).
--   F-5  A TRIED attack skill no longer suppresses the charge.
--   F-6  Endless Rage never refreshes the active unit (end_activation would
--        re-exhaust it): an exhausted OTHER ally, else it is not offered.
--   F-7  Spell-slot / skill-target answers belong to the bot's OWN cast: a
--        compelled (`mandatory`) prompt, or the current plan names the card for
--        this seat; else nothing, and the generic decline / cancel stands. A
--        harmful plan offers enemies only, even when only own units are offered.
--   F-8  Utility gates: Spell Focus only before the activation's spell and only
--        when it makes a spell castable; Curse only with an enemy within its
--        range and the opponent holding echo; Pray only with another ally
--        within its range. (The per-activation cap is the engine's own refusal,
--        APSkills.can_use_skill; the examples pin that it holds.)
--   F-9  At exactly 1 AP a utility that passes F-8 comes BEFORE the moves.
--   F-10 Tried means refused, not used: the tried key carries the AP at the
--        choice, so a skill that succeeded (AP spent) may be chosen again.
--   F-11 Guards that could not go red now can.
--   F-12 The cast / skill / cost plans are dropped when the activation changes.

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
local BOAR = "Cursehost Boar" -- basic unit, 2 echo
local MAULER = "Cabra Mauler" -- Wild Strike
local PRIEST = "Valcarist Priest" -- Heal 2, Pray 3
local DISCIPLE = "Disciple of Anush-Vah" -- Curse 3
local ARSONIST = "Sek'Takar, Scarred Arsonist" -- Bombardment
local ACCUMULATOR = "Liastrum Accumulator" -- Spell Focus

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

---The menu's answers as short words (tried ones included).
local function words(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        local v = a.value
        if type(v) == "table" and v.action == "skill" then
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

---The menu's UNTRIED answers as short words.
local function live_words(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        if not a.tried then
            local v = a.value
            if type(v) == "table" and v.action == "skill" then
                table.insert(out, "skill:" .. v.skill_name)
            elseif type(v) == "table" then
                table.insert(out, tostring(v.action))
            else
                table.insert(out, tostring(v))
            end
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

local function castable(pk, uid)
    local out = {}
    for _, s in ipairs(Bot.castable_spells(pk, uid)) do
        table.insert(out, s.card_name)
    end
    return out
end

local function target_prompt(name, ids, extra)
    local vt = {}
    for _, id in ipairs(ids) do
        table.insert(vt, { unit_id = id })
    end
    local ctx = { card_name = name, valid_targets = vt }
    for k, v in pairs(extra or {}) do
        ctx[k] = v
    end
    return { type = "action_select_spell_target", player_key = "player2", context = ctx }
end

local function skill_prompt(uid, name, ids, extra)
    local vt = {}
    for _, id in ipairs(ids) do
        table.insert(vt, { unit_id = id })
    end
    local ctx = { unit_id = uid, skill_name = name, valid_targets = vt }
    for k, v in pairs(extra or {}) do
        ctx[k] = v
    end
    return { type = "action_select_skill_target", player_key = "player2", context = ctx }
end

local function mode_prompt(name, extra)
    local ctx = { card_name = name, options = { { value = "a", label = "A" }, { value = "b", label = "B" } } }
    for k, v in pairs(extra or {}) do
        ctx[k] = v
    end
    return { type = "action_select_spell_slot_mode", player_key = "player2", context = ctx }
end

---Sync the bot's activation identity (S82 F-12) so a plan set next survives.
local function sync()
    Bot.choose(mode_prompt("(sync)"))
end

---Choose the menu's first untried answer and run its `before` (as the tick does).
local function pick(uid)
    for _, a in ipairs(Bot.decision_answers(menu(uid))) do
        if not a.tried then
            if a.before then
                a.before()
            end
            return a.value
        end
    end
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
describe("S82 F-1 -- Bombardment never splashes the bot's own units", function()
    it("S82 F-1: an enemy beside a bot-owned unit is not Bombarded; the plain attack takes it", function()
        card_unit("me", "player2", { 0, 1, 0 }, ARSONIST)
        card_unit("foe", "player1", { 7, 1, 0 }, RAIDER)
        card_unit("pal", "player2", { 8.6, 1, 0 }, RAIDER)
        activate("me")
        assert.is_true(Movement.is_within("foe", "pal", 3), "fixture: pal is in the splash")
        local w = words(menu("me"))
        assert.is_nil(index_of(w, "skill:Bombardment"))
        assert.is_not_nil(index_of(w, "attack:foe"), "the plain attack takes the target")

        -- Driven: the bot's own unit is never splashed.
        Phases._prompt_action()
        local before = State.units.pal.health
        for _ = 1, 30 do
            local r = Bot.tick()
            if r == "idle" or r == "stuck" or not State.current_activation then
                break
            end
        end
        assert.are.equal(before, State.units.pal.health, "the bot damaged its own unit")
    end)

    it("S82 F-1: with no bot unit near the target, Bombardment is offered", function()
        card_unit("me", "player2", { 0, 1, 0 }, ARSONIST)
        card_unit("foe", "player1", { 7, 1, 0 }, RAIDER)
        card_unit("pal", "player2", { -8, 1, 0 }, RAIDER)
        activate("me")
        assert.is_not_nil(index_of(words(menu("me")), "skill:Bombardment"))
    end)

    it("S82 F-1: the picker drops a splash-unsafe enemy even when it is the better target", function()
        card_unit("me", "player2", { 0, 1, 0 }, ARSONIST)
        card_unit("weak", "player1", { 7, 1, 0 }, RAIDER, 2)
        card_unit("pal", "player2", { 8.6, 1, 0 }, RAIDER)
        card_unit("safe", "player1", { 0, 1, 7 }, RAIDER)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Bombardment", target_id = "safe" }
        local answers = Bot.decision_answers(skill_prompt("me", "Bombardment", { "weak", "safe" }))
        assert.are.same({ target_id = "safe" }, answers[1].value)
        for _, a in ipairs(answers) do
            assert.are_not.same({ target_id = "weak" }, a.value, "the splash-unsafe enemy is never answered")
        end
    end)
end)

-- =========================================================================
describe("S82 F-2 -- Duplicate needs a copy in the bot's own deck", function()
    it("S82 F-2: no ally's card in the bot's deck: not offered; a copy present: offered", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 15 }, RAIDER)
        State.players.player2.hand = { "Duplicate" }
        State.players.player2.deck = { BOAR }
        activate("me")
        assert.is_nil(index_of(castable("player2", "me"), "Duplicate"))
        State.players.player2.deck = { BOAR, RAIDER }
        assert.is_not_nil(index_of(castable("player2", "me"), "Duplicate"))
    end)

    it("S82 F-2: at the prompt the ally with a deck copy ranks first", function()
        -- S109 (amended): the plan_gaps value checks (a Duplicate copy worth its
        -- echo, a Somber heal that changes this round's fight) are off: this
        -- board pins the older plan's rule.
        Bot.TUNE_OFF.player2 = { plan_gaps = true }
        finally(function()
            Bot.TUNE_OFF = {}
        end)
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER, 2)
        card_unit("boar", "player2", { -8, 1, -10 }, BOAR)
        card_unit("foe", "player1", { 15, 1, 15 }, RAIDER)
        State.players.player2.hand = { "Duplicate" }
        State.players.player2.deck = { BOAR }
        activate("me")
        sync()
        Bot._cast_plan = { pk = "player2", card_name = "Duplicate", harmful = false }
        assert.are.same({ target_id = "boar" }, Bot.choose(target_prompt("Duplicate", { "me", "boar" })))
    end)
end)

-- =========================================================================
describe("S82 F-3 -- Dark Bindings skips enemies already exhausted", function()
    it("S82 F-3: every enemy exhausted: not offered; a fresh one: offered", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("spent", "player1", { 10, 1, 10 }, BOAR, 2)
        State.units.spent.exhausted = true
        State.players.player2.hand = { "Dark Bindings" }
        activate("me")
        assert.is_nil(index_of(castable("player2", "me"), "Dark Bindings"))
        card_unit("fresh", "player1", { 12, 1, 10 }, BOAR)
        assert.is_not_nil(index_of(castable("player2", "me"), "Dark Bindings"))
    end)

    it("S82 F-3: the prompt answers the fresh enemy, never the spent (lower-HP) one", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("spent", "player1", { 10, 1, 10 }, BOAR, 2)
        card_unit("fresh", "player1", { 12, 1, 10 }, BOAR)
        State.units.spent.exhausted = true
        State.players.player2.hand = { "Dark Bindings" }
        activate("me")
        sync()
        Bot._cast_plan = { pk = "player2", card_name = "Dark Bindings", harmful = false }
        local answers = Bot.decision_answers(target_prompt("Dark Bindings", { "spent", "fresh" }))
        assert.are.same({ target_id = "fresh" }, answers[1].value)
        for _, a in ipairs(answers) do
            assert.are_not.same({ target_id = "spent" }, a.value)
        end
    end)

    it("S82 F-3: driven through the real door, the fresh enemy is the one exhausted", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("spent", "player1", { 10, 1, 10 }, BOAR, 2)
        card_unit("fresh", "player1", { 12, 1, 10 }, BOAR)
        State.units.spent.exhausted = true
        State.players.player2.hand = { "Dark Bindings" }
        activate("me")
        Phases._prompt_action()
        for _ = 1, 20 do
            local w = Bot.tick()
            if w == "idle" or w == "stuck" or State.current_activation.spell_played then
                break
            end
        end
        assert.is_true(State.units.fresh.exhausted == true)
    end)
end)

-- =========================================================================
describe("S82 F-4 -- Rewrite Destiny is excluded", function()
    it("S82 F-4: the exclusion names its reason", function()
        assert.are.equal(
            "value the bot cannot judge (its first option changes nothing)",
            Bot.spell_exclusion("Rewrite Destiny")
        )
    end)
end)

-- =========================================================================
describe("S82 F-5 -- a tried attack skill does not block the charge", function()
    it("S82 F-5: Focused Blast chosen then refused at full AP: the charge is offered", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Athan, Prime Decimator")
        card_unit("foe", "player1", { 0, 1, 14 }, RAIDER)
        activate("me")
        -- S106 amendment: a shooter's non-kill charge is a role refusal now
        -- (key "role_charge"); this pins the tried-skill gate, so it is off.
        Bot.TUNE_OFF.player2 = { role_charge = true }
        stub(Movement, "validate_charge", function()
            return { valid = true }
        end)
        stub(Movement, "charge_landing_point", function()
            return { 0, 1, 12 }
        end)
        -- S89 fixture amendment: the landing point above is a stub (not a
        -- point the real charge door would accept from here), and since S89
        -- the bot also asks that door (Phases._charge_landing) before it
        -- offers a charge -- so the door is stubbed to agree with the stub.
        stub(Phases, "_charge_landing", function()
            return { valid = true }
        end)
        local w = words(menu("me"))
        assert.is_not_nil(index_of(w, "skill:Focused Blast"), "fixture: the skill is offered")
        assert.is_nil(index_of(w, "charge"), "untried: the skill stands in for the charge")
        pick("me") -- chosen, then refused (no AP spent)
        assert.is_not_nil(index_of(live_words(menu("me")), "charge"))
    end)
end)

-- =========================================================================
describe("S82 F-6 -- Endless Rage never refreshes the active unit", function()
    it("S82 F-6: only the active unit is exhausted: not offered; an exhausted other ally: offered", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { -16, 1, -16 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 15 }, RAIDER)
        State.players.player2.hand = { "Endless Rage" }
        activate("me")
        assert.is_true(State.units.me.exhausted == true, "fixture: the active unit is exhausted")
        assert.is_nil(index_of(castable("player2", "me"), "Endless Rage"))
        State.units.pal.exhausted = true
        assert.is_not_nil(index_of(castable("player2", "me"), "Endless Rage"))
    end)

    it("S82 F-6: the prompt answers the other ally, never the active unit", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER, 2)
        card_unit("pal", "player2", { -16, 1, -16 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 15 }, RAIDER)
        State.units.pal.exhausted = true
        activate("me")
        sync()
        Bot._cast_plan = { pk = "player2", card_name = "Endless Rage", harmful = false }
        local answers = Bot.decision_answers(target_prompt("Endless Rage", { "me", "pal" }))
        assert.are.same({ target_id = "pal" }, answers[1].value)
        for _, a in ipairs(answers) do
            assert.are_not.same({ target_id = "me" }, a.value)
        end
    end)

    it("S82 F-6: driven, the exhausted other ally is refreshed", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { -16, 1, -16 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 15 }, RAIDER)
        State.units.pal.exhausted = true
        State.players.player2.hand = { "Endless Rage" }
        activate("me")
        Phases._prompt_action()
        for _ = 1, 20 do
            local w = Bot.tick()
            if w == "idle" or w == "stuck" or State.current_activation.spell_played then
                break
            end
        end
        assert.is_false(State.units.pal.exhausted == true, "the exhausted OTHER ally was refreshed")
    end)
end)

-- =========================================================================
describe("S82 F-7 -- slot answers belong to the bot's own cast", function()
    it("S82 F-7: no plan, not mandatory: a mode slot gets the decline first", function()
        local answers = Bot.decision_answers(mode_prompt("Chaotic Impulse"))
        assert.are.equal("decline", answers[1].value)
    end)

    it("S82 F-7: mandatory: the first offered option", function()
        assert.are.same({ card_name = "a" }, Bot.choose(mode_prompt("Chaotic Impulse", { mandatory = true })))
    end)

    it("S82 F-7: the bot's own plan names the card: the first offered option", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        activate("me")
        sync()
        Bot._cast_plan = { pk = "player2", card_name = "Hunter's Sense", harmful = false }
        assert.are.same({ card_name = "a" }, Bot.choose(mode_prompt("Hunter's Sense")))
        assert.are.equal("decline", Bot.choose(mode_prompt("Chaotic Impulse")), "another card: declined")
    end)

    it("S82 F-7 / F-11: the OTHER seat's plan never steers this seat (bot vs bot)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        sync()
        Bot._cast_plan = { pk = "player1", card_name = "Hunter's Sense", harmful = true }
        assert.are.equal("decline", Bot.choose(mode_prompt("Hunter's Sense")))
        assert.are.equal("cancel", Bot.choose(target_prompt("Hunter's Sense", { "me", "foe" })))
        assert.are.equal("cancel", Bot.choose(target_prompt("Hunter's Sense", { "foe" })))
    end)

    it("S82 F-7: the OTHER seat's skill plan never steers this seat's picker", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player1", unit_id = "me", skill_name = "Wild Strike", target_id = "foe" }
        assert.are.equal("cancel", Bot.choose(skill_prompt("me", "Wild Strike", { "foe" })))
        assert.are.equal("decline", Bot.choose(mode_prompt("Wild Strike")))
    end)

    it("S82 F-7: a skill plan for ANOTHER skill does not vouch for this prompt", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Wild Strike", target_id = "foe" }
        assert.are.equal("cancel", Bot.choose(skill_prompt("me", "Sweep", { "foe" })))
        assert.are.equal("decline", Bot.choose(mode_prompt("Fervor")))
    end)

    it("S82 F-7: an unplanned own-unit slot (an excluded spell's walk) is cancelled", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER, 2)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        assert.are.equal("cancel", Bot.choose(target_prompt("Corpse Explosion", { "me" })))
    end)

    it("S82 F-7: a harmful plan offered only the bot's own units cancels", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER, 2)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        sync()
        Bot._cast_plan = { pk = "player2", card_name = "Unmake", harmful = true }
        assert.are.equal("cancel", Bot.choose(target_prompt("Unmake", { "me" })))
        assert.are.same({ target_id = "foe" }, Bot.choose(target_prompt("Unmake", { "me", "foe" })))
    end)

    it("S82 F-7: a compelled unit slot is answered without a plan", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER, 2)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        assert.are.same({ target_id = "foe" }, Bot.choose(target_prompt("X", { "foe" }, { mandatory = true })))
    end)

    it("S82 F-7: an unplanned skill target prompt gets the cancel", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        assert.are.equal("cancel", Bot.choose(skill_prompt("me", "Wild Strike", { "foe" })))
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Wild Strike", target_id = "foe" }
        assert.are.same({ target_id = "foe" }, Bot.choose(skill_prompt("me", "Wild Strike", { "foe" })))
    end)

    it("S82 F-11: no blind first-target fallback after the skill picker's cancel", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        local answers = Bot.decision_answers(skill_prompt("me", "Wild Strike", { "me", "foe" }))
        for _, a in ipairs(answers) do
            assert.is_true(type(a.value) ~= "table", "a target answer behind the cancel: " .. tostring(a.label))
        end
    end)

    it("S82 F-7: an attack-skill plan offered only own units answers nothing", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("pal", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Wild Strike" }
        assert.are.equal("cancel", Bot.choose(skill_prompt("me", "Wild Strike", { "pal" })))
    end)
end)

-- =========================================================================
describe("S82 F-8 -- utility gates", function()
    local function boxed()
        stub(Movement, "validate_move", function()
            return { valid = false, reason = "spec: boxed in" }
        end)
    end

    it("S82 F-8: Spell Focus is not offered once the activation's spell is played", function()
        card_unit("me", "player2", { -10, 1, -10 }, ACCUMULATOR)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        State.players.player2.echo = 1
        activate("me")
        boxed()
        assert.is_not_nil(index_of(words(menu("me")), "skill:Spell Focus"), "fixture: it unlocks Dark Bindings")
        State.current_activation.spell_played = true
        assert.is_nil(index_of(words(menu("me")), "skill:Spell Focus"))
    end)

    it("S82 F-8: Spell Focus only when it makes a spell in hand castable", function()
        card_unit("me", "player2", { -10, 1, -10 }, ACCUMULATOR)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        State.players.player2.echo = 5
        activate("me")
        boxed()
        local w = words(menu("me"))
        assert.is_nil(index_of(w, "skill:Spell Focus"), "already castable without it")
        State.players.player2.echo = 0
        assert.is_nil(index_of(words(menu("me")), "skill:Spell Focus"), "still not castable with it")
        State.players.player2.hand = {}
        State.players.player2.echo = 1
        assert.is_nil(index_of(words(menu("me")), "skill:Spell Focus"), "no spell at all")
    end)

    it("S82 F-8: Curse needs an enemy within its range", function()
        card_unit("me", "player2", { -10, 1, -10 }, DISCIPLE)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player1.echo = 5
        activate("me")
        boxed()
        assert.is_nil(index_of(words(menu("me")), "skill:Curse"))
        -- Within 6"; the activation may not attack (else the Disciple's own
        -- RNG 6 shot would take the turn instead of the utility).
        State.units.foe.position = { -5, 1, -10 }
        State.current_activation.cannot_attack = true
        assert.is_true(Movement.is_within("me", "foe", 6), "fixture: within 6in")
        assert.is_not_nil(index_of(words(menu("me")), "skill:Curse"))
        State.players.player1.echo = 0
        assert.is_nil(index_of(words(menu("me")), "skill:Curse"), "nothing to drain")
        State.players.player1.echo = 5
        State.current_activation.skill_usage["Curse"] = { uses = 3 }
        assert.is_nil(index_of(words(menu("me")), "skill:Curse"), "the level-3 cap is spent")
        State.current_activation.skill_usage["Curse"] = { uses = 2 }
        assert.is_not_nil(index_of(words(menu("me")), "skill:Curse"), "one use left")
    end)

    it("S82 F-8: Pray needs another ally within its range", function()
        card_unit("me", "player2", { -10, 1, -10 }, PRIEST)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        boxed()
        assert.is_nil(index_of(words(menu("me")), "skill:Pray"))
        card_unit("far", "player2", { 10, 1, -10 }, RAIDER)
        assert.is_nil(index_of(words(menu("me")), "skill:Pray"), "an ally out of range")
        card_unit("near", "player2", { -7, 1, -10 }, RAIDER)
        assert.is_not_nil(index_of(words(menu("me")), "skill:Pray"))
        State.current_activation.skill_usage["Pray"] = { uses = 3 }
        assert.is_nil(index_of(words(menu("me")), "skill:Pray"), "the level-3 cap is spent")
    end)

    it("S82 F-8: an ENEMY within range does not count for Pray", function()
        card_unit("me", "player2", { -10, 1, -10 }, PRIEST)
        card_unit("foe", "player1", { -7, 1, -10 }, RAIDER)
        activate("me")
        boxed()
        State.current_activation.cannot_attack = true
        assert.is_true(Movement.is_within("me", "foe", 6), "fixture: the enemy is within 6in")
        assert.is_nil(index_of(words(menu("me")), "skill:Pray"))
    end)
end)

-- =========================================================================
describe("S82 F-9 -- utility placement against the moves", function()
    it("S82 F-9: at 1 AP a passing utility comes before the moves; at 2 AP after", function()
        card_unit("me", "player2", { -10, 1, -10 }, PRIEST)
        card_unit("near", "player2", { -7, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        -- S106 amendment: with key "post" this Priest's role post is where it
        -- stands (its one ally is within 6"), so it has no move to place the
        -- utility against; the placement rule is pinned with the post off.
        Bot.TUNE_OFF.player2 = { post = true }
        local w = words(menu("me"))
        assert.is_not_nil(index_of(w, "move"), "fixture: moves exist")
        assert.is_true(index_of(w, "move") < index_of(w, "skill:Pray"), "2 AP: move first")
        State.current_activation.ap = 1
        w = words(menu("me"))
        assert.is_not_nil(index_of(w, "move"), "fixture: moves exist at 1 AP")
        assert.is_true(index_of(w, "skill:Pray") < index_of(w, "move"), "1 AP: the utility first")
    end)
end)

-- =========================================================================
describe("S82 F-10 -- tried means refused, not used", function()
    it("S82 F-10: a skill chosen at 2 AP is tried at 2 AP, offered again once AP was spent", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        assert.are.same({ action = "skill", skill_name = "Wild Strike" }, pick("me"))
        assert.are_not.same({ action = "skill", skill_name = "Wild Strike" }, Bot.choose(menu("me")), "same AP: tried")
        State.current_activation.ap = 1 -- the skill succeeded
        assert.are.same({ action = "skill", skill_name = "Wild Strike" }, Bot.choose(menu("me")))
    end)

    it("S82 F-10: a skill that succeeds without spending AP is not chosen again (no loop)", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        local uses = 0
        stub(Phases, "_action_skill", function()
            uses = uses + 1
            Phases._prompt_action() -- "succeeded", AP untouched
        end)
        local attacked = 0
        stub(Phases, "_action_attack", function()
            attacked = attacked + 1
            State.current_activation.ap = 0
            Phases._prompt_action()
        end)
        Phases._prompt_action()
        for _ = 1, 10 do
            local w = Bot.tick()
            if w == "idle" or w == "stuck" or not State.current_activation then
                break
            end
        end
        assert.are.equal(1, uses)
        assert.are.equal(1, attacked)
    end)

    it("S82 F-10: a second Heal on a different ally after the first succeeded", function()
        card_unit("me", "player2", { -10, 1, -10 }, PRIEST)
        card_unit("hurt", "player2", { -8, 1, -10 }, RAIDER, 5)
        card_unit("graze", "player2", { -10, 1, -8 }, RAIDER, 9)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        Phases._prompt_action()
        local healed = {}
        local real = APSkills.use_skill
        stub(APSkills, "use_skill", function(uid, name, targets, cb)
            if name == "Heal" then
                table.insert(healed, targets[1])
            end
            return real(uid, name, targets, cb)
        end)
        for _ = 1, 10 do
            local w = Bot.tick()
            if w == "idle" or w == "stuck" or not State.current_activation or #healed >= 2 then
                break
            end
        end
        assert.are.same({ "hurt", "graze" }, healed)
    end)
end)

-- =========================================================================
describe("S82 F-11 -- guards that can go red", function()
    it("S82 F-11: an available charge keeps the utilities off the menu", function()
        card_unit("me", "player2", { -10, 1, -10 }, PRIEST)
        card_unit("near", "player2", { -7, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        stub(Movement, "validate_charge", function()
            return { valid = true }
        end)
        stub(Movement, "charge_landing_point", function()
            return { 10, 1, 10 }
        end)
        -- S89 fixture amendment: the landing point above is a stub (not a
        -- point the real charge door would accept from here), and since S89
        -- the bot also asks that door (Phases._charge_landing) before it
        -- offers a charge -- so the door is stubbed to agree with the stub.
        stub(Phases, "_charge_landing", function()
            return { valid = true }
        end)
        -- S106 amendment: a Priest's non-kill charge is a role refusal now
        -- (key "role_charge"); this pins the utilities' gate, so it is off.
        Bot.TUNE_OFF.player2 = { role_charge = true }
        local w = words(menu("me"))
        assert.is_not_nil(index_of(w, "charge"), "fixture: a charge is offered")
        assert.is_nil(index_of(w, "skill:Pray"))
    end)

    it("S82 F-11: Consume Carcass is not offered while none of the bot's units is hurt", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player1.discard = { BOAR }
        State.players.player2.hand = { "Consume Carcass" }
        activate("me")
        assert.is_nil(index_of(castable("player2", "me"), "Consume Carcass"))
        State.units.me.health = 5
        assert.is_not_nil(index_of(castable("player2", "me"), "Consume Carcass"), "fixture: castable once hurt")
    end)
end)

-- =========================================================================
describe("S82 F-12 -- the plans do not outlive the activation", function()
    it("S82 F-12: a plan from an earlier activation does not answer a later slot", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("two", "player2", { -14, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        assert.are.equal("decline", Bot.choose(mode_prompt("Hunter's Sense")), "sync the activation")
        sync()
        Bot._cast_plan = { pk = "player2", card_name = "Hunter's Sense", harmful = false }
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Wild Strike" }
        Bot._cost_pick = { name = "Soul Tithe", unit_id = "me", health = 12 }
        assert.are.same({ card_name = "a" }, Bot.choose(mode_prompt("Hunter's Sense")), "same activation")
        Actions.end_activation()
        activate("two")
        assert.are.equal("decline", Bot.choose(mode_prompt("Hunter's Sense")))
        assert.is_nil(Bot._cast_plan)
        assert.is_nil(Bot._skill_plan)
        assert.is_nil(Bot._cost_pick)
    end)
end)
