-- S167 (agent bridge round 16b, the Lua rest of reviews 13a-13d in scripts/cache/bridge_games/): the seat's view
-- facts (lua/agent_view.lua). docs/dev/agent_bridge.md "Round 16b".
--
--   H3   the summed damage of the seat's own hand spells on one enemy this round (me.spell_sums)
--   F8   a cast row's echo price as the engine charges it, with its parts (price, price_why)
--   H7   a deploy point that closes in an own unit; a no-path refusal names the own blockers, closed in or not
--   F9   kill plans' / landings' exposure names a seen move effect's attackers (COULD)
--   H14  an Ambush card's Concealing deploy at the staging step
--   G11  Arcane Mirroring: the allies that can repeat the action, an exhausted one named
--   H9   reach: the reason no move + attack spot was searched
--   B7   odds: Riposte judged from where the attack is made
--   G10  Chaotic Bargain's roll in its cast line

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"
local RAIDER = "Boneclaw Raider"
local PROWLER = "Duskwood Prowler" -- Ambush 2

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function has_skill(card_name, skill)
    for _, s in ipairs(CARD_DB[card_name].skills or {}) do
        if s.name == skill then
            return true
        end
    end
    return false
end

describe("S167 agent bridge round 16b (Lua view facts)", function()
    local saved = {}
    before_each(function()
        _tts_mock.snapshot()
        saved = {
            terrain = Terrain.get_terrain_with_skill,
            validate_move = Movement.validate_move,
            mirror = Spells.mirror_candidate_ok,
        }
    end)
    after_each(function()
        Terrain.get_terrain_with_skill = saved.terrain
        Movement.validate_move = saved.validate_move
        Spells.mirror_candidate_ok = saved.mirror
        if State then
            State.bot_players = {}
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
            State.terrain_pieces = {}
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    local function base()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        State.terrain_pieces = {}
    end

    local function av(me)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        AV._sums_cache = nil
        AV._leave_cache = nil
        return AV
    end

    local function ids_of()
        local ids = {}
        for id in pairs(State.units) do
            ids[#ids + 1] = id
        end
        table.sort(ids)
        return ids
    end

    it("fixtures: the cards these examples rest on", function()
        assert.are.equal(2, Spells.DEFINITIONS["Forced March"].damage)
        assert.are.equal("channel", Spells.DEFINITIONS["Forced March"].spell_type)
        assert.are.equal(2, Spells.DEFINITIONS["Brutal Outburst"].damage)
        assert.are.equal("swift", Spells.DEFINITIONS["Brutal Outburst"].spell_type)
        assert.are.equal(5, Spells.DEFINITIONS["Death's Call"].echo_cost)
        assert.is_false(has_skill(MAULER, "Resistance"))
        assert.is_false(EffectRegistry.card_has_subtype(MAULER, "Fallen"))
        assert.is_true(has_skill(PROWLER, "Ambush"))
        assert.is_false(has_skill(MAULER, "Ambush"))
    end)

    -- H3 -------------------------------------------------------------------------------------------------------------

    local function h3_board(n_casters)
        base()
        for i = 1, n_casters do
            card_unit("C" .. i, "player1", { -12 + 2 * i, 1, -12 }, MAULER)
        end
        card_unit("T", "player2", { 12, 1, 12 }, MAULER, 8)
        State.players.player1.hand = { "Forced March", "Forced March", "Brutal Outburst", "Death's Call" }
        State.players.player1.echo = 48
    end

    it(
        "H3. three casters: Death's Call + Forced March x2 (one channel each) + Brutal Outburst = 9 on an 8-hp unit",
        function()
            h3_board(3)
            local AV = av("player1")
            local rows = AV.spell_sums("player1", ids_of(), { me = { need = 40 } })
            assert.are.equal(1, #rows, AV.json(rows))
            local r = rows[1]
            assert.are.equal(AV.code("T"), r.target)
            assert.are.equal(9, r.total)
            assert.is_true(r.kill)
            assert.are.equal(3, r.channels)
            assert.are.equal(11, r.echo)
            assert.truthy(r.text:find("= 9 (DEFEATED)", 1, true), r.text)
            assert.truthy(r.text:find("3 left this round", 1, true), r.text)
            assert.truthy(r.text:find("yours too", 1, true), r.text)
        end
    )

    it("H3. two casters: two channels only: 7 of 8, no row unless the defeat meets the race need", function()
        h3_board(2)
        local AV = av("player1")
        local rows = AV.spell_sums("player1", ids_of(), { me = { need = 40 } })
        assert.are.equal(0, #rows, AV.json(rows))
        -- the shared short Refresh decides: a worth-meeting need lists it, short
        local worth = Combat.defeat_mastery(MAULER)
        -- S320 (triage8 M5c): the shared short Refresh's need counts when it is within 2 rounds
        local near = (tonumber(State.round) or 1) + 2
        rows = AV.spell_sums("player1", ids_of(), { me = { need = 40, decided_at = { round = near, need = worth } } })
        assert.are.equal(1, #rows, AV.json(rows))
        assert.are.equal(7, rows[1].total)
        assert.is_nil(rows[1].kill)
        assert.is_true(rows[1].decides)
        assert.truthy(rows[1].text:find("(1 short)", 1, true), rows[1].text)
        -- an exhausted caster has no channel left: one channel, 5 + 2 swift
        State.units.C2.exhausted = true
        rows = AV.spell_sums("player1", ids_of(), { me = { need = worth } })
        assert.are.equal(5, rows[1].total, AV.json(rows))
    end)

    it("H3. the echo bounds it: 6 echo buys three 2-cost spells, never Death's Call", function()
        h3_board(3)
        State.players.player1.echo = 6
        local AV = av("player1")
        local worth = Combat.defeat_mastery(MAULER)
        local rows = AV.spell_sums("player1", ids_of(), { me = { need = worth } })
        assert.are.equal(6, rows[1].total, AV.json(rows))
        assert.are.equal(6, rows[1].echo)
        for _, s in ipairs(rows[1].steps) do
            assert.are_not.equal("Death's Call", s.card)
        end
    end)

    it("H3. the active unit's channel already played is counted; the view carries me.spell_sums", function()
        h3_board(3)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local AV = av("player1")
        Actions.begin_activation("C1")
        State.current_activation.channel_played = true
        local rows = AV.spell_sums("player1", ids_of(), { me = { need = Combat.defeat_mastery(MAULER) } })
        assert.are.equal(7, rows[1].total, AV.json(rows))
        State.current_activation.channel_played = false
        AV._sums_cache = nil
        local v = AV.view(false)
        assert.truthy(v.me.spell_sums and v.me.spell_sums[1].kill, AV.json(v.me.spell_sums))
    end)

    it(
        "H3. while the deck-end block is up a kill of two or more spells joins its castable kills and its key",
        function()
            h3_board(3)
            local AV = av("player1")
            local race = { me = { need = 40, alarm = { round = 13 }, deck_end_key = "k" } }
            local rows = AV.spell_sums_view("player1", ids_of(), race)
            assert.is_true(rows[1].in_deck_end, AV.json(rows))
            assert.truthy(race.me.spell_kills and race.me.spell_kills[1]:find("^together: "), AV.json(race.me))
            assert.truthy(race.me.deck_end_key:find("#sum:", 1, true), race.me.deck_end_key)
            -- no alarm: the view row only
            AV._sums_cache = nil
            local race2 = { me = { need = 40 } }
            AV.spell_sums_view("player1", ids_of(), race2)
            assert.is_nil(race2.me.spell_kills)
        end
    )

    -- F8 -------------------------------------------------------------------------------------------------------------

    local function menu_row(AV, card)
        AV.bot_answers = function()
            return { { label = "end activation", value = "end" } }
        end
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "A" } }
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d })) do
            if o.kind == "spell" and o.card == card then
                return o
            end
        end
        return nil
    end

    it("F8. a cast row's price is the engine's, with the Arcane discount and its source named", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 10, 1, 10 }, MAULER)
        State.players.player1.hand = { "Forced March" }
        State.players.player1.echo = 5
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local AV = av("player1")
        Actions.begin_activation("A")
        local row = menu_row(AV, "Forced March")
        assert.truthy(row, "no cast row")
        assert.are.equal(2, row.price)
        assert.is_nil(row.price_why)
        Terrain.get_terrain_with_skill = function(uid, skill)
            if uid == "A" and skill == "Arcane" then
                return { card_name = "Starcast Halls" }
            end
            return nil
        end
        row = menu_row(AV, "Forced March")
        assert.are.equal(1, row.price, AV.json(row))
        assert.are.equal("2 - 1 Arcane (Starcast Halls under " .. AV.code("A") .. ")", row.price_why)
        -- Spell Focus on top: the engine's 0
        State.current_activation.spell_focus_active = true
        row = menu_row(AV, "Forced March")
        assert.are.equal(0, row.price, AV.json(row))
        assert.truthy(row.price_why:find("- 1 Spell Focus", 1, true), row.price_why)
    end)

    -- H7 -------------------------------------------------------------------------------------------------------------

    it("H7. a deploy point that leaves an own unit no legal move names it", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("B", "player1", { 20, 1, 20 }, MAULER)
        local AV = av("player1")
        Movement.validate_move = function()
            return { valid = State.units.__ab_deploy_probe == nil }
        end
        local ci = AV.deploy_closes_in("player1", MAULER, { 1.5, 1.1, 0 }, 0.75)
        assert.are.same({ AV.code("A") }, ci)
        assert.is_nil(State.units.__ab_deploy_probe, "the probe is taken out")
        -- a unit closed in before the placement is no news of it
        Movement.validate_move = function()
            return { valid = false }
        end
        AV._leave_cache = nil
        assert.are.same({}, AV.deploy_closes_in("player1", MAULER, { 1.5, 1.1, 0 }, 0.75))
    end)

    it("H7. a refused move with no path names the own units that close the way, and which is closed in", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("M", "player1", { 0, 1, 2 }, MAULER)
        local AV = av("player1")
        AV.route = function()
            return nil
        end
        AV.toward = function()
            return nil
        end
        AV.own_blockers = function()
            return { units = { AV.code("M") }, text = "your own " .. AV.code("M") .. " close the way" }
        end
        AV.can_leave = function(uid)
            return uid ~= "M"
        end
        local w = AV.refusal_way_out("A", 0, 6, "path blocked", nil)
        assert.truthy(w.text:find("your own " .. AV.code("M") .. " close the way", 1, true), w.text)
        assert.truthy(w.text:find(AV.code("M") .. " is closed in itself", 1, true), w.text)
        AV.can_leave = function()
            return true
        end
        w = AV.refusal_way_out("A", 0, 6, "path blocked", nil)
        assert.is_nil(w.text:find("closed in itself", 1, true), w.text)
    end)

    -- F9 -------------------------------------------------------------------------------------------------------------

    it("F9. a landing's exposure names an enemy a seen move effect brings in (COULD)", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 0, 1, 0 }, RAIDER)
        local AV = av("player1")
        local er = Bot._PP.reach("E")
        local own = math.max(er.melee_charge or 0, er.melee_walk or 0, er.shot or 0)
        -- put the enemy just past its own reach, within one more move
        local r = Movement.base_radius_of(State.units.A) + Movement.base_radius_of(State.units.E)
        State.units.E.position = { Movement.to_tts(own + r + 1.5), 1, 0 }
        Engagement.update()
        AV._rc = {}
        assert.is_nil(AV.attack_plan("E", "A"), "fixture: not in its own reach")
        AV.public_extenders = function(pk)
            if pk == "player2" then
                return { { name = "Relentless Surge", from = "their Legacy", kind = "move" } }
            end
            return {}
        end
        local ex = AV.exposed_at("A", nil, nil, nil)
        assert.truthy(
            table.concat(ex, "|"):find(AV.code("E") .. " COULD with Relentless Surge (their Legacy)", 1, true),
            AV.json(ex)
        )
        AV.public_extenders = function()
            return {}
        end
        assert.are.same({}, AV.exposed_at("A", nil, nil, nil))
    end)

    -- H14 ------------------------------------------------------------------------------------------------------------

    it("H14. an Ambush card at staging: its Concealing deploy points", function()
        base()
        card_unit("E", "player2", { 4, 1, 0 }, MAULER)
        State.terrain_pieces = {
            {
                card_name = "Deathshroud Mire",
                position = { 0, 1, 0 },
                radius = 3,
                skills = { { name = "Concealing" } },
            },
        }
        local AV = av("player1")
        AV.place_ok_entry = function(_, _, p)
            return math.abs(p[1]) < 0.01 and math.abs(p[3]) < 0.01
        end
        local note = AV.ambush_stage_note("player1", PROWLER)
        assert.truthy(
            note and note:find("Deathshroud Mire: 1 of 17 points checked legal now, e.g. (0,0)", 1, true),
            note
        )
        assert.truthy(note:find("nearest enemy " .. AV.code("E"), 1, true), note)
        assert.is_nil(AV.ambush_stage_note("player1", MAULER))
        AV.place_ok_entry = function()
            return false
        end
        assert.truthy(AV.ambush_stage_note("player1", PROWLER):find("no legal point now", 1, true))
    end)

    -- G11 ------------------------------------------------------------------------------------------------------------

    it("G11. Arcane Mirroring in hand: the allies that can repeat it, an exhausted one named", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("B", "player1", { 5, 1, 0 }, MAULER)
        State.units.A.exhausted = true
        State.players.player1.hand = { "Arcane Mirroring" }
        local AV = av("player1")
        Spells.mirror_candidate_ok = function(uid)
            return uid == "A"
        end
        local ctx = { window_type = "action_resolved", trigger_context = { action_type = "move" } }
        local t = AV.mirror_allies("player1", ctx)
        assert.truthy(t and t:find(AV.code("A") .. " (exhausted: a granted action still acts)", 1, true), t)
        assert.is_nil(t:find(AV.code("B"), 1, true), t)
        State.players.player1.hand = {}
        assert.is_nil(AV.mirror_allies("player1", ctx))
    end)

    -- H9 -------------------------------------------------------------------------------------------------------------

    it("H9. reach: a target past one move and the attack reach says so", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { Movement.to_tts(30), 1, 0 }, MAULER)
        local AV = av("player1")
        local rows = AV.reach("A", true)
        local x = rows[1]
        assert.truthy(x.after_move_why and x.after_move_why:find("^no move %+ attack: "), AV.json(x))
        assert.truthy(x.after_move_why:find("> SPD ", 1, true), x.after_move_why)
    end)

    -- B7 -------------------------------------------------------------------------------------------------------------

    it("B7. attack answers judged from where the attack is made: Riposte from a landing next to it", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { Movement.to_tts(6), 1, 0 }, MAULER)
        local AV = av("player1")
        local real_has = EffectRegistry.has_skill
        EffectRegistry.has_skill = function(uid, name)
            if uid == "E" and name == "Riposte" then
                return 1
            end
            return real_has(uid, name)
        end
        local far = AV.attack_answers("A", "E", "melee")
        local ex = State.units.E.position[1]
        local rr = Movement.base_radius_of(State.units.A) + Movement.base_radius_of(State.units.E)
        local near = AV.attack_answers("A", "E", "melee", { x = ex - Movement.to_tts(rr + 0.2), z = 0 })
        EffectRegistry.has_skill = real_has
        assert.is_nil(far)
        assert.truthy(near and near.text:find("has Riposte", 1, true), AV.json(near))
        assert.are.equal(0, State.units.A.position[1], "put back")
    end)

    -- the cheap rest (item 6) ------------------------------------------------------------------------------------

    it("C13 / F14. CARRIERS: the husk its defeat leaves, and a defeat that takes the enemy to 40", function()
        base()
        assert.are.equal("relic", CARD_DB["Umbral Cloak"].card_type, "fixture drift")
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 10, 1, 10 }, MAULER)
        State.units.A.attachments = { "Umbral Cloak" }
        local worth = Combat.defeat_mastery(MAULER)
        State.players.player2.mastery = 40 - worth
        local AV = av("player1")
        local rc = AV.race("player1", ids_of(), {})
        local txt = rc.opp.carriers[1].text
        assert.truthy(txt:find("; if it falls, a husk at (", 1, true), txt)
        assert.truthy(txt:find(string.format("the enemy +%d (%d -> 40: 40 or more)", worth, 40 - worth), 1, true), txt)
        State.players.player2.mastery = 10
        rc = AV.race("player1", ids_of(), {})
        assert.is_nil(rc.opp.carriers[1].text:find("or more)", 1, true), rc.opp.carriers[1].text)
    end)

    it("F12. a banished card never seen cast is not 'seen played'", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        State.players.player2.banish = { "Forced March" }
        local AV = av("player1")
        AV.played = { player1 = {}, player2 = {} }
        local ks = AV.known_spells("player2")
        -- S267 (H, amended on purpose): a banished copy cannot be cast; with no printed list telling of another copy
        -- still to come, the card is not a castable source at all, cast this game or not
        assert.are.equal(0, #ks, AV.json(ks))
        AV.played.player2["Forced March"] = 1
        assert.are.equal(0, #AV.known_spells("player2"))
        -- the public extenders read the same piles (a bid Liastrum Stride: R1 to R6 in review13b)
        State.players.player2.banish = { "Liastrum Stride" }
        local from = nil
        for _, e in ipairs(AV.public_extenders("player2")) do
            if e.name == "Liastrum Stride" then
                from = e.from
            end
        end
        -- round 18 (review15b R6(b), amended on purpose): a banished card cannot be cast again: no extender
        assert.is_nil(from)
    end)

    it("F11. route out through Hazardous: the sampled moves, not 'every move'", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        -- S185 fix round (amended on purpose): route_out asks its hazard question only with a Hazardous piece within
        -- reach (review m7), so the stubbed cost needs one on the board
        Terrain.register_terrain({
            guid = "s185_hz",
            card_name = "Noxious Test",
            position = { 3, 0, 0 },
            radius = 0.5,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        local AV = av("player1")
        local real = Bot.hazard_cost
        Bot.hazard_cost = function()
            return 3, 3
        end
        local ok, ro = pcall(AV.route_out, "A")
        Bot.hazard_cost = real
        assert.is_true(ok, tostring(ro))
        -- S185 (amended on purpose): the wet case also samples three quarters and half of the SPD
        assert.truthy(ro:find("every legal one of the moves sampled in 8 directions", 1, true), ro)
    end)

    it("F10. Protection's absorbs per activation by its level; kill_plan all leads with the absorbed case", function()
        base()
        card_unit("T", "player2", { 0, 1, 0 }, MAULER)
        card_unit("P", "player2", { 1.7, 1, 0 }, "Truestone Exemplar")
        assert.is_true(has_skill("Truestone Exemplar", "Protection"), "fixture drift")
        local AV = av("player1")
        local note = nil
        for _, m in ipairs(AV.damage_mods("T")) do
            if m.name:find("^Protection on") then
                note = m.note
            end
        end
        local lv = 0
        for _, s in ipairs(CARD_DB["Truestone Exemplar"].skills) do
            if s.name == "Protection" then
                lv = s.level
            end
        end
        local word = ({ "once", "twice", "thrice" })[lv]
        assert.truthy(note and note:find("(" .. word .. " per activation: Protection " .. lv .. ")", 1, true), note)
        AV.kill_plan = function()
            return {
                text = "kill plan on x",
                kill = 0.96,
                absorbed_kill = 0,
                conditions = { "0% if Protection absorbs", "with Distract: 10%" },
            }
        end
        local t = AV.query({ op = "kill_plan", target = "all" }).text
        assert.truthy(
            t:find("kill 0% while Protection absorbs all it can (96% if it does not) (with Distract", 1, true),
            t
        )
    end)

    it("E14. Pact of Demise's picks: the defeat's mastery on each row", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.7, 1, 0 }, RAIDER)
        local AV = av("player1")
        AV.bot_answers = function()
            return {
                { label = "target A", value = { target_id = "A" } },
                { label = "target E", value = { target_id = "E" } },
            }
        end
        local d = {
            type = "action_select_spell_target",
            player_key = "player1",
            context = { card_name = "Pact of Demise", valid_targets = { "A", "E" } },
        }
        local got = {}
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d })) do
            if o.target then
                got[o.target] = o.label
            end
        end
        local wa, we = Combat.defeat_mastery(MAULER), Combat.defeat_mastery(RAIDER)
        assert.truthy((got[AV.code("A")] or ""):find("(DEFEATED: +" .. wa .. " to the enemy)", 1, true), AV.json(got))
        assert.truthy((got[AV.code("E")] or ""):find("(DEFEATED: +" .. we .. " to you)", 1, true), AV.json(got))
    end)

    it("F18 (1). a relic verb row names the card, not the engine's button id", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.7, 1, 0 }, MAULER)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local AV = av("player1")
        Actions.begin_activation("A")
        AV.bot_answers = function()
            return {
                { label = "relic fang_melee E", value = { action = "relic", relic_button = "fang_melee" } },
                { label = "end activation", value = "end" },
            }
        end
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "A" } }
        local labels = {}
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d })) do
            labels[#labels + 1] = tostring(o.label)
        end
        local all = table.concat(labels, "|")
        assert.truthy(all:find("relic Fang of the Damned (melee)", 1, true), all)
        assert.is_nil(all:find("fang_melee", 1, true), all)
    end)

    -- G10 ------------------------------------------------------------------------------------------------------------

    it("G10. Chaotic Bargain's roll in its cast line", function()
        base()
        local AV = av("player1")
        assert.are.equal(
            " (rolled 3: odd: discard a card, then draw 1)",
            AV.roll_tail({ card_name = "Chaotic Bargain", targets = { 3, "X" } })
        )
        assert.are.equal(" (rolled 8: even: draw 2)", AV.roll_tail({ card_name = "Chaotic Bargain", targets = { 8 } }))
        assert.are.equal("", AV.roll_tail({ card_name = "Forced March", targets = { 3 } }))
    end)
end)
