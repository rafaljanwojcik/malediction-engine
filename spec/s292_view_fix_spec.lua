-- S292 fix round (review R_view V1-V14, R_drift X1/X3/X5, R_connector C1, CD.md C8): the view's fixes, each case
-- a REAL CARD_DB row and the view's real reply shape; each test failed with its fix reverted (said per test).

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

local LANCER = "Warden's Lancer" -- SPD 8

local function opts_of(AV, d, pk)
    return AV.options({ pk = pk or "player1", kind = "decision", decision = d }) or {}
end

local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection
local UNCAGED = "Uncaged Experiment" -- Single Minded
local TOTEM = "Primal Totem" -- Rally

describe("S292 fix V1: can_leave keeps the 2-inch try for SPD 7-10", function()
    before_each(fresh)
    after_each(teardown)

    -- reverted ({spd, 6, spd/3} only): can_leave false
    it("V1. an SPD 8 unit whose only exits lie between 1.9 and 2.6 inches can leave", function()
        card_unit("L", "player1", { 0, 1, 0 }, LANCER)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        local AV = view("player1")
        AV.vm = function(_, dest)
            local d = math.sqrt(dest[1] ^ 2 + dest[3] ^ 2)
            return { valid = d >= 1.9 and d <= 2.6 }
        end
        assert.is_true(AV.can_leave("L"))
    end)
end)

