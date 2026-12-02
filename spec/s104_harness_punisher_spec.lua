-- S104: the match harness's scripted "punisher" seat and its per-seat
-- positional counters (scripts/bot_match/punisher.lua, game.lua install_probe).
--
-- The punisher plays "group, wait, punish" on top of a Normal seat; the
-- counters (lone_commits, fed, short_moves, ...) show per game how often a
-- seat commits a unit alone. This file proves: a punisher-vs-Hard game always
-- reaches an outcome; every counter is an integer for both seats; the lone
-- predicate books a known lone charge and not a grouped advance; and the
-- punisher's own decisions are the ones it claims.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local COUNTERS = {
    "activations",
    "lone_commits",
    "carrier_lone",
    "seeker_lone",
    "units_lost",
    "carriers_lost",
    "seekers_lost",
    "fed",
    "charges",
    "ranged_charges",
    "ranged_shots",
    "shots_from_contact",
    "idle_activations",
    "moves",
    "short_moves",
    "backtrack",
    "reinforcements",
    "home_deploys",
    "stationary_home",
    "bids_made",
    "bids_passed",
    "bid_cost",
    "spells_action",
    "echo_unspent_end",
    "hand_end",
}

local function is_int(v)
    return type(v) == "number" and v == math.floor(v) and v >= 0
end

local function assert_counters(probe, where)
    for _, pk in ipairs({ "player1", "player2" }) do
        local s = probe[pk]
        assert.is_table(s, where .. " " .. pk)
        for _, k in ipairs(COUNTERS) do
            assert.is_true(is_int(s[k]), where .. " " .. pk .. "." .. k .. " = " .. tostring(s[k]))
        end
        assert.is_table(s.claims_by_round)
        for i, n in ipairs(s.claims_by_round) do
            assert.is_true(is_int(n), where .. " claims_by_round[" .. i .. "]")
        end
    end
end

