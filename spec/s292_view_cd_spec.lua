-- S292 (the 72-game ring, areas C and D: odds helpers and the event log; faults72/verify/CD.md), the halves in
-- lua/agent_view.lua. Every fixture unit is a REAL CARD_DB row; the trail each case comes from is cited.

-- (the harness is shared with the S287 view spec; not every helper is used here)
-- luacheck: no unused
local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S292_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6
local GREED = "Tragedy of Greed" -- a Spirit
local GRIZA = "Griza, Lingering Wound" -- Spirit Master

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
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    State.husks = {}
    State.activation_spell_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.activation_spell_effects = {}
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end
local PENITENT = "Revalis Penitent" -- Bestow Regeneration 2
local POLINORE = "Polinore, Prime Archivist" -- an enemy Seeker (cost 10)

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert(ok, "fixture: equip " .. item .. ": " .. tostring(why))
end

local function info_of(AV, d, pk)
    local s = AV.prompt_info({ pk = pk or "player1", kind = "decision", decision = d }, d, d.context or {}, {})
    return type(s) == "table" and table.concat(s, " | ") or tostring(s or "")
end

local function labels(opts)
    local t = {}
    for _, o in ipairs(opts or {}) do
        t[#t + 1] = tostring(o.label)
    end
    return table.concat(t, " | ")
end

local UNCAGED = "Uncaged Experiment" -- Single Minded, SPD 5, melee
local DEAD = "Dead-at-Arms"

describe("S292 D1: the Persist line names the unit by the seat-neutral mark", function()
    before_each(fresh)
    after_each(teardown)

    -- 029_p2: "[OPP] persist -> M2 (Duskwood Prowler)" named the reader's enemy with an M code
    it("D1. the answer's words carry the unit's mark, each reader's code made by seat_line", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.6, 1, 0 }, DEAD, 1)
        local AV = view("player2")
        AV.code("e")
        local d = { type = "persist", unit_id = "e", player_key = "player2", context = { target_id = "e", amount = 4 } }
        local t = AV.opp_answer_text(d, "persist", { persist = true }, "persist")
        assert.truthy(tostring(t):find("\1e\1 (Dead-at-Arms) uses Persist", 1, true), tostring(t))
        local t2 = AV.opp_answer_text(d, "persist", { persist = false }, "persist")
        assert.truthy(tostring(t2):find("\1e\1 (Dead-at-Arms) does not use Persist", 1, true), tostring(t2))
    end)
end)

