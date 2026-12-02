-- S186: the Normal bot (level key `hard`) played passively against an LLM Sigrith that grouped and shot
-- (live game 2026-11-28; Red = the bot, Thundersteps). The boards are the live game's at ten of Red's
-- activations, reduced to a hand-readable fixture (spec/fixtures/s186_live_boards.lua: units, mastery, hand
-- sizes, husks, the eight terrain pieces), loaded into the headless harness world as the S177 spec loads its
-- own. Both hands are hidden from this fixture: each is its logged SIZE, filled with unit cards (Red: Tarok Beast,
-- Blue: Citadel Crossbowman) -- the bot reads only the opponent's hand size and echo, and a unit card can be no
-- swift, so no case depends on Blue playing a card. Initiative is fixed at player2 (Red activates first).
--
--   P1 real_follower         R3 the Mauler opened on Crossbowman 7 with Thundersteps as its "follower" --
--                            a king with no door landing: the Mauler went in alone
--   P2 lost_cause            R6 (Blue 43, its win standing at that End Phase): Red's units priced "+100,
--                            their winning kill"; a carrier kill that drops Blue under 40 priced at nothing
--   P3 group_step            R3 the Raider's every forward step "joint: into this round's reach"; a step with
--                            friends that share the enemy's lines is judged on that shared exposure
--   P4 seeker_carrier_front  R4 Thundersteps (Seeker + Reaper's Edge) posted behind a front at home
--   P5 least_bad_purpose     R5 the Berserker's least-bad step alone into the Herald's reach
--   and the wounded Tarok Beast (2-5 hp) still retreats with every key on.
-- Every case runs its key off (the old play) and on.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local FX = dofile("spec/fixtures/s186_live_boards.lua")
local RAIDER9 = "deployed_boneclaw_raider_9"
local RAIDER14 = "deployed_boneclaw_raider_14"
local MAULER = "deployed_cabra_mauler_4"
local THUNDER = "deployed_thundersteps_3"
local BERSERKER = "deployed_bloodfrenzy_berserker_13"
local TAROK = "deployed_tarok_beast_1"
local SIGRITH = "deployed_sigrith_andravos_5"
local XBOW7 = "deployed_citadel_crossbowman_7"
local HERALD = "deployed_herald_of_salvation_11"

local function deck(key)
    return Game.resolve_deck(key)
end

---The fixture board `n` as the engine's State.deserialize fields.
local function engine_state(n, opts)
    local b = FX.boards[n]
    local decks = { player1 = deck("thundersteps"), player2 = deck("sigrith") }
    local players = {}
    for pk, col in pairs({ player1 = "Red", player2 = "Blue" }) do
        local hand = {}
        local size = pk == "player1" and b.red_hand or b.blue_hand
        for i = 1, size do
            hand[i] = pk == "player1" and "Tarok Beast" or "Citadel Crossbowman"
        end
        players[pk] = {
            color = col,
            mastery = (opts.mastery and opts.mastery[pk]) or b.mastery[pk],
            echo = pk == "player1" and b.red_echo or b.blue_echo,
            seeker_card = decks[pk].seeker,
            legacy_card = decks[pk].legacy,
            hand = hand,
            deck = {},
            discard = {},
            banish = {},
            seeker_zone = {},
        }
    end
    local units = {}
    for _, u in ipairs(b.units) do
        local card = CARD_DB[u.card]
        local stats = Bridge._map_card_stats(card)
        local skills = {}
        for _, sk in ipairs(card.skills or {}) do
            if type(sk) == "table" then
                skills[#skills + 1] = { name = sk.name, level = sk.level or 1 }
            else
                skills[#skills + 1] = { name = sk, level = 1 }
            end
        end
        local p = (opts.move and opts.move[u.id]) or { u.x, u.z }
        units[u.id] = {
            guid = "guid_" .. u.id,
            card_name = u.card,
            owner = u.owner,
            position = { p[1], 1.1, p[2] },
            health = stats.hp,
            max_health = stats.hp,
            exhausted = u.exhausted,
            deployed_this_round = u.deployed,
            attachments = {},
            conditions = {},
            stats = stats,
            skills = skills,
        }
    end
    local terrain = {}
    for _, t in ipairs(FX.terrain) do
        local regions = {}
        for _, r in ipairs(t.regions) do
            regions[#regions + 1] = { kind = r[1], polygon = r[2] }
        end
        local sk = {}
        for _, s in ipairs(t.skills) do
            sk[#sk + 1] = { name = s[1], level = s[2] }
        end
        terrain[#terrain + 1] = {
            card_name = t.name,
            guid = t.guid,
            owner = "",
            position = { t.x, 1, t.z },
            skills = sk,
            texture_url = t.texture_url,
            footprint = Geometry.make_footprint(t.outline, { t.x, t.z }, 0),
            regions = regions,
        }
    end
    local husks = {}
    for hid, p in pairs(b.husks) do
        husks[hid] = { guid = "husk_guid_" .. hid, position = { p[1], 1.1, p[2] }, active = true }
    end
    return {
        current_phase = "action",
        round = b.round,
        initiative = "player2",
        initiative_assigned = true,
        deployment_zone = FX.deployment_zone,
        _legacy_effects = { player1 = { decks.player1.legacy }, player2 = { decks.player2.legacy } },
        players = players,
        units = units,
        terrain_pieces = terrain,
        husks = husks,
    },
        b
end

---Load board `n`; opts.off = keys player1 plays without; opts.move / opts.mastery override the fixture.
local function board(n, opts)
    opts = opts or {}
    _tts_mock.snapshot()
    Game.World.install({ husks = false, base_radius_of = Game.base_radius_of })
    State.init()
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    local es, b = engine_state(n, opts)
    State.deserialize(es)
    EffectRegistry.rehydrate_after_load()
    Terrain.rehydrate_after_load()
    for _, u in ipairs(b.units) do
        for _, att in ipairs(u.carries) do
            EffectRegistry.equip_attachment(u.id, att, nil, { silent = true })
        end
        local su = State.units[u.id]
        su.health = u.hp and math.min(u.hp, su.max_health or u.hp) or su.max_health
    end
    State.current_activation = nil
    State.pending_decision = nil
    State.active_player = "player1"
    State.activation_order =
        { player1_done = false, player2_done = false, last_player = "player2", first_activator = "player1" }
    Engagement.update()
    Bot.set_level("player1", "hard")
    Bot.set_level("player2", "hard")
    Bot.TUNE_OFF.player1 = {}
    for _, k in ipairs(opts.off or {}) do
        Bot.TUNE_OFF.player1[k] = true
    end
    -- S187 (amended): these boards are played with the S187 keys off -- S187's own spec
    -- (spec/s187_formup_spec.lua) pins them; price_of_waiting re-weights the +100 P2 reads.
    for _, k in ipairs(Bot.S187_KEYS) do
        Bot.TUNE_OFF.player1[k] = true
    end
    Bot.TUNE_OFF.player2 = {}
    Bot._PP.reset_game_state()
    Bot._PP.joint_mem = {}
    Bot.eval_reset()
    return b
end

local function teardown()
    Bot.TUNE_OFF.player1 = nil
    Bot.TUNE_OFF.player2 = nil
    Bot.set_level("player1", nil)
    Bot.set_level("player2", nil)
    State.pending_decision = nil
    State.current_activation = nil
    _tts_mock.restore()
end

local function nearest_enemy(uid)
    local u = State.units[uid]
    local best = math.huge
    for _, e in pairs(State.units) do
        if e.owner ~= u.owner and e.position then
            local dx, dz = e.position[1] - u.position[1], e.position[3] - u.position[3]
            best = math.min(best, math.sqrt(dx * dx + dz * dz))
        end
    end
    return best
end

---Play `uid`'s whole activation by the bot's own answers (dice from a fixed seed); returns the actions
---chosen on its menus ({ action, target_id }), its start and end distance to the nearest enemy.
local function play(uid)
    math.randomseed(186)
    local d0 = nearest_enemy(uid)
    Phases._prompt_activate("player1")
    local d = State.pending_decision
    assert(d and d.type == "action_select_unit", "no unit picker")
    -- (the bot's own unit order is asked first, as Bot.tick does: the round's plans are made there)
    Bot.decision_answers(d)
    State.resolve_decision({ unit_id = uid })
    local chosen = {}
    for _ = 1, 40 do
        local x = State.pending_decision
        if not x or x.type == "action_select_unit" then
            break
        end
        local v, label = nil, nil
        for _, a in ipairs(Bot.decision_answers(x)) do
            if not a.tried then
                v, label = a.value, a.label
                break
            end
        end
        if x.type == "action_choose_action" and x.player_key == "player1" then
            local a = type(v) == "table" and v.action or v
            local tid = type(v) == "table" and v.target_id or nil
            if a == "charge" and not tid then
                tid = tostring(label or ""):match("^charge (%S+)")
            end
            chosen[#chosen + 1] = { action = a, target_id = tid }
        end
        State.resolve_decision(v ~= Bot.NIL and v or nil)
    end
    local d1 = State.units[uid] and State.units[uid].position and nearest_enemy(uid) or -1
    return chosen, d0, d1
end

local function has(chosen, action, tid)
    for _, c in ipairs(chosen) do
        if c.action == action and (tid == nil or c.target_id == tid) then
            return true
        end
    end
    return false
end

---Begin `uid`'s activation (its menu is not raised).
local function begin(uid)
    State.units[uid].exhausted = false
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function verdict(uid, point, action, tid)
    return Bot._H.scope(function()
        return Bot._PP.commit(uid, point, action, tid)
    end)
end

describe("S186 keys", function()
    after_each(teardown)
    it("five keys, listed in Bot.S186_KEYS, hard only, each with its own switch, off under TUNE_OFF", function()
        assert.are.same(
            { "real_follower", "lost_cause", "group_step", "seeker_carrier_front", "least_bad_purpose" },
            Bot.S186_KEYS
        )
        board(8)
        for _, k in ipairs(Bot.S186_KEYS) do
            assert.is_true(Bot.tuned("player1", k), k)
            assert.is_true(Bot.S114_ONLY_HARD[k] == true, k)
            assert.is_string(Bot.TUNE_SWITCH_OF[k], k)
            Bot.TUNE_OFF.player1 = { [k] = true }
            assert.is_false(Bot.tuned("player1", k), k)
            Bot.TUNE_OFF.player1 = {}
            local sw = Bot.TUNE_SWITCH_OF[k]
            Bot.TUNE[sw] = false
            assert.is_false(Bot.tuned("player1", k), k .. " switch")
            Bot.TUNE[sw] = true
        end
        for _, lv in ipairs({ "easy", "normal" }) do
            Bot.set_level("player1", lv)
            for _, k in ipairs(Bot.S186_KEYS) do
                assert.is_false(Bot.tuned("player1", k), lv .. " " .. k)
            end
        end
    end)
    it("one helper each: leads = a plain mastery lead; wounded = half health or under", function()
        board(8, { mastery = { player1 = 20, player2 = 12 } })
        assert.is_true(Bot._PP.s186_leads("player1"))
        assert.is_false(Bot._PP.s186_leads("player2"))
        teardown()
        board(8, { mastery = { player1 = 15, player2 = 15 } })
        assert.is_false(Bot._PP.s186_leads("player1"), "a tie is no lead")
        State.units[RAIDER9].health = State.units[RAIDER9].max_health / 2
        assert.is_true(Bot._PP.s186_wounded(RAIDER9), "exactly half is wounded")
        State.units[RAIDER9].health = State.units[RAIDER9].max_health / 2 + 1
        assert.is_false(Bot._PP.s186_wounded(RAIDER9))
    end)
end)

describe("S186 P3 group_step -- a step into the reach judged on the lines the group really shares", function()
    after_each(teardown)
    local P = { -2.0, 1.1, 1.8 }
    it("P3a. old: R3 the Raider's every step toward Blue is refused; it walks home 18\" away", function()
        board(8, { off = { "group_step" } })
        local chosen, _, d1 = play(RAIDER9)
        assert.is_false(has(chosen, "charge"))
        assert.is_true(d1 > 15, "ended " .. d1)
    end)
    it('P3b. new, the live board: the Tarok (5" back) shares too few lines -- the step stays refused', function()
        board(8)
        begin(RAIDER9)
        local v = verdict(RAIDER9, P, "move")
        assert.is_false(v.ok)
        assert.are.equal("joint: into this round's reach", v.reason)
        assert.is_true(v.group_survive < Bot.TUNE.GROUP_STEP_SURVIVE, tostring(v.group_survive))
    end)
    it("P3c. a friend beside the point, inside the same lines: shared survive over the bar, the step goes", function()
        board(8, { move = { [TAROK] = { -1.0, 3.0 } } })
        begin(RAIDER9)
        local on = verdict(RAIDER9, P, "move")
        assert.is_true(on.ok, tostring(on.reason))
        assert.is_true(on.group_survive >= Bot.TUNE.GROUP_STEP_SURVIVE)
        teardown()
        board(8, { move = { [TAROK] = { -1.0, 3.0 } }, off = { "group_step" } })
        begin(RAIDER9)
        local off = verdict(RAIDER9, P, "move")
        assert.is_false(off.ok)
        assert.is_true(on.group_survive > off.survive)
    end)
    it("P3d. the bar is GROUP_STEP_SURVIVE: just above the shared survive, refused again", function()
        board(8, { move = { [TAROK] = { -1.0, 3.0 } } })
        begin(RAIDER9)
        local v = verdict(RAIDER9, P, "move")
        local bar = Bot.TUNE.GROUP_STEP_SURVIVE
        Bot.TUNE.GROUP_STEP_SURVIVE = v.group_survive + 0.01
        local v2 = verdict(RAIDER9, { -2.0, 1.1, 1.8 + 1e-7 }, "move")
        Bot.TUNE.GROUP_STEP_SURVIVE = bar
        assert.is_false(v2.ok)
        assert.are.equal("joint: into this round's reach", v2.reason)
        assert.are.equal(0.3, bar, "shipped at the S177 opening bar")
    end)
    it("P3e (review RV-P3a). an exhausted friend 5.9\" back, outside every enemy's reach, shares nothing", function()
        board(8, { move = { [TAROK] = { -2.0, 7.7 } } })
        State.units[TAROK].exhausted = true
        Engagement.update()
        begin(RAIDER9)
        local v = verdict(RAIDER9, P, "move")
        -- (one of the lines on P reaches the Tarok: that one line is shared, the rest are not -- the old
        -- "anyone within 6\"" model read 0.763 here)
        assert.is_false(v.ok)
        assert.is_true((v.group_survive or 0) < 0.3, tostring(v.group_survive))
    end)
    it('P3f. the radius: the same friend shares at 5.5" and not at 6.5" (GROUP_STEP_RADIUS 6)', function()
        -- (the Tarok on the line from P toward Blue's centre, inside the lines that reach P)
        board(8, { move = { [TAROK] = { -2.0, 1.8 - 5.5 } } })
        begin(RAIDER9)
        local near = verdict(RAIDER9, P, "move")
        teardown()
        board(8, { move = { [TAROK] = { -2.0, 1.8 - 6.5 } } })
        begin(RAIDER9)
        local far = verdict(RAIDER9, P, "move")
        assert.is_not_nil(near.group_survive)
        assert.is_nil(far.group_survive)
    end)
    it("P3g. a king near the point is no friend; a king, a shooter, a wounded unit takes no group step", function()
        board(8, { move = { [TAROK] = { -2.0, 12.0 }, [THUNDER] = { -1.0, 3.0 } } })
        begin(RAIDER9)
        local v = verdict(RAIDER9, P, "move")
        assert.is_nil(v.group_survive, "Thundersteps (a king) shares nothing")
        assert.is_false(Bot._PP.s186_group_ok(THUNDER))
        State.units[RAIDER9].health = 6
        assert.is_false(Bot._PP.s186_group_ok(RAIDER9), "half health")
        State.units[RAIDER9].health = 7
        assert.is_true(Bot._PP.s186_group_ok(RAIDER9))
    end)
    it("P3h (review RV-P3c/d). a Red Crossbowman takes no group step: its old move logic stands", function()
        FX.boards[8].units[8].card = "Citadel Crossbowman"
        local ok, err = pcall(function()
            board(8, { move = { [TAROK] = { -1.0, 3.0 } } })
            assert.is_false(Bot._PP.s186_group_ok(RAIDER9))
            begin(RAIDER9)
            assert.is_nil(verdict(RAIDER9, P, "move").group_survive)
        end)
        FX.boards[8].units[8].card = "Boneclaw Raider"
        assert(ok, err)
    end)
    it("P3i. a charge is never group-priced, even with a friend sharing the lines at its landing", function()
        board(8, { move = { [RAIDER9] = { -2.0, 1.8 } } })
        local tid, land = nil, nil
        for eid, e in pairs(State.units) do
            if e.owner == "player2" and not land then
                local l = Movement.charge_door_landing(RAIDER9, eid)
                if l then
                    tid, land = eid, l
                end
            end
        end
        assert.is_table(land, "the fixture: a legal charge")
        -- the Tarok 2.5" to the side of the landing, inside the same lines
        State.units[TAROK].position = { land[1] + 2.5, 1.1, land[3] }
        Engagement.update()
        begin(RAIDER9)
        local shared = Bot._H.scope(function()
            local _, sh = Bot._PP.s186_group_survive(RAIDER9, land)
            return sh
        end)
        assert.is_true(shared, "the fixture: the lines at the landing are shared")
        assert.is_nil(verdict(RAIDER9, land, "charge", tid).group_survive)
    end)
    it("P3j. 'block: a closing step it likely dies at' is let through by a group step", function()
        -- R5: the second Raider stands at (-0.5, 9.0) beside Raider 14's step to (3.4, 6.3)
        local mv = { [RAIDER9] = { -0.5, 9.0 } }
        local p = { 3.4, 1.1, 6.3 }
        board(16, { move = mv, off = { "group_step" } })
        begin(RAIDER14)
        local off = verdict(RAIDER14, p, "move")
        assert.are.equal("block: a closing step it likely dies at", off.reason)
        teardown()
        board(16, { move = mv })
        begin(RAIDER14)
        local on = verdict(RAIDER14, p, "move")
        assert.is_true(on.ok, tostring(on.reason))
        assert.is_true(on.group_survive >= Bot.TUNE.GROUP_STEP_SURVIVE)
    end)
end)

describe("S186 P1 real_follower -- R3, no opening with a follower that cannot strike", function()
    after_each(teardown)
    it("P1a. old: Thundersteps counts as the follower and the Mauler opens alone", function()
        board(10, { off = { "real_follower" } })
        local n = Bot._H.scope(function()
            return Bot._PP.s177_followers(MAULER, XBOW7)
        end)
        assert.are.equal(1, n)
        assert.is_nil(Movement.charge_door_landing(THUNDER, XBOW7))
        local chosen = play(MAULER)
        assert.is_true(has(chosen, "charge", XBOW7))
    end)
    it("P1b. new: no real follower, no opening -- the Mauler does not charge alone", function()
        board(10)
        local n = Bot._H.scope(function()
            return Bot._PP.s177_followers(MAULER, XBOW7)
        end)
        assert.are.equal(0, n)
        local chosen = play(MAULER)
        assert.is_false(has(chosen, "charge", XBOW7))
    end)
    it("P1c. a non-king follower WITH a door landing counts (the Raider at (-12, -1))", function()
        board(10)
        State.units[RAIDER9].exhausted = false
        State.units[RAIDER9].position = { -12.0, 1.1, -1.0 }
        Engagement.update()
        assert.is_table(Movement.charge_door_landing(RAIDER9, XBOW7), "the fixture: a landing")
        assert.is_true(Bot._H.scope(function()
            return Bot._PP.s186_real_strike(RAIDER9, XBOW7, "charge")
        end))
        -- (an attack is always real: the fed demotion is the caller's)
        assert.is_true(Bot._PP.s186_real_strike(THUNDER, XBOW7, "attack"))
    end)
    it("P1d. a follower whose role refuses the charge (a Red Crossbowman, a shooter) does not count", function()
        FX.boards[10].units[8].card = "Citadel Crossbowman"
        local ok, err = pcall(function()
            board(10)
            State.units[RAIDER9].exhausted = false
            State.units[RAIDER9].position = { -12.0, 1.1, -1.0 }
            Engagement.update()
            assert.is_table(Movement.charge_door_landing(RAIDER9, XBOW7), "the fixture: a landing")
            assert.is_false(Bot._H.scope(function()
                return Bot._PP.s186_real_strike(RAIDER9, XBOW7, "charge")
            end))
        end)
        FX.boards[10].units[8].card = "Boneclaw Raider"
        assert(ok, err)
    end)
    it("P1e. a king never counts, even with a door landing (Thundersteps beside the lane)", function()
        board(10)
        State.units[THUNDER].position = { -12.0, 1.1, -1.0 }
        State.units[THUNDER].exhausted = false
        Engagement.update()
        assert.is_table(Movement.charge_door_landing(THUNDER, XBOW7), "the fixture: a landing")
        assert.is_false(Bot._H.scope(function()
            return Bot._PP.s186_real_strike(THUNDER, XBOW7, "charge")
        end))
    end)
end)

describe("S186 P2 lost_cause -- own deaths are not '+100, they win' when they win this End Phase anyway", function()
    after_each(teardown)
    it("P2a. R6 (Blue 43, its win stands at this End Phase): the Raider's value drops the bonus", function()
        board(23, { off = { "lost_cause" } })
        assert.is_true(Bot.kill_value(RAIDER9, "player2") >= Bot.KILL_WIN_BONUS)
        teardown()
        board(23)
        assert.is_true(Bot._PP.s186_enemy_wins_now("player1"))
        assert.is_true(Bot.kill_value(RAIDER9, "player2") < Bot.KILL_WIN_BONUS)
    end)
    it("P2a2. the projection must be AHEAD: both at the win, Red higher, Blue does not win this End Phase", function()
        board(23, { mastery = { player1 = 45, player2 = 43 } })
        assert.is_false(Bot._PP.s186_enemy_wins_now("player1"))
        teardown()
        board(23, { mastery = { player1 = 10, player2 = 43 } })
        assert.is_true(Bot._PP.s186_enemy_wins_now("player1"))
    end)
    it("P2a3. rule 1 is the deciding seat's OWN unit only: Red's winning kill on Blue keeps its bonus", function()
        -- Blue 41 (its win stands), Red 38: killing the Herald (cost 8) takes Red to 46, ahead -- Red's own win
        board(23, { mastery = { player1 = 38, player2 = 41 } })
        assert.is_true(Bot._PP.s186_enemy_wins_now("player1"), "the fixture: Blue's win stands")
        assert.is_true(Bot.kill_value(HERALD, "player1") >= Bot.KILL_WIN_BONUS)
    end)
    it("P2b. R5 (Blue 36, no husk left): Blue does not win this round unless it kills -- the bonus stays", function()
        -- (honest: the live R5 charge on Sigrith is no longer freed by P2)
        board(20)
        assert.is_false(Bot._PP.s186_enemy_wins_now("player1"))
        assert.is_true(Bot.kill_value(RAIDER9, "player2") >= Bot.KILL_WIN_BONUS)
    end)
    it("P2c (review RV-P2a). 19 against 34 -- 15 behind is no lost cause: the bonus stays", function()
        board(20, { mastery = { player1 = 19, player2 = 34 } })
        assert.is_true(Bot.kill_value(RAIDER9, "player2") >= Bot.KILL_WIN_BONUS)
    end)
    it("P2d. the enemy's value is untouched: Red never lowers what killing a Blue unit is worth", function()
        board(23, { mastery = { player1 = 43, player2 = 10 } })
        local on = Bot.kill_value(XBOW7, "player1")
        teardown()
        board(23, { mastery = { player1 = 43, player2 = 10 }, off = { "lost_cause" } })
        assert.are.equal(Bot.kill_value(XBOW7, "player1"), on)
    end)
    it("P2e. rule 2: R6 (Blue 43) killing a Blue relic carrier stops Blue's win -- worth the bonus", function()
        board(23, { off = { "lost_cause" } })
        local off = Bot.kill_value(SIGRITH, "player1")
        teardown()
        board(23)
        local on = Bot.kill_value(SIGRITH, "player1")
        assert.is_true(off < Bot.KILL_WIN_BONUS)
        assert.are.equal(off + Bot.KILL_WIN_BONUS, on)
        assert.is_true(Bot.kill_value(XBOW7, "player1") < Bot.KILL_WIN_BONUS, "no carrier stops nothing")
    end)
    it("P2f. rule 2's thresholds: the owner must LEAD at 40+, and the swing must drop it under 40", function()
        local function both(m)
            board(23, { mastery = m, off = { "lost_cause" } })
            local off = Bot.kill_value(SIGRITH, "player1")
            teardown()
            board(23, { mastery = m })
            local on = Bot.kill_value(SIGRITH, "player1")
            teardown()
            return off, on
        end
        local off, on = both({ player1 = 15, player2 = 40 })
        assert.are.equal(off + Bot.KILL_WIN_BONUS, on, "40 against 15: Blue leads, the swing stops it")
        off, on = both({ player1 = 41, player2 = 40 })
        assert.are.equal(off, on, "40 against 41: Blue does not lead -- nothing to stop")
        off, on = both({ player1 = 10, player2 = 52 })
        assert.are.equal(off, on, "52 - 10 = 42: still a win, nothing stopped")
        off, on = both({ player1 = 10, player2 = 49 })
        assert.are.equal(off + Bot.KILL_WIN_BONUS, on, "49 - 10 = 39: stopped")
    end)
    it("P2g. rule 2 the other way: Red at 45 leading, its own carrier's death costs it the win", function()
        board(23, { mastery = { player1 = 45, player2 = 20 }, off = { "lost_cause" } })
        local off = Bot.kill_value(THUNDER, "player2")
        teardown()
        board(23, { mastery = { player1 = 45, player2 = 20 } })
        local on = Bot.kill_value(THUNDER, "player2")
        assert.are.equal(off + Bot.KILL_WIN_BONUS, on)
    end)
end)

describe("S186 P4 seeker_carrier_front -- Thundersteps takes its block slot unless the seat leads", function()
    after_each(teardown)
    local HUSK5 = { kind = "husk", id = "husk_5", position = { -6.2, 1.1, 0.8 } }
    local function goal(off, mastery)
        board(14, { off = off, mastery = mastery })
        local r = Bot._H.scope(function()
            return {
                g = Bot._PP.post_goal(THUNDER, HUSK5),
                slot = Bot._PP.block_slot(THUNDER),
            }
        end)
        teardown()
        return r.g, r.slot
    end
    it('P4a. old: the post behind the front; it walks to the corner, 20"+ from the enemy', function()
        local g = goal({ "seeker_carrier_front" })
        assert.are.equal("behind", g and g.id)
        board(14, { off = { "seeker_carrier_front" } })
        local _, _, d1 = play(THUNDER)
        assert.is_true(d1 > 20, "ended " .. d1)
    end)
    it("P4b. new (R4, Red 10 - Blue 26): its goal is its block-plan slot; it does not walk to the corner", function()
        local g, slot = goal(nil)
        assert.are.equal("block", g and g.id)
        assert.is_table(slot)
        assert.are.equal(slot[1], g.position[1])
        assert.are.equal(slot[3], g.position[3])
        board(14)
        local _, _, d1 = play(THUNDER)
        assert.is_true(d1 < 20, "ended " .. d1)
    end)
    it("P4c (review RV-P4a/b). any lead keeps the old post: 29-5 and the live R3 20-12; a tie does not", function()
        assert.are.equal("behind", (goal(nil, { player1 = 29, player2 = 5 })).id)
        assert.are.equal("behind", (goal(nil, { player1 = 20, player2 = 12 })).id)
        assert.are.equal("block", (goal(nil, { player1 = 15, player2 = 15 })).id)
    end)
    it("P4d. wounded, it goes to its safe post as before", function()
        board(14)
        State.units[THUNDER].health = 9
        local g = Bot._H.scope(function()
            return Bot._PP.post_goal(THUNDER, HUSK5)
        end)
        assert.is_false(g ~= nil and (g.id == "block" or g.id == "behind"))
    end)
end)

describe("S186 P5 least_bad_purpose -- no lone step into reach that strikes nothing", function()
    after_each(teardown)
    it('P5a. old: R5 the Berserker walks alone to 8.5" of the Herald (it cannot die there this round)', function()
        board(19, { off = { "least_bad_purpose" } })
        play(BERSERKER)
        local p = State.units[BERSERKER].position
        local h = State.units[HERALD].position
        assert.is_true(math.sqrt((p[1] - h[1]) ^ 2 + (p[3] - h[3]) ^ 2) < 9)
    end)
    it("P5b. new: it does not take that step", function()
        board(19)
        play(BERSERKER)
        local p = State.units[BERSERKER].position
        local h = State.units[HERALD].position
        assert.is_true(math.sqrt((p[1] - h[1]) ^ 2 + (p[3] - h[3]) ^ 2) >= 9)
    end)
    it("P5c. the predicate: the live step is pointless; a retreat, a deny walk, a gain, a strike are not", function()
        board(19)
        begin(BERSERKER)
        local PP = Bot._PP
        local r = Bot._H.scope(function()
            local here = PP.s186_here(BERSERKER)
            local step = { destination = { -10.8, 1.1, 11.0 } }
            local beside = { destination = { -7.5, 1.1, 5.0 } }
            return {
                live = PP.s186_pointless(BERSERKER, step, { gain = 0 }, 1, here),
                retreat = PP.s186_pointless(
                    BERSERKER,
                    { destination = step.destination, retreat = true },
                    { gain = 0 },
                    1,
                    here
                ),
                deny = PP.s186_pointless(
                    BERSERKER,
                    { destination = step.destination, deny = 5 },
                    { gain = 0 },
                    1,
                    here
                ),
                gain = PP.s186_pointless(BERSERKER, step, { gain = 1 }, 1, here),
                strike = PP.can_attack_from(BERSERKER, beside.destination, 1),
                beside = PP.s186_pointless(BERSERKER, beside, { gain = 0 }, 1, here),
                beside0 = PP.s186_pointless(BERSERKER, beside, { gain = 0 }, 0, here),
            }
        end)
        assert.is_true(r.live)
        assert.is_false(r.retreat)
        assert.is_false(r.deny)
        assert.is_false(r.gain)
        assert.is_true(r.strike, "the fixture: it strikes from beside the Herald")
        assert.is_false(r.beside, "it strikes from there")
        assert.is_true(r.beside0, "no AP left to strike: pointless")
    end)
end)

describe("S186 -- the wounded Tarok Beast still retreats with every key on", function()
    after_each(teardown)
    for _, n in ipairs({ 15, 17 }) do
        it("board " .. n .. " (Tarok at " .. tostring(n == 15 and 5 or 2) .. " hp)", function()
            board(n)
            local chosen, d0, d1 = play(TAROK)
            assert.is_false(has(chosen, "charge"))
            assert.is_true(d1 > d0, d0 .. " -> " .. d1)
        end)
    end
end)

describe("S186 fix round (review M4c) -- nothing the agent asks changes the game", function()
    after_each(function()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
        teardown()
    end)
    local function engaged_map()
        local out = {}
        for uid in pairs(State.units) do
            out[uid] = Engagement.is_engaged(uid) and true or false
        end
        return out
    end
    it(
        "a stale engagement (a unit placed beside an enemy, not yet recomputed) survives view, options, query",
        function()
            board(8)
            -- the Raider set down in contact with Sigrith WITHOUT an engagement recompute -- as a deploy leaves it:
            -- the engine recomputes only when the action phase starts
            local s = State.units[SIGRITH].position
            State.units[RAIDER9].position = { s[1] + 1.6, 1.1, s[3] }
            assert.is_false(Engagement.is_engaged(RAIDER9), "the fixture: stale")
            local fired = 0
            Events.on("on_engagement_changed", function()
                fired = fired + 1
            end, { source_id = "s186_probe_engaged" })
            Phases._prompt_activate("player1")
            local d = State.pending_decision
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player1",
                log = {},
                offered = function(_, list)
                    return list
                end,
            })
            local AB = dofile("scripts/agent_bridge/bridge.lua")
            local before = engaged_map()
            local pairs_before = Engagement._engaged_pairs
            local okv, v1 = pcall(AB.view, nil, false)
            assert(okv, tostring(v1))
            local oko, o = pcall(AB.options, { pk = "player1", decision = d })
            assert(oko, tostring(o))
            local okq, q = pcall(AB.query, { op = "reach", unit = "M1" })
            assert(okq, tostring(q))
            local okv2, v2 = pcall(AB.view, nil, false)
            assert(okv2, tostring(v2))
            Events.off("s186_probe_engaged")
            assert.are.same(before, engaged_map())
            assert.are.equal(pairs_before, Engagement._engaged_pairs, "the same pairs table")
            assert.are.equal(0, fired, "no on_engagement_changed from a query")
            -- (the engine's own recompute still sees the contact)
            Engagement.update()
            assert.is_true(Engagement.is_engaged(RAIDER9))
        end
    )
    it("Engagement.quiet_begin / quiet_end: no event inside, the pairs put back, nesting counts", function()
        board(8)
        local s = State.units[SIGRITH].position
        State.units[RAIDER9].position = { s[1] + 1.6, 1.1, s[3] }
        local fired = 0
        Events.on("on_engagement_changed", function()
            fired = fired + 1
        end, { source_id = "s186_probe_engaged" })
        local outer = Engagement.quiet_begin()
        local inner = Engagement.quiet_begin()
        Engagement.update()
        assert.is_true(Engagement.is_engaged(RAIDER9), "read inside the section")
        Engagement.quiet_end(inner)
        Engagement.update()
        assert.are.equal(0, fired, "still quiet: the outer section is open")
        Engagement.quiet_end(outer)
        assert.is_false(Engagement.is_engaged(RAIDER9), "put back")
        Engagement.update()
        Events.off("s186_probe_engaged")
        assert.are.equal(1, fired, "outside any section the event fires")
    end)
end)

describe("S186 fix round -- the menus agree when asked twice; a pointless step stays on offer behind End", function()
    after_each(teardown)
    local function key(a)
        local v = a and a.value
        if type(v) ~= "table" then
            return tostring(v)
        end
        local dd = v.destination
        return tostring(v.action) .. (dd and string.format("(%.2f,%.2f)", dd[1], dd[3]) or "") .. tostring(v.target_id)
    end
    local function first(list)
        for _, a in ipairs(list) do
            if not a.tried then
                return a
            end
        end
        return nil
    end
    it("every action menu of the ten boards gives the same first answer on a second ask (keys on and off)", function()
        local menus = 0
        for _, off in ipairs({ false, true }) do
            for _, n in ipairs({ 8, 10, 11, 14, 15, 16, 17, 19, 20, 23 }) do
                board(n, { off = off and Bot.S186_KEYS or nil })
                Phases._prompt_activate("player1")
                Bot.decision_answers(State.pending_decision)
                State.resolve_decision({ unit_id = FX.boards[n].unit })
                for _ = 1, 30 do
                    local x = State.pending_decision
                    if not x or x.type == "action_select_unit" then
                        break
                    end
                    local v = first(Bot.decision_answers(x))
                    if x.type == "action_choose_action" then
                        menus = menus + 1
                        assert.are.equal(key(v), key(first(Bot.decision_answers(x))), "board " .. n)
                    end
                    State.resolve_decision(v and v.value ~= Bot.NIL and v.value or nil)
                end
                teardown()
            end
        end
        assert.is_true(menus > 40)
    end)
    it("P5d. R5 the Berserker's lone step is still on the menu, behind End (the agent's list keeps it)", function()
        board(19)
        Phases._prompt_activate("player1")
        Bot.decision_answers(State.pending_decision)
        State.resolve_decision({ unit_id = BERSERKER })
        local x = State.pending_decision
        for _ = 1, 5 do
            if x.type == "action_choose_action" then
                break
            end
            State.resolve_decision(first(Bot.decision_answers(x)).value)
            x = State.pending_decision
        end
        local list = Bot.decision_answers(x)
        local end_at, held_at = nil, nil
        for i, a in ipairs(list) do
            if a.value == "end" and not end_at then
                end_at = i
            end
            if a.after_end then
                held_at = i
                local dd = a.value.destination
                assert.is_true(math.abs(dd[1] + 10.8) < 0.2 and math.abs(dd[3] - 11.0) < 0.2, key(a))
            end
        end
        assert.is_not_nil(held_at, "the step is offered")
        assert.is_true(held_at > end_at, "behind End")
        teardown()
        board(19, { off = { "least_bad_purpose" } })
        Phases._prompt_activate("player1")
        Bot.decision_answers(State.pending_decision)
        State.resolve_decision({ unit_id = BERSERKER })
        x = State.pending_decision
        for _ = 1, 5 do
            if x.type == "action_choose_action" then
                break
            end
            State.resolve_decision(first(Bot.decision_answers(x)).value)
            x = State.pending_decision
        end
        for _, a in ipairs(Bot.decision_answers(x)) do
            assert.is_nil(a.after_end, "off: nothing held")
        end
    end)
end)

describe("S186 verify (D1): an aborted probe's engagement is repaired by the next agent query", function()
    after_each(function()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
        teardown()
    end)
    it("pairs computed with a unit left on a trial point are not put back by quiet_end", function()
        board(8)
        Engagement.update()
        assert.is_false(Engagement.is_engaged(RAIDER9), "the fixture: not engaged on the real board")
        Phases._prompt_activate("player1")
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", {
            me = "player1",
            log = {},
            offered = function(_, list)
                return list
            end,
        })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        -- an aborted probe (a CLR exception in TTS unwinds past the probe's pcall): the Raider left on a trial
        -- point beside Sigrith, the charge door's Engagement.update ran with it there
        local u = State.units[RAIDER9]
        local old = u.position
        local s = State.units[SIGRITH].position
        local trial = { s[1] + 1.6, 1.1, s[3] }
        u.position = trial
        Engagement.update()
        assert.is_true(Engagement.is_engaged(RAIDER9), "corrupted pairs")
        AB._probes = { [u] = { old = old, trials = { [trial] = true } } }
        -- the mod's POST /query path: agent_link calls AgentView.query directly (no AB.call around it)
        local okq, q = pcall(AB.query, { op = "reach", unit = "M1" })
        assert(okq, tostring(q))
        assert.equals(old, u.position)
        assert.is_false(Engagement.is_engaged(RAIDER9), "the engagement of the real board after the recover")
    end)
end)

describe("S186 cover round (verify m3, m2)", function()
    after_each(function()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
        teardown()
    end)
    local P = { -2.0, 1.1, 1.8 }

    it("m3a. a support unit (a Red Valcarist Priest, no shooter) takes no group step", function()
        FX.boards[8].units[8].card = "Valcarist Priest"
        local ok, err = pcall(function()
            board(8, { move = { [TAROK] = { -1.0, 3.0 } } })
            local tags = Bot._PP.roles(RAIDER9)
            assert.is_true(Bot._PP.is_support(RAIDER9, tags), "the fixture: a support unit")
            assert.is_false(Bot._PP.is_shooter(RAIDER9, tags), "the fixture: no shooter")
            assert.is_false(Bot._PP.s186_group_ok(RAIDER9))
            begin(RAIDER9)
            assert.is_nil(verdict(RAIDER9, P, "move").group_survive)
        end)
        FX.boards[8].units[8].card = "Boneclaw Raider"
        assert(ok, err)
    end)

    it("m3b. the split weight is 1/(1+k): every line shared by k friends = the S177 split survive at k", function()
        -- the Tarok at (-1, 3) is in the reach of all five lines on P (k = 1); the Mauler beside it makes k = 2
        for _, case in ipairs({
            { k = 1, move = { [TAROK] = { -1.0, 3.0 } } },
            { k = 2, move = { [TAROK] = { -1.0, 3.0 } } },
        }) do
            board(8, { move = case.move })
            if case.k == 2 then
                -- a second non-king friend: the Raider's own twin, set down beside the Tarok (Mauler and
                -- Thundersteps are kings)
                State.units.s186_friend = {
                    guid = "guid_s186_friend",
                    card_name = "Tarok Beast",
                    owner = "player1",
                    position = { -0.5, 1.1, 2.0 },
                    health = 10,
                    max_health = 10,
                    exhausted = true,
                    deployed_this_round = false,
                    attachments = {},
                    conditions = {},
                    stats = Bridge._map_card_stats(CARD_DB["Tarok Beast"]),
                    skills = {},
                }
                Engagement.update()
            end
            begin(RAIDER9)
            local r = Bot._H.scope(function()
                local gs, sh = Bot._PP.s186_group_survive(RAIDER9, P)
                return { gs = gs, sh = sh, sp = Bot._PP.s177_split_survive(RAIDER9, P, nil, 0, case.k) }
            end)
            assert.is_true(r.sh)
            assert.is_true(math.abs(r.gs - r.sp) < 1e-9, "k=" .. case.k .. " " .. r.gs .. " vs " .. r.sp)
            teardown()
        end
    end)

    it("m3c. AV.options at an action menu where the bot's answers recompute engagement: the pairs stay", function()
        -- (the seed-23 round-4 deploy_place of the review is no such prompt: there AV.options calls no
        -- Engagement.update -- the flip came from AB.view, pinned above. At an action menu with a charge in
        -- AP, Bot.legal_actions recomputes engagement, bot.lua _legal_actions_raw.)
        board(8)
        -- a stale contact: the Tarok set down beside Sigrith with no engagement recompute
        local s = State.units[SIGRITH].position
        State.units[TAROK].position = { s[1] + 1.6, 1.1, s[3] }
        assert.is_false(Engagement.is_engaged(TAROK), "the fixture: stale")
        State.units[RAIDER9].exhausted = false
        assert(Actions.begin_activation(RAIDER9).valid)
        if not State.pending_decision then
            Phases._prompt_action()
        end
        for _ = 1, 8 do
            local x = State.pending_decision
            if not x or x.type == "action_choose_action" then
                break
            end
            local v = Bot.choose(x)
            State.resolve_decision(v ~= Bot.NIL and v or nil)
        end
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d and d.type)
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", {
            me = "player1",
            log = {},
            offered = function(_, list)
                return list
            end,
        })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        local pairs0 = Engagement._engaged_pairs
        local updates, real_update = 0, Engagement.update
        Engagement.update = function(...)
            updates = updates + 1
            return real_update(...)
        end
        local fired = 0
        Events.on("on_engagement_changed", function()
            fired = fired + 1
        end, { source_id = "s186_cover_engaged" })
        local ok, o = pcall(AB.options, { pk = "player1", decision = d })
        Engagement.update = real_update
        Events.off("s186_cover_engaged")
        assert(ok, tostring(o))
        assert.is_true(updates > 0, "the fixture: the option list recomputes engagement here")
        assert.are.equal(pairs0, Engagement._engaged_pairs, "the same pairs table after options")
        assert.is_false(Engagement.is_engaged(TAROK), "the stale state is the game's, kept")
        assert.are.equal(0, fired, "no on_engagement_changed from the option list")
    end)

    it("m3d1. PP.plan_menu's free-claim step never fronts a move held behind End", function()
        board(8)
        begin(RAIDER9)
        local PP = Bot._PP
        local h = State.husks.husk_2
        local real_free, real_near = PP.free_husk, Bot._H.near_husk
        PP.free_husk = function()
            return "husk_2"
        end
        Bot._H.near_husk = function()
            return false
        end
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = RAIDER9, ap = 2 } }
        local dest = { h.position[1] - 1.2, 1.1, h.position[3] }
        local function first(held)
            local list = {
                { value = "end", label = "end activation" },
                { value = { action = "move", destination = dest }, label = "move", after_end = held or nil },
            }
            return PP.plan_menu(d, "player1", list)[1]
        end
        local ok, a, b = pcall(function()
            return first(true), first(false)
        end)
        PP.free_husk, Bot._H.near_husk = real_free, real_near
        assert(ok, tostring(a))
        assert.are.equal("end", a.value, "the held move stays behind End")
        assert.are.equal("move", type(b.value) == "table" and b.value.action, "the fixture: an unheld move is fronted")
    end)

    it("m3d2. PP.plan_menu's join step (index_of) never fronts a move held behind End", function()
        board(8)
        begin(RAIDER9)
        local PP = Bot._PP
        local real_commit = PP.s177_commit
        local join_dest = { 1.0, 1.1, 1.0 }
        PP.s177_commit = function(uid, point, action, tid)
            if action == "move" and point == join_dest then
                return { ok = true, reason = "join: s186 fixture", gain = 1, risk = 0 }
            end
            return real_commit(uid, point, action, tid)
        end
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = RAIDER9, ap = 2 } }
        local function first(held)
            local list = {
                { value = "end", label = "end activation" },
                { value = { action = "move", destination = join_dest }, label = "move", after_end = held or nil },
            }
            return PP.plan_menu(d, "player1", list)[1]
        end
        local ok, a, b = pcall(function()
            return first(true), first(false)
        end)
        PP.s177_commit = real_commit
        assert(ok, tostring(a))
        assert.are.equal("end", a.value, "the held move stays behind End")
        assert.are.equal("move", type(b.value) == "table" and b.value.action, "the fixture: an unheld join is fronted")
    end)

    it("m2. a leaked quiet section heals at the next outside call (Engagement.quiet_heal), and at reset", function()
        board(8)
        local s = State.units[SIGRITH].position
        State.units[RAIDER9].position = { s[1] + 1.6, 1.1, s[3] }
        local fired = 0
        Events.on("on_engagement_changed", function()
            fired = fired + 1
        end, { source_id = "s186_cover_engaged" })
        Engagement.quiet_begin() -- never closed: a CLR exception unwound past the pcall
        Engagement.update()
        assert.are.equal(0, fired, "the leak silences the event")
        -- the console's call (outside every view) heals it first
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", {
            me = "player1",
            log = {},
            offered = function(_, list)
                return list
            end,
        })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        pcall(AB.call, '{"op":"view","seat":"player1"}')
        State.units[RAIDER9].position = { s[1] + 9, 1.1, s[3] }
        Engagement.update()
        Events.off("s186_cover_engaged")
        assert.are.equal(1, fired, "after the outside call the event fires again")
        -- Engagement.quiet_heal itself, and reset
        Engagement.quiet_begin()
        Engagement.quiet_heal()
        local n = 0
        Events.on("on_engagement_changed", function()
            n = n + 1
        end, { source_id = "s186_cover_engaged" })
        State.units[RAIDER9].position = { s[1] + 1.6, 1.1, s[3] }
        Engagement.update()
        Engagement.quiet_begin()
        Engagement.reset() -- (the pairs are cleared too: the contact is new again)
        Engagement.update()
        Events.off("s186_cover_engaged")
        assert.are.equal(2, n, "healed by quiet_heal and by reset")
    end)
end)
