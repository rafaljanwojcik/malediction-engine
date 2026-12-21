-- S267: faults in what an agent seat is shown (lua/agent_view.lua), from the pilots' Griza games (2026-12-18). The
-- connector's own halves are in scripts/agent_bridge/tests/test_s267_faults.py.
--
--   A  the helpers and skill attacks: the attack record (STANDOFF) counts a Spirit Master attack; `odds X E with
--      Spirit Master` is made with the master's ACC / POW; BEST SHOTS / kill-plan / RACE list a Spirit Master pair
--      and Fang of the Damned's free attack.
--   B  Spirit Master with no legal pair is not offered; the NOT OFFERED reason says why in one clause.
--   C  Last Wail's grant names Last Wail (never the newest grant card in the lines); its attack facts say ONE action.
--   D  a Spirit at 0 health waiting on its Last Wail is listed (not gone); the race counts its defeat.
--   F  Dilemma of Fate: the target prompt says which effect the opponent chose; the opponent's answer has a line.
--   G  an Umberland Lantern bearer reads Spirit in its traits.
--   H  a banished card is no castable source; a revealed unit put on the table is no longer a known card.
--   I  an absorb names no stale spell; one Regeneration heals (the highest, not the sum).
--   J  the Deadly Bargain banish pick names a carrier's price; Essence Burst's printed cost; the deck-clock loss
--      while ahead; a carrier damaged before a quiet point; the Seeker key (L) in the view.
--
-- Card texts:
--   Spirit Master: "Another Spirit ally within 6 inches performs a melee attack using this unit's ACC, POW, and
--     abilities instead of its own."
--   Fang of the Damned: "Once during this unit's activation, it may suffer 3 damage to perform a free attack. If this
--     attack scores a hit, this unit recovers 5 health."
--   Last Wail: "Whenever a Spirit ally you own is defeated, before removing it from the battlefield, you may have it
--     perform an action that costs up to 2 AP."
-- Every fixture unit is a REAL CARD_DB row. S267_VIEW (an environment variable) loads another agent_view.lua (the
-- pre-fix copy, to watch these fail).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S267_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local GRIZA = "Griza, Lingering Wound" -- Spirit Master 1, ACC 4, a Spirit
local CUSTODIAN = "Brighthold Custodian" -- ACC 2, no subtype (a Spirit with Umberland Lantern)
local LANTERN = "Umberland Lantern"
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12
local GREED = "Tragedy of Greed" -- a Spirit, cost 3
local FANG = "Fang of the Damned"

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
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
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

local function text_of(x)
    if type(x) == "table" then
        return table.concat(x, "\n")
    end
    return tostring(x)
end