describe("S292 fix V2 / X5: a unit with Protection and Martyr's Vexillum", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("t", "player2", { 0, 1, 0 }, MASHR, 3)
        card_unit("b", "player2", { 1.7, 1, 0 }, SHIELDMAGE)
        card_unit("m", "player1", { -1.6, 1, 0 }, MASHR)
        State.units.b.attachments = { "Martyr's Vexillum" }
    end

    -- reverted: the kill plan read "damage past their 2*hp health"; the shot row listed b twice
    it("V2. one entry per source, its health counted once in the kill plan and the shot rows", function()
        board()
        activate("m")
        local AV = view("player1")
        local abs = AV.protection_absorbers("t")
        assert.are.equal(2, #abs, "PRECONDITION: Protection and the Vexillum")
        local hp = State.units.b.health
        local kp = AV.kill_plan("t")
        local text = type(kp) == "table" and kp.text or tostring(kp)
        assert.truthy(text:find("damage past their " .. hp .. " health", 1, true), text)
        assert.truthy(text:find("Protection ", 1, true) and text:find("Martyr's Vexillum, hp", 1, true), text)
        local seen = 0
        for _, r in ipairs(AV.shot_rows("player1", { "b", "m", "t" })) do
            if r.target == AV.code("t") then
                seen = seen + 1
                assert.are.same({ AV.code("b") }, r.absorbers)
            end
        end
        assert.is_true(seen > 0, "PRECONDITION: a shot row on t")
    end)

    -- reverted: "(N hits per activation each; ..." said of the Vexillum bearer
    it("X5. the odds PROTECTION line says the Vexillum takes every hit", function()
        board()
        local AV = view("player1")
        local o = AV.odds("m", "t")
        local text = type(o) == "table" and o.text or tostring(o)
        assert.truthy(text:find("Protection: N hits per activation; Martyr's Vexillum: every hit", 1, true), text)
        assert.is_nil(text:find("N hits per activation each", 1, true), text)
    end)
end)

describe("S292 fix V3 / V4 / V5: draws against the deck", function()
    before_each(fresh)
    after_each(teardown)

    -- reverted: "casting it draws up to 0 cards off your deck (0 -> 0) ... stays R4", no stop
    it("V3. Trial of Stone at deck 0: a draw loses at once, and stops", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        State.players.player1.deck = {}
        local AV = view("player1")
        local f, st = AV.cast_deck_fact("player1", "Trial of Stone")
        assert.truthy(tostring(f):find("loses the game at once", 1, true), tostring(f))
        assert.truthy(tostring(f):find("only if your unit deals the highest damage", 1, true), tostring(f))
        assert.are.equal("deck", st and st[1] and st[1].kind)
    end)

    -- reverted: stops nil on both
    it("V4. Hammerhaft's draw at deck 0 and Chaotic Bargain at deck 1 raise a deck stop; the roll is named", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        State.players.player1.deck = {}
        local AV = view("player1")
        local d = { type = "hammerhafts_heritage_draw", player_key = "player1", context = {} }
        local row = nil
        for _, o in ipairs(opts_of(AV, d)) do
            row = (o.label == "draw") and o or row
        end
        assert.truthy(row, labels(opts_of(AV, d)))
        assert.are.equal("deck", row.stops and row.stops[1] and row.stops[1].kind, AV.json(row))
        State.players.player1.deck = { "Healing Light" }
        local f, st = AV.cast_deck_fact("player1", "Chaotic Bargain")
        assert.truthy(tostring(f):find("loses the game at once", 1, true), tostring(f))
        assert.truthy(tostring(f):find("on an even roll", 1, true), tostring(f))
        assert.are.equal("deck", st and st[1] and st[1].kind)
    end)

    -- reverted: "1 card more off your deck before then moves ..." while this very draw moves the clock
    it("V5. the margin is counted after this draw", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        State.players.player1.deck = { "Healing Light", "Healing Light", "Healing Light", "Healing Light" }
        local AV = view("player1")
        assert.are.equal(1, AV.clock("player1").me.earlier_after, "PRECONDITION: the draw itself moves the clock")
        local s = AV.legacy_prompt_info("player1", "hammerhafts_heritage_draw", {})
        assert.truthy(s:find("moves from", 1, true), s)
        assert.truthy(s:find("after this draw, 2 cards more off your deck", 1, true), s)
    end)
end)

describe("S292 fix V6 / X1: the toward reply", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        State.husks = { husk_1 = { position = { 0, 1, 9.37 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { -6, 1, 4 }, MASHR)
        activate("m")
        return view("player1")
    end

    -- reverted: plan_first had x, z, moves only
    it("V6. plan_first carries the planned point's own exposure (the reply's own is the straight landing's)", function()
        local AV = board()
        AV.husk_reach = function()
            return {
                could = true,
                via = { moves = 2, first = { x = -4.1, z = 3 }, first_exact = { x = -4.123, z = 3.004 } },
            }
        end
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1" })
        assert.truthy(res.plan_first, AV.json(res))
        local xp = res.plan_first.exposure
        assert.truthy(xp and tostring(xp.text):find("at (-4.1,3)", 1, true), AV.json(res.plan_first))
        assert.is_nil(res.exposure and tostring(res.exposure.text):find("at (-4.1,3)", 1, true))
    end)

    -- reverted: res.exposure had text only
    it("X1. the reply's exposure carries no_next_round when the next Refresh ends the game", function()
        State.players.player2.deck = { "Healing Light" }
        local AV = board()
        assert.are.equal(4, AV.no_next_round(), "PRECONDITION: the enemy is short at R4")
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1" })
        assert.truthy(res.exposure, AV.json(res))
        assert.are.equal(4, res.exposure.no_next_round)
    end)
end)

describe("S292 fix X1: exposure_stop skips a next round that is not played", function()
    before_each(fresh)
    after_each(teardown)

    local function stubbed(AV, land)
        local here = { hp = 6, now = { pkill = 0, mean = 0 }, next = { pkill = 0, mean = 0 }, text = "here" }
        AV.exposure = function(_, x)
            return x and land or here
        end
    end

    -- reverted: a stop on the "next" part with no_next_round set
    it("X1. only the next part over the bar: no stop when no_next_round; a stop without it", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        local AV = view("player1")
        local land = {
            hp = 6,
            now = { pkill = 0, mean = 0 },
            next = { pkill = 0.9, mean = 8 },
            text = "EXPOSURE M1 at (1,1)",
            no_next_round = 4,
        }
        stubbed(AV, land)
        assert.is_nil(AV.exposure_stop("m", { 1, 1.1, 1 }, 0, { kind = "move" }))
        land.no_next_round = nil
        local st = AV.exposure_stop("m", { 1, 1.1, 1 }, 0, { kind = "move" })
        assert.truthy(st and st.kind == "exposure", "control: the next part stops when that round is played")
        assert.is_nil(st.no_next_round)
        land.now, land.no_next_round = { pkill = 0.9, mean = 8 }, 4
        st = AV.exposure_stop("m", { 1, 1.1, 1 }, 0, { kind = "move" })
        assert.truthy(st, "the round now still stops")
        assert.are.equal(4, st.no_next_round)
    end)
end)

describe("S292 fix V7: Single Minded as the engine gates it", function()
    before_each(fresh)
    after_each(teardown)

    -- reverted (the skill read): sm nil for an active unit whose activation flag is set
    it("V7. the active unit's flag wins over the skill (lost mid-activation); others read the skill", function()
        card_unit("s", "player1", { 0, 1, 0 }, UNCAGED)
        card_unit("s2", "player1", { 5, 1, 0 }, UNCAGED)
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR)
        activate("s")
        assert.is_true(State.current_activation.single_minded == true, "PRECONDITION: the engine's flag")
        local real = EffectRegistry.has_skill
        stub(EffectRegistry, "has_skill", function(uid, name)
            if uid == "s" and name == "Single Minded" then
                return false
            end
            return real(uid, name)
        end)
        local AV = view("player1")
        assert.is_true(AV.reach_ctx("s").sm == true)
        assert.is_true(AV.single_minded("s"))
        assert.is_true(AV.single_minded("s2"))
        assert.is_false(AV.single_minded("e"))
    end)
end)

describe("S292 fix V8: activation_effects_off keeps a handler registered during the window", function()
    before_each(fresh)
    after_each(teardown)

    -- reverted: the handler added during the window was dropped while its by-source entry stayed
    it("V8. the set-aside handler and the new one are both there after undo, in registration order", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        Events.on("on_probe_evt", function() end, { source_id = "fx1" })
        State.activation_spell_effects = { { kind = "k", sid = "fx1", data = {} } }
        local undo = AV.activation_effects_off()
        assert.are.equal(0, #(Events._handlers["on_probe_evt"] or {}))
        Events.on("on_probe_evt", function() end, { source_id = "during" })
        undo()
        local l = Events._handlers["on_probe_evt"] or {}
        assert.are.equal(2, #l)
        assert.are.equal("fx1", l[1].source_id)
        assert.are.equal("during", l[2].source_id)
        assert.truthy(Events._handlers_by_source["during"] and Events._handlers_by_source["fx1"])
        assert.are.equal(1, #State.activation_spell_effects)
    end)
end)

describe("S292 fix V9-V12: the added searches", function()
    before_each(fresh)
    after_each(teardown)

    -- reverted: 2 route searches for the unit (husk_reach's, then next_round_reaches' same one); fixed: 1
    it("V9. a unit with both moves left: no second route search for next round", function()
        State.husks = { husk_1 = { position = { 0, 1, 9.37 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, -14 }, MASHR)
        local AV = view("player1")
        local n = 0
        AV.reach_spot = function()
            n = n + 1
            return { left = 50 }
        end
        AV.husk_race()
        assert.are.equal(1, n)
    end)

    -- reverted: every listed point probes (16 move checks each when boxed in): over 100; fixed: within the budget
    it("V10. the listed deploy points' self-probes stay within a budget, the rest said unchecked", function()
        State.round = 1
        State.current_phase = "deploy"
        State.units = {}
        State.deployment_zone = { player1 = 1, player2 = 3 }
        State.deploy_state = { staged = { player1 = { { card_name = MASHR } } } }
        local d = { type = "deploy_place", player_key = "player1", context = {} }
        local AV = view("player1")
        local vm0, n = AV.vm, 0
        AV.vm = function(uid, dest)
            if uid == "__ab_deploy_probe" then
                n = n + 1
                return { valid = false }
            end
            return vm0(uid, dest)
        end
        local rows, unchecked = 0, 0
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "place" then
                rows = rows + 1
                unchecked = unchecked + (tostring(o.text):find("not checked in this list", 1, true) and 1 or 0)
            end
        end
        assert.is_true(rows > 4, "PRECONDITION: more boxed-in points than the budget covers (" .. rows .. ")")
        assert.is_true(n <= 64, "move checks " .. n)
        assert.is_true(unchecked > 0)
    end)

    -- reverted: 8 exposure readings; fixed: 3
    it("V11. a Teleport's landings: at most three exposure readings", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 10 }, MASHR)
        local AV = view("player1")
        local x0, n = AV.exposure, 0
        AV.exposure = function(...)
            n = n + 1
            return x0(...)
        end
        local d = {
            type = "action_select_spell_slot_position",
            player_key = "player1",
            context = {
                unit_id = "m",
                card_name = "Teleport",
                check = function()
                    return true
                end,
            },
        }
        local pts = 0
        for _, o in ipairs(opts_of(AV, d)) do
            pts = pts + ((o.kind == "point") and 1 or 0)
        end
        assert.is_true(pts >= 8, "PRECONDITION: eight landings (" .. pts .. ")")
        assert.are.equal(3, n)
    end)

    -- reverted: attack_answers ran on every row (2 here); fixed: only where a ranged attack or the target's own
    -- skills can draw something (0 here)
    it("V12. a plain melee shot row asks nothing; the gate is open for a ranged one", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR)
        card_unit("e2", "player2", { 3, 1, 0 }, MASHR)
        activate("m")
        local AV = view("player1")
        local a0, n = AV.attack_answers, 0
        AV.attack_answers = function(...)
            n = n + 1
            return a0(...)
        end
        local rows = AV.shot_rows("player1", { "e", "e2", "m" })
        assert.is_true(#rows > 0, "PRECONDITION: shot rows")
        for _, r in ipairs(rows) do
            assert.are.equal("melee", r.kind, "PRECONDITION: melee rows only")
        end
        assert.are.equal(0, n)
        assert.is_true(AV.answers_possible("m", "e", "ranged"))
    end)
end)

describe("S292 fix V13 / V14 / X3 / C1 / C8: words and fields", function()
    before_each(fresh)
    after_each(teardown)

    -- reverted: "'immune' (ignore it) keeps"
    it("V13. the SPELL IMMUNITY line for a swift on the attack names the 'ignore' answer", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local ctx = { target_id = "m", spell_name = "Brewing Fate" }
        local s = AV.CHOICE_INFO.spell_immunity({ pk = "player1" }, { type = "spell_immunity" }, ctx)
        assert.truthy(tostring(s):find("'ignore' keeps", 1, true), tostring(s))
        assert.is_nil(tostring(s):find("'immune'", 1, true), tostring(s))
    end)

    -- reverted: an engaged Rally unit is no anchor: "'place <unit> X,Z'"
    it("V14. an engaged unit with Rally anchors the near form", function()
        State.current_phase = "deploy"
        State.deployment_zone = { player1 = 1, player2 = 3 }
        State.round = 2
        State.units = {}
        State.deploy_state = { staged = { player1 = { { card_name = MASHR }, { card_name = GREED } } } }
        card_unit("a", "player1", { -13, 1, 13 }, TOTEM)
        card_unit("e", "player2", { -13, 1, 14.6 }, MASHR)
        Engagement.update()
        assert.is_true(Engagement.is_engaged("a") == true, "PRECONDITION: engaged")
        local AV = view("player1")
        local d = { type = "deploy_place", player_key = "player1", context = {} }
        local res = AV._l.describe({ pk = "player1", kind = "decision", decision = d })
        local s = tostring(res and res.info)
        assert.truthy(s:find(" near " .. AV.code("a") .. "', or pick", 1, true), s)
    end)

    -- reverted: "(no legal move once placed here)"
    it("X3. the closes-in words carry B15's wording, true for each caller", function()
        local AV = view("player1")
        AV.deploy_closes_in = function()
            return { "M1" }, nil
        end
        local res = {}
        AV.attach_closes_in(res, "player1", MASHR, { 0, 1.1, 0 }, 0.75, "here")
        assert.truthy(
            tostring(res.closes_text):find(
                "closes in your M1 (no legal move while this unit stands here; activate this unit first to free them)",
                1,
                true
            ),
            tostring(res.closes_text)
        )
        AV.deploy_closes_in = function()
            return { "M1" }, true
        end
        res = {}
        AV.attach_closes_in(res, "player1", MASHR, { 0, 1.1, 0 }, 0.75, "there")
        assert.truthy(tostring(res.closes_text):find("stands there; it cannot move off either)", 1, true))
    end)

    it("X3. a listed deploy point that boxes in an own unit uses the same words", function()
        State.round = 1
        State.current_phase = "deploy"
        State.units = {}
        State.deployment_zone = { player1 = 1, player2 = 3 }
        card_unit("a", "player1", { 13, 1, 12 }, MASHR) -- in zone 1 (corner 15,15), beside the listed points
        State.deploy_state = { staged = { player1 = { { card_name = MASHR } } } }
        local AV = view("player1")
        AV.can_leave = function(uid)
            return uid == "__ab_deploy_probe" or State.units.__ab_deploy_probe == nil
        end
        local d = { type = "deploy_place", player_key = "player1", context = {} }
        local n = 0
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "place" and o.closes_in then
                n = n + 1
                assert.truthy(
                    tostring(o.text):find(
                        "(no legal move while this unit stands there; activate this unit first",
                        1,
                        true
                    ),
                    tostring(o.text)
                )
            end
        end
        assert.is_true(n > 0, "PRECONDITION: a row that closes in a")
    end)

    -- reverted: enemy_within nil with no enemy near (core.py then took it for an older view)
    it("C1. each husk entry sends enemy_within as true or false", function()
        State.husks = { husk_1 = { position = { 0, 1, 9.37 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, -14 }, MASHR)
        local AV = view("player1")
        local hs = AV.view(nil).husks
        assert.are.equal(1, #hs)
        assert.are.equal(false, hs[1].enemy_within)
        State.units.e.position = { 0, 1, 10.6 }
        Engagement.update()
        local AV2 = view("player1")
        assert.are.equal(true, AV2.view(nil).husks[1].enemy_within)
    end)

    -- reverted: a single at a 2% kill listed under "!!! YOUR WIN BY DEFEATS"
    it("C8. a defeat whose best attack this round is under the floor is no win line", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR)
        activate("m")
        State.players.player1.mastery, State.players.player2.mastery = 39, 10
        local AV = view("player1")
        local ids = { "e", "m" }
        local rows = AV.shot_rows("player1", ids)
        assert.is_true(#rows > 0, "PRECONDITION: a shot row")
        for _, r in ipairs(rows) do
            r.kill = 2
        end
        assert.is_nil(AV.win_defeats("player1", ids, rows))
        for _, r in ipairs(rows) do
            r.kill = 50
        end
        local w = AV.win_defeats("player1", ids, rows)
        assert.truthy(w and w.singles == 1, "control: 50% is listed")
    end)
end)

describe("S292 fix A30: the after-roll swift step shows the known roll", function()
    before_each(fresh)
    after_each(teardown)

    local function step_ctx(die)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.7 }, MASHR)
        activate("m")
        local ctx = { step = "after_attack_roll", unit_id = "m", attack_kind = "attack", target_id = "e" }
        -- the engine's own helper fills the context (Combat.after_roll_offer)
        Combat.add_roll_facts("m", "e", { attack_type = "melee", die_value = die }, ctx)
        return ctx
    end

    -- reverted: "A SWIFT STEP (your attack roll is known, before the result is scored) in your activation ..." and no
    -- roll anywhere
    it("A30. the d20, the total against the target's DEF and the result as it stands", function()
        local ctx = step_ctx(14)
        assert.is_true(ctx.roll_total ~= nil and ctx.target_def ~= nil, "PRECONDITION: the engine's roll facts")
        assert.are.equal("hit", ctx.roll_result, "PRECONDITION: a hit")
        local AV = view("player1")
        local s = info_of(AV, { type = "proactive_swift_window", player_key = "player1", context = ctx })
        local want = "roll 14: total "
            .. ctx.roll_total
            .. " vs DEF "
            .. ctx.target_def
            .. " of "
            .. AV.code("e")
            .. " (Mashr"
        assert.truthy(s:find(want, 1, true), s)
        assert.truthy(s:find("- a hit as it stands)", 1, true), s)
    end)

    it("A30. a natural 1 reads a critical graze; no roll fields, no roll line", function()
        local ctx = step_ctx(1)
        local AV = view("player1")
        local s = info_of(AV, { type = "proactive_swift_window", player_key = "player1", context = ctx })
        assert.truthy(s:find("roll 1: total", 1, true) and s:find("a critical graze as it stands", 1, true), s)
        local bare = { step = "after_attack_roll", unit_id = "m", attack_kind = "attack", target_id = "e" }
        s = info_of(AV, { type = "proactive_swift_window", player_key = "player1", context = bare })
        assert.truthy(s:find("A SWIFT STEP (your attack roll is known", 1, true), s)
        assert.is_nil(s:find("roll %d"), s)
    end)
end)

describe("S292 fix: Call Spellbound's mode prompt names the deploy cost", function()
    before_each(fresh)
    after_each(teardown)

    local NARIEV = "Nariev, Master of the Grotesque" -- Call Spellbound
    local SENTINEL = "Arcane Sentinel" -- Spellbound unit, echo 4

    local function raise(echo)
        card_unit("n", "player1", { 0, 1, 0 }, NARIEV)
        activate("n")
        State.players.player1.echo = echo
        Phases._prompt_skill_call_spellbound_mode("n", "Call Spellbound", SENTINEL)
        local d = State.pending_decision
        assert.are.equal("action_select_skill_call_spellbound_mode", d and d.type, "PRECONDITION: the mode prompt")
        assert.are.equal(CARD_DB[SENTINEL].echo_cost, d.context.deploy_cost, "PRECONDITION: the printed echo")
        return d
    end

    local function resolved_mode(opt)
        local got = nil
        stub(Phases, "_action_skill", function(_uid, _skill, targets)
            got = targets
        end)
        State.resolve_decision(opt.send)
        return got
    end

    -- reverted (no FULL row): labels were the raw JSON '{"mode":"deploy"}' / '{"mode":"hand"}'
    it("affordable: 'deploy (4 echo)' and 'add to hand', each sending what the engine's callback reads", function()
        local d = raise(20)
        local AV = view("player1")
        local opts = opts_of(AV, d)
        assert.are.equal("deploy (4 echo) | add to hand", labels(opts))
        local s = info_of(AV, d)
        assert.truthy(s:find("CALL SPELLBOUND: Arcane Sentinel found in your deck; deploy it", 1, true), s)
        assert.are.same({ SENTINEL, "deploy" }, resolved_mode(opts[1]))
    end)

    it("the hand row round-trips to the hand branch", function()
        local d = raise(20)
        local opts = opts_of(view("player1"), d)
        assert.are.same({ SENTINEL, "hand" }, resolved_mode(opts[2]))
    end)

    -- reverted: a dead '{"mode":"deploy"}' row was listed (the engine turns it into the hand branch) and no reason
    it("unaffordable: no deploy row; the info and the hand row say why", function()
        local d = raise(1)
        assert.is_false(d.context.deployable, "PRECONDITION: the engine withholds Deploy")
        local AV = view("player1")
        local opts = opts_of(AV, d)
        assert.are.equal("add to hand", labels(opts))
        local s = info_of(AV, d)
        assert.truthy(s:find("not enough echo: needs 4, you have 1", 1, true), s)
        assert.truthy(tostring(opts[1].text):find("not enough echo: needs 4, you have 1", 1, true), AV.json(opts[1]))
        assert.are.same({ SENTINEL, "hand" }, resolved_mode(opts[1]))
    end)
end)
