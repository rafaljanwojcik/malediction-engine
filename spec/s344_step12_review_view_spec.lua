-- S344: step 12 fix round (REVIEW12, the LUA group: L1-L9, and the test gaps its mutations found in S341's fixes).
-- Every fixture unit is a REAL CARD_DB row. Card text relied on is quoted at each block.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

-- (S344_VIEW: a mutated copy of the view, for the regression-cover check)
local VIEW_FILE = os.getenv("S344_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6, SPD 6, POW 2/1
local RAIDER = "Boneclaw Raider" -- Dash, Nimble; hp 12, SPD 6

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

-- =====================================================================
-- L1 (R14): Chimer Improvement (swift): "During this activation, an ally gains Resistance 2." One cast blanks ONE
-- activation (one plan step), never every step of the plan.
-- =====================================================================
describe("S344 L1: Chimer Improvement blanks one activation of the kill plan", function()
    before_each(fresh)
    after_each(teardown)

    local function two_step(echo)
        card_unit("m1", "player1", { -0.8, 1, 0 }, MASHR)
        card_unit("m2", "player1", { 0.8, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.4 }, MASHR, 4)
        activate("m1")
        local AV = view("player1")
        AV.played = { player1 = {}, player2 = { ["Chimer Improvement"] = 1 } }
        State.players.player2.echo = echo
        local kp = AV.kill_plan("e")
        assert.is_table(kp)
        return kp.text, AV
    end

    it("L1. two steps, one cast: the blanked figure keeps the other step's own kill", function()
        local s = two_step(5)
        local step1 = tonumber(s:match("\n  1%. [^\n]-cumulative kill (%d+)%%"))
        assert.is_number(step1, s)
        assert.is_true(step1 >= 20, "PRECONDITION: one step alone kills often: " .. s)
        local blank = tonumber(s:match("cast in step (%d)'s activation %(the step its blank hurts most; one cast%): "))
        assert.is_number(blank, s)
        local kb = tonumber(s:match("COULD be blanked:[^\n]-cumulative kill (%d+)%%"))
        assert.is_number(kb, s)
        -- the other step stands unblanked: the figure stays near (at least) one step's own chance
        assert.is_true(kb >= step1 - 5, "blanked " .. tostring(kb) .. " vs one step " .. step1 .. ": " .. s)
    end)

    it("L1. the cast goes on the step whose blank hurts the plan most (the stronger attacker's)", function()
        card_unit("m1", "player1", { -0.8, 1, 0 }, MASHR)
        card_unit("m2", "player1", { 0.8, 1, 0 }, "Cabra Mauler")
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR, 6)
        activate("m1") -- the weaker attacker is step 1 (the active unit goes first)
        local AV = view("player1")
        AV.played = { player1 = {}, player2 = { ["Chimer Improvement"] = 1 } }
        State.players.player2.echo = 5
        local s = AV.kill_plan("e").text
        local step = s:match("\n  (%d)%. " .. AV.code("m2"))
        assert.are.equal("2", step, s)
        assert.truthy(s:find("cast in step " .. step .. "'s activation (the step its blank hurts most", 1, true), s)
    end)

    it("L1. echo for two casts (copies unknown: the echo bounds it): both steps blanked", function()
        local s = two_step(6)
        assert.truthy(s:find("cast in step 1 and 2's activation (2 casts, one per activation", 1, true), s)
        local kb = tonumber(s:match("COULD be blanked:[^\n]-cumulative kill (%d+)%%"))
        assert.is_true(kb <= 5, s)
    end)

    it("L1. a printed list with one copy left: one cast, whatever the echo", function()
        card_unit("m1", "player1", { -0.8, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.listed_copies = function(pk, card)
            return (pk == "player2" and card == "Chimer Improvement") and 2 or nil
        end
        AV.played = { player1 = {}, player2 = { ["Chimer Improvement"] = 1 } }
        State.players.player2.echo = 9
        State.players.player2.discard = { "Chimer Improvement" }
        local cb = AV.chimer_blank("player2")
        assert.are.equal(1, cb.casts)
        State.players.player2.discard = {}
        assert.are.equal(2, AV.chimer_blank("player2").casts)
        AV.listed_copies = function()
            return nil
        end
        assert.are.equal(3, AV.chimer_blank("player2").casts)
    end)
end)

-- =====================================================================
-- L3 (R8's cost): the husk clause at a probed point is read only where a reply shows it (a raised exposure stop).
-- =====================================================================
describe("S344 L3: a probed point's husk clause waits for the stop that shows it", function()
    before_each(fresh)
    after_each(teardown)

    local function board(enemy_mastery)
        card_unit("m", "player1", { 0, 1, -8 }, MASHR, 2)
        card_unit("e", "player2", { 0, 1, 6.6 }, MASHR)
        State.units.m.attachments = { { name = "Ring of Time" } }
        State.players.player2.mastery = enemy_mastery
        local AV = view("player1")
        AV.losing_risk_words = function()
            return AV.LEVEL_RISK_WORDS
        end
        return AV
    end

    it("L3. a bare probed reading runs no husk search; the raised stop does, once", function()
        local AV = board(0)
        local calls = 0
        local hl0 = AV.husk_left
        AV.husk_left = function(...)
            calls = calls + 1
            return hl0(...)
        end
        local x = AV.exposure("m", 0, 5)
        assert.is_table(x)
        assert.are.equal(0, calls)
        assert.is_nil(x.husk)
        assert.is_nil(x.text:find("husk it leaves", 1, true), x.text)
        local st = AV.exposure_stop("m", { 0, 1.1, 5 }, 0, { kind = "move", attack = true })
        assert.is_table(st, "a stop")
        assert.are.equal(1, calls)
        assert.truthy(st.text:find("and the husk it leaves", 1, true), st.text)
        -- the cached reading now carries it; no second search
        local st2 = AV.exposure_stop("m", { 0, 1.1, 5 }, 0, { kind = "move", attack = true })
        assert.truthy(st2.text:find("and the husk it leaves", 1, true), st2.text)
        assert.are.equal(1, calls)
        assert.are.same({ 0, 1, -8 }, State.units.m.position)
    end)

    it("L3 control. where it stands the clause is read at once (as before)", function()
        local AV = board(0)
        State.units.m.position = { 0, 1, 5 }
        AV._exp_cache = nil
        local x = AV.exposure("m")
        assert.is_table(x)
        assert.is_table(x.husk, x.text)
        assert.truthy(x.text:find("and the husk it leaves", 1, true), x.text)
    end)
end)

-- =====================================================================
-- L2 / L6 (R6): an engagement deny and the claimer's escape. Rules 6.5 (a shift: 2 AP, "Does NOT provoke
-- retaliation"), 6.6 (leaving an engagement by a move draws a free hit); a unit within 1" of the husk stops every claim
-- there (Endgame.can_claim_relic).
-- =====================================================================
describe("S344 L2/L6: the escape tail and the denier still to act; a walk out over two moves", function()
    before_each(fresh)
    after_each(teardown)

    -- the S341 R6 board: c (the claimer) next to the husk, m (the denier) engaged with it on the far side
    local function board(denier_exhausted)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("c", "player2", { 0, 1, 0 }, MASHR)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("far", "player1", { 0, 1, 20 }, MASHR)
        local hr = Endgame.husk_radius(State.husks.husk_1)
        local rc = Movement.base_radius_of(State.units.c)
        local rm = Movement.base_radius_of(State.units.m)
        local x1 = hr + rc + 0.5
        State.units.c.position = { Movement.to_tts(x1), 1.1, 0 }
        State.units.m.position = { Movement.to_tts(x1 + rc + rm + 0.3), 1.1, 0 }
        State.units.m.exhausted = denier_exhausted or nil
        State.units.far.exhausted = true
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("m", "c"), "PRECONDITION: engaged")
        return view("player1")
    end

    it("L2. a denier still to act that can walk to the husk: both said, not 'held only if'", function()
        local AV = board(false)
        local dn = AV.husk_deny("husk_1", { "c" })
        assert.are.equal(1, #dn, AV.json(dn))
        assert.is_nil(dn[1]:find("held only if", 1, true), dn[1])
        assert.truthy(
            dn[1]:find(
                "; "
                    .. AV.code("c")
                    .. " may shift out (2 AP, no free hit), but "
                    .. AV.code("m")
                    .. ' can still end within 1" of it after 1 move (that stops every claim there)',
                1,
                true
            ),
            dn[1]
        )
    end)

    -- (step 12 fix round 3, VERIFY12 L2: the shift-only branch had no cover) a denier whose walk cannot get it there
    -- (its route search stubbed to "no path", the one input of walk_in only) but a straight shift can (rules 6.5;
    -- Movement.validate_shift judges the real landing)
    it("L2. a denier still to act that can only SHIFT to the husk: both said, the shift named", function()
        local AV = board(false)
        local real = AV.reach_spot
        stub(AV, "reach_spot", function(uid, ...)
            if uid == "m" then
                return { left = 99, moves = 0 }
            end
            return real(uid, ...)
        end)
        assert.is_table(
            AV.shift_into_claim("m", State.husks.husk_1, Endgame.husk_radius(State.husks.husk_1)),
            "PRECONDITION: a shift lands in claim range"
        )
        local dn = AV.husk_deny("husk_1", { "c" })
        assert.are.equal(1, #dn, AV.json(dn))
        assert.is_nil(dn[1]:find("held only if", 1, true), dn[1])
        assert.truthy(
            dn[1]:find(
                "; "
                    .. AV.code("c")
                    .. " may shift out (2 AP, no free hit), but "
                    .. AV.code("m")
                    .. ' can still end within 1" of it after a shift (that stops every claim there)',
                1,
                true
            ),
            dn[1]
        )
    end)

    it("L2 control. the denier exhausted: 'held only if'", function()
        local AV = board(true)
        local dn = AV.husk_deny("husk_1", { "c" })
        assert.truthy(dn[1]:find("; held only if " .. AV.code("c") .. " does not shift out", 1, true), dn[1])
    end)

    -- the claimer 9" from the husk: every ring point round it is past one move (SPD 6) and within two
    local function far_board()
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("c", "player2", { 0, 1, 0 }, MASHR)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local hr = Endgame.husk_radius(State.husks.husk_1)
        local rc = Movement.base_radius_of(State.units.c)
        local rm = Movement.base_radius_of(State.units.m)
        local x1 = hr + rc + 8.5
        State.units.c.position = { Movement.to_tts(x1), 1.1, 0 }
        State.units.m.position = { Movement.to_tts(x1 + rc + rm + 0.3), 1.1, 0 }
        State.units.m.exhausted = true
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("m", "c"), "PRECONDITION: engaged")
        return view("player1")
    end

    it("L6. a claimer two moves from the husk: its walk out is named", function()
        local AV = far_board()
        assert.are.equal(2, AV.moves_left("c"), "PRECONDITION: two moves")
        local h = State.husks.husk_1
        local s = AV.claimer_escape("c", "m", h, Endgame.husk_radius(h))
        assert.is_string(s)
        assert.truthy(s:find(AV.code("c") .. " does not walk out (free hit from " .. AV.code("m"), 1, true), s)
        assert.are.same(
            { Movement.to_tts(Endgame.husk_radius(h) + Movement.base_radius_of(State.units.c) + 8.5), 1.1, 0 },
            State.units.c.position
        )
    end)

    it("L6 control. one move left: no walk out that far", function()
        far_board()
        activate("c")
        State.current_activation.ap_remaining = 1
        local AV = view("player1")
        assert.are.equal(1, AV.moves_left("c"), "PRECONDITION: one move")
        local h = State.husks.husk_1
        assert.is_nil(AV.claimer_escape("c", "m", h, Endgame.husk_radius(h)))
    end)
end)

-- =====================================================================
-- L5 (R5): Graft's ally rows. Nimble (skill_taxonomy): "can move without provoking retaliation"; a ranged attack
-- still provokes (engagement.lua get_retaliators). `draws_lethal` reads as on the shot rows: every free hit's hit
-- damage together reaches the ally's health.
-- =====================================================================
describe("S344 L5: Graft's ally row: a Nimble ally's move draws nothing; draws_lethal by hit damage", function()
    before_each(fresh)
    after_each(teardown)

    local function row(card, hp)
        card_unit("j", "player1", { 0, 1, 0 }, "Chimer Fleshgrafter")
        card_unit("a", "player1", { 2, 1, 0 }, card, hp)
        card_unit("e", "player2", { 2, 1, 1.9 }, MASHR)
        activate("j")
        local AV = view("player1")
        assert.is_true(Engagement.is_engaged_with("a", "e"), "PRECONDITION: engaged")
        AV.bot_answers = function()
            return { { label = AV.code("a"), value = { target_id = "a" } } }
        end
        local d = {
            type = "action_select_spell_target",
            player_key = "player1",
            context = {
                card_name = "Graft",
                prompt = 'Graft — which ally within 3" performs the action?',
                valid_targets = { "a" },
            },
        }
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.target == AV.code("a") then
                return o, AV
            end
        end
        error("no row")
    end

    it("L5. a Nimble ally (Boneclaw Raider): 'a ranged attack (a move away draws none)'", function()
        local o = row(RAIDER, 1)
        assert.truthy(
            tostring(o.text):find("DRAWS if its action is a ranged attack (a move away draws none): ", 1, true),
            tostring(o.text)
        )
        assert.is_true(o.draws_lethal)
    end)

    it("L5. a hit short of its health (only a crit kills): no draws_lethal, the kill figure still said", function()
        local o, AV = row(MASHR, 3)
        local fh = AV.free_hit_fact("a", "ranged_attack")
        assert.is_true(fh.kill > 0, "PRECONDITION: a crit can defeat it")
        assert.is_true(fh.hit_sum < 3, "PRECONDITION: a hit does not: " .. tostring(fh.hit_sum))
        assert.truthy(tostring(o.text):find("a ranged attack or a move away: ", 1, true), tostring(o.text))
        assert.is_nil(o.draws_lethal)
    end)
end)

-- =====================================================================
-- L7 (R3): Dash ("During this unit's activation, it may perform a free move.") then a charge: the free move out of an
-- engagement draws free hits first (rules 6.6), as the move and charge plans carry them. Rogarth, the Breaker: Dash,
-- no Nimble.
-- =====================================================================
describe("S344 L7: the Dash-then-charge plan carries the free move's free hits", function()
    before_each(fresh)
    after_each(teardown)

    local function board(engaged)
        card_unit("r", "player2", { 0, 1, -8 }, "Rogarth, the Breaker")
        card_unit("m", "player1", { 0, 1, 15 }, MASHR)
        if engaged then
            card_unit("g", "player1", { 0, 1, -9.9 }, MASHR)
        end
        local AV = view("player1")
        if engaged then
            assert.is_true(Engagement.is_engaged_with("r", "g"), "PRECONDITION: engaged")
        end
        return AV
    end

    it("L7. engaged: the plan is the free move then a charge, with the free hit named", function()
        local AV = board(true)
        local p = AV.attack_plan("r", "m")
        assert.is_table(p, "no plan")
        assert.are.equal("charge", p.via)
        assert.is_table(p.dash, "PRECONDITION: the Dash-then-charge plan")
        assert.are.same({ AV.code("g") }, p.free_hits)
    end)

    it("L7. the free-move probe leaves the board's engagement as it stands", function()
        local AV = board(true)
        assert.is_table(AV.dash_charge("r", "m"), "PRECONDITION: a Dash-then-charge")
        assert.is_true(Engagement.is_engaged_with("r", "g"))
    end)

    it("L7 control. not engaged: no free hits", function()
        local AV = board(false)
        local p = AV.attack_plan("r", "m")
        assert.is_table(p and p.dash, "PRECONDITION: the Dash-then-charge plan")
        assert.is_nil(p.free_hits)
    end)
end)

-- =====================================================================
-- L9 (R9): Expropriate ("... that spell's caster may play it without spending echo") in the mod's journal: the
-- other seat reads the replay with the card named, as on the console (AB.opp_answer_text).
-- =====================================================================
describe("S344 L9: the mod journal names Expropriate's replay", function()
    before_each(fresh)
    after_each(teardown)

    local function journal_line(choice)
        local AV = view("player1")
        AV.journal_reset()
        local d = {
            type = "ability_choice",
            player_key = "player2",
            context = {
                source = "Expropriate",
                card_name = "Expropriate",
                options = {
                    { key = "replay", label = "Play Twin Flames (no echo)" },
                    { key = "decline", label = "Decline" },
                },
                data = { spell = "Twin Flames", owner = "player1", caster = "player1" },
            },
        }
        AV.journal_walk_before(d)
        AV.on_decision(d, choice)
        State.pending_decision = nil
        AV.journal_walk_after(d, choice)
        AV.journal_walk_settle("player2")
        return table.concat(AV.journal_events("player1"), " | ")
    end

    it("L9. replay: the card named, played free", function()
        local ev = journal_line("replay")
        assert.truthy(
            ev:find("Expropriate: plays Twin Flames (the cancelled spell) itself, without spending echo", 1, true),
            ev
        )
        assert.is_nil(ev:find(": replay", 1, true), ev)
    end)

    it("L9. decline: said with the card", function()
        local ev = journal_line("decline")
        assert.truthy(ev:find("Expropriate: does not play Twin Flames", 1, true), ev)
    end)
end)

-- =====================================================================
-- The owner (step 12 fix round): kill figures that leave out the enemy's unseen pump cards or Graft's extra attacks
-- carry a plain "not counted: ..." tail (no figure). Graft (SKILL_DB): "... another ally you own within 3 inches
-- performs an action of up to 1AP ...".
-- =====================================================================
describe("S344 owner: 'not counted' tails for unseen pumps and Graft's extra attack", function()
    before_each(fresh)
    after_each(teardown)

    local GRAFTER = "Chimer Fleshgrafter" -- Graft

    local function ids()
        local out = {}
        for id in pairs(State.units) do
            out[#out + 1] = id
        end
        table.sort(out)
        return out
    end

    it("owner. WIN BY DEFEATS names a listed target's Graft attack as not counted", function()
        card_unit("g", "player1", { 0, 1, -4.2 }, GRAFTER)
        card_unit("m", "player1", { 0, 1, -1.6 }, MASHR)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR, 1)
        State.players.player1.discard = { MASHR }
        State.players.player1.mastery = 40 - Combat.defeat_mastery(MASHR)
        local AV = view("player1")
        assert.is_true(#AV.graft_attacks("player1", "e") > 0, "PRECONDITION: a Graft attack on e")
        local w = AV.win_defeats("player1", ids())
        assert.is_table(w)
        assert.truthy(
            w.text:find(
                "not counted: Graft's extra attack (on "
                    .. AV.code("e")
                    .. " by "
                    .. AV.code("m")
                    .. ' (within 3" of '
                    .. AV.code("g")
                    .. "))",
                1,
                true
            ),
            w.text
        )
    end)

    it("owner control. no unit card to banish: no such tail", function()
        card_unit("g", "player1", { 0, 1, -4.2 }, GRAFTER)
        card_unit("m", "player1", { 0, 1, -1.6 }, MASHR)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR, 1)
        State.players.player1.mastery = 40 - Combat.defeat_mastery(MASHR)
        local AV = view("player1")
        local w = AV.win_defeats("player1", ids())
        assert.is_table(w)
        assert.is_nil(w.text:find("not counted: Graft", 1, true), w.text)
    end)

    it("owner. a carrier's EXPOSURE: 'not counted:' names the list's unseen pumps", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        State.units.m.attachments = { { name = "Ring of Time" } }
        local AV = view("player1")
        AV.standard_deck = function(pk)
            if pk == "player2" then
                return { "Ritual of the Bloodfruit", "Warana", "Healing Light" }
            end
            return {}
        end
        local x = AV.exposure("m")
        assert.truthy(
            x.text:find("; not counted: its standard list's, not seen played yet: Ritual of the Bloodfruit", 1, true),
            x.text
        )
    end)
end)

-- =====================================================================
-- L4: S341 fixes the review's wrong-value mutations left green (REVIEW12 L4), each pinned with inputs that reach only
-- its own gate.
-- =====================================================================
describe("S344 L4 (R10, R22, R24): the walk's own terms", function()
    before_each(fresh)
    after_each(teardown)

    local function short_stop(res)
        for _, s in ipairs(res.stops or {}) do
            local t = type(s) == "table" and tostring(s.text) or tostring(s)
            if t:find("moves only", 1, true) then
                return t
            end
        end
        return nil
    end

    -- Liastrum Stride's granted move (no AP): a short one is no "moves only N for 1 AP" stop
    it("R10. a granted 'move toward' 0.3 inch: no AP spent, no short-move stop", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, 14 }, MASHR)
        State.pending_decision = {
            id = 48,
            type = "action_granted_move",
            player_key = "player1",
            context = { unit_id = "m", max_inches = 6, no_retaliation = true },
        }
        local AV = view("player1")
        local res = AV.query({ op = "toward", unit = AV.code("m"), target = { 0, -0.3 } })
        assert.is_number(res.x, AV.json(res))
        assert.is_nil(short_stop(res), AV.json(res))
    end)

    it("R10 control. the same 0.3 inch as a paid move: the short-move stop", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, 14 }, MASHR)
        activate("m")
        local AV = view("player1")
        local res = AV.query({ op = "toward", unit = AV.code("m"), target = { 0, -0.3 } })
        assert.is_number(res.x, AV.json(res))
        assert.is_string(short_stop(res), AV.json(res))
    end)

    it("R22. the walk's start is put back after the later leg's check", function()
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("m", "player1", { 0, 1, -7 }, MASHR)
        card_unit("e", "player2", { 14, 1, 14 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV._walk_from = nil
        local res = AV.query({ op = "check_move", unit = AV.code("m"), target = { 0, 6 }, from = { 0, 1 } })
        assert.is_table(res)
        assert.is_nil(AV._walk_from)
    end)

    it("R24. the first leg is kept even when its own landing is farther by path (never no leg)", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 20 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.toward = function()
            return { x = 0, z = 5, moved = 5, left = 5, path_left = 10, straight = 10 }
        end
        AV.route = function(uid)
            local p = State.units[uid].position
            if math.abs(p[3]) > 0.01 then
                return { len = 20.5, pts = { { p[1], p[3] }, { 0, 10 } } }
            end
            return { len = 10, pts = { { 0, 0 }, { 0, 5 }, { 0, 10 } } }
        end
        AV.route_legs = function()
            return { { x = 3, z = 8, moved = 4.2, left = 0.8 } }
        end
        local res = AV.toward_all("m", 0, 10, 0)
        assert.are.equal(1, #res.legs, AV.json(res))
        assert.are.equal(0, res.legs[1].x)
        assert.are.equal(1, res.dead_end, AV.json(res))
    end)
end)

describe("S344 L4 (R13): the unseen list's gates", function()
    before_each(fresh)
    after_each(teardown)

    local function list_board(card)
        card_unit("m", "player1", { 0, 1, 0 }, card)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        local AV = view("player1")
        AV.standard_deck = function(pk)
            if pk == "player2" then
                return { "Ritual of the Bloodfruit", "Ritual of the Bloodfruit", "Warana", "Healing Light" }
            end
            return {}
        end
        return AV
    end

    it("R13. a plain unit's EXPOSURE (no carrier, no Seeker): no unseen list", function()
        local AV = list_board(MASHR)
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: an exposure")
        assert.is_nil(x.text:find("not seen played yet", 1, true), x.text)
    end)

    it("R13. the Seeker's EXPOSURE (no relic): the unseen list", function()
        local AV = list_board("Thundersteps")
        assert.are.equal("seeker", CARD_DB.Thundersteps.card_type, "PRECONDITION: a Seeker")
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: an exposure")
        assert.truthy(x.text:find("not seen played yet: Ritual of the Bloodfruit", 1, true), x.text)
    end)

    it("R13. a pump seen played and still listed is named once", function()
        local AV = list_board(MASHR)
        AV.played = { player1 = {}, player2 = { Warana = 1 } }
        local c = AV.extra_attack_caveat("player2", true)
        assert.is_string(c)
        local n = select(2, c:gsub("Warana", ""))
        assert.are.equal(1, n, c)
        -- (the owner: a plain "not counted:" tail)
        assert.truthy(c:find("^not counted: the enemy's Warana"), c)
    end)

    -- R13 hidden (step 12, test_two_seats' scrub_public_list relies on it): the unseen list reads the printed list and
    -- public facts only, so it is the same whichever of the enemy's cards sit in its hand or its deck
    it("R13 hidden. the unseen list is the same with the pumps in the enemy's hand or in its deck", function()
        local AV = list_board("Thundersteps")
        local pl = State.players.player2
        -- (the hand's and the deck's sizes are public and the same in both: only which cards sit where differs)
        pl.hand = { "Healing Light", "Healing Light", "Healing Light" }
        pl.deck = { "Ritual of the Bloodfruit", "Ritual of the Bloodfruit", "Warana", "Healing Light" }
        local in_deck = AV.extra_attack_caveat("player2", true)
        local x_deck = AV.exposure("m")
        pl.hand = { "Ritual of the Bloodfruit", "Ritual of the Bloodfruit", "Warana" }
        pl.deck = { "Healing Light", "Healing Light", "Healing Light", "Healing Light" }
        AV._exp_cache = nil
        local in_hand = AV.extra_attack_caveat("player2", true)
        local x_hand = AV.exposure("m")
        assert.is_string(in_deck)
        assert.truthy(in_deck:find("Warana", 1, true), in_deck)
        assert.are.equal(in_deck, in_hand)
        assert.are.equal(x_deck.text, x_hand.text)
    end)

    it("R13 hidden control. a copy seen in the discard (public) changes the list", function()
        local AV = list_board("Thundersteps")
        local before = AV.extra_attack_caveat("player2", true)
        State.players.player2.discard = { "Warana" }
        local after = AV.extra_attack_caveat("player2", true)
        assert.truthy(before:find("Warana", 1, true), before)
        assert.is_nil(after:find("Warana", 1, true), after)
    end)
end)

describe("S344 L4 (R6): the escape's gates", function()
    before_each(fresh)
    after_each(teardown)

    local function board(two_claimers, claimer_hp)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("c", "player2", { 0, 1, 0 }, MASHR, claimer_hp)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        if two_claimers then
            card_unit("c2", "player2", { -8, 1, 8 }, MASHR)
        end
        local hr = Endgame.husk_radius(State.husks.husk_1)
        local rc = Movement.base_radius_of(State.units.c)
        local rm = Movement.base_radius_of(State.units.m)
        local x1 = hr + rc + 0.5
        State.units.c.position = { Movement.to_tts(x1), 1.1, 0 }
        State.units.m.position = { Movement.to_tts(x1 + rc + rm + 0.3), 1.1, 0 }
        State.units.m.exhausted = true
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("m", "c"), "PRECONDITION: engaged")
        return view("player1")
    end

    it("R6. the 'claim only' form carries the escape tail", function()
        local AV = board(true)
        local dn = AV.husk_deny("husk_1", { "c", "c2" })
        local s = table.concat(dn, " | ")
        assert.truthy(
            s:find(
                "denies "
                    .. AV.code("c")
                    .. "'s claim only; held only if "
                    .. AV.code("c")
                    .. " does not shift out (2 AP, no free hit)",
                1,
                true
            ),
            s
        )
    end)

    it("R6. a claimer that can never claim (a relic already: claim_barrier): no escape", function()
        local AV = board(false)
        State.units.c.attachments = { "Guardian's Aegis" }
        assert.are.equal("relic", CARD_DB["Guardian's Aegis"].card_type, "PRECONDITION: a relic")
        local h = State.husks.husk_1
        assert.is_nil(AV.claimer_escape("c", "m", h, Endgame.husk_radius(h)))
        State.units.c.attachments = {}
        assert.is_string(AV.claimer_escape("c", "m", h, Endgame.husk_radius(h)), "control: the escape without it")
    end)

    it("R6. the walk out's free hit: its kill figure, not 0", function()
        board(false, 1)
        activate("c")
        State.current_activation.ap_remaining = 1
        local AV = view("player1")
        local h = State.husks.husk_1
        local s = AV.claimer_escape("c", "m", h, Endgame.husk_radius(h))
        assert.is_string(s)
        local k = tonumber(s:match("kill (%d+)%%"))
        assert.are.equal(AV.pct_n(AV.free_hits_kill("c", { AV.code("m") })), k, s)
        assert.is_true(k > 0, s)
    end)
end)

describe("S344 L4 (R18, R42): the could-step-in bound; Lobotomy's candidate filters", function()
    before_each(fresh)
    after_each(teardown)

    it("R18. an ally of the carrier beyond its moves (2 x SPD + 1 inch): not named", function()
        card_unit("c", "player2", { 0, 1, 0 }, MASHR)
        card_unit("e7", "player2", { 0, 1, 16 }, MASHR)
        card_unit("m", "player1", { 0, 1, -12 }, MASHR)
        State.units.c.attachments = { { name = "Umbral Cloak", card_type = "relic" } }
        local AV = view("player1")
        local t = AV.carrier_spot_text("c")
        assert.is_string(t)
        assert.is_nil(t:find("could move within", 1, true), t)
    end)

    local function lob_board(extra)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("r", "player2", { 0, 1, 8 }, RAIDER)
        if extra then
            extra()
        end
        activate("r")
        State.players.player1.hand = { "Lobotomy" }
        return view("player1")
    end

    local function info(AV, window)
        local d = {
            type = "swift_reaction",
            player_key = "player1",
            context = {
                window_type = window,
                trigger_context = { unit_id = "r" },
                available_swifts = {},
            },
        }
        local s = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {
            { code = "1", label = "decline", kind = "decline" },
        })
        return type(s) == "table" and table.concat(s, " | ") or tostring(s)
    end

    it("R42. an enemy Seeker is no candidate (Lobotomy: 'a non-Seeker enemy')", function()
        local AV = lob_board(function()
            card_unit("s", "player2", { 6, 1, 8 }, "Thundersteps")
        end)
        local sl = AV.skills_line("s")
        assert.is_true(sl ~= nil and sl ~= "", "PRECONDITION: the Seeker has abilities")
        local s = AV.lobotomy_strip_line("player1")
        assert.is_string(s)
        assert.is_nil(s:find(AV.code("s") .. " (", 1, true), s)
    end)

    it("R42. an enemy whose abilities are lost already is no candidate", function()
        local AV = lob_board()
        State.units.r.abilities_lost = true
        assert.is_true((AV.skills_line("r") or "") ~= "", "PRECONDITION: its printed skills still read")
        assert.is_nil(AV.lobotomy_strip_line("player1"))
    end)

    it("R42. another window (not the activation start): no such line", function()
        local AV = lob_board()
        local s = info(AV, "spell_play")
        assert.is_nil(s:find("LOBOTOMY would take", 1, true), s)
        assert.truthy(info(AV, "enemy_activation_start"):find("LOBOTOMY would take", 1, true), "control")
    end)
end)

describe("S344 L4 (R3, R4): the free hits' secondary figures, dedupe and the step's fall", function()
    before_each(fresh)
    after_each(teardown)

    -- the S341 R3 board: m engaged with e1 moves to attack e2 (its move draws e1's free hit)
    local function board(with_m2)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 2)
        card_unit("e1", "player2", { 0, 1, 1.6 }, MASHR)
        card_unit("e2", "player2", { 0, 1, -6 }, MASHR, 1)
        if with_m2 then
            card_unit("m2", "player1", { 1.6, 1, -6 }, MASHR)
        end
        local AV = view("player1")
        assert.is_true(Engagement.is_engaged_with("m", "e1"), "PRECONDITION: engaged")
        return AV
    end

    local function row_of(AV, a, t)
        local ids = {}
        for id in pairs(State.units) do
            ids[#ids + 1] = id
        end
        table.sort(ids)
        for _, r in ipairs(AV.shot_rows("player1", ids)) do
            if r.unit == AV.code(a) and r.target == AV.code(t) then
                return r
            end
        end
        return nil
    end

    it("R3. the unabsorbed and no-Fist figures are scaled by the chance to stand too", function()
        local AV = board(false)
        -- the defence model's three figures, apart (the engine's own model is AB.swings_kill_defended)
        AV.protection_absorbers = function()
            return { { uid = "e1", level = 2, left = 2, hp = 6 } }
        end
        AV.absorber_pool = function()
            return 6
        end
        AV.absorber_codes = function()
            return { AV.code("e1") }
        end
        AV.fist_items = function()
            return 1
        end
        AV.fist_can_save = function()
            return true
        end
        AV.swings_kill_defended = function(_, _, o)
            local k = 0.8
            if o.fist then
                k = k - 0.2
            end
            if (o.per or 0) > 0 then
                k = k - 0.3
            end
            return k, 1
        end
        AV.free_hits_kill = function()
            return 0.5
        end
        local r = row_of(AV, "m", "e2")
        assert.is_table(r, "no row")
        assert.are.same({ AV.code("e1") }, r.free_hits, "PRECONDITION: the free hit")
        assert.are.equal(15, r.kill, AV.json(r))
        assert.are.equal(30, r.kill_unabsorbed, AV.json(r))
        assert.are.equal(25, r.kill_nofist, AV.json(r))
    end)

    it("R3 / R4. a free hitter both the move and the shot name is counted once", function()
        local AV = board(false)
        AV.answers_possible = function()
            return true
        end
        AV.attack_answers = function()
            return { text = "a free hit", free_hits = { AV.code("e1") } }
        end
        local r = row_of(AV, "m", "e2")
        assert.are.same({ AV.code("e1") }, r.free_hits, AV.json(r))
        local kp = AV.kill_plan("e2")
        assert.truthy(kp.text:find("the free hits from " .. AV.code("e1") .. " defeat", 1, true), kp.text)
        assert.is_nil(kp.text:find(AV.code("e1") .. ", " .. AV.code("e1"), 1, true), kp.text)
    end)

    it("R4. two steps: 'if it falls to them' keeps the other step's kill; the step's falls_first field", function()
        local AV = board(true)
        local kp = AV.kill_plan("e2")
        assert.is_table(kp)
        local falls = AV.free_hits_kill("m", { AV.code("e1") })
        local k = tonumber(kp.text:match("before it attacks: %d+%%; if it falls to them: kill (%d+)%%"))
        assert.is_number(k, kp.text)
        assert.is_true(k > 0, kp.text)
        local st = nil
        for _, s in ipairs(kp.plan or {}) do
            if s.unit == AV.code("m") then
                st = s
            end
        end
        assert.is_table(st, AV.json(kp.plan))
        assert.are.equal(AV.pct_n(falls), st.falls_first)
        -- L8: the two readings of one attack are said where they differ
        assert.truthy(
            kp.text:find(
                "(the cumulative kill assumes it stands; BEST SHOTS / GAINS count this fall in their kill %)",
                1,
                true
            ),
            kp.text
        )
    end)
end)

describe("S344 L4 (R14, R15): the Chimer copies and Persist; Salvage on an empty plan", function()
    before_each(fresh)
    after_each(teardown)

    it("R14. every listed copy seen gone: no blank", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.played = { player1 = {}, player2 = { ["Chimer Improvement"] = 1 } }
        AV.listed_copies = function(pk, card)
            return (pk == "player2" and card == "Chimer Improvement") and 1 or nil
        end
        State.players.player2.echo = 9
        State.players.player2.discard = { "Chimer Improvement" }
        assert.is_nil(AV.chimer_blank("player2"))
    end)

    local function blank_of(persist)
        card_unit("m", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR, 3, persist and { { name = "Persist", level = 1 } } or nil)
        activate("m")
        local AV = view("player1")
        AV.played = { player1 = {}, player2 = { ["Chimer Improvement"] = 1 } }
        State.players.player2.echo = 5
        local s = AV.kill_plan("e").text
        return tonumber(s:match("COULD be blanked:[^\n]-cumulative kill (%d+)%%")), s
    end

    it("R14. Persist ready on the target: the blanked figure counts it (lower than without)", function()
        local plain, s0 = blank_of(false)
        teardown()
        fresh()
        local with_p, s1 = blank_of(true)
        assert.is_number(plain, s0)
        assert.is_number(with_p, s1)
        assert.is_true(with_p < plain, s0 .. "\n----\n" .. s1)
    end)

    it("R15. an empty plan (no unit can attack it) has no ACTIVATION HEAL line", function()
        State._legacy_effects = { player2 = { "Salvage the Flesh" } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 25 }, MASHR, 3)
        State.units.m.exhausted = true
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        local s = type(kp) == "table" and tostring(kp.text) or tostring(kp)
        assert.is_nil(s:find("ACTIVATION HEAL", 1, true), s)
    end)
end)
