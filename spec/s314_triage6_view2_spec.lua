-- S314: the second pass over the step 6 triage (triage6.md) items in lua/agent_view.lua that the first pass (S311)
-- left. Every fixture unit is a REAL CARD_DB row. Rules text relied on is quoted at each block.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S314_VIEW") or "lua/agent_view.lua"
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

-- =====================================================================
-- R3a, the activation-damage copy (S311 changed AB.activation_damage with no spec). Guardian's Aegis: "Resistance 1
-- skill is active for this unit and all nearby allies." game_rules.md: "If a unit has the same ability twice ...: only
-- the instance with the highest modifier applies." Noxious Fumes 2 (Revalis Penitent) hits an enemy at its activation.
-- =====================================================================
describe("S314 R3a: activation damage reads the Aegis aura by the highest-instance rule", function()
    before_each(fresh)
    after_each(teardown)

    it("R3a-act. own Resistance 1 beside a bearer: Noxious Fumes 2 -> 1, not 0", function()
        card_unit("g", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("s", "player1", { 2.4, 1, 0 }, "Akhenzan Shieldmage")
        card_unit("p", "player2", { 2.4, 1, 5 }, "Revalis Penitent")
        assert.is_true((EffectRegistry.equip_attachment("g", "Guardian's Aegis")))
        local AV = view("player1")
        local ad = AV.activation_damage("s")
        assert.is_table(ad, "PRECONDITION: Noxious Fumes reaches S")
        assert.are.equal(1, ad.dmg, AV.json(ad))
    end)

    it("R3a-act. no own Resistance, two bearers: Noxious Fumes 2 -> 1 (the aura once)", function()
        card_unit("g", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("h", "player1", { 4.8, 1, 0 }, "Boneclaw Raider")
        card_unit("n", "player1", { 2.4, 1, 0 }, "Boneclaw Raider")
        card_unit("p", "player2", { 2.4, 1, 5 }, "Revalis Penitent")
        assert.is_true((EffectRegistry.equip_attachment("g", "Guardian's Aegis")))
        assert.is_true((EffectRegistry.equip_attachment("h", "Guardian's Aegis")))
        local AV = view("player1")
        local ad = AV.activation_damage("n")
        assert.is_table(ad, "PRECONDITION: Noxious Fumes reaches N")
        assert.are.equal(1, ad.dmg, AV.json(ad))
        assert.truthy(ad.text:find("Noxious Fumes", 1, true), ad.text)
    end)
end)

-- =====================================================================
-- H5a (g015p1 R5 l123): "the nearest legal point toward E5 within this move: 'move 6,11.1' (18.5\" from it, rim to
-- rim)" with E5 6.4" away: the figure was AB.toward's route inches still to go, labelled rim to rim.
-- =====================================================================
describe("S314 H5a: the nearest legal point's distance is the rim to rim distance from that point", function()
    before_each(fresh)
    after_each(teardown)

    it("H5a. a route of 18.5 inches still to go: the label gives the rim distance at the point", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 12, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.code("m")
        AV.code("e")
        stub(AV, "attack_spot", function()
            return nil, "destination overlaps the tall block @(11,0) r1 of Astarian Pathways"
        end)
        stub(AV, "toward", function()
            return { x = 6, z = 0, moved = 6, left = 18.5 }
        end)
        local rp = AV.reach_point("m", "e")
        local rim = Movement.to_inches(6)
            - Movement.base_radius_of(State.units.m)
            - Movement.base_radius_of(State.units.e)
        assert.truthy(
            rp.error:find("'move 6,0' (" .. AV.num(math.floor(rim * 10 + 0.5) / 10) .. '" from it, rim', 1, true),
            rp.error
        )
        assert.is_nil(rp.error:find("18.5", 1, true), rp.error)
    end)
end)

-- =====================================================================
-- H7 (g017p1 R1 l29; g003p1 R1): "WARNING: M3 crosses Hazardous 3; ends inside Hazardous 3: 3 now and 3 more when
-- its next activation starts (hp 8 -> 5 -> 2)" for a two-move walk whose second move ends outside: the "ends inside"
-- part described the first move's landing. Rules 9 Hazardous: damage as it enters, and when an activation starts in it.
-- =====================================================================
describe("S314 H7: a walk of two or more moves says 'ends inside' only of its last landing", function()
    before_each(fresh)
    after_each(teardown)

    local function board(last_stay)
        State.husks = { husk_1 = { position = { 0, 1, 9 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, -14 }, MASHR)
        activate("m")
        local AV = view("player1")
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
        AV.husk_reach = function()
            return nil
        end
        stub(Bot, "hazard_cost", function(_, _, _, dest)
            if dest and dest[3] and math.abs(dest[3] - 4) < 0.01 then
                return 3, 3
            end
            if dest and dest[3] and math.abs(dest[3] - 7.7) < 0.01 then
                return 3 + last_stay, last_stay
            end
            return 0, 0
        end)
        return AV
    end

    it("H7. the first move ends in it, the last outside: no 'ends inside' for the walk", function()
        local AV = board(0)
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.is_nil(tostring(res.warning):find("ends inside", 1, true), AV.json(res))
        assert.are.equal(3, res.hazard, AV.json(res))
    end)

    it("H7 control. the last move ends inside too: the walk says so", function()
        local AV = board(2)
        -- (S314 H6a would move a wet last landing to a dry claim-range point: none is dry here)
        stub(Bot, "hazard_at", function()
            return 2
        end)
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.truthy(tostring(res.warning):find("ends inside Hazardous 2", 1, true), AV.json(res))
    end)
end)

-- =====================================================================
-- H9 (g015p1 R5 l116-117): the Surge INFO named "(-0.8,-4.1)"; that step was refused as 3.1" by path (the kept point
-- was inside the 3" cap, the rounded one outside). The point is printed to the hundredth, as core.py sends points.
-- =====================================================================
describe("S314 H9: the Surge INFO's landing point is printed to the hundredth", function()
    before_each(fresh)
    after_each(teardown)

    it("H9. a kept landing (-0.84,-4.13) reads as such, not (-0.8,-4.1)", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 16 }, MASHR)
        activate("m")
        local AV = view("player1")
        State.players.player1.hand = { "Healing Light" }
        AV.attack_plan = function()
            return nil
        end
        AV.moved_plan = function()
            return { plan = { kind = "melee", via = "move" }, x = -0.8449, z = -4.1312 }
        end
        local d = { type = "relentless_surge", player_key = "player1", context = { unit_id = "m" } }
        local info = info_of(AV, d)
        assert.truthy(info:find("after the move to (-0.84,-4.13)", 1, true), info)
    end)
end)

