-- S274: the view's fix-round-5 claims the independent verifier found unpinned (scratchpad review s5_verify.md: the
-- mutations V4i/j/n/o, V4d, V4l, V5b, V5c, V13b-d, V14, V1f, V8c, V9c left every shipped test green), the BEST SHOTS
-- legend's doubled Caldera's Fist figure (drift D7) and the new Last Wail / kill-plan words. Every fixture unit and
-- item is a REAL CARD_DB row; where the engine can settle a figure (Rend with the target's defences, Caldera's Fist),
-- the test plays the real attacks through and compares with the view's model.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S272_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, HP 6, POW 2
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12, POW 4/2
local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection 1
local GREED = "Tragedy of Greed" -- a Spirit
local FORGE = "Will of the Forge" -- legacy: Hammerhaft's Heritage, Caldera's Fist
local HELMET = "Horned Helmet" -- Power 1, Knockback 4
local AMULET = "Amulet of Vigor" -- Max Health 3
local GAUNTLETS = "Feral Gauntlets" -- Rend 3, Accuracy 2
local DEAD = "Dead-at-Arms" -- Persist, HP 10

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

---The absorbers' Protection per step and pooled health, as BEST SHOTS sums them.
local function absorb_terms(AV, tid)
    local per, pool = 0, 0
    for _, ab in ipairs(AV.protection_absorbers(tid)) do
        per, pool = per + ab.level, pool + ab.hp
    end
    return per, pool
end

local function contains(list, s)
    for _, x in ipairs(list or {}) do
        if x == s then
            return true
        end
    end
    return false
end

-- =========================================================================
-- Rend inside the joint defence model (AB.swings_kill_defended), played through the real engine. One board: the
-- attacker a (Boneclaw Raider + Feral Gauntlets: Rend 3) attacks e (Dead-at-Arms: Persist) twice, every die a hit;
-- options: `fist` (e's side holds Will of the Forge and e a Horned Helmet), `shield` (an Akhenzan Shieldmage with
-- that health within 1" of e). The engine side tries EVERY answer of e's side to the prompts it really raises (absorb,
-- Caldera's Fist, Persist; a depth-first walk) and records whether any leaves e alive; the view side is
-- AB.swings_kill_defended on the view's own swings (AB.plan_swings, the dice fixed to the hit).
local function play(hp, opt, bits)
    fresh()
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
    equip("a", GAUNTLETS)
    card_unit("e", "player2", { 1.6, 1, 0 }, DEAD, hp)
    if opt.fist then
        equip("e", HELMET)
        fist_seat("player2")
    end
    if opt.shield then
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE, opt.shield)
    end
    activate("a")
    local n, log = 0, {}
    State._decision_auto_resolver = function(d)
        local function bit(kind)
            n = n + 1
            local b = bits[n] or 0
            log[#log + 1] = kind .. "=" .. b
            return b == 1
        end
        if d.type == "damage_absorb" then
            return bit("absorb") and { absorb = true } or { decline = true }
        end
        if d.type == "calderas_fist" then
            if bit("fist") then
                for _, o in ipairs(d.context.options) do
                    if o.label:find("-2 dmg", 1, true) then
                        return { card_name = o.name }
                    end
                end
            end
            return { decline = true }
        end
        if d.type == "persist" then
            return bit("persist") and { persist = true } or { persist = false }
        end
        return { decline = true }
    end
    Combat._die_override = 15
    Combat._die_override_persist = true
    for _ = 1, 2 do
        if State.units.e then
            Actions.perform_attack("a", "e", "melee", function() end)
        end
    end
    local alive = State.units.e ~= nil and (State.units.e.health or 0) > 0
    local h = alive and State.units.e.health or 0
    teardown()
    return alive, n, table.concat(log, ","), h
end

---The first answer sequence of e's side that leaves it alive ("absorb=1,persist=1 -> hp 1"), nil when none does.
local function engine_survives(hp, opt)
    local best = nil
    local function walk(prefix)
        local alive, n, log, h = play(hp, opt, prefix)
        if alive and not best then
            best = log .. " -> hp " .. h
        end
        for j = #prefix + 1, n do
            local p = {}
            for k = 1, j - 1 do
                p[k] = prefix[k] or 0
            end
            p[j] = 1
            walk(p)
        end
    end
    walk({})
    return best
end

local function view_kill(hp, opt)
    fresh()
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
    equip("a", GAUNTLETS)
    card_unit("e", "player2", { 1.6, 1, 0 }, DEAD, hp)
    if opt.fist then
        equip("e", HELMET)
        fist_seat("player2")
    end
    if opt.shield then
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE, opt.shield)
    end
    activate("a")
    local AV = view("player1")
    local plan = AV.attack_plan("a", "e")
    local sw = AV.plan_swings("a", "e", plan, AV.profile_at("a", "e", plan))
    local det, rend = {}, false
    for i, s in ipairs(sw) do
        local c = {}
        for k, v in pairs(s) do
            c[k] = v
        end
        c.p = { hit = 1 }
        det[i] = c
        rend = rend or AV.has_rend({ c })
    end
    local per, pool = absorb_terms(AV, "e")
    local k = AV.swings_kill_defended(det, State.units.e.health, {
        persist = AV.persist_ready("e"),
        fist = (AV.fist_items("e") > 0) and AV.fist_losses("e") or nil,
        per = per,
        pool = pool,
    })
    local desc = string.format("n=%s per=%d pool=%d rend=%s", tostring(plan and plan.n), per, pool, tostring(rend))
    teardown()
    return k, desc, plan and plan.n, rend
