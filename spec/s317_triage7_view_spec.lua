-- S317: the step 7 triage (triage7.md) items owned by lua/agent_view.lua. Every fixture unit is a REAL CARD_DB row.
-- Rules text relied on is quoted at each block.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S317_VIEW") or "lua/agent_view.lua"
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

local function arm_devastation(uid)
    -- effects/spells.lua _resolvers.thunderous_devastation: Spells.arm_activation_effect's record shape
    table.insert(State.activation_spell_effects, {
        kind = "thunderous_devastation",
        sid = "spell:thunderous_devastation:" .. uid,
        data = { target_id = uid, player_key = State.units[uid].owner, used = false },
    })
end

-- =====================================================================
-- H5 (g012p2 l59: charge stop "kill 5%" vs GAINS 75%; g017p2 l73): an armed Thunderous Devastation ("on an ally's
-- next attack: a graze becomes a hit, a hit becomes a critical hit") was in the view's plain `profile()` only; every
-- charge figure (AB.charge_profile, AB.profile_at's charge rows, AB.step_gain, the odds' "as a charge" row) left it
-- out.
-- =====================================================================
describe("S317 H5: charge figures carry an armed Thunderous Devastation", function()
    before_each(fresh)
    after_each(teardown)

    it("H5. AB.charge_profile and AB.profile_at (via charge) upgrade the first swing", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 4 }, MASHR)
        activate("m")
        arm_devastation("m")
        local AV = view("player1")
        local cp = AV.charge_profile("m", "e")
        assert.is_table(cp)
        assert.is_true(cp.devastation == true, AV.json(cp))
        assert.are.equal(0, cp.p.graze, AV.json(cp))
        local pa = AV.profile_at("m", "e", { via = "charge", x = 0, z = 2.2, kind = "melee" })
        assert.is_true(pa.devastation == true, AV.json(pa))
    end)

    it("H5. control: nothing armed, no upgrade", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 4 }, MASHR)
        activate("m")
        local AV = view("player1")
        local cp = AV.charge_profile("m", "e")
        assert.is_nil(cp.devastation, AV.json(cp))
    end)
end)

-- =====================================================================
-- H7 (g003p1 l185: "cumulative kill 55%" while the pull row said "moves it only 0.9 ... ends engaged with M3: no"):
-- Trapjaw Chain bites only on an enemy that "becomes engaged with this unit by being pulled by it"
-- (registry.lua _arm_trapjaw: Engagement after the forced move). The pull stops at the first base in its line
-- (Movement.force_pull -> Movement.forced_move_stop).
-- =====================================================================
describe("S317 H7: Trapjaw Chain's +3 only for a pull the line lets into engagement", function()
    before_each(fresh)
    after_each(teardown)

    local PR = { p = { hit = 0.5, crit_hit = 0.05, graze = 0.3, crit_graze = 0.05 }, dmg = { hit = 2, crit_hit = 3 } }

    local function board(blocker)
        card_unit("m", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("e", "player2", { 0, 1, 5 }, MASHR, 3)
        if blocker then
            card_unit("b", "player2", { 0, 1, 2.6 }, MASHR)
        end
        assert.is_true((EffectRegistry.equip_attachment("m", "Trapjaw Chain")))
        Engagement.update()
        return view("player1")
    end

    it("H7. control: a clear line, the bite counts", function()
        local AV = board(false)
        local j = AV.with_trapjaw("m", "e", "ranged", PR)
        assert.is_table(j)
        assert.are.equal(5, j.dmg.hit, AV.json(j))
    end)

    it("H7. a base in the line stops the pull short of engagement: no bite", function()
        local AV = board(true)
        assert.is_nil(AV.with_trapjaw("m", "e", "ranged", PR))
    end)
end)

-- =====================================================================
-- H8 (g009p1 l138: "cumulative 84%" on E6 with Helm of Wrath; 36% once it was on 8 hp): Helm of Wrath "Resistance 2
-- skill is active only when unit's health is lower than or equal than half HP" (Templates.CARD_SKILL_OVERRIDES,
-- Templates.CONDITIONS.own_half_hp: health <= floor(max_health / 2), read as each damage is about to be dealt).
-- =====================================================================
describe("S317 H8: several attacks read a reduction that switches on at half HP", function()
    before_each(fresh)
    after_each(teardown)

    it("H8. the profile carries the half-HP classes and the sum over swings reads them", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        assert.is_true((EffectRegistry.equip_attachment("e", "Helm of Wrath")))
        activate("m")
        local AV = view("player1")
        local pr = AV.profile_at("m", "e", { via = "now", kind = "melee" })
        assert.is_table(pr)
        local lo = pr.dmg._low
        assert.is_table(lo, AV.json(pr))
        assert.are.equal(3, pr.dmg._low_hp)
        assert.are.equal(math.max(0, pr.dmg.hit - 2), lo.hit, AV.json(pr))
        local sw = AV.swings_of(pr, 3)
        local with_low = AV.swings_kill(sw, 6)
        local plain = {}
        for _, s in ipairs(sw) do
            local d = {}
            for _, c in ipairs({ "hit", "graze", "crit_hit", "crit_graze" }) do
                d[c] = s.dmg[c]
            end
            plain[#plain + 1] = { p = s.p, dmg = d }
        end
        assert.is_true(with_low < AV.swings_kill(plain, 6) - 0.01, with_low .. " vs " .. AV.swings_kill(plain, 6))
    end)

    it("H8. control: already at half, nothing to add", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR, 3)
        assert.is_true((EffectRegistry.equip_attachment("e", "Helm of Wrath")))
        activate("m")
        local AV = view("player1")
        local pr = AV.profile_at("m", "e", { via = "now", kind = "melee" })
        assert.is_nil(pr.dmg._low, AV.json(pr))
    end)
end)

