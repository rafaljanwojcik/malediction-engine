-- S278: view faults from round 7 of the pilot reports (scratchpad triage faults7/triage.md, group 1: the faults whose
-- fix is in lua/agent_view.lua). Every fixture unit is a REAL CARD_DB row; the legacy is the real Will of the Forge
-- (Caldera's Fist); decisions are the engine's own (raised by the engine, or built with the fields its raiser sets).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S278_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12, Dash, Nimble, pow h4/g2
local GREED = "Tragedy of Greed" -- a Spirit
local GRIZA = "Griza, Lingering Wound" -- Spirit Master
local BOAR = "Cursehost Boar" -- Death Throes
local EPHER = "Epher, the Setting Sun" -- Sweep
local ARTILLERIST = "Conclave Artillerist" -- Spell Strike, a shooter
local FORGE = "Will of the Forge" -- legacy: Hammerhaft's Heritage, Caldera's Fist
local GAUNTLETS = "Feral Gauntlets" -- Rend 3, Accuracy 2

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

local function texts_of(list)
    local t = {}
    for _, s in ipairs(list or {}) do
        t[#t + 1] = type(s) == "table" and tostring(s.text) or tostring(s)
    end
    return table.concat(t, " || ")
end

-- =========================================================================
describe("S278 faults 1-2: Caldera's Fist on the seat's own attack, and Rend after the hit", function()
    before_each(fresh)
    after_each(teardown)

    ---p2p_s6 #46's shape: the seat's attacker (Rend 3 from its only item, Feral Gauntlets) makes its second melee hit
    ---on one enemy; the Fist prompt is read. Returns the stakes and the prompt's INFO lines.
    local function second_hit_fist(target_hp)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", GAUNTLETS)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER, target_hp)
        State._legacy_effects.player1 = { FORGE }
        Legacies._register_calderas_fist("player1")
        activate("a")
        local AV = view("player1")
        AV.attack_watch_ensure()
        local st, info, d2 = nil, nil, nil
        local fists = 0
        State._decision_auto_resolver = function(d)
            if d.type == "calderas_fist" then
                fists = fists + 1
                if fists == 2 then
                    st = AgentView.prompt_stakes(d)
                    d2 = d
                    local okp, inf =
                        pcall(AgentView.prompt_info, { pk = "player1", decision = d, kind = "decision" }, d, d.context)
                    info = okp and inf or nil
                end
                return { decline = true }
            end
            return nil
        end
        Combat._die_override = 13
        Combat._die_override_persist = true
        Actions.perform_attack("a", "e", "melee", function() end)
        assert.are.equal(1, Actions.melee_hits_by("a", "e"), "PRECONDITION: the first attack was a melee hit")
        Actions.perform_attack("a", "e", "melee", function() end)
        assert.is_table(st, "PRECONDITION: the second hit's Fist prompt")
        return st, info, d2, AV
    end

    it("F1. the attacker's own Fist is 'your legacy' and 'you may', never 'the enemy's legacy'", function()
        local st = second_hit_fist(12)
        local n = tostring(st.attacks_note)
        assert.truthy(n:find("CALDERA'S FIST (your legacy): you may destroy", 1, true), n)
        assert.is_nil(n:find("the enemy's legacy", 1, true), n)
    end)

    -- S289 (December 2026 FAQ, ATTACK p12; owner): Rend is part of the second hit's damage. Was: "counts the Rend
    -- after it" (a `then Rend 3` note, `rend_lethal`).
    it(
        "F2. the second melee hit's prompt counts the Rend in its damage: LETHAL; the Fist on the Rend item loses it",
        function()
            -- hp 9: the first hit 4 -> 5; this hit 4 + Rend 3 = 7 kills; the Fist on the Gauntlets (+2) would also
            -- kill but takes the Rend with the item
            local st, info, d2 = second_hit_fist(9)
            local n = tostring(st.attacks_note)
            assert.is_nil(n:find("then Rend", 1, true), n)
            assert.are.equal(7, tonumber(st.damage), n)
            assert.is_true(st.lethal, n)
            local it = type(info) == "table" and table.concat(info, " | ") or tostring(info)
            assert.truthy(it:find("only source of Rend", 1, true), it .. " // " .. tostring(d2 and d2.type))
        end
    )

    it("F2 control. a first hit (no Rend due) says nothing of Rend", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", GAUNTLETS)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        State._legacy_effects.player1 = { FORGE }
        Legacies._register_calderas_fist("player1")
        activate("a")
        local AV = view("player1")
        AV.attack_watch_ensure()
        local st = nil
        State._decision_auto_resolver = function(d)
            if d.type == "calderas_fist" then
                st = st or AgentView.prompt_stakes(d)
                return { decline = true }
            end
            return nil
        end
        Combat._die_override = 13
        Combat._die_override_persist = true
        Actions.perform_attack("a", "e", "melee", function() end)
        assert.is_table(st)
        assert.is_nil(tostring(st.attacks_note):find("Rend", 1, true), tostring(st.attacks_note))
        assert.is_nil(st.rend)
    end)
end)

-- =========================================================================
describe("S278 fault 4 (+gap 52): a Dash unit not active moves free and keeps two attacks", function()
    before_each(fresh)
    after_each(teardown)

    it("F4. a move then melee x2 is taken over a charge's single attack", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 5, 1, 0 }, MASHR)
        local AV = view("player1")
        assert.is_true(AV.reach_ctx("a").free, "a Dash unit not yet active has its free move")
        local p = AV.attack_plan("a", "e")
        assert.is_table(p)
        assert.are.equal("move", p.via, AV.json(p))
        assert.are.equal(2, p.n, AV.json(p))
    end)

    it("F4 control. an exhausted Dash unit has no free move", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 5, 1, 0 }, MASHR)
        State.units.a.exhausted = true
        local AV = view("player1")
        assert.is_false(AV.reach_ctx("a").free)
    end)