end

describe("S274 R: Rend's extra in the joint defence model, against the engine", function()
    -- each pair straddles the health where the defences start to save e; between them the twelve boards turn the
    -- model red if the Fist may take Rend's extra (V4i), Rend is left out (V4j), an absorb may not take it (V4n), or
    -- Persist may not (V4o)
    local boards = {
        { {}, 8 },
        { {}, 9 },
        { { fist = true }, 6 },
        { { fist = true }, 7 },
        { { shield = 3 }, 4 },
        { { shield = 3 }, 5 },
        { { shield = 1 }, 7 },
        { { shield = 1 }, 8 },
        { { fist = true, shield = 1 }, 5 },
        { { fist = true, shield = 1 }, 6 },
        { { fist = true, shield = 3 }, 2 },
        { { fist = true, shield = 3 }, 3 },
    }
    for _, b in ipairs(boards) do
        local opt, hp = b[1], b[2]
        local name = string.format("fist %s, Shieldmage %s, hp %d", tostring(opt.fist), tostring(opt.shield), hp)
        it("R. " .. name .. ": the view's kill (0 or 1) is the engine's", function()
            local k, desc, n, rend = view_kill(hp, opt)
            assert.are.equal(2, n, "PRECONDITION: two attacks " .. desc)
            assert.is_true(rend, "PRECONDITION: Rend in the swings " .. desc)
            local surv = engine_survives(hp, opt)
            local eng = surv and 0 or 1
            assert.are.equal(eng, k, desc .. " | engine: " .. tostring(surv))
        end)
    end

    it("R kill plan. the REND line says where its extra is counted (with the defences)", function()
        fresh()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", GAUNTLETS)
        card_unit("e", "player2", { 1.6, 1, 0 }, DEAD, 9)
        activate("a")
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        teardown()
        assert.truthy(
            kp.text:find(
                "counted in the cumulative kill and the PROTECTION / CALDERA'S FIST figures, not in the ANDRAVON'S",
                1,
                true
            ),
            kp.text
        )
    end)
end)

