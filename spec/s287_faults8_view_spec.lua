-- S287: the faults and gaps of runs 10 and 11 (Griza, b11p / l11p; docs/dev/agent_bridge.md "The faults of runs 10
-- and 11 (2026-12-23)"), the halves in lua/agent_view.lua (the bridge's halves: scripts/agent_bridge/tests/
-- test_faults9.py). Every fixture unit is a REAL CARD_DB row; the shapes are the recorded ones, cited as <arm> row <n>.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S287_VIEW") or "lua/agent_view.lua"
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

describe("S287 item 11: the on-activation heal preview counts Empower Healing (the engine's heal pipeline)", function()
    before_each(fresh)
    after_each(teardown)

    -- l11p_s25 rows 105 / 125 / 127: M3 Griza hp 2/14 with Tear of Gold (Empower Healing), Bestow Regeneration 2 of
    -- M9 (Revalis Penitent): previewed "hp 2 -> 4", the engine healed 2 -> 5
    it("11a. Griza with Tear of Gold: hp 2 -> 5, the bonus named", function()
        card_unit("g", "player1", { 13.8, 1, 13.8 }, GRIZA, 2)
        card_unit("p", "player1", { 11, 1, 11.3 }, PENITENT)
        card_unit("e", "player2", { -15, 1, -15 }, MASHR)
        equip("g", "Tear of Gold")
        local AV = view("player1")
        local ad = AV.activation_damage("g")
        assert.is_table(ad, "PRECONDITION: a heal fact")
        assert.truthy(ad.text:find("(hp 2 -> 5", 1, true), ad.text)
        assert.truthy(ad.text:find("Empower Healing", 1, true), ad.text)
        assert.is_nil(State.current_activation, "the activation put in place for the pipeline is put back")
    end)

    it("11b. control: without Tear of Gold the same heal is hp 2 -> 4, no bonus", function()
        card_unit("g", "player1", { 13.8, 1, 13.8 }, GRIZA, 2)
        card_unit("p", "player1", { 11, 1, 11.3 }, PENITENT)
        card_unit("e", "player2", { -15, 1, -15 }, MASHR)
        local AV = view("player1")
        local ad = AV.activation_damage("g")
        assert.is_table(ad, "PRECONDITION: a heal fact")
        assert.truthy(ad.text:find("(hp 2 -> 4", 1, true), ad.text)
        assert.is_nil(ad.text:find("Empower Healing", 1, true), ad.text)
    end)

    it("11c. the pipeline's answer is what is added (a stubbed bonus of 2 reads +2, not the level)", function()
        card_unit("g", "player1", { 13.8, 1, 13.8 }, GRIZA, 2)
        card_unit("p", "player1", { 11, 1, 11.3 }, PENITENT)
        card_unit("e", "player2", { -15, 1, -15 }, MASHR)
        local real = Events.fire_pipeline
        stub(Events, "fire_pipeline", function(name, payload, ...)
            if name == "on_heal_amount" then
                payload.amount = payload.amount + 2
                return payload
            end
            return real(name, payload, ...)
        end)
        local AV = view("player1")
        local ad = AV.activation_damage("g")
        assert.truthy(ad and ad.text:find("(hp 2 -> 6", 1, true), ad and ad.text)
        assert.truthy(ad.text:find("(+2 heal bonus)", 1, true), ad.text)
    end)
end)