describe("S292 C1-a: Martyr's Vexillum is an absorber", function()
    before_each(fresh)
    after_each(teardown)

    -- 050_p1: "E1 absorbs 1 damage for E2 (Martyr's Vexillum)" while every kill plan named only Protection
    it("C1-a. a bearer within 3 inches rim to rim absorbs any number of hits; beyond 3 inches it does not", function()
        card_unit("t", "player2", { 0, 1, 0 }, MASHR)
        card_unit("b", "player2", { 3.5, 1, 0 }, MASHR)
        card_unit("m", "player1", { -1.6, 1, 0 }, MASHR)
        State.units.b.attachments = { "Martyr's Vexillum" }
        local AV = view("player1")
        assert.is_true(Movement.is_within("b", "t", 3), "PRECONDITION: within 3 inches")
        local abs = AV.protection_absorbers("t")
        assert.are.equal(1, #abs)
        assert.are.equal("b", abs[1].uid)
        assert.are.equal("Martyr's Vexillum", abs[1].source)
        assert.is_true(abs[1].level >= 99)
        assert.truthy(AV.absorber_words(abs[1]):find("(Martyr's Vexillum, hp 6)", 1, true))
        State.units.b.position = { 8, 1, 0 }
        assert.are.equal(0, #AV.protection_absorbers("t"))
    end)

    it("C1-a. the kill plan's PROTECTION line names it and lowers the kill", function()
        card_unit("t", "player2", { 0, 1, 0 }, MASHR, 3)
        card_unit("b", "player2", { 3.5, 1, 0 }, MASHR)
        card_unit("m", "player1", { -1.6, 1, 0 }, MASHR)
        State.units.b.attachments = { "Martyr's Vexillum" }
        activate("m")
        local AV = view("player1")
        local kp = AV.kill_plan("t")
        local text = type(kp) == "table" and kp.text or tostring(kp)
        assert.truthy(text:find("Martyr's Vexillum, hp 6", 1, true), text)
        assert.truthy(text:find("may absorb every hit per step", 1, true), text)
    end)
end)

describe("S292 C5: a Single Minded unit is never planned to attack after a move", function()
    before_each(fresh)
    after_each(teardown)

    -- six reports: "melee x2 after a move" for a Single Minded unit; the activation then wasted
    it("C5a. a target out of reach now: no plan (no after-a-move attack), the reason said", function()
        card_unit("s", "player1", { 0, 1, 0 }, UNCAGED)
        card_unit("e", "player2", { 0, 1, 4 }, MASHR)
        local AV = view("player1")
        local p, why = AV.attack_plan("s", "e")
        assert.is_true(not p or p.via ~= "move", AV.json(p))
        local x = AV.reach_one("s", "e", AV.reach_ctx("s"), true, true)
        assert.is_nil(x.after_move)
        assert.truthy(tostring(x.after_move_why):find("Single Minded", 1, true), AV.json(x))
        assert.is_true(p == nil or p.via == "charge", tostring(why))
    end)

    it("C5b. a target in reach now: its AP plus the free attack", function()
        card_unit("s", "player1", { 0, 1, 0 }, UNCAGED)
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR)
        local AV = view("player1")
        local p = AV.attack_plan("s", "e")
        assert.truthy(p, "PRECONDITION: in melee reach")
        assert.are.equal("now", p.via)
        assert.are.equal(3, p.n)
    end)

    -- coordinator correction (December 2026 FAQ, SINGLE MINDED: "such as a charge or a shift? A: No."): the engine's
    -- menu gate refuses a charge; the view never plans one
    it("C5d. a target a charge would reach: no charge planned, matching the engine's gate", function()
        card_unit("s", "player1", { 0, 1, 0 }, UNCAGED)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        activate("s")
        local gate, kind = Phases.action_gate_refusal("s", "charge")
        assert.are.equal("sm_forbidden", kind, tostring(gate))
        local AV = view("player1")
        local x = AV.reach_one("s", "e", AV.reach_ctx("s"), true, true)
        assert.is_nil(x.charge, AV.json(x))
        assert.truthy(tostring(x.charge_why):find("Single Minded", 1, true), AV.json(x))
        local p = AV.attack_plan("s", "e")
        assert.is_nil(p, AV.json(p))
        assert.is_nil(tostring(x.why):find("a charge reaches it", 1, true), tostring(x.why))
    end)

    it("C5e. a unit not active: no charge either", function()
        card_unit("s", "player1", { 0, 1, 0 }, UNCAGED)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        local AV = view("player1")
        local x = AV.reach_one("s", "e", AV.reach_ctx("s"), true, true)
        assert.is_nil(x.charge, AV.json(x))
        assert.is_nil(AV.attack_plan("s", "e"))
    end)

    it("C5c. control: a unit without Single Minded keeps its after-a-move plan", function()
        card_unit("s", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 4 }, MASHR)
        local AV = view("player1")
        local x = AV.reach_one("s", "e", AV.reach_ctx("s"), true, true)
        assert.truthy(x.after_move, AV.json(x))
    end)
end)

describe("S292 C4: Dreadheart's Presence (cannot attack this activation)", function()
    before_each(fresh)
    after_each(teardown)

    -- 025_p2: "Charge attack failed: cannot attack this activation" right after the charge's move
    it("C4. the active unit under it has no attack plan; the reason names it", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR)
        activate("m")
        local AV = view("player1")
        assert.truthy(AV.attack_plan("m", "e"), "PRECONDITION: an attack now")
        State.current_activation.cannot_attack = true
        local AV2 = view("player1")
        local p, why = AV2.attack_plan("m", "e")
        assert.is_nil(p)
        assert.truthy(tostring(why):find("Dreadheart's Presence", 1, true), tostring(why))
    end)