-- =====================================================================
-- R8 (g017p2 l85: "M4 took 9: hp 9 -> 0 (DEFEATED)" for M4 at 5/8; g013p2 l64): the hp before was read as hp after +
-- the damage, wrong when health floors at 0. Retribution's amount (the full 9) is right (FAQ RETRIBUTION).
-- =====================================================================
describe("S314 R8: a post-damage window at hp 0 invents no hp before", function()
    before_each(fresh)
    after_each(teardown)

    it("R8. took 9, now at 0: no 'hp 9 -> 0'; it is defeated and the amount is the full damage", function()
        card_unit("t", "player1", { 0, 1, 0 }, MASHR, 0)
        local AV = view("player1")
        local d = {
            type = "swift_reaction",
            player_key = "player1",
            context = { window_type = "damage_suffered", trigger_context = { target_id = "t", amount = 9 } },
        }
        local st = AV.prompt_stakes(d)
        assert.is_true(st.lethal)
        assert.is_nil(st.hp_before, AV.json(st))
        assert.is_nil(st.attacks_note:find("hp 9 -> 0", 1, true), st.attacks_note)
        assert.truthy(st.attacks_note:find(AV.code("t") .. " took 9", 1, true), st.attacks_note)
        assert.truthy(st.attacks_note:find("DEFEATED", 1, true), st.attacks_note)
    end)
end)

-- =====================================================================
-- L20 (g022p1 l50): a merged row 'pull 1-5" (moves 0.5": ...)' read as a 1-5 inch pull. The row says that any of
-- those distances moves it only that far.
-- =====================================================================
describe("S314 L20: a merged push / pull row says any of its distances moves it only so far", function()
    before_each(fresh)
    after_each(teardown)

    it("L20. push 2-4 all stop after 2 inches: the label says so", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("t", "player2", { 0, 1, 1.7 }, MASHR)
        local AV = view("player1")
        stub(Movement, "forced_move_stop", function(_tid, _dx, _dz, want)
            local got = math.min(want, 2)
            return { distance_inches = got, stop_pos = { 0, 1, 1.7 + got } }
        end)
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { target_id = "t", attacker_id = "a", max_inches = 4 },
        }
        local rows = AV.full_options({ pk = "player1", decision = d })
        assert.truthy(rows[2].label:find('push 2-4" (any of these moves it only 2"', 1, true), AV.json(rows))
        assert.is_nil(rows[2].label:find("(moves ", 1, true), rows[2].label)
    end)
end)

