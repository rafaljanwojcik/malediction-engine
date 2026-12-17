-- S100 stage 3 (per-seeker tuning, part B): HARD-ONLY levers from the
-- phase_3h.md section 3.4 backlog, each with its own Bot.TUNE switch and key.
--
--   karmamok       a Seeker whose defence is Shielded (Kar-Mamok) charges only
--                  when the charge kills at Bot.MAY_KILL_P.
--   reforge_first  Reforge (Auric) is offered BEFORE the moves when the menu
--                  holds no attack, attack skill or charge.
--   pact_ap        the Pact of Demise plan never sacrifices the ACTIVE unit
--                  while it still has an attack to make (review F6).
--
-- Each key off (Bot.TUNE_OFF[pk][key]) answers exactly as before; Normal and
-- Easy never take these branches. Every unit and card is a REAL CARD_DB row.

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

local KARMAMOK = "Kar-Mamok" -- seeker, 14 HP, DEF 12, ACC 2, POW 6/4, Shielded 2
local GRIZA = "Griza, Lingering Wound" -- seeker, no Shielded
local AURIC = "Auric Evenhand" -- seeker, Reforge (2 AP)
local RAIDER = "Boneclaw Raider" -- unit, elite, 12 HP, DEF 12, melee 4/2, SPD 6
local MAULER = "Cabra Mauler" -- unit, melee
local BOAR = "Cursehost Boar" -- unit, basic, 2 echo, 6 HP
local UNCAGED = "Uncaged Experiment" -- unit, basic, 3 echo, 8 HP
local RELIC = "Boots of Celerity" -- a real relic
local PACT = "Pact of Demise"

local saved = {}

-- S100 fix round (A): SOMBER_QUIET SHIPS FALSE (measured). An example that
-- exercises a lever turns its switch on itself; the file-level after_each
-- puts every part-B switch back to its shipped value.
local SWITCHES = { "KARMAMOK", "REFORGE_FIRST", "PACT_AP", "SOMBER_QUIET", "LATE_PENITENT", "CALL_TO_ARMS" }
local shipped = {}
for _, k in ipairs(SWITCHES) do
    shipped[k] = Bot.TUNE[k]
end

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
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

---Activate a player2 (bot) unit the way the engine does.
local function activate(uid)
    State.initiative = "player2"
    State.active_player = "player2"
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function menu(uid)
    return {
        type = "action_choose_action",
        player_key = "player2",
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
end

---The menu's answers as short words.
local function words(uid)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(menu(uid))) do
        local v = a.value
        if type(v) == "table" and v.action == "skill" then
            table.insert(out, "skill:" .. v.skill_name)
        elseif type(v) == "table" and v.action == "spell" then
            table.insert(out, "spell:" .. v.card_name)
        elseif type(v) == "table" and (v.action == "attack" or v.action == "charge") then
            table.insert(out, v.action .. ":" .. tostring(v.target_id or a.label:match("^charge (.+)$")))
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

local function has(list, w)
    return index_of(list, w) ~= nil
end

local function castable_names(pk, uid)
    local out = {}
    for _, s in ipairs(Bot.castable_spells(pk, uid)) do
        out[s.card_name] = s
    end
    return out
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
    Phases._pending_position_spell = nil
    Phases._move_continuation = nil
    Phases.reset_reprompt_bounds()
    State.current_phase = "action"
    State.round = 3
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    State.players.player1.mastery = 15
    State.players.player2.mastery = 0
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot.set_level("player2", "hard")
    if Bot._P then
        Bot._P.cache = nil
    end
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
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
    for _, k in ipairs(SWITCHES) do
        Bot.TUNE[k] = shipped[k]
    end
    Bot.stop()
    Bot.TUNE_OFF = {}
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- ===========================================================================
-- Lever 1: Kar-Mamok charges only to kill
-- ===========================================================================

---S118 (item 0): the S116 / S118 keys off for a lever this file pins. A
---lone charge with no likely kill on a 1-vs-1 board is exactly what
---"joint_commit" (no quorum: one striker, no likely kill) and "king_guard"
---(a Seeker strikes into reach only to win) refuse ON PURPOSE -- the
---unit can step back outside the Raider's 12" reach instead (rulebook 6.4:
---"target must be within 2x SPD"; the threat-range dance). The S100 levers
---under test (karmamok, reforge_first) are judged on the old menu.
local function s116_off(extra)
    local t = {}
    for _, k in ipairs(Bot.S116_KEYS) do
        t[k] = true
    end
    for _, k in ipairs(Bot.S118_KEYS or {}) do
        t[k] = true
    end
    for k, v in pairs(extra or {}) do
        t[k] = v
    end
    Bot.TUNE_OFF.player2 = t