end)

describe("S292 C1-i: activation effects armed on a target count only for the activation in progress", function()
    before_each(fresh)
    after_each(teardown)

    -- 072_p2: Writhing Pain's Frailty 2 counted for units attacking in later activations ("mean 3.1 -> 5.2")
    it("C1-i. Frailty 2 on the target: the active unit's profile has it, a later unit's does not", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("b", "player1", { 3.4, 1, 0 }, MASHR)
        card_unit("t", "player2", { 1.7, 1, 0 }, MASHR)
        activate("a")
        local AV = view("player1")
        local base_b = AV.profile_at("b", "t", { via = "now", kind = "melee" })
        local base_a = AV.profile_at("a", "t", { via = "now", kind = "melee" })
        assert.truthy(base_b and base_a, "PRECONDITION: both can attack now")
        State.activation_spell_effects =
            { { kind = "apply_frailty", sid = "x", data = { target_id = "t", frailty_level = 2 } } }
        local pa = AV.profile_at("a", "t", { via = "now", kind = "melee" })
        local pb = AV.profile_at("b", "t", { via = "now", kind = "melee" })
        assert.are.equal(base_a.dmg.hit + 2, pa.dmg.hit)
        assert.are.equal(base_b.dmg.hit, pb.dmg.hit)
        assert.are.equal(1, #State.activation_spell_effects, "put back")
    end)
end)

describe("S292 C13: Death's Call in the shown-spells exposure line", function()
    before_each(fresh)
    after_each(teardown)

    -- 027_p1: "exposed to the enemy's shown spells ... LETHAL on M2 (hp 1)" listed only Brutal Outburst
    it("C13. a seen Death's Call: 3 to every non-Fallen unit, LETHAL on a 1-hp one", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 1)
        card_unit("e", "player2", { 10, 1, 10 }, MASHR)
        State.players.player2.discard = { "Death's Call" }
        State.players.player2.echo = 20
        local AV = view("player1")
        local lines = AV.spell_exposure("player2") or {}
        local all = table.concat(lines, " | ")
        assert.truthy(all:find("Death's Call", 1, true), all)
        assert.truthy(all:find("LETHAL on " .. AV.code("m"), 1, true), all)
    end)
end)

describe("S292 D10: a controlled enemy carrier's defeat price", function()
    before_each(fresh)
    after_each(teardown)

    it("D10. under Entrap the Mind the true owner pays and its opponent gains", function()
        card_unit("e", "player1", { 0, 1, 0 }, MASHR)
        State.units.e._entrapped_true_owner = "player2"
        local AV = view("player1")
        local g, l = AV.entrap_sides(State.units.e, "player1")
        assert.are.equal("you", g)
        assert.are.equal("the enemy", l)
        State.units.e._entrapped_true_owner = nil
        g, l = AV.entrap_sides(State.units.e, "player1")
        assert.are.equal("the enemy", g)
        assert.are.equal("you", l)
    end)
end)

describe("S292 D14: an attack a spell makes a unit perform names the card and the unit", function()
    before_each(fresh)
    after_each(teardown)

    it("D14. Trial of Stone's swing: '<card>'s attack by <unit>'", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("t", "player2", { 1.7, 1, 0 }, MASHR)
        local AV = view("player1")
        local s = AV.damage_source(
            { source = "spell", spell_attack = true, source_unit_id = "a", card_name = "Trial of Stone" },
            "t",
            3
        )
        assert.are.equal("Trial of Stone's attack by \1a\1 (Mashr)", s)
        assert.are.equal(
            "a spell (Trial of Stone)",
            AV.damage_source({ source = "spell", card_name = "Trial of Stone" }, "t", 3)
        )
    end)
end)