describe("S287 item 4: Rush of Salvation", function()
    before_each(fresh)
    after_each(teardown)

    local function window(def_id, att_id)
        return {
            type = "swift_reaction",
            player_key = "player1",
            context = {
                window_type = "attack_declared",
                available_swifts = { "Rush of Salvation" },
                trigger_context = { attacker_id = att_id, target_id = def_id },
            },
        }
    end

    -- b11p_s26 rows 114-118: offered, cast, then "NO LEGAL POINT FOUND" for the ally picked, cancelled
    it("4a. no ally can end nearby the defender: the cast is not listed, and the reason is said", function()
        card_unit("d", "player1", { 0, 1, 0 }, MASHR)
        card_unit("a", "player1", { 30, 1, 0 }, MASHR) -- far beyond twice its SPD
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        State.players.player1.hand = { "Rush of Salvation" }
        local AV = view("player1")
        local d = window("d", "e")
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        assert.is_nil(labels(opts):find("Rush of Salvation", 1, true), labels(opts))
        local info = info_of(AV, d)
        assert.truthy(info:find("NOT LISTED", 1, true) and info:find("cast Rush of Salvation", 1, true), info)
        assert.truthy(info:find('within 1" rim to rim and in line of effect', 1, true), info)
    end)

    it("4a control. an ally that can land keeps the cast listed", function()
        card_unit("d", "player1", { 0, 1, 0 }, MASHR)
        card_unit("a", "player1", { 3, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        State.players.player1.hand = { "Rush of Salvation" }
        local AV = view("player1")
        local d = window("d", "e")
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        assert.truthy(labels(opts):find("cast Rush of Salvation", 1, true), labels(opts))
        assert.is_nil(info_of(AV, d):find("NOT LISTED", 1, true))
    end)

    -- l11p_s22 row 82: "point near M4 (..., the defender)" and "point near E3 (...)" 0.1" apart, one engaged with E3
    it("4c. each landing row says whether the moved ally ends engaged with the attacker", function()
        card_unit("d", "player1", { 0, 1, 0 }, MASHR)
        card_unit("a", "player1", { 3, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        local AV = view("player1")
        AV.code("d")
        AV.code("a")
        AV.code("e")
        local d = {
            type = "action_select_spell_slot_position",
            player_key = "player1",
            context = {
                card_name = "Rush of Salvation",
                unit_id = "a",
                trigger_context = { attacker_id = "e", target_id = "d" },
                check = function(p)
                    return Spells._rush_point_ok("a", p, { attacker_id = "e", target_id = "d" })
                end,
            },
        }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local eng, free = 0, 0
        for _, o in ipairs(opts or {}) do
            if o.kind == "point" then
                if tostring(o.label):find("(ends engaged with the attacker " .. AV.code("e") .. ")", 1, true) then
                    eng = eng + 1
                elseif tostring(o.label):find("(not engaged with the attacker " .. AV.code("e") .. ")", 1, true) then
                    free = free + 1
                end
            end
        end
        assert.is_true(eng > 0, labels(opts))
        assert.is_true(free > 0, labels(opts))
        for _, o in ipairs(opts or {}) do
            if o.kind == "point" then
                local e2 = AV.engaged_at("a", o.send.destination)
                local says = tostring(o.label):find("(ends engaged", 1, true) ~= nil
                assert.are.equal(#e2 > 0, says, o.label)
            end
        end
    end)

    it("4b. the landing prompt says what nearby is and the ally's 2x SPD", function()
        card_unit("d", "player1", { 0, 1, 0 }, MASHR)
        card_unit("a", "player1", { 3, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        local AV = view("player1")
        local d = {
            type = "action_select_spell_slot_position",
            player_key = "player1",
            context = { card_name = "Rush of Salvation", unit_id = "a" },
        }
        local info = info_of(AV, d)
        local spd = Combat.effective_stat("a", "spd")
        assert.truthy(info:find('nearby = within 1" of the defender, rim to rim, and in line of effect', 1, true), info)
        assert.truthy(info:find("twice its SPD: " .. tostring(2 * spd) .. '"', 1, true), info)
    end)
end)

describe("S287 item 10: a win line that needs a defeat no unit can make this round", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m1", "player1", { 0, 1, 0 }, MASHR)
        card_unit("m2", "player1", { 2, 1, 0 }, MASHR)
        card_unit("m3", "player1", { 4, 1, 0 }, MASHR)
        card_unit("m4", "player1", { 6, 1, 0 }, MASHR)
        card_unit("s", "player2", { 0, 1, 20 }, POLINORE)
        local AV = view("player1")
        for _, u in ipairs({ "m1", "m2", "m3", "m4", "s" }) do
            AV.code(u)
        end
        local race = {
            me = {
                mastery = 0,
                claims = {
                    { husk = "husk_1", by = { AV.code("m1") }, denied_by = {} },
                    { husk = "husk_2", by = { AV.code("m2") }, denied_by = {} },
                    { husk = "husk_4", by = { AV.code("m3") }, denied_by = {} },
                },
            },
            opp = { mastery = 0, claims = {} },
        }
        return AV, race, { "m1", "m2", "m3", "m4", "s" }
    end

    -- l11p_s21 row 41: "!!! YOUR WIN BY CLAIMS: ... husk_1 by M3, husk_2 by M1, husk_4 by M4 (+30) with E1 10 Seeker ->
    -- you 40 (E1 not attackable this round)"
    it("10a. the Seeker no unit can attack this round: no win line at all", function()
        local AV, race, ids = board()
        local w = AV.win_defeats("player1", ids, {}, race)
        assert.is_nil(w and w.text, w and w.text)
    end)

    it("10b. the Seeker attackable this round: the heading names the defeat the line needs", function()
        local AV, race, ids = board()
        local rows = { { target = AV.code("s"), unit = AV.code("m4"), kill = 40, mean = 3, via = "now" } }
        local w = AV.win_defeats("player1", ids, rows, race)
        assert.truthy(w and w.text:find("!!! YOUR WIN BY CLAIMS PLUS A DEFEAT:", 1, true), w and w.text)
    end)

    it("10c. control: claims alone win: the heading stays BY CLAIMS", function()
        local AV, race, ids = board()
        State.players.player1.mastery = 10
        race.me.mastery = 10
        local w = AV.win_defeats("player1", ids, {}, race)
        assert.truthy(w and w.text:find("!!! YOUR WIN BY CLAIMS:", 1, true), w and w.text)
    end)
end)

describe("S287 item 12: Last Wail prompts", function()
    before_each(fresh)
    after_each(teardown)

    local function wail(uid)
        State.current_activation = {
            unit_id = uid,
            skill_usage = {},
            ap_remaining = 2,
            granted_actions = {
                { last_wail = true, unit_id = uid, allow_charge = true, ap_budget = 2 },
            },
        }
        Legacies._last_wail_active = true
    end

    local function grant(uid)
        return {
            type = "action_granted_ap_choose",
            player_key = "player1",
            context = { unit_id = uid, max_inches = 6 },
        }
    end

    local function retreats(opts)
        local n = 0
        for _, o in ipairs(opts or {}) do
            if tostring(o.label):find("^move away from") then
                n = n + 1
            end
        end
        return n
    end

    -- b11p_s28 row 103: "5=move away from E5 (retreat: 13.2" from it after) 6=... 7=..." for M6, removed right after
    it("12a. a non-carrier in its Last Wail gets no retreat rows", function()
        card_unit("w", "player1", { 0, 1, 0 }, GREED)
        card_unit("e", "player2", { 3, 1, 0 }, MASHR)
        local AV = view("player1")
        wail("w")
        local opts = AV.options({ pk = "player1", kind = "decision", decision = grant("w") })
        assert.are.equal(0, retreats(opts), labels(opts))
    end)

    it("12a control. the same grant out of a Last Wail keeps its retreat rows", function()
        card_unit("w", "player1", { 0, 1, 0 }, GREED)
        card_unit("e", "player2", { 3, 1, 0 }, MASHR)
        local AV = view("player1")
        wail("w")
        Legacies._last_wail_active = false
        local opts = AV.options({ pk = "player1", kind = "decision", decision = grant("w") })
        assert.is_true(retreats(opts) > 0, labels(opts))
    end)

    it("12a control 2. a relic carrier in its Last Wail keeps them (its husk drops where it moves)", function()
        card_unit("w", "player1", { 0, 1, 0 }, GREED)
        card_unit("e", "player2", { 3, 1, 0 }, MASHR)
        equip("w", "Everkeep Reliquary")
        local AV = view("player1")
        wail("w")
        local opts = AV.options({ pk = "player1", kind = "decision", decision = grant("w") })
        assert.is_true(retreats(opts) > 0, labels(opts))
    end)

    -- l11p_s27 row 115, b11p_s28 row 103: "NOT OFFERED (the engine refuses them now): charge E5 (no line of sight to
    -- target)": a husk on the line
    it("12b. a refused charge names what blocks the line", function()
        card_unit("w", "player1", { 0, 1, 0 }, GREED)
        card_unit("e", "player2", { 6, 1, 0 }, MASHR)
        State.husks.h1 = { husk_id = "h1", position = { 3, 1, 0 }, active = true }
        local AV = view("player1")
        wail("w")
        local got = AV.granted_charge_refusals("w", {})
        local txt = AV.json(got)
        assert.truthy(txt:find("no line of sight", 1, true), "PRECONDITION: the door refuses for sight: " .. txt)
        assert.truthy(txt:find("blocked by h1", 1, true), txt)
    end)
end)

describe("S287 items 1 and 15: terrain words and Spell Recall's row", function()
    before_each(fresh)
    after_each(teardown)

    local function piece()
        local p = { { 3.5, -1 }, { 4.5, -1 }, { 4.5, 1 }, { 3.5, 1 } }
        Terrain.register_terrain({
            guid = "ap",
            card_name = "Astarian Pathways",
            position = { 2, 0, 0 },
            footprint = Geometry.make_footprint({ { { -3, -5 }, { 7, -5 }, { 7, 5 }, { -3, 5 } } }, { 2, 0 }, 0),
            regions = { { kind = "tall", polygon = p } },
            skills = {},
        })
    end

    -- b11p_s28 rows 3, 34, 40: "destination overlaps obstacle Astarian Pathways" (a 5.6" Boosting piece; its only
    -- obstacles two tall blocks)
    it("1a. a base on the tall block: the block is named, not the whole piece", function()
        piece()
        card_unit("m", "player1", { -10, 1, 0 }, MASHR)
        local AV = view("player1")
        local ob = Movement.base_obstacle_reason({ 4, 1.1, 0 }, 0.6)
        assert.is_string(ob, "PRECONDITION: the move check refuses that base")
        local w = AV.obstacle_words(4, 0, 0.6, ob)
        assert.truthy(w:find("overlaps the tall block @(4,0) r1.1 of Astarian Pathways", 1, true), w)
        assert.truthy(w:find("not the whole piece", 1, true), w)
        -- control: a base on the flat part of the piece is no obstacle, and the words never name a block it misses
        assert.is_nil(Movement.base_obstacle_reason({ 0, 1.1, 0 }, 0.6))
        assert.are.equal("x", AV.obstacle_words(0, 0, 0.6, "x"))
    end)

    it("1b. no attack spot for that reason: the nearest legal point toward the target within the move", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 12, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.code("m")
        AV.code("e")
        stub(AV, "attack_spot", function()
            return nil, "destination overlaps the tall block @(11,0) r1 of Astarian Pathways"
        end)
        local rp = AV.reach_point("m", "e")
        assert.truthy(tostring(rp.error):find("the nearest legal point toward " .. AV.code("e"), 1, true), rp.error)
        local tw = AV.toward("m", 12, 0, nil, 1.2)
        assert.truthy(rp.error:find(string.format("'move %s,%s'", AV.num(tw.x), AV.num(tw.z)), 1, true), rp.error)
        -- control: another reason gets no point
        AV.attack_spot = function()
            return nil, "out of reach this activation"
        end
        rp = AV.reach_point("m", "e")
        assert.is_nil(tostring(rp.error):find("nearest legal point", 1, true), rp.error)
    end)

    it(
        "1c. every melee spot round the target on the piece's blocks: the reach says which block, and a point",
        function()
            -- short blocks (they block moves, not line of effect) all round E: every spot within melee reach of E lands
            -- on one
            local function block(guid, x0, z0, x1, z1)
                local p = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
                Terrain.register_terrain({
                    guid = guid,
                    card_name = "Astarian Pathways",
                    position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
                    footprint = Geometry.make_footprint({ p }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
                    regions = { { kind = "short", polygon = p } },
                    skills = {},
                })
            end
            block("w", 3.2, -4, 4.5, 4)
            block("e", 5.5, -4, 6.8, 4)
            block("n", 4.5, 0.9, 5.5, 4)
            block("s", 4.5, -4, 5.5, -0.9)
            card_unit("m", "player1", { 0, 1, 0 }, MASHR)
            card_unit("e", "player2", { 5, 1, 0 }, MASHR)
            local AV = view("player1")
            AV.code("m")
            AV.code("e")
            local rp = AV.reach_point("m", "e")
            assert.is_string(rp.error, AV.json(rp))
            assert.truthy(rp.error:find("overlaps the short block @(", 1, true), rp.error)
            -- (fix round, amended on purpose: each of these pieces' block is its whole footprint, so no "not the
            -- whole piece" tail)
            assert.is_nil(rp.error:find("not the whole piece", 1, true), rp.error)
            assert.truthy(
                rp.error:find("the nearest legal point toward " .. AV.code("e") .. " within this move", 1, true),
                rp.error
            )
        end
    )

    -- b11p_s26 row 101: "5=skill Spell Recall Liastrum Discharge [2AP]" while its picker listed six spells
    it("15. Spell Recall's menu row says how many spells it can recall now", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 15, 1, 0 }, MASHR)
        equip("m", "Ring of Time")
        State.players.player1.discard = { "Liastrum Discharge", "Twin Flames" }
        State.players.player2.discard = { "Liastrum Stride" }
        activate("m")
        Phases._prompt_action()
        local AV = view("player1")
        local d = State.pending_decision
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.kind == "skill" and o.skill == "Spell Recall" then
                row = o
            end
        end
        assert.is_table(row, "PRECONDITION: a Spell Recall row")
        local n = #Phases._valid_discard_spells()
        assert.are.equal(3, n, "PRECONDITION: the picker's own list")
        assert.truthy(row.label:find("(one of 3 spells it can recall now: ", 1, true), row.label)
        assert.truthy(row.label:find("Liastrum Stride", 1, true), row.label)
    end)
end)