end)

-- =========================================================================
describe("S278 faults 5 and 20: 'move to reach' stops", function()
    before_each(fresh)
    after_each(teardown)

    it("F20. a short move the Dash makes free is no 'for 1 AP' stop", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 2.5, 1, 0 }, MASHR)
        activate("a")
        local AV = view("player1")
        assert.is_true(Actions.has_free_move(), "PRECONDITION: the free move is open")
        local rp = AV.query({ op = "reach_point", unit = AV.code("a"), target = AV.code("e") })
        assert.is_number(rp.x, AV.json(rp))
        assert.is_true((tonumber(rp.move) or 9) < AV.MIN_MOVE, "PRECONDITION: a short move: " .. AV.json(rp))
        assert.is_nil(texts_of(rp.stops):find("for 1 AP", 1, true), texts_of(rp.stops))
    end)

    it("F5. the two-leg route checks the free leg's landing too: an engagement the next leg leaves", function()
        -- Rogarth: Dash, no Nimble (a Nimble mover provokes no free hit)
        card_unit("a", "player1", { 0, 1, 0 }, "Rogarth, the Breaker")
        card_unit("e", "player2", { 15, 1, 0 }, MASHR)
        card_unit("b", "player2", { 8, 1, 1.9 }, MASHR)
        activate("a")
        local AV = view("player1")
        local rp = AV.query({ op = "reach_point", unit = AV.code("a"), target = AV.code("e") })
        assert.is_table(rp.dash, "PRECONDITION: a two-leg route: " .. AV.json(rp))
        assert.is_table(rp.dash_stops, AV.json(rp))
        assert.is_table(rp.final_stops or {}, AV.json(rp))
        local all = texts_of(rp.stops)
        local ds = texts_of(rp.dash_stops)
        assert.truthy(ds:find(AV.code("b"), 1, true), "the free leg ends engaged with b: " .. ds)
        assert.truthy(all:find("the free move (Dash) to", 1, true), all)
    end)
end)