describe("S292 C1-c / LETHAL: what a shot draws, on the shot rows", function()
    before_each(fresh)
    after_each(teardown)

    -- 033_p2: "kill 100%" for an engaged shooter whose free hit could kill it first
    it("C1-c. an engaged shooter's row carries the free hit it draws", function()
        card_unit("s", "player1", { 0, 1, 0 }, "Deadeye Archer", 1)
        card_unit("e", "player2", { 1.7, 1, 0 }, MASHR)
        card_unit("f", "player2", { 0, 1, 6 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local ids = {}
        for uid in pairs(State.units) do
            ids[#ids + 1] = uid
        end
        table.sort(ids)
        local rows = AV.shot_rows("player1", ids)
        local seen = false
        for _, r in ipairs(rows) do
            if r.target == AV.code("f") and r.kind == "ranged" then
                seen = true
                assert.truthy(
                    tostring(r.draws):find("draws a free hit first from " .. AV.code("e"), 1, true),
                    AV.json(r)
                )
                assert.is_true(r.draws_lethal)
            end
        end
        assert.is_true(seen, "PRECONDITION: a shot on f: " .. AV.json(rows))
        local g = AV.gains("player1", ids, rows)
        assert.truthy(g[1] and g[1].draws ~= nil, AV.json(g))
    end)
end)

describe("S292 C1-a LETHAL: the attacker's own absorbers named with the flag", function()
    before_each(fresh)
    after_each(teardown)

    -- 011_p2: "LETHAL if all land as hits" beside the attacker's own Herald (Protection)
    it("LETHAL. an engaged shooter on 1 hp with a Protection ally nearby", function()
        card_unit("s", "player1", { 0, 1, 0 }, "Deadeye Archer", 1)
        card_unit("h", "player1", { -1.7, 1, 0 }, "Akhenzan Shieldmage")
        card_unit("e", "player2", { 1.7, 1, 0 }, MASHR)
        card_unit("f", "player2", { 0, 1, 6 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local ans = AV.attack_answers("s", "f", "ranged")
        assert.truthy(ans and ans.lethal, AV.json(ans))
        assert.truthy(
            ans.text:find("LETHAL if all land as hits and " .. AV.code("h") .. " absorbs none of them", 1, true),
            ans.text
        )
    end)
end)

describe("S292 C1-b: a free move then a multi-attack skill", function()
    before_each(fresh)
    after_each(teardown)

    -- 004_p2 / 005_p2 / 032_p1: Dash then Onslaught read "melee x2 after a move"
    it("C1-b. the active unit with its free move open: Onslaught counted from where the move ends", function()
        card_unit("b", "player1", { 0, 1, 0 }, "Astaris Battlemaster")
        card_unit("e", "player2", { 0, 1, 4 }, MASHR)
        activate("b")
        stub(Actions, "has_free_move", function()
            return true
        end)
        local AV = view("player1")
        local p = AV.attack_plan("b", "e")
        assert.truthy(p and p.via == "move", AV.json(p))
        assert.are.equal("Onslaught", p.skill, AV.json(p))
        assert.is_true(p.n >= 3, AV.json(p))
    end)
end)

describe("S292 C1-h / C2: the kill plan's Frailty card on a Spell Immunity target, and its assumptions", function()
    before_each(fresh)
    after_each(teardown)

    -- 073_p2 / 074_p1: Writhing Pain's figure counted on a Spell Immunity target
    it("C1-h. the Frailty card names the immunity and its figure is the one if it does not ignore it", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("g", "player2", { 0, 1, 2.2 }, "Gateway Guardian", 3)
        activate("m")
        State.players.player1.hand = { "Writhing Pain" }
        local AV = view("player1")
        local kp = AV.kill_plan("g")
        local text = type(kp) == "table" and kp.text or tostring(kp)
        assert.truthy(text:find("Writhing Pain", 1, true), text)
        assert.truthy(text:find("if it does not ignore it", 1, true), text)
        assert.truthy(text:find("it has Spell Immunity: it may ignore it", 1, true), text)
        -- C2 (096_p1): the assumptions beside the figures, on every plan's head
        assert.truthy(text:find("(cumulative kill: the steps in this order", 1, true), text)
    end)
end)

-- ===========================================================================
-- Verifier additions (V_mutation.md): view fixes the mutation run found with no regression cover.
-- ===========================================================================
describe("S292 verifier: Martyr's Vexillum absorber conditions (C1-a)", function()
    before_each(fresh)
    after_each(teardown)

    it("only an own ally within 3 inches, standing, never the target itself", function()
        card_unit("t", "player2", { 0, 1, 0 }, MASHR)
        card_unit("b", "player2", { 5.0, 1, 0 }, MASHR)
        card_unit("m", "player1", { -1.6, 1, 0 }, MASHR)
        local AV = view("player1")
        State.units.b.attachments = { "Martyr's Vexillum" }
        assert.is_false(Movement.is_within("b", "t", 3), "PRECONDITION: beyond 3 inches")
        assert.is_true(Movement.is_within("b", "t", 6), "PRECONDITION: within 6 inches")
        assert.are.equal(0, #AV.protection_absorbers("t"), "beyond 3 inches")
        State.units.b.position = { 3.5, 1, 0 }
        assert.are.equal(1, #AV.protection_absorbers("t"), "control: within 3 inches, standing")
        State.units.b.health = 0
        assert.are.equal(0, #AV.protection_absorbers("t"), "a bearer at 0 health")
        State.units.b.health = 6
        State.units.b.attachments = {}
        State.units.m.attachments = { "Martyr's Vexillum" }
        assert.is_true(Movement.is_within("m", "t", 3), "PRECONDITION: the enemy bearer within 3 inches")
        assert.are.equal(0, #AV.protection_absorbers("t"), "an enemy bearer")
        State.units.m.attachments = {}
        State.units.t.attachments = { "Martyr's Vexillum" }
        assert.are.equal(0, #AV.protection_absorbers("t"), "the target's own Vexillum")
    end)
end)

describe("S292 verifier: Single Minded gates outside reach_one (C5)", function()
    before_each(fresh)
    after_each(teardown)

    it("attacks_n: none after a move or by a charge, its AP plus the free attack now", function()
        local AV = view("player1")
        local c = { ap = 2, sm = true, sm_free = true, r = {} }
        assert.are.equal(0, AV.attacks_n(c, "move", "melee"))
        assert.are.equal(0, AV.attacks_n(c, "charge", "melee"))
        assert.are.equal(3, AV.attacks_n(c, "now", "melee"))
    end)

    it("odds: no 'as a charge' profile for a Single Minded unit (control: a unit without it gets one)", function()
        card_unit("n", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        local AV = view("player1")
        local o = AV.odds("n", "e")
        local text = type(o) == "table" and o.text or tostring(o)
        assert.truthy(text:find("as a charge", 1, true), "PRECONDITION: " .. text)
        State.units.n = nil
        card_unit("s", "player1", { 0, 1, 0 }, UNCAGED)
        local AV2 = view("player1")
        local o2 = AV2.odds("s", "e")
        local text2 = type(o2) == "table" and o2.text or tostring(o2)
        assert.is_nil(text2:find("as a charge", 1, true), text2)
    end)

    it("progress_facts: no shift alternative for an engaged Single Minded unit (control: one without it)", function()
        card_unit("n", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local f = AV.progress_facts("n", { 1, 1.1, -1 }, { 6, -6 })
        assert.truthy(f and f.shift_alt, "PRECONDITION: an engaged unit gets a shift line")
        State.units.n = nil
        card_unit("s", "player1", { 0, 1, 0 }, UNCAGED)
        Engagement.update()
        local AV2 = view("player1")
        local f2 = AV2.progress_facts("s", { 1, 1.1, -1 }, { 6, -6 })
        assert.is_nil(f2 and f2.shift_alt, AV2.json(f2))
    end)
end)

describe("S292 verifier: plan_first carries the planned point's own stops (V6)", function()
    before_each(fresh)
    after_each(teardown)

    it("a stop judged at plan_first's point rides on plan_first", function()
        State.husks = { husk_1 = { position = { 0, 1, 9.37 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { -6, 1, 4 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.husk_reach = function()
            return {
                could = true,
                via = { moves = 2, first = { x = -4.1, z = 3 }, first_exact = { x = -4.123, z = 3.004 } },
            }
        end
        local real = AV.move_stops
        AV.move_stops = function(uid, p, o)
            if math.abs(p[1] + 4.123) < 0.01 and math.abs(p[3] - 3.004) < 0.01 then
                return { { text = "VERIFIER STOP AT THE PLANNED POINT", kind = "hazard" } }, {}
            end
            return real(uid, p, o)
        end
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1" })
        assert.truthy(res.plan_first, AV.json(res))
        local st = res.plan_first.stops
        assert.are.equal("VERIFIER STOP AT THE PLANNED POINT", st and st[1] and st[1].text, AV.json(res.plan_first))
    end)
end)

describe("S292 verifier: exposure_stop never picks the unplayed next part (X1)", function()
    before_each(fresh)
    after_each(teardown)

    it("now over the bar and next higher, no_next_round: the stop is on this round", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        local AV = view("player1")
        local here = { hp = 6, now = { pkill = 0, mean = 0 }, next = { pkill = 0, mean = 0 }, text = "here" }
        local land = {
            hp = 6,
            now = { pkill = 0.5, mean = 8 },
            next = { pkill = 0.95, mean = 9 },
            text = "EXPOSURE M1 at (1,1)",
            no_next_round = 4,
        }
        AV.exposure = function(_, x)
            return x and land or here
        end
        local st = AV.exposure_stop("m", { 1, 1.1, 1 }, 0, { kind = "move" })
        assert.truthy(st, "the round now stops")
        assert.truthy(st.text:find("this round", 1, true), st.text)
        assert.is_nil(st.text:find("next round", 1, true), st.text)
    end)
end)

describe("S292 verifier: the win-by-defeats floor holds for a pair too (C8)", function()
    before_each(fresh)
    after_each(teardown)

    it("a pair one of whose attacks this round is under the floor is no win line", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        -- S311 (triage6 E7): 2 health each, so M1's attack split between the two (one each) is above the floor too
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR, 2)
        card_unit("f", "player2", { 1.7, 1, 0 }, MASHR, 2)
        activate("m")
        State.players.player1.mastery, State.players.player2.mastery = 36, 10
        local AV = view("player1")
        local ids = { "e", "f", "m" }
        local rows = AV.shot_rows("player1", ids)
        for _, r in ipairs(rows) do
            r.kill = 50
        end
        local w = AV.win_defeats("player1", ids, rows)
        assert.truthy(w and w.pairs == 1 and w.singles == 0, "PRECONDITION: only the pair wins")
        for _, r in ipairs(rows) do
            if r.target == AV.code("f") then
                r.kill = 2
            end
        end
        assert.is_nil(AV.win_defeats("player1", ids, rows))
    end)
end)

describe("S292 verifier: the odds PROTECTION line for a Vexillum-only absorber (X5)", function()
    before_each(fresh)
    after_each(teardown)

    it("says the Vexillum takes every hit, never 'N hits per activation'", function()
        card_unit("t", "player2", { 0, 1, 0 }, MASHR, 3)
        card_unit("b", "player2", { 3.5, 1, 0 }, MASHR)
        card_unit("m", "player1", { -1.6, 1, 0 }, MASHR)
        State.units.b.attachments = { "Martyr's Vexillum" }
        local AV = view("player1")
        local o = AV.odds("m", "t")
        local text = type(o) == "table" and o.text or tostring(o)
        assert.truthy(text:find("(Martyr's Vexillum: every hit;", 1, true), text)
        assert.is_nil(text:find("hits per activation", 1, true), text)
    end)
end)
