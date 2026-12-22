-- S273: view faults from the Griza run 4 triage (arms b4p / l4p, scratchpad triage.md items 3, 4, 6, 7, 8, 10, 11).
--   3  a Reach charge that lands out of engagement denies no claim (Endgame.can_claim_relic step 4: Engagement)
--   4  `threats <own unit>` never prints "no unit can be attacked" for the other side it filtered away
--   6  EXPOSURE says its two parts are separate figures, never a sum
--   7  Pact of Demise during its ally's Last Wail: RACE counts the enemy's coming defeat; the shots on it say so
--   8  RACE keeps a defeat still resolving (after the Last Wail action, before the mastery is paid)
--   10 reach's `this_round`: the end point AND each move's own end point (`legs`)
--   11 GAINS / BEST SHOTS: a Spirit Master (any) attack after a move carries the point the master moves to
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S273_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, HP 6
local GREED = "Tragedy of Greed" -- basic Spirit, cost 3, hp 8
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12
local EPHER = "Epher, the Setting Sun" -- Reach 3, SPD 4
local GRIZA = "Griza, Lingering Wound" -- Spirit Master, SPD 6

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
    Actions._saved_activation = nil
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
    -- the view's hooks (AV.install_claim_log) wrap these two: put back after each test
    stub(Events, "fire", Events.fire)
    stub(Endgame, "claim_relic", Endgame.claim_relic)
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
    Actions._saved_activation = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    ResolutionStack.reset()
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
describe("S273 #3: a Reach charge and the claim it denies", function()
    before_each(fresh)
    after_each(teardown)

    it("3a. Epher's charge lands within its Reach 3, out of engagement: no deny entry for it", function()
        State.husks.h1 = { husk_id = "h1", position = { 40, 1, 0 }, active = true }
        card_unit("m", "player1", { 0, 1, 0 }, EPHER)
        card_unit("c", "player2", { 6, 1, 0 }, MASHR)
        -- the claimer ringed by its own allies: no base contact is free, the charge stops at its Reach (l4p s15 R5
        -- L103: "M7 moved to (5.8,5.9)", E6 2.9" away)
        for k = 0, 5 do
            local a = 2 * math.pi * k / 6
            card_unit("r" .. k, "player2", { 6 + 1.05 * math.cos(a), 1, 1.05 * math.sin(a) }, MASHR)
        end
        Engagement.update()
        local AV = view("player1")
        local p = AV.attack_plan("m", "c")
        assert(p and p.via == "charge" and p.x, "PRECONDITION: a charge on c: " .. AV.json(p or {}))
        -- the engine's own engagement where the charge lands
        local u = State.units.m
        local old = u.position
        u.position = { p.x, old[2], p.z }
        Engagement.update()
        local eng = Engagement.is_engaged_with("m", "c")
        u.position = old
        Engagement.update()
        assert.is_false(eng, "PRECONDITION: the landing (" .. p.x .. "," .. p.z .. ") is out of engagement")
        local dn = AV.husk_deny("h1", { "c" })
        for _, s in ipairs(dn) do
            assert.is_nil(s:find("charge on", 1, true), AV.json(dn))
        end
    end)

    it("3b. control: a Reach 1 charger (Mashr) lands engaged and still denies", function()
        State.husks.h1 = { husk_id = "h1", position = { 40, 1, 0 }, active = true }
        -- S278 (faults7 #4): no Dash charger (a Dash unit now moves free and attacks twice instead of charging)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("c", "player2", { 5, 1, 0 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local p = AV.attack_plan("m", "c")
        assert(p and p.via == "charge", "PRECONDITION: a charge on c")
        local dn = AV.husk_deny("h1", { "c" })
        assert.are.same({ AV.code("m") .. " (charge on " .. AV.code("c") .. ")" }, dn)
    end)

    it(
        "3c. engaged with one claimer, a charge on the other: the claimer it keeps is read at the door's landing",
        function()
            State.husks.h1 = { husk_id = "h1", position = { 40, 1, 0 }, active = true }
            -- S278 (faults7 #4): no Dash charger (a Dash unit now moves free and attacks twice instead of charging)
            card_unit("m", "player1", { 0, 1, 0 }, MASHR)
            card_unit("c", "player2", { 3.9, 1, 0.37 }, MASHR)
            card_unit("a", "player2", { 0.975, 1, -1.838 }, MASHR)
            Engagement.update()
            assert.is_true(Engagement.is_engaged_with("m", "a"), "PRECONDITION: engaged with a now")
            local AV = view("player1")
            local p = AV.attack_plan("m", "c")
            assert(p and p.via == "charge" and p.x, "PRECONDITION: a charge on c")
            local dest = AV.reach_ctx("m").chg.c
            local function engaged_at(x, z)
                local u = State.units.m
                local old = u.position
                u.position = { x, old[2], z }
                Engagement.update()
                local w = Engagement.is_engaged_with("m", "a")
                u.position = old
                Engagement.update()
                return w
            end
            -- the charge lands at the door's point (unrounded), off a; the plan's rounded copy would stay on it
            assert.is_false(engaged_at(dest[1], dest[3]), "PRECONDITION: the landing leaves a")
            assert.is_true(engaged_at(p.x, p.z), "PRECONDITION: the rounded copy keeps a")
            local dn = AV.husk_deny("h1", { "a", "c" })
            local m, a, c = AV.code("m"), AV.code("a"), AV.code("c")
            assert.are.same({
                m .. " (engaged with " .. a .. " now) denies " .. a .. "'s claim only",
                m .. " (charge on " .. c .. "; it leaves " .. a .. " doing so) denies " .. c .. "'s claim only",
            }, dn)
        end
    )
end)

-- =========================================================================
describe("S273 #4: threats for one unit", function()
    before_each(fresh)
    after_each(teardown)

    it("4a. `threats M` (own unit): the enemy section is not shown, never 'no unit can be attacked'", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 4, 1, 0 }, MASHR)
        local AV = view("player1")
        assert.is_table(AV.attack_plan("m", "e"), "PRECONDITION: m can attack e this round")
        local txt = AV.threats("m").text
        assert.is_nil(txt:find("no unit can be attacked", 1, true), txt)
        assert.truthy(txt:find("ENEMY UNITS: not shown", 1, true), txt)
        assert.truthy(txt:find("YOUR UNITS, the enemies that can attack each this round:", 1, true), txt)
    end)

    it("4b. `threats E` (enemy unit): the own section is not shown", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 4, 1, 0 }, MASHR)
        local AV = view("player1")
        local txt = AV.threats("e").text
        assert.is_nil(txt:find("no unit can be attacked", 1, true), txt)
        assert.truthy(txt:find("YOUR UNITS: not shown", 1, true), txt)
        local iy, ie = txt:find("YOUR UNITS", 1, true), txt:find("ENEMY UNITS, your units", 1, true)
        assert.is_true(iy < ie, "the sections keep their order\n" .. txt)
    end)

    it("4c. control: `threats` with nothing in reach still says no unit can be attacked", function()
        card_unit("m", "player1", { -14, 1, -14 }, MASHR)
        card_unit("e", "player2", { 14, 1, 14 }, MASHR)
        local AV = view("player1")
        local txt = AV.threats().text
        assert.truthy(
            txt:find("ENEMY UNITS, your units that can attack each this round: no unit can be attacked", 1, true),
            txt
        )
    end)