-- =========================================================================
describe("S278 fault 9: granted moves out of an engagement", function()
    before_each(fresh)
    after_each(teardown)

    it("F9. a granted move row of an engaged unit names the free hits and stops", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.4, 1, 0 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        assert.is_true(#AV.leave_hits("a", "move") > 0, "PRECONDITION: engaged, a move draws a free hit")
        local d = {
            type = "action_granted_move",
            player_key = "player1",
            context = { unit_id = "a", card_name = MASHR, no_retaliation = false, max_inches = 4 },
        }
        State.pending_decision = d
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local moved = 0
        for _, o in ipairs(opts or {}) do
            if o.kind == "move" then
                moved = moved + 1
                assert.truthy(texts_of(o.stops):find("free hit", 1, true), AV.json(o))
            end
        end
        assert.is_true(moved > 0, "PRECONDITION: move rows")
    end)

    it("F9 control. a grant that provokes nothing (no_retaliation) carries no free-hit stop", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.4, 1, 0 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local d = {
            type = "action_granted_move",
            player_key = "player1",
            context = { unit_id = "a", card_name = MASHR, no_retaliation = true, max_inches = 4 },
        }
        State.pending_decision = d
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.kind == "move" then
                assert.is_nil(texts_of(o.stops):find("free hit", 1, true), AV.json(o))
            end
        end
    end)
end)

-- =========================================================================
describe("S278 fault 10: a husk within 1 inch with no line of effect", function()
    before_each(fresh)
    after_each(teardown)

    it("F10. husk_reach says the line of effect, not 'too far'", function()
        State.husks.h1 = { husk_id = "h1", position = { 1.5, 1, 0 }, active = true }
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        -- the engine's own refusal shape (endgame.lua: the distance holds, only line of effect fails)
        stub(Endgame, "can_claim_relic", function()
            return { valid = false, reason = "unit too far from husk", no_loe = true }
        end)
        local AV = view("player1")
        local x = AV.husk_reach("a", "h1")
        assert.truthy(tostring(x.why):find("no line of effect", 1, true), AV.json(x))
        assert.is_nil(tostring(x.why):find("too far", 1, true), AV.json(x))
    end)
end)

-- =========================================================================
describe("S278 fault 11: Spell Strike of a unit not active", function()
    before_each(fresh)
    after_each(teardown)

    it("F11. a spell played in the enemy's activation gives no +1 POW to a later activation", function()
        card_unit("m", "player1", { 0, 1, 0 }, ARTILLERIST)
        card_unit("e", "player2", { 6, 1, 0 }, RAIDER)
        card_unit("x", "player2", { -12, 1, 0 }, MASHR)
        activate("x")
        local AV = view("player1")
        local plan = { via = "now", kind = "ranged" }
        local before = AV.profile_at("m", "e", plan)
        assert.is_table(before, "PRECONDITION: a ranged profile")
        Spells.mark_spell_played("player1")
        AV = view("player1")
        local after = AV.profile_at("m", "e", plan)
        assert.are.equal(before.dmg.hit, after.dmg.hit, "Spell Strike counted outside its own activation")
    end)

    it("F11 control. in its own activation the spell counts", function()
        card_unit("m", "player1", { 0, 1, 0 }, ARTILLERIST)
        card_unit("e", "player2", { 6, 1, 0 }, RAIDER)
        activate("m")
        local AV = view("player1")
        local plan = { via = "now", kind = "ranged" }
        local before = AV.profile_at("m", "e", plan)
        Spells.mark_spell_played("player1")
        AV = view("player1")
        local after = AV.profile_at("m", "e", plan)
        assert.is_true(after.dmg.hit > before.dmg.hit, "PRECONDITION: Spell Strike +1 POW in its own activation")
    end)
end)

-- =========================================================================
describe("S278 fault 12: a one-shot ward in EXPOSURE", function()
    before_each(fresh)
    after_each(teardown)

    it("F12. Resonant Guard's ward is not applied to the next activations, and to one swing now", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("e")
        local AV = view("player1")
        local x0 = AV.exposure("m")
        assert.is_table(x0, "PRECONDITION: exposed")
        Spells.arm_activation_effect("resonant_guard", { target_id = "m", spell_count = 3 })
        AV = view("player1")
        local x1 = AV.exposure("m")
        assert.is_table(x1)
        assert.are.equal(x0["next"].mean, x1["next"].mean, AV.json(x1))
        assert.is_true(x1.now.mean < x0.now.mean, "PRECONDITION: the ward counts now")
        assert.is_true(x1.now.mean >= x0.now.mean - 3.05, AV.json({ x0.now, x1.now }))
    end)
end)

-- =========================================================================
describe("S278 fault 14: Call to Arms with no item left in the deck", function()
    before_each(fresh)
    after_each(teardown)

    it("F14. no item in the deck: it takes nothing; an item there: it takes one", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        State.players.player1.hand = { "Call to Arms" }
        State.players.player1.deck = { "Healing Light", "Mashr" }
        local AV = view("player1")
        assert.are.equal(0, AV.deck_take("player1", "Call to Arms").n)
        local listed = table.concat(AV.draw_effects("player1", true), " ")
        assert.is_nil(listed:find("Call to Arms", 1, true), listed)
        State.players.player1.deck = { "Healing Light", "Horned Helmet" }
        AV = view("player1")
        assert.are.equal(1, AV.deck_take("player1", "Call to Arms").n)
    end)
end)

-- =========================================================================
describe("S278 fault 15: the end stop's 'this round' figure", function()
    before_each(fresh)
    after_each(teardown)

    it("F15. the figure called 'this round' is the rest-of-round one", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e1", "player2", { 1.4, 1, 0 }, MASHR)
        card_unit("e2", "player2", { -1.4, 1, 0 }, RAIDER)
        State.units.e2.exhausted = true
        State.players.player2.mastery = 39
        activate("m")
        local AV = view("player1")
        local xp = AV.exposure("m")
        assert.is_table(xp and xp.now and xp["next"], "PRECONDITION: both parts")
        assert.is_true(xp["next"].pkill > xp.now.pkill, "PRECONDITION: next round is worse")
        local s = AV.end_stop("player1", "m")
        assert.is_string(s)
        local now_pct = s:match("this round %(together kill (%d+)%%")
        assert.are.equal(tostring(AV.pct_n(xp.now.pkill)), now_pct, s)
        assert.truthy(s:find("next round " .. AV.pct_n(xp["next"].pkill) .. "%", 1, true), s)
    end)
end)

-- =========================================================================
describe("S278 fault 16: the deck end at 40 and strictly ahead", function()
    before_each(fresh)
    after_each(teardown)

    it("F16. at 40 to 0 the seat wins at this End Phase whatever the deck clock", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 6, 1, 0 }, RAIDER)
        State.players.player1.mastery, State.players.player2.mastery = 40, 0
        State.players.player1.deck = {}
        State.players.player2.deck = { "Healing Light", "Healing Light", "Healing Light", "Healing Light" }
        local AV = view("player1")
        assert.are.equal("me", AV.clock("player1").first_short, "PRECONDITION: short first")
        assert.are.equal("you win", AV.deck_end_standing("player1").result)
        assert.is_nil(AV.losing_risk_words("c", { kind = "charge" }))
    end)

    it("F16 control. the enemy at 40 and ahead: you lose", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 6, 1, 0 }, RAIDER)
        State.players.player1.mastery, State.players.player2.mastery = 10, 41
        local AV = view("player1")
        local st = AV.deck_end_standing("player1")
        assert.are.equal("you lose", st.result)
        -- verifier item 4c: lost at THIS End Phase (rules 10), not by the deck clock or the totals
        assert.is_true(st.at_end_phase, AV.json(st))
    end)