local function ids_sorted()
    local ids = {}
    for uid in pairs(State.units) do
        ids[#ids + 1] = uid
    end
    table.sort(ids)
    return ids
end

---A tall terrain piece (a line-of-effect blocker) over the rectangle x0..x1, z0..z1, named after a real card.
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

---Griza `g` (player1) with the Lantern-bearing Custodian `c` at `cpos` and the enemy Raider `e` at `epos`; Griza
---active with `ap` AP.
local function sm_board(cpos, epos, ap)
    card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
    card_unit("c", "player1", cpos, CUSTODIAN)
    equip("c", LANTERN)
    card_unit("e", "player2", epos, RAIDER)
    activate("g")
    if ap then
        State.current_activation.ap_remaining = ap
    end
end

-- =========================================================================
describe("S267 G: the Lantern's Spirit", function()
    before_each(fresh)
    after_each(teardown)

    it("G. an Umberland Lantern bearer reads Spirit in its traits (the engine's own flag)", function()
        card_unit("c", "player1", { 0, 1, 0 }, CUSTODIAN)
        equip("c", LANTERN)
        assert.is_true(State.units.c.spirit_type == true, "PRECONDITION: the Lantern sets spirit_type")
        local AV = view("player1")
        local tr = AV.traits("c")
        local has = false
        for _, t in ipairs(tr) do
            has = has or t == "Spirit"
        end
        assert.is_true(has, AV.json(tr))
    end)
end)

-- =========================================================================
describe("S267 B: Spirit Master is offered only with a legal pair", function()
    before_each(fresh)
    after_each(teardown)

    local function menu_of(AV)
        Phases._prompt_action()
        local d = State.pending_decision
        assert(d and d.type == "action_choose_action", "PRECONDITION: the action menu")
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
        local offered = false
        for _, o in ipairs(opts) do
            offered = offered or o.skill == "Spirit Master"
        end
        local gated = nil
        for _, g in ipairs(AV.cur.gated or {}) do
            if g.label == "skill Spirit Master" then
                gated = g.reason
            end
        end
        return offered, gated
    end

    it('B1. no Spirit within 6": not offered, the reason named', function()
        sm_board({ 12, 1, 0 }, { 13.6, 1, 0 })
        local AV = view("player1")
        local offered, why = menu_of(AV)
        assert.is_false(offered)
        -- S272: each Spirit's own clause (AB.spirit_master_why)
        assert.are.equal("each Spirit ally checked: " .. AV.code("c") .. ': not within 6"', why)
    end)

    it('B2. the Spirit within 6" but its line of effect blocked: the terrain named', function()
        wall("w1", 1.8, -3, 2.2, 3)
        sm_board({ 4, 1, 0 }, { 5.6, 1, 0 })
        assert.is_false(APSkills.spirit_proxy_ok("g", "c"), "PRECONDITION: no line of effect, no proxy")
        local AV = view("player1")
        local offered, why = menu_of(AV)
        assert.is_false(offered)
        assert.truthy(tostring(why):find("line of effect", 1, true), tostring(why))
        assert.truthy(
            tostring(why):find(AV.code("c") .. ': within 6" but line of effect blocked by Astarian Pathways', 1, true),
            tostring(why)
        )
    end)

    it("B3. the Spirit in reach of no enemy: said so", function()
        sm_board({ 4, 1, 0 }, { 20, 1, 0 })
        local AV = view("player1")
        local offered, why = menu_of(AV)
        assert.is_false(offered)
        assert.truthy(tostring(why):find(AV.code("c") .. ": no enemy in its melee reach", 1, true), tostring(why))
    end)

    it("B control. a legal pair: offered, nothing gated", function()
        sm_board({ 4, 1, 0 }, { 5.6, 1, 0 })
        assert.is_true(APSkills.spirit_master_pair_check("g", "c", "e").valid, "PRECONDITION: a legal pair")
        local AV = view("player1")
        local offered, why = menu_of(AV)
        assert.is_true(offered)
        assert.is_nil(why)
    end)
end)

-- =========================================================================
describe("S267 A: the helpers count Spirit Master and Fang", function()
    before_each(fresh)
    after_each(teardown)

    it("A1. a Spirit Master attack is an attack of the seat (the STANDOFF record); a plain one counts once", function()
        sm_board({ 4, 1, 0 }, { 5.6, 1, 0 })
        local AV = view("player1")
        AV.attack_watch_ensure()
        Combat._die_override = 15
        Combat._die_override_persist = true
        local res = nil
        APSkills.use_skill("g", "Spirit Master", { "c", "e" }, function(r)
            res = r
        end)
        assert.is_table(res, "PRECONDITION: the skill resolved")
        assert.is_true(res.valid ~= false, "PRECONDITION: " .. tostring(res.reason))
        local rec = AV.attack_record()
        assert.are.equal(3, rec.last.player1)
        assert.are.equal(1, rec.n.player1)
        -- control: a plain attack fires on_attack_result AND on_attack_resolved: one attack
        State.current_activation = nil
        State.units.c.exhausted = false
        activate("c")
        Actions.perform_attack("c", "e", "melee", function() end)
        assert.are.equal(2, AV.attack_record().n.player1)
    end)

    it("A2. `odds <Spirit> E with Spirit Master` reads the master's ACC through that Spirit", function()
        sm_board({ 4, 1, 0 }, { 5.6, 1, 0 })
        local AV = view("player1")
        Bot.eval_reset()
        local own = Bot.attack_profile("c", "e", "melee", nil)
        Bot.eval_reset()
        local master = Bot.attack_profile("g", "e", "melee", "Spirit Master")
        assert.are_not.equal(own.acc, master.acc, "PRECONDITION: Griza's ACC differs from the Custodian's")
        local t = AV.odds("c", "e", "Spirit Master").text
        assert.truthy(t:find("with Spirit Master of " .. AV.code("g"), 1, true), t)
        assert.truthy(t:find("acc " .. master.acc .. " vs def", 1, true), t)
        assert.truthy(t:find("legal now through " .. AV.code("c"), 1, true), t)
    end)

    it("A3. BEST SHOTS / kill-plan / RACE list Griza's Spirit Master pair (1 AP, no attack of her own)", function()
        sm_board({ 4, 1, 0 }, { 5.6, 1, 0 }, 1)
        State.players.player1.mastery = 39
        local AV = view("player1")
        local ids = ids_sorted()
        local row = nil
        for _, r in ipairs(AV.shot_rows("player1", ids)) do
            if r.unit == AV.code("g") then
                row = r
            end
        end
        assert.is_table(row, "Griza's row")
        assert.are.equal("Spirit Master", row.skill)
        assert.are.equal(AV.code("c"), row.through)
        assert.are.equal(1, row.n)
        local kp = AV.kill_plan("e").text
        assert.truthy(kp:find("Spirit Master through " .. AV.code("c"), 1, true), kp)
        local rc = AV.race("player1", ids, {})
        local by = nil
        for _, k in ipairs(rc.me.defeats or {}) do
            if k.target == AV.code("e") then
                by = table.concat(k.by, ", ")
            end
        end
        assert.truthy(tostring(by):find(AV.code("g") .. " (Spirit Master through " .. AV.code("c") .. ")", 1, true), by)
    end)

    it("A3 Fang. a Fang bearer's plan has one more attack; without Fang the same plan as before", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("a")
        local AV = view("player1")
        local p0 = AV._attack_plan("a", "e")
        assert.is_table(p0)
        assert.is_nil(p0.fang)
        local n0 = p0.n
        equip("a", FANG)
        AV._rc = {}
        local p1 = AV._attack_plan("a", "e")
        assert.are.equal(n0 + 1, p1.n)
        assert.is_true(p1.fang)
        -- once used this activation: no more
        State.current_activation.fang_used = true
        AV._rc = {}
        assert.are.equal(n0, AV._attack_plan("a", "e").n)
    end)
end)

-- =========================================================================
describe("S267 C / D: Last Wail", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's Spirit `s` (Tragedy of Greed, 1 hp) is hit by Blue's Raider; Red has Last Wail. `at` reads the view at
    ---the last_wail prompt and at the granted action's prompt; both answered (yes, then the grant ended).
    local function wail(at)
        Legacies.register("player1", "Last Wail")
        State._legacy_effects.player1 = { "Ihreniv" }
        card_unit("s", "player1", { 1.6, 1, 0 }, GREED, 1)
        card_unit("e", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("x", "player2", { 20, 1, 0 }, RAIDER)
        activate("e")
        local seen = {}
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                seen.last_wail = true
                at("last_wail", d)
                return { last_wail = true }
            end
            if d.player_key == "player1" and d.type:find("granted") then
                seen.granted = d.type
                at("granted", d)
                return "end_granted"
            end
            return nil
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        Actions.perform_attack("e", "s", "melee", function() end)
        return seen
    end

    it("C. the grant names Last Wail with its own text, never the newest grant card in the lines", function()
        local info = nil
        local seen = wail(function(kind, d)
            if kind == "granted" then
                local AV = view("player1")
                AV.C.log = { "Red casts Rush of Salvation on Tragedy of Greed.", "Blue casts Liastrum Stride." }
                info = text_of(AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {}))
            end
        end)
        assert.is_true(seen.last_wail, "PRECONDITION: the Last Wail question")
        assert.is_string(seen.granted, "PRECONDITION: the granted action's prompt")
        assert.truthy(info:find('GRANT Last Wail: "Whenever a Spirit ally you own is defeated', 1, true), info)
        assert.falsy(info:find("Rush of Salvation", 1, true), info)
        assert.falsy(info:find("Liastrum Stride", 1, true), info)
    end)

    it("C control. a spell's grant with no door (Valorous Command) names itself by the engine's record", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 8, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 9.6, 1, 0 }, RAIDER)
        State.players.player1.hand = { "Valorous Command" }
        activate("c")
        local AV = view("player1")
        AV.attack_watch_ensure()
        AV.C.log = { "Red casts Liastrum Stride." }
        local info = nil
        State._decision_auto_resolver = function(d)
            if d.type == "action_select_spell_target" then
                return { targets = { "b" } }
            end
            if d.type:find("granted") and d.player_key == "player1" then
                info = text_of(AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {}))
                return "end_granted"
            end
            return "end"
        end
        Phases._action_spell("player1", "Valorous Command", nil)
        assert.is_string(info, "PRECONDITION: the granted attack's prompt")
        assert.truthy(info:find('GRANT Valorous Command: "An ally performs an attack."', 1, true), info)
        assert.falsy(info:find("Liastrum Stride", 1, true), info)
    end)

    it("C. during the Last Wail action, its attack facts say ONE action (no 'N more attacks' from the AP)", function()
        local words = nil
        wail(function(kind)
            if kind == "granted" then
                local AV = view("player1")
                local _, w = AV.more_attacks("s", "x")
                words = w
            end
        end)
        assert.truthy(tostring(words):find("acts through Last Wail: ONE action", 1, true), tostring(words))
        assert.falsy(tostring(words):find("more attacks after this one", 1, true), tostring(words))
    end)

    it("D. at the Last Wail question the Spirit is listed (defeated, to act once) and the race counts it", function()
        local row, me_m, opp_m = nil, nil, nil
        wail(function(kind, d)
            if kind == "last_wail" then
                -- the connector reads the view while the question is up (the pending decision)
                State.pending_decision = d
                local AV = view("player1")
                local v = AV.view(nil, true)
                for _, u in ipairs(v.units) do
                    if u.id == AV.code("s") then
                        row = u
                    end
                end
                me_m, opp_m = v.race and v.race.me and v.race.me.mastery, v.race and v.race.opp and v.race.opp.mastery
                if not me_m then
                    local rc = AV.race("player1", ids_sorted(), {})
                    me_m, opp_m = rc.me.mastery, rc.opp.mastery
                end
                State.pending_decision = nil
            end
        end)
        assert.is_table(row, "the Spirit at 0 health is listed")
        assert.is_true(row.wail)
        assert.are.equal(0, row.hp)
        assert.are.equal(0, me_m)
        assert.are.equal(Combat.defeat_mastery(GREED), opp_m, "the enemy's total counts the pending defeat")
    end)
