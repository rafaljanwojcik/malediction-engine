-- S270: view faults from ten recorded games (scratchpad triage faults2.md): kill figures (K), the AT STAKE net (N),
-- the Spelleater row (M), refused grant targets (G), stat sources (T), the end stop at a deciding End Phase (E), the
-- Pact reclaim row (R), the carrier key's spot (C), the exposure clause (X).
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S270_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human
local GREED = "Tragedy of Greed" -- a Spirit, cost 3, hp 8
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12
local CUSTODIAN = "Brighthold Custodian"
local FANG = "Fang of the Damned"
local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection 1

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

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert(ok, "fixture: equip " .. item .. ": " .. tostring(why))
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

local function ids_sorted()
    local ids = {}
    for uid in pairs(State.units) do
        ids[#ids + 1] = uid
    end
    table.sort(ids)
    return ids
end

-- =========================================================================
describe("S270 K: kill figures", function()
    before_each(fresh)
    after_each(teardown)

    it("K1. a percentage reads 100% only when certain, 0% only when impossible", function()
        local AV = view("player1")
        assert.are.equal(100, AV.pct_n(1))
        assert.are.equal(99, AV.pct_n(0.996))
        assert.are.equal(97, AV.pct_n(0.97))
        assert.are.equal(1, AV.pct_n(0.003))
        assert.are.equal(0, AV.pct_n(0))
    end)

    it("K2. DECK END reads the kill plan's own figure, not one rounded to tenths", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 4)
        activate("a")
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        assert.truthy(kp.text:find("cumulative kill 97%", 1, true), "PRECONDITION: " .. kp.text)
        local dk = AV.deck_end_kills("player1", ids_sorted(), { { target = AV.code("e"), worth = 2 } })
        local t = dk.kills[1].text
        assert.truthy(t:find("97% this round", 1, true), t)
        assert.falsy(t:find("100%", 1, true), t)
    end)

    it("K3. two attacks that cannot both miss outright still do not read 100%", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 3)
        activate("a")
        local AV = view("player1")
        local t = AV.kill_plan("e").text
        assert.falsy(t:find("cumulative kill 100%", 1, true), t)
        assert.truthy(t:find("cumulative kill 99%", 1, true), t)
    end)

    it("K4. BEST SHOTS / GAINS count Protection the way the kill plan does", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 4)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE)
        activate("a")
        local AV = view("player1")
        local abs = AV.protection_absorbers("e")
        assert.are.equal(1, #abs, "PRECONDITION: the Shieldmage may absorb for it")
        local kp = AV.kill_plan("e")
        assert.is_number(kp.absorbed_kill, "PRECONDITION: the kill plan's PROTECTION figure")
        local row = nil
        for _, r in ipairs(AV.shot_rows("player1", ids_sorted())) do
            if r.unit == AV.code("a") and r.target == AV.code("e") then
                row = r
            end
        end
        assert.is_table(row)
        assert.are.equal(AV.pct_n(kp.absorbed_kill_p), row.kill, "the absorbed case, as the kill plan reads it")
        assert.are.equal(AV.pct_n(kp.plan[#kp.plan].p_kill), row.kill_unabsorbed)
        assert.are.same({ AV.code("s") }, row.absorbers)
    end)
end)

describe("S270 K: the legend", function()
    before_each(fresh)
    after_each(teardown)

    it("K5. BEST SHOTS carries the one clause that explains hit % beside kill %, and the absorbed figures", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 4)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE)
        activate("a")
        local AV = view("player1")
        local bs = AV.best_shots("player1", ids_sorted())
        assert.truthy(tostring(bs.legend):find("a graze still deals its graze damage", 1, true), AV.json(bs))
        local sh = bs.shots[1]
        assert.are.same({ AV.code("s") }, sh.absorbers)
        assert.is_number(sh.kill_unabsorbed)
    end)
end)

