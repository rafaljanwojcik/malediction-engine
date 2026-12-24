-- S292 (the 72-game ring, areas E / A / F, owner rulings of 2026-12-24; faults72/verify/EH.md, A.md, F.md): the
-- halves in lua/agent_view.lua. Every fixture unit is a REAL CARD_DB row; the trail each case comes from is cited.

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

local UNCAGED = "Uncaged Experiment" -- Single Minded
local SIGRITH = "Sigrith Andravos" -- Heal 3

local function opts_of(AV, d, pk)
    return AV.options({ pk = pk or "player1", kind = "decision", decision = d }) or {}
end

describe("S292 E4: a capped granted move ('moves up to 3 inches')", function()
    before_each(fresh)
    after_each(teardown)

    -- 036_p1: Relentless Surge credited a full SPD move
    it("E4. the text reads as a move capped at 3", function()
        local AV = view("player1")
        local k, n, cap = AV.text_kind(SKILL_DB["Relentless Surge"].levels[1])
        assert.are.equal("move", k)
        assert.is_nil(n)
        assert.are.equal(3, cap)
        local k2, _, cap2 = AV.text_kind("that ally performs a move")
        assert.are.equal("move", k2)
        assert.is_nil(cap2)
    end)
end)

describe("S292 E1: deck-clock facts and stops for drawing spells", function()
    before_each(fresh)
    after_each(teardown)

    -- 084_p2 #99: "cast Chaotic Bargain" with no option text; 034_p1: a stated deck fact never stopped a plan
    it("E1c. Chaotic Bargain: the draw's fact, and a stop when it leaves the seat short alone", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 10, 1, 10 }, MASHR)
        local AV = view("player1")
        local f, st = AV.cast_deck_fact("player1", "Chaotic Bargain")
        assert.truthy(f and f:find("casting it draws 2 cards off your deck (3 -> 1)", 1, true), tostring(f))
        assert.truthy(f:find("moves from R5 to R4", 1, true), f)
        assert.truthy(st and st[1] and st[1].kind == "deck", AV.json(st))
        assert.truthy(st[1].text:find("short alone", 1, true), st[1].text)
        -- control: the enemy short first even after the draw: the clock moves, no stop (not short alone)
        State.players.player1.deck =
            { "Healing Light", "Healing Light", "Healing Light", "Healing Light", "Healing Light" }
        State.players.player2.deck = {}
        local f2, st2 = AV.cast_deck_fact("player1", "Chaotic Bargain")
        assert.truthy(f2 and f2:find("moves from R6 to R5", 1, true), tostring(f2))
        assert.is_nil(st2)
    end)

    it("E1 (unreported): a draw at deck 0 says it loses at once", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        State.players.player1.deck = {}
        local AV = view("player1")
        local f = AV.deck_take_fact("player1", 1, nil, true)
        assert.truthy(f and f:find("drawing 1 now loses the game at once", 1, true), tostring(f))
        -- a search (not a draw) keeps the old wording
        local f2 = AV.deck_take_fact("player1", 1)
        assert.is_nil(f2:find("loses the game", 1, true), f2)
    end)
end)

describe("S292 E3a: no next round when the next Refresh ends the game", function()
    before_each(fresh)
    after_each(teardown)

    it("E3a. a seat whose deck cannot complete the next Refresh: AB.no_next_round", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        assert.is_nil(AV.no_next_round(), "3 cards each: R5 first short")
        State.players.player2.deck = { "Healing Light" }
        assert.are.equal(4, AV.no_next_round())
    end)
end)

describe("S292 E9: BID FACTS list every revealed enemy bid", function()
    before_each(fresh)
    after_each(teardown)

    it("E9. two revealed bids: both, in order, with round and role", function()
        local AV = view("player1")
        AV.bids = AV.bids or {}
        AV.bids.player2 = {
            { round = 1, card = "Mashr", cost = 2, role = "setup" },
            { round = 3, card = "Healing Light", cost = 1, role = "holder" },
        }
        local s = AV.bid_facts("player1")
        s = type(s) == "table" and table.concat(s, "; ") or tostring(s)
        assert.truthy(
            s:find("the enemy's revealed bids in order: Mashr (2, R1, setup); Healing Light (1, R3, holder)", 1, true),
            s
        )
    end)
end)