-- =====================================================================
-- H6 (g017p2 l74): the push row said "3 as it enters" where the engine dealt 2 (Guardian's Aegis: "Resistance 1 skill
-- is active for this unit and all nearby allies"), and the pending hit was judged alone although the push comes first
-- (FAQ KNOCKBACK) and the two together defeated E1. Hazardous damage is Combat.apply_damage (terrain.lua, source
-- "terrain"), through the reductions.
-- =====================================================================
describe("S317 H6: a push into Hazardous is reduced and summed with the pending hit", function()
    before_each(fresh)
    after_each(teardown)

    it("H6. Aegis 3 -> 2 as it enters; 2 + the pending 4 on 6 hp: LETHAL", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("t", "player2", { 0, 1, 1.7 }, MASHR)
        assert.is_true((EffectRegistry.equip_attachment("t", "Guardian's Aegis")))
        local AV = view("player1")
        stub(Movement, "forced_move_stop", function(_tid, _dx, _dz, want)
            return { distance_inches = want, stop_pos = { 0, 1, 1.7 + want } }
        end)
        stub(Bot, "hazard_at", function(p)
            return (p and p[3] and p[3] > 2.5) and 3 or 0
        end)
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { target_id = "t", attacker_id = "a", max_inches = 2, pending_damage = 5 },
        }
        local rows = AV.full_options({ pk = "player1", decision = d })
        local txt = tostring(rows[2].text)
        assert.truthy(txt:find("Hazardous 3: 2 as it enters (after its reductions)", 1, true), AV.json(rows))
        assert.truthy(txt:find("with the hit's pending 4 after it: 6 of its 6 hp, LETHAL", 1, true), txt)
    end)
end)

-- =====================================================================
-- H9 (g022p2 l32-33: "pending 2 -> 2, not lethal" and Resonant Guard "lands 2 -> 1", then Empower Spell +1): Empower
-- Spell "+level damage" to a unit suffering damage from a spell its side plays during the bearer's activation
-- (templates.lua _create_empower_damage_handler, priority 3: after the preventions, on damage above 0).
-- =====================================================================
describe("S317 H9: a pending spell damage carries the caster's Empower Spell", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("s", "player1", { 0, 1, 0 }, "Conclave Scholar")
        card_unit("t", "player2", { 0, 1, 6 }, MASHR, 3)
        activate("s")
        return view("player2")
    end

    local function window()
        return {
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "damage_about_to_be_dealt",
                target_id = "t",
                amount = 2,
                trigger_context = { target_id = "t", amount = 2, source = "spell" },
            },
        }
    end

    it("H9. the stakes: 2 + Empower Spell 1 = 3 on 3 hp, LETHAL", function()
        local AV = board()
        local st = AV.prompt_stakes(window())
        local j = AV.json(st)
        assert.truthy(j:find("Empower Spell +1", 1, true), j)
        assert.is_true(st.lethal == true, j)
    end)

    it("H9. Resonant Guard's landing reads the Empower too: 3 -> 2", function()
        local AV = board()
        State.players.player2.discard = { "Resonant Guard" }
        local f = AV.resonant_guard_fact("player2", window().context)
        assert.truthy(f:find("lands 3 -> 2", 1, true), f)
    end)

    it("H9. control: an attack's damage gets no Empower", function()
        local AV = board()
        local d = window()
        d.context.trigger_context.source = "attack"
        local j = AV.json(AV.prompt_stakes(d))
        assert.is_nil(j:find("Empower", 1, true), j)
    end)