end)

-- =========================================================================
describe("S278 fault 18: a printed reach point the attack check takes", function()
    before_each(fresh)
    after_each(teardown)

    it("F18. a point at the reach edge is snapped to a tenth that passes the move and attack checks", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        local ru = Movement.base_radius_of(State.units.a)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        local re = Movement.base_radius_of(State.units.e)
        local edge = 3.04
        State.units.e.position = { edge + ru + re + 1, 1, 0 }
        activate("a")
        local AV = view("player1")
        assert.is_true(AV.attack_ok_from("a", "e", { edge, 1, 0 }, "melee"), "PRECONDITION: the exact point attacks")
        assert.is_false(AV.attack_ok_from("a", "e", { 3.0, 1, 0 }, "melee"), "PRECONDITION: its tenth does not")
        local x, z = AV.snap_reach_point("a", "e", edge, 0, "melee")
        assert.is_true(AV.attack_ok_from("a", "e", { x, 1, z }, "melee"), tostring(x) .. "," .. tostring(z))
        assert.are.equal(x, math.floor(x * 10 + 0.5) / 10, "a tenth: " .. tostring(x))
    end)
end)

-- =========================================================================
describe("S278 fault 22: the husks line names the first move", function()
    before_each(fresh)
    after_each(teardown)

    it("F22. two moves to claim range: the first move's point is printed", function()
        State.husks.h1 = { husk_id = "h1", position = { 10, 1, 0 }, active = true }
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { -20, 1, -20 }, MASHR)
        local AV = view("player1")
        local x = AV.husk_reach("a", "h1")
        assert.is_true(x.could and x.via and x.via.moves == 2, "PRECONDITION: 2 moves: " .. AV.json(x))
        local hr = AV.husk_race()
        local text = tostring(hr and hr.text)
        assert.truthy(text:find("first move to (", 1, true), text .. " // " .. AV.json(x))
    end)
end)

-- =========================================================================
describe("S278 fault 23: Death Throes on a charge option counts the charger at its landing", function()
    before_each(fresh)
    after_each(teardown)

    it("F23. the charger lands within 3 inches of the Boar: it is named", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 8, 1, 0 }, BOAR)
        activate("a")
        Phases._prompt_action()
        local AV = view("player1")
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d and d.type, "PRECONDITION: the action menu")
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.kind == "charge" and o.target == AV.code("b") then
                row = o
            end
        end
        assert.is_table(row, "PRECONDITION: a charge on the Boar")
        assert.truthy(tostring(row.text):find("YOURS " .. AV.code("a"), 1, true), tostring(row.text))
    end)
end)

