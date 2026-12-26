-- S272 fix round 5: the view faults the round-4 reviewers found (scratchpad review s4_numbers.md N1-N8, s4_labels.md
-- F1-F7, s4_drift.md D3, D7). Every fixture unit and item is a REAL CARD_DB row; where the engine can settle a figure
-- (Caldera's Fist, Distract), the test plays the real attack through to the end and compares.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S272_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, HP 6
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12, POW 4/2
local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection 1
local CUSTODIAN = "Brighthold Custodian" -- Distract, DEF 11, HP 10
local KIN = "Disgraced Kinship" -- Onslaught
local GREED = "Tragedy of Greed"
local FORGE = "Will of the Forge" -- legacy: Hammerhaft's Heritage, Caldera's Fist
local HELMET = "Horned Helmet" -- Power 1, Knockback 4
local AMULET = "Amulet of Vigor" -- Max Health 3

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

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert(ok, "fixture: equip " .. item .. ": " .. tostring(why))
end

local function ids_sorted()
    local ids = {}
    for uid in pairs(State.units) do
        ids[#ids + 1] = uid
    end
    table.sort(ids)
    return ids
end

local function row_of(AV, a, t)
    for _, r in ipairs(AV.shot_rows("player1", ids_sorted())) do
        if r.unit == AV.code(a) and r.target == AV.code(t) then
            return r
        end
    end
    return nil
end

local function fist_seat(pk)
    State._legacy_effects[pk] = { FORGE }
    -- the engine's own handler (effects/legacies.lua), so an attack played through raises the real prompt
    Legacies.register(pk, "Caldera's Fist")
end

---The agent bridge's damage record (scripts/agent_bridge/bridge.lua: AB.note_damage at Combat.apply_damage's entry),
---so a prompt raised inside the damage reads the attack's own result, as in a real game.
local function record_damage()
    local real = Combat.apply_damage
    stub(Combat, "apply_damage", function(tid, amount, context, ...)
        if AgentView and AgentView.note_damage and State.units[tid] then
            AgentView.note_damage(tid, context)
        end
        return real(tid, amount, context, ...)
    end)
end

---A tall terrain obstacle (an octagon round (cx, cz), radius r).
local function tall(guid, cx, cz, r)
    local poly = {}
    for k = 0, 7 do
        local a = k * math.pi / 4
        poly[#poly + 1] = { cx + r * math.cos(a), cz + r * math.sin(a) }
    end
    Terrain.register_terrain({
        guid = guid,
        card_name = "S273 tall " .. guid,
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

---The pending AP-grant menu for `uid`, its context built by the engine's own functions as phases.lua builds it.
local function grant_pending(uid, entry)
    entry.unit_id = uid
    entry.action = "ap_action"
    local cts = Phases._granted_charge_shift_offer(uid, entry)
    State.pending_decision = {
        type = "action_granted_ap_choose",
        unit_id = uid,
        player_key = State.units[uid].owner,
        context = {
            unit_id = uid,
            ap_budget = entry.ap_budget,
            charge_targets = cts,
            available_skills = APSkills.get_grantable_skills(uid, entry.ap_budget, entry),
        },
    }
end

-- =========================================================================
describe("S273 N: Caldera's Fist as the engine plays it", function()
    before_each(fresh)
    after_each(teardown)

    it("N1. an item that gives Max Health costs the target that health: no save (Amulet of Vigor)", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 2)
        equip("e", AMULET) -- health 2 -> 5
        activate("a")
        local AV = view("player1")
        local r0 = row_of(AV, "a", "e")
        assert.are.equal(5, State.units.e.health, "PRECONDITION: the Amulet's +3")
        fist_seat("player2")
        AV = view("player1")
        -- BEST SHOTS: the enemy cannot save it with the Amulet (destroying it costs 3 health for 2 damage)
        local r = row_of(AV, "a", "e")
        assert.are.equal(r0.kill, r.kill, AV.json(r))
        assert.is_nil(r.fist, AV.json(r))
        assert.are.same({ 3 }, AV.fist_losses("e"))
        -- one hit of 5 on 5 health: destroying the Amulet takes health 5 -> 2 and the hit 5 -> 3: still dead
        local sw = { { p = { hit = 1 }, dmg = { hit = 5 } } }
        assert.are.equal(1, AV.swings_kill_fist(sw, 5, AV.fist_losses("e")))
    end)

    it("N1 engine. the same hit played: the Amulet destroyed for '-2' and the target still dies", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 1)
        equip("e", AMULET) -- health 1 -> 4: a hit of 4 is lethal
        fist_seat("player2")
        activate("a")
        local used = false
        State._decision_auto_resolver = function(d)
            if d.type == "calderas_fist" then
                for _, o in ipairs(d.context.options) do
                    if o.label:find("-2 dmg", 1, true) then
                        used = true
                        return { card_name = o.name }
                    end
                end
            end
            return { decline = true }
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        Actions.perform_attack("a", "e", "melee", function() end)
        assert.is_true(used, "PRECONDITION: the Fist offered and used " .. tostring(State._last_decision_drain_error))
        assert.is_true(State.units.e == nil or (State.units.e.health or 0) <= 0, "the engine: still dead")
    end)

    it("N2. the attacker's own item takes its POW share before the +2 (absorb prompt, Horned Helmet)", function()
        -- b3a_s4 L99's shape: absorbed, then the Fist on the damage past the absorber
        card_unit("m", "player1", { 1.6, 1, 0 }, MASHR, 6)
        card_unit("s", "player1", { 2.6, 1, 1.4 }, SHIELDMAGE, 2)
        card_unit("a", "player2", { 0, 1, 0 }, RAIDER)
        equip("a", HELMET)
        fist_seat("player2")
        activate("a")
        view("player1")
        record_damage()
        local st = nil
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" and not st then
                st = AgentView.prompt_stakes(d)
                return { absorb = true }
            end
            if d.type == "calderas_fist" then
                for _, o in ipairs(d.context.options) do
                    if o.label:find(HELMET .. " (+2 dmg)", 1, true) then
                        return { card_name = o.name }
                    end
                end
            end
            return { decline = true }
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        Actions.perform_attack("a", "m", "melee", function() end)
        assert.is_table(st, "PRECONDITION: the absorb prompt")
        assert.is_number(st.protected_hp_after_fist, tostring(st.attacks_note))
        -- the Helmet's own +1 comes off first: net +1, not +2
        assert.are.equal(math.max(0, st.protected_hp_after - 1), st.protected_hp_after_fist, st.attacks_note)
        -- and the engine agrees
        local hp = State.units.m and State.units.m.health or 0
        assert.are.equal(st.protected_hp_after_fist, math.max(0, hp), st.attacks_note)
    end)

    it("N3. Distract leaves 1, then the attacker's Fist +2: after_reaction is LETHAL (engine plays it)", function()
        card_unit("m", "player1", { 1.6, 1, 0 }, CUSTODIAN, 3)
        card_unit("a", "player2", { 0, 1, 0 }, RAIDER)
        equip("a", AMULET) -- no damage share; its Max Health leaves the Raider standing
        fist_seat("player2")
        activate("a")
        view("player1")
        record_damage()
        local st, used = nil, false
        State._decision_auto_resolver = function(d)
            if d.type == "distract" and not st then
                st = AgentView.prompt_stakes(d)
                return { distract = true }
            end
            if d.type == "calderas_fist" then
                for _, o in ipairs(d.context.options) do
                    if o.label:find("+2 dmg", 1, true) then
                        used = true
                        return { card_name = o.name }
                    end
                end
            end
            return { decline = true }
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        Actions.perform_attack("a", "m", "melee", function() end)
        assert.is_table(st, "PRECONDITION: the Distract prompt")
        assert.is_table(st.after_reaction)
        assert.are.equal(1, st.after_reaction.damage)
        assert.is_true(st.after_reaction.lethal, AgentView.json(st))
        assert.are.equal(3, st.after_reaction.damage_fist)
        assert.is_true(used, "PRECONDITION: the engine offered the +2")
        assert.is_true(State.units.m == nil or (State.units.m.health or 0) <= 0, "the engine: Distract, +2, dead")
    end)

    it("N7/D3. with Protection AND the Fist, the 'if it does not' figure still has the absorb in it", function()
        local AV = view("player1")
        -- one swing of 4 on 3 health; a Protection 1 absorber with 2 health; one item (no Max Health)
        local sw = { { p = { hit = 1 }, dmg = { hit = 4 } } }
        local both = AV.swings_kill_defended(sw, 3, { fist = { 0 }, per = 1, pool = 2 })
        local no_fist = AV.swings_kill_defended(sw, 3, { per = 1, pool = 2 })
        local no_abs = AV.swings_kill_defended(sw, 3, { fist = { 0 } })
        assert.are.equal(0, both)
        assert.are.equal(0, no_fist, "absorbed: 2 of 4 taken, 2 left, 3 health: survives")
        assert.are.equal(0, no_abs, "4 - 2 = 2 on 3 health: survives")
        -- a hit of 6: absorbed alone leaves 4 (dead), Fist alone 4 (dead), both: 4 - 2 = 2 (survives)
        local sw6 = { { p = { hit = 1 }, dmg = { hit = 6 } } }
        assert.are.equal(1, AV.swings_kill_defended(sw6, 3, { per = 1, pool = 2 }))
        assert.are.equal(1, AV.swings_kill_defended(sw6, 3, { fist = { 0 } }))
        assert.are.equal(0, AV.swings_kill_defended(sw6, 3, { fist = { 0 }, per = 1, pool = 2 }))
    end)

    it("N8. Persist and the Fist together (hp 5, three hits of 3): each alone fails, together it survives", function()
        -- (the review's own board, hp 6 and two hits of 4, is saved by Persist alone: 4, then 8 -> Persist, 1 left)
        local AV = view("player1")
        local h = { p = { hit = 1 }, dmg = { hit = 3 } }
        local sw = { h, h, h }
        assert.are.equal(1, AV.swings_kill_persist(sw, 5))
        assert.are.equal(1, AV.swings_kill_fist(sw, 5, { 0 }))
        assert.are.equal(0, AV.swings_kill_defended(sw, 5, { persist = true, fist = { 0 } }))
        -- the old combination took the lower of the two separate figures
        assert.are.equal(1, math.min(AV.swings_kill_persist(sw, 5), AV.swings_kill_fist(sw, 5, { 0 })))
    end)

    it("N8 rows. BEST SHOTS and the kill plan count Persist with the Fist on a real target", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, "Dead-at-Arms", 6)
        equip("e", HELMET)
        fist_seat("player2")
        activate("a")
        local AV = view("player1")
        assert.is_true(AV.persist_ready("e"), "PRECONDITION: Persist ready")
        local plan = AV.attack_plan("a", "e")
        local sw = AV.plan_swings("a", "e", plan, AV.profile_at("a", "e", plan))
        local hp = State.units.e.health
        local want = AV.swings_kill_defended(sw, hp, { persist = true, fist = { 0 } })
        local r = row_of(AV, "a", "e")
        assert.are.equal(AV.pct_n(want), r.kill, AV.json(r))
        assert.are.equal(AV.pct_n(AV.swings_kill_persist(sw, hp)), r.kill_nofist, AV.json(r))
        local kp = AV.kill_plan("e")
        assert.are.equal(want, kp.fist_kill, kp.text)
    end)

    it("D3 rows. with an absorber AND the Fist: 'if it does not' is the absorbed figure, not the plain one", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 5)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE)
        equip("e", HELMET)
        fist_seat("player2")
        activate("a")
        local AV = view("player1")
        local plan = AV.attack_plan("a", "e")
        local sw = AV.plan_swings("a", "e", plan, AV.profile_at("a", "e", plan))
        local hp = State.units.e.health
        local abs = AV.protection_absorbers("e")
        assert.are.equal(1, #abs, "PRECONDITION: the Shieldmage may absorb")
        local plain = AV.swings_kill(sw, hp)
        local absorbed = AV.swings_kill_absorbed(sw, hp, abs[1].level, abs[1].hp)
        assert.is_true(absorbed < plain - 0.05, "PRECONDITION: the absorb matters here")
        local r = row_of(AV, "a", "e")
        assert.is_number(r.kill_nofist, AV.json(r))
        -- the figure without the Fist keeps the absorb in it (never the plain, neither-defence one)
        assert.is_true(r.kill_nofist <= AV.pct_n(absorbed), AV.json(r))
        assert.is_true(r.kill <= r.kill_nofist, AV.json(r))
        assert.is_true(r.kill <= r.kill_unabsorbed, AV.json(r))
    end)
end)

-- =========================================================================
describe("S273 G: a one-action grant (Last Wail, an AP grant)", function()
    before_each(fresh)
    after_each(teardown)

    it("N4. a grant that allows no charge: no charge plan (Adrenaline Rush: budget 1)", function()
        card_unit("b", "player1", { -20, 1, 10 }, MASHR)
        -- S278 (faults7 #4): no Dash unit (one now moves free and attacks twice instead of charging)
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 5, 1, 0 }, MASHR)
        activate("b")
        local AV = view("player1")
        local p0 = AV.attack_plan("a", "e")
        assert.is_true(p0 ~= nil and p0.via == "charge", "PRECONDITION: a charge as if activated")
        grant_pending("a", { ap_budget = 1 })
        AV = view("player1")
        local p, why = AV.attack_plan("a", "e")
        assert.is_nil(p, AV.json(p or {}))
        assert.truthy(tostring(why):find("ONE action", 1, true), tostring(why))
    end)

    it("N4 charge. a grant whose offer lists the charge (Unstoppable Rush): the charge, one attack", function()
        card_unit("b", "player1", { -20, 1, 10 }, MASHR)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 5, 1, 0 }, MASHR)
        activate("b")
        grant_pending("a", { ap_budget = 2, allow_charge = true, allow_shift = true })
        assert.is_true(#State.pending_decision.context.charge_targets > 0, "PRECONDITION: the engine offers it")
        local AV = view("player1")
        local p = AV.attack_plan("a", "e")
        assert.is_table(p)
        assert.are.equal("charge", p.via)
        assert.are.equal(1, p.n)
    end)

    it("N4 move. no move-then-attack under a grant: the move ends it", function()
        card_unit("b", "player1", { -20, 1, 10 }, MASHR)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 5, 1, 0 }, MASHR)
        tall("w", 2.5, 0, 1)
        activate("b")
        local AV = view("player1")
        local p0 = AV.attack_plan("a", "e")
        assert.is_true(p0 ~= nil and p0.via == "move", "PRECONDITION: a move then an attack: " .. AV.json(p0 or {}))
        grant_pending("a", { ap_budget = 2, allow_charge = true, allow_shift = true })
        AV = view("player1")
        local p = AV.attack_plan("a", "e")
        assert.is_nil(p, AV.json(p or {}))
    end)

    it("N5. a 2-AP grant may use Onslaught: its three attacks (the grant's own skill list)", function()
        card_unit("b", "player1", { -20, 1, 10 }, MASHR)
        card_unit("k", "player1", { 0, 1, 0 }, KIN)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("b")
        grant_pending("k", { ap_budget = 2, allow_charge = true, allow_shift = true })
        local offered = false
        for _, s in ipairs(State.pending_decision.context.available_skills) do
            offered = offered or s.skill_name == "Onslaught"
        end
        assert.is_true(offered, "PRECONDITION: the engine offers Onslaught in the grant")
        local AV = view("player1")
        local p = AV.attack_plan("k", "e")
        assert.is_table(p)
        assert.are.equal("Onslaught", p.skill, AV.json(p))
        assert.are.equal(3, p.n, AV.json(p))
    end)