-- =========================================================================
describe("S270 N: the AT STAKE net at a pre-damage window", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's Raider attacks Blue's Tragedy of the Wronged (Phasing) at 2 hp; Blue holds Ward of Valcaris, so the
    ---pre-damage window opens. `die` forces the roll. Returns Blue's stakes at that window and the result type.
    local function window(die)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("w", "player2", { 1.6, 1, 0 }, "Tragedy of the Wronged", 2)
        State.players.player2.hand = { "Ward of Valcaris" }
        activate("a")
        local AV = view("player2")
        AV.attack_watch_ensure()
        local st, rt = nil, nil
        State._decision_auto_resolver = function(d)
            if
                d.type == "swift_reaction"
                and type(d.context) == "table"
                and d.context.window_type == "damage_about_to_be_dealt"
            then
                st = AV.prompt_stakes(d)
                return { decline = true }
            end
            return nil
        end
        Events.on("on_attack_result", function(p)
            rt = p.result and p.result.result_type
        end, { source_id = "spec:s270:rt" })
        Combat._die_override = die
        Combat._die_override_persist = true
        Actions.perform_attack("a", "w", "melee", function() end)
        return st, rt
    end

    it("N1. a graze on a Phasing unit: net 0, not LETHAL (the engine prevents it)", function()
        local st, rt = window(2)
        assert.are.equal("graze", rt, "PRECONDITION: a normal graze")
        assert.is_table(st, "PRECONDITION: the window opened")
        assert.is_true(st.pending > 0)
        assert.are_not.equal(true, st.lethal, AgentView.json(st))
        local notes = tostring(st.attacks_note)
        assert.truthy(notes:find("Phasing prevents a graze", 1, true), notes)
    end)

    it("N1 control. a hit on it: the damage lands, LETHAL", function()
        local st, rt = window(19)
        assert.is_true(rt == "hit" or rt == "crit_hit", "PRECONDITION: a hit, got " .. tostring(rt))
        assert.is_table(st)
        assert.is_true(st.lethal)
    end)
end)

-- =========================================================================
describe("S270 M: the Spelleater Mask row", function()
    before_each(fresh)
    after_each(teardown)

    it("M1. the row names the relic only, never the bot heuristic's discard pick", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 6)
        equip("a", "Spelleater Mask")
        card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
        State.players.player1.hand = { "Rush of Salvation", "Healing Light" }
        -- the bot heuristic's discard pick (bot.lua S2.spelleater_pick: a spell it would never cast), as in s2 L136
        stub(Bot._M6S2, "spelleater_pick", function()
            return "Rush of Salvation"
        end)
        activate("a")
        Phases._prompt_action()
        local d = State.pending_decision
        assert(d and d.type == "action_choose_action", "PRECONDITION: the action menu")
        local AV = view("player1")
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if tostring(o.label):find("Spelleater Mask", 1, true) then
                row = o
            end
        end
        assert.is_table(row, "PRECONDITION: the relic's row")

        assert.are.equal("relic Spelleater Mask", row.label)
    end)
end)

