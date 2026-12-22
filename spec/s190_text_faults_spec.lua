-- S190 (backlog section 10, items 1-12: what the trial game live11 showed the Blue agent; records in
-- scripts/cache/bridge_games/live11): the Lua side of the bridge text faults. Real CARD_DB rows and the engine's own
-- functions only.
--
--   item 1   the deck-end standing outside the action phase (PLAY said "you lose" beside RACE's "the enemy's deck
--            comes up short first")
--   item 2   HUSKS: a unit in claim range after moves is not also "blocked: too far"
--   item 3   a refused move's way out: a flyer has no "no path round to it"; a nearest point well short of what the
--            speed explains says why the nearer points are refused
--   item 4   an attack after the free (Dash) move AND a paid move counts the paid move's AP
--   item 7   the damage line's "before" figure is the health before the damage, not health + overkill
--   item 9   a unit with no SPD: no "2 moves" in BEST SHOTS; no exposure stop on its end; no ACC aura facts for a
--            unit with no attack
--   item 10  a skill attack's roll (Wild Strike) is in the events, before its damage

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider" -- Dash, spd 6
local MAULER = "Cabra Mauler" -- Wild Strike, spd 6
local HERALD = "Herald of Salvation" -- Flying, spd 8
local TOTEM = "Primal Totem" -- no SPD, no attack, Inspire
local DEAD = "Dead-at-Arms" -- Persist

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
end

local function card_unit(id, owner, pos, card_name, health, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    -- (round 2: a skill no card of this shape prints, said where it is used)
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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function ids()
    local out = {}
    for uid in pairs(State.units) do
        out[#out + 1] = uid
    end
    table.sort(out)
    return out
end

describe("S190 bridge text faults (Lua)", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].discard = {}
            State.players[pk].banish = {}
            State.players[pk].hand = {}
            State.players[pk].deck = {}
            State.players[pk].echo = 10
            State.players[pk].mastery = 0
        end
    end)
    after_each(function()
        if State then
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
            State.husks = {}
        end
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local function board(me)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        AV._exp_cache = nil
        return AV
    end

    it("item 1: the deck-end standing is in the view in the deploy phase too, from the same clock", function()
        card_unit("M", "player1", { -10, 1, 10 }, MAULER)
        card_unit("E", "player2", { 10, 1, -10 }, RAIDER)
        for _ = 1, 24 do
            table.insert(State.players.player1.deck, RAIDER)
        end
        State.players.player2.deck = { RAIDER, RAIDER }
        State.current_phase = "deploy"
        State.round = 1
        local AV = board("player1")
        local v = AV.view(nil, false)
        assert.are.equal("opp", v.clock and v.clock.first_short, "PRECONDITION: the enemy's deck is short first")
        -- catches: me.standing only in the action phase, so core.py's PLAY fell back to the totals (0 to 0: "a draw")
        assert.is_table(v.me.standing, "the standing outside the action phase")
        assert.are.equal("you win", v.me.standing.result)
    end)

    it("item 2: a unit in claim range after its moves is not listed as blocked for being too far", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 20, 1, 20 }, RAIDER)
        State.husks = { husk_1 = { id = "husk_1", position = { 2.6, 1, 0 }, active = true } }
        local AV = board("player1")
        local h = AV.view(nil, false).husks[1]
        assert.is_table(h)
        assert.are.same({ AV.code("M") }, h.could, "PRECONDITION: in claim range after a move")
        -- catches: "in claim range after moves: M1; blocked: M1 unit too far from husk" (live11 #12)
        assert.are.same({}, h.blocked, table.concat(h.blocked, "; "))
    end)

    it("item 2 (fix round, review m5): a unit in claim range already but refused keeps the engine's reason", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { -1.2, 1, 0 }, RAIDER) -- engaged with M, away from the husk
        State.husks = { husk_1 = { id = "husk_1", position = { 1.4, 1, 0 }, active = true } }
        local AV = board("player1")
        local hr = AV.husk_reach("M", "husk_1")
        assert.is_true(hr.could and hr.via == nil, "PRECONDITION: in range already, refused now: " .. AV.json(hr))
        local h = AV.view(nil, false).husks[1]
        -- catches: the engine's refusal dropped for every `could` unit (the in-range one included)
        assert.are.equal(1, #h.blocked, AV.json(h))
        assert.truthy(h.blocked[1]:find(AV.code("M") .. " ", 1, true), h.blocked[1])
    end)

    describe("item 3: a refused move's way out", function()
        it("a flyer: no path claim; the nearer points' refusal named when the speed does not explain it", function()
            card_unit("H", "player1", { 0, 1, 0 }, HERALD)
            card_unit("E", "player2", { 7.5, 1, 0 }, MAULER)
            State.current_activation = { unit_id = "H", ap_remaining = 2, ap = 2 }
            local AV = board("player1")
            local tx = Movement.to_tts(8.8)
            local v = Movement.validate_move("H", { tx, 1.1, 0 })
            assert.is_false(v.valid, "PRECONDITION: the engine refuses the asked point")
            local w = AV.refusal_way_out("H", tx, 0, v.reason)
            assert.is_number(w.x, "PRECONDITION: a nearest legal point")
            -- the point offered passes the engine's own move check
            assert.is_true(Movement.validate_move("H", { w.x, 1.1, w.z }).valid)
            -- catches: "no path round to it" for a unit that flies over models (rules: Flying)
            assert.falsy(w.text:find("path", 1, true), w.text)
            -- catches: "(1.8\" short)" beside a 0.8\" overrun with no reason (live11 #43: 4.4\" short)
            assert.truthy(w.text:find("short: the straight line is blocked: destination overlaps", 1, true), w.text)
        end)

        it("a nearest point the speed alone explains carries no extra reason", function()
            card_unit("H", "player1", { 0, 1, 0 }, HERALD)
            card_unit("E", "player2", { 0, 1, 20 }, MAULER)
            State.current_activation = { unit_id = "H", ap_remaining = 2, ap = 2 }
            local AV = board("player1")
            local tx = Movement.to_tts(8.8)
            local w = AV.refusal_way_out("H", tx, 0, "exceeds speed")
            assert.truthy(w.text:find('(0.8" short)', 1, true), w.text)
        end)
    end)

    it("item 4: an attack after the free Dash move and a paid move leaves one attack, not two", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("B", "player1", { 4.5, 1, 0 }, MAULER) -- closes the charge lane (no line of sight)
        card_unit("E", "player2", { 9, 1, 0 }, MAULER)
        State.current_activation = { unit_id = "R", ap_remaining = 2, ap = 2, dash_available = true }
        local AV = board("player1")
        assert.is_true(Actions.has_free_move(), "PRECONDITION: the Dash move is open")
        local rr = nil
        for _, x in ipairs(AV.reach("R", true)) do
            if x.id == AV.code("E") then
                rr = x
            end
        end
        assert.is_table(rr and rr.after_move, "PRECONDITION: an attack spot after moving")
        assert.is_table(rr.after_move.dash, "PRECONDITION: the spot needs the Dash leg and a paid move")
        local plan = AV.attack_plan("R", "E")
        assert.are.equal("move", plan.via)
        -- catches: GAINS "melee x2, after a move" when 'move to reach' spent the Dash and a paid move (live11 #29)
        assert.are.equal(1, plan.n)
        -- the one-leg case keeps both attacks (the free move costs no AP)
        -- (fix round, review m7: the old board gave a charge, so its 'if via == "move"' check never ran) the lane
        -- still closed by B, the enemy within the Dash move's reach
        State.units.B.position = { 3.5, 1, 0 }
        State.units.E.position = { 7, 1, 0 }
        Engagement.update()
        AV._ap_memo, AV._rc = nil, {}
        local AV2 = board("player1")
        local p2 = AV2.attack_plan("R", "E")
        assert.is_table(p2)
        -- (fix round, review m7: unconditional) the one-leg spot: the Dash alone reaches it
        assert.are.equal("move", p2.via, AV2.json(p2))
        local one_leg = false
        for _, x in ipairs(AV2.reach("R", true)) do
            if x.id == AV2.code("E") then
                one_leg = type(x.after_move) == "table" and x.after_move.dash == nil
            end
        end
        assert.is_true(one_leg, "PRECONDITION: a spot the Dash move alone reaches")
        assert.are.equal(2, p2.n)
    end)

    describe("item 7: the damage line's figures", function()
        it("overkill: the line starts at the health the unit had, not health + damage", function()
            card_unit("M", "player1", { 0, 1, 0 }, MAULER, 2)
            card_unit("E", "player2", { 6, 1, 0 }, RAIDER)
            local AV = board("player2")
            AV.install("player2")
            Combat.apply_damage("M", 3, { source = "attack", source_unit_id = "E" })
            local ev = table.concat(AV.journal_events("player2"), "\n")
            -- catches: "M1 (Cabra Mauler) 3 -> 0 hp" for a unit shown at hp 2 (live11 #40)
            assert.truthy(ev:find("(Cabra Mauler) 2 -> 0 hp", 1, true), ev)
        end)

        it("Persist: a lethal hit survived at 1, then the next hit from 1", function()
            card_unit("D", "player1", { 0, 1, 0 }, DEAD, 2)
            card_unit("E", "player2", { 6, 1, 0 }, RAIDER)
            local AV = board("player2")
            AV.install("player2")
            -- the next hit on the unit at 1 (after its Persist): graze 2
            State.units.D.health = 1
            Combat.apply_damage("D", 2, { source = "attack", source_unit_id = "E" })
            local ev = table.concat(AV.journal_events("player2"), "\n")
            -- catches: "M5 (Dead-at-Arms) 2 -> 0 hp" after "2 -> 1" (live11 #66)
            assert.truthy(ev:find("(Dead-at-Arms) 1 -> 0 hp", 1, true), ev)
        end)
    end)

    describe("item 9: a unit with no SPD", function()
        it("BEST SHOTS' closest pair is a unit that can move; a Totem's moves are never counted", function()
            card_unit("T", "player1", { 0, 1, 0 }, TOTEM)
            card_unit("M", "player1", { -14, 1, -14 }, MAULER)
            card_unit("E", "player2", { 0, 1, 12 }, RAIDER)
            local AV = board("player1")
            local bs = AV.best_shots("player1", ids())
            assert.is_table(bs and bs.none, "PRECONDITION: no legal attack this round")
            -- catches: "the closest: M7 is 5.4\" ... (speed 0, 2 moves this round)" (live11)
            assert.are.equal(AV.code("M"), bs.none.unit)
            assert.is_true(bs.none.spd > 0)
            -- only immobile units left: the closest is given with no moves
            State.units.M.exhausted = true
            local bs2 = AV.best_shots("player1", ids())
            assert.is_table(bs2 and bs2.none)
            assert.are.equal(AV.code("T"), bs2.none.unit)
            assert.are.equal(0, bs2.none.moves)
        end)

        -- the end row's stop texts at the menu of `card` (own unit T with an ally A in Pray's 6", an enemy beside it)
        local function end_stop_texts(card)
            card_unit("T", "player1", { 0, 1, 0 }, card)
            card_unit("A", "player1", { -3, 1, 0 }, MAULER)
            card_unit("E", "player2", { 3, 1, 0 }, MAULER)
            State.round = 2
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            State.active_player = "player1"
            State.initiative = "player1"
            local AV = board("player1")
            AV.code("T")
            AV.code("A")
            AV.code("E")
            -- the summed exposure is AB.exposure's (its own specs): one that reaches the unit's hp
            AV.exposure = function()
                return { defeatable = true, worth = 2, text = "T exposed", now = { pkill = 1, mean = 9 } }
            end
            local res = Actions.begin_activation("T")
            assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
            Phases._prompt_action()
            local d = State.pending_decision
            assert.are.equal("action_choose_action", d and d.type, "PRECONDITION: the menu")
            AV.rows({ pk = "player1", decision = d, kind = "decision" }, "local")
            -- (the full rows, with their stops: the returned ones are the slim send rows)
            local rows = AV.cur and AV.cur.full
            local end_row, other = nil, false
            for _, o in ipairs(rows or {}) do
                if o.kind == "end" then
                    end_row = o
                elseif o.kind ~= "cancel" and o.kind ~= "decline" and o.useful ~= false then
                    other = true
                end
            end
            assert.is_table(end_row, "PRECONDITION: an end row")
            assert.is_true(other, "PRECONDITION: another real option, so a stop would be kept")
            return tostring(AV.stop_texts(end_row.stops or {}))
        end

        it("a unit that can move gets the exposure stop on its end (the control)", function()
            local txt = end_stop_texts(MAULER)
            assert.truthy(txt:find("summed attacks", 1, true), txt)
        end)

        it("ending a Totem's activation is not stopped for its exposure (it cannot move away)", function()
            local txt = end_stop_texts(TOTEM)
            -- catches: "M7 ends where the enemy's summed attacks reach its hp" on an immobile Totem (live11 #67)
            assert.falsy(txt:find("summed attacks", 1, true), txt)
        end)

        it("no ACC aura is listed for a unit with no attack; a unit that attacks keeps it", function()
            card_unit("T1", "player1", { 0, 1, 0 }, TOTEM)
            card_unit("T2", "player1", { 2, 1, 0 }, TOTEM)
            card_unit("M", "player1", { 0, 1, 2 }, MAULER)
            card_unit("E", "player2", { 14, 1, 14 }, RAIDER)
            local AV = board("player1")
            local on_m = table.concat(AV.stat_auras("M"), "; ")
            assert.truthy(on_m:find("acc +1: Inspire", 1, true), "PRECONDITION: Inspire reaches M: " .. on_m)
            -- catches: "M7 ... acc +1: Inspire of M6" on a Totem (no attack)
            local on_t = table.concat(AV.stat_auras("T1"), "; ")
            assert.falsy(on_t:find("acc ", 1, true), on_t)
        end)
    end)

    it("item 10: a skill attack's roll (Wild Strike) is a journal line, before its damage", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        local AV = board("player2")
        AV.install("player2")
        Combat._die_override = 15
        local got = nil
        APSkills.use_skill("M", "Wild Strike", { "E" }, function(r)
            got = r
        end)
        Combat._die_override = nil
        assert.is_table(got, "PRECONDITION: the skill resolved")
        local ev = AV.journal_events("player2")
        local all = table.concat(ev, "\n")
        local roll, dmg = nil, nil
        for i, s in ipairs(ev) do
            if s:find("attacks", 1, true) and s:find("d20=15", 1, true) then
                roll = roll or i
            end
            if s:find("(Boneclaw Raider) 12 -> ", 1, true) then
                dmg = dmg or i
            end
        end
        -- catches: no d20 line for a skill attack (live11 #39: two Wild Strikes, no roll in the events)
        assert.is_number(roll, all)
        assert.is_number(dmg, all)
        assert.is_true(roll < dmg, all)
        -- one line per attack (a plain attack's on_attack_result line is not added beside it)
        local n = 0
        for _, s in ipairs(ev) do
            if s:find("d20=", 1, true) then
                n = n + 1
            end
        end
        assert.are.equal(1, n, all)
    end)

    it("item 10: a plain attack still has exactly one roll line", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        State.round = 2
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        State.initiative = "player1"
        local AV = board("player2")
        AV.install("player2")
        local res = Actions.begin_activation("M")
        assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
        Combat._die_override = 15
        Actions.perform_attack("M", "E", "melee")
        Combat._die_override = nil
        local ev = AV.journal_events("player2")
        local n = 0
        for _, s in ipairs(ev) do
            if s:find("d20=", 1, true) then
                n = n + 1
            end
        end
        assert.are.equal(1, n, table.concat(ev, "\n"))
    end)

    -- -------------------------------------------------------------------------------------------------------------
    -- S190 fix round (the review's M1, m1-m3 and items 11 and 12)
    -- -------------------------------------------------------------------------------------------------------------

    local function roll_lines(ev)
        local out = {}
        for _, s in ipairs(ev) do
            if s:find("d20=", 1, true) then
                out[#out + 1] = s
            end
        end
        return out
    end

    describe("item 10 (fix round): the roll lines", function()
        it("a roll noted before a journal reset does not swallow the next attack's line", function()
            card_unit("M", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
            local AV = board("player2")
            AV.install("player2")
            local r = Combat.resolve_attack("M", "E", "melee", 12)
            assert.are.equal(1, #roll_lines(AV.journal_events("player2")), "PRECONDITION: the roll is a line")
            AV.journal_reset()
            -- the same result table at on_attack_result after the reset (the pending roll belongs to the old journal)
            Events.fire("on_attack_result", { attacker_id = "M", target_id = "E", attack_type = "melee", result = r })
            -- catches: the pending roll not cleared by journal_reset (the line rewritten in the discarded journal)
            assert.are.equal(1, #roll_lines(AV.journal_events("player2")))
        end)

        it("Thunderous Devastation's upgrade is the line's result (the line rewritten after the seam)", function()
            card_unit("M", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
            State.round = 2
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            State.active_player = "player1"
            State.initiative = "player1"
            local AV = board("player2")
            AV.install("player2")
            local die = nil
            for k = 1, 19 do
                local pr = Combat.preview_attack("M", "E", "melee", k)
                if not die and pr and pr.result_type == "graze" then
                    die = k
                end
            end
            assert.is_number(die, "PRECONDITION: a graze face")
            local res = Actions.begin_activation("M")
            assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
            table.insert(State.players.player1.hand, "Thunderous Devastation")
            Spells.play_spell("player1", "Thunderous Devastation", { "M" })
            Combat._die_override = die
            Actions.perform_attack("M", "E", "melee")
            Combat._die_override = nil
            local rl = roll_lines(AV.journal_events("player2"))
            assert.are.equal(1, #rl, table.concat(rl, "\n"))
            -- catches: the line kept the result as scored ("graze") after the seam made it a hit
            assert.truthy(rl[1]:find(", hit$"), rl[1])
        end)

        it("round 2 (N4): after Events.reset with no reinstall, a scored attack adds no journal line", function()
            card_unit("M", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
            local AV = board("player2")
            AV.install("player2")
            Combat.resolve_attack("M", "E", "melee", 12)
            local n0 = #AV.J.lines
            assert.is_true(n0 >= 1, "PRECONDITION: the wrapper journals while the journal's observers are live")
            Events.reset()
            Combat.resolve_attack("M", "E", "melee", 12)
            -- catches: the wrapper writing into a journal whose observers are gone (a new game, no reinstall)
            assert.are.equal(n0, #AV.J.lines)
        end)

        it("a preview (the bot's sweeps of the 20 faces) is no journal line", function()
            card_unit("M", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
            local AV = board("player2")
            AV.install("player2")
            for k = 1, 20 do
                Combat.preview_attack("M", "E", "melee", k)
            end
            -- catches: the preview guard dropped (20 false roll lines)
            assert.are.equal(0, #roll_lines(AV.journal_events("player2")))
        end)

        it(
            "a retaliation reads 'retaliation', an engagement free hit 'free hit' (the engine's own two kinds)",
            function()
                card_unit("M", "player1", { 0, 1, 0 }, MAULER)
                card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
                local AV = board("player1")
                AV.install("player1")
                Combat._die_override = 12
                Combat.resolve_retaliation("E", "M", function() end, "free_hit")
                Combat._die_override = 12
                Combat.resolve_retaliation("E", "M", function() end, "retaliation")
                Combat._die_override = nil
                local rl = roll_lines(AV.journal_events("player1"))
                assert.are.equal(2, #rl, table.concat(rl, "\n"))
                -- catches: every opts.retaliation attack labelled "retaliation" (the engine's free hit is a "free hit")
                assert.truthy(rl[1]:find("(melee, free hit)", 1, true), rl[1])
                assert.truthy(rl[2]:find("(melee, retaliation)", 1, true), rl[2])
            end
        )
    end)

    describe("item 12: the seat's own total at the win total and one own defeat below it", function()
        local RELIC = "Veilpiercer"

        local function race_at(mastery, carriers)
            for i = 1, carriers do
                card_unit("C" .. i, "player1", { -6 + 3 * i, 1, 0 }, MAULER)
                State.units["C" .. i].attachments = { RELIC }
            end
            card_unit("M", "player1", { 0, 1, -6 }, MAULER)
            card_unit("E", "player2", { 0, 1, 14 }, RAIDER)
            State.players.player1.mastery = mastery
            State.players.player2.mastery = 17
            local AV = board("player1")
            return AV, AV.race("player1", ids(), {})
        end

        it("at 42 with a carrier: its own !!! line, the figures the CARRIERS entry has", function()
            local AV, rc = race_at(42, 1)
            local c = rc.opp.carriers[1]
            assert.is_table(c, "PRECONDITION: the seat's own carrier in CARRIERS")
            assert.truthy(c.text:find("you -10 (42 -> 32, below 40)", 1, true), c.text)
            local t = rc.me.own_loss and rc.me.own_loss.text
            assert.is_string(t)
            -- S278 (faults7 gap 45): the enemy's total follows
            assert.are.equal(
                "!!! YOUR 42 IS NOT SAFE: "
                    .. AV.code("C1")
                    .. " carries a relic; its defeat costs you 10 (42 -> 32, "
                    .. "below 40); the enemy has "
                    .. tostring(rc.opp.mastery),
                t
            )
            -- distinct from the enemy-win line
            assert.falsy(t:find("ONE DEFEAT", 1, true))
        end)

        it("at exactly 40 a carrier's defeat takes the seat below; at 50 it does not (50 -> 40)", function()
            local _, rc = race_at(40, 1)
            assert.truthy(rc.me.own_loss and rc.me.own_loss.text:find("(40 -> 30, below 40)", 1, true))
            _tts_mock.restore()
            _tts_mock.snapshot()
            State.init()
            State.current_phase = "action"
            local _, rc2 = race_at(50, 1)
            assert.is_nil(rc2.me.own_loss)
        end)

        it("at 42 with no carrier: no line", function()
            local _, rc = race_at(42, 0)
            assert.is_nil(rc.me.own_loss)
        end)

        it("at 38 (below the total already): no line", function()
            local _, rc = race_at(38, 1)
            assert.is_nil(rc.me.own_loss)
        end)

        it("four carriers: three named, then (+1 more)", function()
            local AV, rc = race_at(45, 4)
            local t = rc.me.own_loss and rc.me.own_loss.text
            assert.is_string(t)
            local three = AV.code("C1") .. ", " .. AV.code("C2") .. ", " .. AV.code("C3") .. " (+1 more)"
            local tail = " each carry a relic; the defeat of any one costs you 10 (45 -> 35, below 40)"
            assert.truthy(t:find(three .. tail, 1, true), t)
        end)
    end)

    describe("item 11: a move whose next planned step attacks", function()
        local ARCHER = "Deadeye Archer" -- ranged only, RNG 8, SPD 6
        local AMBUSHER = "Farsight Ambusher" -- Pinpoint, RNG 12
        local SHIELDMAGE = "Akhenzan Shieldmage" -- melee and ranged (RNG 8), no Pinpoint

        -- a tall wall across the line at x = `x` (combat_spec's fixture shape): it blocks line of sight and of effect
        local function wall(x)
            local poly = { { x - 0.1, -3 }, { x + 0.1, -3 }, { x + 0.1, 3 }, { x - 0.1, 3 } }
            Terrain.register_terrain({
                guid = "wall_s190",
                card_name = "Wall",
                position = { x, 0, 0 },
                footprint = Geometry.make_footprint({ poly }, { x, 0 }, 0),
                regions = { { kind = "tall", polygon = poly } },
                skills = {},
            })
        end

        -- o: card, bz (the own unit's z), bx, ex (the enemy's x), to (the landing x), extra (skills), wall_x
        local function check(o)
            card_unit("A", "player1", { 0, 1, 0 }, o.card or ARCHER, nil, o.extra)
            card_unit("B", "player1", { o.bx or 5, 1, o.bz or 0 }, MAULER)
            card_unit("E", "player2", { o.ex or 9, 1, 0 }, RAIDER)
            if o.wall_x then
                wall(o.wall_x)
            end
            State.current_activation = { unit_id = "A", ap_remaining = 2, ap = 2 }
            local AV = board("player1")
            local q = AV.query({
                op = "check_move",
                unit = AV.code("A"),
                target = { o.to or 2, 0 },
                name = AV.code("E"),
            })
            if Terrain.reset then
                Terrain.reset()
            end
            assert.is_true(q.valid, "PRECONDITION: a legal move: " .. tostring(q.reason))
            return AV, AV.stop_texts(q.stops or {})
        end

        it("an own unit on the line from the landing: the move stops, the blocker named", function()
            local AV, txt = check({})
            -- catches: no word before the move that the attack after it has no line of sight (live11)
            assert.truthy(txt:find("no line of sight from there to " .. AV.code("E"), 1, true), txt)
            assert.truthy(txt:find("your own " .. AV.code("B") .. " (Cabra Mauler) on the line", 1, true), txt)
            assert.falsy(txt:find("also on the line", 1, true), txt)
        end)

        it("the line clear from the landing: no such stop (the control)", function()
            local _, txt = check({ bz = 4 })
            assert.falsy(txt:find("no line of sight", 1, true), txt)
        end)

        it("round 2 (N3): terrain on the line too: every blocker named, not only the own unit", function()
            local AV, txt = check({ wall_x = 7 })
            assert.truthy(txt:find("your own " .. AV.code("B") .. " (Cabra Mauler) on the line", 1, true), txt)
            -- catches: only the own unit named, so moving it would still leave the attack refused
            assert.truthy(txt:find("also on the line: Wall", 1, true), txt)
        end)

        it("round 2 (N2): a Pinpoint shooter (it sees past units): no stop for an own unit, terrain too", function()
            assert.truthy(
                (function()
                    for _, s in ipairs(CARD_DB[AMBUSHER].skills or {}) do
                        if s.name == "Pinpoint" then
                            return true
                        end
                    end
                end)(),
                "PRECONDITION: Pinpoint"
            )
            -- the wall refuses the shot (no line of sight), an own unit stands on the centre line
            local _, txt = check({ card = AMBUSHER, wall_x = 7 })
            -- catches: the own unit named as the reason for a shooter that traces past units
            assert.falsy(txt:find("no line of sight", 1, true), txt)
        end)

        it("round 2 (N1): a unit that can melee and shoot, in melee reach from the landing: no stop", function()
            -- (no card both shoots and has Reach: Reach 3 is added to a Shieldmage here, so its melee reaches past
            -- the own unit standing between it and the target)
            local AV, txt = check({
                card = SHIELDMAGE,
                extra = { { name = "Reach", level = 3 } },
                bx = 3.6,
                ex = 5.2,
            })
            local okm = AV.attack_ok_from("A", "E", { 2, 1.1, 0 }, "melee")
            local okr, why = AV.attack_ok_from("A", "E", { 2, 1.1, 0 }, "ranged")
            assert.is_true(okm, "PRECONDITION: the melee attack passes from the landing")
            assert.is_false(okr, "PRECONDITION: the shot is refused")
            assert.are.equal("no line of sight", why)
            -- catches: a stop for the shot when the planned attack can be the melee one
            assert.falsy(txt:find("no line of sight", 1, true), txt)
        end)
    end)
end)