end)

-- =====================================================================
-- H2 (g004p1 l128/l133): a move stop said "where it stands now: kill 0% this round" while an enemy Graft gave a free
-- attack there (the end stop at that spot: 95% "COULD with Graft"). Graft: "another ally you own within 3 inches
-- performs an action of up to 1AP".
-- =====================================================================
describe("S317 H2: a stop's standing figure names the enemy Graft's figure there", function()
    before_each(fresh)
    after_each(teardown)

    it("H2. the exposure keeps the Graft figure, the stop says it beside the 0%", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        activate("m")
        local AV = view("player1")
        local SW = { { p = { hit = 0.95, graze = 0, crit_hit = 0, crit_graze = 0 }, dmg = { hit = 9 } } }
        stub(AV, "graft_attacks", function()
            return { { src = "e", ally = "e", kind = "melee", swings = SW, pile = "discard" } }
        end)
        local ex = AV.exposure("m")
        assert.is_table(ex)
        assert.is_true(math.abs((ex.graft_kill or 0) - 0.95) < 0.001, AV.json(ex))
        local real = AV.exposure
        stub(AV, "exposure", function(uid, x, z, enter, skip)
            if x then
                return { now = { pkill = 0.9, mean = 9 }, hp = 6, text = "LANDING" }
            end
            return real(uid, x, z, enter, skip)
        end)
        local st = AV.exposure_stop("m", { 0, 1, 3 }, nil, nil)
        assert.is_table(st)
        assert.truthy(st.text:find("kill 0% this round, 95% COULD with Graft", 1, true), st.text)
    end)
end)

-- =====================================================================
-- M10 (g002p1 l59-60): "ends in the Overwatch reach of E4: 1 reaction shot" for a holder the engine finds no legal
-- shot for (templates.lua _create_overwatch_handler: no legal attack, no shot). AB.overwatch_at keeps it with kind nil.
-- =====================================================================
describe("S317 M10: the Overwatch stop counts only holders with a shot", function()
    before_each(fresh)
    after_each(teardown)

    local function stops(kind)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 12 }, MASHR)
        local AV = view("player1")
        local pr = kind and { p = { hit = 0.5 }, dmg = { hit = 2 }, e_dealt = 1, p_kill = 0 } or nil
        stub(AV, "overwatch_at", function()
            return { { holder = "e", kind = kind, pr = pr, why = (not kind) and "no legal attack" or nil } }
        end)
        local st = AV.move_stops("m", { 0, 1, 2 }, { kind = "shift" })
        return AV.stop_texts(st)
    end

    it("M10. a holder with no legal shot: no reaction-shot stop", function()
        assert.is_nil(stops(nil):find("reaction shot", 1, true))
    end)

    it("M10 control. a holder with a shot: the stop", function()
        assert.truthy(stops("ranged"):find("1 reaction shot", 1, true))
    end)
end)

-- =====================================================================
-- M11 (g006p2 l86): a 'move toward' stop priced Hazardous on the straight chord (Bot.hazard_cost with no path falls
-- back to { origin, dest }) where the engine's route walked dry. The stop reads the route the engine walks.
-- =====================================================================
describe("S317 M11: a 'move toward' stop reads Hazardous on the engine's route", function()
    before_each(fresh)
    after_each(teardown)

    it("M11. move_stops gets the engine path, never the chord", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        activate("m")
        local AV = view("player1")
        local route = { { 0, 1, 0 }, { 2, 1, 2 }, { 0, 1, 4 } }
        stub(AV, "toward", function()
            return { x = 0, z = 4, moved = 4.4, left = 6 }
        end)
        stub(AV, "engine_path", function()
            return route
        end)
        local nil_path = 0
        stub(Bot, "hazard_cost", function(_, _, path, dest)
            if dest and dest[3] and math.abs(dest[3] - 4) < 0.01 and path == nil then
                nil_path = nil_path + 1
            end
            return 0, 0
        end)
        AV.query({ op = "toward", unit = "m", target = "e" })
        assert.are.equal(0, nil_path)
    end)
end)

