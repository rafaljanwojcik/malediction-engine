-- S308: the connector's information faults of the step 5 triage (24 games, triage5.md), the halves in
-- lua/agent_view.lua. Every fixture unit is a REAL CARD_DB row. Card and rules text relied on:
--   * Endgame.can_claim_relic step 5: a claim fails while an enemy is within 1" of the husk (every claim there).
--   * Relentless Surge (Storm's Eye): "Whenever you activate an ally you own, you may discard a card. If you do, that
--     ally moves up to 3 inches." (the unit keeps its AP after the move).
--   * Spell Immunity (Londriel, Spellwarden): it may ignore a spell that would affect it.
--   * Spell Recall (Ring of Time): "Play a basic or elite spell from any discard pile without spending echo."

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S308_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6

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

local function info_of(AV, d, pk)
    local s = AV.prompt_info({ pk = pk or "player1", kind = "decision", decision = d }, d, d.context or {}, {})
    return type(s) == "table" and table.concat(s, " | ") or tostring(s or "")
end

local LONDRIEL = "Londriel, Spellwarden" -- Spell Immunity
local RAIDER = "Boneclaw Raider"

local function opts_of(AV, pk)
    local d = State.pending_decision
    return AV.options({ pk = pk or "player1", kind = "decision", decision = d }) or {}, d
end

-- =====================================================================
-- Class 2 (g002p1 line 57): "'move toward husk_1 all': move 2 of 2: after this move M3 can no longer deny husk_4 ...
-- the last unit of yours that can" about a husk it could never reach this activation: the later leg's check put the
-- unit at leg 1's end with its full AP.
-- =====================================================================
describe("S308 class 2a: a later leg's deny check spends the earlier legs' moves", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        -- husk_4 west of the first leg's end (0, 6): two moves from there reach it, one does not
        State.husks = { husk_4 = { position = { -11, 1, 6 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { -12.3, 1, 6 }, MASHR) -- in husk_4's claim range: a claim to deny
        activate("m")
        return view("player1")
    end

    it("2a control. the unit really at the first leg's end with both AP: the move away is a deny stop", function()
        local AV = board()
        State.units.m.position = { 0, 1, 6 }
        Engagement.update()
        local r = AV.query({ op = "check_move", unit = "m", target = { 0, 12 } })
        assert.is_true(r.valid, AV.json(r))
        assert.is_table(r.denier_stop, "PRECONDITION: from (0,6) with 2 AP M1 denies husk_4: " .. AV.json(r))
        assert.are.equal("husk_4", r.denier_stop.husk)
    end)

    it("2a. judged from the first leg's end (its AP spent): no deny stop about husk_4", function()
        local AV = board()
        local ap0 = State.current_activation.ap
        local r = AV.query({ op = "check_move", unit = "m", target = { 0, 12 }, from = { 0, 6 } })
        assert.is_true(r.valid, AV.json(r))
        assert.is_nil(r.denier_stop, AV.json(r))
        assert.are.equal(ap0, State.current_activation.ap, "the activation is put back")
        assert.are.same({ 0, 1, 0 }, State.units.m.position)
    end)

    it("2a. 'move toward X all': the second leg's own check carries no false deny stop", function()
        local AV = board()
        State.husks.husk_1 = { position = { 0, 1, 14 }, active = true }
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.is_true(#(res.legs or {}) >= 2, AV.json(res))
        assert.is_table(res.legs[2].check, AV.json(res))
        assert.is_nil(res.legs[2].check.denier_stop, AV.json(res.legs[2].check))
    end)
end)

-- =====================================================================
-- Class 2 wording (g006p1 line 133): "M6 (charge on E8) denies E8's claim only, E5's claim unopposed" for a landing
-- 0.7" from the husk: Endgame.can_claim_relic step 5 (an enemy within 1" of the husk) stops every claim there.
-- =====================================================================
describe("S308 class 2b: an action landing within 1 inch of the husk denies every claim", function()
    before_each(fresh)
    after_each(teardown)

    local function board(lx, lz)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("m", "player1", { 14, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.3, 1, 0 }, MASHR) -- claims
        card_unit("e2", "player2", { -1.3, 1, 0 }, MASHR) -- claims too
        local AV = view("player1")
        AV.reach_spot = function()
            return nil
        end
        AV.attack_plan = function(a, t)
            if a == "m" and t == "e" then
                return { via = "move", kind = "melee", n = 1, x = lx, z = lz }
            end
            return nil
        end
        return AV
    end

    it("2b. landing 0.8 inch from the husk: every claim, never 'claim only'", function()
        local AV = board(1.3, 1.15)
        local out = AV.husk_deny("husk_1", { "e", "e2" })
        local s = table.concat(out, " | ")
        assert.truthy(s:find('M1 (move and engage E1, landing within 1" of it)', 1, true), s)
        assert.is_nil(s:find("claim only", 1, true), s)
        assert.is_nil(s:find("unopposed", 1, true), s)
    end)

    it("2b control. a landing farther than 1 inch: E1's claim only, E2 unopposed (as before)", function()
        local AV = board(2.55, 0)
        local out = AV.husk_deny("husk_1", { "e", "e2" })
        local s = table.concat(out, " | ")
        assert.truthy(s:find("M1 (move and engage E1) denies E1's claim only", 1, true), s)
        assert.truthy(s:find("E2's claim unopposed", 1, true), s)
    end)
end)

-- =====================================================================
-- Class 3a (g017p2 lines 35-38, g018p1 lines 45-47): HUSKS "in claim range after moves: M1 (through Hazardous 3)",
-- the dry walk of 'move toward husk_2 all' ended 0.07" short; two single 'move toward husk_2' reached it.
-- =====================================================================
describe("S308 class 3a: 'move toward husk_N all' aims inside claim range", function()
    before_each(fresh)
    after_each(teardown)

    local WET = {
        could = true,
        via = { moves = 2, hazard = 3, legs_exact = { { x = -2, z = 4, moved = 4.5 }, { x = 0, z = 7.6, moved = 4 } } },
    }

    local function board()
        State.husks = { husk_1 = { position = { 0, 1, 9 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, -14 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.husk_reach = function()
            return WET
        end
        -- the walk along one route, ending short of claim range
        AV.toward_all = function()
            return {
                legs = { { x = 0, z = 4, moved = 4, left = 4.2 }, { x = 0, z = 5.5, moved = 1.5, left = 2.7 } },
                x = 0,
                z = 5.5,
                left = 2.7,
                moves = 2,
                moves_left = 0,
            }
        end
        return AV
    end

    it("3a. a short walk is walked again move by move (the single move's search): it ends in claim range", function()
        local AV = board()
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.is_nil(res.husk_route, AV.json(res))
        assert.is_number(res.final_claim_rim, AV.json(res))
        assert.is_true(res.final_claim_rim <= 1.001, AV.json(res))
        assert.is_true(res.legs[2].z > 5.5, AV.json(res))
        assert.are.same({ 0, 1, 0 }, State.units.m.position)
    end)

    it("3a. when the move-by-move walk is short too, the husks line's route through Hazardous is followed", function()
        local AV = board()
        AV.toward = function()
            return { x = 0, z = 5.5, moved = 1.5, left = 2.7 }
        end
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.is_true(res.husk_route, AV.json(res))
        assert.are.equal(3, res.hazard_route)
        assert.are.equal(-2, res.legs[1].x)
        assert.is_true(res.final_claim_rim <= 1.001, AV.json(res))
    end)

    it("3a control. a walk that ends in claim range is kept as it is", function()
        local AV = board()
        AV.toward_all = function()
            return {
                legs = { { x = 0, z = 4, moved = 4, left = 4.2 }, { x = 0, z = 7.7, moved = 3.7, left = 0 } },
                x = 0,
                z = 7.7,
                left = 0,
                moves = 2,
                moves_left = 0,
            }
        end
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.is_nil(res.husk_route, AV.json(res))
        assert.are.equal(7.7, res.legs[2].z)
    end)
end)

-- =====================================================================
-- Class 3b (g005p1 lines 71-72): "3 charge E7: lands 0.9\" from husk_5", the engine's landing (Phases._charge_landing:
-- the edge pull and the base-overlap nudge) was 1.1" away.
-- =====================================================================
describe("S308 class 3b: the charge row's husk distance is from the landing the engine uses", function()
    before_each(fresh)
    after_each(teardown)

    local function charge_text()
        State.husks.h1 = { husk_id = "h1", position = { 8, 1, 2 }, active = true }
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 8, 1, 0 }, MASHR)
        activate("a")
        Phases._prompt_action()
        local AV = view("player1")
        local out = opts_of(AV)
        for _, o in ipairs(out) do
            if o.kind == "charge" and o.target == AV.code("b") then
                return tostring(o.text), o
            end
        end
        error("PRECONDITION: a charge row")
    end

    it("3b. the engine's nudge moves the landing 1 inch from the husk: the row says the farther distance", function()
        local t0 = charge_text()
        local d0 = tonumber(t0:match('lands ([%d%.]+)" from h1'))
        assert.is_number(d0, t0)
        teardown()
        fresh()
        local real = Bridge.clamp_to_no_overlap
        stub(Bridge, "clamp_to_no_overlap", function(p, s, r)
            local q, was = real(p, s, r)
            if q == nil then
                return q, was
            end
            return { q[1], q[2], q[3] - 1 }, true
        end)
        local t1, row = charge_text()
        local d1 = tonumber(t1:match('lands ([%d%.]+)" from h1'))
        assert.is_number(d1, t1)
        assert.is_true(d1 >= d0 + 0.6, t0 .. " || " .. t1 .. " || " .. tostring(row.x) .. "," .. tostring(row.z))
    end)
end)

-- =====================================================================
-- Class 4b (g013p2 line 68-71): "RELENTLESS SURGE: no enemy M1 cannot attack now comes into its reach with the 3"
-- move", then after the move the menu offered "charge E4": the unit keeps its AP after the Surge move.
-- Class 4c (g021p1): the activation-start reach check ignored the activating enemy's Surge.
-- =====================================================================
describe("S308 class 4: Relentless Surge counts a charge or a move and attack after its 3-inch move", function()
    before_each(fresh)
    after_each(teardown)

    -- the first distance (along z) at which `att` can make no attack on `tgt` (its own reach just falls short)
    local function just_out_of_reach(AV, att, tgt)
        local tz = State.units[tgt].position[3]
        for d = 4, 30, 0.25 do
            State.units[att].position = { 0, 1, tz - d }
            Engagement.update()
            AV._rc = {}
            AV._ap_memo = nil
            local plan = AV.attack_plan(att, tgt)
            if not plan then
                return d
            end
        end
        error("fixture: always in reach")
    end

    it("4b. the INFO names an enemy reached by a charge after the move", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 8 }, MASHR)
        activate("m")
        local AV = view("player1")
        just_out_of_reach(AV, "m", "e")
        assert.is_nil(AV.attack_plan("m", "e"), "PRECONDITION: no attack on E1 this activation without the move")
        State.players.player1.hand = { "Healing Light" }
        local d = { type = "relentless_surge", player_key = "player1", context = { unit_id = "m" } }
        local info = info_of(AV, d)
        assert.truthy(
            info:find("with its AP after the move it can attack what it cannot this activation", 1, true),
            info
        )
        assert.truthy(info:find("E1 melee", 1, true), info)
        assert.is_nil(info:find("nor by a charge", 1, true), info)
    end)

    it("4b control. an enemy far beyond: none, and it says the charge was checked too", function()
        card_unit("m", "player1", { 0, 1, -16 }, MASHR)
        card_unit("e", "player2", { 0, 1, 16 }, MASHR)
        activate("m")
        local AV = view("player1")
        State.players.player1.hand = { "Healing Light" }
        local d = { type = "relentless_surge", player_key = "player1", context = { unit_id = "m" } }
        local info = info_of(AV, d)
        assert.truthy(info:find("RELENTLESS SURGE: no enemy M1 cannot attack now comes into its reach", 1, true), info)
        assert.truthy(info:find("nor by a charge or a move and an attack after it", 1, true), info)
    end)

    it("4b. more than six enemies: the seventh is checked too", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        for i = 1, 6 do
            card_unit("f" .. i, "player2", { -17 + i * 2, 1, 16 }, MASHR)
        end
        card_unit("z", "player2", { 0, 1, 8 }, MASHR)
        activate("m")
        local AV = view("player1")
        just_out_of_reach(AV, "m", "z")
        State.players.player1.hand = { "Healing Light" }
        local d = { type = "relentless_surge", player_key = "player1", context = { unit_id = "m" } }
        local info = info_of(AV, d)
        assert.truthy(info:find(AV.code("z") .. " melee", 1, true), info)
    end)

    local function stakes_board(hand)
        card_unit("m", "player1", { 0, 1, 8 }, MASHR)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        State._legacy_effects = { player2 = { "Storm's Eye" } }
        State.players.player2.hand = hand
        activate("e")
        local AV = view("player1")
        local tz = 8
        for dd = 4, 30, 0.25 do
            State.units.e.position = { 0, 1, tz - dd }
            Engagement.update()
            AV._rc = {}
            AV._ap_memo = nil
            if not AV.attack_plan("e", "m") then
                break
            end
        end
        local ctx = { unit_id = "e", window_type = "enemy_activation_start" }
        local d = { type = "swift_window", player_key = "player1", context = ctx }
        return AV, d, ctx
    end

    it("4c. the activation-start reach check counts the activating enemy's Surge move", function()
        local AV, d, ctx = stakes_board({ "Healing Light" })
        assert.is_true(AV.has_legacy("player2", "Relentless Surge"), "PRECONDITION: Storm's Eye has the Surge")
        assert.is_nil(AV.attack_plan("e", "m"), "PRECONDITION: no attack on M1 without the Surge")
        local st = AV.activation_stakes(d, ctx, ctx)
        local a = st and st.activation
        assert.is_table(a, AV.json(st))
        assert.are.same({ "M1" }, a.can_attack, AV.json(a))
        assert.truthy(a.text:find("after a Relentless Surge move", 1, true), a.text)
    end)

    it("4c control. with an empty hand there is no Surge: no attack", function()
        local AV, d, ctx = stakes_board({})
        local st = AV.activation_stakes(d, ctx, ctx)
        assert.are.same({}, st.activation.can_attack, AV.json(st.activation))
    end)
end)

-- =====================================================================
-- Class 9 (g014p1 line 90): ["runefold Liastrum Discharge", "target E2"] -> "Londriel ignores Liastrum Discharge
-- (Spell Immunity)", 4 echo lost: the warning was only in the target prompt a queued plan never reads.
-- =====================================================================
describe("S308 class 9: a cast row warns when an enemy it may target has Spell Immunity", function()
    before_each(fresh)
    after_each(teardown)

    local function rows(enemy)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, enemy)
        State.players.player1.hand = { "Liastrum Discharge" }
        activate("m")
        Phases._prompt_action()
        local AV = view("player1")
        local out = opts_of(AV)
        for _, o in ipairs(out) do
            if o.kind == "spell" and o.card == "Liastrum Discharge" then
                return o, AV
            end
        end
        error("PRECONDITION: a cast row")
    end

    it("9. the spell row itself carries the warning", function()
        local o = rows(LONDRIEL)
        assert.truthy(
            tostring(o.text):find(
                "WARNING SPELL IMMUNITY: E1 (Londriel, Spellwarden) may ignore Liastrum Discharge",
                1,
                true
            ),
            tostring(o.text)
        )
        assert.is_nil(o.stops, "a warning, no stop")
    end)

    it("9 control. no Spell Immunity target: no warning", function()
        local o = rows(MASHR)
        assert.is_nil(tostring(o.text):find("SPELL IMMUNITY", 1, true), tostring(o.text))
    end)

    it("9. a Runefold row lists its card's warning", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, LONDRIEL)
        local AV = view("player1")
        local out = { { kind = "legacy", label = "runefold", cards = { "Liastrum Discharge" } } }
        AV.immunity_rows({ pk = "player1" }, { type = "action_choose_action" }, out, {})
        assert.truthy(tostring(out[1].text):find("WARNING SPELL IMMUNITY: E1", 1, true), tostring(out[1].text))
    end)

    it("9. a Runefold pick row and a Spell Recall pick row carry it", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, LONDRIEL)
        local AV = view("player1")
        local a = { { label = "x", send = { card_name = "Liastrum Discharge" } } }
        AV.immunity_rows({ pk = "player1" }, { type = "runefold_pick" }, a, {})
        assert.truthy(tostring(a[1].text):find("WARNING SPELL IMMUNITY: E1", 1, true), tostring(a[1].text))
        local b = { { label = "y", send = { choice = "Liastrum Discharge", from_player = "player1" } } }
        AV.immunity_rows({ pk = "player1" }, { type = "action_select_skill_discard_spell" }, b, {})
        assert.truthy(tostring(b[1].text):find("WARNING SPELL IMMUNITY: E1", 1, true), tostring(b[1].text))
        -- a discard prompt that is no cast is left alone
        local c = { { label = "z", send = { card_name = "Liastrum Discharge" } } }
        AV.immunity_rows({ pk = "player1" }, { type = "relentless_surge" }, c, {})
        assert.is_nil(c[1].text)
    end)
end)

-- =====================================================================
-- Item 5 (g015p2 line 79): the opponent's EVENTS printed "skill Spell Recall Twin Flames" while the recalled spell was
-- Rewrite Destiny, and the pick read "-> answered".
-- =====================================================================
describe("S308 item 5: Spell Recall's event lines name the spell really recalled", function()
    before_each(fresh)
    after_each(teardown)

    it("5. the menu row names no planned spell; the pick names the card and the pile", function()
        local AV = view("player1")
        local d1 = { type = "action_choose_action", player_key = "player2", context = {} }
        local w1 = AV.opp_answer_text(
            d1,
            "skill Spell Recall Twin Flames",
            { action = "skill", skill_name = "Spell Recall" },
            "skill Spell Recall Twin Flames"
        )
        assert.are.equal("skill Spell Recall (a spell from a discard pile)", w1)
        local d2 = { type = "action_select_skill_discard_spell", player_key = "player2", context = {} }
        local w2 = AV.opp_answer_text(d2, "generic", { choice = "Rewrite Destiny", from_player = "player1" }, "generic")
        assert.truthy(tostring(w2):find("recalls Rewrite Destiny from its opponent's discard", 1, true), tostring(w2))
    end)
end)