-- =========================================================================
describe("S274 N: Caldera's Fist and Protection in the figures", function()
    before_each(fresh)
    after_each(teardown)

    it("V4l. an absorb already spent in the activation now is not there for that step (opt.now)", function()
        local AV = view("player1")
        -- one hit of 4 on 3 health in step 1, a Protection 1 absorber with 5 health
        local sw = { { step = 1, p = { hit = 1 }, dmg = { hit = 4 } } }
        assert.are.equal(0, AV.swings_kill_defended(sw, 3, { per = 1, pool = 5 }), "PRECONDITION: the absorb saves")
        -- its one absorb already used in the activation now (step 1): nothing to absorb with
        assert.are.equal(1, AV.swings_kill_defended(sw, 3, { per = 1, pool = 5, now = { step = 1, per = 0 } }))
        -- still there in the activation now: saved
        assert.are.equal(0, AV.swings_kill_defended(sw, 3, { per = 1, pool = 5, now = { step = 1, per = 1 } }))
        -- a later step's activation has them all back
        local later = { { step = 2, p = { hit = 1 }, dmg = { hit = 4 } } }
        assert.are.equal(0, AV.swings_kill_defended(later, 3, { per = 1, pool = 5, now = { step = 1, per = 0 } }))
    end)

    it("V4d. BEST SHOTS 'if not' beside the absorbers keeps the Fist in it (every defence but Protection)", function()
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
        local per = absorb_terms(AV, "e")
        assert.are.equal(1, per, "PRECONDITION: the Shieldmage may absorb")
        local with_fist =
            AV.swings_kill_defended(sw, hp, { persist = AV.persist_ready("e"), fist = AV.fist_losses("e") })
        local plain = AV.swings_kill_defended(sw, hp, { persist = AV.persist_ready("e") })
        assert.is_true(AV.pct_n(with_fist) ~= AV.pct_n(plain), "PRECONDITION: the Fist matters here")
        local r = row_of(AV, "a", "e")
        assert.are.equal(AV.pct_n(with_fist), r.kill_unabsorbed, AV.json(r))
    end)

    it("V13b. the kill plan's PROTECTION figure counts Persist with the absorbs (N8)", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, DEAD, 9)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE, 1)
        activate("a")
        local AV = view("player1")
        assert.is_true(AV.persist_ready("e"), "PRECONDITION: Persist ready")
        local plan = AV.attack_plan("a", "e")
        local sw = AV.plan_swings("a", "e", plan, AV.profile_at("a", "e", plan))
        local hp = State.units.e.health
        local per, pool = absorb_terms(AV, "e")
        local want = AV.swings_kill_defended(sw, hp, { persist = true, per = per, pool = pool })
        local no_persist = AV.swings_kill_defended(sw, hp, { per = per, pool = pool })
        assert.is_true(math.abs(want - no_persist) > 0.01, "PRECONDITION: Persist matters here")
        local kp = AV.kill_plan("e")
        assert.is_number(kp.absorbed_kill_p, kp.text)
        assert.is_true(math.abs(want - kp.absorbed_kill_p) < 1e-9, kp.absorbed_kill_p .. " vs " .. want)
        assert.truthy(kp.text:find("absorb where it serves " .. AV.code("e") .. " best", 1, true), kp.text)
    end)

    it("V13c. the kill plan's Fist line adds the figure 'with the PROTECTION absorbs too'", function()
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
        local per, pool = absorb_terms(AV, "e")
        local fl = AV.fist_losses("e")
        local both = AV.swings_kill_defended(sw, hp, { fist = fl, per = per, pool = pool })
        local fist_only = AV.swings_kill_defended(sw, hp, { fist = fl })
        assert.is_true(AV.pct_n(both) ~= AV.pct_n(fist_only), "PRECONDITION: the absorbs matter with the Fist")
        local kp = AV.kill_plan("e")
        assert.truthy(kp.text:find("with the PROTECTION absorbs too: " .. AV.pct_vs(both, kp.kill), 1, true), kp.text)
        assert.is_true(
            contains(kp.conditions, AV.pct_n(both) .. "% if Caldera's Fist is used and Protection absorbs"),
            AV.json(kp.conditions or {})
        )
    end)

    it(
        "V13d / V14. no Fist line where no item can save the target (Amulet of Vigor: its Max Health goes too)",
        function()
            card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 2)
            equip("e", AMULET)
            fist_seat("player2")
            activate("a")
            local AV = view("player1")
            assert.are.equal(1, AV.fist_items("e"), "PRECONDITION: one item the Fist could destroy")
            assert.is_false(AV.fist_can_save(AV.fist_losses("e")), "PRECONDITION: destroying it costs more than 2")
            local kp = AV.kill_plan("e")
            assert.is_nil(kp.text:find("CALDERA'S FIST", 1, true), kp.text)
            assert.is_nil(kp.fist_kill, kp.text)
            local od = AV.odds("a", "e")
            assert.is_nil(od.text:find("CALDERA'S FIST", 1, true), od.text)
        end
    )

    it("V13d / V14 control. a Horned Helmet (no Max Health) on the same target: both lines are there", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 5)
        equip("e", HELMET)
        fist_seat("player2")
        activate("a")
        local AV = view("player1")
        assert.truthy(AV.kill_plan("e").text:find("CALDERA'S FIST", 1, true))
        assert.truthy(AV.odds("a", "e").text:find("CALDERA'S FIST", 1, true))
    end)

    it("D7. the BEST SHOTS legend names the Fist's target once, without the row's own 'if not' figure", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 3)
        equip("e", HELMET)
        fist_seat("player2")
        activate("a")
        local AV = view("player1")
        local bs = AV.best_shots("player1", ids_sorted())
        local sh = bs.shots[1]
        assert.are.equal(1, sh.fist, "PRECONDITION: the row carries the Fist")
        assert.is_number(sh.kill_nofist, "PRECONDITION: and its own 'if not' figure (core.py prints it)")
        local lg = tostring(bs.legend)
        assert.truthy(lg:find("together with its other defences (Persist, Protection): " .. AV.code("e"), 1, true), lg)
        assert.is_nil(lg:find("if it does not", 1, true), lg)
    end)