end)

-- =========================================================================
describe("S273 S: a multi-attack series ends at its first gone target", function()
    before_each(fresh)
    after_each(teardown)

    it("N6/D7. the series words say it ENDS (skills.lua), not that a later one is skipped", function()
        card_unit("k", "player2", { 0, 1, 0 }, KIN)
        card_unit("m", "player1", { 1.6, 1, 0 }, MASHR)
        card_unit("n", "player1", { -1.6, 1, 0 }, MASHR)
        activate("k")
        Actions.skill_series_mark("k", "Onslaught", 1, { "m", "m", "n" }, 3)
        local AV = view("player1")
        local left, txt = AV.more_attacks("k", "m")
        assert.are.equal(2, left)
        assert.truthy(txt:find("ENDS at the first of them that is gone or out of melee reach", 1, true), txt)
        assert.is_nil(txt:find("each only while its target stands", 1, true), txt)
    end)
end)

-- =========================================================================
describe("S273 F: menu rows and labels", function()
    before_each(fresh)
    after_each(teardown)

    local function menu_rows(AV)
        Phases._prompt_action()
        local d = State.pending_decision
        assert(d and d.type == "action_choose_action", "PRECONDITION: the action menu")
        local item = { pk = "player1", kind = "decision", decision = d }
        return AV.options(item), item
    end

    ---The bot-list move rows (delivered by index, `o.i`) of the menu of an open board, each with the answer's own
    ---destination and its plain tenth: the rows whose plain tenth the engine's move check refuses. (A Mashr's listed
    ---full-SPD moves on an open board: their tenths round out past the speed, as h3p_s2's "move@(9.6,1.5)" did
    ---against an obstacle.)
    local function listed_moves(AV, rows)
        local out = {}
        for k, o in ipairs(rows) do
            if o.kind == "move" and o.i then
                local dest = AV.cur.list[o.i].value.destination
                local tx = math.floor(dest[1] * 10 + 0.5) / 10
                local tz = math.floor(dest[3] * 10 + 0.5) / 10
                local plain = AV.vm("m", { tx, 1, tz })
                out[#out + 1] = {
                    k = k,
                    o = o,
                    dest = dest,
                    copy = { dest[1], dest[2], dest[3] },
                    tx = tx,
                    tz = tz,
                    refused = plain.valid ~= true,
                }
            end
        end
        return out
    end

    it("F1. a bot-list move row (h3p_s2 '5=move@(9.6,1.5)'): its printed point passes when typed back", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { -20, 1, 20 }, RAIDER)
        activate("m")
        local AV = view("player1")
        local rows, item = menu_rows(AV)
        local lm = listed_moves(AV, rows)
        local refused = 0
        for _, x in ipairs(lm) do
            refused = refused + (x.refused and 1 or 0)
            local typed =
                AV.vm("m", { tonumber(string.format("%.1f", x.o.x)), 1, tonumber(string.format("%.1f", x.o.z)) })
            assert.is_true(typed.valid == true, "typed back refused: " .. AV.json(x.o) .. " " .. AV.json(x.dest))
        end
        assert.is_true(refused > 0, "PRECONDITION: a listed move whose plain tenth the engine refuses")
        -- the index delivers the printed point; the bot's own answer is left as it was
        local engine_rows = AV.rows(item, "local")
        for _, x in ipairs(lm) do
            if x.refused then
                local k = nil
                for idx, f in ipairs(AV.cur.full) do
                    if f.i == x.o.i then
                        k = idx
                    end
                end
                local v = engine_rows[k].value
                assert.are.equal(x.o.x, v.destination[1])
                assert.are.equal(x.o.z, v.destination[3])
                assert.are.same(x.copy, x.dest)
            end
        end
    end)

    it("F6. a snapped move row's warnings are read at the point it prints", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { -20, 1, 20 }, RAIDER)
        activate("m")
        local AV = view("player1")
        local asked = {}
        local real_lw = AV.landing_warning
        stub(AV, "landing_warning", function(uid, p, ...)
            asked[#asked + 1] = { p[1], p[3] }
            return real_lw(uid, p, ...)
        end)
        local rows = menu_rows(AV)
        local n = 0
        for _, x in ipairs(listed_moves(AV, rows)) do
            if x.refused and not (x.o.x == x.tx and x.o.z == x.tz) then
                n = n + 1
                local at_printed, at_refused = false, false
                for _, p in ipairs(asked) do
                    at_printed = at_printed or (p[1] == x.o.x and p[2] == x.o.z)
                    at_refused = at_refused or (p[1] == x.tx and p[2] == x.tz)
                end
                assert.is_true(at_printed, "no warning read at the printed point " .. AV.json(x.o))
                assert.is_false(at_refused, "a warning read at the refused tenth " .. x.tx .. "," .. x.tz)
            end
        end
        assert.is_true(n > 0, "PRECONDITION: a snapped row")
    end)

    -- S289 (December 2026 FAQ p26, IHRENIV; owner: the action continues): was "the free hit BEFORE its shot can
    -- defeat it and cancel it: LETHAL".
    it("F2. a Last Wail shooter engaged: the free hit BEFORE its shot cannot defeat it again: not LETHAL", function()
        card_unit("w", "player1", { 0, 1, 0 }, GREED, 1)
        card_unit("e1", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("e2", "player2", { -8, 1, 0 }, MASHR)
        Engagement.update()
        State.pending_decision = {
            type = "last_wail",
            unit_id = "w",
            player_key = "player1",
            context = { unit_id = "w", ap = 2 },
        }
        local AV = view("player1")
        local ans = AV.attack_answers("w", "e2", "ranged")
        assert.is_table(ans, "PRECONDITION: the free hit is named")
        assert.is_table(ans.free_hits)
        assert.is_falsy(ans.lethal, AV.json(ans))
        assert.truthy(ans.text:find("BEFORE its attack but cannot defeat it again", 1, true), ans.text)
    end)

    it("F3. a charge that leaves the claimer it is engaged with no longer denies that claimer", function()
        -- S308 (triage5 class 2): the charge's landing was 0.5" from the husk judged, which stops every claim there
        -- (Endgame.can_claim_relic step 5), not the branch under test: that husk (h0) stays where it was as the
        -- obstacle that bends the charge's landing, and the claims judged are on another husk (h1) far from it
        State.husks.h0 = { husk_id = "h0", position = { 0, 1, 0 }, active = true }
        State.husks.h1 = { husk_id = "h1", position = { 4.5, 1, 3 }, active = true }
        card_unit("ca", "player1", { -1.4, 1, 0 }, MASHR)
        card_unit("cb", "player1", { 0.9, 1, 1.1 }, MASHR)
        -- S278 (faults7 #4): no Dash charger (a Dash unit now moves free and attacks twice instead of charging)
        card_unit("e", "player2", { -1.4, 1, -2.0 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        -- the branch under test only: E cannot walk into the husk's claim range itself (that denies every claim by
        -- another reason, standing within 1")
        local real_ml = AV.moves_left
        stub(AV, "moves_left", function(uid)
            if uid == "e" then
                return 0, 0
            end
            return real_ml(uid)
        end)
        assert.is_true(Engagement.is_engaged_with("e", "ca"), "PRECONDITION: E engaged with A")
        assert.is_false(Engagement.is_engaged_with("e", "cb"), "PRECONDITION: E not engaged with B")
        local p = AV.attack_plan("e", "cb")
        assert.is_true(p ~= nil and p.via == "charge", "PRECONDITION: a charge on B: " .. AV.json(p or {}))
        local old = State.units.e.position
        State.units.e.position = { p.x, 1, p.z }
        Engagement.update()
        local still = Engagement.is_engaged_with("e", "ca")
        State.units.e.position = old
        Engagement.update()
        assert.is_false(still, "PRECONDITION: where the charge lands, E is no longer engaged with A")
        local dn = AV.husk_deny("h1", { "ca", "cb" })
        local txt = table.concat(dn, " | ")
        local ca, cb = AV.code("ca"), AV.code("cb")
        for _, line in ipairs(dn) do
            assert.truthy(line:find("claim only", 1, true) or line:find("unopposed", 1, true), txt)
        end
        assert.truthy(txt:find(ca .. "'s claim only", 1, true), txt)
        assert.truthy(txt:find(cb .. "'s claim only", 1, true), txt)
        assert.truthy(txt:find("it leaves " .. ca, 1, true), txt)
    end)

    it("F7. Pact of Demise: a mover's reclaim is refused while one of your units stays within 1\"", function()
        card_unit("t", "player2", { 0, 1, 0 }, MASHR)
        card_unit("a", "player1", { 1.6, 1, 0 }, MASHR)
        card_unit("o", "player1", { -1.4, 1, 0.6 }, MASHR)
        card_unit("m", "player2", { 0, 1, 8 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local w = tostring(AV.pact_reclaim_words("t", "player1"))
        assert.truthy(w:find("could still move there before the End Phase", 1, true), "PRECONDITION: " .. w)
        assert.truthy(w:find("refused while " .. AV.code("o"), 1, true), w)
    end)

    it("F4. 'closed in' counts the points it sampled (16 compass + 80 off-axis)", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local calls = 0
        stub(AV, "vm", function()
            calls = calls + 1
            return { valid = false, reason = "blocked" }
        end)
        local txt = tostring(AV.route_out("m"))
        assert.truthy(txt:find("closed in", 1, true), txt)
        assert.truthy(txt:find("(the " .. calls .. " points sampled", 1, true), calls .. ": " .. txt)
    end)

    it(
        "F5. off-axis: a wet legal point does not end the search; a dry one at another bearing means a way out",
        function()
            card_unit("m", "player1", { 0, 1, 0 }, MASHR)
            local AV = view("player1")
            State.terrain_pieces =
                { { guid = "hz", card_name = "S273 hazard", skills = { { name = "Hazardous", level = 3 } } } }
            stub(Terrain, "_has_skill", function(entry, name)
                return type(entry) == "table" and entry.guid == "hz" and name == "Hazardous"
            end)
            stub(Terrain, "_ensure_footprint", function()
                return nil
            end)
            -- wet on the +x side only
            stub(Bot, "hazard_cost", function(_, _, _, dest)
                return (dest and dest[1] > 0) and 3 or 0
            end)
            local function compass(p)
                local a = math.atan2(p[3], p[1])
                local k = a / (math.pi / 4)
                return math.abs(k - math.floor(k + 0.5)) < 1e-6
            end
            -- legal only off the compass, at full SPD, on bearings 0 (wet, +x) and 8 (dry, -x)
            local full = Movement.to_tts(math.min(tonumber(State.units.m.stats.spd) or 0, 6))
            stub(AV, "vm", function(_, p)
                local r = math.sqrt(p[1] ^ 2 + p[3] ^ 2)
                if compass(p) or math.abs(r - full) > 1e-6 then
                    return { valid = false }
                end
                local a = math.atan2(p[3], p[1])
                local near0 = math.abs(a - math.pi / 16) < 1e-6
                local near8 = math.abs(a + math.pi - math.pi / 16) < 1e-6
                return { valid = near0 or near8, path = {} }
            end)
            assert.is_nil(AV.route_out("m"))
            -- control: only the wet one legal: the off-axis wording, with its own count
            stub(AV, "vm", function(_, p)
                local r = math.sqrt(p[1] ^ 2 + p[3] ^ 2)
                if compass(p) or math.abs(r - full) > 1e-6 then
                    return { valid = false }
                end
                return { valid = math.abs(math.atan2(p[3], p[1]) - math.pi / 16) < 1e-6, path = {} }
            end)
            local txt = tostring(AV.route_out("m"))
            assert.truthy(txt:find("only through Hazardous 3", 1, true), txt)
            assert.truthy(txt:find("the 1 legal one all cross it", 1, true), txt)
            assert.is_nil(txt:find("in 8 directions at off-axis", 1, true), txt)
        end
    )
end)