-- =====================================================================
-- L9 (g020p1 l59): "Blue (enemy) claims Umbral Cloak with Conclave Scholar: +10 Mastery" under the [OPP] block of
-- E1 (Conclave Scholar), while the claimer was E5: the engine's claim line names the card only. The view marks it
-- with the claimer's code and that the claim is the End Phase's.
-- =====================================================================
describe("S314 L9: the relic claim line names the claimer's code", function()
    before_each(fresh)
    after_each(teardown)

    it("L9. the engine's claim line gets the claimer's code and the End Phase", function()
        card_unit("e1", "player2", { 0, 1, 0 }, MASHR)
        card_unit("e5", "player2", { 5, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.code("e1")
        AV.code("e5")
        State.current_phase = "end_phase"
        AV.C.log = { "x", "Blue (enemy) claims Umbral Cloak with " .. MASHR .. ": +10 Mastery (now 22)." }
        AV.mark_claim_line("e5")
        local s = AV.C.log[2]
        assert.truthy(s:find("claims Umbral Cloak with \1e5\1 (" .. MASHR .. ") at the End Phase: +10", 1, true), s)
        -- once: a second call changes nothing
        AV.mark_claim_line("e5")
        assert.are.equal(s, AV.C.log[2])
    end)
end)

-- =====================================================================
-- L23 (g021p2 l116): 'runefold Twin Flames' refused as "no option named" at a menu '1=move | 2=end activation', with
-- no reason. Runefold Acquisition: "may play basic/elite spells from discard for +1 echo" (the engine's
-- Legacies.can_play_runefold). The NOT OFFERED list names the runefold verb and the engine's reason per spell.
-- =====================================================================
describe("S314 L23: a Runefold not offered says why", function()
    before_each(fresh)
    after_each(teardown)

    it("L23. Twin Flames in the discard, echo 0: 'runefold' NOT OFFERED with the engine's reason", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 3, 1, 0 }, MASHR)
        Legacies.register("player1", "Runefold Acquisition")
        State._legacy_effects = { player1 = { "Runefold Acquisition" } }
        State.players.player1.discard = { "Twin Flames" }
        State.players.player1.echo = 0
        activate("m")
        local ok, why = Legacies.can_play_runefold("player1", "Twin Flames")
        assert.is_false(ok, "PRECONDITION: the engine refuses it")
        local AV = view("player1")
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "m" } }
        State.pending_decision = d
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        for _, o in ipairs(opts) do
            assert.is_nil(tostring(o.label):find("^runefold"), "PRECONDITION: no runefold row: " .. AV.json(opts))
        end
        local g = AV.json(AV.cur.gated or {})
        assert.truthy(g:find('"label":"runefold"', 1, true), g)
        assert.truthy(g:find("Twin Flames: " .. why, 1, true), g)
    end)

    it("L23 control. no basic or elite spell in the discard: no runefold line", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        Legacies.register("player1", "Runefold Acquisition")
        State._legacy_effects = { player1 = { "Runefold Acquisition" } }
        State.players.player1.discard = { MASHR }
        activate("m")
        local AV = view("player1")
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "m" } }
        State.pending_decision = d
        AV.options({ pk = "player1", kind = "decision", decision = d })
        assert.is_nil(AV.json(AV.cur.gated or {}):find("runefold", 1, true))
    end)
end)

-- =====================================================================
-- L31-Bombardment (prev): the Bombardment target pick said nothing of own units in the splash. Card: "deals 3 damage
-- to each other unit within 3"" (allies too; effects/skills.lua bombardment: every unit within 3" of the defender).
-- =====================================================================
describe("S314 L31-Bombardment: the target pick names the splash, own units included", function()
    before_each(fresh)
    after_each(teardown)

    it("L31b. an own unit within 3 inches of the target is named as yours", function()
        card_unit("s", "player1", { -6, 1, 0 }, "Sek'Takar, Scarred Arsonist")
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        card_unit("m2", "player1", { 2.0, 1, 0 }, MASHR)
        activate("s")
        local AV = view("player1")
        AV.code("s")
        AV.code("m2")
        local d = {
            type = "action_select_skill_target",
            player_key = "player1",
            context = { skill_name = "Bombardment", unit_id = "s", valid_targets = { { unit_id = "e" } } },
        }
        local info = info_of(AV, d)
        assert.truthy(info:find("BOMBARDMENT", 1, true), info)
        assert.truthy(info:find("your own units included", 1, true), info)
        assert.truthy(info:find(AV.code("m2") .. " (YOURS) 3", 1, true), info)
    end)
end)

-- =====================================================================
-- E12 (g007p1 R3, g010p1 R8): nothing said, before a charge, that it ends engaged with a Draining Presence unit.
-- Draining Presence: "Whenever an enemy engaged with this unit activates, it cannot spend more than 1 AP until the
-- end of its activation." It binds at the charger's NEXT activation.
-- =====================================================================
describe("S314 E12: a charge on a Draining Presence unit says its next activation is capped", function()
    before_each(fresh)
    after_each(teardown)

    local function charge_row(target_card)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, target_card)
        activate("m")
        local AV = view("player1")
        AV.code("e")
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "m" } }
        State.pending_decision = d
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        for _, o in ipairs(opts) do
            if o.kind == "charge" then
                return o, AV, opts
            end
        end
        return nil, AV, opts
    end

    it("E12. charge on Tragedy of the Wronged: its next activation spends at most 1 AP", function()
        local o, AV, opts = charge_row("Tragedy of the Wronged")
        assert.is_table(o, "PRECONDITION: a charge row: " .. AV.json(opts))
        assert.truthy(
            tostring(o.text):find("ends engaged with E1 (Draining Presence): at its next activation", 1, true),
            AV.json(o)
        )
    end)

    it("E12 control. a charge on a unit without it: no such words", function()
        local o, AV, opts = charge_row(MASHR)
        assert.is_table(o, "PRECONDITION: a charge row: " .. AV.json(opts))
        assert.is_nil(tostring(o.text):find("Draining Presence", 1, true), AV.json(o))
    end)