-- =====================================================================
-- M19 (g007p1 l37): "GAIN of this charge: kill 5%" left out Fang of the Damned ("Once during this unit's activation,
-- it may suffer 3 damage to perform a free attack"; Actions.use_fang: 0 AP), which GAINS counted (82%).
-- =====================================================================
describe("S317 M19: a step's own gain counts Fang of the Damned's free attack", function()
    before_each(fresh)
    after_each(teardown)

    it("M19. the charge gain names Fang and counts one more attack", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 4 }, MASHR)
        activate("m")
        local AV = view("player1")
        local g0 = AV.step_gain("m", "e", { 0, 1, 2.3 }, { kind = "charge" })
        assert.is_table(g0, "PRECONDITION: a gain without the relic")
        assert.is_true((EffectRegistry.equip_attachment("m", "Fang of the Damned")))
        local g = AV.step_gain("m", "e", { 0, 1, 2.3 }, { kind = "charge" })
        assert.truthy(g.text:find("Fang of the Damned", 1, true), g.text)
        assert.is_true(g.kill > g0.kill, g.kill .. " vs " .. g0.kill)
    end)
end)

-- =====================================================================
-- M5 (g000p2 l62-63): at the Lobotomy window (enemy_activation_start, fired BEFORE on_activation_start) the
-- activation's
-- Single Minded flag is not set yet (templates.lua Single Minded on_activate set_flag), so the view counted no free
-- attack; the engine then gave it.
-- =====================================================================
describe("S317 M5: before on_activation_start, Single Minded reads the skill", function()
    before_each(fresh)
    after_each(teardown)

    it("M5. an activation-start window on the unit: Single Minded counts", function()
        card_unit("u", "player2", { 0, 1, 0 }, "Liastrum Mindcage")
        activate("u")
        local AV = view("player1")
        State.current_activation.single_minded = false
        State.pending_decision = {
            type = "swift_reaction",
            player_key = "player1",
            context = { window_type = "enemy_activation_start", trigger_context = { unit_id = "u" } },
        }
        assert.is_true(AV.single_minded("u"))
        State.pending_decision = nil
        assert.is_false(AV.single_minded("u"), "after the start, the activation's own flag")
    end)
end)

-- =====================================================================
-- M6 (g003p1 l177-178): Necrophage "gain Nimble, Single Minded" with no word that Single Minded's lock
-- (Phases.action_gate_refusal: "Single Minded: may only move or attack") takes the unit's Graft away.
-- =====================================================================
describe("S317 M6: a Necrophage row that gains Single Minded says it locks out the unit's skills", function()
    before_each(fresh)
    after_each(teardown)

    it("M6. Chimer Fleshgrafter gaining Single Minded: Graft cannot be used", function()
        card_unit("g", "player1", { 0, 1, 0 }, "Chimer Fleshgrafter")
        local AV = view("player1")
        local d = {
            type = "necrophage",
            player_key = "player1",
            context = { unit_id = "g", entries = { { name = "x|Liastrum Mindcage", label = "Liastrum Mindcage" } } },
        }
        local rows = AV.full_options({ pk = "player1", decision = d })
        assert.truthy(tostring(rows[1].text):find("Graft cannot be used", 1, true), AV.json(rows))
        assert.truthy(tostring(rows[1].label):find("gain ", 1, true), AV.json(rows))
    end)
end)