-- =========================================================================
describe("S270 G: a grant's refused charge is named with the engine's reason", function()
    before_each(fresh)
    after_each(teardown)

    local function wall(guid, x0, z0, x1, z1)
        local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
        Terrain.register_terrain({
            guid = guid,
            card_name = "Astarian Pathways",
            position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
            footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
    end

    it("G1. Last Wail's menu: an enemy in charge reach behind a wall is listed as not offered, with why", function()
        wall("w1", 4.2, -3, 4.8, 3)
        Legacies.register("player1", "Last Wail")
        State._legacy_effects.player1 = { "Ihreniv" }
        card_unit("s", "player1", { 1.6, 1, 0 }, GREED, 1)
        card_unit("e", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("x", "player2", { 7.5, 1, 0 }, RAIDER)
        activate("e")
        local gated, info, offered = nil, nil, nil
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                return { last_wail = true }
            end
            if d.type == "action_granted_ap_choose" then
                offered = {}
                for _, ct in ipairs(d.context.charge_targets or {}) do
                    offered[ct.target_id] = true
                end
                local AV = view("player1")
                AV.options({ pk = "player1", kind = "decision", decision = d })
                gated = AV.cur.gated
                local pi = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {})
                info = type(pi) == "table" and table.concat(pi, "\n") or tostring(pi)
                return "end_granted"
            end
            return nil
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        Actions.perform_attack("e", "s", "melee", function() end)
        assert.is_table(offered, "PRECONDITION: the grant menu")
        assert.is_nil(offered.x, "PRECONDITION: the engine offers no charge on x")
        local AV = AgentView
        local g = nil
        for _, e in ipairs(gated or {}) do
            if e.label == "charge " .. AV.code("x") then
                g = e
            end
        end
        assert.is_table(g, AV.json(gated or {}))
        assert.is_string(g.reason)
        assert.truthy(info:find("NOT OFFERED", 1, true), info)
        assert.truthy(info:find("charge " .. AV.code("x") .. " (", 1, true), info)
    end)
end)

-- =========================================================================
describe("S270 T: a stat changed by terrain names its source", function()
    before_each(fresh)
    after_each(teardown)

    it("T1. a unit on Astarian Pathways reads spd +2 from Boosting", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        local printed = tonumber(State.units.a.stats.spd)
        Terrain.register_terrain({ guid = "tp1", card_name = "Astarian Pathways", position = { 0, 0, 0 }, radius = 4 })
        assert.are.equal(printed + 2, Combat.effective_stat("a", "spd"), "PRECONDITION: the engine's +2")
        local AV = view("player1")
        local tr = table.concat(AV.traits("a"), "; ")
        assert.truthy(tr:find("spd +2: Boosting (on Astarian Pathways)", 1, true), tr)
    end)

    it("T1 control. off the piece: no such line", function()
        card_unit("a", "player1", { 15, 1, 0 }, RAIDER)
        Terrain.register_terrain({ guid = "tp1", card_name = "Astarian Pathways", position = { 0, 0, 0 }, radius = 4 })
        local AV = view("player1")
        local tr = table.concat(AV.traits("a"), "; ")
        assert.falsy(tr:find("Boosting", 1, true), tr)
    end)
end)

-- =========================================================================
describe("S270 E: the end stop when this End Phase decides the game", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's Raider `a` (3 hp, 2 AP) active beside Blue's exhausted Raider `e` (it acted: its attacks are next round's).
    local function stops(m1, m2)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        State.units.e.exhausted = true
        State.players.player1.mastery, State.players.player2.mastery = m1, m2
        activate("a")
        Phases._prompt_action()
        local d = State.pending_decision
        assert(d and d.type == "action_choose_action", "PRECONDITION: the action menu")
        local AV = view("player1")
        local xp = AV.exposure("a")
        assert(xp and xp.next and not xp.now, "PRECONDITION: next activations only: " .. AV.json(xp or {}))
        local found = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.kind == "end" then
                found = o.stops
            end
        end
        return found
    end

    it("E1. ahead at 40+ and nothing can reach it this round: ending stops for nothing", function()
        assert.is_nil(stops(42, 17))
    end)

    it("E1 control. the game goes on past this End Phase: the next-activations stop stands", function()
        local s = stops(10, 17)
        assert.is_table(s)
        assert.truthy(tostring(s[1]):find("summed attacks", 1, true), tostring(s[1]))
    end)
end)

-- =========================================================================
describe("S270 R: Pact of Demise on an enemy carrier: the reclaim with the sacrifice gone", function()
    before_each(fresh)
    after_each(teardown)

    it("R1. the enemy carrier's row names its reclaimer with the sacrificed ally gone", function()
        card_unit("rc", "player1", { -14, 1, 0 }, MASHR)
        card_unit("m9", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e3", "player2", { 1.6, 1, 0 }, CUSTODIAN)
        equip("e3", FANG)
        card_unit("e8", "player2", { 3.2, 1, 0 }, MASHR)
        activate("rc")
        local AV = view("player1")
        local before = AV.carrier_spot("e3")
        assert.is_true(#before.reclaim > 0, "PRECONDITION: E8 can reclaim")
        assert.is_true(#before.foe > 0, "PRECONDITION: M9 refuses that reclaim now")
        State.players.player1.hand = { "Pact of Demise" }
        Phases._action_spell("player1", "Pact of Demise", nil)
        State.resolve_decision({ targets = { "m9" } })
        local d = State.pending_decision
        assert(d and d.type == "action_select_spell_target", "PRECONDITION: the enemy pick")
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.target == AV.code("e3") then
                row = o
            end
        end
        assert.is_table(row)
        local want = "with " .. AV.code("m9") .. " sacrificed: its husk: " .. AV.code("e8") .. " reclaims +10"
        assert.truthy(tostring(row.label):find(want, 1, true), tostring(row.label))
    end)
end)

-- =========================================================================
describe("S270 C: the carrier line's key carries the husk spot", function()
    before_each(fresh)
    after_each(teardown)

    it("C1. a carrier that moved has a new key (its husk would fall elsewhere)", function()
        card_unit("k", "player1", { 0, 1, 0 }, CUSTODIAN)
        equip("k", FANG)
        card_unit("e", "player2", { 3, 1, 0 }, RAIDER)
        local AV = view("player2")
        local function key()
            AV._rc = {}
            local rc = AV.race("player2", ids_sorted(), {})
            for _, c in ipairs(rc.me.carriers or {}) do
                if c.target == AV.code("k") then
                    return c.key
                end
            end
            return nil
        end
        local k0 = key()
        assert.is_string(k0, "PRECONDITION: the enemy carrier's line")
        State.units.k.position = { -6, 1, 4 }
        local k1 = key()
        assert.are_not.equal(k0, k1)
        assert.truthy(k1:find("@-6,4", 1, true), k1)
    end)
end)

-- =========================================================================
describe("S270 X: what the EXPOSURE kill figure is", function()
    before_each(fresh)
    after_each(teardown)

    it("X1. each line says what its kill % is; an enemy counted on two units is said once per view", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR, 3)
        card_unit("b", "player1", { 0, 1, 2.2 }, MASHR, 3)
        card_unit("c", "player1", { -14, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.4, 1, 1.1 }, RAIDER)
        activate("c")
        local AV = view("player1")
        local v = AV.view(nil, true)
        local n = 0
        for _, row in ipairs(v.units) do
            if row.exposure then
                n = n + 1
                assert.truthy(row.exposure.text:find("if every listed enemy spends these attacks on it", 1, true))
            end
        end
        assert.is_true(n >= 2, "PRECONDITION: both exposed")
        assert.truthy(
            tostring(v.me.exposure_note):find("(" .. AV.code("e") .. ")", 1, true),
            tostring(v.me.exposure_note)
        )
    end)

    it("X1 control. one exposed unit: no shared note", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR, 3)
        -- S320 (triage8 H3): out of e's free move then a charge (6 + 12 + 1)
        card_unit("c", "player1", { -14, 1, -14 }, MASHR)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("c")
        local AV = view("player1")
        assert.is_nil(AV.view(nil, true).me.exposure_note)
    end)
end)

-- =========================================================================
describe("S270 fix round: kill figures, Relentless, Persist, GAINS", function()
    before_each(fresh)
    after_each(teardown)

    it("FR1. the win band: ~95% for 96, ~100% only for a certain kill", function()
        local AV = view("player1")
        assert.are.equal(95, AV.kill_band(99))
        assert.are.equal(95, AV.kill_band(96))
        assert.are.equal(100, AV.kill_band(100))
        assert.are.equal(90, AV.kill_band(94))
    end)

    it("FR2. Persist: the absorbed figure is never above the plain one", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, "Dead-at-Arms", 3)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE)
        activate("a")
        local AV = view("player1")
        assert.is_true(AV.persist_ready("e"), "PRECONDITION: Persist ready")
        assert.are.equal(1, #AV.protection_absorbers("e"), "PRECONDITION: an absorber")
        -- the absorbed model has no Persist (the review measured 70% absorbed against 0% plain): its blind spot made
        -- explicit, so the guard (never above the plain, Persist-aware figure) is what is tested
        local real = AV.swings_kill_absorbed
        stub(AV, "swings_kill_absorbed", function(sw, hp, per, pool)
            return math.max(0.7, real(sw, hp, per, pool))
        end)
        local row = nil
        for _, r in ipairs(AV.shot_rows("player1", ids_sorted())) do
            if r.target == AV.code("e") then
                row = r
            end
        end
        assert.is_table(row)
        assert.is_true(row.kill <= row.kill_unabsorbed, AV.json(row))
        local kp = AV.kill_plan("e")
        assert.is_true(kp.absorbed_kill_p <= kp.plan[#kp.plan].p_kill + 1e-9, AV.json(kp.plan))
    end)

    it("FR3. a Relentless attacker: no absorbed figure in BEST SHOTS (the engine skips Protection)", function()
        card_unit("a", "player1", { 0, 1, 0 }, "Anga Ravager")
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 4)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE)
        activate("a")
        assert.is_true(Combat.is_relentless("a", "e"), "PRECONDITION: Relentless")
        local AV = view("player1")
        assert.are.equal(1, #AV.protection_absorbers("e"), "PRECONDITION: an absorber")
        local row = nil
        for _, r in ipairs(AV.shot_rows("player1", ids_sorted())) do
            if r.target == AV.code("e") then
                row = r
            end
        end
        assert.is_table(row)
        assert.is_nil(row.absorbers)
        local kp = AV.kill_plan("e")
        assert.are.equal(AV.pct_n(kp.plan[#kp.plan].p_kill), AV.pct_n(kp.absorbed_kill_p or kp.plan[#kp.plan].p_kill))
    end)

    it("FR4. GAINS sends the absorbed case's label fields as BEST SHOTS does", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 4)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE)
        activate("a")
        local AV = view("player1")
        local g = nil
        for _, r in ipairs(AV.gains("player1", ids_sorted()) or {}) do
            if r.target == AV.code("e") then
                g = r
            end
        end
        assert.is_table(g, "PRECONDITION: a GAINS row on it")
        assert.are.same({ AV.code("s") }, g.absorbers)
        assert.is_number(g.kill_unabsorbed)
    end)
end)

-- =========================================================================
describe("S270 fix round: the pending net", function()
    before_each(fresh)
    after_each(teardown)

    it("FN1. Relentless: no reduction, but an armed health floor still caps it", function()
        card_unit("w", "player2", { 0, 1, 0 }, SHIELDMAGE, 6)
        local AV = view("player2")
        local raw = 8
        local r0 = Templates.reduced_for("w", raw)
        assert.is_true(r0 < raw, "PRECONDITION: Resistance reduces it")
        local floor = { { kind = "floor_health", data = { target_id = "w", floor = 1 } } }
        local net = AV.pending_net("w", raw, floor, { relentless = true })
        assert.are.equal(5, net, "6 health floored at 1: 5")
        local net2 = AV.pending_net("w", 3, nil, { relentless = true })
        assert.are.equal(3, net2, "no Resistance under Relentless")
        local net3 = AV.pending_net("w", 3, nil, {})
        assert.is_true(net3 < 3, "Resistance without it")
    end)

    ---Red's Twinblades Skirmisher `a` (Onslaught) beside Blue's Phasing unit `w` (Umberland Shade, at full health so
    ---no attack ends it); Blue holds Ward of Valcaris so each pre-damage window opens. `die` forces every roll. Blue's
    ---stakes at each window, in order. `before()` runs before the skill (a stale graze from the same attacker).
    local function onslaught(die, before)
        card_unit("a", "player1", { 0, 1, 0 }, "Twinblades Skirmisher")
        -- (Umberland Shade: Phasing, and no aura that caps the attacker's AP)
        card_unit("w", "player2", { 1.6, 1, 0 }, "Umberland Shade")
        State.players.player2.hand = { "Ward of Valcaris" }
        activate("a")
        local AV = view("player2")
        AV.journal_ensure()
        if before then
            before(AV)
        end
        local seen = {}
        State._decision_auto_resolver = function(d)
            if
                d.type == "swift_reaction"
                and type(d.context) == "table"
                and d.context.window_type == "damage_about_to_be_dealt"
            then
                local st = AV.prompt_stakes(d)
                seen[#seen + 1] = { pending = st.pending, net = st.damage, note = tostring(st.attacks_note) }
                return { decline = true }
            end
            return nil
        end
        Combat._die_override = die
        Combat._die_override_persist = true
        local res = nil
        APSkills.use_skill("a", "Onslaught", { "w", "w" }, function(r)
            res = r
        end)
        assert.is_table(res, "PRECONDITION: Onslaught resolved")
        assert(res.valid ~= false, "PRECONDITION: " .. tostring(res.reason))
        return seen, AV
    end

    it("FN2a. a skill attack's own graze on a Phasing unit: net 0 (the damage's own attack result)", function()
        local seen = onslaught(2)
        assert.is_true(#seen >= 1, "PRECONDITION: a pre-damage window")
        for _, s in ipairs(seen) do
            assert.are.equal(0, s.net, s.note)
            assert.truthy(s.note:find("Phasing prevents a graze", 1, true), s.note)
        end
    end)

    it("FN2b. a stale graze of the same attacker (absorbed, or 0 damage) never makes a later hit read 0", function()
        local seen = onslaught(19, function()
            -- an earlier graze of `a` on `w` this round whose damage never reached `w`'s pipeline (0 damage)
            Combat.apply_damage(
                "w",
                0,
                { source = "attack", source_unit_id = "a", source_context = { attack_result = "graze" } }
            )
        end)
        assert.is_true(#seen >= 1, "PRECONDITION: a pre-damage window")
        for _, s in ipairs(seen) do
            assert.is_true(s.pending > 0)
            assert.are.equal(s.pending, s.net, s.note)
            assert.falsy(s.note:find("Phasing", 1, true), s.note)
        end
    end)

    it("FN2c. a record that is not this damage's (another dealer, round or game): unknown, never reduced", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("w", "player2", { 1.6, 1, 0 }, "Tragedy of the Wronged")
        local AV = view("player2")
        AV.install_damage_context_hook()
        Combat.apply_damage(
            "w",
            0,
            { source = "attack", source_unit_id = "a", source_context = { attack_result = "graze" } }
        )
        local tc = { source = "attack", source_unit_id = "a", target_id = "w" }
        assert.are.equal("graze", AV.pending_attack_opts("w", tc).result_type, "PRECONDITION: its own record")
        local other = AV.pending_attack_opts("w", { source = "attack", source_unit_id = "b", target_id = "w" })
        assert.is_nil(other.result_type)
        assert.are.equal(9, AV.pending_net("w", 9, nil, other))
        assert.is_nil(AV.pending_attack_opts("w", { source = "spell", source_unit_id = "a" }).result_type)
        State.round = State.round + 1
        assert.is_nil(AV.pending_attack_opts("w", tc).result_type)
        State.round = State.round - 1
        State._game_epoch = (State._game_epoch or 0) + 1
        assert.is_nil(AV.pending_attack_opts("w", tc).result_type)
        State._game_epoch = (State._game_epoch or 0) - 1
        -- a later damage of another source by the same unit (a spell): the record is that damage's, not an attack's
        Combat.apply_damage(
            "w",
            0,
            { source = "spell", source_unit_id = "a", source_context = { attack_result = "graze" } }
        )
        assert.is_nil(AV.pending_attack_opts("w", tc).result_type)
    end)

    it("FN3. the hit window's 'as a graze' figure: Phasing prevents it", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("w", "player2", { 1.6, 1, 0 }, "Tragedy of the Wronged", 2)
        activate("a")
        local res = Combat.resolve_attack("a", "w", "melee", 19)
        assert.are.equal("hit", res.result_type, "PRECONDITION: a hit")
        local AV = view("player2")
        local st = {}
        local s = AV.attack_window_result("hit_scored", { result = res, attack_type = "melee" }, "a", "w", st)
        assert.are.equal(0, st.graze_damage, s)
        assert.truthy(s:find("as a graze it would deal 0 (not lethal)", 1, true), s)
    end)
end)

-- =========================================================================
describe("S270 fix round: the gates", function()
    before_each(fresh)
    after_each(teardown)

    it("FG1. a terrain piece without Boosting names nothing", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        -- a real piece with another skill (Hazardous), the unit standing on it
        local piece = { guid = "tq", card_name = "Noxious Fleshgardens", position = { 0, 0, 0 }, radius = 4 }
        Terrain.register_terrain(piece)
        assert.is_true(Terrain.is_on_terrain("a", State.terrain_pieces[#State.terrain_pieces]), "PRECONDITION: on it")
        local AV = view("player1")
        assert.falsy(table.concat(AV.traits("a"), "; "):find("Boosting", 1, true))
    end)
end)

-- =========================================================================
describe("S270 fix round: the granted-charge NOT OFFERED gates", function()
    before_each(fresh)
    after_each(teardown)

    local function wall(guid, x0, z0, x1, z1)
        local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
        Terrain.register_terrain({
            guid = guid,
            card_name = "Astarian Pathways",
            position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
            footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
    end

    ---`card` (Red) active with a granted entry `ga`; Blue's `x` behind a wall at 7.5, `far` 30" off.
    local function board(card, ga)
        wall("w1", 4.2, -3, 4.8, 3)
        card_unit("u", "player1", { 1.6, 1, 0 }, card)
        card_unit("x", "player2", { 7.5, 1, 0 }, RAIDER)
        card_unit("far", "player2", { 30, 1, 0 }, RAIDER)
        activate("u")
        ga.unit_id = "u"
        State.current_activation.granted_actions = { ga }
        local AV = view("player1")
        return AV
    end

    local function labels(list)
        local out = {}
        for _, g in ipairs(list or {}) do
            out[#out + 1] = g.label
        end
        return table.concat(out, ",")
    end

    it("FC1. a grant that allows a charge: the walled enemy in reach is listed, the far one is not", function()
        local AV = board(RAIDER, { ap_budget = 2, allow_charge = true })
        local got = labels(AV.granted_charge_refusals("u", {}))
        assert.truthy(got:find("charge " .. AV.code("x"), 1, true), got)
        assert.falsy(got:find("charge " .. AV.code("far"), 1, true), got)
    end)

    it("FC2. a grant without a charge, or with too few AP: nothing listed", function()
        local AV = board(RAIDER, { ap_budget = 2 })
        assert.are.equal("", labels(AV.granted_charge_refusals("u", {})))
        State.current_activation.granted_actions[1].allow_charge = true
        State.current_activation.granted_actions[1].ap_budget = 1
        assert.are.equal("", labels(AV.granted_charge_refusals("u", {})))
    end)

    it("FC3. an enemy the engine offers is not listed as refused", function()
        local AV = board(RAIDER, { ap_budget = 2, allow_charge = true })
        assert.are.equal("", labels(AV.granted_charge_refusals("u", { { target_id = "x" } })))
    end)

    it("FC4. a unit the grant's move check refuses (Single Minded): nothing listed", function()
        local AV = board("Uncaged Experiment", { ap_budget = 2, allow_charge = true })
        assert.is_string(
            Actions.granted_move_action_refusal("u", State.current_activation.granted_actions[1], "charge"),
            "PRECONDITION: the engine refuses the charge"
        )
        assert.are.equal("", labels(AV.granted_charge_refusals("u", {})))
    end)
end)

-- =========================================================================
describe("S270: engaged_with on each unit row", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("b", "player2", { 1.6, 1, 0 }, MASHR)
        card_unit("c", "player1", { 10, 1, 0 }, MASHR)
        card_unit("d", "player2", { 11.6, 1, 0 }, MASHR)
        card_unit("f", "player2", { 10, 1, 1.6 }, MASHR)
        card_unit("u", "player1", { -15, 1, 0 }, MASHR)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("a", "b"), "PRECONDITION")
        assert.is_true(Engagement.is_engaged_with("c", "d") and Engagement.is_engaged_with("c", "f"), "PRECONDITION")
        assert.is_false(Engagement.is_engaged_with("d", "f"), "PRECONDITION: allies do not engage")
    end

    local function row(AV, v, uid)
        for _, r in ipairs(v.units) do
            if r.id == AV.code(uid) then
                return r
            end
        end
        return nil
    end

    it("EW1. the engine's pairs by the viewing seat's codes; nil for a unit not engaged", function()
        board()
        local AV = view("player1")
        local v = AV.view(nil, true)
        assert.are.same({ AV.code("b") }, row(AV, v, "a").engaged_with)
        local cw = row(AV, v, "c").engaged_with
        local want = { AV.code("d"), AV.code("f") }
        table.sort(want)
        assert.are.same(want, cw)
        assert.are.same({ AV.code("c") }, row(AV, v, "d").engaged_with)
        assert.is_nil(row(AV, v, "u").engaged_with)
        assert.is_true(row(AV, v, "a").engaged)
    end)

    it("EW2. the other seat's view names the same pairs by its own codes", function()
        board()
        local AV1 = view("player1")
        local c1 = AV1.code("a")
        rawset(_G, "AgentView", nil)
        local AV = view("player2")
        local v = AV.view(nil, true)
        local bw = row(AV, v, "b").engaged_with
        assert.are.same({ AV.code("a") }, bw)
        assert.are_not.equal(c1, AV.code("a"), "PRECONDITION: the codes differ by seat")
    end)
end)

describe("S270 second fix round: kill_plan's PROTECTION line under Relentless", function()
    before_each(fresh)
    after_each(teardown)

    it("FP1. only Relentless attackers: no 'may absorb ... defeat or move them off first' line", function()
        card_unit("a", "player1", { 0, 1, 0 }, "Anga Ravager")
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 4)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE)
        activate("a")
        local AV = view("player1")
        assert.are.equal(1, #AV.protection_absorbers("e"), "PRECONDITION: an absorber")
        local kp = AV.kill_plan("e")
        assert.truthy(kp.text:find(AV.code("a"), 1, true), "PRECONDITION: the plan's step: " .. kp.text)
        assert.falsy(kp.text:find("PROTECTION:", 1, true), kp.text)
        assert.is_nil(kp.absorbed_kill_p)
    end)

    it("FP1 control. a plain attacker: the PROTECTION line stands", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 4)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE)
        activate("a")
        local AV = view("player1")
        assert.truthy(AV.kill_plan("e").text:find("PROTECTION:", 1, true))
    end)
end)

describe("S270 second fix round: Relentless in the net and the hit window", function()
    before_each(fresh)
    after_each(teardown)

    it("FN4. Relentless: an armed ward does not apply either", function()
        card_unit("w", "player2", { 0, 1, 0 }, SHIELDMAGE, 6)
        local AV = view("player2")
        local ward = { { kind = "prevent_damage", data = { target_id = "w", prevention = 5 } } }
        assert.is_true(AV.pending_net("w", 4, ward, {}) < 4, "PRECONDITION: the ward without Relentless")
        assert.are.equal(4, AV.pending_net("w", 4, ward, { relentless = true }))
    end)

    it(
        "FN5. the hit window: a Relentless attacker's graze is not prevented by Phasing (no flag in the context)",
        function()
            card_unit("a", "player1", { 0, 1, 0 }, "Anga Ravager")
            card_unit("w", "player2", { 1.6, 1, 0 }, "Umberland Shade", 2)
            activate("a")
            assert.is_true(Combat.is_relentless("a", "w"), "PRECONDITION: Relentless")
            local res = Combat.resolve_attack("a", "w", "melee", 19)
            local AV = view("player2")
            local st = {}
            local s = AV.attack_window_result("hit_scored", { result = res, attack_type = "melee" }, "a", "w", st)
            assert.is_true((st.graze_damage or 0) > 0, s)
            assert.falsy(s:find("as a graze it would deal 0", 1, true), s)
        end
    )
end)