end)

-- =========================================================================
describe("S267 F: Dilemma of Fate", function()
    before_each(fresh)
    after_each(teardown)

    it("F. the target prompt names the opponent's choice; the opponent's answer has a line for the caster", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER, 4)
        card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
        State.players.player1.hand = { "Dilemma of Fate" }
        activate("c")
        local AV = view("player1")
        local mode_d, info = nil, nil
        State._decision_auto_resolver = function(d)
            if d.type == "action_select_spell_slot_mode" and d.player_key == "player2" then
                mode_d = d
                return { card_name = "heal" }
            end
            if d.type == "action_select_spell_target" and d.player_key == "player1" then
                info = text_of(AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {}))
                return { targets = { "c" } }
            end
            return "end"
        end
        Phases._action_spell("player1", "Dilemma of Fate", nil)
        assert.is_table(mode_d, "PRECONDITION: the opponent was asked")
        assert.is_string(info, "PRECONDITION: the target prompt")
        assert.truthy(info:find("DILEMMA OF FATE: your opponent chose the heal", 1, true), info)
        local line = AV.opp_answer_text(mode_d, "heal", { card_name = "heal" }, "heal", function()
            return false
        end)
        assert.truthy(tostring(line):find("chose: heal", 1, true), tostring(line))
    end)
