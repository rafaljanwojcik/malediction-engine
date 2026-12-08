-- S82 (Stage 3 milestone 2) INDEPENDENT VERIFIER: the cover gaps the
-- verifier's wrong-value mutations found in the bot's spells / skills / slot
-- answers, and the two residuals it fixed:
--   V-a  the amount prompt (action_select_spell_slot_number) is behind the
--        F-7 ownership gate like the other slot answers: answered only when
--        compelled (`mandatory`) or when this seat's plan names the card or
--        skill (Fervor / Soul Tithe keep working through their skill plan).
--   V-b  the Spell Focus utility check prices the hand PURELY: it never writes
--        act.spell_focus_active (it used to set it while pricing and put it
--        back), and a throw while pricing leaves the activation untouched.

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

local SIRO = "Siro, Hand of Law" -- Fervor 2, Soul Tithe 3

local function amount_prompt(name, pk, extra)
    local ctx = { card_name = name, options = { { value = 1 }, { value = 2 }, { value = 3 } } }
    for k, v in pairs(extra or {}) do
        ctx[k] = v
    end
    return { type = "action_select_spell_slot_number", player_key = pk or "player2", context = ctx }
end

-- =========================================================================
describe("S82 V-a -- the amount prompt is behind the F-7 ownership gate", function()
    it("V-a: no plan, not mandatory: the amount prompt is declined", function()
        card_unit("me", "player2", { -10, 1, -10 }, SIRO)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        assert.are.equal("decline", Bot.choose(amount_prompt("Fervor")))
        assert.are.equal("decline", Bot.choose(amount_prompt("Some Spell")))
    end)

    it("V-a: the OTHER seat's skill / cast plan never answers this seat's amount", function()
        card_unit("me", "player2", { -10, 1, -10 }, SIRO)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player1", unit_id = "me", skill_name = "Fervor" }
        Bot._cast_plan = { pk = "player1", card_name = "Some Spell", harmful = false }
        assert.are.equal("decline", Bot.choose(amount_prompt("Fervor")))
        assert.are.equal("decline", Bot.choose(amount_prompt("Some Spell")))
    end)

    it("V-a: a plan for ANOTHER skill does not vouch for this amount", function()
        card_unit("me", "player2", { -10, 1, -10 }, SIRO)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Wild Strike" }
        assert.are.equal("decline", Bot.choose(amount_prompt("Fervor")))
    end)

    it("V-a: this seat's plan naming the skill / card answers the largest amount", function()
        card_unit("me", "player2", { -10, 1, -10 }, SIRO)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.echo = 10
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Fervor" }
        assert.are.same({ card_name = 3 }, Bot.choose(amount_prompt("Fervor")))
        Bot._skill_plan = nil
        Bot._cast_plan = { pk = "player2", card_name = "Some Spell", harmful = false }
        assert.are.same({ card_name = 3 }, Bot.choose(amount_prompt("Some Spell")))
    end)

    it("V-a: a compelled amount is answered without a plan", function()
        card_unit("me", "player2", { -10, 1, -10 }, SIRO)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        assert.are.same({ card_name = 3 }, Bot.choose(amount_prompt("Some Spell", "player2", { mandatory = true })))
    end)

    it("V-a: a plan from an earlier activation does not answer a later amount", function()
        card_unit("me", "player2", { -10, 1, -10 }, SIRO)
        card_unit("two", "player2", { -14, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Fervor" }
        assert.are.same({ card_name = 3 }, Bot.choose(amount_prompt("Fervor")), "fixture: same activation")
        Actions.end_activation()
        activate("two")
        assert.are.equal("decline", Bot.choose(amount_prompt("Fervor")))
    end)
end)

-- =========================================================================
describe("S82 V-b -- Spell Focus prices the hand without touching the activation", function()
    local function boxed()
        stub(Movement, "validate_move", function()
            return { valid = false, reason = "spec: boxed in" }
        end)
    end

    it("V-b: pricing never sees the Spell Focus flag set, and the verdict holds", function()
        card_unit("me", "player2", { -10, 1, -10 }, ACCUMULATOR)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        State.players.player2.echo = 1
        activate("me")
        boxed()
        local seen_set = false
        local real = Spells.get_echo_cost
        stub(Spells, "get_echo_cost", function(...)
            if State.current_activation and State.current_activation.spell_focus_active then
                seen_set = true
            end
            return real(...)
        end)
        assert.is_not_nil(index_of(words(menu("me")), "skill:Spell Focus"), "it unlocks Dark Bindings")
        assert.is_false(seen_set, "the read wrote act.spell_focus_active")
        assert.is_false(State.current_activation.spell_focus_active)
    end)

    it("V-b: the focused price is the engine's (Spell Focus on, the spell IS castable)", function()
        card_unit("me", "player2", { -10, 1, -10 }, ACCUMULATOR)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        State.players.player2.echo = 1
        activate("me")
        assert.are.equal(0, #Bot.castable_spells("player2", "me"), "fixture: unaffordable unfocused")
        State.current_activation.spell_focus_active = true
        assert.is_not_nil(index_of(castable("player2", "me"), "Dark Bindings"), "the engine agrees once focused")
    end)

    it("V-b: only the engine's ECHO refusal is re-priced; any other refusal stands", function()
        card_unit("me", "player2", { -10, 1, -10 }, ACCUMULATOR)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        State.players.player2.echo = 1
        activate("me")
        boxed()
        assert.is_not_nil(index_of(words(menu("me")), "skill:Spell Focus"), "fixture: offered")
        stub(Spells, "can_play_spell", function()
            return { valid = false, reason = "spec: some other refusal" }
        end)
        assert.is_nil(index_of(words(menu("me")), "skill:Spell Focus"))
    end)

    it("V-b: a throw while pricing leaves the flag false and offers no Spell Focus", function()
        card_unit("me", "player2", { -10, 1, -10 }, ACCUMULATOR)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        State.players.player2.echo = 1
        activate("me")
        boxed()
        -- Only the FOCUSED pass throws: it is the one priced after the
        -- Spell Focus check asks whether the seat owns the activation.
        local real_owns = Spells.caster_owns_activation
        local armed = false
        stub(Spells, "caster_owns_activation", function(...)
            armed = true
            return real_owns(...)
        end)
        local real = Spells.get_echo_cost
        stub(Spells, "get_echo_cost", function(...)
            if armed then
                armed = false
                error("spec: pricing throws")
            end
            return real(...)
        end)
        local w = words(menu("me"))
        assert.is_nil(index_of(w, "skill:Spell Focus"))
        assert.is_false(State.current_activation.spell_focus_active)
        for _, line in ipairs(said) do
            assert.is_nil(line:find("policy fault", 1, true), "the throw escaped the menu: " .. line)
        end
    end)
end)

-- =========================================================================
-- Cover gaps found by the verifier's mutations (one example per mutation).
-- =========================================================================
local FALLEN = "Champion of Drav" -- subtype Fallen

describe("S82 verifier gaps -- BOT2-b castable spells", function()
    it("gap b_xcost: an X-cost spell is excluded for its X cost", function()
        -- (The real X-cost def, Liastrum Decimation, lives in a pack module
        -- this spec does not load; an otherwise castable def marked X-cost
        -- reaches ONLY the X-cost term.)
        local def = {}
        for k, v in pairs(Spells.DEFINITIONS["Dark Bindings"]) do
            def[k] = v
        end
        assert.is_nil(Bot.spell_exclusion("Dark Bindings"), "fixture: castable shape")
        def.x_cost = true
        stub(Spells.DEFINITIONS, "Dark Bindings", def)
        assert.are.equal("X cost", Bot.spell_exclusion("Dark Bindings"))
    end)

    it("gap b_cs_frenzied: no spell while the active unit is compelled to charge", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        activate("me")
        assert.is_not_nil(index_of(castable("player2", "me"), "Dark Bindings"), "fixture: castable")
        stub(Actions, "frenzied_charge_required", function(uid)
            return uid == "me"
        end)
        assert.are.same({}, castable("player2", "me"))
    end)

    it("gap b_cs_uid: only for the ACTIVE unit's activation", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { -14, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        activate("me")
        assert.is_not_nil(index_of(castable("player2", "me"), "Dark Bindings"), "fixture: castable")
        assert.are.same({}, castable("player2", "pal"))
    end)

    it("gap b_cs_valid: the engine's own can_play_spell refusal stands", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        activate("me")
        assert.is_not_nil(index_of(castable("player2", "me"), "Dark Bindings"), "fixture: castable")
        stub(Spells, "can_play_spell", function()
            return { valid = false, reason = "spec: refused" }
        end)
        assert.are.same({}, castable("player2", "me"))
    end)

    it("gap b_cs_seen: two copies in hand are ONE entry", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings", "Dark Bindings" }
        activate("me")
        assert.are.same({ "Dark Bindings" }, castable("player2", "me"))
    end)

    it("gap b_heal_heal: a heal spell waits for a damaged ally", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Healing Light" }
        activate("me")
        assert.are.same({}, castable("player2", "me"))
        State.units.me.health = State.units.me.health - 3
        assert.is_not_nil(index_of(castable("player2", "me"), "Healing Light"), "fixture: castable once hurt")
    end)

    it("gap b_live_ally_dmg: the DAMAGED ally must be a candidate (Mend the Dead: Fallen only)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER, 5) -- hurt, not Fallen
        card_unit("ghoul", "player2", { -12, 1, -10 }, FALLEN) -- Fallen, full health
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Mend the Dead" }
        activate("me")
        assert.are.same({}, castable("player2", "me"))
        State.units.ghoul.health = State.units.ghoul.health - 3
        assert.is_not_nil(index_of(castable("player2", "me"), "Mend the Dead"), "fixture: a hurt Fallen ally")
    end)

    it("gap b_live_slot_has: a first card_name slot with nothing to pick is not live (Convoke)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Convoke" }
        State.players.player2.deck = { RAIDER } -- elite, not basic
        activate("me")
        assert.are.same({}, castable("player2", "me"))
        State.players.player2.deck = { RAIDER, BOAR }
        assert.is_not_nil(index_of(castable("player2", "me"), "Convoke"), "fixture: a basic unit in the deck")
    end)

    it("gap b_live_harmful_side: Unmake needs an ENEMY candidate, an own unit is not enough", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        State.players.player2.hand = { "Unmake" }
        activate("me")
        assert.are.same({}, castable("player2", "me"))
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        assert.is_not_nil(index_of(castable("player2", "me"), "Unmake"), "fixture: castable at an enemy")
    end)

    it("gap b_live_listfail (slots): a throwing per-unit enumeration is not live (Shatter)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Shatter" }
        activate("me")
        stub(Phases, "_slot_has_candidates", function()
            return true
        end)
        local throw = false
        stub(Phases, "_get_valid_spell_targets", function()
            if throw then
                error("spec: enumeration throws")
            end
            return { { unit_id = "foe" } }
        end)
        assert.is_not_nil(index_of(castable("player2", "me"), "Shatter"), "fixture: castable")
        throw = true
        assert.are.same({}, castable("player2", "me"))
    end)

    it("gap b_live_listfail: a throwing candidate list is not live", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        activate("me")
        assert.is_not_nil(index_of(castable("player2", "me"), "Dark Bindings"), "fixture: castable")
        stub(Phases, "_get_valid_spell_targets", function()
            error("spec: list throws")
        end)
        assert.are.same({}, castable("player2", "me"))
    end)
end)

describe("S82 verifier gaps -- BOT2-d capture", function()
    it("gap d_guid_empty: an object with no GUID is not captured", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        activate("me")
        local captured = {}
        stub(Bridge, "capture_spell_drop", function(...)
            table.insert(captured, { ... })
        end)
        local guid = ""
        stub(Bot, "find_card_object", function()
            return {
                getGUID = function()
                    return guid
                end,
            }
        end)
        assert.are.same({ action = "spell", card_name = "Dark Bindings" }, pick("me"))
        assert.are.equal(0, #captured)
        Bot._tried = nil
        guid = "abc123"
        pick("me")
        assert.are.same({ { "abc123", "player2", "Dark Bindings" } }, captured)
    end)
end)

describe("S82 verifier gaps -- BOT2-c slot answers", function()
    it("gap c_ally_dist: equally hurt allies, the nearest to the active unit first", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("far", "player2", { 10, 1, -10 }, RAIDER)
        card_unit("near", "player2", { -6, 1, -10 }, RAIDER)
        activate("me")
        sync()
        Bot._cast_plan = { pk = "player2", card_name = "Some Buff", harmful = false }
        assert.are.same({ target_id = "near" }, Bot.choose(target_prompt("Some Buff", { "far", "near" })))
    end)

    it("gap c_spell_front: the skill plan's target leads a walk's enemy slot (Fervor)", function()
        card_unit("me", "player2", { 0, 1, 0 }, SIRO)
        card_unit("weak", "player1", { 1.6, 1, 0 }, RAIDER, 2)
        card_unit("big", "player1", { -1.6, 1, 0 }, RAIDER)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Fervor", target_id = "big" }
        assert.are.same({ target_id = "big" }, Bot.choose(target_prompt("Fervor", { "weak", "big" })))
    end)

    it("gap c_num_nopick: Soul Tithe's amount with no cost pick is declined", function()
        card_unit("me", "player2", { -10, 1, -10 }, SIRO)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Soul Tithe" }
        assert.is_nil(Bot._cost_pick)
        assert.are.equal("decline", Bot.choose(amount_prompt("Soul Tithe")))
    end)
end)

local function no_moves_or_charges()
    stub(Movement, "validate_move", function()
        return { valid = false, reason = "spec: boxed in" }
    end)
    stub(Movement, "validate_charge", function()
        return { valid = false, reason = "spec: no charge" }
    end)
end

describe("S82 verifier gaps -- BOT2-e skills", function()
    it("gap e_kind_*: the skill table is exactly the ruled fifteen kinds", function()
        assert.are.same({
            ["Smite"] = "attack",
            ["Wild Strike"] = "attack",
            ["Onslaught"] = "attack",
            ["Sweep"] = "attack",
            ["Bombardment"] = "attack",
            ["Overwhelm"] = "attack",
            ["Focused Blast"] = "attack",
            ["Feign Opening"] = "attack",
            ["Fervor"] = "attack",
            ["Spirit Master"] = "attack",
            ["Heal"] = "heal",
            ["Curse"] = "utility",
            ["Pray"] = "utility",
            ["Spell Focus"] = "utility",
            ["Soul Tithe"] = "utility",
            -- S85 (BOT3-h): the sixteenth.
            ["Battle Cry"] = "grant",
            -- S92 (Stage 3a): the point skills joined, planned
            -- (spec/s92_bot_position_spec.lua pins when they are offered).
            ["Teleport"] = "point",
            ["Overrun"] = "point",
            ["Relocate"] = "point",
            -- S201 (Nar'Tak stage 4): a skill that is a charge, offered on the
            -- menu's charges (spec/s201_rushdown_bot_spec.lua).
            ["Rushdown"] = "charge",
            -- S202 (Nar'Tak stage 5): an area skill with no target, gated by
            -- Bot.tremor_gain (spec/s202_tremor_bot_spec.lua).
            ["Tremor"] = "area",
            -- S204 (Nar'Tak stage 7): an attack paid with a spell, gated by
            -- Bot.discharge_fodder (spec/s204_karaa_bot_spec.lua).
            ["Discharge Spell"] = "attack",
            -- S205 (Nar'Tak stage 8): a melee attack the defender may answer with
            -- a discard (spec/s205_helena_bot_spec.lua).
            ["Demand Spell"] = "attack",
            -- S216 (Mad Jonru stage 6): a planned Graft, gated by Bot.graft_plan
            -- (spec/s216_jonru_graft_spec.lua).
            ["Graft"] = "graft",
        }, Bot.SKILL_KINDS)
    end)

    it("gap e_se_frenzied: no skill while the active unit is compelled to charge", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        assert.is_not_nil(index_of(words(menu("me")), "skill:Wild Strike"), "fixture: offered")
        stub(Actions, "frenzied_charge_required", function(uid)
            return uid == "me"
        end)
        assert.is_nil(index_of(words(menu("me")), "skill:Wild Strike"))
    end)

    it("gap e_atk_enemy: an attack skill is never aimed at a unit the bot owns", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("pal", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 15 }, RAIDER)
        activate("me")
        stub(Bot, "skill_targets", function()
            return { "pal" }
        end)
        assert.is_nil(index_of(words(menu("me")), "skill:Wild Strike"))
    end)

    it("gap e_heal_most: Heal is aimed at the MOST damaged ally", function()
        card_unit("me", "player2", { -10, 1, -10 }, PRIEST)
        card_unit("a_hurt", "player2", { -8, 1, -10 }, RAIDER, 3)
        card_unit("b_graze", "player2", { -10, 1, -8 }, RAIDER, 9)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        local found = nil
        for _, a in ipairs(Bot.decision_answers(menu("me"))) do
            if type(a.value) == "table" and a.value.skill_name == "Heal" then
                a.before()
                found = Bot._skill_plan.target_id
                break
            end
        end
        assert.are.equal("a_hurt", found)
    end)

    it("gap e_util_targets / e_skill_targets_slots: Soul Tithe needs a valid ally slot", function()
        card_unit("me", "player2", { -10, 1, -10 }, SIRO)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        no_moves_or_charges()
        assert.is_nil(index_of(words(menu("me")), "skill:Soul Tithe"))
        card_unit("pal", "player2", { -8, 1, -10 }, RAIDER)
        assert.is_not_nil(index_of(words(menu("me")), "skill:Soul Tithe"), "fixture: an ally to tithe")
    end)

    it("gap e_distinct_min: a distinct pick short of its minimum is cancelled", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        sync()
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Overwhelm" }
        local d = skill_prompt("me", "Overwhelm", { "foe" }, { distinct = true, min_targets = 2, max_targets = 2 })
        assert.are.equal("cancel", Bot.choose(d))
    end)

    it("gap e_util_skillatk: an untried attack SKILL keeps the utilities off the menu", function()
        card_unit("me", "player2", { 0, 1, 0 }, SIRO)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        card_unit("pal", "player2", { -2, 1, 0 }, RAIDER)
        State.players.player2.echo = 5
        activate("me")
        local real = Bot.legal_actions
        stub(Bot, "legal_actions", function(uid, opts)
            local out = {}
            for _, a in ipairs(real(uid, opts)) do
                if a.kind ~= "attack" and a.kind ~= "charge" then
                    table.insert(out, a)
                end
            end
            return out
        end)
        local w = words(menu("me"))
        assert.is_not_nil(index_of(w, "skill:Fervor"), "fixture: the attack skill is offered")
        assert.is_nil(index_of(w, "attack:foe"), "fixture: no plain attack")
        assert.is_nil(index_of(w, "skill:Soul Tithe"))
    end)
end)

describe("S82 verifier gaps -- F-1 / F-8 / Bot.stop", function()
    it("gap F1_radius: a bot unit 1 to 3 inches from the target still blocks Bombardment", function()
        card_unit("me", "player2", { 0, 1, 0 }, ARSONIST)
        card_unit("foe", "player1", { 7, 1, 0 }, RAIDER)
        card_unit("pal", "player2", { 10.5, 1, 0 }, RAIDER)
        activate("me")
        assert.is_true(Movement.is_within("foe", "pal", 3), "fixture: within 3in")
        assert.is_false(Movement.is_within("foe", "pal", 1), "fixture: not within 1in")
        assert.is_nil(index_of(words(menu("me")), "skill:Bombardment"))
    end)

    it("gap F1_pcallfail: a splash measurement that throws counts as unsafe", function()
        card_unit("me", "player2", { 0, 1, 0 }, ARSONIST)
        card_unit("foe", "player1", { 7, 1, 0 }, RAIDER)
        card_unit("pal", "player2", { -8, 1, 0 }, RAIDER)
        activate("me")
        assert.is_not_nil(index_of(words(menu("me")), "skill:Bombardment"), "fixture: offered")
        local real = Movement.is_within
        stub(Movement, "is_within", function(a, b, r)
            if a == "foe" and b == "pal" then
                error("spec: measurement throws")
            end
            return real(a, b, r)
        end)
        assert.is_nil(index_of(words(menu("me")), "skill:Bombardment"))
    end)

    it("gap F8_sf_active: Spell Focus already active is not offered again", function()
        card_unit("me", "player2", { -10, 1, -10 }, ACCUMULATOR)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        State.players.player2.echo = 0
        activate("me")
        no_moves_or_charges()
        State.current_activation.spell_focus_active = true
        assert.is_nil(index_of(words(menu("me")), "skill:Spell Focus"))
    end)

    it("gap F8_curse_enemy: an ALLY within range does not count for Curse", function()
        card_unit("me", "player2", { -10, 1, -10 }, DISCIPLE)
        card_unit("pal", "player2", { -7, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player1.echo = 5
        activate("me")
        no_moves_or_charges()
        State.current_activation.cannot_attack = true
        assert.is_true(Movement.is_within("me", "pal", 6), "fixture: the ally is within 6in")
        assert.is_nil(index_of(words(menu("me")), "skill:Curse"))
    end)

    it("gap F8_curse_range / F8_pray_range: a unit beyond the 6in range does not count", function()
        card_unit("me", "player2", { -10, 1, -10 }, DISCIPLE)
        card_unit("foe", "player1", { 0, 1, -10 }, RAIDER)
        State.players.player1.echo = 5
        activate("me")
        no_moves_or_charges()
        State.current_activation.cannot_attack = true
        assert.is_false(Movement.is_within("me", "foe", 6), "fixture: beyond 6in")
        assert.is_true(Movement.is_within("me", "foe", 16), "fixture: within 16in")
        assert.is_nil(index_of(words(menu("me")), "skill:Curse"))
    end)

    it("gap F8_pray_range: an ally beyond the 6in range does not count for Pray", function()
        card_unit("me", "player2", { -10, 1, -10 }, PRIEST)
        card_unit("pal", "player2", { 0, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        activate("me")
        no_moves_or_charges()
        assert.is_false(Movement.is_within("me", "pal", 6), "fixture: beyond 6in")
        assert.is_true(Movement.is_within("me", "pal", 16), "fixture: within 16in")
        assert.is_nil(index_of(words(menu("me")), "skill:Pray"))
    end)

    it("gap stop_*: Bot.start (the arm / re-arm) drops the tried set and every plan", function()
        Bot._tried = { names = { x = true } }
        Bot._cast_plan = { pk = "player2", card_name = "X" }
        Bot._skill_plan = { pk = "player2", skill_name = "Y" }
        Bot._cost_pick = { name = "Soul Tithe", health = 3 }
        Bot.start()
        Bot.stop()
        assert.is_nil(Bot._tried)
        assert.is_nil(Bot._cast_plan)
        assert.is_nil(Bot._skill_plan)
        assert.is_nil(Bot._cost_pick)
    end)
end)

describe("S82 verifier -- Duplicate never answers an ally with no copy in the deck", function()
    it("V-c: the no-copy ally is not among the answers, even behind the copy", function()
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
        local answers = Bot.decision_answers(target_prompt("Duplicate", { "me", "boar" }))
        assert.are.same({ target_id = "boar" }, answers[1].value)
        for _, a in ipairs(answers) do
            assert.are_not.same({ target_id = "me" }, a.value, "Duplicate on a no-copy ally wastes the echo")
        end
    end)
end)