-- =====================================================================
-- M21 (g023p2 R7): a Liastrum Stride ("An ally performs a move") banished face up from a revealed bid, another copy on
-- the enemy's printed list, never reached EXPOSURE ("kill 0%", then Stride + two shots).
-- =====================================================================
describe("S317 M21: a free-move spell seen banished with another copy to come is an exposure condition", function()
    before_each(fresh)
    after_each(teardown)

    local function conds(hand)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        State.players.player2.banish = { "Liastrum Stride" }
        State.players.player2.hand = hand
        local AV = view("player1")
        stub(AV, "listed_copies", function(_, name)
            return (name == "Liastrum Stride") and 3 or nil
        end)
        local out = {}
        for _, c in ipairs(AV.exposure_conds("player2")) do
            out[#out + 1] = c.name
        end
        return table.concat(out, ",")
    end

    it("M21. a card in its hand: Liastrum Stride is a condition", function()
        assert.truthy(conds({ "Healing Light" }):find("Liastrum Stride", 1, true))
    end)

    it("M21 control. an empty hand: no condition", function()
        assert.is_nil(conds({}):find("Liastrum Stride", 1, true))
    end)
end)

-- =====================================================================
-- M22 (= R3b; g005p1 l154-155): Chimer Improvement's "Resistance 2 during this activation" (jonru_spells.lua: granted,
-- ungranted at on_activation_end) was read into the later activations of the not-active unit it was cast on.
-- =====================================================================
describe(
    "S317 M22: an activation-scoped grant on a unit not acting now is not read into its later activations",
    function()
        before_each(fresh)
        after_each(teardown)

        it("M22. the board view's row has no Resistance; the grant is back after", function()
            card_unit("a", "player1", { 0, 1, 0 }, MASHR)
            card_unit("b", "player1", { 2.4, 1, 0 }, MASHR)
            card_unit("e", "player2", { 2.4, 1, 9 }, MASHR)
            activate("a")
            assert.is_true(JonruSpells.chimer_grant("player1", "b", "Resistance"))
            assert.truthy(EffectRegistry.has_skill("b", "Resistance"), "PRECONDITION: granted")
            local AV = view("player1")
            AV.code("b")
            local r = AV.suspend_activation_grants()
            assert.is_false(EffectRegistry.has_skill("b", "Resistance"))
            assert.are.equal(5, Templates.reduced_for("b", 5))
            r()
            assert.truthy(EffectRegistry.has_skill("b", "Resistance"))
            local v = AV.view("a")
            local row = nil
            for _, u in ipairs(v.units or {}) do
                if u.id == AV.code("b") then
                    row = u
                end
            end
            assert.is_table(row)
            assert.is_nil(tostring(row.skills):find("Resistance", 1, true), AV.json(row))
            assert.truthy(EffectRegistry.has_skill("b", "Resistance"), "back after the view")
        end)

        it("M22 control. on the active unit it stays", function()
            card_unit("a", "player1", { 0, 1, 0 }, MASHR)
            activate("a")
            assert.is_true(JonruSpells.chimer_grant("player1", "a", "Resistance"))
            local AV = view("player1")
            local r = AV.suspend_activation_grants()
            assert.truthy(EffectRegistry.has_skill("a", "Resistance"))
            r()
        end)
    end
)

-- =====================================================================
-- L1 regression (triage7 READ FIRST 2, game 023 p1 l85): a channel's held targets were named on on_spell_resolved,
-- after the spell's own effect lines (Demanifest's return came first). They are named when the engine announces the
-- cast: after the counter window, right before the resolver (effects/spells.lua dispatch -> Spells.announce_cast).
-- =====================================================================
describe("S317 L1: a channel's held targets are named at the announce, before the effect", function()
    before_each(fresh)
    after_each(teardown)

    it("L1-order. the targets line comes at Spells.announce_cast; the resolve adds none", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        stub(Spells, "announce_cast", function()
            return true
        end)
        local AV = view("player1")
        AV.install_announce_hook()
        AV.C.log = {}
        local d = { player_key = "player2", card_name = "Twin Flames", card_type = "channel", targets = { "m" } }
        AV.spell_cast_line(d)
        Spells.announce_cast({ player_key = "player2", card_name = "Twin Flames", targets = { "m" } })
        assert.are.equal(2, #AV.C.log, AV.json(AV.C.log))
        assert.truthy(AV.C.log[2]:find("Twin Flames targets \1m\1", 1, true), AV.C.log[2])
        AV.spell_resolved_line({ player_key = "player2", card_name = "Twin Flames", cancelled = false })
        assert.are.equal(2, #AV.C.log, AV.json(AV.C.log))
    end)
end)

-- =====================================================================
-- LOW D22 (fixV H14 partial): "you play" in Dreadful Command's COULD words was also printed on the enemy's line.
-- LOW A2-Persist (g015p2 l55/74): the unit pick warned for Overwatch, not for Persist (its handler saves a refreshed
-- unit only; activating exhausts it).
-- =====================================================================
describe("S317 LOW: wording", function()
    before_each(fresh)
    after_each(teardown)

    it("D22. Dreadful Command's trigger words are seat-neutral", function()
        local AV = view("player1")
        assert.is_nil(AV.EXT_WHEN["Dreadful Command"]:find("you play", 1, true))
    end)

    it("A2-Persist. the unit pick says activating ends its Persist", function()
        card_unit("p", "player1", { 0, 1, 0 }, "Dead-at-Arms")
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local AV = view("player1")
        AV.code("p")
        local d = { type = "action_select_unit", player_key = "player1", context = {} }
        State.pending_decision = d
        local s = AV.json(AV.options({ pk = "player1", kind = "decision", decision = d }))
        assert.truthy(s:find("activating it ends its Persist this round", 1, true), s)
    end)
end)

-- M8 (g009p2 l33): every deploy row read "the placed unit itself would have no legal move from here".
describe("S317 M8: the self-closed placement words say the board they were judged on", function()
    it("M8. 'as the board stands now'", function()
        fresh()
        local AV = view("player1")
        assert.truthy(AV.SELF_CLOSED_WORDS:find("as the board stands now", 1, true))
        teardown()
    end)
end)