end)

-- =====================================================================
-- E15-sub (g017p2 l80-81): `kill_plan all` printed "E3 5%" (Persist counted used) without the plan's own "(N% if its
-- owner does not use it)". Persist (Deadeye Archer): the figure without it rides the `all` line as a condition.
-- =====================================================================
describe("S314 E15: kill_plan all keeps the Persist alternative", function()
    before_each(fresh)
    after_each(teardown)

    it("E15. a Persist target: the all line says the figure if its owner does not use it", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 2.2 }, "Deadeye Archer", 1)
        activate("m")
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        assert.is_table(kp, "PRECONDITION: a plan")
        assert.truthy(kp.text:find("if its owner does not use it", 1, true), "PRECONDITION: Persist ready: " .. kp.text)
        local res = AV.query({ op = "kill_plan", target = "all" })
        local s = AV.json(res)
        assert.truthy(s:find("if its owner does not use Persist", 1, true), s)
    end)
end)

-- =====================================================================
-- E19 (g005p1 R4, g002p2 R4/R6): BEST SHOTS listed a shot by a unit that cannot activate yet. Frenzied: "must be
-- activated before allies you own without Frenzied" (Actions.can_activate). The legend says the order.
-- =====================================================================
describe("S314 E19: BEST SHOTS says a shot waits for the own Frenzied units", function()
    before_each(fresh)
    after_each(teardown)

    local function ids()
        local t = {}
        for id in pairs(State.units) do
            t[#t + 1] = id
        end
        table.sort(t)
        return t
    end

    it("E19. an unactivated own Frenzied unit: the non-Frenzied shooter's shot names the order", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 2.2 }, MASHR)
        card_unit("f", "player1", { -14, 1, -14 }, "Paxos Gorehorn")
        Engagement.update()
        local AV = view("player1")
        AV.code("m")
        AV.code("f")
        local bs = AV.best_shots("player1", ids())
        assert.is_table(bs and bs.shots, "PRECONDITION: shots")
        assert.truthy(
            bs.legend:find(AV.code("m") .. " can activate only after your Frenzied " .. AV.code("f"), 1, true),
            bs.legend
        )
    end)

    it("E19 control. the Frenzied unit exhausted: no order words", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 2.2 }, MASHR)
        card_unit("f", "player1", { -14, 1, -14 }, "Paxos Gorehorn")
        State.units.f.exhausted = true
        Engagement.update()
        local AV = view("player1")
        local bs = AV.best_shots("player1", ids())
        assert.is_nil(bs.legend:find("Frenzied", 1, true), bs.legend)
    end)
end)

-- =====================================================================
-- E21-Mind Drain (g002p2): activating a unit engaged with an enemy Corpseleech milled the top 2 with no word before
-- the pick. Mind Drain: "Whenever an enemy engaged with this unit activates, its owner discards the top N cards of
-- their deck. If a spell was discarded this way, they lose N echo." (templates.lua: Dire's gate, engaged + line of
-- effect.)
-- =====================================================================
describe("S314 E21: the unit pick says that activating a unit engaged with Mind Drain mills", function()
    before_each(fresh)
    after_each(teardown)

    local function rows(leech_z)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("l", "player2", { 0, 1, leech_z }, "Corpseleech")
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Engagement.update()
        local AV = view("player1")
        AV.code("m")
        AV.code("l")
        local d = { type = "action_select_unit", player_key = "player1", context = {} }
        State.pending_decision = d
        return AV.options({ pk = "player1", kind = "decision", decision = d }), AV
    end

    it("E21-md. engaged with Corpseleech: its row says it mills the top 2", function()
        local opts, AV = rows(1.4)
        assert.is_true(Engagement.is_engaged_with("m", "l"), "PRECONDITION: engaged")
        local s = AV.json(opts)
        assert.truthy(s:find("activating it mills your top 2 (Mind Drain of E1", 1, true), s)
    end)

    it("E21-md control. not engaged: no mill words", function()
        local opts, AV = rows(9)
        assert.is_nil(AV.json(opts):find("Mind Drain", 1, true), AV.json(opts))
    end)
end)

-- =====================================================================
-- E21-Vexillum (g012p2): moving the Martyr's Vexillum bearer left M5 outside its 3" with no word. The relic: the bearer
-- absorbs damage dealt to an ally within 3" (effects/legacies.lua _register_martyrs_vexillum).
-- =====================================================================
describe("S314 E21: moving a Martyr's Vexillum bearer names the allies it leaves", function()
    before_each(fresh)
    after_each(teardown)

    it("E21-vex. the bearer moves 10 inches away: the ally within 3 inches now is named", function()
        card_unit("v", "player1", { 0, 1, 0 }, MASHR)
        card_unit("m", "player1", { 2.4, 1, 0 }, MASHR)
        State.units.v.attachments = { "Martyr's Vexillum" }
        local AV = view("player1")
        AV.code("v")
        AV.code("m")
        local w = tostring(AV.landing_warning("v", { -10, 1.1, 0 }))
        assert.truthy(w:find("Martyr's Vexillum: " .. AV.code("m") .. " is no longer within 3", 1, true), w)
        -- control: a short step that keeps it within 3"
        local w2 = tostring(AV.landing_warning("v", { 0.5, 1.1, 0 }))
        assert.is_nil(w2:find("Vexillum", 1, true), w2)
    end)
end)