describe("S292 A7 / A27: fixed answer labels", function()
    before_each(fresh)
    after_each(teardown)

    -- 020_p1: "1=immune | 2=do not ignore", then "1=ignore", then 'immune' refused
    it("A7. spell_immunity: ignore / do not ignore, whatever the bot's list", function()
        card_unit("g", "player1", { 0, 1, 0 }, "Gateway Guardian")
        local AV = view("player1")
        local d =
            { type = "spell_immunity", player_key = "player1", context = { unit_id = "g", spell_name = "Twin Flames" } }
        local ls = {}
        for _, o in ipairs(opts_of(AV, d)) do
            ls[#ls + 1] = o.label
        end
        assert.are.same({ "ignore", "do not ignore" }, ls)
    end)

    -- 084_p2 #76: OPTIONS: 1={"place":"bottom"} | 2={"place":"top"}
    it("A27. deaths_whisper: words, not JSON", function()
        local AV = view("player1")
        local d = { type = "deaths_whisper", player_key = "player1", context = {} }
        local ls = {}
        for _, o in ipairs(opts_of(AV, d)) do
            ls[#ls + 1] = o.label
        end
        assert.are.same({ "keep it on top of your deck", "put it on the bottom of your deck" }, ls)
    end)
end)

describe("S292 A37: ABOUT reads the unit's own skill level", function()
    before_each(fresh)
    after_each(teardown)

    -- 008_p1 #114: "ABOUT Heal: ... recovers 2 health" for Sigrith (Heal 3)
    it("A37. Heal 3 on Sigrith", function()
        card_unit("s", "player1", { 0, 1, 0 }, SIGRITH)
        local AV = view("player1")
        assert.are.equal(3, AV.about_level("Heal", { unit_id = "s" }))
        assert.are.equal(1, AV.about_level("Heal", {}))
    end)
end)

describe("S292 A38: the action menu lists a shift where the engine takes one", function()
    before_each(fresh)
    after_each(teardown)

    local function menu(AV, uid)
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = uid } }
        State.pending_decision = d
        local ls = {}
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "shift" then
                ls[#ls + 1] = o.label
            end
        end
        return ls
    end

    it("A38. 2 AP: a shift row; a Single Minded unit: none (the engine's gate)", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR)
        activate("m")
        local AV = view("player1")
        local ls = menu(AV, "m")
        assert.are.equal(1, #ls, table.concat(ls, " | "))
        assert.truthy(ls[1]:find("shift X,Z", 1, true))
        teardown()
        fresh()
        card_unit("s", "player1", { 0, 1, 0 }, UNCAGED)
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR)
        activate("s")
        local AV2 = view("player1")
        assert.are.equal(0, #menu(AV2, "s"))
    end)
end)

describe("S292 owner rulings 2026-12-24", function()
    before_each(fresh)
    after_each(teardown)

    it("(1) Speak no Evil on an activating Single Minded enemy: its free attack stays", function()
        card_unit("s", "player2", { 0, 1, 0 }, UNCAGED)
        card_unit("m", "player2", { 4, 1, 0 }, MASHR)
        local AV = view("player1")
        local n = AV.speak_sm_note("Speak no Evil", { unit_id = "s" })
        assert.truthy(n and n:find("Single Minded's free attack included", 1, true), tostring(n))
        assert.is_nil(AV.speak_sm_note("Speak no Evil", { unit_id = "m" }))
        assert.is_nil(AV.speak_sm_note("Twin Flames", { unit_id = "s" }))
    end)

    it("(2) the Divine Retribution reason covers an attack a spell makes (Rebounding Throw)", function()
        card_unit("t", "player1", { 0, 1, 0 }, MASHR)
        card_unit("a", "player2", { 20, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.has_legacy = function(pk, name)
            return pk == "player1" and name == "Divine Retribution"
        end
        local tail = AV.retribution_tail({ source = "spell", spell_attack = true, source_unit_id = "a" }, "t")
        assert.truthy(tail:find("Divine Retribution not offered", 1, true), tail)
        assert.are.equal("", AV.retribution_tail({ source = "spell", source_unit_id = "a" }, "t"))
    end)
end)

describe("S292 E5 cause C / E6a", function()
    before_each(fresh)
    after_each(teardown)

    -- 025_p2 #127: "E1 carrier: not attackable this round" with Adrenaline Rush in hand and M7 engaged with E1
    it("E5c. a grant spell in hand and a unit in reach now: COULD with it", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR)
        State.players.player1.hand = { "Adrenaline Rush" }
        local AV = view("player1")
        local t = AV.carrier_grant_tail("player1", "e")
        assert.truthy(t:find("COULD with Adrenaline Rush", 1, true) and t:find(AV.code("m"), 1, true), t)
        State.players.player1.hand = {}
        assert.are.equal("", AV.carrier_grant_tail("player1", "e"))
    end)

    it("E6a. the claim prompt says the claimer becomes a carrier", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local d = { type = "relic_claim", player_key = "player1", context = {} }
        local s = info_of(AV, d)
        assert.truthy(s:find("the claimer becomes a RELIC carrier", 1, true), s)
    end)
end)