end)

-- =========================================================================
describe("S274 A: the attacker's Caldera's Fist at a prompt (the bridge's damage record)", function()
    before_each(fresh)
    after_each(teardown)

    ---Attack m (Mashr, health hp, a Shieldmage beside it) with a (player2: `att`, carrying `item`), the attacker's
    ---Fist used with `item` and the absorb declined; the stakes read at the absorb prompt, the engine's health after.
    local function absorb_board(att, item, hp, att_health)
        card_unit("m", "player1", { 1.6, 1, 0 }, MASHR, hp)
        card_unit("s", "player1", { 2.6, 1, 1.4 }, SHIELDMAGE, 2)
        card_unit("a", "player2", { 0, 1, 0 }, att)
        equip("a", item)
        if att_health then
            State.units.a.health = att_health -- the damage it took since it was equipped
        end
        fist_seat("player2")
        activate("a")
        view("player1")
        record_damage()
        local st, used = nil, false
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" and not st then
                st = AgentView.prompt_stakes(d)
                return { decline = true }
            end
            if d.type == "calderas_fist" then
                for _, o in ipairs(d.context.options) do
                    if o.label:find(item .. " (+2 dmg)", 1, true) then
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
        local left = State.units.m and math.max(0, State.units.m.health or 0) or 0
        return st, used, left
    end

    it("V5c. unabsorbed: the Helmet's own 1 comes off before the +2 (Mashr hits 3 on 6: 6 -> 2, not 1)", function()
        local st, used, left = absorb_board(MASHR, HELMET, 6)
        assert.is_table(st, "PRECONDITION: the absorb prompt")
        assert.is_true(used, "PRECONDITION: the engine offered the Helmet's +2")
        local n = tostring(st.attacks_note)
        local code = AgentView.code("m")
        local after = tonumber(n:match("while damage is left: " .. code .. " hp 6 %-> (%d+)"))
        assert.are.equal(left, after, n)
        assert.are.equal(2, after, n)
        assert.is_nil(st.fist_lethal, n)
        assert.truthy(n:find("destroying " .. HELMET .. " takes its 1 of the damage with it first", 1, true), n)
    end)

    it("V5b. an attacker its own item's Max Health would defeat adds nothing (Amulet of Vigor at health 2)", function()
        local st, used, left = absorb_board(RAIDER, AMULET, 6, 2)
        assert.is_table(st, "PRECONDITION: the absorb prompt")
        local n = tostring(st.attacks_note)
        local code = AgentView.code("m")
        local base = tonumber(st.damage)
        assert.is_true(base ~= nil and base > 0 and base < 6, "PRECONDITION: a hit that leaves M1 standing " .. n)
        -- the view: the Fist adds nothing for that side (its best is not to use it): the hit as it is
        local after = tonumber(n:match("while damage is left: " .. code .. " hp 6 %-> (%d+)"))
        assert.are.equal(6 - base, after, n)
        assert.is_nil(st.fist_lethal, n)
        assert.truthy(n:find("no item of " .. AgentView.code("a") .. " adds to it", 1, true), n)
        -- the engine, the Amulet destroyed for the +2 anyway: the Raider is defeated and its attack deals nothing
        assert.is_true(used, "PRECONDITION: the engine offered the Amulet's +2")
        assert.is_nil(State.units.a, "the engine: the attacker defeated by its own item's Max Health")
        assert.are.equal(6, left, "the engine: no damage from a defeated attacker")
    end)
end)