-- =========================================================================
describe("S278 faults 25-26: Spirit Master in the kill plan", function()
    before_each(fresh)
    after_each(teardown)

    it("F25. an exhausted Spirit out of reach of the target is not said to be able to stand proxy", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("s", "player1", { 3, 1, 0 }, GREED)
        State.units.s.exhausted = true
        card_unit("e", "player2", { -3, 1, 0 }, MASHR)
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        assert.is_nil(kp.text:find("it can still be the Spirit", 1, true), kp.text)
        assert.truthy(kp.text:find("not within its", 1, true), kp.text)
    end)

    it("F26. 'if M2 falls first' drops a later Spirit Master step through M2 too", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("s", "player1", { 3, 1, 0 }, GREED)
        card_unit("e", "player2", { 4.6, 1, 0 }, RAIDER)
        card_unit("x", "player2", { -14, 1, -14 }, MASHR)
        State.initiative = "player2"
        State.active_player = "player2"
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        local sc = AV.code("s")
        local through = kp.text:find("Spirit Master", 1, true) and kp.text:find("through " .. sc, 1, true)
        -- verifier item 2: a missing precondition fails, it never goes pending
        assert.truthy(through, "PRECONDITION: a Spirit Master step through the Spirit: " .. kp.text)
        -- every step of this plan is the Spirit's own or goes through it: if it falls before the FIRST of them,
        -- nothing of the plan is left (a later step's "falls first" keeps the steps already made)
        local first = nil
        for line in kp.text:gmatch("[^\n]+") do
            local who, k = line:match("; if ([^;]-) falls first: kill (%d+)%%")
            if who and who:find(sc, 1, true) and not first then
                first = { k = k, line = line }
            end
        end
        assert.is_table(first, "PRECONDITION: a 'falls first' clause: " .. kp.text)
        assert.are.equal("0", first.k, first.line)
    end)

    it(
        "F26b. the Spirit acts first and a later Spirit Master step goes through it: 'if it falls first' drops both",
        function()
            -- verifier item 2 (fault 26's cover): here the Spirit's own step is step 1 and Griza's Spirit Master step
            -- THROUGH it is step 2, so only the 'or the step goes through it' clause drops step 2 (with it gone the
            -- figure reads 65%: step 2's swing alone)
            card_unit("g", "player1", { -6, 1, 0 }, GRIZA)
            card_unit("s", "player1", { 3, 1, 0 }, GREED)
            card_unit("e", "player2", { 4.6, 1, 0 }, RAIDER, 4)
            card_unit("x", "player2", { -14, 1, -14 }, MASHR)
            State.initiative = "player2"
            State.active_player = "player2"
            local AV = view("player1")
            local kp = AV.kill_plan("e")
            local sc, gc = AV.code("s"), AV.code("g")
            local l1, l2 = nil, nil
            for line in kp.text:gmatch("[^\n]+") do
                l1 = l1 or line:match("^  1%. (.*)$")
                l2 = l2 or line:match("^  2%. (.*)$")
            end
            assert.truthy(l1 and l1:find("^" .. sc .. ": "), "PRECONDITION: step 1 is the Spirit's own: " .. kp.text)
            assert.truthy(
                l2 and l2:find("^" .. gc .. ": ") and l2:find("Spirit Master through " .. sc, 1, true),
                "PRECONDITION: step 2 is Griza's Spirit Master through the Spirit: " .. kp.text
            )
            local k = l1:match("; if " .. sc .. " falls first: kill (%d+)%%")
            assert.truthy(k, "PRECONDITION: step 1's 'falls first' clause: " .. l1)
            assert.are.equal("0", k, l1)
        end
    )
end)

-- =========================================================================
describe("S278 fault 28: a multi-target skill with too few targets in a grant", function()
    before_each(fresh)
    after_each(teardown)

    it("F28. Sweep with one enemy in melee is left out of the grant menu, its reason named", function()
        card_unit("w", "player1", { 0, 1, 0 }, EPHER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR)
        Engagement.update()
        local skills = APSkills.get_grantable_skills("w", 2, {})
        local has = false
        for _, s in ipairs(skills or {}) do
            local n = type(s) == "table" and (s.skill_name or s.name) or s
            has = has or n == "Sweep"
        end
        assert.is_true(has, "PRECONDITION: the engine lists Sweep")
        local AV = view("player1")
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player1",
            context = {
                unit_id = "w",
                card_name = EPHER,
                ap_budget = 2,
                targets = {},
                available_skills = skills,
                charge_targets = {},
            },
        }
        State.pending_decision = d
        AV.cur = { id = 1 }
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            assert.is_false(o.kind == "skill" and o.skill == "Sweep", AV.json(o))
        end
        local g = AV.json(AV.cur.gated or {})
        assert.truthy(g:find("Sweep", 1, true) and g:find("needs 2", 1, true), g)
    end)
end)