describe("S104 harness punisher and counters", function()
    before_each(function()
        _tts_mock.snapshot()
    end)

    after_each(function()
        if State then
            State.bot_players = {}
            State.pending_decision = nil
        end
        _tts_mock.restore()
    end)

    describe("punisher vs Hard, real games", function()
        local PAIRS = {
            { "sigrith", "thundersteps" },
            { "griza", "liena" },
            { "auric", "morrida" },
        }
        for pi, pair in ipairs(PAIRS) do
            for seed = 1, 4 do
                it(("%s:punisher vs %s:hard, seed %d, reaches an outcome"):format(pair[1], pair[2], seed), function()
                    -- The punisher alternates seats across the pairs.
                    local pun = { seeker = pair[1], level = "punisher" }
                    local hard = { seeker = pair[2], level = "hard" }
                    local p1, p2 = pun, hard
                    if pi % 2 == 0 then
                        p1, p2 = hard, pun
                    end
                    -- S118 (item 0, the intermittent failure): the harness's
                    -- 60 s deadline is read with os.clock, which on Windows
                    -- (the MSVC CRT) is WALL time since the process started,
                    -- not CPU time. Measured alone, sigrith vs thundersteps
                    -- seeds 2 and 3 take 39 s and 34 s; under --shuffle or a
                    -- second process on the machine they crossed 60 s and
                    -- ended "timeout". This example asks whether a game
                    -- reaches an outcome, not how fast: its deadline is the
                    -- infinite-loop guard only.
                    local r = Game.play_one({ seed = seed, p1 = p1, p2 = p2, deadline_s = 600 })
                    assert.is_true(
                        r.outcome == "win" or r.outcome == "capped",
                        tostring(r.outcome) .. " " .. tostring(r.reason)
                    )
                    assert.are.equal(0, r.tick_errors)
                    assert.are.equal(0, r.probe_faults)
                    assert.is_table(r.punisher)
                    assert.are.equal(0, r.punisher.faults, tostring(r.punisher.last_fault))
                    assert.is_true(r.punisher.reordered > 0, "the punisher answered something")
                    -- The punisher seat runs a NORMAL bot underneath.
                    local ps = (p1 == pun) and r.p1 or r.p2
                    assert.are.equal("normal", ps.level)
                    assert.are.equal("punisher", ps.policy)
                    assert.is_true(r.levels_applied)
                    assert_counters(r.probe, "seed " .. seed)
                    assert.is_true(r.probe.player1.activations > 0 and r.probe.player2.activations > 0)
                    -- The row survives the worker's JSON encoder.
                    assert.is_truthy(Game.json(r):find('"lone_commits":', 1, true))
                end)
            end
        end

        it("a bot-vs-bot game carries the same counters (no punisher in the row)", function()
            local r = Game.play_one({
                seed = 2,
                p1 = { seeker = "vorendal", level = "hard" },
                p2 = { seeker = "londriel", level = "normal" },
                max_rounds = 3,
            })
            assert.is_true(r.outcome == "win" or r.outcome == "capped", tostring(r.outcome))
            assert.is_nil(r.punisher)
            assert.is_nil(r.p1.policy)
            assert_counters(r.probe, "bot vs bot")
            -- The older fields agree with their S104 aliases.
            for _, pk in ipairs({ "player1", "player2" }) do
                local s = r.probe[pk]
                assert.are.equal(s.lost, s.units_lost)
                assert.are.equal(s.seeker_lost, s.seekers_lost)
                assert.are.equal(s.carrier_lost, s.carriers_lost)
            end
            -- Bot.answers and Bot._act are the engine's own again.
            assert.is_nil(r._probe_tap)
        end)
    end)

    describe("the lone predicate on a constructed board", function()
        local res, restore, finish

        local function unit(id, owner, x, z, extra)
            local u = {
                unit_id = id,
                owner = owner,
                card_name = "Armored Revenant",
                position = { x, 1, z },
                stats = { hp = 10, spd = 6, rng = 0, acc = 3, def = 3 },
                health = 10,
                max_health = 10,
            }
            for k, v in pairs(extra or {}) do
                u[k] = v
            end
            State.add_test_unit(u)
            State.units[id].base_radius = 0.75
            State.units[id].position = { x, 1, z }
        end

        before_each(function()
            -- A booted engine on the harness world, no game played.
            Game.play_one({ seed = 1, p1 = { seeker = "sigrith" }, p2 = { seeker = "auric" }, max_ticks = 0 })
            State.units = {}
            State.round = 2
            State.current_phase = "action"
            res = { probe = nil }
            restore, finish = Game.install_probe(res)
        end)

        after_each(function()
            if restore then
                restore()
            end
        end)

        local function charge(id, from, to)
            local tap = res._probe_tap
            tap("on_activation_start", { unit_id = id })
            State.units[id].position = { to[1], 1, to[2] }
            tap("on_move_resolved", {
                unit_id = id,
                origin = { from[1], 1, from[2] },
                destination = { to[1], 1, to[2] },
                charge = true,
            })
            tap("on_activation_end", { unit_id = id })
        end

        local function move(id, from, to)
            local tap = res._probe_tap
            tap("on_activation_start", { unit_id = id })
            State.units[id].position = { to[1], 1, to[2] }
            tap("on_move_resolved", {
                unit_id = id,
                origin = { from[1], 1, from[2] },
                destination = { to[1], 1, to[2] },
            })
            tap("on_activation_end", { unit_id = id })
        end

        it("a charge into two enemies with no ally within 6 inches is a lone commit (and fed when it dies)", function()
            unit("a1", "player1", 0, 0)
            unit("a2", "player1", -9, 0) -- 7.5" rim from the landing point
            unit("e1", "player2", 11.6, 0) -- in contact at the landing
            unit("e2", "player2", 10, 3) -- 1.5" rim
            charge("a1", { 0, 0 }, { 10, 0 })
            local s = res.probe.player1
            assert.are.equal(1, s.lone_commits)
            assert.are.equal(1, s.charges)
            assert.are.equal(0, s.carrier_lone)
            assert.are.equal(0, res.probe.player2.lone_commits)
            -- Defeated in the same round: fed.
            res._probe_tap("on_unit_defeated", {
                unit_id = "a1",
                owner = "player1",
                card_name = "Armored Revenant",
                killer_owner = "player2",
            })
            assert.are.equal(1, s.fed)
            assert.are.equal(1, s.units_lost)
        end)

        it("the same charge with an ally 4 inches behind is not lone", function()
            unit("a1", "player1", 0, 0)
            unit("a2", "player1", 6, 0) -- 2.5" rim from the landing point
            unit("e1", "player2", 11.6, 0)
            unit("e2", "player2", 10, 3)
            charge("a1", { 0, 0 }, { 10, 0 })
            assert.are.equal(0, res.probe.player1.lone_commits)
            res._probe_tap("on_unit_defeated", { unit_id = "a1", owner = "player1", card_name = "Armored Revenant" })
            assert.are.equal(0, res.probe.player1.fed)
        end)

        it("a grouped advance into enemy reach is not lone; the same move made alone is", function()
            -- Three unactivated SPD-6 enemies 4-5" (rim) away: inside their charge reach.
            unit("e1", "player2", 16, 0)
            unit("e2", "player2", 15.5, 3)
            unit("e3", "player2", 15.5, -3)
            unit("a1", "player1", 0, 0)
            unit("a2", "player1", 7, 1.5) -- 1.5" rim from a1's destination
            move("a1", { 0, 0 }, { 9, 0 })
            local s = res.probe.player1
            assert.are.equal(0, s.lone_commits)
            assert.are.equal(0, s.lone_commits_strict)
            -- a2 now walks off: the next advance by a1 is alone.
            State.units.a2.position = { -10, 1, 0 }
            move("a1", { 9, 0 }, { 10, 0 })
            assert.are.equal(1, s.lone_commits)
            assert.are.equal(1, s.lone_commits_strict)
            -- Exhausted enemies cannot charge THIS round: the strict counter
            -- drops it; the re-derived one still counts three enemies in all.
            for _, id in ipairs({ "e1", "e2", "e3" }) do
                State.units[id].exhausted = true
            end
            move("a1", { 10, 0 }, { 10.6, 0 })
            assert.are.equal(1, s.lone_commits_strict)
            assert.are.equal(2, s.lone_commits)
        end)

        it("kills_on_lone and first_blood_round are booked on the killer's seat", function()
            unit("a1", "player1", 0, 0)
            unit("e1", "player2", 11.6, 0)
            unit("e2", "player2", 10, 3)
            unit("e3", "player2", -20, -20)
            -- player2 draws first blood on a unit that never committed (round 2).
            res._probe_tap("on_unit_defeated", {
                unit_id = "e3x",
                owner = "player1",
                card_name = "Armored Revenant",
                killer_owner = "player2",
            })
            charge("a1", { 0, 0 }, { 10, 0 })
            State.round = 3
            charge("a1", { 10, 0 }, { 10.2, 0.4 })
            res._probe_tap("on_unit_defeated", {
                unit_id = "a1",
                owner = "player1",
                card_name = "Armored Revenant",
                killer_owner = "player2",
            })
            assert.are.equal(1, res.probe.player1.fed)
            assert.are.equal(1, res.probe.player2.kills_on_lone)
            assert.are.equal(2, res.probe.player2.first_blood_round)
            assert.are.equal(0, res.probe.player1.first_blood_round)
            -- A death with no enemy killer (killer_owner = the victim's own
            -- seat, or none) feeds but punishes nobody.
            State.units.a1 = nil
            unit("b1", "player1", 0, 0)
            charge("b1", { 0, 0 }, { 10, -0.4 })
            res._probe_tap("on_unit_defeated", { unit_id = "b1", owner = "player1", card_name = "Armored Revenant" })
            assert.are.equal(2, res.probe.player1.fed)
            assert.are.equal(1, res.probe.player2.kills_on_lone)
        end)

        it("a unit that never moved is not a commit, however alone it stands", function()
            unit("a1", "player1", 10, 0)
            unit("e1", "player2", 11.6, 0)
            unit("e2", "player2", 10, 3)
            local tap = res._probe_tap
            tap("on_activation_start", { unit_id = "a1" })
            tap("on_activation_end", { unit_id = "a1" })
            local s = res.probe.player1
            assert.are.equal(0, s.lone_commits)
            assert.are.equal(1, s.activations)
            assert.are.equal(1, s.idle_activations, "no action, not on a husk")
        end)

        it("short moves, backtracks and a dense claims row", function()
            unit("a1", "player1", 0, 0)
            unit("a2", "player1", 0, 3)
            local tap = res._probe_tap
            tap("on_activation_start", { unit_id = "a1" })
            -- 2" of SPD 6: short. Then 2" back: a backtrack.
            tap("on_move_resolved", { unit_id = "a1", origin = { 0, 1, 0 }, destination = { 2, 1, 0 } })
            State.units.a1.position = { 2, 1, 0 }
            tap("on_move_resolved", { unit_id = "a1", origin = { 2, 1, 0 }, destination = { 0.5, 1, 0 } })
            State.units.a1.position = { 0.5, 1, 0 }
            tap("on_activation_end", { unit_id = "a1" })
            tap("on_relic_claimed", { unit_id = "a2", owner = "player1" })
            finish()
            local s = res.probe.player1
            assert.are.equal(2, s.moves)
            assert.are.equal(2, s.short_moves)
            assert.are.equal(1, s.backtrack)
            assert.are.equal(0, s.idle_activations)
            assert.are.same({ 0, 1 }, s.claims_by_round)
        end)
    end)

    -- -----------------------------------------------------------------------
    -- The re-derived lone_commits, against the hand-played games
    -- (docs/progress/phase_3l_games.md). Every unit is a REAL CARD_DB row
    -- (stats through Bridge._map_card_stats, printed skills registered, relics
    -- equipped); every base 0.75" (explicit). Positions the notes give are
    -- used as written; the rest are PLACED to match the note's distances and
    -- say so. The bot is player2 in every board.
    -- -----------------------------------------------------------------------
    describe("lone_commits on boards from the hand games", function()
        local res, restore

        local function card_unit(id, owner, card_name, x, z, opts)
            opts = opts or {}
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
                position = { x, 1, z },
                stats = stats,
                skills = skills,
                max_health = stats.hp,
                health = opts.health or stats.hp,
                exhausted = opts.exhausted or false,
                base_radius = 0.75,
            })
            EffectRegistry.register_unit_skills(id)
            for _, att in ipairs(opts.attachments or {}) do
                local ok, why = EffectRegistry.equip_attachment(id, att)
                assert(ok, "fixture: cannot equip " .. att .. ": " .. tostring(why))
            end
            return id
        end

        before_each(function()
            Game.play_one({ seed = 1, p1 = { seeker = "sigrith" }, p2 = { seeker = "auric" }, max_ticks = 0 })
            State.units = {}
            State.husks = {}
            Engagement.reset()
            EffectRegistry.reset()
            State.round = 2
            State.current_phase = "action"
            res = { probe = nil }
            restore = Game.install_probe(res)
        end)

        after_each(function()
            if restore then
                restore()
            end
        end)

        ---One activation of `id` along `path` ({x, z} points); `charge` marks
        ---the last leg a charge. The engine exhausts the unit at the start.
        local function commit(id, path, charge)
            local tap = res._probe_tap
            tap("on_activation_start", { unit_id = id })
            State.units[id].exhausted = true
            for i = 2, #path do
                local a, b = path[i - 1], path[i]
                State.units[id].position = { b[1], 1, b[2] }
                tap("on_move_resolved", {
                    unit_id = id,
                    origin = { a[1], 1, a[2] },
                    destination = { b[1], 1, b[2] },
                    charge = (charge and i == #path) or nil,
                })
            end
            tap("on_activation_end", { unit_id = id })
            return res.probe[State.units[id].owner]
        end

        local function detail(id)
            local _, d = Game.K.lone_at(id)
            return d
        end

        it("game 3 R3 (F10): the relic Berserker's 16-inch run to (1.1, 7.1) into seven units", function()
            card_unit("bers", "player2", "Bloodfrenzy Berserker", -12.4, -1.4, {
                health = 10,
                attachments = { "Everkeep Reliquary" },
            })
            card_unit("totem", "player2", "Primal Totem", -11.5, 11.5)
            card_unit("thun", "player2", "Thundersteps", -14, -6) -- PLACED: "by husk_2", ~20" away
            -- The human's seven (positions PLACED around the note's "middle of my units").
            card_unit("rev", "player1", "Armored Revenant", 7.4, 2.6)
            card_unit("xbow", "player1", "Citadel Crossbowman", 5.6, 2.2)
            card_unit("kn", "player1", "Knight of Astaris", 8.4, 10.3)
            card_unit("sig", "player1", "Sigrith Andravos", 12.2, 1.2)
            card_unit("pr1", "player1", "Valcarist Priest", 6.4, -1.9)
            card_unit("pr2", "player1", "Valcarist Priest", 6.3, 0.6)
            local s = commit("bers", { { -12.4, -1.4 }, { -4.5, 3.6 }, { 1.1, 7.1 } })
            local d = detail("bers")
            assert.are.equal(1, s.lone_commits, ("now %d all %d ally %.1f"):format(d.now, d.all, d.ally))
            assert.are.equal(1, s.carrier_lone)
            assert.is_true(d.now >= 4)
            -- The strict cut missed it (nobody within 3", reach read as SPD).
            assert.are.equal(0, s.lone_commits_strict)
        end)

        it("game 4 R2 (F20): Crossbowman 4's 12-inch charge to (-8.5, 0.5) into six units", function()
            card_unit("x4", "player2", "Citadel Crossbowman", 1.7, 5.9)
            card_unit("x2", "player2", "Citadel Crossbowman", 2.3, 4.1) -- 9.9" rim from the landing
            card_unit("x3", "player2", "Citadel Crossbowman", 4.6, 5.5)
            card_unit("sigb", "player2", "Sigrith Andravos", 6.3, 6.0)
            card_unit("revb", "player2", "Armored Revenant", 4.4, 9.2)
            -- The human's six (PLACED, as spec/s104_positional_foundations_spec.lua board b).
            card_unit("mau", "player1", "Cabra Mauler", -10.3, -0.4)
            card_unit("ts", "player1", "Thundersteps", -12.0, 3.0)
            card_unit("b1", "player1", "Tarok Beast", -11.0, -4.0)
            card_unit("b2", "player1", "Tarok Beast", -13.5, 0.5)
            card_unit("raid", "player1", "Boneclaw Raider", -9.0, -6.0)
            card_unit("tot", "player1", "Primal Totem", -14.0, -3.0)
            local s = commit("x4", { { 1.7, 5.9 }, { -8.5, 0.5 } }, true)
            assert.are.equal(1, s.lone_commits)
            assert.are.equal(1, s.charges)
            assert.are.equal(1, s.ranged_charges)
            assert.is_true(detail("x4").now >= 5)
        end)

        it(
            "game 5 R4 (F12): Kar-Mamok (Seeker, relic) walks 12 inches to (9.7, 1.8), base contact, no attack",
            function()
                card_unit("kar", "player2", "Kar-Mamok", -1.9, 4.8, { attachments = { "Guardian's Aegis" } })
                card_unit("sen", "player2", "Arcane Sentinel", -13.9, 12.7, { exhausted = true })
                card_unit("res", "player2", "Reckless Researcher", -8.0, -6.0, { exhausted = true, health = 6 })
                -- PLACED: Sigrith and the Priest in base contact; Commander unactivated, three spent.
                card_unit("sig", "player1", "Sigrith Andravos", 11.6, 1.0)
                card_unit("pri", "player1", "Valcarist Priest", 8.6, 0.0)
                card_unit("cmd", "player1", "Warfront Commander", 12.0, 4.5)
                card_unit("rev", "player1", "Armored Revenant", 13.0, -1.5, { exhausted = true })
                card_unit("xb", "player1", "Citadel Crossbowman", 7.0, -3.0, { exhausted = true })
                card_unit("kn", "player1", "Knight of Astaris", 6.0, 3.5, { exhausted = true })
                local s = commit("kar", { { -1.9, 4.8 }, { 4.0, 3.3 }, { 9.7, 1.8 } })
                assert.are.equal(1, s.lone_commits)
                assert.are.equal(1, s.seeker_lone)
                assert.are.equal(1, s.carrier_lone)
                assert.are.equal(3, detail("kar").now)
                assert.are.equal(1, s.lone_commits_strict) -- 2 enemies within 3": the strict cut saw this one
            end
        )

        it("game 3 R2 (F4): Tarok Beast 4 charges 16 inches onto the Revenant beside the Knight and Priest", function()
            card_unit("beast", "player2", "Tarok Beast", -9, 2)
            card_unit("bers", "player2", "Bloodfrenzy Berserker", -12, -1) -- PLACED: by husk_4, 17" centre
            card_unit("thun", "player2", "Thundersteps", -14, 10)
            card_unit("rev", "player1", "Armored Revenant", 6, -6)
            card_unit("kn", "player1", "Knight of Astaris", 8, -4)
            card_unit("pri", "player1", "Valcarist Priest", 7.5, -8.5)
            card_unit("sig", "player1", "Sigrith Andravos", 11, -7)
            local s = commit("beast", { { -9, 2 }, { 4.6, -5.2 } }, true)
            assert.are.equal(1, s.lone_commits)
            assert.is_true(detail("beast").ally > 15, tostring(detail("beast").ally))
        end)

        it("game 3 R4 (F12): Thundersteps (Seeker, relic) runs to (-0.5, 1.9), Muq'Tovor 9 inches behind", function()
            card_unit("ts", "player2", "Thundersteps", -10, 7, { attachments = { "Helm of Wrath" } })
            card_unit("muq", "player2", "Muq'Tovor, Bodybreaker", -8, 6.5) -- 8.8" centre, 7.3" rim
            -- PLACED: the Crossbowman 6", a fresh Revenant 8"; four of mine still to activate.
            card_unit("xb", "player1", "Citadel Crossbowman", 5.0, -0.5)
            card_unit("rev", "player1", "Armored Revenant", 7.3, 2.5)
            card_unit("kn", "player1", "Knight of Astaris", 8.0, -3.0)
            card_unit("her", "player1", "Herald of Salvation", 6.0, 6.0)
            card_unit("rev2", "player1", "Armored Revenant", 9.0, 0.0, { exhausted = true })
            local s = commit("ts", { { -10, 7 }, { -5, 4.5 }, { -0.5, 1.9 } })
            assert.are.equal(1, s.lone_commits)
            assert.are.equal(1, s.seeker_lone)
            assert.is_true(detail("ts").now >= 4)
        end)

        it("game 5 R2 (F4): the Uncaged Experiment charges 9 inches onto the Revenant, nearest ally 14", function()
            card_unit("exp", "player2", "Uncaged Experiment", -0.5, -3)
            card_unit("kar", "player2", "Kar-Mamok", -7, -1) -- PLACED: 13.7" from the landing
            card_unit("rev", "player1", "Armored Revenant", 8, -6)
            card_unit("sig", "player1", "Sigrith Andravos", 10, -4.5)
            card_unit("cmd", "player1", "Warfront Commander", 9.5, -8)
            card_unit("xb", "player1", "Citadel Crossbowman", 11, -7)
            local s = commit("exp", { { -0.5, -3 }, { 6.5, -5.3 } }, true)
            assert.are.equal(1, s.lone_commits)
            assert.are.equal(4, detail("exp").now)
        end)

        it("helper A game 1 R2: the Prowler runs 13 inches to husk_4 (-12.5, 2.9), 6-9 inches from three", function()
            card_unit("prow", "player2", "Duskwood Prowler", -1.7, 9.2)
            card_unit("dead", "player2", "Dead-at-Arms", 0.2, 7.3) -- 13.4" from the end point
            card_unit("vor", "player2", "Vorendal, the Dreadheart", 7.7, 5.8)
            card_unit("aur", "player1", "Auric Evenhand", -11.7, -4.5)
            card_unit("ex", "player1", "Truestone Exemplar", -13.9, -5.4)
            card_unit("mau", "player1", "Cabra Mauler", -7, -1)
            local s = commit("prow", { { -1.7, 9.2 }, { -7.1, 6.0 }, { -12.5, 2.9 } })
            assert.are.equal(1, s.lone_commits)
            assert.are.equal(3, detail("prow").now)
            assert.are.equal(0, s.lone_commits_strict)
        end)

        it(
            "helper B game 1 R2: the Artillerist walks 12 inches to (-4.4, 5.3), nearest ally 7 inches (centre)",
            function()
                card_unit("art", "player2", "Conclave Artillerist", 7.0, 6.7)
                card_unit("pri7", "player2", "Valcarist Priest", 2.6, 5.3) -- 7.0" centre = 5.5" rim
                card_unit("lon", "player2", "Londriel, Spellwarden", 10.5, 12.9)
                -- PLACED: two Tragedies inside their charge; Griza beyond hers.
                -- S129 amendment (engine S128): Griza stood at (-13, -6), just
                -- outside a 12" charge; the charge reach is now 2 x SPD + melee
                -- reach (July 2026 rulebook p22 CHARGE step 2: "... and is able
                -- to get in melee reach with 2x [SPD]."), so she stands at
                -- (-14, -7), beyond hers as the board intends.
                card_unit("tr5", "player1", "Tragedy of the Wronged", -14, 0)
                card_unit("tr8", "player1", "Tragedy of the Wronged", -13, -2)
                card_unit("gri", "player1", "Griza, Lingering Wound", -14, -7)
                local s = commit("art", { { 7.0, 6.7 }, { 1.3, 6.0 }, { -4.4, 5.3 } })
                assert.are.equal(1, s.lone_commits)
                assert.are.equal(2, detail("art").now)
                -- The ally threshold is 5" rim BECAUSE of this case: at 6" it would not count.
                assert.is_true(detail("art").ally > 5 and detail("art").ally < 6)
                -- And an ally 4.9" (rim) away makes the same walk grouped.
                State.units.pri7.position = { 1.6, 1, 5.3 }
                commit("art", { { -4.0, 5.3 }, { -4.4, 5.3 } })
                assert.are.equal(1, res.probe.player2.lone_commits)
            end
        )

        it("helper A game 1 R3: Archer_10 walks two moves to (-0.3, -3.4), 5.9 inches from the Exemplar", function()
            card_unit("arch", "player2", "Deadeye Archer", 8.5, -8.5)
            card_unit("arch8", "player2", "Deadeye Archer", -9, 11) -- by husk_2 (PLACED)
            card_unit("disc", "player2", "Disciple of Anush-Vah", 9, -11) -- by husk_1 (PLACED)
            card_unit("ex", "player1", "Truestone Exemplar", -6.1, -4.6)
            card_unit("aur", "player1", "Auric Evenhand", -8.5, -5.0)
            card_unit("mau", "player1", "Cabra Mauler", -7.0, -1.5, { health = 2 })
            local s = commit("arch", { { 8.5, -8.5 }, { 4.1, -6.0 }, { -0.3, -3.4 } })
            assert.are.equal(1, s.lone_commits)
            assert.are.equal(3, detail("arch").now)
        end)

        it("NOT lone: the punisher's own grouped advance into the same reach (an ally within 5 inches)", function()
            card_unit("m1", "player2", "Cabra Mauler", 10, 0)
            card_unit("m2", "player2", "Cabra Mauler", 10, 3)
            card_unit("m3", "player2", "Cabra Mauler", 10, -3)
            card_unit("rev", "player1", "Armored Revenant", -4, 0)
            card_unit("kn", "player1", "Knight of Astaris", -3, 2.5)
            card_unit("pri", "player1", "Valcarist Priest", -6, 1)
            -- Front first (an ally 3.2" rim behind it), then the rest close up.
            assert.are.equal(0, commit("rev", { { -4, 0 }, { 1, 0 } }).lone_commits)
            assert.are.equal(0, commit("kn", { { -3, 2.5 }, { 1.0, 2.6 } }).lone_commits)
            local s = commit("pri", { { -6, 1 }, { -1.5, 1.5 } })
            assert.are.equal(0, s.lone_commits)
            assert.is_true(detail("rev").now >= 2, "the point IS inside their reach")
        end)

        it("NOT lone: one enemy that can still act and one spent is not a threat of two", function()
            card_unit("m1", "player2", "Cabra Mauler", 10, 0)
            card_unit("m2", "player2", "Cabra Mauler", 10, 3, { exhausted = true })
            card_unit("rev", "player1", "Armored Revenant", -4, 0)
            local s = commit("rev", { { -4, 0 }, { 1, 0 } })
            assert.are.equal(0, s.lone_commits)
            local d = detail("rev")
            assert.are.equal(1, d.now)
            assert.are.equal(2, d.all)
        end)
    end)

    describe("the punisher's policy reads", function()
        local P = Game.Punisher

        local function card_unit(id, owner, card_name, x, z, opts)
            opts = opts or {}
            local card = CARD_DB[card_name]
            local stats = Bridge._map_card_stats(card)
            local skills = {}
            for _, s in ipairs(card.skills or {}) do
                table.insert(skills, { name = s.name, level = s.level })
            end
            State.add_test_unit({
                unit_id = id,
                owner = owner,
                card_name = card_name,
                position = { x, 1, z },
                stats = stats,
                skills = skills,
                max_health = stats.hp,
                health = opts.health or stats.hp,
                exhausted = opts.exhausted or false,
                base_radius = 0.75,
            })
            EffectRegistry.register_unit_skills(id)
            for _, att in ipairs(opts.attachments or {}) do
                assert(EffectRegistry.equip_attachment(id, att))
            end
        end

        before_each(function()
            Game.play_one({ seed = 1, p1 = { seeker = "sigrith" }, p2 = { seeker = "auric" }, max_ticks = 0 })
            State.units = {}
            State.husks = {}
            Engagement.reset()
            EffectRegistry.reset()
            State.terrain_pieces = {}
            State.round = 2
            State.current_phase = "action"
        end)

        it("focus: an enemy inside the reach of two of my unactivated units, not of one", function()
            card_unit("m1", "player1", "Cabra Mauler", 0, 0)
            card_unit("m2", "player1", "Cabra Mauler", 0, 3)
            card_unit("far", "player1", "Cabra Mauler", -25, 0)
            card_unit("e1", "player2", "Uncaged Experiment", 10, 1) -- 8.5" rim: both charges reach
            card_unit("e2", "player2", "Uncaged Experiment", -12, -12) -- only `far`'s reach
            local f = P.focus_set("player1")
            assert.is_true(f.e1)
            assert.is_nil(f.e2)
            -- Spent units do not count (the active one does).
            State.units.m2.exhausted = true
            assert.is_nil(P.focus_set("player1").e1)
            assert.is_true(P.focus_set("player1", "m2").e1)
        end)

        it("the goal: the nearest husk I am not claiming; one the enemy holds in force is passed over", function()
            card_unit("a", "player1", "Armored Revenant", -10, -10)
            card_unit("b", "player1", "Armored Revenant", -10, -8)
            State.add_test_husk({ husk_id = "h_near", position = { -2, 1, -10 } })
            State.add_test_husk({ husk_id = "h_far", position = { -10, 1, 6 } })
            local _, id = P.goal("player1")
            assert.are.equal("h_near", id)
            -- Two enemies stand by the near husk: +8" for the second one.
            card_unit("e1", "player2", "Cabra Mauler", 0, -10)
            card_unit("e2", "player2", "Cabra Mauler", -1, -12.5)
            _, id = P.goal("player1")
            assert.are.equal("h_far", id)
            -- A unit of mine that can claim the far husk where it stands: taken; the near one is the goal again.
            State.units.b.position = { -10, 1, 4.8 }
            _, id = P.goal("player1")
            assert.are.equal("h_near", id)
            assert.are.equal("h_far", P.claimable_husk("b"))
        end)

        it("advance: a front unit ends within 4 inches of the group and never alone in reach of two", function()
            card_unit("a", "player1", "Armored Revenant", -10, -10)
            card_unit("b", "player1", "Knight of Astaris", -10, -7.5)
            card_unit("c", "player1", "Valcarist Priest", -12.5, -9)
            State.add_test_husk({ husk_id = "h", position = { 4, 1, -10 } })
            local dest = P.advance("a")
            assert.is_table(dest)
            local r = 0.75
            assert.is_true(P.group_at("a", dest, r) >= 1 or P.rim_at(dest, r, "b") <= 4 + 2 * 0.75 * 5 + 1e-6)
            assert.is_true(dest[1] > -10, "it walks toward the husk")
            -- Two unactivated enemy Maulers covering the whole approach: the
            -- unit stays inside the group (2 of mine within 4" of the point).
            card_unit("e1", "player2", "Cabra Mauler", 2, -8)
            card_unit("e2", "player2", "Cabra Mauler", 2, -12)
            P.memo = {}
            dest = P.advance("a")
            P.memo = nil
            if dest then
                assert.is_true(P.danger_ok("a", dest))
            end
        end)

        it(
            "unit order: the focus striker first, then a unit that can claim where it stands, then the movers",
            function()
                card_unit("hold", "player1", "Armored Revenant", -10, 4.8)
                card_unit("mv", "player1", "Knight of Astaris", -12, -10)
                card_unit("s1", "player1", "Cabra Mauler", 0, 0)
                card_unit("s2", "player1", "Cabra Mauler", 0, 3)
                card_unit("e1", "player2", "Uncaged Experiment", 1.9, 0.3, { health = 2 }) -- in contact with s1
                State.add_test_husk({ husk_id = "h", position = { -10, 1, 6 } })
                local order = P.unit_order("player1", { "hold", "mv", "s1", "s2" })
                assert.is_true(order[1] == "s1" or order[1] == "s2", "a focus striker first: " .. tostring(order[1]))
                local pos = {}
                for i, id in ipairs(order) do
                    pos[id] = i
                end
                assert.is_true(pos.hold < pos.mv, "the holder passes before the mover")
            end
        )
    end)

    describe("the punisher's own answers", function()
        it("defers the first activation", function()
            local P = Game.Punisher
            local d = { type = "action_first_activator", player_key = "player1" }
            local base = {
                { value = { first = "player1" }, label = "I go first" },
                { value = { first = "player2" }, label = "defer" },
            }
            local out = P.reorder({ kind = "decision", decision = d, pk = "player1" }, base)
            assert.are.equal("defer", out[1].label)
            assert.are.equal(2, #out, "nothing dropped")
        end)

        it("has no opinion on a decision outside its three", function()
            local out = Game.Punisher.reorder(
                { kind = "decision", decision = { type = "mulligan", player_key = "player1" }, pk = "player1" },
                { { value = "keep", label = "keep" } }
            )
            assert.is_nil(out)
        end)
    end)
end)