-- =========================================================================
describe("S274 G: a Spirit in its Last Wail; the bot's own answer", function()
    before_each(fresh)
    after_each(teardown)

    local function wail_pending(uid)
        State.pending_decision = {
            type = "last_wail",
            unit_id = uid,
            player_key = State.units[uid].owner,
            context = { unit_id = uid, ap = 2 },
        }
    end

    it("V1f. the Last Wail grant (legacies.lua: allow_charge) lets the Spirit charge", function()
        card_unit("w", "player1", { 0, 1, 0 }, GREED, 1)
        card_unit("e", "player2", { 5, 1, 0 }, MASHR)
        Engagement.update()
        wail_pending("w")
        local AV = view("player1")
        local p = AV.attack_plan("w", "e")
        assert.is_table(p, "no plan")
        assert.are.equal("charge", p.via, AV.json(p))
        assert.are.equal(1, p.n, AV.json(p))
    end)

    -- S289 (December 2026 FAQ p26, IHRENIV; owner: the action continues): was "'hp 1: LETHAL' for a free hit first".
    it("V8c. a Spirit acting through Last Wail: a free hit first is not lethal (it is not defeated again)", function()
        card_unit("w", "player1", { 0, 1, 0 }, GREED, 0)
        card_unit("e1", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("e2", "player2", { -8, 1, 0 }, MASHR)
        Engagement.update()
        wail_pending("w")
        local AV = view("player1")
        local ans = AV.attack_answers("w", "e2", "ranged")
        assert.is_table(ans, "PRECONDITION: the free hit is named")
        assert.is_falsy(ans.lethal, AV.json(ans))
        assert.truthy(ans.text:find("cannot defeat it again", 1, true), ans.text)
    end)

    -- S289 (December 2026 FAQ p26; owner): was "a free hit BEFORE its action ends it".
    it("Last Wail words. the prompt and the DEFEATED row: a free hit BEFORE its action does not end it", function()
        card_unit("w", "player1", { 0, 1, 0 }, GREED, 1)
        card_unit("e", "player2", { 8, 1, 0 }, MASHR)
        wail_pending("w")
        local AV = view("player1")
        local d = State.pending_decision
        local info = AV.CHOICE_INFO.last_wail({ pk = "player1" }, d, d.context)
        local want = "a free hit BEFORE its action (a ranged attack while engaged, a move or charge away) leaves it at "
            .. "1 health and it finishes the action and its attack"
        assert.truthy(info:find(want, 1, true), info)
        -- acting through it (legacies.lua's grant { last_wail = true, unit_id } in its sub-activation)
        State.pending_decision = nil
        Legacies._last_wail_active = true
        State.current_activation =
            { unit_id = "w", ap_remaining = 2, granted_actions = { { unit_id = "w", last_wail = true } } }
        AV = view("player1")
        assert.are.equal("w", AV.last_wail_unit())
        local tr = table.concat(AV.traits("w"), "; ")
        assert.truthy(tr:find("DEFEATED (acting once through Last Wail", 1, true), tr)
        assert.truthy(tr:find(want, 1, true), tr)
    end)

    it("V9c. a snapped listed move row leaves the bot's own answer as it was (a copy is delivered)", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { -20, 1, 20 }, RAIDER)
        activate("m")
        local AV = view("player1")
        Phases._prompt_action()
        local d = State.pending_decision
        assert(d and d.type == "action_choose_action", "PRECONDITION: the action menu")
        local item = { pk = "player1", kind = "decision", decision = d }
        local rows = AV.options(item)
        local snapped = {}
        for _, o in ipairs(rows) do
            if o.kind == "move" and o.i and type(o.snap_dest) == "table" then
                local dest = AV.cur.list[o.i].value.destination
                if dest[1] ~= o.snap_dest[1] or dest[3] ~= o.snap_dest[3] then
                    snapped[#snapped + 1] = { i = o.i, copy = { dest[1], dest[2], dest[3] }, o = o }
                end
            end
        end
        assert.is_true(#snapped > 0, "PRECONDITION: a listed move row snapped off the bot's own point")
        local engine_rows = AV.rows(item, "local")
        assert.is_true(#engine_rows > 0)
        for _, x in ipairs(snapped) do
            -- the bot's own answer, read again AFTER the rows are built
            assert.are.same(x.copy, AV.cur.list[x.i].value.destination, AV.json(x.o))
        end
    end)
end)