end)

-- =========================================================================
describe("S273 #6: EXPOSURE's two parts", function()
    before_each(fresh)
    after_each(teardown)

    it("6a. identical parts: one body, said to hold for each part alone", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER)
        local AV = view("player1")
        local x = AV.exposure("a")
        assert.truthy(x and x.text:find("each of this round and their next activations: ", 1, true), x and x.text)
    end)

    it("6b. the shared-enemies note never says the parts are summed", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR, 3)
        card_unit("b", "player1", { 0, 1, 2.2 }, MASHR, 3)
        card_unit("c", "player1", { -14, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.4, 1, 1.1 }, RAIDER)
        activate("c")
        local AV = view("player1")
        local note = tostring(AV.view(nil, true).me.exposure_note)
        assert.truthy(note:find("(" .. AV.code("e") .. ")", 1, true), "PRECONDITION: the note\n" .. note)
        assert.is_nil(note:find("sums", 1, true), note)
        assert.truthy(note:find("this round and their next activations are two figures, not a sum", 1, true), note)
    end)
end)

-- =========================================================================
-- Pact of Demise cast for real through the engine (Spells.play_spell), Red's Spirit "w" engaged with Blue's "e"; the
-- view read at the Last Wail offer and inside the Spirit's defeat after its action (on_unit_defeated fires there: the
-- unit still in State.units with `_defeating`, its mastery not yet paid -- triage #8's "GONE ... 29" moment).
describe("S273 #7 / #8: Pact of Demise and a defeat still resolving", function()
    before_each(fresh)
    after_each(teardown)

    local function pact_board()
        Legacies.register("player1", "Last Wail")
        card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
        card_unit("w", "player1", { 0, 1, 0 }, GREED)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR)
        card_unit("o", "player1", { 0, 1, 1.8 }, RAIDER) -- another of Red's units, engaged with e too
        State.players.player1.mastery = 10
        State.players.player2.mastery = 20
        activate("rc")
        assert.is_true(Engagement.is_engaged_with("w", "e"), "fixture: the pair must be engaged")
    end

    local function cast_pact(on_wail, on_defeat, on_grant, on_e_defeat)
        local AV = view("player1")
        AV.install_claim_log()
        local seen = {}
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                -- (the auto resolver answers before the slot is written: the view reads the prompt as raised)
                local pd0 = State.pending_decision
                State.pending_decision = d
                seen.wail = on_wail and on_wail(AgentView) or true
                State.pending_decision = pd0
                return { last_wail = true }
            end
            if d.type == "action_granted_ap_choose" then
                if on_grant and not seen.grant then
                    seen.grant = on_grant(AgentView) or true
                end
                return "end_granted"
            end
            return nil
        end
        Events.on("on_unit_defeated", function(p)
            if p.unit_id == "w" and not seen.defeat then
                seen.defeat = on_defeat and on_defeat(AgentView) or true
            end
            if p.unit_id == "e" and on_e_defeat and not seen.e_defeat then
                seen.e_defeat = on_e_defeat(AgentView) or true
            end
        end, { source_id = "spec:s273:w" })
        table.insert(State.players.player1.hand, "Pact of Demise")
        Spells.play_spell("player1", "Pact of Demise", { "w", "e" })
        assert.is_nil(State.units.w, "PRECONDITION: the Spirit is removed")
        assert.is_nil(State.units.e, "PRECONDITION: the Pact still takes the enemy")
        return seen
    end

    local function race_of(AV)
        local r = AV.race("player1", ids_sorted(), {})
        return { me = r.me, opp = r.opp }
    end

    it("7a. at the Last Wail offer RACE counts both coming defeats: the Spirit's and the Pact's enemy's", function()
        pact_board()
        local gw, ge = Combat.defeat_mastery(GREED), Combat.defeat_mastery(MASHR)
        local seen = cast_pact(function(AV)
            return race_of(AV)
        end)
        local r = seen.wail
        assert.is_table(r, "PRECONDITION: the view read at the offer")
        assert.are.equal(10 + ge, r.me.mastery, AgentView.json(r))
        assert.are.equal(20 + gw, r.opp.mastery, AgentView.json(r))
        assert.truthy(tostring(r.me.pending):find("Pact of Demise", 1, true), tostring(r.me.pending))
        -- (a Pact's enemy is no Last Wail defeat: the "still resolving" wording)
        local head = "with the pending defeats counted (still resolving): "
        assert.are.equal(head, tostring(r.me.pending):sub(1, #head), tostring(r.me.pending))
    end)

    it("7b. at the offer the shots on the Pact's enemy say it is defeated anyway and gain nothing", function()
        pact_board()
        local seen = cast_pact(function(AV)
            local out = {}
            for _, row in ipairs(AV.shot_rows("player1", ids_sorted())) do
                if row.target == AV.code("e") then
                    out[#out + 1] = row
                end
            end
            -- `reach` on an own unit: its attacks on that enemy say the same (look.shots)
            local q = AV.query({ op = "reach", unit = AV.code("o") })
            out.look = q and q.look and q.look.shots and q.look.shots[AV.code("e")]
            return out
        end)
        local rows = seen.wail
        assert.is_table(rows.look, "PRECONDITION: reach lists o's attacks on e")
        assert.is_true(rows.look.doomed, AgentView.json(rows.look))
        assert.is_table(rows)
        assert.is_true(#rows > 0, "PRECONDITION: a shot on e is offered (legal: owner ruling 2026-12-19)")
        for _, row in ipairs(rows) do
            assert.truthy(tostring(row.doomed):find("Pact of Demise", 1, true), AgentView.json(row))
            assert.are.equal(0, row.v, AgentView.json(row))
        end
    end)

    it(
        "7d. the cast's record ships to the mirror: a view rebuilt from a snapshot reads the same doomed enemy",
        function()
            pact_board()
            local seen = cast_pact(function(AV)
                dofile("lua/agent_snapshot.lua")
                local SN = AgentSnapshot
                local out = SN.materialize(SN.decode(SN.capture({ seat = "player1", facts = false })))
                return { shipped = out["AgentView.pact_cast"], doom = AV.pact_doomed(), rec = AV.pact_cast }
            end)
            local s = seen.wail
            assert.is_table(s, "PRECONDITION: the snapshot was taken at the offer")
            assert.are.same({ pk = "player1", ally = "w", enemy = "e" }, s.rec, "PRECONDITION: the view noted the cast")
            assert.are.same(s.rec, s.shipped, "AgentView.pact_cast is public (a cast and its targets are announced)")
            assert.are.equal("e", s.doom and s.doom.enemy)
        end
    )

    -- the seat's own win by defeats (AB.win_defeats), read as RACE reads the board
    local function win_of(AV)
        local ids = ids_sorted()
        return AV.win_defeats("player1", ids, nil, AV.race("player1", ids, {}))
    end

    it("7e. YOUR WIN BY DEFEATS counts the Pact's coming defeat and never offers its enemy as a way to win", function()
        pact_board()
        local ge = Combat.defeat_mastery(MASHR)
        -- the enemy's defeat alone takes Red to 40 on the raw totals: it is the Pact's, already coming
        State.players.player1.mastery = 40 - ge
        local seen = cast_pact(function(AV)
            return { win = win_of(AV) or false, race = race_of(AV) }
        end)
        local s = seen.wail
        assert.is_table(s, "PRECONDITION: the view read at the offer")
        assert.are.equal(40, s.race.me.mastery, "PRECONDITION: RACE counts the Pact's defeat")
        assert.are.equal(0, s.race.me.need)
        assert.is_false(s.win, "RACE says Red needs nothing more: " .. AgentView.json(s.win))
    end)

    it("7e control. no Pact in flight: that enemy's defeat is a way to win", function()
        pact_board()
        State.players.player1.mastery = 40 - Combat.defeat_mastery(MASHR)
        local AV = view("player1")
        local w = win_of(AV)
        assert.is_table(w)
        assert.truthy(tostring(w.text):find("alone: " .. AV.code("e"), 1, true), tostring(w.text))
    end)

    it("7c. control: no Pact in flight, no doomed field and the usual figures", function()
        pact_board()
        local AV = view("player1")
        local rows = AV.shot_rows("player1", ids_sorted())
        local any = false
        for _, row in ipairs(rows) do
            if row.target == AV.code("e") then
                any = true
                assert.is_nil(row.doomed)
            end
        end
        assert.is_true(any, "PRECONDITION: a shot on e")
        local r = race_of(AV)
        assert.are.equal(10, r.me.mastery)
        assert.is_nil(r.me.pending)
    end)

    it(
        "8. after the Last Wail action, inside the Spirit's defeat (mastery not yet paid): RACE still counts it",
        function()
            pact_board()
            local gw, ge = Combat.defeat_mastery(GREED), Combat.defeat_mastery(MASHR)
            local seen = cast_pact(nil, function(AV)
                return {
                    race = race_of(AV),
                    defeating = State.units.w and State.units.w._defeating,
                    m2 = State.players.player2.mastery,
                }
            end)
            local s = seen.defeat
            assert.is_table(s, "PRECONDITION: the view read inside the defeat")
            assert.is_true(s.defeating == true, "PRECONDITION: the defeat is under way")
            assert.are.equal(20, s.m2, "PRECONDITION: its mastery not yet paid")
            assert.are.equal(20 + gw, s.race.opp.mastery, AgentView.json(s.race))
            assert.are.equal(10 + ge, s.race.me.mastery, AgentView.json(s.race))
            -- and once paid, nothing is counted twice
            local AV = view("player1")
            local r = race_of(AV)
            assert.are.equal(State.players.player2.mastery, r.opp.mastery)
            assert.are.equal(State.players.player1.mastery, r.me.mastery)
        end
    )

    -- ---------------------------------------------------------------------
    -- fix round (independent verifier, view_verify.md A1, A4 and the green mutations L9-L15, L23-L25)

    it("R1. the Pact's enemy in its own Last Wail is counted once (both seats with Last Wail)", function()
        Legacies.register("player1", "Last Wail")
        Legacies.register("player2", "Last Wail")
        card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
        card_unit("w", "player1", { 0, 1, 0 }, GREED)
        card_unit("e", "player2", { 1.6, 1, 0 }, GREED)
        card_unit("far", "player2", { 12, 1, 12 }, MASHR)
        State.players.player1.mastery = 10
        State.players.player2.mastery = 20
        activate("rc")
        assert.is_true(Engagement.is_engaged_with("w", "e"), "fixture: the pair must be engaged")
        local AV = view("player1")
        AV.install_claim_log()
        local seen = {}
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                local uid = (d.context or {}).unit_id or d.unit_id
                local pd0 = State.pending_decision
                State.pending_decision = d
                local r = AgentView.race("player1", ids_sorted(), {})
                local pd = AgentView.pending_defeats()
                seen[#seen + 1] = { uid = uid, me = r.me.mastery, ids = pd.ids, pend = r.me.pending }
                State.pending_decision = pd0
                return { last_wail = false }
            end
            if d.type == "action_granted_ap_choose" then
                return "end_granted"
            end
            return nil
        end
        table.insert(State.players.player1.hand, "Pact of Demise")
        Spells.play_spell("player1", "Pact of Demise", { "w", "e" })
        local ge = Combat.defeat_mastery(GREED)
        local hit = nil
        for _, s in ipairs(seen) do
            if s.uid == "e" then
                hit = s
            end
        end
        assert.is_table(hit, "PRECONDITION: the enemy's Last Wail was offered")
        assert.are.same({ "e" }, hit.ids, AgentView.json(hit))
        assert.are.equal(10 + ge, hit.me, "the Pact's enemy counted once: " .. AgentView.json(hit))
        -- (its own Last Wail defeat: the Last Wail wording, said once)
        local head = "with the pending Last Wail defeat counted: "
        assert.are.equal(head, tostring(hit.pend):sub(1, #head), tostring(hit.pend))
    end)

    it("7f. inside the Pact enemy's own defeat (its mastery not yet paid) it is counted once", function()
        pact_board()
        local ge = Combat.defeat_mastery(MASHR)
        local seen = cast_pact(nil, nil, nil, function(AV)
            return {
                race = race_of(AV),
                ids = AV.pending_defeats().ids,
                doom = AV.pact_doomed() or false,
                defeating = State.units.e and State.units.e._defeating,
                m1 = State.players.player1.mastery,
            }
        end)
        local s = seen.e_defeat
        assert.is_table(s, "PRECONDITION: the view read inside e's defeat")
        assert.is_true(s.defeating == true, "PRECONDITION: e's defeat is under way")
        assert.are.equal(10, s.m1, "PRECONDITION: its mastery not yet paid")
        assert.is_false(s.doom, AgentView.json(s))
        assert.are.same({ "e" }, s.ids, AgentView.json(s))
        assert.are.equal(10 + ge, s.race.me.mastery, AgentView.json(s.race))
    end)

    it(
        "7g. in the Pact's counter window (its frame on the stack, the ally not yet defeated): nothing doomed",
        function()
            pact_board()
            local AV = view("player1")
            -- (seeded: the cast's record and its frame as Spells.play_spell leaves them before the counter window)
            AV.pact_cast = { pk = "player1", ally = "w", enemy = "e" }
            table.insert(
                ResolutionStack._stack,
                { type = "spell", source_id = "Pact of Demise", context = { player_key = "player1" } }
            )
            assert.is_nil(AV.pact_doomed())
            local r = race_of(AV)
            assert.are.equal(10, r.me.mastery, AgentView.json(r))
            assert.is_nil(r.me.pending)
        end
    )

    it("7h. no cast record (a view rebuilt mid-cast): the one engaged enemy of the ally's rank at its offer", function()
        pact_board()
        local seen = cast_pact(function(AV)
            AV.pact_cast = nil
            local d = AV.pact_doomed()
            return { enemy = d and d.enemy or false, ally = d and d.ally or false }
        end)
        assert.are.same({ enemy = "e", ally = "w" }, seen.wail)
    end)

    it("7h2. no cast record and a second ally whose defeat runs on (seeded `_defeating`): nothing doomed", function()
        pact_board()
        -- (several ids: the ally loop reads State.units in `pairs` order, so one of them is read after "w")
        for _, id in ipairs({ "a", "q", "x", "zz" }) do
            card_unit(id, "player1", { -12, 1, 6 + #id }, MASHR)
        end
        local seen = cast_pact(function(AV)
            AV.pact_cast = nil
            local out = {}
            for _, id in ipairs({ "a", "q", "x", "zz" }) do
                State.units[id]._defeating = true
                local d = AV.pact_doomed()
                State.units[id]._defeating = nil
                out[id] = d and d.enemy or false
            end
            return out
        end)
        assert.are.same({ a = false, q = false, x = false, zz = false }, seen.wail)
    end)

    it("7i. no cast record and TWO qualifying enemies engaged with the ally: nothing doomed", function()
        pact_board()
        card_unit("e2", "player2", { 0, 1, -1.6 }, MASHR)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("w", "e2"), "fixture: the second enemy is engaged too")
        local seen = cast_pact(function(AV)
            AV.pact_cast = nil
            return { doom = AV.pact_doomed() or false }
        end)
        assert.is_false(seen.wail.doom, AgentView.json(seen.wail))
    end)

    it(
        "7j. no cast record: once the ally has acted in its Last Wail (or its defeat runs on), nothing doomed",
        function()
            pact_board()
            local seen = cast_pact(function(AV)
                AV.pact_cast = nil
                return true
            end, function(AV)
                AV.pact_cast = nil
                return { doom = AV.pact_doomed() or false }
            end, function(AV)
                -- at the Last Wail grant's menu: not acted yet (the grant unused), then its action under way (used)
                AV.pact_cast = nil
                local d0 = AV.pact_doomed()
                local entry = nil
                for _, g in ipairs(State.current_activation.granted_actions or {}) do
                    if g.last_wail then
                        entry = g
                    end
                end
                assert(entry, "PRECONDITION: the Last Wail grant")
                entry.consumed = true
                local d1 = AV.pact_doomed()
                entry.consumed = nil
                return { before = d0 and d0.enemy or false, after = d1 and d1.enemy or false }
            end)
            assert.are.same({ before = "e", after = false }, seen.grant)
            assert.is_false(seen.defeat.doom, AgentView.json(seen.defeat))
        end
    )

    it("7k. GAINS: a unit with a doomed and a live target is shown on the live one", function()
        pact_board()
        -- "b" (sorted before "e") engaged with o only: o's shots on b and on e
        card_unit("b", "player2", { 0, 1, 3.4 }, MASHR)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("o", "b"), "fixture: o engaged with b")
        assert.is_false(Engagement.is_engaged_with("w", "b"), "fixture: w not engaged with b")
        local seen = cast_pact(function(AV)
            local rows, g = {}, nil
            for _, row in ipairs(AV.shot_rows("player1", ids_sorted())) do
                if row.unit == AV.code("o") then
                    rows[#rows + 1] = { target = row.target, doomed = row.doomed and true or false }
                end
            end
            for _, x in ipairs(AV.gains("player1", ids_sorted())) do
                if x.unit == AV.code("o") then
                    g = x.target
                end
            end
            return { rows = rows, gain = g, b = AV.code("b"), e = AV.code("e") }
        end)
        local s = seen.wail
        assert.is_true(#s.rows >= 2, "PRECONDITION: o has shots on both: " .. AgentView.json(s))
        assert.are.equal(s.b, s.gain, AgentView.json(s))
    end)

    it(
        "7l. RACE DEFEATS and YOUR WIN BY DEFEATS never offer the pending defeat (it does not reach 40 alone)",
        function()
            pact_board()
            local ge = Combat.defeat_mastery(MASHR)
            State.players.player1.mastery = 40 - ge - 1
            local seen = cast_pact(function(AV)
                local ids = ids_sorted()
                local r = AV.race("player1", ids, {})
                return { race = r.me, win = AV.win_defeats("player1", ids, nil, r) or false, e = AV.code("e") }
            end)
            local s = seen.wail
            assert.are.equal(39, s.race.mastery, "PRECONDITION: the Pact's defeat counted, 1 short")
            assert.are.equal(1, s.race.need)
            for _, dfx in ipairs(s.race.defeats or {}) do
                assert.are_not.equal(s.e, dfx.target, AgentView.json(s.race.defeats))
            end
            local wt = type(s.win) == "table" and tostring(s.win.text) or ""
            assert.is_nil(wt:find("alone: " .. s.e, 1, true), wt)
        end
    )
end)

-- =========================================================================
describe("S273 fix round: EXPOSURE's merged part on a move plan, reach's straight-line legs", function()
    before_each(fresh)
    after_each(teardown)

    it("6c. a kill-plan step's landing with identical parts: each part alone, never a sum", function()
        local AV = view("player1")
        local q = { attacks = 2, pkill = 0.5, by = { "E1 melee x2" } }
        local txt = AV.exposure_brief({ now = q, ["next"] = q })
        local head = "each of this round and their next activations there: 2 attacks, kill "
        assert.are.equal(head, tostring(txt):sub(1, #head), tostring(txt))
    end)

    it("10b. no route found (the straight-line branch): legs = each move's end, the last one the end point", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("far", "player2", { -14, 1, -14 }, MASHR)
        activate("m")
        local AV = view("player1")
        stub(AV, "route", function()
            return nil, "not searched"
        end)
        local r = AV.reach_spot("m", 9, 4, 0, 2)
        assert.is_table(r and r.legs, AV.json(r or {}))
        assert.are.equal(r.moves, #r.legs)
        local last = r.legs[#r.legs]
        assert.are.equal(r.x, last.x, AV.json(r))
        assert.are.equal(r.z, last.z, AV.json(r))
        local u = State.units.m
        local v = Movement.validate_move("m", { r.legs[1].x, u.position[2], r.legs[1].z })
        assert.is_true(v and v.valid, AV.json(r))
    end)
end)

-- =========================================================================
describe("S273 #10: reach's route through more than one move", function()
    before_each(fresh)
    after_each(teardown)

    it("10. this_round: x,z where the last move ends; legs = each move's end, the first one move away", function()
        State.husks.h1 = { husk_id = "h1", position = { 9, 1, 0 }, active = true }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("far", "player2", { -14, 1, -14 }, MASHR)
        activate("m")
        local AV = view("player1")
        local tr = nil
        for _, h in ipairs(AV.reach_husks("m")) do
            if h.id == "h1" then
                tr = h.this_round
            end
        end
        assert.is_table(tr, "PRECONDITION: two moves reach claim range")
        assert.is_table(tr.legs)
        assert.are.equal(tr.moves, #tr.legs)
        local last = tr.legs[#tr.legs]
        assert.are.equal(tr.x, last.x)
        assert.are.equal(tr.z, last.z)
        -- the first leg is a point ONE move reaches (the engine's move check from where the unit stands)
        local first = tr.legs[1]
        assert.are.same(first, tr.first, "this_round.first is the first move's point")
        local u = State.units.m
        local v = Movement.validate_move("m", { first.x, u.position[2], first.z })
        assert.is_true(v and v.valid, AgentView.json(tr))
        assert.is_true(not (first.x == tr.x and first.z == tr.z), AgentView.json(tr))
    end)
end)

-- =========================================================================
describe("S273 #11: Spirit Master after a move names the point", function()
    before_each(fresh)
    after_each(teardown)

    it("11. shot rows, GAINS and BEST SHOTS carry the master's move point (move_x, move_z)", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("w", "player1", { 9, 1, 0 }, GREED)
        card_unit("e", "player2", { 10.6, 1, 0 }, MASHR, 2)
        activate("g")
        local AV = view("player1")
        local p = AV.attack_plan("g", "e")
        assert(
            p and p.skill == "Spirit Master" and p.via == "move" and p.x,
            "PRECONDITION: Spirit Master after a move: " .. AV.json(p or {})
        )
        local function check(row, what)
            assert.is_table(row, what)
            assert.are.equal(p.x, row.move_x, what .. ": " .. AV.json(row))
            assert.are.equal(p.z, row.move_z, what .. ": " .. AV.json(row))
        end
        local function find(list)
            for _, r in ipairs(list or {}) do
                if r.unit == AV.code("g") and r.target == AV.code("e") then
                    return r
                end
            end
            return nil
        end
        check(find(AV.shot_rows("player1", ids_sorted())), "shot_rows")
        check(find(AV.gains("player1", ids_sorted())), "gains")
        check(find((AV.best_shots("player1", ids_sorted()) or {}).shots), "best_shots")
        -- the point is legal for the master and Spirit Master passes from it (the engine's tests)
        local u = State.units.g
        local v = Movement.validate_move("g", { p.x, u.position[2], p.z })
        assert.is_true(v and v.valid)
        assert.is_true(AV.spirit_master_ok_at("g", "w", "e", { p.x, u.position[2], p.z }))
    end)

    it("11 control. an attack from where it stands carries no move point", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR)
        activate("a")
        local AV = view("player1")
        for _, r in ipairs(AV.shot_rows("player1", ids_sorted())) do
            assert.is_nil(r.move_x, AV.json(r))
        end
    end)
end)
