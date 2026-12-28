-- S362: the independent review of the step 13 view batches (S360, S361): its findings H1-H3, M-a..M-e and the LOW
-- rows, each pinned here. Every fixture unit is a REAL CARD_DB row; card text relied on is quoted at each block.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

-- (S362_VIEW: a mutated copy of the view, for the regression-cover check)
local VIEW_FILE = os.getenv("S362_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6, SPD 6, POW 2/1

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, s)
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
    APSkills.reset()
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
    State.deploy_state = nil
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    Engagement.update()
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV._exp_cache = nil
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

local function enemy_list(AV, list)
    AV.standard_deck = function(pk)
        if pk == "player2" then
            return list
        end
        return {}
    end
end

local NARTAK = "Nar'Tak Bluebane" -- Rushdown, Disruptor
local KNIGHT = "Knight of the Takras" -- Stance 2, SPD 5

-- =====================================================================
-- H2: Dilemma of Fate ("An opponent chooses an effect for you to resolve: ... Choose up to two enemies. Deal 4
-- damage to each of them.") is no damage of its caster's: the other seat chooses.
-- =====================================================================
describe("S362 H2: an effect the opponent chooses is no no-roll damage", function()
    before_each(fresh)
    after_each(teardown)

    it("H2. Dilemma of Fate: no kind, no hidden-hand tail, no own damage way", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Thundersteps")
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        State.players.player2.hand = { "Healing Light" }
        State.players.player2.echo = 5
        activate("e")
        local AV = view("player1")
        enemy_list(AV, { "Dilemma of Fate", "Healing Light" })
        assert.is_nil(AV.no_roll_damage_kind("Dilemma of Fate", "player2"))
        assert.is_nil(AV.hidden_channel_tail("player2", "player1"))
        AV.played = { player1 = {}, player2 = { ["Dilemma of Fate"] = 1 } }
        local c = AV.extra_attack_caveat("player2", false)
        assert.is_nil(c and c:find("Dilemma of Fate", 1, true), c)
    end)

    it("H2 control. Twin Flames on the same list keeps the tail", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Thundersteps")
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        State.players.player2.hand = { "Healing Light" }
        State.players.player2.echo = 5
        activate("e")
        local AV = view("player1")
        enemy_list(AV, { "Twin Flames", "Healing Light" })
        assert.is_string(AV.hidden_channel_tail("player2", "player1"))
    end)
end)

-- =====================================================================
-- M1 amounts, each read from its card text.
-- =====================================================================
describe("S362 M1 amounts", function()
    before_each(fresh)
    after_each(teardown)

    it("M1. Decimation's X+2, Swarm's enemy share, Discharge 2-4 and the area spells", function()
        State.players.player2.echo = 10
        local AV = view("player1")
        assert.are.equal(
            " (no-roll damage X, up to its echo 10; X+2 when X is 6 or more)",
            AV.no_roll_damage_kind("Liastrum Decimation", "player2")
        )
        -- "Deal 4 damage to an enemy and 2 damage to an ally": the ally's 2 is its own unit's
        assert.are.equal(" (no-roll damage 4)", AV.no_roll_damage_kind("Ravenous Swarm", "player2"))
        assert.are.equal(" (no-roll damage 2-4)", AV.no_roll_damage_kind("Liastrum Discharge", "player2"))
        assert.are.equal(" (no-roll damage 5)", AV.no_roll_damage_kind("Cataclysmic Blast", "player2"))
        assert.are.equal(" (no-roll damage 3)", AV.no_roll_damage_kind("Death's Call", "player2"))
        assert.are.equal(" (no-roll damage 4)", AV.no_roll_damage_kind("Crackling Trap", "player2"))
        -- "Deal any amount of damage to an ally you own": none
        assert.is_nil(AV.no_roll_damage_kind("Somber Surrender", "player2"))
    end)
end)

-- =====================================================================
-- H3: a channel that moves a unit (Telekinesis) needs an activation of the enemy still able to play a channel; Spell
-- Recall ("Play a basic or elite spell from any discard pile without spending echo") needs no echo; Knockback
-- needs an enemy that can still attack.
-- =====================================================================
describe("S362 H3: the denier's movers need a live way to act", function()
    before_each(fresh)
    after_each(teardown)

    local function board(exh)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("w", "player2", { 0, 1, 3 }, "Momentum Weaver")
        State.units.w.exhausted = exh or nil
        State.players.player2.hand = { "Healing Light" }
        State.players.player2.echo = 5
        local AV = view("player1")
        enemy_list(AV, { "Telekinesis", "Healing Light" })
        return AV
    end

    it("H3. every enemy exhausted: no Telekinesis, no Knockback", function()
        local AV = board(true)
        assert.are.same({}, AV.denier_movers("player1", "m"))
    end)

    it("H3 control. the enemy still to act: Telekinesis (channel) and its Knockback", function()
        local AV = board(false)
        local t = table.concat(AV.denier_movers("player1", "m"), "; ")
        assert.truthy(t:find("Telekinesis (their list", 1, true), t)
        assert.truthy(t:find("Knockback", 1, true), t)
    end)

    it("H3. the active enemy has played its channel, none other to act: no channel mover", function()
        board(false)
        activate("w")
        State.current_activation.channel_played = true
        local AV = view("player1")
        enemy_list(AV, { "Telekinesis", "Healing Light" })
        local t = table.concat(AV.denier_movers("player1", "m"), "; ")
        assert.is_nil(t:find("Telekinesis", 1, true), t)
    end)

    it("H3. Spell Recall casts the seat's discarded Telekinesis at enemy echo 0", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("s", "player2", { 8, 1, 8 }, MASHR, nil, { { name = "Spell Recall", level = 1 } })
        State.players.player1.discard = { "Telekinesis" }
        State.players.player2.echo = 0
        local AV = view("player1")
        enemy_list(AV, { "Healing Light" })
        local t = table.concat(AV.denier_movers("player1", "m"), "; ")
        assert.truthy(t:find("Telekinesis (your discard, via their Spell Recall", 1, true), t)
        State.units.s.exhausted = true
        assert.are.same({}, AV.denier_movers("player1", "m"))
    end)
end)

-- =====================================================================
-- M-a: Stance ("Whenever this unit activates, choose one for it to get until the end of the activation: +2 ACC.
-- +2 SPD.") is the unit's own coming activation's, never its SPD now.
-- =====================================================================
describe("S362 M-a: Stance only at the unit's own activation", function()
    before_each(fresh)
    after_each(teardown)

    it("M-a. a Knight not active: SPD now 5, its coming activation's moves at 7", function()
        card_unit("a", "player1", { 10, 1, 10 }, MASHR)
        card_unit("k", "player1", { 0, 1, 0 }, KNIGHT)
        activate("a")
        local AV = view("player1")
        assert.are.equal(5, AV.spd_of("k"))
        local n, spd = AV.moves_left("k")
        assert.are.equal(2, n)
        assert.are.equal(7, spd)
        State.units.k.exhausted = true
        assert.are.equal(5, select(2, AV.moves_left("k")))
    end)
end)

-- =====================================================================
-- M-e and M23: Chimer Improvement's "Resistance 2" on a target that has Resistance 1 adds 1 (same-name abilities do
-- not stack, the highest applies); on one with Resistance 2 nothing.
-- =====================================================================
describe("S362 M-e: Chimer Improvement on a target with Resistance", function()
    before_each(fresh)
    after_each(teardown)

    local function board(res)
        card_unit("m", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR, 3, res and { { name = "Resistance", level = res } } or nil)
        activate("m")
        local AV = view("player1")
        AV.played = { player1 = {}, player2 = { ["Chimer Improvement"] = 1 } }
        State.players.player2.echo = 5
        return AV
    end

    it("M-e. Resistance 1: one less per hit, in the kill plan and on the row", function()
        local AV = board(1)
        assert.are.equal(1, AV.live_level("e", "Resistance"), "PRECONDITION: Resistance 1")
        assert.are.equal(1, AV.chimer_extra("e"))
        local kp = AV.kill_plan("e")
        assert.truthy(kp.text:find("each hit of that activation 1 less", 1, true), kp.text)
        local r = AV.shot_rows("player1", { "e", "m" })
        local note = table.concat(r[1].notes or {}, " | ")
        assert.truthy(note:find("COULD be blanked", 1, true), note)
        -- the figure itself is the 1-less one: forcing 2 less blanks more
        local function blanked(text)
            return tonumber(text:match("activation %d less; cast in step [^:]+: cumulative kill (%d+)%%"))
        end
        local k1 = blanked(kp.text)
        AV.chimer_extra = function()
            return 2
        end
        AV._rc = {}
        local k2 = blanked(AV.kill_plan("e").text)
        assert.is_number(k1, kp.text)
        assert.is_true(k1 > k2, tostring(k1) .. " vs " .. tostring(k2))
    end)

    it("M-e. Resistance 2 already: no blank anywhere", function()
        local AV = board(2)
        assert.are.equal(0, AV.chimer_extra("e"))
        local kp = AV.kill_plan("e")
        assert.is_nil(kp.text:find("COULD be blanked", 1, true), kp.text)
        local r = AV.shot_rows("player1", { "e", "m" })
        assert.is_nil(r[1].notes)
    end)
end)

-- =====================================================================
-- LOW rows.
-- =====================================================================
describe("S362 LOW rows", function()
    before_each(fresh)
    after_each(teardown)

    it("Relocate with nothing at stake (kill under the exposure threshold): no line", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Thundersteps")
        card_unit("e", "player2", { 0, 1, 12 }, MASHR, nil, { { name = "Relocate", level = 2 } })
        local AV = view("player1")
        assert.is_nil(AV.relocate_words("m", nil, {}))
        -- a 2-hp Seeker: the 2 damage alone defeats it
        assert.is_table(AV.relocate_words("m", 2, {}))
    end)

    it("M8. at the Refresh the fresh deploy is this round's; no row when the claim does not reach 40", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        State.players.player2.standard_list = { MASHR }
        card_unit("m", "player1", { 10, 1, 10 }, MASHR)
        card_unit("e", "player2", { 12, 1, -12 }, MASHR)
        local AV = view("player1")
        State.current_phase = "refresh"
        local w = AV.fresh_deploy_reach("player2", -5, -5, 0.4)
        assert.truthy(w:find("claimable this round by a fresh deploy", 1, true), w)
        assert.truthy(w:find("its hand, echo and reinforcement deploys not checked", 1, true), w)
        State.husks = { husk_1 = { position = { -5, 1, -5 }, active = true } }
        State.current_phase = "end_phase"
        State.players.player2.mastery = 10
        local v = AV.view(nil, true)
        for _, h in ipairs(v.husks or {}) do
            assert.is_nil(h.fresh_deploy, AV.json(h))
        end
    end)

    it("M7. the lone denier's claim by a unit that already has an open claim adds nothing: no alarm", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("f", "player2", { 0, 1, 1.8 }, MASHR)
        State.players.player1.mastery = 22
        State.players.player2.mastery = 20
        State.players.player2.hand = { "Healing Light" }
        State.players.player2.echo = 5
        local AV = view("player1")
        enemy_list(AV, { "Telekinesis", "Telekinesis" })
        local hv = {
            {
                id = "husk_6",
                mine = {},
                deny_mine = {},
                theirs = { AV.code("f") },
                deny_theirs = { AV.code("m") .. ' (within 1" of it now)' },
            },
            { id = "husk_7", mine = {}, deny_mine = {}, theirs = { AV.code("f") }, deny_theirs = {} },
        }
        local rc = AV.race("player1", { "m", "f" }, hv)
        assert.is_nil(rc.me.claim_one_denier, AV.json(rc.me))
    end)

    it("attack_again_words puts the reach cache back", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("t", "player2", { 0, 1, 30 }, MASHR)
        activate("a")
        local AV = view("player1")
        local mark = { marker = true }
        AV._rc = mark
        AV.attack_again_words("a", "t", "player1")
        assert.are.equal(mark, AV._rc)
    end)

    it("M2. lane open: an exhausted blocker, or an active one with no AP, moves no more", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Thundersteps", 4)
        card_unit("e4", "player2", { 0, 1, 11 }, MASHR)
        card_unit("b1", "player2", { 0, 1, 2.0 }, MASHR)
        local AV = view("player1")
        assert.is_table(AV.lane_open_words("m", 4, {}), "PRECONDITION: the refreshed blocker opens the lane")
        State.units.b1.exhausted = true
        AV = view("player1")
        assert.is_nil(AV.lane_open_words("m", 4, {}))
        State.units.b1.exhausted = nil
        activate("b1")
        State.current_activation.ap_remaining = 0
        AV = view("player1")
        assert.is_nil(AV.lane_open_words("m", 4, {}))
    end)

    it("M3. a push whose Hazardous damage alone defeats: together kill 100%", function()
        Terrain.register_terrain({
            guid = "fg",
            card_name = "Noxious Fleshgardens",
            position = { 0, 0, -3.5 },
            radius = 1.0,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        card_unit("m", "player1", { 0, 1, 0 }, "Thundersteps", 3)
        card_unit("w", "player2", { 0, 1, 4 }, "Momentum Weaver")
        local AV = view("player1")
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: an exposure")
        assert.truthy(tostring(x.forced):find("hp 3 -> 0", 1, true), tostring(x.forced))
        assert.truthy(tostring(x.forced):find("together kill 100% this round", 1, true), tostring(x.forced))
    end)

    it("M5. a swap that moves an enemy already able to attack the Seeker: no new-attacker stop", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Thundersteps", 4)
        card_unit("o", "player1", { 0, 1, 2.5 }, MASHR)
        card_unit("e", "player2", { 0, 1, 5 }, MASHR)
        local AV = view("player1")
        assert.is_table(AV.attack_plan("e", "m"), "PRECONDITION: E1 can attack the Seeker now")
        local res = AV.query({ op = "check_spell_move", swap = { AV.code("o"), AV.code("e") } })
        for _, st in ipairs(res.stops or {}) do
            assert.is_nil(tostring(st.text):find("after the move " .. AV.code("e") .. " can attack", 1, true), st.text)
        end
    end)

    it("M26. each staged entry's own budget starts at the share (16), however many are staged", function()
        State.round = 1
        State.current_phase = "deploy"
        State.units = {}
        State.deployment_zone = { player1 = 1, player2 = 3 }
        local st = {}
        for _ = 1, 6 do
            st[#st + 1] = { card_name = MASHR }
        end
        State.deploy_state = { staged = { player1 = st } }
        local AV = view("player1")
        local starts, seen = {}, {}
        local real = AV.deploy_closes_in
        AV.deploy_closes_in = function(pk, card, p, r, with_self, budget)
            if type(budget) == "table" and not seen[budget] then
                seen[budget] = true
                starts[#starts + 1] = budget.left
            end
            return real(pk, card, p, r, with_self, budget)
        end
        AV.options({ pk = "player1", kind = "decision", decision = { type = "deploy_place", player_key = "player1" } })
        assert.is_true(#starts >= 2, AV.json(starts))
        for _, v in ipairs(starts) do
            assert.are.equal(AV.SELF_PROBE_SHARE, v)
        end
    end)

    it("M58. the echo after the cast exactly pays the cheapest Spirit: no note (one less: the note)", function()
        local spirit, cost = nil, nil
        for name, c in pairs(CARD_DB) do
            local uc = tonumber(c.echo_cost) or 0
            if c.card_type == "unit" and EffectRegistry.card_has_subtype(c, "Spirit") and uc > 0 then
                if not cost or uc < cost or (uc == cost and name < spirit) then
                    spirit, cost = name, uc
                end
            end
        end
        State.players.player1.hand = { "Deadly Bargain", spirit }
        local price = Spells.get_echo_cost("player1", "Deadly Bargain")
        State.players.player1.echo = price + cost
        local AV = view("player1")
        assert.is_nil(AV.bargain_no_spirit_note("player1"))
        State.players.player1.echo = price + cost - 1
        assert.is_string(AV.bargain_no_spirit_note("player1"))
    end)
end)

-- =====================================================================
-- M-c: Rushdown's odds line charges from the menu's any-landing search (AB.charge_landing), a flank landing included,
-- as the charge door allows it.
-- =====================================================================
describe("S362 M-c: Rushdown's odds from a flank landing", function()
    before_each(fresh)
    after_each(teardown)

    it("M-c. an own unit on the straight-in landing: the flank charge is modelled", function()
        card_unit("n", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("e", "player2", { 0, 1, 6.5 }, MASHR)
        card_unit("b", "player1", { 0.2, 1, 5 }, MASHR)
        activate("n")
        local AV = view("player1")
        assert.is_nil(Movement.charge_door_landing("n", "e"), "PRECONDITION: no straight-in landing")
        assert.is_table(AV.charge_landing("n", "e", true), "PRECONDITION: a flank landing")
        local s = AV.rushdown_odds_line("n", "e")
        assert.truthy(s:find("with Rushdown (2 AP): a charge, then one melee attack", 1, true), s)
    end)
end)