-- =====================================================================
-- H20 (prev g019p2 l87): 'charge E1' landed at its Reach, not engaged with E1 ("NOT OFFERED: Pact of Demise (...engaged
-- with each other)"); the row said only "(flank landing)". Rules: engagement is within 1" (with line of effect); a
-- Reach 3 attack may be made from farther, and the charge stops where its attack reaches.
-- =====================================================================
describe("S314 H20: a charge that stops at its Reach says it does not engage", function()
    before_each(fresh)
    after_each(teardown)

    it("H20. Epher's charge into a ringed target: the row says not engaged with it", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Epher, the Setting Sun")
        card_unit("c", "player2", { 6, 1, 0 }, MASHR)
        for k = 0, 5 do
            local a = 2 * math.pi * k / 6
            card_unit("r" .. k, "player2", { 6 + 1.05 * math.cos(a), 1, 1.05 * math.sin(a) }, MASHR)
        end
        activate("m")
        local AV = view("player1")
        AV.code("c")
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "m" } }
        State.pending_decision = d
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local row = nil
        for _, o in ipairs(opts) do
            if o.kind == "charge" and o.target == AV.code("c") then
                row = o
            end
        end
        assert.is_table(row, "PRECONDITION: a charge on c: " .. AV.json(opts))
        assert.truthy(
            tostring(row.text):find("lands at its Reach, not engaged with " .. AV.code("c"), 1, true),
            AV.json(row)
        )
    end)

    it("H20 control. a Reach 1 charger lands engaged: no such words", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("c", "player2", { 5, 1, 0 }, MASHR)
        activate("m")
        local AV = view("player1")
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "m" } }
        State.pending_decision = d
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        assert.is_nil(AV.json(opts):find("not engaged with", 1, true), AV.json(opts))
    end)
end)

-- =====================================================================
-- H18 (g002p2 R2 l65): Trample Through's position prompt listed points 1" and 2" from the unit only (the first eight
-- legal points of the inner rings). Trample Through: "An ally performs a shift. ... Deal 3 damage to each unit it
-- passes over" (a shift: a straight line within SPD). Points at the unit's full SPD are listed too.
-- =====================================================================
describe("S314 H18: Trample Through's points reach the unit's full SPD", function()
    before_each(fresh)
    after_each(teardown)

    it("H18. every point within SPD legal: a point at the full SPD is offered", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 20 }, MASHR)
        local AV = view("player1")
        AV.code("m")
        local spd = tonumber(State.units.m.stats.speed or State.units.m.stats.spd) or 5
        local d = {
            type = "action_select_spell_slot_position",
            player_key = "player1",
            context = {
                card_name = "Trample Through",
                unit_id = "m",
                check = function(p)
                    return Movement.to_inches(math.sqrt(p[1] ^ 2 + p[3] ^ 2)) <= spd + 0.01
                end,
            },
        }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local s = AV.json(opts)
        assert.truthy(s:find("point " .. AV.num(spd) .. '\\" from ' .. AV.code("m"), 1, true), s)
    end)
end)

-- =====================================================================
-- R6 (g014p2 l38, g017p1 l25): Forced March cast on an ENEMY in the caster's own activation: "STATS E2 ... spd9" and
-- "M1 carrier: attackable this round by E2" / "in claim range after moves: E1". Forced March: "Deal 2 damage to a unit.
-- During this activation, it gets +3 SPD" -- the buff ends with the caster's activation; the enemy's own later
-- activation moves at its printed SPD.
-- =====================================================================
describe("S314 R6: an activation-scoped SPD buff is not read into a later activation", function()
    before_each(fresh)
    after_each(teardown)

    it("R6. Forced March on an enemy in M1's activation: the view's reach for it uses its printed SPD", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        activate("m")
        local base = Combat.effective_stat("e", "spd")
        Spells.arm_activation_effect(
            "damage_and_buff",
            { target_id = "e", buff_stat = "spd", buff_value = 3, spell_name = "Forced March" }
        )
        assert.are.equal(base + 3, Combat.effective_stat("e", "spd"), "PRECONDITION: the buff is live")
        local AV = view("player1")
        AV.code("e")
        local restore = AV.suspend_activation_spd()
        local during = Combat.effective_stat("e", "spd")
        restore()
        assert.are.equal(base, during)
        assert.are.equal(base + 3, Combat.effective_stat("e", "spd"), "the buff is back after the view")
        local v = AV.view("m")
        local s = AV.json(v)
        assert.truthy(s:find('"spd":' .. base, 1, true), s:sub(1, 3000))
        assert.is_nil(s:find('"spd":' .. (base + 3), 1, true), s:sub(1, 3000))
    end)

    it("R6 control. the buff on the active unit itself stays", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        activate("m")
        local base = Combat.effective_stat("m", "spd")
        Spells.arm_activation_effect(
            "damage_and_buff",
            { target_id = "m", buff_stat = "spd", buff_value = 3, spell_name = "Forced March" }
        )
        local AV = view("player1")
        local restore = AV.suspend_activation_spd()
        local during = Combat.effective_stat("m", "spd")
        restore()
        assert.are.equal(base + 3, during)
    end)
end)

