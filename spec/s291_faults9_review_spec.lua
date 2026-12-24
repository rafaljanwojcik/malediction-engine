-- S291: the review of the faults of runs 10 and 11 (docs/dev/agent_bridge.md "The faults of runs 10 and 11
-- (2026-12-23)", its fix round), the halves in lua/agent_view.lua (the bridge's halves: scripts/agent_bridge/tests/
-- test_faults9_review.py). Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S291_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6
local GREED = "Tragedy of Greed" -- a Spirit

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

local RUSH = "Rush of Salvation"

local function window(def_id, att_id)
    return {
        type = "swift_reaction",
        player_key = "player1",
        context = {
            window_type = "attack_declared",
            available_swifts = { RUSH },
            trigger_context = { attacker_id = att_id, target_id = def_id },
        },
    }
end

local function rush_row(opts)
    for _, o in ipairs(opts or {}) do
        if o.card == RUSH then
            return o
        end
    end
    return nil
end

describe("S291 item 1: Rush of Salvation is hidden only on proof", function()
    before_each(fresh)
    after_each(teardown)

    local T = function(x)
        return Movement.to_tts(x)
    end

    local function blk(guid, x0, z0, x1, z1)
        local p = { { T(x0), T(z0) }, { T(x1), T(z0) }, { T(x1), T(z1) }, { T(x0), T(z1) } }
        Terrain.register_terrain({
            guid = guid,
            card_name = "Astarian Pathways",
            position = { T((x0 + x1) / 2), 0, T((z0 + z1) / 2) },
            footprint = Geometry.make_footprint({ p }, { T((x0 + x1) / 2), T((z0 + z1) / 2) }, 0),
            regions = { { kind = "short", polygon = p } },
            skills = {},
        })
    end

    -- the reviewer's probe R1: short blocks close round the defender leave a gap the rings (0.3" and 0.75" out) and
    -- the engine's 10-point sample miss; the drop's own test accepts points 0.86" to 0.95" out
    local function r1_board()
        card_unit("d", "player1", { 0, 1, 0 }, MASHR)
        local rd = Movement.base_radius_of(State.units.d)
        local H = rd + 0.85
        blk("n", -H, rd, H, H)
        blk("s", -H, -H, H, -rd)
        blk("w", -H, -rd, -rd, rd)
        blk("e", rd, -rd, H, rd)
        local ang = math.rad(60)
        card_unit("a", "player1", { T(4 * math.cos(ang)), 1, T(4 * math.sin(ang)) }, MASHR)
        local ra = Movement.base_radius_of(State.units.a)
        local Rk = rd + ra + 1.0
        local kx, kz = Rk * math.cos(ang), Rk * math.sin(ang)
        blk("k", kx - 0.3, kz - 0.3, kx + 0.3, kz + 0.3)
        card_unit("e", "player2", { T(8), 1, T(-8) }, MASHR)
        return rd, ra
    end

    it("1a. no point found, none proven out (R1): the cast is listed and says the probe found no point", function()
        local rd, ra = r1_board()
        local tc = { attacker_id = "e", target_id = "d" }
        local legal = 0
        for deg = 0, 359, 5 do
            for _, gap in ipairs({ 0.86, 0.9, 0.95 }) do
                local R = rd + ra + gap
                local p = { T(R * math.cos(math.rad(deg))), 1.1, T(R * math.sin(math.rad(deg))) }
                if Spells._rush_point_ok("a", p, tc) then
                    legal = legal + 1
                end
            end
        end
        assert.is_true(legal > 0, "PRECONDITION: the drop's own test accepts some point")
        local AV = view("player1")
        assert.is_nil(AV.rush_reach("a", tc, "player1", 12), "PRECONDITION: the view's probe finds none")
        assert.is_false(AV.rush_ally_out("a", tc, "player1"), "PRECONDITION: the ally is not proven out")
        State.players.player1.hand = { RUSH }
        local d = window("d", "e")
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local row = rush_row(opts)
        assert.is_table(row, labels(opts))
        assert.truthy(
            row.text:find("the view's probe found no landing point nearby " .. AV.code("d"), 1, true),
            row.text
        )
        assert.truthy(row.text:find("the cast is legal and the drop's full search decides", 1, true), row.text)
        assert.is_nil(info_of(AV, d):find("NOT LISTED", 1, true))
    end)

    it("1b. every ally proven out by distance: not listed (the card's own ally check)", function()
        card_unit("d", "player1", { 0, 1, 0 }, MASHR)
        card_unit("a", "player1", { 30, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        local AV = view("player1")
        local tc = { attacker_id = "e", target_id = "d" }
        assert.is_true(AV.rush_ally_out("a", tc, "player1"))
        State.players.player1.hand = { RUSH }
        local d = window("d", "e")
        assert.is_nil(rush_row(AV.options({ pk = "player1", kind = "decision", decision = d })))
        local info = info_of(AV, d)
        assert.truthy(
            info:find("NOT LISTED", 1, true) and info:find("the card's own ally check refuses", 1, true),
            info
        )
    end)

    it("1c. an ally boxed in by bases (Spells._rush_enclosed): proven out, not listed", function()
        card_unit("d", "player1", { 0, 1, 0 }, MASHR)
        card_unit("a", "player1", { T(5), 1, 0 }, MASHR)
        local r = Movement.base_radius_of(State.units.a)
        local ring = 2 * r + 0.05
        for k = 0, 5 do
            local an = k * math.pi / 3
            card_unit("r" .. k, "player2", { T(5 + ring * math.cos(an)), 1, T(ring * math.sin(an)) }, MASHR)
        end
        card_unit("e", "player2", { T(-8), 1, T(8) }, MASHR)
        assert.is_true(Spells._rush_enclosed("a", "d"), "PRECONDITION: the engine's proof holds")
        local AV = view("player1")
        local tc = { attacker_id = "e", target_id = "d" }
        assert.is_true(AV.rush_ally_out("a", tc, "player1"))
        State.players.player1.hand = { RUSH }
        local d = window("d", "e")
        assert.is_nil(rush_row(AV.options({ pk = "player1", kind = "decision", decision = d })))
    end)

    it("1d. control: one ally proven out, another only unfound: listed", function()
        r1_board()
        card_unit("far", "player1", { 30, 1, 0 }, MASHR)
        local AV = view("player1")
        State.players.player1.hand = { RUSH }
        local hide, note = AV.rush_none_lands(window("d", "e").context, "player1")
        assert.is_nil(hide)
        assert.is_string(note)
    end)

    it("1e. (review L15) the probe failing proves nothing: listed with no note", function()
        card_unit("d", "player1", { 0, 1, 0 }, MASHR)
        card_unit("a", "player1", { 30, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        local AV = view("player1")
        stub(AV, "rush_reach", function()
            error("probe failed")
        end)
        local hide, note = AV.rush_none_lands(window("d", "e").context, "player1")
        assert.is_nil(hide)
        assert.is_nil(note)
    end)

    it("1f. the ally check failing proves nothing: listed, with the probe's note", function()
        card_unit("d", "player1", { 0, 1, 0 }, MASHR)
        card_unit("a", "player1", { 30, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        local slot = Spells.DEFINITIONS[RUSH].target_slots[1]
        stub(slot, "candidate_filter", function()
            error("filter failed")
        end)
        local AV = view("player1")
        local hide, note = AV.rush_none_lands(window("d", "e").context, "player1")
        assert.is_nil(hide)
        assert.is_string(note)
    end)
end)

describe("S291 item 2: the swifts with no reaction window, as the engine counts them", function()
    it("AB.QUIET_SWIFTS is every swift SpellsSwift.is_reaction_only calls false, and only those", function()
        dofile(VIEW_FILE)
        local engine = {}
        local n = 0
        for name, def in pairs(Spells.DEFINITIONS) do
            local card = CARD_DB[name]
            local swift = (type(def) == "table" and def.spell_type == "swift") or (card and card.card_type == "swift")
            if swift and not SpellsSwift.is_reaction_only(name) then
                engine[name] = true
                n = n + 1
            end
        end
        local table_n = 0
        for name in pairs(AgentView.QUIET_SWIFTS) do
            table_n = table_n + 1
            assert.is_true(engine[name] == true, name .. " is in AB.QUIET_SWIFTS but has a reaction window")
        end
        for name in pairs(engine) do
            assert.is_true(AgentView.QUIET_SWIFTS[name] == true, name .. " has no reaction window: add it")
        end
        assert.are.equal(9, n)
        assert.are.equal(n, table_n)
        rawset(_G, "AgentView", nil)
        rawset(_G, "AgentSnapshot", nil)
    end)
end)

describe("S291 item 6: the behind words read RACE's figures with a defeat pending", function()
    before_each(fresh)
    after_each(teardown)

    local function board(pending)
        card_unit("w", "player1", { 0, 1, 0 }, GREED, 0)
        card_unit("e", "player2", { 3, 1, 0 }, MASHR)
        card_unit("m", "player1", { -3, 1, 0 }, MASHR)
        State.players.player1.mastery = 25
        State.players.player2.mastery = 29
        local AV = view("player1")
        for _, u in ipairs({ "w", "e", "m" }) do
            AV.code(u)
        end
        if pending then
            State.current_activation = {
                unit_id = "w",
                skill_usage = {},
                ap_remaining = 2,
                granted_actions = { { last_wail = true, unit_id = "w", allow_charge = true, ap_budget = 2 } },
            }
            Legacies._last_wail_active = true
        end
        return AV
    end

    -- the reviewer's probe P2: RACE 25 / 32 with a Last Wail pending, the words "behind on mastery, 25 to 29"
    it("6a. a Last Wail pending: RACE's 25 to 32, said so, with the score now", function()
        local AV = board(true)
        local r = AV.race("player1", { "e", "m", "w" }, {})
        assert.are.equal(32, r.opp.mastery, "PRECONDITION: RACE counts the pending defeat")
        local tail = " (with the pending defeats counted, as in RACE; now 25 to 29)"
        local words = AV.losing_risk_words("m", { kind = "charge" })
        assert.truthy(words:find("You are behind on mastery, 25 to 32" .. tail .. ";", 1, true), words)
        assert.are.equal("You are behind on mastery, 25 to 32" .. tail .. ".", AV.behind_words("player1"))
    end)

    it("6b. control: no defeat pending: the score now, as before", function()
        local AV = board(false)
        local words = AV.losing_risk_words("m", { kind = "charge" })
        assert.truthy(words:find("You are behind on mastery, 25 to 29; this risk", 1, true), words)
        assert.are.equal("You are behind on mastery, 25 to 29.", AV.behind_words("player1"))
    end)
end)

describe("S291 item 7: YOUR WIN BY DEFEATS when no listed defeat can be attacked this round", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m1", "player1", { 0, 1, 0 }, MASHR)
        card_unit("s", "player2", { 0, 1, 20 }, POLINORE)
        local AV = view("player1")
        AV.code("m1")
        AV.code("s")
        State.players.player1.mastery = 30
        return AV, { me = { mastery = 30, claims = {} }, opp = { mastery = 0, claims = {} } }
    end

    -- the reviewer's probe P1: S189 lists the single ("(E1 not attackable this round)"); the heading read as a win now
    it("7a. the only defeat not attackable this round: S189's line, a heading for a later round", function()
        local AV, race = board()
        local w = AV.win_defeats("player1", { "m1", "s" }, {}, race)
        assert.truthy(w and w.text:find(AV.code("s") .. " not attackable this round", 1, true), w and w.text)
        assert.truthy(
            w.text:find(
                "^!!! YOUR WIN BY DEFEATS IN A LATER ROUND %(none of these can be attacked this round%): you 30/40"
            ),
            w.text
        )
    end)

    it("7c. control: a pair whose attacks are this round: the heading as before", function()
        card_unit("m1", "player1", { 0, 1, 0 }, MASHR)
        card_unit("m2", "player1", { 2, 1, 0 }, MASHR)
        card_unit("e1", "player2", { 0, 1, 1.6 }, MASHR)
        card_unit("e2", "player2", { 2, 1, 1.6 }, MASHR)
        local AV = view("player1")
        for _, u in ipairs({ "m1", "m2", "e1", "e2" }) do
            AV.code(u)
        end
        local w1 = AV.defeat_worth("e1").worth
        assert.is_true(w1 > 0, "PRECONDITION: a defeat worth mastery")
        State.players.player1.mastery = 40 - 2 * w1
        local race = { me = { mastery = 40 - 2 * w1, claims = {} }, opp = { mastery = 0, claims = {} } }
        local rows = {
            { target = AV.code("e1"), unit = AV.code("m1"), kill = 50, mean = 3, via = "now" },
            { target = AV.code("e2"), unit = AV.code("m2"), kill = 50, mean = 3, via = "now" },
        }
        local w = AV.win_defeats("player1", { "e1", "e2", "m1", "m2" }, rows, race)
        assert.is_table(w)
        assert.are.equal(0, w.singles, w.text)
        assert.are.equal(1, w.pairs, w.text)
        assert.truthy(w.text:find("^!!! YOUR WIN BY DEFEATS: "), w.text)
    end)

    it("7b. control: the defeat attackable this round: the heading as before", function()
        local AV, race = board()
        local rows = { { target = AV.code("s"), unit = AV.code("m1"), kill = 40, mean = 3, via = "now" } }
        local w = AV.win_defeats("player1", { "m1", "s" }, rows, race)
        assert.truthy(w and w.text:find("^!!! YOUR WIN BY DEFEATS: you 30/40"), w and w.text)
    end)
end)

describe("S291 item 9: the small nits", function()
    before_each(fresh)
    after_each(teardown)

    local function piece(region)
        local fp = { { -3, -5 }, { 7, -5 }, { 7, 5 }, { -3, 5 } }
        Terrain.register_terrain({
            guid = "ap",
            card_name = "Astarian Pathways",
            position = { 2, 0, 0 },
            footprint = Geometry.make_footprint({ fp }, { 2, 0 }, 0),
            regions = { { kind = "tall", polygon = region or fp } },
            skills = {},
        })
    end

    it("9a. a block that is the whole piece: no 'not the whole piece' tail", function()
        piece()
        local AV = view("player1")
        local w = AV.obstacle_words(4, 0, 0.6, "x")
        assert.truthy(w:find("overlaps the tall block @(2,0) r", 1, true), w)
        assert.is_nil(w:find("not the whole piece", 1, true), w)
    end)

    it("9a control. a block smaller than the piece keeps the tail", function()
        piece({ { 3.5, -1 }, { 4.5, -1 }, { 4.5, 1 }, { 3.5, 1 } })
        local AV = view("player1")
        local w = AV.obstacle_words(4, 0, 0.6, "x")
        assert.truthy(w:find("(only its tall and short blocks are obstacles, not the whole piece)", 1, true), w)
    end)

    local function recall_row(discard1, discard2)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 15, 1, 0 }, MASHR)
        equip("m", "Ring of Time")
        State.players.player1.discard = discard1
        State.players.player2.discard = discard2
        activate("m")
        Phases._prompt_action()
        local AV = view("player1")
        local d = State.pending_decision
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.kind == "skill" and o.skill == "Spell Recall" then
                return o
            end
        end
        return nil
    end

    it("9b. one spell in both discards is one spell: the row is not changed", function()
        local row = recall_row({ "Twin Flames" }, { "Twin Flames" })
        assert.is_table(row, "PRECONDITION: a Spell Recall row")
        assert.are.equal(2, #Phases._valid_discard_spells(), "PRECONDITION: the picker lists both copies")
        assert.is_nil(row.label:find("(one of", 1, true), row.label)
    end)

    it("9b control. two names (one in both discards): one of 2", function()
        local row = recall_row({ "Twin Flames", "Liastrum Discharge" }, { "Twin Flames" })
        assert.is_table(row, "PRECONDITION: a Spell Recall row")
        assert.truthy(
            row.label:find("(one of 2 spells it can recall now: Liastrum Discharge, Twin Flames;", 1, true),
            row.label
        )
    end)
end)

describe("S291 review L9: the recover_health branch of the on-activation heal", function()
    it("only Regeneration and Bestow Regeneration heal on activation (both take the Regeneration path)", function()
        -- AB.activation_damage's `add` sends these two to the one-ability Regeneration path; its plain recover_health
        -- branch is reached by no template today, so a mutation there cannot go red. A new template here would reach
        -- it: then give it a spec.
        local names = {}
        for name, def in pairs(Templates.DEFINITIONS) do
            if
                type(def) == "table"
                and (def.type == "on_activate" or def.type == "on_activate_aura")
                and def.effect == "recover_health"
            then
                names[#names + 1] = name
            end
        end
        table.sort(names)
        assert.are.same({ "Bestow Regeneration", "Regeneration" }, names)
    end)
end)
