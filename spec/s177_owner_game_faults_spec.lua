-- S177: the faults the owner saw live against the Normal bot (level key `hard`, Blue = Thundersteps) on
-- 2026-11-22. The board is the live game at 22:07 (round 3, action phase), reduced to what these cases read
-- (spec/fixtures/s177_owner_board.lua: the ten units, one card in hand, the five terrain pieces that decide a
-- case; engine_state below turns it into State.deserialize fields), loaded into the headless harness world; a
-- case moves only the units it names.
--
--   F1 carrier_fights  the relic carriers (Boneclaw Raider + Everlasting Heart, Muq'Tovor + Helm of Wrath) stood
--                      in the back and never moved: own carriers were kings (post behind the front, king bars)
--   F2 king_engage     the Seeker in reach of the enemy cluster walked about instead of charging, every option
--                      leaving it as likely dead as the charge
--   F3 order_strike    Primal Totem's Pray took an activation ahead of a unit that could strike; the Seeker went
--                      first while its own units blocked every charge line
--   F4 rally_deploy    reinforcements placed across the Seeker's charge lines (boxed it in)
--   F5 open_fight      (owner ruling 1) no charge was ever started: the joint commit's "no in-between" and an
--                      exposure that has every fresh enemy focus the one unit refused each step into the cluster
--   F6 seeker_front    (owner ruling 2) the returning Seeker redeployed in the zone, not by the fight
--
-- Every case runs with its key on (the fix) and off (the old play), so each one is red on the old code.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local FIXTURE = "spec/fixtures/s177_owner_board.lua"
local SEEKER = "deployed_thundersteps_4"
local RAIDER = "deployed_boneclaw_raider_5"
local MUQ = "deployed_muq'tovor,_bodybreaker_3"
local MAULER = "deployed_cabra_mauler_10"
local TOTEM = "deployed_primal_totem_9"
local REVENANT = "deployed_armored_revenant_6"
local COMMANDER = "deployed_warfront_commander_2"
local RED = {
    "deployed_citadel_crossbowman_7",
    "deployed_citadel_crossbowman_8",
    "deployed_valcarist_priest_1",
    COMMANDER,
    REVENANT,
}

---The fixture as the engine's State.deserialize fields.
local function engine_state(fx)
    local players, units, terrain = {}, {}, {}
    for pk, p in pairs(fx.players) do
        players[pk] = {
            color = p.color,
            mastery = p.mastery,
            echo = p.echo,
            seeker_card = p.seeker,
            legacy_card = p.legacy,
            hand = p.hand,
            deck = {},
            discard = {},
            banish = {},
            seeker_zone = {},
        }
    end
    for _, u in ipairs(fx.units) do
        local skills = {}
        for _, sk in ipairs(u.skills) do
            skills[#skills + 1] =
                { name = sk[1], level = sk[2], granted_by = sk[3], granted_type = sk[4], condition = sk[5] }
        end
        units[u.id] = {
            card_name = u.card,
            owner = u.owner,
            position = { u.x, 1.1, u.z },
            health = u.hp,
            max_health = u.max_hp,
            exhausted = u.exhausted,
            deployed_this_round = u.deployed,
            attachments = u.carries,
            conditions = {},
            stats = u.stats,
            skills = skills,
        }
    end
    for _, t in ipairs(fx.terrain) do
        local regions = {}
        for _, r in ipairs(t.regions) do
            regions[#regions + 1] = { kind = r[1], polygon = r[2] }
        end
        terrain[#terrain + 1] = {
            card_name = t.name,
            guid = t.guid,
            owner = "",
            position = { t.x, 1, t.z },
            skills = (function()
                local out = {}
                for _, sk in ipairs(t.skills) do
                    out[#out + 1] = { name = sk[1], level = sk[2] }
                end
                return out
            end)(),
            footprint = Geometry.make_footprint({ t.outline }, { t.x, t.z }, 0),
            regions = regions,
        }
    end
    return {
        current_phase = "action",
        round = fx.round,
        initiative = "player2",
        initiative_assigned = true,
        deployment_zone = fx.deployment_zone,
        _legacy_effects = { player1 = { fx.legacies.player1 }, player2 = { fx.legacies.player2 } },
        players = players,
        units = units,
        terrain_pieces = terrain,
        husks = {},
    }
end

---Load the live board; `fresh`: every unit unexhausted (a round start), else the autosave's own flags.
local function board(opts)
    opts = opts or {}
    _tts_mock.snapshot()
    Game.World.install({ husks = false, base_radius_of = Game.base_radius_of })
    State.init()
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    State.deserialize(engine_state(dofile(FIXTURE)))
    for uid, u in pairs(State.units) do
        u.guid = "guid_" .. uid
        if opts.fresh then
            u.exhausted = false
        end
    end
    for id, p in pairs(opts.move or {}) do
        State.units[id].position = { p[1], 1.1, p[2] }
    end
    for _, id in ipairs(opts.remove or {}) do
        State.units[id] = nil
    end
    if opts.mastery then
        State.players.player1.mastery, State.players.player2.mastery = opts.mastery[1], opts.mastery[2]
    end
    -- (Red's hand as the owner held it at 22:07: its SIZE is what the bot reads -- Andravon's Protection needs
    -- a card to discard)
    if opts.red_hand then
        State.players.player1.hand = { "Answer the Call", "Valcarist Priest", "Healing Light", "Healing Light" }
    end
    if opts.blue_hand then
        State.players.player2.hand = opts.blue_hand
    end
    for id, fields in pairs(opts.set or {}) do
        for k, v in pairs(fields) do
            State.units[id][k] = v
        end
    end
    EffectRegistry.rehydrate_after_load()
    Terrain.rehydrate_after_load()
    State.current_activation = nil
    State.pending_decision = nil
    State.active_player = "player2"
    State.activation_order =
        { player1_done = false, player2_done = false, last_player = "player1", first_activator = "player2" }
    Engagement.update()
    Bot.set_level("player2", opts.level or "hard")
    local off = opts.off
    if type(off) == "table" then
        Bot.TUNE_OFF.player2 = {}
        for _, k in ipairs(off) do
            Bot.TUNE_OFF.player2[k] = true
        end
    else
        Bot.TUNE_OFF.player2 = off and { [off] = true } or nil
    end
    -- S187 (amended): the owner's board is played with the S187 keys off (S187's own spec pins them).
    Bot.TUNE_OFF.player2 = Bot.TUNE_OFF.player2 or {}
    for _, k in ipairs(Bot.S187_KEYS) do
        Bot.TUNE_OFF.player2[k] = true
    end
end

local function teardown()
    Bot.TUNE_OFF.player2 = nil
    Bot.set_level("player2", nil)
    State.pending_decision = nil
    State.current_activation = nil
    _tts_mock.restore()
end

---Begin `uid`'s activation and return the bot's answers on its action menu (interposed prompts -- the
---opponent's swift windows -- answered with the bot's own first answer).
local function menu(uid)
    State.units[uid].exhausted = false
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
    -- (Actions.begin_activation alone raises no menu; Phases._action_activate's continuation does -- here a
    -- legacy prompt usually raises it. With none pending, the continuation's own prompt.)
    if not State.pending_decision then
        Phases._prompt_action()
    end
    for _ = 1, 8 do
        local d = State.pending_decision
        if not d or d.type == "action_choose_action" then
            break
        end
        local v = Bot.choose(d)
        State.resolve_decision(v ~= Bot.NIL and v or nil)
    end
    local d = State.pending_decision
    assert(d and d.type == "action_choose_action", "no action menu: " .. tostring(d and d.type))
    return Bot.decision_answers(d)
end

local function first_of(list, action)
    for i, a in ipairs(list) do
        if type(a.value) == "table" and a.value.action == action then
            return a, i
        end
    end
    return nil, nil
end

local function index_in(list, uid)
    for i, x in ipairs(list) do
        if x == uid then
            return i
        end
    end
    return nil
end

local function valid_charges(uid)
    local n = 0
    for _, eid in ipairs(RED) do
        local ok, v = pcall(Movement.validate_charge, uid, eid)
        if ok and type(v) == "table" and v.valid then
            n = n + 1
        end
    end
    return n
end

describe("S177 F1 (carrier_fights) -- an own relic carrier fights", function()
    after_each(teardown)

    it("F1a. the own carrier stays a KING (bars, value, order); only its post behind the front is lifted", function()
        -- (fix round, review B1: un-kinging the carrier lost the mirror 70% to 30%)
        board({})
        assert.is_true(Bot._PP.carrier(RAIDER))
        assert.is_true(Bot._PP.roles(RAIDER).king and true or false)
        assert.is_true(Bot._PP.s177_own_carrier(RAIDER))
        -- Red's Warfront Commander carries Ring of Time: an ENEMY carrier is no own carrier
        assert.is_false(Bot._PP.s177_own_carrier(COMMANDER))
        -- (the seat read is the unit's own owner, whoever is active)
        State.active_player = "player1"
        assert.is_true(Bot._PP.s177_own_carrier(RAIDER))
        State.active_player = "player2"
        local g = Bot._H.scope(function()
            return Bot._PP.post_goal(RAIDER, nil)
        end)
        assert.is_true(g == nil or g.id ~= "behind", "the carrier is posted behind the front")
        teardown()
        board({ off = "carrier_fights" })
        assert.is_true(Bot._PP.roles(RAIDER).king and true or false)
        assert.is_false(Bot._PP.s177_own_carrier(RAIDER))
        local g2 = Bot._H.scope(function()
            return Bot._PP.post_goal(RAIDER, nil)
        end)
        assert.are.equal("behind", g2 and g2.id)
    end)

    it("F1b. Boneclaw Raider (Everlasting Heart, z 11.1) walks toward the fight, not 'end activation'", function()
        board({})
        local mv = first_of(menu(RAIDER), "move")
        assert.is_not_nil(mv, "no move offered to the carrier")
        -- the enemy stands at z -3.6 .. -6.4: the walk ends nearer it
        assert.is_true(mv.value.destination[3] < 11.1 - 2, "the carrier's walk goes back")
        teardown()
        -- the old play: no move at all ("king: alone" / behind the front)
        board({ off = "carrier_fights" })
        assert.is_nil(first_of(menu(RAIDER), "move"))
    end)

    -- (fix round: on this board every one of Muq'Tovor's steps ends in this round's reach -- the joint commit
    -- refuses it, as it would any unit's; no KING bar does)
    it(
        "F1c. (guard) Muq'Tovor (Helm of Wrath, z 12.9) is held by the joint commit only, never by a king bar",
        function()
            local function reasons(off)
                board({ off = off })
                State.units[MUQ].exhausted = false
                assert(Actions.begin_activation(MUQ).valid)
                local out = {}
                for _, a in ipairs(Bot.legal_actions(MUQ, { moves = true })) do
                    if a.kind == "move" then
                        local v = Bot._H.scope(function()
                            return Bot._PP.commit(MUQ, a.destination, "move")
                        end)
                        out[#out + 1] = v.reason
                    end
                end
                return out
            end
            local on = reasons(nil)
            assert.is_true(#on > 0, "no legal move")
            for _, r in ipairs(on) do
                assert.is_falsy(tostring(r):find("^king:"), r)
            end
            teardown()
            board({ off = "carrier_fights" })
            local g = Bot._H.scope(function()
                return Bot._PP.post_goal(MUQ, nil)
            end)
            assert.are.equal("behind", g and g.id)
        end
    )
end)

describe("S177 F2 (king_engage) -- a Seeker no safer for walking strikes", function()
    after_each(teardown)

    -- Thundersteps (14/20) placed 4" from the cluster, the Revenant stepped back so it is not engaged; Red fresh.
    local MOVE = { [SEEKER] = { 2.3, 0.5 }, [REVENANT] = { 0.5, -6.5 } }

    it("F2a. the charge leads the menu when every walk leaves it as exposed", function()
        board({ fresh = true, move = MOVE })
        local list = menu(SEEKER)
        local ch, i = first_of(list, "charge")
        assert.is_not_nil(ch, "the Seeker was offered no charge")
        assert.are.equal(1, i)
        teardown()
        -- the old play: the charge is refused ("joint: no commit this round"), only walks (key "open_fight"
        -- off too: nobody is engaged and the Mauler can follow, so F5's opening would take the charge)
        board({ fresh = true, move = MOVE, off = { "king_engage", "open_fight" } })
        assert.is_nil(first_of(menu(SEEKER), "charge"))
    end)

    it("F2b. a walk out of every reach still beats a doomed charge (no suicide)", function()
        -- from (4, -1) a move to (10.6, 3.6) leaves the reach entirely. (key "open_fight" off: nobody is engaged
        -- and the Mauler can follow, so owner ruling 1 opens the fight here instead -- F5)
        board({ fresh = true, move = { [SEEKER] = { 4, -1 }, [REVENANT] = { 0.5, -6.5 } }, off = "open_fight" })
        local list = menu(SEEKER)
        assert.is_nil(first_of(list, "charge"))
        assert.is_not_nil(first_of(list, "move"))
    end)
end)

describe("S177 F3 (order_strike) -- the first activations go to the units that can strike", function()
    after_each(teardown)

    it("F3a. Primal Totem's Pray waits behind the Mauler's charge", function()
        board({ fresh = true })
        local order = Bot.unit_order("player2")
        local t, m = index_in(order, TOTEM), index_in(order, MAULER)
        assert.is_true(t ~= nil and m ~= nil)
        assert.is_true(m < t, "the totem goes ahead of a unit with a charge")
        teardown()
        board({ fresh = true, off = "order_strike" })
        order = Bot.unit_order("player2")
        assert.is_true(index_in(order, TOTEM) < index_in(order, MAULER))
    end)

    it("F3d. a 'strike' the bot would not take sets no bar: the Mauler's fed charge leaves the Totem ahead", function()
        -- Red holds its four cards: Andravon's Protection eats the Mauler's whole charge on the Revenant (3 / 2)
        -- and the Revenant strikes back (opp_answers: behind End) -- the Mauler would only walk. (F3a: Red's
        -- hand empty, the charge is real, and the Mauler goes first.)
        board({ fresh = true, red_hand = true })
        local order = Bot.unit_order("player2")
        assert.is_true(index_in(order, TOTEM) < index_in(order, MAULER), table.concat(order, " > "))
        assert.is_false(Bot._PP.s177_takes_strike(MAULER))
        -- the Seeker, in contact with the Revenant, does strike
        assert.is_true(Bot._PP.s177_takes_strike(SEEKER))
    end)

    it("F3e. the units moved below the last striker keep their order among themselves", function()
        -- Red holds its cards (the Mauler's charge is fed: no striker); the list puts the Mauler first, but the
        -- Totem's plan score is higher -- after PP.s177_order the Totem still goes before it.
        board({ fresh = true, red_hand = true })
        local list = { MAULER, TOTEM, SEEKER }
        local score = { [MAULER] = 4, [TOTEM] = 5, [SEEKER] = 3 }
        Bot._H.scope(function()
            Bot._PP.s177_order(list, score, {}, {})
        end)
        assert.is_true(
            score[SEEKER] > score[TOTEM] and score[TOTEM] > score[MAULER],
            "scores " .. score[SEEKER] .. " / " .. score[TOTEM] .. " / " .. score[MAULER]
        )
    end)

    -- The Seeker behind three own units that block every charge line (each would clear it by moving).
    local BOX = {
        [SEEKER] = { -3.5, 6.0 },
        [REVENANT] = { 0.5, -6.5 },
        [MAULER] = { -4.5, 3.2 },
        [RAIDER] = { -2.6, 3.0 },
        [MUQ] = { -6.4, 3.6 },
    }

    it("F3b. a boxed-in Seeker goes after the units that block it", function()
        board({ fresh = true, move = BOX })
        -- the premise: no charge now, four once the blockers stand aside
        assert.are.equal(0, valid_charges(SEEKER))
        local order = Bot.unit_order("player2")
        local s = index_in(order, SEEKER)
        assert.is_true(s > index_in(order, MAULER), "the Seeker goes before the Mauler blocking it")
        assert.is_true(s > index_in(order, RAIDER), "the Seeker goes before the Raider blocking it")
        teardown()
        -- the old play (every S177 key off: today's bot): the Seeker goes ahead of the units that box it in.
        -- (fix round: the draft asserted "the Seeker goes first", true only while carrier_fights un-kinged the
        -- carriers; today's order puts Muq'Tovor, a king, first.)
        board({ fresh = true, move = BOX, off = Bot.S177_KEYS })
        local old = Bot.unit_order("player2")
        local so = index_in(old, SEEKER)
        assert.is_true(so < index_in(old, MAULER) and so < index_in(old, RAIDER), table.concat(old, " > "))
    end)

    it("F3c. PP.s177_strike names the blockers", function()
        board({ fresh = true, move = BOX })
        local ok, cut = Bot._PP.s177_strike(SEEKER)
        assert.is_false(ok)
        assert.is_true(cut[MAULER] or cut[RAIDER] or false)
        assert.is_nil(cut[TOTEM], "a stationary unit is no blocker that can move away")
    end)
end)

describe("S177 F4 (rally_deploy) -- reinforcements keep the Seeker's charge lines open", function()
    after_each(teardown)

    ---Round 4 deploy for Blue: three front reinforcements, the Seeker standing 4" behind the totem.
    local function deploy_three(off)
        board({ move = { [SEEKER] = { -3.5, 4.0 }, [REVENANT] = { 0.5, -6.5 } }, off = off })
        for _, u in pairs(State.units) do
            u.deployed_this_round = false
            u.exhausted = false
        end
        State.round = 4
        State.current_phase = "deploy"
        local card = "Muq'Tovor, Bodybreaker"
        State.deploy_state = { staged = { player2 = { { card_name = card, card_guid = "staged1" } } } }
        Engagement.update()
        assert.are.equal(4, valid_charges(SEEKER))
        for n = 1, 3 do
            local plan = Bot._PP.dp_place_plan("player2")
            local p = assert(plan and plan.points[1], "no deploy point")
            local uid = "reinf_" .. n
            State.add_test_unit({
                unit_id = uid,
                owner = "player2",
                card_name = card,
                position = { p[1], 1.1, p[3] },
                stats = Bridge._map_card_stats(CARD_DB[card]),
                skills = {},
                max_health = 18,
                health = 18,
            })
            State.units[uid].deployed_this_round = true
            State.units[uid].guid = "guid_" .. uid
            Engagement.update()
            Bot.eval_reset()
        end
        return valid_charges(SEEKER)
    end

    it("F4a. after three placements the Seeker keeps all four charges", function()
        assert.are.equal(4, deploy_three())
    end)

    it("F4b. the old placement blocks three of them", function()
        local ok, n = pcall(deploy_three, "rally_deploy")
        assert.is_true(ok, tostring(n))
        assert.is_true(n <= 1, "the old placement left " .. tostring(n) .. " charges")
    end)
end)

describe("S177 F1d (carrier_fights) -- ahead near the win, the carrier is parked again", function()
    after_each(teardown)

    it("30 mastery and more than the other seat: parked again; 29, or level with it: not", function()
        board({ mastery = { 20, 30 } })
        assert.is_false(Bot._PP.s177_own_carrier(RAIDER))
        teardown()
        board({ mastery = { 20, 29 } })
        assert.is_true(Bot._PP.s177_own_carrier(RAIDER))
        teardown()
        board({ mastery = { 30, 30 } })
        assert.is_true(Bot._PP.s177_own_carrier(RAIDER))
    end)

    it("a carried Seeker stays a king, and is no own carrier (its post rules are the Seeker's)", function()
        board({})
        State.units[SEEKER].attachments = { "Everlasting Heart" }
        assert.is_true(Bot._PP.roles(SEEKER).king and true or false)
        assert.is_false(Bot._PP.s177_own_carrier(SEEKER))
    end)
end)

-- The cluster as the owner held it before contact: the Revenant back in the block, Thundersteps 5" short of it.
local OPEN = { [SEEKER] = { 1.5, 1.5 }, [REVENANT] = { -3.5, -7.8 } }

---`uid`'s PP.commit verdict on its legal charge at `tid` (its activation begun first when it is not).
local function charge_verdict(uid, tid)
    local act = State.current_activation
    if not (act and act.unit_id == uid) then
        State.units[uid].exhausted = false
        local r = Actions.begin_activation(uid)
        assert(r and r.valid, "activation refused")
    end
    local found = nil
    for _, a in ipairs(Bot.legal_actions(uid, { moves = true })) do
        if a.kind == "charge" and a.target_id == tid then
            found = a
        end
    end
    assert(found, "no legal charge on " .. tostring(tid))
    return Bot._H.scope(function()
        return Bot._PP.commit(uid, found.destination, "charge", tid)
    end)
end

describe("S177 F5 (open_fight) -- the bot starts the fight at poor odds (owner ruling 1)", function()
    after_each(teardown)

    -- The opening board, the Mauler brought up to (1.5, -2.5): it has a door charge on the Revenant, and the
    -- Seeker (5" short of the block) can strike the Revenant too -- the group. A Seeker / relic carrier is a king:
    -- it opens only where the strike pays for what it risks (fix round, review M3), so here the Mauler opens.
    local MOPEN = { [SEEKER] = OPEN[SEEKER], [REVENANT] = OPEN[REVENANT], [MAULER] = { 1.5, -2.5 } }

    ---The landing of `uid`'s legal charge on `tid` (its activation begun first).
    local function charge_dest(uid, tid)
        local act = State.current_activation
        if not (act and act.unit_id == uid) then
            State.units[uid].exhausted = false
            assert(Actions.begin_activation(uid).valid)
        end
        for _, a in ipairs(Bot.legal_actions(uid, { moves = true })) do
            if a.kind == "charge" and a.target_id == tid then
                return a.destination
            end
        end
        error("no legal charge on " .. tostring(tid))
    end

    local function open_of(uid, tid, out)
        local p = charge_dest(uid, tid)
        return Bot._H.scope(function()
            return Bot._PP.s177_open(uid, p, tid, out or { gain = 1, p_kill = 0 })
        end)
    end

    it("F5a. the Mauler opens on the Revenant with the Seeker to follow, ahead of every walk", function()
        -- (S186 key "real_follower": the Seeker "follower" of this opening is a king whose own landing verdict
        -- refuses the charge -- the follower that never comes, live game 2026-11-28 R3 -- so S186 drops the
        -- opening; the S177 rule itself is pinned with that key off, and S186's own spec pins the drop)
        board({ fresh = true, move = MOPEN, off = "real_follower" })
        -- the premise: nobody engaged
        for uid in pairs(State.units) do
            assert.is_false(Engagement.is_engaged(uid))
        end
        local list = menu(MAULER)
        local ch, i = first_of(list, "charge")
        assert.is_not_nil(ch, "no charge offered")
        assert.are.equal(1, i)
        assert.are.equal("open: starts the fight", charge_verdict(MAULER, Bot._PP.answer_target(ch)).reason)
        local v = charge_verdict(MAULER, REVENANT)
        assert.are.equal("open: starts the fight", v.reason)
        assert.is_true(v.survive < 0.1, "the plain survive " .. tostring(v.survive))
        assert.is_true(v.open_survive > 0.3 and v.open_survive < 0.7, "split " .. tostring(v.open_survive))
        teardown()
        -- the old play: refused ("joint: no commit this round"; king_engage off too -- it brings back a charge
        -- that is no worse than every walk, F2)
        board({ fresh = true, move = MOPEN, off = { "open_fight", "king_engage" } })
        assert.is_nil(first_of(menu(MAULER), "charge"))
    end)

    it("F5a2 (S186 real_follower). a king never counts as a follower, even with a door landing", function()
        -- (the Mauler at (3, -2), clear of the Seeker's line, as in F5d: the Seeker has a landing on the Revenant)
        board({
            fresh = true,
            move = { [SEEKER] = OPEN[SEEKER], [REVENANT] = OPEN[REVENANT], [MAULER] = { 3.0, -2.0 } },
        })
        assert.is_table(Movement.charge_door_landing(SEEKER, REVENANT), "the fixture: a landing")
        assert.is_false(Bot._H.scope(function()
            return Bot._PP.s186_real_strike(SEEKER, REVENANT, "charge")
        end))
        -- (in play the Mauler is the active unit and already exhausted: the Seeker's own verdict could open
        -- nothing with it -- review RV-F5a2 -- so a king follower would never come; the opening is refused)
        State.units[MAULER].exhausted = false
        assert(Actions.begin_activation(MAULER).valid)
        local r = Bot._H.scope(function()
            local land = Movement.charge_door_landing(SEEKER, REVENANT)
            return {
                ok = Bot._PP.s177_commit(SEEKER, land, "charge", REVENANT).ok,
                fol = Bot._PP.s177_followers(SEEKER, REVENANT),
            }
        end)
        assert.are.equal(0, r.fol, "the exhausted opener is no follower of the Seeker")
        assert.is_false(r.ok)
        assert.is_falsy(tostring(charge_verdict(MAULER, REVENANT).reason):find("^open:"))
    end)

    it("F5a3 (S186 review RV-JOIN). once the Mauler is in, the Seeker has no door landing on the Revenant", function()
        for _, mv in ipairs({
            { [SEEKER] = OPEN[SEEKER], [REVENANT] = OPEN[REVENANT], [MAULER] = { 3.0, -2.0 } },
            MOPEN,
        }) do
            board({ fresh = true, move = mv })
            local mland = Movement.charge_door_landing(MAULER, REVENANT)
            assert.is_table(mland, "the Mauler's landing")
            State.units[MAULER].position = { mland[1], mland[2] or 1.1, mland[3] }
            State.units[MAULER].exhausted = true
            Engagement.update()
            assert.is_nil(Movement.charge_door_landing(SEEKER, REVENANT))
            teardown()
        end
    end)

    it("F5b. nobody else will strike the Revenant this round: no opening (never a lone charge at poor odds)", function()
        -- the Seeker sent to the far corner, the carriers off the board: only the Mauler reaches the cluster
        local mv = { [SEEKER] = { 13, 13 }, [REVENANT] = OPEN[REVENANT], [MAULER] = MOPEN[MAULER] }
        board({ fresh = true, move = mv, remove = { RAIDER, MUQ } })
        assert.is_falsy(tostring(charge_verdict(MAULER, REVENANT).reason):find("^open:"))
        teardown()
        board({ fresh = true, move = mv, remove = { RAIDER, MUQ }, off = "king_engage" })
        assert.is_nil(first_of(menu(MAULER), "charge"))
        -- (the group rule itself, not the survive bar: every bar at 0, still no opening)
        teardown()
        board({ fresh = true, move = mv, remove = { RAIDER, MUQ } })
        local kb, pb = Bot.TUNE.OPEN_KING_SURVIVE, Bot.TUNE.OPEN_SURVIVE
        Bot.TUNE.OPEN_KING_SURVIVE, Bot.TUNE.OPEN_SURVIVE = 0, 0
        local why = open_of(MAULER, REVENANT)
        Bot.TUNE.OPEN_KING_SURVIVE, Bot.TUNE.OPEN_SURVIVE = kb, pb
        assert.is_nil(why)
    end)

    it("F5c. ahead (32 to 20): no opening", function()
        board({ fresh = true, move = MOPEN, mastery = { 20, 32 } })
        assert.is_nil(open_of(MAULER, REVENANT))
        teardown()
        -- (S186 "real_follower" off: the king follower, see F5a)
        board({ fresh = true, move = MOPEN, mastery = { 20, 20 }, off = "real_follower" })
        assert.are.equal("open: starts the fight", open_of(MAULER, REVENANT))
    end)

    it("F5d. the bars: the Mauler needs OPEN_SURVIVE; a Seeker OPEN_KING_SURVIVE AND a strike that pays", function()
        -- (S186 "real_follower" off: the king follower, see F5a)
        board({ fresh = true, move = MOPEN, off = "real_follower" })
        local split = charge_verdict(MAULER, REVENANT).open_survive
        -- (a king's bar does not apply to the Mauler)
        local old = Bot.TUNE.OPEN_KING_SURVIVE
        Bot.TUNE.OPEN_KING_SURVIVE = split + 0.01
        assert.are.equal("open: starts the fight", charge_verdict(MAULER, REVENANT).reason)
        Bot.TUNE.OPEN_KING_SURVIVE = old
        old = Bot.TUNE.OPEN_SURVIVE
        Bot.TUNE.OPEN_SURVIVE = split + 0.01
        local v = charge_verdict(MAULER, REVENANT)
        Bot.TUNE.OPEN_SURVIVE = old
        assert.are_not.equal("open: starts the fight", v.reason)
        teardown()
        -- the Seeker (the Mauler at (3, -2), clear of its line, to follow): its split passes the 0.5 bar, but the
        -- strike (gain 1.6) does not pay for what a Seeker risks there -- no opening
        board({
            fresh = true,
            move = { [SEEKER] = OPEN[SEEKER], [REVENANT] = OPEN[REVENANT], [MAULER] = { 3.0, -2.0 } },
        })
        local sv = charge_verdict(SEEKER, REVENANT)
        assert.is_falsy(tostring(sv.reason):find("^open:"), sv.reason)
        -- (review 2 F1: a king is judged on its PLAIN survive -- here under the 0.5 bar)
        local rec = { gain = sv.gain, p_kill = sv.p_kill, survive = sv.survive }
        assert.is_nil(open_of(SEEKER, REVENANT, rec))
        assert.are.equal(sv.survive, rec.open_survive)
        -- (living there and worth 100, it would open; living there and worth its 1.6, not)
        assert.are.equal(
            "open: starts the fight",
            open_of(SEEKER, REVENANT, { gain = 100, p_kill = sv.p_kill, survive = 0.6 })
        )
        assert.is_nil(open_of(SEEKER, REVENANT, { gain = sv.gain, p_kill = sv.p_kill, survive = 0.6 }))
    end)

    it("F5i. a follower is a unit that WILL strike the target: door, not exhausted, not the fed kind", function()
        board({ fresh = true, move = MOPEN })
        local n = Bot._H.scope(function()
            return Bot._PP.s177_followers(SEEKER, REVENANT)
        end)
        assert.is_true(n >= 1, "the Mauler follows the Seeker")
        local m_before = n
        teardown()
        -- the Mauler exhausted: no follower
        board({ fresh = true, move = MOPEN, set = { [MAULER] = { exhausted = true } } })
        assert.are.equal(
            m_before - 1,
            Bot._H.scope(function()
                return Bot._PP.s177_followers(SEEKER, REVENANT)
            end)
        )
        teardown()
        -- Red holding its cards: the Mauler's charge on the Revenant is fed (Andravon eats its 3 / 2): no follower
        board({ fresh = true, move = MOPEN, red_hand = true })
        assert.are.equal(
            m_before - 1,
            Bot._H.scope(function()
                return Bot._PP.s177_followers(SEEKER, REVENANT)
            end)
        )
    end)

    it("F5e. the Mauler joins the Seeker's fight on the Revenant (an own unit engaged with it)", function()
        board({ fresh = true })
        assert.is_true(Engagement.is_engaged_with(SEEKER, REVENANT))
        local v = charge_verdict(MAULER, REVENANT)
        assert.are.equal("open: joins the fight", v.reason)
        assert.is_true(v.open_survive >= Bot.TUNE.OPEN_SURVIVE)
        -- (the Mauler is no king: OPEN_SURVIVE is its bar, OPEN_KING_SURVIVE is not)
        local split = v.open_survive
        local old = Bot.TUNE.OPEN_KING_SURVIVE
        Bot.TUNE.OPEN_KING_SURVIVE = split + 0.01
        v = charge_verdict(MAULER, REVENANT)
        Bot.TUNE.OPEN_KING_SURVIVE = old
        assert.are.equal("open: joins the fight", v.reason)
        old = Bot.TUNE.OPEN_SURVIVE
        Bot.TUNE.OPEN_SURVIVE = split + 0.01
        v = charge_verdict(MAULER, REVENANT)
        Bot.TUNE.OPEN_SURVIVE = old
        assert.are_not.equal("open: joins the fight", v.reason)
        -- the shipped plain bar (0.3) at a share of one: the split is 0.4 .. 0.6, so it joins -- a bar of 0.6 would not
        old = Bot.TUNE.OPEN_SHARE_MAX
        Bot.TUNE.OPEN_SHARE_MAX = 1
        v = charge_verdict(MAULER, REVENANT)
        Bot.TUNE.OPEN_SHARE_MAX = old
        assert.is_true(v.open_survive > 0.4 and v.open_survive < 0.6, tostring(v.open_survive))
        assert.are.equal("open: joins the fight", v.reason)
        teardown()
        board({ fresh = true, off = "open_fight" })
        assert.are.equal("joint: no commit this round", charge_verdict(MAULER, REVENANT).reason)
    end)

    it("F5g. PP.plan_menu puts the BEST opening before End (and none with the key off)", function()
        -- (a synthetic menu { End, the charge on the Revenant, the charge on the Commander }: both open; the
        -- Commander (Ring of Time: gain 6.6) nets more than the Revenant (gain 0.8))
        -- (S186 "real_follower" off: the king follower, see F5a)
        local function first_after_plan(off)
            board({ fresh = true, move = MOPEN, off = off and { off, "real_follower" } or "real_follower" })
            local d_rev, d_cmd = charge_dest(MAULER, REVENANT), charge_dest(MAULER, COMMANDER)
            local d = { type = "action_choose_action", player_key = "player2", context = { unit_id = MAULER, ap = 2 } }
            local list = {
                { value = "end", label = "end" },
                { value = { action = "charge", destination = d_rev }, label = "charge " .. REVENANT },
                { value = { action = "charge", destination = d_cmd }, label = "charge " .. COMMANDER },
            }
            local out = Bot._PP.plan_menu(d, "player2", list)
            return out[1].label
        end
        assert.are.equal("charge " .. COMMANDER, first_after_plan(nil))
        teardown()
        assert.are.equal("end", first_after_plan("open_fight"))
    end)

    -- The verifier's board B4b: the Valcarist Priest (8 hp) with the Commander and the Revenant beside it, both
    -- Crossbowmen, all fresh; the Raider (relic carrier, a king) and the Mauler 5.5" away.
    local B4B = {
        ["deployed_valcarist_priest_1"] = { 0.0, 0.0 },
        [COMMANDER] = { -1.6, -1.0 },
        [REVENANT] = { 1.6, -1.0 },
        [RAIDER] = { 1.5, 5.5 },
        [MAULER] = { -1.5, 5.5 },
    }
    local PRIEST = "deployed_valcarist_priest_1"

    it(
        "F5j. a KING opens on its PLAIN survival: the relic carrier does not charge the Priest's block (review 2 F1)",
        function()
            board({ fresh = true, remove = { SEEKER, MUQ }, move = B4B })
            local v = charge_verdict(RAIDER, PRIEST)
            assert.is_falsy(tostring(v.reason):find("^open:"), v.reason)
            assert.is_true(v.survive < Bot.TUNE.OPEN_KING_SURVIVE, "plain survive " .. tostring(v.survive))
            -- (the price, too, on the plain survival: worth 100 the strike pays and it opens)
            local rec = { gain = 100, p_kill = v.p_kill, survive = 0.6 }
            assert.are.equal("open: starts the fight", open_of(RAIDER, PRIEST, rec))
            assert.are.equal(0.6, rec.open_survive)
            rec = { gain = 100, p_kill = v.p_kill, survive = 0.45 }
            assert.is_nil(open_of(RAIDER, PRIEST, rec))
            -- (the price's multiple: at plain survive 0.6 the price is value x 0.4 -- a gain just under it is no
            -- opening, just over it is)
            local value = Bot._H.scope(function()
                return Bot._PP.value_at_risk(RAIDER)
            end)
            assert.is_nil(open_of(RAIDER, PRIEST, { gain = value * 0.4 - 0.01, p_kill = v.p_kill, survive = 0.6 }))
            assert.are.equal(
                "open: starts the fight",
                open_of(RAIDER, PRIEST, { gain = value * 0.4 + 0.01, p_kill = v.p_kill, survive = 0.6 })
            )
        end
    )

    it("F5k. on that board the Mauler (no king) still opens on the split, with a real striker to follow", function()
        -- (S186 "real_follower" off: the follower is the Raider, a relic carrier -- a king, see F5a)
        board({ fresh = true, remove = { SEEKER, MUQ }, move = B4B, off = "real_follower" })
        local v = charge_verdict(MAULER, PRIEST)
        assert.are.equal("open: starts the fight", v.reason)
        assert.is_true(Bot._H.scope(function()
            return Bot._PP.s177_followers(MAULER, PRIEST)
        end) >= 1)
    end)

    it("F5f. with an own unit engaged elsewhere, a charge on another enemy opens nothing", function()
        -- (S186 "real_follower" off: the king follower, see F5a)
        board({ fresh = true, move = MOPEN, off = "real_follower" })
        -- (control: nobody engaged, the Seeker can follow -- an opening on the Commander)
        assert.are.equal("open: starts the fight", open_of(MAULER, COMMANDER))
        teardown()
        -- the Seeker in contact with the Revenant: the fight is on, and not with the Commander
        board({
            fresh = true,
            move = { [SEEKER] = { -3.5, -9.0 }, [REVENANT] = OPEN[REVENANT], [MAULER] = MOPEN[MAULER] },
        })
        assert.is_true(Engagement.is_engaged_with(SEEKER, REVENANT))
        assert.is_false(Engagement.is_engaged(COMMANDER))
        assert.is_nil(open_of(MAULER, COMMANDER))
        -- (and a charge that does nothing never opens)
        teardown()
        board({ fresh = true, move = MOPEN })
        assert.is_nil(open_of(MAULER, COMMANDER, { gain = 0, p_kill = 0 }))
    end)
end)

describe("S177 F6 (seeker_front) -- the returning Seeker deploys by the fight (owner ruling 2)", function()
    after_each(teardown)

    ---Round 4 deploy for Blue: Thundersteps fell in round 3 and comes back; the Mauler holds the Revenant.
    local function deploy_seeker(card, off, extra_move, bar)
        local mv = { [MAULER] = { -0.1, -2.6 } }
        for k, v in pairs(extra_move or {}) do
            mv[k] = v
        end
        board({ remove = { SEEKER }, move = mv, off = off })
        for _, u in pairs(State.units) do
            u.deployed_this_round = false
            u.exhausted = false
        end
        State.round = 4
        State.current_phase = "deploy"
        State.deploy_state = { staged = { player2 = { { card_name = card, card_guid = "staged1" } } } }
        Engagement.update()
        assert.is_true(Engagement.is_engaged(MAULER))
        -- (a survive bar for this plan only: set after board() took its snapshot, put back before teardown)
        local kept = Bot.TUNE.OPEN_KING_SURVIVE
        Bot.TUNE.OPEN_KING_SURVIVE = bar or kept
        local okp, plan = pcall(Bot._PP.dp_place_plan, "player2")
        Bot.TUNE.OPEN_KING_SURVIVE = kept
        assert(okp and plan, "no plan: " .. tostring(plan))
        local p = assert(plan.points[1], "no point")
        local m = State.units[MAULER]
        local gap = math.sqrt((p[1] - m.position[1]) ^ 2 + (p[3] - m.position[3]) ^ 2)
        return p, gap
    end

    it("F6a. Thundersteps (melee) is placed by the engaged Mauler (the Totem's Rally ring), not in the zone", function()
        local _, gap = deploy_seeker("Thundersteps")
        assert.is_true(gap <= 5, "the Seeker is placed " .. string.format("%.1f", gap) .. " from the fight")
        teardown()
        local _, old = deploy_seeker("Thundersteps", "seeker_front")
        assert.is_true(old > gap + 4, "the old placement already stood by the fight: " .. string.format("%.1f", old))
    end)

    it("F6c. the point by the fight passes the Seeker's 0.5 survive bar (split exposure)", function()
        local p = deploy_seeker("Thundersteps")
        local ctx = Bot._PP.dp_ctx("player2")
        local surv = Bot._H.scope(function()
            return Bot._PP.s177_deploy_survive("player2", "Thundersteps", p, 0.6, ctx)
        end)
        assert.is_true(surv >= Bot.TUNE.OPEN_KING_SURVIVE, "survive " .. tostring(surv))
    end)

    it("F6d. with no point near the fight the Seeker likely lives at, the old (back) point (review M5)", function()
        -- (the bar raised past every point: the 22:07 Red block cannot threaten a 20-hp Seeker enough on its
        -- own -- the near point reads 0.99 even with the whole block brought round it)
        local p1 = deploy_seeker("Thundersteps", nil, nil, 1.01)
        teardown()
        local p2 = deploy_seeker("Thundersteps", "seeker_front")
        assert.are.same(p2, p1)
    end)

    it("F6b. a ranged Seeker keeps its back offset (Londriel, RNG 8: the same point either way)", function()
        local p1 = deploy_seeker("Londriel, Spellwarden")
        teardown()
        local p2 = deploy_seeker("Londriel, Spellwarden", "seeker_front")
        assert.are.same(p2, p1)
    end)
end)

describe("S177 F7 (join_move) -- a unit walks into a fight an own unit is in (owner ruling 1)", function()
    after_each(teardown)

    -- The owner's board with every d20 at 6 (S177 round table): Thundersteps has struck the Revenant twice and
    -- not killed it (7 / 12 left; its Adrenaline Rush spent), the Priest has shot; the Mauler's only charge is
    -- the fed one.
    local AFTER = {
        [SEEKER] = { exhausted = true },
        ["deployed_valcarist_priest_1"] = { exhausted = true },
        [REVENANT] = { health = 7 },
    }

    local function revenant_gap(dest)
        local r = State.units[REVENANT]
        local m = State.units[MAULER]
        local d = math.sqrt((dest[1] - r.position[1]) ^ 2 + (dest[3] - r.position[3]) ^ 2)
        return d - Movement.base_radius_of(r) - Movement.base_radius_of(m)
    end

    it("F7a. the Mauler walks into reach of the Revenant the Seeker holds (the old play ends its turn)", function()
        board({ fresh = true, red_hand = true, blue_hand = {}, set = AFTER })
        local list = menu(MAULER)
        local v = list[1] and list[1].value
        assert.is_true(
            type(v) == "table" and v.action == "move",
            "first answer: " .. tostring(list[1] and list[1].label)
        )
        assert.is_true(revenant_gap(v.destination) <= 1.0 + 1e-6, "ends " .. revenant_gap(v.destination) .. "in away")
        teardown()
        board({ fresh = true, red_hand = true, blue_hand = {}, set = AFTER, off = "join_move" })
        local old = menu(MAULER)
        local ov = old[1] and old[1].value
        assert.is_false(type(ov) == "table" and ov.action == "move" and revenant_gap(ov.destination) <= 1.0 + 1e-6)
    end)

    it("F7b. the guards: ahead, or with no own unit engaged, there is no join", function()
        board({ fresh = true, red_hand = true, blue_hand = {}, set = AFTER, mastery = { 20, 32 } })
        local m = State.units[MAULER]
        local r = State.units[REVENANT]
        local p = { r.position[1], 1.1, r.position[3] + Movement.base_radius_of(r) + Movement.base_radius_of(m) + 0.5 }
        assert.is_nil(Bot._H.scope(function()
            return Bot._PP.s177_join(MAULER, p, {})
        end))
        teardown()
        board({ fresh = true, red_hand = true, blue_hand = {}, set = AFTER })
        local rec = {}
        assert.are.equal(
            "join: moves into the fight",
            Bot._H.scope(function()
                return Bot._PP.s177_join(MAULER, p, rec)
            end)
        )
        -- (the survive bar: just above the split survive, no join)
        local old = Bot.TUNE.OPEN_SURVIVE
        Bot.TUNE.OPEN_SURVIVE = rec.join_survive + 0.01
        local why = Bot._H.scope(function()
            return Bot._PP.s177_join(MAULER, p, {})
        end)
        Bot.TUNE.OPEN_SURVIVE = old
        assert.is_nil(why)
        -- (melee reach: 3" off the Revenant's base is no join)
        local far = { r.position[1], 1.1, r.position[3] + Movement.base_radius_of(r) + Movement.base_radius_of(m) + 3 }
        assert.is_nil(Bot._H.scope(function()
            return Bot._PP.s177_join(MAULER, far, {})
        end))
        teardown()
        board({ fresh = true, red_hand = true, blue_hand = {}, set = AFTER, move = { [SEEKER] = { 1.5, 1.5 } } })
        assert.is_false(Engagement.is_engaged(SEEKER))
        assert.is_nil(Bot._H.scope(function()
            return Bot._PP.s177_join(MAULER, p, {})
        end))
    end)
end)

describe("S177 fix round -- the review's board and the guards no case read before", function()
    after_each(teardown)

    it(
        "F2c. doomed either way: a lone Seeker with no walk out still charges (king_engage -- NOT an opening)",
        function()
            -- review M2 / owner call W-D: open_fight's "never a lone charge" is about OPENING at poor odds; king_engage
            -- is "doomed either way" (owner fault 2: it "refuses to attack it, even if it has no better action")
            board({
                fresh = true,
                move = { [SEEKER] = { 2.3, 0.5 }, [REVENANT] = { 0.5, -6.5 }, [MAULER] = { 13, 13 } },
                remove = { RAIDER, MUQ },
            })
            local list = menu(SEEKER)
            local ch, i = first_of(list, "charge")
            assert.is_not_nil(ch, "no charge")
            assert.are.equal(1, i)
            assert.is_falsy(tostring(charge_verdict(SEEKER, Bot._PP.answer_target(ch)).reason):find("^open:"))
            teardown()
            board({
                fresh = true,
                move = { [SEEKER] = { 2.3, 0.5 }, [REVENANT] = { 0.5, -6.5 }, [MAULER] = { 13, 13 } },
                remove = { RAIDER, MUQ },
                off = "king_engage",
            })
            assert.is_nil(first_of(menu(SEEKER), "charge"))
        end
    )

    it("K1. PP.better_strikes: a refused charge with no gain never comes back; a better net one does", function()
        board({ fresh = true })
        local u = State.units[MAULER]
        local A = { target_id = "a", destination = { 1, 1.1, 1 } }
        local B = { target_id = "b", destination = { 2, 1.1, 2 } }
        local real = Bot._PP.s177_commit
        Bot._PP.s177_commit = function(_, p, action)
            if action == "stay" or action == "move" then
                return { gain = 0, risk = 10, ok = true }
            end
            if p == A.destination then
                return { gain = 0, risk = 0, ok = false }
            end
            return { gain = 1, risk = 5, ok = false }
        end
        local ok, out = pcall(Bot._PP.better_strikes, MAULER, { A, B }, {}, { { destination = u.position } })
        Bot._PP.s177_commit = real
        assert(ok, tostring(out))
        assert.are.equal(1, #out)
        assert.are.equal(B, out[1])
    end)

    it("K2. king_engage asks nothing when the menu has an attack", function()
        board({ fresh = true })
        State.units[MAULER].exhausted = false
        assert.is_true(Actions.begin_activation(MAULER).valid)
        local calls, reached = 0, 0
        local real_bs, real_la, real_fc = Bot._PP.better_strikes, Bot.legal_actions, Bot._PP.filter_charges
        Bot._PP.better_strikes = function()
            calls = calls + 1
            return {}
        end
        Bot.legal_actions = function()
            reached = reached + 1
            return {
                { kind = "attack", target_id = REVENANT, attack_type = "melee" },
                { kind = "charge", target_id = COMMANDER, destination = { -3, 1.1, -3.4 } },
            }
        end
        Bot._PP.filter_charges = function()
            return {}
        end
        local d = { type = "action_choose_action", player_key = "player2", context = { unit_id = MAULER, ap = 2 } }
        local ok, err = pcall(Bot.decision_answers, d)
        Bot._PP.better_strikes, Bot.legal_actions, Bot._PP.filter_charges = real_bs, real_la, real_fc
        assert(ok, tostring(err))
        assert.is_true(reached > 0, "the menu was not built")
        assert.are.equal(0, calls)
        -- (control: with no attack on the menu it is asked)
        State.units[MAULER].exhausted = false
        Bot._PP.better_strikes = function()
            calls = calls + 1
            return {}
        end
        Bot.legal_actions = function()
            return { { kind = "charge", target_id = COMMANDER, destination = { -3, 1.1, -3.4 } } }
        end
        Bot._PP.filter_charges = function()
            return {}
        end
        ok, err = pcall(Bot.decision_answers, d)
        Bot._PP.better_strikes, Bot.legal_actions, Bot._PP.filter_charges = real_bs, real_la, real_fc
        assert(ok, tostring(err))
        assert.are.equal(1, calls)
    end)

    it("K3. the split survive: a likely kill of the target takes ITS line out, and only its", function()
        board({
            fresh = true,
            move = { [SEEKER] = { 1.5, 1.5 }, [REVENANT] = { -3.5, -7.8 }, [MAULER] = { 1.5, -2.5 } },
        })
        State.units[MAULER].exhausted = false
        assert(Actions.begin_activation(MAULER).valid)
        local p = nil
        for _, a in ipairs(Bot.legal_actions(MAULER, { moves = true })) do
            if a.kind == "charge" and a.target_id == REVENANT then
                p = a.destination
            end
        end
        assert(p, "no charge")
        Bot._H.scope(function()
            local x = Bot._PP.exposure(MAULER, p)
            local w = 1 / (1 + 1)
            local rest = {}
            local had = false
            for _, l in ipairs(x.threats.now) do
                if l.uid == REVENANT then
                    had = true
                else
                    local m = { [0] = 1 - w }
                    for d, q in pairs(l.alive or {}) do
                        m[d] = (m[d] or 0) + w * q
                    end
                    rest[#rest + 1] = { alive = m }
                end
            end
            assert.is_true(had, "the Revenant threatens the landing")
            local want = Bot._PP.survival(rest, tonumber(State.units[MAULER].health))
            local got = Bot._PP.s177_split_survive(MAULER, p, REVENANT, 1, 1)
            assert.is_true(math.abs(got - want) < 1e-9, got .. " vs " .. want)
        end)
    end)

    it("K4. the commit memo keys the target: two charges landing on one point keep their own verdicts", function()
        board({
            fresh = true,
            move = { [SEEKER] = { 1.5, 1.5 }, [REVENANT] = { -3.5, -7.8 }, [MAULER] = { 1.5, -2.5 } },
        })
        Bot._H.scope(function()
            local p = { -3.0, 1.1, -5.5 }
            local a = Bot._PP.s177_commit(MAULER, p, "charge", REVENANT)
            local b = Bot._PP.s177_commit(MAULER, p, "charge", COMMANDER)
            assert.are_not.equal(a, b)
            assert.are_not.equal(a.gain, b.gain)
        end)
    end)

    it("K5. join_move: within melee reach only (0.3 past it is no join); an engaged unit never joins", function()
        board({ fresh = true, red_hand = true, blue_hand = {}, set = { [REVENANT] = { health = 7 } } })
        local m = State.units[MAULER]
        local r = State.units[REVENANT]
        local rr = Movement.base_radius_of(r) + Movement.base_radius_of(m)
        local melee = Bot._H.scope(function()
            return Bot._PP.snapshot().by_uid[MAULER].melee
        end)
        local inside = { r.position[1], 1.1, r.position[3] + rr + melee - 0.2 }
        local outside = { r.position[1], 1.1, r.position[3] + rr + melee + 0.3 }
        assert.are.equal(
            "join: moves into the fight",
            Bot._H.scope(function()
                return Bot._PP.s177_join(MAULER, inside, {})
            end)
        )
        assert.is_nil(Bot._H.scope(function()
            return Bot._PP.s177_join(MAULER, outside, {})
        end))
        teardown()
        -- the Mauler in contact with the Revenant too: the Seeker (engaged) is offered no join
        board({ fresh = true, red_hand = true, move = { [MAULER] = { -0.1, -2.6 } } })
        assert.is_true(Engagement.is_engaged(MAULER) and Engagement.is_engaged(SEEKER))
        local sp = State.units[SEEKER].position
        assert.is_nil(Bot._H.scope(function()
            return Bot._PP.s177_join(SEEKER, { sp[1], sp[2], sp[3] }, {})
        end))
    end)

    it(
        "K6. join moves come nearest the enemy first; PP.plan_menu fronts a join past a walk that joins nothing",
        function()
            board({
                fresh = true,
                red_hand = true,
                blue_hand = {},
                set = {
                    [SEEKER] = { exhausted = true },
                    ["deployed_valcarist_priest_1"] = { exhausted = true },
                    [REVENANT] = { health = 7 },
                },
            })
            State.units[MAULER].exhausted = false
            assert(Actions.begin_activation(MAULER).valid)
            local jm = Bot._H.scope(function()
                return Bot._PP.s177_join_moves(MAULER)
            end)
            assert.is_true(#jm >= 1, "no join move")
            local r = State.units[REVENANT]
            local function gap(mv)
                local p = mv.destination
                return math.sqrt((p[1] - r.position[1]) ^ 2 + (p[3] - r.position[3]) ^ 2)
            end
            if #jm >= 2 then
                assert.is_true(gap(jm[1]) <= gap(jm[2]) + 1e-9)
            end
            local back = { State.units[MAULER].position[1], 1.1, State.units[MAULER].position[3] + 3 }
            local d = { type = "action_choose_action", player_key = "player2", context = { unit_id = MAULER, ap = 2 } }
            local list = {
                { value = { action = "move", destination = back }, label = "move back" },
                { value = { action = "move", destination = jm[1].destination }, label = "move join" },
                { value = "end", label = "end" },
            }
            local out = Bot._PP.plan_menu(d, "player2", list)
            assert.are.equal("move join", out[1].label)
        end
    )

    it("K7. order_strike: an urgent unit and a late striker keep their places", function()
        board({ fresh = true, red_hand = true })
        -- the Mauler would only walk (its charge is fed); urgent, it is not moved below the Seeker
        local score = { [MAULER] = 5, [SEEKER] = 3 }
        Bot._H.scope(function()
            Bot._PP.s177_order({ MAULER, SEEKER }, score, { [MAULER] = true }, {})
        end)
        assert.are.equal(5, score[MAULER])
        -- the Seeker held late on purpose sets no bar: nobody is moved
        score = { [MAULER] = 5, [SEEKER] = 3 }
        Bot._H.scope(function()
            Bot._PP.s177_order({ MAULER, SEEKER }, score, {}, { [SEEKER] = true })
        end)
        assert.are.equal(5, score[MAULER])
    end)

    it(
        "K8. order_strike: a strike whose landing verdict is refused is not taken; an exhausted unit blocks nothing",
        function()
            board({
                fresh = true,
                move = { [SEEKER] = { 1.5, 1.5 }, [REVENANT] = { -3.5, -7.8 }, [MAULER] = { 1.5, -2.5 } },
                off = "open_fight",
            })
            Bot._H.scope(function()
                local ok, _, strikes = Bot._PP.s177_strike(MAULER)
                assert.is_true(ok and #strikes > 0, "the Mauler has door charges")
                assert.is_false(Bot._PP.s177_takes_strike(MAULER))
            end)
            teardown()
            local BOXX = {
                [SEEKER] = { -3.5, 6.0 },
                [REVENANT] = { 0.5, -6.5 },
                [MAULER] = { -4.5, 3.2 },
                [RAIDER] = { -2.6, 3.0 },
                [MUQ] = { -6.4, 3.6 },
            }
            board({ fresh = true, move = BOXX, set = { [MAULER] = { exhausted = true } } })
            Bot._H.scope(function()
                local _, cut = Bot._PP.s177_strike(SEEKER)
                assert.is_nil(cut[MAULER])
            end)
        end
    )

    it("K9. rally_deploy: a charge line is cut only when EVERY sight line is; an exhausted unit has none", function()
        local l = { ox = 0, oz = 0, ends = { { 0, 10 }, { 2, 10 } } }
        -- a disc on the first sight line only
        assert.is_false(Bot._PP.s177_cuts(l, 0, 5, 0.3))
        assert.is_true(Bot._PP.s177_cuts({ ox = 0, oz = 0, ends = { { 0, 10 } } }, 0, 5, 0.3))
        board({ move = { [SEEKER] = { -3.5, 4.0 }, [REVENANT] = { 0.5, -6.5 } } })
        for _, u in pairs(State.units) do
            u.exhausted = false
        end
        local n1 = #Bot._PP.s177_charge_lines("player2")
        assert.is_true(n1 > 0)
        State.units[SEEKER].exhausted = true
        local n2 = #Bot._PP.s177_charge_lines("player2")
        assert.is_true(n2 < n1, n1 .. " -> " .. n2)
    end)

    it('K10. seeker_front: an own unit 5" from every enemy is not in the fight', function()
        board({ remove = { SEEKER }, move = { [MAULER] = { 2, 3 }, [TOTEM] = { -1, 4 } } })
        local ctx = Bot._PP.dp_ctx("player2")
        assert.is_nil(Bot._PP.s177_fight_gap(ctx, { 0, 1.1, 6 }, 0.6))
    end)
    it("K11. join moves are sorted nearest the enemy first (the sampler's points stubbed)", function()
        board({ fresh = true, red_hand = true, blue_hand = {}, set = { [REVENANT] = { health = 7 } } })
        local r = State.units[REVENANT].position
        local far = { r[1] + 2.0, 1.1, r[3] + 2.0 }
        local near = { r[1], 1.1, r[3] + 1.5 }
        local real_mt, real_c = Bot._PP.moves_to, Bot._PP.s177_commit
        Bot._PP.moves_to = function()
            return { { kind = "move", destination = far }, { kind = "move", destination = near } }
        end
        Bot._PP.s177_commit = function()
            return { ok = true, reason = "join: moves into the fight", gain = 0, risk = 0 }
        end
        local ok, jm = pcall(Bot._PP.s177_join_moves, MAULER)
        Bot._PP.moves_to, Bot._PP.s177_commit = real_mt, real_c
        assert(ok, tostring(jm))
        assert.are.equal(2, #jm)
        assert.are.equal(near, jm[1].destination)
    end)

    it("K12. the joining split shares with the units already engaged (k = followers + engaged, uncapped)", function()
        board({ fresh = true })
        local v = charge_verdict(MAULER, REVENANT)
        assert.are.equal("open: joins the fight", v.reason)
        local p = nil
        for _, a in ipairs(Bot.legal_actions(MAULER, { moves = true })) do
            if a.kind == "charge" and a.target_id == REVENANT then
                p = a.destination
            end
        end
        local old = Bot.TUNE.OPEN_SHARE_MAX
        Bot.TUNE.OPEN_SHARE_MAX = 50
        local rec = { gain = v.gain, p_kill = v.p_kill }
        Bot._H.scope(function()
            Bot._PP.s177_open(MAULER, p, REVENANT, rec)
            local k = Bot._PP.s177_followers(MAULER, REVENANT) + 1
            local want = Bot._PP.s177_split_survive(MAULER, p, REVENANT, v.p_kill, k)
            Bot.TUNE.OPEN_SHARE_MAX = old
            assert.is_true(math.abs(rec.open_survive - want) < 1e-9, rec.open_survive .. " vs " .. want)
        end)
        Bot.TUNE.OPEN_SHARE_MAX = old
    end)

    it("K13. an own carrier is kept in a fight only when the group likely wins it", function()
        board({ fresh = true })
        local function trim(p_kill)
            return Bot._PP.joint_king_trim({ members = { RAIDER, MAULER }, p_kill = p_kill, lines = {} })
        end
        local kept = trim(Bot.MAY_KILL_P + 0.01)
        assert.are.equal(2, #kept.members)
        local cut = trim(Bot.MAY_KILL_P - 0.01)
        assert.are.equal(1, #cut.members)
        assert.are.equal(MAULER, cut.members[1])
    end)

    it("K14. a follower must strike THIS target", function()
        board({
            fresh = true,
            move = { [SEEKER] = { 1.5, 1.5 }, [REVENANT] = { -3.5, -7.8 }, [MAULER] = { 1.5, -2.5 } },
        })
        assert.are.equal(
            0,
            Bot._H.scope(function()
                return Bot._PP.s177_followers(SEEKER, "no_such_unit")
            end)
        )
    end)

    it(
        "K15. seeker_front: a safe point within 6 in of the fight outranks every other; past 6 in, the old rule",
        function()
            board({ remove = { SEEKER }, move = { [MAULER] = { -0.1, -2.6 } } })
            for _, u in pairs(State.units) do
                u.exhausted = false
            end
            State.round = 4
            Engagement.update()
            local ctx = Bot._PP.dp_ctx("player2")
            local tags = Bot._PP.card_roles("Thundersteps")
            local cls = Bot._PP.dp_class(tags)
            local real_g, real_s = Bot._PP.s177_fight_gap, Bot._PP.s177_deploy_survive
            local gap = 0
            Bot._PP.s177_fight_gap = function()
                return gap
            end
            Bot._PP.s177_deploy_survive = function()
                return 1
            end
            local p = { 10, 1.1, 10 }
            gap = 5
            local ok1, s5 = pcall(Bot._PP.dp_base_score, "player2", "Thundersteps", tags, cls, p, 0.6, ctx)
            gap = 7
            local ok2, s7 = pcall(Bot._PP.dp_base_score, "player2", "Thundersteps", tags, cls, p, 0.6, ctx)
            Bot._PP.s177_fight_gap, Bot._PP.s177_deploy_survive = real_g, real_s
            assert(ok1 and ok2, tostring(s5) .. tostring(s7))
            assert.is_true(s5 >= 100 - 1.5 * 5 - 1e-6, "near: " .. s5)
            assert.is_true(s5 > s7 + 50, "near " .. s5 .. " vs past 6 in " .. s7)
            assert.is_true(s7 < 50, "past 6 in: " .. s7)
        end
    )

    it("K16. 'with the army': a non-king mover within 4 in; not 10 in off, not a king", function()
        board({})
        local m = State.units[MAULER].position
        Bot._H.scope(function()
            assert.is_true(Bot._PP.s177_with_army(RAIDER, { m[1] + 2.5, 1.1, m[3] }))
            assert.is_false(Bot._PP.s177_with_army(RAIDER, { m[1] + 10, 1.1, m[3] + 10 }))
        end)
        -- next to Muq'Tovor only (a king, the other carrier): not the army
        local q = State.units[MUQ].position
        Bot._H.scope(function()
            assert.is_false(Bot._PP.s177_with_army(RAIDER, { q[1] + 1.8, 1.1, q[3] + 0.8 }))
        end)
        -- the edge: 3.9 in (rim) from the Mauler is with it, 4.1 in is not (FOLLOW_GAP 4)
        local rr = Movement.base_radius_of(State.units[RAIDER]) + Movement.base_radius_of(State.units[MAULER])
        Bot._H.scope(function()
            assert.is_true(Bot._PP.s177_with_army(RAIDER, { m[1] + rr + 3.9, 1.1, m[3] }))
            assert.is_false(Bot._PP.s177_with_army(RAIDER, { m[1] + rr + 4.1, 1.1, m[3] }))
        end)
        -- a stationary unit (the Totem, SPD none) is no army: 1 in beside it, every mover more than 4 in off
        local t = State.units[TOTEM].position
        Bot._H.scope(function()
            assert.is_false(Bot._PP.s177_with_army(RAIDER, { t[1] - 1.9, 1.1, t[3] - 1.0 }))
        end)
    end)

    it(
        "K17. the with-army lift is for MOVES only: a carrier's charge with the army beside it is still 'alone'",
        function()
            -- (the gates before the king's bar switched off, PP.alone forced true: the king's own alone bar decides)
            local function verdict(action)
                board({
                    off = { "king_guard", "joint_commit", "open_fight", "lone_next", "group_attack", "king_engage" },
                })
                local real = Bot._PP.alone
                Bot._PP.alone = function()
                    return true, nil
                end
                local m = State.units[MAULER].position
                local p = { m[1] + 1.6, 1.1, m[3] }
                local ok, v = pcall(function()
                    return Bot._H.scope(function()
                        return Bot._PP.commit(RAIDER, p, action, action == "charge" and REVENANT or nil)
                    end)
                end)
                Bot._PP.alone = real
                assert(ok, tostring(v))
                teardown()
                return v
            end
            local c = verdict("charge")
            assert.are.equal("king: alone", c.reason)
            local mv = verdict("move")
            assert.are_not.equal("king: alone", mv.reason)
        end
    )

    it("K19. the with-army lift acts on the owner's board: the carrier walks up behind the Mauler", function()
        -- (review 2 found no board where it acts; on the owner's own board, as he left it, it does: 7 of 113 points)
        board({})
        local r = State.units[RAIDER].position
        local p = { r[1] - 2, r[2], r[3] - 4 }
        local on = Bot._H.scope(function()
            return Bot._PP.commit(RAIDER, p, "move"), Bot._PP.s177_with_army(RAIDER, p)
        end)
        assert.is_true(Bot._H.scope(function()
            return Bot._PP.s177_with_army(RAIDER, p)
        end))
        assert.is_true(on.ok, tostring(on.reason))
        assert.are.equal("king: safe enough", on.reason)
        teardown()
        board({ off = "carrier_fights" })
        local off = Bot._H.scope(function()
            return Bot._PP.commit(RAIDER, p, "move")
        end)
        assert.is_false(off.ok)
        assert.are.equal("king: alone", off.reason)
    end)

    it("K20. a KING joins on its plain survival and only where the move pays (review 2 F1)", function()
        -- (F7's board: the Seeker engaged with the Revenant, both acted; the Revenant at 7 hp)
        board({
            fresh = true,
            red_hand = true,
            blue_hand = {},
            set = {
                [SEEKER] = { exhausted = true },
                ["deployed_valcarist_priest_1"] = { exhausted = true },
                [REVENANT] = { health = 7 },
            },
        })
        assert.is_true(Engagement.is_engaged(SEEKER))
        local r = State.units[REVENANT]
        local rr = Movement.base_radius_of(r) + Movement.base_radius_of(State.units[RAIDER])
        local p = { r.position[1], 1.1, r.position[3] + rr + 0.5 }
        local old = Bot.TUNE.OPEN_KING_SURVIVE
        Bot.TUNE.OPEN_KING_SURVIVE = 0
        local ok, err = pcall(function()
            Bot._H.scope(function()
                local plain = Bot._PP.s177_split_survive(RAIDER, p, REVENANT, 0, 0)
                local split = Bot._PP.s177_split_survive(RAIDER, p, REVENANT, 0, 1)
                assert.is_true(plain < split - 1e-6, "plain " .. plain .. " split " .. split)
                assert.is_true(plain < 1 - 1e-6, "no risk at the point")
                local rec = { gain = 1000 }
                assert.are.equal("join: moves into the fight", Bot._PP.s177_join(RAIDER, p, rec))
                assert.are.equal(plain, rec.join_survive)
                -- (the price: value x (1 - plain survive); just under it, no join)
                local price = Bot._PP.value_at_risk(RAIDER) * (1 - plain)
                assert.is_nil(Bot._PP.s177_join(RAIDER, p, { gain = price - 0.01 }))
                assert.are.equal("join: moves into the fight", Bot._PP.s177_join(RAIDER, p, { gain = price + 0.01 }))
            end)
        end)
        Bot.TUNE.OPEN_KING_SURVIVE = old
        assert(ok, tostring(err))
    end)

    it("K18. the returning Seeker's share counts the fight units within 4 in of the point only", function()
        board({ remove = { SEEKER }, move = { [MAULER] = { -0.1, -2.6 } } })
        for _, u in pairs(State.units) do
            u.exhausted = false
        end
        State.round = 4
        Engagement.update()
        local ctx = Bot._PP.dp_ctx("player2")
        local st = CARD_DB["Thundersteps"].stats
        -- the fight units (engaged, or within SEEKER_FIGHT_NEAR of a foe) within `radius` in (rim) of `p`
        local function crowd(p, radius)
            local k = 0
            for _, uid in ipairs(ctx.own) do
                local u = State.units[uid]
                local d = math.sqrt((p[1] - u.position[1]) ^ 2 + (p[3] - u.position[3]) ^ 2)
                    - 0.6
                    - Movement.base_radius_of(u)
                local fight = Engagement.is_engaged(uid)
                for _, eid in ipairs(ctx.foes) do
                    local e = State.units[eid]
                    local de = math.sqrt((u.position[1] - e.position[1]) ^ 2 + (u.position[3] - e.position[3]) ^ 2)
                        - Movement.base_radius_of(u)
                        - Movement.base_radius_of(e)
                    fight = fight or de <= Bot.TUNE.SEEKER_FIGHT_NEAR
                end
                if fight and d <= radius + 1e-6 then
                    k = k + 1
                end
            end
            return k
        end
        local old = Bot.TUNE.OPEN_SHARE_MAX
        Bot.TUNE.OPEN_SHARE_MAX = 50
        local edge = 0
        local ok, err = pcall(function()
            Bot._H.scope(function()
                local pts = { { -4.1, 1.1, -0.3 }, { -8.5, 1.1, 2.0 }, { 3.5, 1.1, 3.5 }, { -2.0, 1.1, 5.5 } }
                for _, p in ipairs(pts) do
                    local t =
                        Bot._PP.threats("player2", p, 0.6, { def = tonumber(st.defense), hp = tonumber(st.health) })
                    if #t.next > 0 then
                        local k = crowd(p, 4)
                        if crowd(p, 10) ~= k then
                            edge = edge + 1
                        end
                        local w = 1 / (1 + k)
                        local lines = {}
                        for _, l in ipairs(t.next) do
                            local mx = { [0] = 1 - w }
                            for dd, q in pairs(l.alive or {}) do
                                mx[dd] = (mx[dd] or 0) + w * q
                            end
                            lines[#lines + 1] = { alive = mx }
                        end
                        local want = Bot._PP.survival(lines, tonumber(st.health))
                        local got = Bot._PP.s177_deploy_survive("player2", "Thundersteps", p, 0.6, ctx)
                        assert.is_true(math.abs(got - want) < 1e-9, got .. " vs " .. want .. " (k " .. k .. ")")
                    end
                end
            end)
        end)
        Bot.TUNE.OPEN_SHARE_MAX = old
        assert(ok, tostring(err))
        -- (the radius is seen: at least one threatened point has a fight unit 4 to 10 in off)
        assert.is_true(edge >= 1, "no point tells 4 in from 10 in")
    end)
end)

describe("S177 keys -- level key `hard` only", function()
    after_each(teardown)

    it("listed, switched, Hard only", function()
        assert.are.same({
            "carrier_fights",
            "king_engage",
            "order_strike",
            "rally_deploy",
            "open_fight",
            "seeker_front",
            "join_move",
        }, Bot.S177_KEYS)
        for _, k in ipairs(Bot.S177_KEYS) do
            assert.is_true(Bot.S114_ONLY_HARD[k], k)
            assert.is_string(Bot.TUNE_SWITCH_OF[k], k)
            assert.is_true(Bot.TUNE[Bot.TUNE_SWITCH_OF[k]], k)
            Bot.set_level("player2", "hard")
            assert.is_true(Bot.tuned("player2", k), k)
            Bot.set_level("player2", "normal")
            assert.is_false(Bot.tuned("player2", k), k)
            Bot.set_level("player2", "easy")
            assert.is_false(Bot.tuned("player2", k), k)
            Bot.set_level("player2", "hard")
            Bot.TUNE_OFF.player2 = { [k] = true }
            assert.is_false(Bot.tuned("player2", k), k)
            Bot.TUNE_OFF.player2 = nil
        end
        Bot.set_level("player2", nil)
    end)

    it("at level key `normal` an own carrier is still parked", function()
        board({ fresh = true, move = OPEN, level = "normal" })
        assert.is_false(Bot._PP.s177_own_carrier(RAIDER))
    end)
end)