end)

-- =========================================================================
describe("S267 H: stale public-card lines", function()
    before_each(fresh)
    after_each(teardown)

    it("H1. a banished card is no castable source; with copies still to come it says so", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        local AV = view("player1")
        AV.played = { player1 = {}, player2 = { ["Amblis Transposition"] = 1 } }
        State.players.player2.banish = { "Amblis Transposition" }
        assert.are.equal(0, #AV.known_spells("player2"), AV.json(AV.known_spells("player2")))
        -- a printed list with two copies: one banished, one still to come
        State.players.player2.standard_list = { "Amblis Transposition", "Amblis Transposition" }
        local ks = AV.known_spells("player2")
        assert.are.equal(1, #ks)
        assert.truthy(ks[1].from:find("1 still to come", 1, true), ks[1].from)
    end)

    it("H2. a revealed card put on the table is no longer a known card", function()
        local AV = view("player1")
        State._legacy_effects.player2 = { "Chaotic Impulse" }
        State.players.player2.legacy_card = "Effigy of Chaos"
        AV.note_known_top("player2", "Akhenzan Shieldmage", "Chaotic Impulse")
        assert.are.equal(1, #AV.known_cards("player1"), "PRECONDITION: known")
        card_unit("k", "player2", { 10, 1, 0 }, "Akhenzan Shieldmage")
        local kc = AV.known_cards("player1")
        assert.are.equal(0, #kc, AV.json(kc))
    end)
end)

-- =========================================================================
describe("S267 I: labels", function()
    before_each(fresh)
    after_each(teardown)

    it("I1. an absorb of an attack's damage names no spell left open by an earlier cast", function()
        card_unit("b", "player2", { 0, 1, 0 }, "Akhenzan Shieldmage")
        card_unit("t", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("a", "player1", { 3.2, 1, 0 }, RAIDER)
        local AV = view("player1")
        stub(AV, "spell_frame", function()
            return { name = "Liastrum Discharge", seat = "player2" }
        end)
        AV.note_damage("t", { source = "attack", source_unit_id = "a" })
        local d = {
            type = "damage_absorb",
            player_key = "player2",
            context = { bearer_id = "b", target_id = "t", damage = 1, source_label = "Protection" },
        }
        local w = AV.opp_answer_text(d, "absorb", { absorb = true }, "absorb", function()
            return false
        end)
        assert.truthy(tostring(w):find("absorbs", 1, true), tostring(w))
        assert.falsy(tostring(w):find("Liastrum Discharge", 1, true), tostring(w))
    end)

    it("I2. Regeneration and Bestow Regeneration heal by the highest only", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Muq'Tovor, Bodybreaker", 8)
        card_unit("r", "player1", { 2.5, 1, 0 }, "Revalis Penitent")
        local AV = view("player1")
        local ad = AV.activation_damage("m")
        assert.is_table(ad)
        assert.are.equal(3, ad.heal, AV.json(ad.parts))
        assert.falsy(ad.text:find("Bestow Regeneration", 1, true), ad.text)
    end)
end)

-- =========================================================================
describe("S267 J / L: facts", function()
    before_each(fresh)
    after_each(teardown)

    it("J1. the Deadly Bargain banish pick names a relic carrier's price", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("k", "player1", { 4, 1, 0 }, CUSTODIAN)
        equip("k", FANG)
        card_unit("e", "player2", { 20, 1, 0 }, RAIDER)
        State.players.player1.hand = { "Deadly Bargain" }
        activate("c")
        Phases._action_spell("player1", "Deadly Bargain", nil)
        local pd = State.pending_decision
        assert.is_table(pd, "PRECONDITION: the banish pick")
        local AV = view("player1")
        local opts = AV.options({ pk = "player1", kind = "decision", decision = pd })
        local txt = nil
        for _, o in ipairs(opts) do
            if o.target == AV.code("k") then
                txt = o.text
            end
        end
        assert.truthy(
            tostring(txt):find("equips the relic, banishing it loses its relic, costs you 10 mastery", 1, true),
            txt
        )
        assert.truthy(tostring(txt):find("husk at (", 1, true), txt)
    end)

    it("J2. ahead on mastery and short of cards first: the deck clock is named", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 6, 1, 0 }, RAIDER)
        State.players.player1.mastery, State.players.player2.mastery = 32, 10
        State.players.player1.deck = {}
        State.players.player2.deck = { "Healing Light", "Healing Light", "Healing Light", "Healing Light" }
        local AV = view("player1")
        local st = AV.deck_end_standing("player1")
        assert.are.equal("you lose", st.result, "PRECONDITION: the clock loss")
        local w = AV.losing_risk_words("c", { kind = "charge" })
        assert.truthy(tostring(w):find("your deck runs out first, though you lead on mastery 32 to 10", 1, true), w)
    end)

    it("J3. a carrier damaged since the last quiet window is named once", function()
        card_unit("k", "player1", { 0, 1, 0 }, CUSTODIAN)
        equip("k", FANG)
        card_unit("e", "player2", { 6, 1, 0 }, RAIDER)
        local AV = view("player1")
        AV.attack_watch_ensure()
        Combat.apply_damage("k", 2, { source = "spell" })
        -- S269: a pure read (the connector keeps which rows it reported: test_s269_*.py)
        local hit = AV.quiet_carriers_hit("player1")
        assert.are.equal(1, #hit)
        assert.are.equal(AV.code("k"), hit[1].unit)
        assert.are.equal(2, hit[1].amount)
        assert.are.equal("a spell", hit[1].source)
        assert.are.same(hit, AV.quiet_carriers_hit("player1"))
    end)

    it("J4. Essence Burst's prompt says the printed cost", function()
        local AV = view("player1")
        local t = AV.CHOICE_INFO.essence_burst({ pk = "player1" }, {}, { card_name = "Healing Light", cost = 2 })
        assert.truthy(t:find("printed cost", 1, true), t)
    end)

    it("L. the view names the seat's Seeker key", function()
        State.players.player1.seeker_card = "Countess Morrida Umberland"
        State.players.player1.legacy_card = "Soul-Stitcher"
        local AV = view("player1")
        local v = AV.view(nil, true)
        assert.are.equal("Countess Morrida Umberland", v.me.seeker)
        assert.are.equal("morrida", v.me.seeker_key)
        assert.are.equal("liena", AV.seeker_key("Kar-Mamok"))
        assert.are.equal("liena", AV.seeker_key(nil, "Liena, Who Dreams"))
    end)
end)

-- =========================================================================
-- S276 (run 5 triage): C the Spirit Master target prompt states the reach rule up front; I the one-step command form
-- the view suggests is the handbook's, with a comma between the two targets
describe("S276 C / I: Spirit Master's prompt and step form", function()
    before_each(fresh)
    after_each(teardown)

    it("C. the Spirit Master target prompt says the Spirit's own Reach does not count", function()
        sm_board({ 4, 1, 0 }, { 5.6, 1, 0 })
        local AV = view("player1")
        local sm = APSkills.DEFINITIONS["Spirit Master"].multi_target
        local ctx = {
            skill_name = "Spirit Master",
            unit_id = "g",
            valid_targets = { { unit_id = "c" }, { unit_id = "e" } },
            max_targets = sm.max,
            min_targets = sm.min,
            distinct = sm.distinct,
        }
        local d = { type = "action_select_skill_target", player_key = "player1", context = ctx }
        local info = tostring(AV.prompt_info({ pk = "player1" }, d, ctx, {}))
        assert.truthy(info:find("Spirit Master: your Spirit ally and the enemy", 1, true), "PRECONDITION: " .. info)
        assert.truthy(info:find("a Spirit's own Reach does not count", 1, true), info)
        -- another distinct picker says nothing of it
        ctx.skill_name = "Sweep"
        local other = tostring(AV.prompt_info({ pk = "player1" }, d, ctx, {}))
        assert.is_nil(other:find("Reach does not count", 1, true), other)
    end)

    it("I. the suggested Spirit Master step has a comma between the Spirit and the enemy", function()
        sm_board({ 4, 1, 0 }, { 5.6, 1, 0 })
        local AV = view("player1")
        local c, e = AV.code("c"), AV.code("e")
        local want = "'skill Spirit Master on " .. c .. ", " .. e .. "'"
        local now = AV.plan_tag({ skill = "Spirit Master", through = c, via = "now" }, "e")
        assert.truthy(now:find(want, 1, true), now)
        local mv = AV.plan_tag({ skill = "Spirit Master", through = c, via = "move", x = 1, z = 2 }, "e")
        assert.truthy(mv:find(want, 1, true), mv)
        local t = AV.odds("c", "e", "Spirit Master").text
        assert.truthy(t:find("legal now through " .. c, 1, true), "PRECONDITION: " .. t)
        assert.truthy(t:find(want, 1, true), t)
    end)
end)

describe("S276 A: a Spirit Master step in the kill plan", function()
    before_each(fresh)
    after_each(teardown)

    it("A-SM. 'falls first' names the Spirit too: the step needs both", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("s", "player1", { 4, 1, 0 }, GREED)
        card_unit("e", "player2", { 5.6, 1, 0 }, RAIDER)
        card_unit("f", "player2", { -14, 1, 14 }, RAIDER)
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Engagement.update()
        local AV = view("player1")
        local r = AV.kill_plan("e")
        local sm = nil
        for _, st in ipairs(r.plan) do
            if st.skill == "Spirit Master" then
                sm = st
            end
        end
        assert.is_table(sm, "PRECONDITION: a Spirit Master step: " .. r.text)
        assert.is_true(#r.plan > 1 and (sm.enemy_before or 0) > 0, "PRECONDITION: an enemy activation first")
        assert.truthy(r.text:find("if " .. sm.unit .. " or " .. sm.through .. " falls first: kill ", 1, true), r.text)
    end)
end)