-- =====================================================================
-- R5 (g004p2 l217, g003p1 l94): with a Graft stat grant pending, STATS showed M3 at "pow h6/g3" and GAINS priced its
-- whole later activation at POW 6 (melee x3: 85%; after the granted attack POW 3, 61%). Graft: "... another ally ...
-- performs an action of up to 1AP using the chosen ability or stat" -- one action. The lease (effects/skills.lua
-- entry.stat_lease, read by Combat.stat_lease) is the granted action's alone.
-- =====================================================================
describe("S314 R5: a Graft stat lease is not read into the unit's own activation", function()
    before_each(fresh)
    after_each(teardown)

    it("R5. the board view reads the printed POW, and says the leased POW is the granted action's", function()
        card_unit("g", "player1", { 0, 1, 0 }, MASHR)
        card_unit("x", "player1", { 2.4, 1, 0 }, MASHR)
        card_unit("e", "player2", { 2.4, 1, 2.4 }, MASHR)
        activate("g")
        local ph = Combat.effective_stat("x", "pow_hit")
        State.current_activation.granted_actions = {
            {
                unit_id = "x",
                door = "graft",
                action = "attack",
                stat_lease = { stat = "pow", hit = ph + 3, graze = 3 },
            },
        }
        assert.are.equal(ph + 3, Combat.effective_stat("x", "pow_hit"), "PRECONDITION: the lease is live")
        local AV = view("player1")
        AV.code("x")
        local v = AV.view("g")
        local row = nil
        for _, u in ipairs(v.units or {}) do
            if u.id == AV.code("x") then
                row = u
            end
        end
        assert.is_table(row, AV.json(v):sub(1, 2000))
        assert.truthy(tostring(row.pow):find("h" .. ph, 1, true), AV.json(row))
        assert.truthy(tostring(row.skills):find("for the granted action only", 1, true), AV.json(row))
        assert.are.equal(ph + 3, Combat.effective_stat("x", "pow_hit"), "the lease is back after the view")
    end)
end)