end

---The bot's `seeker` stands 8" from the human's Raider (`raider_hp`):
---nothing to hit where it stands, the Raider inside charge reach.
local function charge_board(seeker, raider_hp)
    s116_off()
    card_unit("kar", "player2", { 0, 1, 0 }, seeker)
    card_unit("foe", "player1", { 8, 1, 0 }, RAIDER, raider_hp)
    activate("kar")
    assert.is_true(Movement.validate_charge("kar", "foe").valid, "PRECONDITION: the charge is legal")
    assert.are.equal(0, #Phases._get_valid_attack_targets("kar"), "PRECONDITION: nothing in reach")
end

local function charge_p(uid)
    local _, p = Bot._H.score(uid, "foe", "melee", nil, { charging = true })
    return p or 0
end

describe("S100 karmamok -- a Shielded Seeker charges only to kill", function()
    it("the card: a Seeker with Shielded 2 (only while refreshed)", function()
        assert.are.equal("seeker", CARD_DB[KARMAMOK].card_type)
        local found = false
        for _, s in ipairs(CARD_DB[KARMAMOK].skills) do
            if s.name == "Shielded" then
                found = true
            end
        end
        assert.is_true(found)
        assert.is_truthy(SKILL_DB["Shielded"].levels[2]:find("refreshed", 1, true))
    end)

    it("a full-health Raider (no likely kill): no charge; key off: the charge, first", function()
        charge_board(KARMAMOK)
        assert.is_true(charge_p("kar") < Bot.MAY_KILL_P, "precondition: no likely kill")
        local w = words("kar")
        assert.is_false(has(w, "charge:foe"))
        assert.is_true(has(w, "move"), "it still walks")
        assert.are.equal("end", w[#w])
        s116_off({ karmamok = true })
        w = words("kar")
        assert.are.equal("charge:foe", w[1], "today's answer")
    end)

    it("a 4-HP Raider (a likely kill): the charge stays", function()
        charge_board(KARMAMOK, 4)
        assert.is_true(charge_p("kar") >= Bot.MAY_KILL_P, "precondition: a likely kill")
        assert.are.equal("charge:foe", words("kar")[1])
    end)

    it("the bar is MAY_KILL_P itself: a kill chance just under it drops the charge", function()
        charge_board(KARMAMOK, 4)
        local p = charge_p("kar")
        local keep = Bot.MAY_KILL_P
        finally(function()
            Bot.MAY_KILL_P = keep
        end)
        Bot.MAY_KILL_P = p
        assert.is_true(has(words("kar"), "charge:foe"), "p == bar: kept")
        Bot.MAY_KILL_P = p + 0.001
        assert.is_false(has(words("kar"), "charge:foe"), "p < bar: dropped")
    end)

    it("a Seeker without Shielded (Griza) keeps its charge", function()
        charge_board(GRIZA)
        assert.is_true(charge_p("kar") < Bot.MAY_KILL_P)
        assert.is_true(has(words("kar"), "charge:foe"))
    end)

    it("a non-Seeker is untouched (a Raider with no kill keeps its charge)", function()
        charge_board(RAIDER)
        assert.is_true(charge_p("kar") < Bot.MAY_KILL_P)
        assert.is_true(has(words("kar"), "charge:foe"))
    end)

    it("Normal and Easy keep the charge; the switch turns the key off", function()
        charge_board(KARMAMOK)
        Bot.set_level("player2", "normal")
        assert.are.equal("charge:foe", words("kar")[1])
        Bot.set_level("player2", "easy")
        assert.is_false(Bot.tuned("player2", "karmamok"))
        Bot.set_level("player2", "hard")
        local keep = Bot.TUNE.KARMAMOK
        finally(function()
            Bot.TUNE.KARMAMOK = keep
        end)
        Bot.TUNE.KARMAMOK = false
        assert.are.equal("charge:foe", words("kar")[1])
    end)

    it("the bot's chosen answer is a legal move (no charge prompt is raised)", function()
        charge_board(KARMAMOK)
        Phases._prompt_action()
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d.type)
        local v = Bot.choose(d)
        assert.are.equal("move", v.action)
        local ok = Movement.validate_move("kar", v.destination)
        assert.is_true(ok and ok.valid ~= false)
    end)
end)

-- ===========================================================================
-- Lever 3: Reforge before the moves
-- ===========================================================================

local function reforge_board(foe_pos)
    card_unit("me", "player2", { 0, 1, 0 }, AURIC)
    card_unit("ally", "player2", { 2.5, 1, 0 }, MAULER)
    card_unit("foe", "player1", foe_pos or { 20, 1, 20 }, MAULER)
    State.players.player2.discard = { "Great Shield", "Scout's Boots" }
    activate("me")
end

describe("S100 reforge_first -- Reforge before the moves when there is nothing to hit", function()
    it("nothing to hit or charge: Reforge leads the moves; key off: after them (today)", function()
        reforge_board()
        local w = words("me")
        local at, mv = index_of(w, "skill:Reforge"), index_of(w, "move")
        assert.is_truthy(at)
        assert.is_truthy(mv, "precondition: the unit can move")
        assert.is_true(at < mv, "before the moves")
        Bot.TUNE_OFF.player2 = { reforge_first = true }
        w = words("me")
        assert.are.equal(index_of(w, "end") - 1, index_of(w, "skill:Reforge"), "today: last before End")
        assert.is_true(index_of(w, "move") < index_of(w, "skill:Reforge"))
    end)

    it("the chosen Reforge walks the engine's own prompts to the equip", function()
        reforge_board()
        Phases._prompt_action()
        local d = State.pending_decision
        local first = Bot.choose(d)
        assert.are.equal("Reforge", first.skill_name, "Hard's first answer")
        local plan = Bot._M6S2.reforge_pick("me", "player2")
        Bot._act({ decision = d, pk = "player2" }, Bot.decision_answers(d)[1])
        assert.are.equal("action_select_skill_reforge_item", State.pending_decision.type)
        assert.are.same({ choice = plan.item }, Bot.choose(State.pending_decision))
        Bot.tick()
        assert.are.equal("action_select_skill_reforge_target", State.pending_decision.type)
        assert.are.same({ target_id = plan.target_id, confirmed = true }, Bot.choose(State.pending_decision))
        Bot.tick()
        assert.is_true(Bot._M6S2.has(plan.target_id, plan.item))
    end)

    it("a charge on the menu: Reforge stays last (the charge comes first)", function()
        reforge_board({ 0, 1, 8 })
        s116_off()
        assert.is_true(Movement.validate_charge("me", "foe").valid, "precondition: a legal charge")
        local w = words("me")
        assert.is_true(has(w, "charge:foe"))
        assert.are.equal(index_of(w, "end") - 1, index_of(w, "skill:Reforge"))
    end)

    it("an attack on the menu: no Reforge at all (it is engaged, Reforge provokes)", function()
        reforge_board({ 1.6, 1, 0 })
        local w = words("me")
        assert.is_true(has(w, "attack:foe"))
        assert.is_nil(index_of(w, "skill:Reforge"))
    end)

    it("an attack on the menu without engagement (a ranged target): Reforge stays last", function()
        reforge_board()
        -- The Mauler is not ranged: stand in a menu with an attack, the gate's own input.
        local list = {
            { value = { action = "attack", target_id = "foe", attack_type = "ranged" } },
            { value = { action = "move", destination = { 1, 1, 1 } } },
            { value = "end" },
        }
        assert.is_true(Bot._M6S2.has_offence(list))
        list[1] = { value = { action = "skill", skill_name = "Smite" } }
        assert.is_true(Bot._M6S2.has_offence(list), "an attack skill")
        list[1] = { value = { action = "charge", destination = { 1, 1, 1 } } }
        assert.is_true(Bot._M6S2.has_offence(list), "a charge")
        list[1] = { value = { action = "skill", skill_name = "Heal" } }
        assert.is_false(Bot._M6S2.has_offence(list), "a heal is not offence")
    end)

    it("Normal and Easy: unchanged (last before End / Easy's own list)", function()
        reforge_board()
        Bot.set_level("player2", "normal")
        local w = words("me")
        assert.are.equal(index_of(w, "end") - 1, index_of(w, "skill:Reforge"))
        local keep = Bot.TUNE.REFORGE_FIRST
        finally(function()
            Bot.TUNE.REFORGE_FIRST = keep
        end)
        Bot.set_level("player2", "hard")
        Bot.TUNE.REFORGE_FIRST = false
        w = words("me")
        assert.are.equal(index_of(w, "end") - 1, index_of(w, "skill:Reforge"), "switch off")
    end)
end)

-- ===========================================================================
-- Lever 5: the Pact plan and the active unit's AP
-- ===========================================================================

---The bot's Boar (`pawn`) is engaged with the human's relic carrier; `me`
---stands far off. `pawn_active`: the Boar is the active unit.
local function pact_board(pawn_active)
    card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
    card_unit("pawn", "player2", { 0, 1, 0 }, BOAR)
    card_unit("carrier", "player1", { 1.6, 1, 0 }, UNCAGED)
    table.insert(State.units.carrier.attachments, RELIC)
    State.players.player2.hand = { PACT }
    activate(pawn_active and "pawn" or "me")
end

describe("S100 pact_ap -- the Pact does not sacrifice an active unit with an attack left", function()
    it("the active Boar can still attack the carrier: no Pact now; key off: the Pact on it (today)", function()
        pact_board(true)
        assert.is_true(#Phases._get_valid_attack_targets("pawn") > 0, "precondition: an attack left")
        assert.is_nil(castable_names("player2", "pawn")[PACT])
        Bot.TUNE_OFF.player2 = { pact_ap = true }
        local s = castable_names("player2", "pawn")[PACT]
        assert.is_not_nil(s)
        assert.are.same({ "pawn", "carrier" }, s.seeker_plan.picks)
    end)

    it("with its AP spent the Boar is the price again (the cast costs no AP)", function()
        pact_board(true)
        State.current_activation.ap = 0
        local s = castable_names("player2", "pawn")[PACT]
        assert.is_not_nil(s)
        assert.are.same({ "pawn", "carrier" }, s.seeker_plan.picks)
        -- one AP is still an attack
        State.current_activation.ap = 1
        assert.is_nil(castable_names("player2", "pawn")[PACT])
    end)

    it("the menu at 0 AP still offers the cast, and the bot's answer resolves it", function()
        pact_board(true)
        State.current_activation.ap = 0
        local w = words("pawn")
        assert.are.equal("spell:" .. PACT, w[1])
    end)

    it("another engaged ally is taken instead of the active unit", function()
        pact_board(true)
        card_unit("rook", "player2", { 1.6, 1, 1.6 }, BOAR)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("rook", "carrier"), "fixture: a second Pact pair")
        local s = castable_names("player2", "pawn")[PACT]
        assert.is_not_nil(s)
        assert.are.same({ "rook", "carrier" }, s.seeker_plan.picks)
        Bot.TUNE_OFF.player2 = { pact_ap = true }
        s = castable_names("player2", "pawn")[PACT]
        assert.are.same({ "pawn", "carrier" }, s.seeker_plan.picks, "today: the id order picks the active Boar")
    end)

    it("an active unit with AP but nothing to attack is not held back", function()
        pact_board(false)
        assert.are.equal(0, #Phases._get_valid_attack_targets("me"), "precondition: me has no target")
        local s = castable_names("player2", "me")[PACT]
        assert.are.same({ "pawn", "carrier" }, s.seeker_plan.picks)
    end)

    it("the ACTIVE price with AP but no attack at all (Revalis Penitent prints none) is the price now", function()
        card_unit("pen", "player2", { 0, 1, 0 }, "Revalis Penitent")
        card_unit("carrier", "player1", { 1.6, 1, 0 }, UNCAGED)
        table.insert(State.units.carrier.attachments, RELIC)
        State.players.player2.hand = { PACT }
        activate("pen")
        assert.is_true(Engagement.is_engaged_with("pen", "carrier"), "fixture: a Pact pair")
        assert.is_true(State.current_activation.ap >= 1, "fixture: AP left")
        assert.are.equal(0, #Phases._get_valid_attack_targets("pen"), "precondition: no attack (no POW)")
        local s = castable_names("player2", "pen")[PACT]
        assert.is_not_nil(s)
        assert.are.same({ "pen", "carrier" }, s.seeker_plan.picks)
    end)

    it("Normal never casts it; the switch turns the key off", function()
        pact_board(true)
        Bot.set_level("player2", "normal")
        assert.is_nil(castable_names("player2", "pawn")[PACT])
        Bot.set_level("player2", "hard")
        local keep = Bot.TUNE.PACT_AP
        finally(function()
            Bot.TUNE.PACT_AP = keep
        end)
        Bot.TUNE.PACT_AP = false
        assert.is_not_nil(castable_names("player2", "pawn")[PACT])
    end)
end)

-- ===========================================================================
-- Lever 6: Somber Surrender at the quiet point
-- ===========================================================================

local SOMBER = "Somber Surrender"
local SENTINEL = "Arcane Sentinel" -- unit, ranged (RNG 10)

local function activate_human(uid)
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

---Answer every bot-seat prompt with the bot's own first answer.
local function drive_bot(max)
    local seen = {}
    for _ = 1, max or 10 do
        local d = State.pending_decision
        if not d or d.player_key ~= "player2" then
            break
        end
        table.insert(seen, d.type)
        local v = Bot.choose(d)
        if v == Bot.NIL then
            v = nil
        end
        State.resolve_decision(v)
    end
    return seen
end

local function in_discard(pk, name)
    for _, c in ipairs(State.players[pk].discard or {}) do
        if c == name then
            return true
        end
    end
    return false
end

---The s96 S1 fixture, during the HUMAN's activation: the bot's Raider at 4
---HP, an unengaged Boar donor, the human's `actor` far away.
local function somber_board(actor_card, actor_pos)
    card_unit("me", "player2", { -12, 1, -12 }, RAIDER, 4)
    card_unit("donor", "player2", { -6, 1, -12 }, BOAR)
    card_unit("actor", "player1", actor_pos or { 14, 1, 14 }, actor_card or RAIDER)
    State.players.player2.hand = { SOMBER }
    Bot._running = true
    activate_human("actor")
end

local function quiet_choice()
    return (
        Bot.proactive_swift_choice(
            "player2",
            { active_pk = "player1", unit_id = "actor", available_swifts = { SOMBER } }
        )
    )
end

describe("S100 somber_quiet -- the shipped default is OFF (measured: 60 vs 66 wins)", function()
    it("SOMBER_QUIET ships false: not cast at the quiet point, the seat answers as before", function()
        assert.is_false(Bot.TUNE.SOMBER_QUIET)
        somber_board()
        assert.is_false(Bot.tuned("player2", "somber_quiet"))
        assert.is_nil(Bot._M7.quiet_plan("player2", { unit_id = "actor" }, SOMBER, Spells.DEFINITIONS[SOMBER]))
        assert.is_nil(quiet_choice())
        -- the human's menu is raised with no bot cast in front of it
        Phases._prompt_action()
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d and d.type)
        assert.are.equal("player1", d.player_key)
        assert.is_false(in_discard("player2", SOMBER))
        assert.are.equal(20, State.players.player2.echo)
    end)
end)

describe("S100 somber_quiet -- Somber Surrender at the quiet point of the opponent's activation", function()
    before_each(function()
        Bot.TUNE.SOMBER_QUIET = true
        -- S109 (amended): the Somber "changes this round's fight" check
        -- (plan_gaps) is off: these boards pin the S100 quiet-point plan.
        Bot.TUNE_OFF.player2 = { plan_gaps = true }
    end)

    it("the quiet point casts it on the M7 plan, walks all three slots, and the human's menu follows", function()
        somber_board()
        Phases._prompt_action()
        local seen = drive_bot()
        assert.are.same({
            "action_select_spell_target",
            "action_select_spell_target",
            "action_select_spell_slot_number",
        }, seen)
        assert.is_true(in_discard("player2", SOMBER))
        assert.are.equal(8, State.units.me.health, "4 + 4")
        assert.are.equal(2, State.units.donor.health, "6 less 4: the margin kept")
        assert.are.equal(17, State.players.player2.echo)
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d and d.type)
        assert.are.equal("player1", d.player_key)
    end)

    it("key off, the switch off, Normal and Easy: not cast at the quiet point (today)", function()
        somber_board()
        assert.are.equal(SOMBER, quiet_choice(), "precondition")
        Bot.TUNE_OFF.player2 = { somber_quiet = true }
        assert.is_nil(quiet_choice())
        Bot.TUNE_OFF.player2 = nil
        Bot.TUNE.SOMBER_QUIET = false
        assert.is_nil(quiet_choice())
        Bot.TUNE.SOMBER_QUIET = true
        Bot.set_level("player2", "normal")
        assert.is_nil(quiet_choice())
        Bot.set_level("player2", "easy")
        assert.is_nil(quiet_choice())
    end)

    it("the M7 switch off (OFF.seeker_spells): not cast", function()
        somber_board()
        Bot.HARD.OFF.seeker_spells = true
        finally(function()
            Bot.HARD.OFF.seeker_spells = nil
        end)
        assert.is_nil(quiet_choice())
    end)

    it("no plan (nobody hurt enough): not cast", function()
        somber_board()
        State.units.me.health = 10
        assert.is_nil(quiet_choice())
    end)

    it("the donor in the active enemy's reach (a ranged Sentinel's target): not cast", function()
        somber_board(SENTINEL, { -6, 1, -3 })
        local ids = {}
        for _, t in ipairs(Phases._get_valid_attack_targets("actor")) do
            ids[type(t) == "table" and (t.unit_id or t.target_id) or t] = true
        end
        assert.is_true(ids.donor == true, "precondition: the Sentinel can shoot the donor")
        assert.is_false(Engagement.is_engaged("donor"), "precondition: unengaged (the plan's own gate passes)")
        assert.is_nil(quiet_choice())
        State.units.actor.position = { 14, 1, 14 }
        Engagement.update()
        assert.are.equal(SOMBER, quiet_choice(), "control: out of its reach")
    end)

    it("a kill outranks it (the quiet point's own rank 0)", function()
        somber_board()
        State.units.actor.health = 2
        State.players.player2.hand = { SOMBER, "Brutal Outburst" }
        assert.are.equal(
            "Brutal Outburst",
            (
                Bot.proactive_swift_choice(
                    "player2",
                    { active_pk = "player1", unit_id = "actor", available_swifts = { SOMBER, "Brutal Outburst" } }
                )
            )
        )
    end)
end)

-- ===========================================================================
-- Lever 2: no Revalis Penitent when its certain death wins the opponent the game
-- ===========================================================================

local PENITENT = "Revalis Penitent" -- unit, 5 echo, 9 HP, Decaying 2, no attack

local function labels(list)
    local out = {}
    for _, a in ipairs(list) do
        table.insert(out, a.label)
    end
    return out
end

local function staging(theirs, mine)
    State.players.player1.mastery = theirs
    State.players.player2.mastery = mine or 0
    State.players.player2.hand = { PENITENT, BOAR }
    State.deploy_state = { staged = { player2 = {} } }
    -- S109: the S100 staging list is pinned (the buy plan is off here).
    Bot.TUNE_OFF.player2 = Bot.TUNE_OFF.player2 or {}
    Bot.TUNE_OFF.player2.buy_plan = true
    return labels(Bot.decision_answers({
        type = "deploy_select",
        player_key = "player2",
        context = { deployable = { { card_name = BOAR, echo_cost = 2 }, { card_name = PENITENT, echo_cost = 5 } } },
    }))
end

describe("S100 late_penitent -- no Decaying unit that would feed the opponent the win", function()
    it("the card: Decaying 2 on 9 health, worth its 5 echo in mastery to the opponent", function()
        local cd = CARD_DB[PENITENT]
        assert.are.equal(5, cd.echo_cost)
        assert.are.equal(9, cd.stats.health)
        assert.is_true(Bot._M7.self_killing(PENITENT))
        assert.is_false(Bot._M7.self_killing(BOAR))
        assert.is_truthy(SKILL_DB["Decaying"].levels[2]:find("deal 2 damage to it", 1, true))
    end)

    it("opponent at 35: not staged; the Boar and Done stay; key off: staged (today)", function()
        local w = staging(35)
        assert.is_nil(index_of(w, "stage " .. PENITENT))
        assert.is_truthy(index_of(w, "stage " .. BOAR))
        assert.is_truthy(index_of(w, "done staging"))
        Bot.TUNE_OFF.player2 = { late_penitent = true }
        assert.is_truthy(index_of(staging(35), "stage " .. PENITENT))
    end)

    it("the boundary: 34 + 5 = 39 is no win -> staged; 35 + 5 = 40 -> not", function()
        assert.is_truthy(index_of(staging(34), "stage " .. PENITENT))
        assert.is_nil(index_of(staging(35), "stage " .. PENITENT))
    end)

    it("the seat itself ahead (opponent 35, bot 40): its death is no win for them -> staged", function()
        assert.is_truthy(index_of(staging(35, 40), "stage " .. PENITENT))
        assert.is_nil(index_of(staging(35, 39), "stage " .. PENITENT), "39 < 40")
    end)

    it("Normal, Easy and the switch off: staged", function()
        Bot.set_level("player2", "normal")
        assert.is_truthy(index_of(staging(35), "stage " .. PENITENT))
        Bot.set_level("player2", "easy")
        assert.is_truthy(index_of(staging(35), "stage " .. PENITENT))
        Bot.set_level("player2", "hard")
        local keep = Bot.TUNE.LATE_PENITENT
        finally(function()
            Bot.TUNE.LATE_PENITENT = keep
        end)
        Bot.TUNE.LATE_PENITENT = false
        assert.is_truthy(index_of(staging(35), "stage " .. PENITENT))
    end)
end)

-- ===========================================================================
-- Lever 4: a Call to Arms plan; Rebounding Throw stays spare
-- ===========================================================================

local CTA = "Call to Arms"
local THROW = "Rebounding Throw"
local BOOTS = "Scout's Boots" -- a real item (attachment)
local WRONGED = "Tragedy of the Wronged" -- unit, 7 echo, 10 HP
local SEKTAKAR = "Sek'Takar, Scarred Arsonist" -- unit, 9 echo, 16 HP

local function tick_until(pred, n)
    for _ = 1, n or 40 do
        if pred() then
            return true
        end
        Bot._cooldown = 0
        Bot.tick()
    end
    return pred()
end

local function cta_board()
    card_unit("me", "player2", { 0, 1, 0 }, AURIC)
    card_unit("ally", "player2", { 2.5, 1, 0 }, MAULER)
    card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
    State.players.player2.hand = { CTA }
    State.players.player2.deck = { MAULER, BOOTS, BOAR }
    activate("me")
end

describe("S100 call_to_arms -- Hard casts Call to Arms for a free item", function()
    it("the card and today's exclusion (its slot 2 filter is a function of the mode)", function()
        assert.is_truthy(CARD_DB[CTA].ability_text:find("until you reveal an item", 1, true))
        assert.are.equal("ambiguous target side", Bot.spell_exclusion(CTA))
    end)

    it("an item in the deck and a free bearer: castable, the support-ranked bearer planned for slot 2", function()
        cta_board()
        local s = castable_names("player2", "me")[CTA]
        assert.is_not_nil(s)
        assert.is_nil(s.seeker_plan.picks[1], "the mode slot is the walk's own first option")
        -- Auric (20 HP) is the sturdiest: the "support" role's pick.
        assert.are.equal("me", s.seeker_plan.picks[2])
    end)

    -- Fix round B3: the bearer is ranked through M6S1.rank_targets (the item
    -- path's rule), not by the highest printed echo cost.
    it("the bearer is the item path's support pick, not the costliest unit", function()
        cta_board()
        State.units.me.attachments = { "Great Shield", "Horned Helmet" } -- Auric full
        card_unit("wr", "player2", { -2.5, 1, 0 }, WRONGED)
        assert.is_true(CARD_DB[WRONGED].echo_cost > CARD_DB[MAULER].echo_cost, "precondition: the Wronged costs more")
        assert.is_true(State.units.ally.max_health > State.units.wr.max_health, "precondition: the Mauler is sturdier")
        assert.are.equal("ally", castable_names("player2", "me")[CTA].seeker_plan.picks[2])
    end)

    it("a borrowed unit (Entrap the Mind) is never the bearer", function()
        cta_board()
        State.units.me.attachments = { "Great Shield", "Horned Helmet" } -- Auric full
        -- An enemy Sek'Takar (16 HP, sturdier than the Mauler) taken for now.
        -- (_own already refuses it, ahead of _borrowed.)
        card_unit("sek", "player2", { -2.5, 1, 0 }, SEKTAKAR)
        assert.are.equal("sek", castable_names("player2", "me")[CTA].seeker_plan.picks[2], "precondition")
        State.units.sek._entrapped_true_owner = "player1"
        assert.are.equal("ally", castable_names("player2", "me")[CTA].seeker_plan.picks[2])
    end)

    -- Fix round B5b: the _borrowed filter's own half -- Last Wail's spirit
    -- (the ACTIVE unit of a Last Wail sub-activation) is never the bearer.
    it("the Last Wail spirit (the active unit) is never the bearer", function()
        cta_board()
        assert.are.equal("me", castable_names("player2", "me")[CTA].seeker_plan.picks[2], "precondition")
        Legacies._last_wail_active = true
        finally(function()
            Legacies._last_wail_active = false
        end)
        assert.are.equal("me", State.current_activation.unit_id)
        assert.are.equal("ally", castable_names("player2", "me")[CTA].seeker_plan.picks[2])
    end)

    -- S261: Call to Arms reveals FIRST and asks after (effects/spells.lua "call_to_arms"); its bearer picker names
    -- the revealed item, and bot.lua reads it as slot 2's question by its equip_aid_item, so the plan's pick holds.
    local function cast_and_wear(plan_pick)
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return in_discard("player2", CTA)
        end))
        tick_until(function()
            return State.pending_decision ~= nil and State.pending_decision.type == "action_choose_action"
        end)
        local worn = false
        for _, a in ipairs(State.units[plan_pick].attachments or {}) do
            if a == BOOTS then
                worn = true
            end
        end
        return worn
    end

    it("the whole cast through the seat's door: the item is equipped to the planned bearer", function()
        cta_board()
        local plan = castable_names("player2", "me")[CTA].seeker_plan
        assert.is_true(cast_and_wear(plan.picks[2]), "the Boots went onto the planned bearer")
        assert.are.equal(18, State.players.player2.echo, "2 echo, the item free")
    end)

    -- S261: the plan, not the generic ally ranking (most damaged first), decides: the Mauler is hurt, so the
    -- generic answer would be the Mauler; the plan names Auric, and Auric gets the item
    it("the planned bearer is followed where the generic ally ranking would pick another", function()
        cta_board()
        State.units.ally.health = State.units.ally.max_health - 3
        local plan = castable_names("player2", "me")[CTA].seeker_plan
        assert.are.equal("me", plan.picks[2], "precondition: the plan names Auric")
        assert.is_true(cast_and_wear("me"), "the Boots went onto the planned bearer, not the hurt Mauler")
    end)

    it("no item left in the deck: not cast", function()
        cta_board()
        State.players.player2.deck = { MAULER, BOAR }
        assert.is_nil(castable_names("player2", "me")[CTA])
    end)

    it("no unit can bear an item (every slot full): not cast", function()
        cta_board()
        State.units.me.attachments = { "Great Shield", "Horned Helmet" } -- Man-at-Arms: two
        State.units.ally.attachments = { "Great Shield" }
        assert.is_nil(castable_names("player2", "me")[CTA])
        State.units.ally.attachments = {}
        assert.are.equal("ally", castable_names("player2", "me")[CTA].seeker_plan.picks[2])
    end)

    it("key off, the switch off, Normal and Easy: excluded (today)", function()
        cta_board()
        Bot.TUNE_OFF.player2 = { call_to_arms = true }
        assert.is_nil(castable_names("player2", "me")[CTA])
        Bot.TUNE_OFF.player2 = nil
        local keep = Bot.TUNE.CALL_TO_ARMS
        finally(function()
            Bot.TUNE.CALL_TO_ARMS = keep
        end)
        Bot.TUNE.CALL_TO_ARMS = false
        assert.is_nil(castable_names("player2", "me")[CTA])
        Bot.TUNE.CALL_TO_ARMS = keep
        Bot.set_level("player2", "normal")
        assert.is_nil(castable_names("player2", "me")[CTA])
        Bot.set_level("player2", "easy")
        assert.is_nil(castable_names("player2", "me")[CTA])
    end)

    it("its spare status flips with the key; OFF.seeker_spells does not touch it", function()
        assert.is_false(Bot.dead_for("player2", CTA), "Hard with the key: live, not spare")
        Bot.HARD.OFF.seeker_spells = true
        finally(function()
            Bot.HARD.OFF.seeker_spells = nil
        end)
        assert.is_false(Bot.dead_for("player2", CTA))
        Bot.TUNE_OFF.player2 = { call_to_arms = true }
        assert.is_true(Bot.dead_for("player2", CTA), "key off: spare, as today")
        Bot.set_level("player2", "normal")
        Bot.TUNE_OFF.player2 = nil
        assert.is_true(Bot.dead_for("player2", CTA), "Normal: spare, as today")
    end)

    it("Rebounding Throw is ALREADY spare for every seat (Bot.SPELL_EXCLUDED): nothing to change", function()
        assert.is_truthy(Bot.SPELL_EXCLUDED[THROW])
        assert.is_true(Bot.dead_for("player2", THROW), "Hard")
        Bot.set_level("player2", "normal")
        assert.is_true(Bot.dead_for("player2", THROW), "Normal")
    end)
end)
