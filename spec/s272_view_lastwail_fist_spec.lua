-- S272: view faults from the Griza arms (scratchpad triage faults3.md): Caldera's Fist modelled nowhere (F), the
-- Spirit in its Last Wail not excluded (W), Spirit Master's refusal reason (S), per-claimer husk denial (D).
-- Every fixture unit is a REAL CARD_DB row; the legacy is the real Will of the Forge (Caldera's Fist).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S272_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human
local GREED = "Tragedy of Greed" -- a Spirit, cost 3, hp 8
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12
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

local GRIZA = "Griza, Lingering Wound" -- Spirit Master
local AURIC = "Auric Evenhand" -- Counterattack
local FORGE = "Will of the Forge" -- legacy: Hammerhaft's Heritage, Caldera's Fist
local HELMET = "Horned Helmet" -- an attachment (Caldera's Fist can destroy it)

local function fist_seat(pk)
    State._legacy_effects[pk] = { FORGE }
end

local function row_of(AV, a, t)
    for _, r in ipairs(AV.shot_rows("player1", ids_sorted())) do
        if r.unit == AV.code(a) and r.target == AV.code(t) then
            return r
        end
    end
    return nil
end

-- =========================================================================
describe("S272 F: Caldera's Fist", function()
    before_each(fresh)
    after_each(teardown)

    it("F0. the dynamic program: a lethal attack loses 2 while an item is left; a Relentless one never", function()
        local AV = view("player1")
        local sw = { { p = { hit = 1 }, dmg = { hit = 3 } } }
        assert.are.equal(1, AV.swings_kill(sw, 3))
        assert.are.equal(0, AV.swings_kill_fist(sw, 3, 1))
        assert.are.equal(1, AV.swings_kill_fist(sw, 3, 0))
        -- two attacks, one item: the second still kills
        local two = { sw[1], { p = { hit = 1 }, dmg = { hit = 3 } } }
        assert.are.equal(1, AV.swings_kill_fist(two, 3, 1))
        assert.are.equal(1, AV.swings_kill_fist({ { p = { hit = 1 }, dmg = { hit = 3 }, relentless = true } }, 3, 1))
        -- a 5 on 3 hp still kills after 2 fewer: the item is not spent on it
        assert.are.equal(1, AV.swings_kill_fist({ { p = { hit = 1 }, dmg = { hit = 5 } } }, 3, 1))
    end)

    it(
        "F1. BEST SHOTS / GAINS: kill % counts the enemy's Fist on a target with an item, the plain figure beside",
        function()
            card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 3)
            equip("e", HELMET)
            fist_seat("player2")
            activate("a")
            local AV = view("player1")
            assert.are.equal(1, AV.fist_items("e"), "PRECONDITION: one item the Fist can destroy")
            local r = row_of(AV, "a", "e")
            assert.is_table(r)
            assert.are.equal(1, r.fist)
            assert.is_number(r.kill_nofist)
            assert.is_true(r.kill < r.kill_nofist, AV.json(r))
            local g = AV.gains("player1", ids_sorted())
            assert.are.equal(r.kill, g[1].kill)
            assert.are.equal(1, g[1].fist)
            local bs = AV.best_shots("player1", ids_sorted())
            assert.truthy(tostring(bs.legend):find("Caldera's Fist", 1, true), tostring(bs.legend))
        end
    )

    it("F1 control. no Fist legacy: no Fist figure, kill unchanged", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 3)
        equip("e", HELMET)
        activate("a")
        local AV = view("player1")
        assert.are.equal(0, AV.fist_items("e"))
        local r = row_of(AV, "a", "e")
        assert.is_nil(r.fist)
        assert.is_nil(r.kill_nofist)
    end)

    it("F2. the kill plan names the Fist and its figure", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 3)
        equip("e", HELMET)
        fist_seat("player2")
        activate("a")
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        assert.truthy(kp.text:find("CALDERA'S FIST", 1, true), kp.text)
        assert.is_number(kp.fist_kill)
        assert.is_true(kp.fist_kill < kp.kill, kp.text)
    end)

    ---b3a_s4 L99's board: "absorbed: M1 hp 6 -> 2 (4 goes past M3's 2 hp): M1 survives", then the Fist made it more.
    ---The stakes read at the absorb prompt; `record`: the damage record the agent bridge always keeps
    ---(scripts/agent_bridge/bridge.lua: AB.note_damage at Combat.apply_damage's entry).
    local function f3_stakes(record)
        card_unit("m", "player1", { 1.6, 1, 0 }, MASHR, 6)
        card_unit("s", "player1", { 2.6, 1, 1.4 }, SHIELDMAGE, 2)
        card_unit("a", "player2", { 0, 1, 0 }, RAIDER)
        equip("a", HELMET)
        fist_seat("player2")
        activate("a")
        view("player1")
        if record then
            local real = Combat.apply_damage
            stub(Combat, "apply_damage", function(tid, amount, context, ...)
                if AgentView and AgentView.note_damage and State.units[tid] then
                    AgentView.note_damage(tid, context)
                end
                return real(tid, amount, context, ...)
            end)
        end
        local st = nil
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" and not st then
                st = AgentView.prompt_stakes(d)
                return { decline = true }
            end
            if d.type == "calderas_fist" then
                return { decline = true }
            end
            return nil
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        Actions.perform_attack("a", "m", "melee", function() end)
        assert.is_table(st, "PRECONDITION: the absorb prompt")
        assert.are.equal(1, st.fist)
        local n = tostring(st.attacks_note)
        assert.truthy(n:find("CALDERA'S FIST", 1, true), n)
        assert.is_number(st.protected_hp_after_fist, n)
        return st, n
    end

    it("F3. an absorb prompt names the attacker's Fist: the Helmet's own 1 comes off before its +2", function()
        -- as in a real game (the bridge's record): 3 past the absorber, the Helmet's 1 off, +2: M1 6 -> 2 (S273 N2
        -- plays the same through the engine and lands on the same health)
        local st, n = f3_stakes(true)
        assert.are.equal(3, st.protected_hp_after, n)
        assert.are.equal(math.max(0, st.protected_hp_after - 1), st.protected_hp_after_fist, n)
        assert.truthy(n:find("destroying " .. HELMET .. " takes its 1 of the damage with it first: 3 -> 4", 1, true), n)
        assert.is_nil(n:find("is not read here", 1, true), n)
    end)

    it("F3 no record. the attack's result unknown: the +2 bound, said to be the most it can be", function()
        local st, n = f3_stakes(false)
        assert.are.equal(math.max(0, st.protected_hp_after - 2), st.protected_hp_after_fist, n)
        assert.truthy(
            n:find(
                "an item's own POW share is not read here (the attack's result is not known): the most it can be",
                1,
                true
            ),
            n
        )
    end)
end)

-- =========================================================================
describe("S272 W: a Spirit in its Last Wail", function()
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

    it("W1. a Spirit waiting on its Last Wail is no Spirit Master proxy (pairs, plans)", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("w", "player1", { 4, 1, 0 }, GREED, 1)
        card_unit("e", "player2", { 5.6, 1, 0 }, RAIDER)
        local AV = view("player1")
        assert.are.equal(1, #AV.spirit_master_pairs("g"), "PRECONDITION: a legal pair before the wail")
        wail_pending("w")
        AV = view("player1")
        assert.are.equal(0, #AV.spirit_master_pairs("g"))
        local p = AV.attack_plan("g", "e")
        assert.is_true(p == nil or p.through ~= AV.code("w"), AV.json(p or {}))
        local why = AV.spirit_master_why("g")
        assert.truthy(tostring(why):find(AV.code("w") .. ": in its Last Wail", 1, true), tostring(why))
    end)

    it("W2. Spirit Master in a one-action grant (Griza's own Last Wail) is one attack, not one per AP", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA, 1)
        card_unit("c", "player1", { 4, 1, 0 }, GREED)
        card_unit("e", "player2", { 5.6, 1, 0 }, RAIDER)
        activate("g")
        State.current_activation.ap_remaining = 2
        local AV = view("player1")
        local p0 = AV.attack_plan("g", "e")
        assert.is_table(p0, "PRECONDITION: a Spirit Master plan")
        assert.are.equal("Spirit Master", p0.skill)
        assert.are.equal(2, p0.n, "PRECONDITION: two with 2 AP in an ordinary activation")
        -- the engine's Last Wail sub-activation: legacies.lua's grant { last_wail = true, unit_id }
        Legacies._last_wail_active = true
        State.current_activation.granted_actions = { { last_wail = true, unit_id = "g" } }
        AV = view("player1")
        local p = AV.attack_plan("g", "e")
        assert.is_table(p)
        assert.are.equal(1, p.n, AV.json(p))
    end)

    it("W3. a unit in its Last Wail denies no claim (it is removed after its action)", function()
        State.husks.h1 = { husk_id = "h1", position = { 10, 1, 0 }, active = true }
        card_unit("c", "player2", { 10, 1, 1.6 }, MASHR)
        card_unit("w", "player1", { 10, 1, -1.4 }, GREED, 1)
        local AV = view("player1")
        local dn0 = AV.husk_deny("h1", { "c" })
        assert.is_true(#dn0 > 0, "PRECONDITION: it denies before the wail")
        wail_pending("w")
        AV = view("player1")
        assert.are.same({}, AV.husk_deny("h1", { "c" }))
    end)

    it("W4. a Last Wail attacker's draws are never LETHAL (it is removed after its action whatever happens)", function()
        card_unit("w", "player1", { 0, 1, 0 }, GREED, 1)
        card_unit("e", "player2", { 1.6, 1, 0 }, AURIC)
        local AV = view("player1")
        local ans0 = AV.attack_answers("w", "e")
        assert.is_table(ans0, "PRECONDITION: Counterattack named")
        assert.is_true(ans0.lethal, "PRECONDITION: LETHAL at 1 hp outside a Last Wail")
        wail_pending("w")
        AV = view("player1")
        local ans = AV.attack_answers("w", "e")
        assert.is_nil(ans.lethal, AV.json(ans))
        assert.truthy(ans.text:find("Last Wail", 1, true), ans.text)
    end)

    it(
        "W5. Martyr's Vexillum's Regeneration is off with no other ally within 3\": not in the activation preview",
        function()
            card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3)
            equip("m", "Martyr's Vexillum")
            card_unit("o", "player1", { 15, 1, 0 }, MASHR)
            card_unit("e", "player2", { -15, 1, 0 }, RAIDER)
            assert.is_true(Legacies.vexillum_regen_off("m"), "PRECONDITION: the engine reads it off")
            local AV = view("player1")
            local ad = AV.activation_damage("m")
            assert.is_true(ad == nil or (ad.heal or 0) == 0, AV.json(ad or {}))
            -- control: an ally within 3" turns it on
            State.units.o.position = { 1.8, 1, 0 }
            assert.is_false(Legacies.vexillum_regen_off("m"), "PRECONDITION: on with an ally near")
            AV = view("player1")
            local ad2 = AV.activation_damage("m")
            assert.is_table(ad2)
            assert.are.equal(2, ad2.heal)
        end
    )
end)

-- =========================================================================
describe("S272 D: husk denial per claimer", function()
    before_each(fresh)
    after_each(teardown)

    it("D1. a charge engages ONE claimer: two charge targets are two alternatives, never 'every claim'", function()
        State.husks.h1 = { husk_id = "h1", position = { 40, 1, 0 }, active = true }
        -- S278 (faults7 #4): a Dash charger (Boneclaw Raider) now moves free and attacks twice instead; a charger
        -- with no Dash keeps the charge this test reads
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("c1", "player2", { 5, 1, 0 }, MASHR)
        card_unit("c2", "player2", { -5, 1, 0 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local p1, p2 = AV.attack_plan("m", "c1"), AV.attack_plan("m", "c2")
        assert(p1 and p1.via == "charge" and p2 and p2.via == "charge", "PRECONDITION: a charge on each")
        local dn = AV.husk_deny("h1", { "c1", "c2" })
        local m, c1, c2 = AV.code("m"), AV.code("c1"), AV.code("c2")
        assert.are.same({
            m .. " (charge on " .. c1 .. ", one of these) denies " .. c1 .. "'s claim only",
            m .. " (charge on " .. c2 .. ", one of these) denies " .. c2 .. "'s claim only",
        }, dn)
        -- the RACE reads only the entries about the claimers it lists (b3a_s9: never "deniable by E8's claim
        -- unopposed")
        assert.are.same({ dn[1] }, AV.deny_for(dn, { c1 }))
        assert.is_nil(AV.deny_for({ c2 .. "'s claim unopposed" }, { c1 }))
    end)
end)

-- =========================================================================
describe("S272 S: Spirit Master's refusal names every Spirit", function()
    before_each(fresh)
    after_each(teardown)

    it("S1. one Spirit out of reach of any enemy, another too far: both said; the reach is the master's", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("c", "player1", { 4, 1, 0 }, GREED)
        card_unit("f", "player1", { -30, 1, 0 }, GREED)
        card_unit("e", "player2", { 20, 1, 0 }, RAIDER)
        local AV = view("player1")
        local why = tostring(AV.spirit_master_why("g"))
        assert.truthy(why:find(AV.code("c") .. ": no enemy in its melee reach", 1, true), why)
        assert.truthy(why:find("a Spirit's own Reach does not count", 1, true), why)
        assert.truthy(why:find(AV.code("f") .. ': not within 6"', 1, true), why)
    end)
end)

-- =========================================================================
describe("S272 A: attack counts and proxies", function()
    before_each(fresh)
    after_each(teardown)

    it("A1. the first attack of an Onslaught series: up to 2 more, not '0 more' (b3a_s10 R5)", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("k", "player2", { 1.6, 1, 0 }, "Disgraced Kinship")
        activate("k")
        State.current_activation.ap_remaining = 0 -- Onslaught's 2 AP, paid before its first attack
        local AV = view("player1")
        AV.C.log = {
            "[OPP] action_select_unit -> activate k (Disgraced Kinship)",
            "[OPP] action_choose_action -> skill Onslaught m (Mashr)",
            "[OPP] action_select_skill_target -> targets x3",
        }
        AV.C.log_seat = { "player2", "player2", "player2" }
        local n, txt = AV.more_attacks("k", "m")
        assert.are.equal(2, n, txt)
        assert.truthy(txt:find("Onslaught series", 1, true), txt)
        -- control: its last answer was not a multi-attack skill
        AV.C.log[2] = "[OPP] action_choose_action -> attack m (Mashr)"
        local n2 = AV.more_attacks("k", "m")
        assert.are.equal(0, n2)
    end)

    it("A2. equal kill chances: Spirit Master's two attacks beat a one-attack charge (b3a_s9 R3)", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("c", "player1", { 4, 1, 0 }, GREED)
        card_unit("e", "player2", { 5.6, 1, 0 }, AURIC)
        local AV = view("player1")
        assert.are.equal(1, #AV.spirit_master_pairs("g", "e"), "PRECONDITION: a legal pair")
        local own = AV._own_attack_plan("g", "e")
        assert.is_table(own, "PRECONDITION: Griza's own attack")
        local p = AV.attack_plan("g", "e")
        assert.are.equal("Spirit Master", p.skill, AV.json(p))
    end)

    it("A3. an exhausted Spirit in 'cannot attack it' is said to stand proxy still (b3a_s6)", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("c", "player1", { 4, 1, 0 }, GREED)
        card_unit("e", "player2", { 5.6, 1, 0 }, AURIC)
        State.units.c.exhausted = true
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        assert.truthy(kp.text:find("can still be the Spirit for " .. AV.code("g"), 1, true), kp.text)
    end)
end)

-- =========================================================================
describe("S272 C: coordinator items", function()
    before_each(fresh)
    after_each(teardown)

    it(
        "C1. a rider the engine names (Rend: skill_name, source_unit_id, no source) names itself and its unit",
        function()
            card_unit("a", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("m", "player1", { 1.6, 1, 0 }, MASHR)
            local AV = view("player1")
            -- templates.lua's Rend / Devastate bonus context: { source_unit_id, dealt_for, skill_name }, `source` nil
            local ctx = { source_unit_id = "a", dealt_for = { result_type = "hit" }, skill_name = "Rend" }
            local w = AV.damage_source(ctx, "m", 3, {})
            assert.truthy(tostring(w):find("Rend of \1a\1", 1, true), tostring(w))
            -- Decaying: the unit's own (no other source unit)
            assert.are.equal(
                "Decaying",
                AV.damage_source({ skill_name = "Decaying", source_unit_id = "m" }, "m", 2, {})
            )
        end
    )

    it("C2. a slot that plays the Seeker names it as from the Seeker zone (Deadly Bargain's Spirit)", function()
        State.players.player1.seeker_card = GRIZA
        local AV = view("player1")
        local d = {
            type = "action_select_spell_slot_card_name",
            player_key = "player1",
            context = { card_name = "Deadly Bargain", options = { { label = GRIZA, value = GRIZA } } },
        }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
        local row = nil
        for _, o in ipairs(opts) do
            if o.card == GRIZA then
                row = o
            end
        end
        assert.is_table(row, AV.json(opts))
        assert.truthy(tostring(row.text):find("YOUR SEEKER, from your Seeker zone", 1, true), tostring(row.text))
    end)

    it("C3. Protection used up in the activation now is said, and not counted", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 4)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE)
        activate("a")
        local AV = view("player1")
        local r0 = row_of(AV, "a", "e")
        assert.is_table(r0.absorbers, "PRECONDITION: the Shieldmage absorbs")
        State.current_activation.protection_uses = { s = 1 }
        AV = view("player1")
        local r = row_of(AV, "a", "e")
        assert.is_nil(r.absorbers, AV.json(r))
        local said = false
        for _, m in ipairs(AV.damage_mods("e", "a")) do
            said = said or tostring(m.note):find("used up in the activation now", 1, true) ~= nil
        end
        assert.is_true(said)
    end)
end)

-- =========================================================================
describe("S272 X: exposure", function()
    before_each(fresh)
    after_each(teardown)

    it("X1. an extra-attack card the enemy has cast is named as left out of the figures", function()
        local AV = view("player1")
        assert.is_nil(AV.extra_attack_caveat("player2"))
        AV.played = AV.played or {}
        AV.played.player2 = { ["Valorous Command"] = 1 }
        State.players.player2.deck = { "Valorous Command" }
        local c = tostring(AV.extra_attack_caveat("player2"))
        assert.truthy(c:find("Valorous Command (an extra attack)", 1, true), c)
    end)
end)