-- =====================================================================
-- E13 (g011p1 l92: "M2 (active) attack E1 (carrier) (ranged x1): kill 5%" on hp 3, M2 a Cabra Mauler with Pull 6 and
-- Trapjaw Chain; g016p1): Trapjaw Chain: "Whenever an enemy becomes engaged with this unit by being pulled by it, that
-- enemy suffers 3 damage." Pull (templates.lua: a ranged hit or critical hit, the defender alive) can bring it in.
-- =====================================================================
describe("S314 E13: a ranged hit that pulls into engagement adds Trapjaw Chain's 3", function()
    before_each(fresh)
    after_each(teardown)

    local function board(chain)
        card_unit("m", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("e", "player2", { 0, 1, 5 }, MASHR, 3)
        if chain then
            assert.is_true((EffectRegistry.equip_attachment("m", "Trapjaw Chain")))
        end
        activate("m")
        local AV = view("player1")
        AV.code("e")
        return AV
    end

    it("E13. the first ranged hit's damage gains 3 (after reductions), named in the odds", function()
        local AV0 = board(false)
        local plain = AV0.odds("m", "e").text
        teardown()
        fresh()
        local AV = board(true)
        local o = AV.odds("m", "e").text
        assert.truthy(o:find("Trapjaw", 1, true), o)
        local function hit_dmg(s)
            return tonumber(s:match("hit %d+%% %(dmg (%d+)%)"))
        end
        assert.is_number(hit_dmg(plain), plain)
        assert.are.equal(hit_dmg(plain) + 3, hit_dmg(o), o)
    end)
end)

-- =====================================================================
-- H6a (g008p1 R1 l37): 'move toward husk_2 all' planned its last leg to end in Hazardous 3 at (-0.73,7.23); the typed
-- 'move -5.73,8.69' + 'move toward husk_2' then ended dry and claiming. Rules 9 Hazardous: damage as it enters and at
-- its next activation start. A walk to a husk whose last landing is wet tries the claim ring for a dry landing that
-- one move from the leg before reaches (the engine's move check), with no Hazardous on the way.
-- =====================================================================
describe("S314 H6a: a walk to a husk takes a dry last landing in claim range when one exists", function()
    before_each(fresh)
    after_each(teardown)

    local function board(dry_ok)
        State.husks = { husk_1 = { position = { 0, 1, 9 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, -14 }, MASHR)
        activate("m")
        local AV = view("player1")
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
        AV.husk_reach = function()
            return nil
        end
        local function wet(p)
            return p and p[3] and p[3] < 8.2 and p[3] > 6.5 and math.abs(p[1]) < 1.2
        end
        stub(Bot, "hazard_cost", function(_, _, _, dest)
            if wet(dest) then
                return 3, 3
            end
            return 0, 0
        end)
        stub(Bot, "hazard_at", function(p)
            return wet(p) and 3 or 0
        end)
        AV.vm = function(_, dest)
            return { valid = dry_ok, path = { { 0, 1, 4 }, dest } }
        end
        return AV
    end

    it("H6a. a dry claim-range point one move away: the last leg goes there", function()
        local AV = board(true)
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        local fin = res.legs[#res.legs]
        assert.is_falsy(fin.z < 8.2 and fin.z > 6.5 and math.abs(fin.x) < 1.2, AV.json(res))
        assert.truthy(AV.claim_rim_of("m", State.husks.husk_1, fin) <= 1.001, AV.json(res))
        assert.is_true(math.abs(fin.x - res.x) < 0.001 and math.abs(fin.z - res.z) < 0.001, AV.json(res))
    end)

    it("H6a control. no dry point the move check accepts: the walk stays as planned", function()
        local AV = board(false)
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        local fin = res.legs[#res.legs]
        assert.are.equal(7.7, fin.z, AV.json(res))
    end)
end)

-- =====================================================================
-- E4 / E3 (g014p2 l21-23: "BEST SHOTS: no attack is legal for any of your units this round" beside HUSKS "COULD with
-- a public effect: M1 with Dreadful Command (your Legacy)", and the game-winning Dreadful Command attack followed;
-- g005p2: a Graft grant's attack killed E6 while BEST SHOTS knew no such row). Dreadful Command (Heartlock): "... a
-- non-Seeker, Fallen ally you own may perform an attack or a move after that spell resolves". Graft: "... another
-- ally ... performs an action of up to 1AP using the chosen ability or stat." The absolute "no attack" words name
-- the grants they do not count.
-- =====================================================================
describe("S314 E4/E3: 'no attack' words name the own grants they leave out", function()
    before_each(fresh)
    after_each(teardown)

    local function ids()
        local t = {}
        for id in pairs(State.units) do
            t[#t + 1] = id
        end
        table.sort(t)
        return t
    end

    it("E4. Dreadful Command on the legacy: kill_plan's empty line and BEST SHOTS' none name it", function()
        card_unit("m", "player1", { 0, 1, -16 }, MASHR)
        card_unit("e", "player2", { 0, 1, 16 }, MASHR)
        State.players.player1.legacy_card = "Heartlock"
        State._legacy_effects = { player1 = { "Heartlock" } }
        Engagement.update()
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        assert.truthy(kp.text:find("none of your units can attack it this round", 1, true), "PRECONDITION: " .. kp.text)
        assert.truthy(kp.text:find("Dreadful Command", 1, true), kp.text)
        local bs = AV.best_shots("player1", ids())
        assert.is_table(bs and bs.none, "PRECONDITION: no shot")
        assert.truthy(tostring(bs.none.could):find("Dreadful Command", 1, true), AV.json(bs))
    end)

    it("E3. an own grafter that can still act: Graft is named", function()
        card_unit("m", "player1", { 0, 1, -16 }, "Chimer Fleshgrafter")
        card_unit("e", "player2", { 0, 1, 16 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        assert.truthy(kp.text:find("Graft (" .. AV.code("m"), 1, true), kp.text)
    end)

    it("E4 control. no grant: the plain words", function()
        card_unit("m", "player1", { 0, 1, -16 }, MASHR)
        card_unit("e", "player2", { 0, 1, 16 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        assert.is_nil(kp.text:find("not counted", 1, true), kp.text)
        assert.is_nil(AV.best_shots("player1", ids()).none.could)
    end)
end)

-- =====================================================================
-- L1 (g018p2 l45, g020p1 l76 and others): EVENTS "[spell] Red (enemy) casts Twin Flames (channel) on M5 (...), M4
-- (...)" and "[OPP] action_select_spell_target -> target M4 (...) (for Liastrum Discharge)" above the counter window's
-- "its targets are not shown in this window". FAQ Dec 2026 NEUTRALIZING WARD / REVERSION / RUNEFOLD WARD: "Can I play
-- this spell after my opponent has declared the target ...? A: No." (owner's S289 ruling: the counter window carries no
-- targets). A channel's targets are named once it resolves.
-- =====================================================================
describe("S314 L1: a channel's targets are named after the counter window, not at the cast", function()
    before_each(fresh)
    after_each(teardown)

    it("L1. the cast line names no target; the resolve names them; a countered cast never does", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.C.log = {}
        local d = { player_key = "player2", card_name = "Twin Flames", card_type = "channel", targets = { "m" } }
        AV.spell_cast_line(d)
        local cast = AV.C.log[#AV.C.log]
        assert.truthy(cast:find("casts Twin Flames (channel)", 1, true), cast)
        assert.is_nil(cast:find(" on ", 1, true), cast)
        AV.spell_resolved_line({
            player_key = "player2",
            card_name = "Twin Flames",
            cancelled = false,
            targets = { "m" },
        })
        local res = AV.C.log[#AV.C.log]
        assert.truthy(res:find("Twin Flames targets \1m\1", 1, true), res)
        -- countered: nothing named
        AV.C.log = {}
        AV.spell_cast_line(d)
        AV.spell_resolved_line({
            player_key = "player2",
            card_name = "Twin Flames",
            cancelled = true,
            targets = { "m" },
        })
        assert.are.equal(1, #AV.C.log, AV.json(AV.C.log))
    end)

    it("L1. the opponent's target answer for a channel is not told to the other seat; its own seat keeps it", function()
        local AV = view("player1")
        AV.C.log = { "[OPP] action_select_spell_target -> target M4 (Mashr) (for Liastrum Discharge)" }
        AV.C.log_seat = { "player2" }
        assert.is_nil(AV.seat_line(1))
        -- a swift's target (a reaction on the board) is still told
        AV.C.log = { "[OPP] action_select_spell_target -> target M4 (Mashr) (for Rush of Salvation)" }
        assert.truthy(AV.seat_line(1))
    end)
end)

-- =====================================================================
-- L3 (g019p1 l28): "[OPP] warding_insight -> puts the card it looked at on the bottom of its deck" and, in the same
-- reply, "ENEMY KNOWN CARD: Valcarist Priest (4): revealed by Ark's Vision in R1, on top of its deck". Warding Insight:
-- "look at the top card of your deck. Place it on the top or bottom of your deck." (FAQ Dec ARK OF LAMENTATION: Ark's
-- Vision resolves first, then the card may go to the bottom.) The public bottom answer moves the known card.
-- =====================================================================
describe("S314 L3: a known top card put on the bottom by Warding Insight is said to be there", function()
    before_each(fresh)
    after_each(teardown)

    it("L3. Ark's Vision reveal, then the bottom answer: 'on the bottom of its deck'", function()
        local AV = view("player1")
        State.players.player2.legacy_card = "Ark of Lamentation"
        State.players.player2.deck = { "Mashr", "Mashr", "Mashr" }
        AV.C.log = {
            "[Ark's Vision] reveals Mashr.",
            "[OPP] warding_insight -> puts the card it looked at on the bottom of its deck",
        }
        AV.C.log_seat = { nil, "player2" }
        local kc = AV.known_cards("player1")
        local s = AV.json(kc)
        assert.truthy(s:find("ENEMY KNOWN CARD: Mashr", 1, true), s)
        assert.truthy(s:find("on the bottom of its deck", 1, true), s)
        assert.is_nil(s:find("on top of its deck", 1, true), s)
    end)

    it("L3 control. kept on top: 'on top of its deck'", function()
        local AV = view("player1")
        State.players.player2.legacy_card = "Ark of Lamentation"
        State.players.player2.deck = { "Mashr", "Mashr", "Mashr" }
        AV.C.log = {
            "[Ark's Vision] reveals Mashr.",
            "[OPP] warding_insight -> keeps the card it looked at on top of its deck",
        }
        AV.C.log_seat = { nil, "player2" }
        local s = AV.json(AV.known_cards("player1"))
        assert.truthy(s:find("on top of its deck", 1, true), s)
    end)
end)

-- =====================================================================
-- E1, the view half (g009p2 l95: "odds M1 E6 with Thunderous Devastation: ... kills 5% / Thunderous Devastation: not in
-- the attack model", the spell already cast on M1). Thunderous Devastation: "During this activation on an ally's next
-- attack: - If it scores a graze, it becomes a hit instead. - If it scores a hit, it becomes a critical hit instead."
-- FAQ Jul 2026 p24: a critical graze becomes a hit too. The armed record (effects/spells.lua, State.
-- activation_spell_effects, used = false) upgrades the unit's FIRST attack in the view's figures; bot.lua is untouched.
-- =====================================================================
describe("S314 E1: an armed Thunderous Devastation is in the view's figures for the next attack", function()
    before_each(fresh)
    after_each(teardown)

    it("E1. graze and critical graze read as hits, hits as critical hits, on the first attack", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 2.2 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.code("e")
        local plain = AV.odds("m", "e").text
        Spells.arm_activation_effect(
            "thunderous_devastation",
            { target_id = "m", player_key = "player1", used = false }
        )
        local o = AV.odds("m", "e").text
        local function cls(s, name)
            return tonumber(s:match(name .. " (%d+)%%"))
        end
        assert.are.equal(0, cls(o, "graze"), o)
        assert.are.equal(cls(plain, "graze") + cls(plain, "nat%-1"), cls(o, "hit"), plain .. " || " .. o)
        assert.truthy(o:find("Thunderous Devastation", 1, true), o)
        -- spent: the plain figures again
        State.activation_spell_effects[#State.activation_spell_effects].data.used = true
        assert.are.equal(cls(plain, "hit"), cls(AV.odds("m", "e").text, "hit"))
    end)
end)
