-- S129 -- the bot under the engine's S128 charge, shift and health rules.
--
--   CR  the chargeable distance: 2 x SPD + the unit's own melee reach, ONE
--       helper (Bot.charge_range) that PP.reach / threats read for both sides,
--       equal to what Movement.validate_charge accepts at the boundary.
--       July 2026 rulebook p22 CHARGE step 2: "The player checks if the chosen
--       unit has any unimpeded paths to enemies not engaged to it, in LoS of
--       it, and is able to get in melee reach with 2x [SPD]." and step 4: "The
--       chosen unit must move up to 2x [SPD] along an unimpeded path to become
--       in reach of performing a melee attack against the target of the
--       charge."
--   LG  no level proposes a charge landing the engine refuses: every one
--       passes Movement.validate_charge_destination and lies on the traced
--       trajectory (Movement.on_charge_trajectory). RB p12, Charge: "If the
--       charging unit's base is unable to reach the target without leaving
--       the traced LoS, then the unit cannot make a charge against that
--       enemy." Charge Example 2: "while the Mauler can make it to the side of
--       the Shieldmage, it cannot be positioned out of the traced LoS
--       trajectory for the charge, even if it still finishes in reach of the
--       destination point."
--   FZ  a Frenzied unit with no on-trajectory landing is not compelled, the
--       bot offers it no charge and End is accepted (the engine's "if able":
--       Movement.can_charge_any reads the same door).
--   SH  a shift's Hazardous price is the traced line's. RB p13, Shift:
--       "Terrain effects will only apply to a shifting unit if the line traced
--       for the shift crosses through the terrain."
--   HP  an item's +HP lost can defeat its bearer. RB p27: "Health: A unit's
--       health is their [HP] minus the damage they have suffered."; FAQ p25
--       WILL OF THE FORGE: "... decreasing its health to 0 or less, is the
--       unit defeated? A: Yes."
--
-- Every unit is a REAL CARD_DB row; positions are PLACED (said at each board).

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()
local PP = Bot._PP
local H = Bot._H

local R = 0.75
local LEVELS = { "easy", "normal", "hard" }
local AMULET = "Amulet of Vigor" -- Max Health 3 (CARD_DB)

local saved = {}
local said = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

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
        base_radius = R,
    })
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

local function chat()
    return table.concat(said, " | ")
end

local function activate(uid)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function low_wall(guid, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    Terrain.register_terrain({
        guid = guid,
        card_name = "S129 Wall " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
        regions = { { kind = "short", polygon = poly } },
        skills = {},
    })
end

---A square Hazardous piece (the real register_terrain door; s100_bot_hazard).
local function hazard(guid, cx, cz, half, level)
    Terrain.register_terrain({
        guid = guid,
        card_name = "Noxious Test",
        position = { cx, 0, cz },
        radius = half,
        regions = {},
        skills = { { name = "Hazardous", level = level } },
    })
end

local function charges(uid)
    local out = {}
    for _, a in ipairs(Bot.legal_actions(uid, { moves = false })) do
        if a.kind == "charge" then
            table.insert(out, a)
        end
    end
    return out
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    PP.reset_game_state()
    H.reset()
    said = {}
    Bridge._base_radius_cache = {}
    stub(Bridge, "get_base_radius", function()
        return R
    end)
    stub(_G, "printToAll", function(m)
        table.insert(said, tostring(m))
    end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    UI_Decision.hide()
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot._running = false
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot._barter_found = nil
    H.reset()
    PP.reset_game_state()
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S129 CR -- the chargeable distance is the engine's, for both sides", function()
    -- (card, SPD, melee reach): no Reach = Config.MELEE_RANGE; Reach 2 / 3.
    local ROWS = {
        { "Cabra Mauler", 6, Config.MELEE_RANGE },
        { "Gilded Sentries", 5, 2 },
        { "Epher, the Setting Sun", 4, 3 },
    }

    for _, row in ipairs(ROWS) do
        local name, spd, reach = row[1], row[2], row[3]
        it("CR1. " .. name .. ": Bot.charge_range = 2 x SPD + melee reach = PP.reach melee_charge", function()
            card_unit("c", "player1", name, 0, 0)
            assert.are.equal(reach, Combat.melee_reach("c"), "fixture: the printed reach")
            local want = 2 * spd + reach
            assert.are.equal(want, Bot.charge_range("c"))
            assert.are.equal(want, Bot.card_charge_range(CARD_DB[name]))
            assert.are.equal(want, PP.reach("c").melee_charge)
        end)

        it("CR2. " .. name .. ": the bot's charge reach equals what validate_charge accepts at the boundary", function()
            card_unit("c", "player1", name, 0, 0)
            card_unit("t", "player2", "Knight of Astaris", 30, 0)
            local range = Bot.charge_range("c")
            for _, d in ipairs({ -0.05, -0.002, 0.002, 0.05 }) do
                -- PLACED: the target's rim at range + d along +x
                State.units.t.position = { 2 * R + range + d, 1, 0 }
                Engagement.update()
                local engine = Movement.validate_charge("c", "t").valid
                H.reset()
                local snap = PP.snapshot(true)
                local rec, tr = snap.by_uid.c, snap.by_uid.t
                local bot = PP.rim(rec, tr.x, tr.z, tr.r) <= rec.melee_charge + PP.EPS
                assert.are.equal(d < 0, engine, "engine at " .. d)
                assert.are.equal(engine, bot, "bot == engine at " .. d)
            end
        end)
    end

    it("CR3. Boosting (effective SPD) moves both reads together", function()
        card_unit("c", "player1", "Cabra Mauler", 0, 0)
        card_unit("t", "player2", "Knight of Astaris", 30, 0)
        local real = Combat.effective_stat
        stub(Combat, "effective_stat", function(uid, stat)
            local v = real(uid, stat)
            if uid == "c" and stat == "spd" and type(v) == "number" then
                return v + 2 -- a Boosting piece's +2 SPD, as its stat mod adds it
            end
            return v
        end)
        local range = Bot.charge_range("c")
        assert.are.equal(2 * 8 + Config.MELEE_RANGE, range)
        State.units.t.position = { 2 * R + range - 0.05, 1, 0 }
        assert.is_true(Movement.validate_charge("c", "t").valid)
        State.units.t.position = { 2 * R + range + 0.05, 1, 0 }
        assert.is_false(Movement.validate_charge("c", "t").valid)
    end)

    it("CR4. the ENEMY's charge threat grew too: a Mauler 2 x SPD + 0.5 away is a melee danger", function()
        card_unit("me", "player1", "Knight of Astaris", 0, 0)
        -- PLACED: the enemy Mauler's rim 12.5" away (2 x 6 + 0.5)
        card_unit("e", "player2", "Cabra Mauler", 2 * R + 12.5, 0)
        H.reset()
        local snap = PP.snapshot(true)
        local foes = {}
        for _, rec in ipairs(snap.list) do
            if rec.owner == "player2" then
                table.insert(foes, rec)
            end
        end
        assert.are.equal(1, PP.melee_danger(foes, 0, 0, R))
        assert.is_true(Movement.validate_charge("e", "me").valid, "the engine agrees: e can charge me")
        -- the deploy read "inside an enemy's charge reach" too
        assert.is_true(PP.dp_contact({ own = { "me" }, foes = { "e" } }))
        State.units.e.position = { 2 * R + 13.5, 1, 0 }
        assert.is_false(Movement.validate_charge("e", "me").valid)
        assert.is_false(PP.dp_contact({ own = { "me" }, foes = { "e" } }))
    end)
end)

-- =========================================================================
describe("S129 LG -- every charge landing the bot proposes is one the engine takes", function()
    local function check_all(uid)
        local list = charges(uid)
        for _, c in ipairs(list) do
            local res = Movement.validate_charge_destination(uid, c.target_id, c.destination)
            assert.is_true(res.valid, tostring(res.reason))
            local tgt = State.units[c.target_id]
            -- AMENDED S250: was Movement.on_charge_trajectory (the landing's
            -- CENTRE on a ray to the target's base, the 2026-11-15 ruling). The
            -- landing rule since 2026-12-15 (decisions.md, "judged by its base")
            -- is the base touching a traced line; the bots now offer side
            -- landings, so this reads the engine's current test.
            local u = State.units[uid]
            assert.is_true(
                (
                    Movement.charge_base_on_traced_line(
                        uid,
                        u,
                        c.target_id,
                        tgt,
                        c.destination,
                        Movement.base_radius_of(u)
                    )
                )
            )
            assert.is_true(Phases._charge_landing(uid, c.target_id, c.destination).valid)
        end
        return list
    end

    for _, level in ipairs(LEVELS) do
        it("LG1. an open board and one at the new range: offered, on the trajectory (" .. level .. ")", function()
            card_unit("me", "player1", "Cabra Mauler", 0, 0)
            card_unit("near", "player2", "Knight of Astaris", 8, 0)
            -- PLACED: rim 12.6" -- beyond the old 2 x SPD (12), inside 13
            card_unit("far", "player2", "Knight of Astaris", 0, 2 * R + 12.6)
            Bot.set_level("player1", level)
            activate("me")
            H.reset()
            local list = check_all("me")
            local got = {}
            for _, c in ipairs(list) do
                got[c.target_id] = true
            end
            assert.is_true(got.near and true or false)
            assert.is_true(got.far and true or false, "the new range is charged")
        end)

        -- AMENDED S250: was "no flank, no charge". Since 2026-12-15 this board
        -- has a legal landing round the wall's side (the base stays on a traced
        -- line; spec/s114 C pins the 60-degree one), the one the click-to-charge
        -- aid offers; S250 makes the bots take it. Still no flank: check_all
        -- holds every offered landing to the engine's own tests.
        it("LG2. a wall under the straight-in landing: the side landing, legal (" .. level .. ")", function()
            card_unit("me", "player1", "Cabra Mauler", 0, 0)
            card_unit("tg", "player2", "Knight of Astaris", 8, 0)
            low_wall("W", 6.0, -0.3, 6.6, 0.3)
            Bot.set_level("player1", level)
            activate("me")
            assert.is_true(Movement.validate_charge("me", "tg").valid, "fixture: declarable")
            assert.is_nil((Movement.charge_door_landing("me", "tg")), "fixture: the straight-in landing is refused")
            H.reset()
            local list = check_all("me")
            assert.are.equal(1, #list)
            assert.is_true(math.abs(list[1].destination[3]) > 0.5, "round the wall's side")
        end)

        it("LG3. a crowded lane: whatever is offered is legal (" .. level .. ")", function()
            card_unit("me", "player1", "Cabra Mauler", 0, 0)
            card_unit("tg", "player2", "Knight of Astaris", 8, 0)
            card_unit("t2", "player2", "Cabra Mauler", 6, 3)
            card_unit("al", "player1", "Knight of Astaris", 3, -1.2)
            Bot.set_level("player1", level)
            activate("me")
            H.reset()
            check_all("me")
        end)
    end

    it("LG4. (s89 golden s81_charge_pick) the landing on t's line does not reach o: off the trajectory", function()
        -- S248 (owner call 2026-12-15, the rulebook's test: the BASE stays on a
        -- traced line, Movement.charge_base_on_traced_line): with the golden's
        -- o at (1.5, 9) the landing (0, 7) keeps its base 0.58" from the clear
        -- tangent line to o -- legal now (pinned below). o moves to (2, 8),
        -- 2.24" from the landing (rim 0.74", in reach): the base is 1.07" off
        -- every line to o, a true flank.
        card_unit("me", "player2", "Boneclaw Raider", 0, 0)
        card_unit("t", "player1", "Cabra Mauler", 0, 9)
        card_unit("o", "player1", "Cabra Mauler", 2, 8)
        local res = Movement.validate_charge_destination("me", "o", { 0, 1, 7 })
        assert.is_false(res.valid)
        assert.is_true(res.off_trajectory == true, tostring(res.reason))
        assert.is_true(Movement.validate_charge_destination("me", "t", { 0, 1, 7 }).valid)
        -- S248: the golden's own o, (1.5, 9): the landing on t's line now charges it too
        State.units.o.position = { 1.5, 1, 9 }
        Engagement.update()
        local near = Movement.validate_charge_destination("me", "o", { 0, 1, 7 })
        assert.is_true(near.valid, tostring(near.reason))
        -- S248: an adjusted landing carries its traced line (me's centre -> o's base)
        assert.is_table(near.trace)
        assert.is_near(0, Movement.to_inches(Movement.distance(near.trace[1], { 0, 1, 0 })), 1e-9)
        assert.is_true(Movement.to_inches(Movement.distance(near.trace[2], { 1.5, 1, 9 })) <= R + 1e-6)
    end)
end)

-- =========================================================================
describe("S129 FZ -- Frenzied with no on-trajectory landing", function()
    for _, level in ipairs(LEVELS) do
        it("FZ1. not compelled, no charge offered, End accepted (" .. level .. ")", function()
            -- PLACED: the low wall under the straight-in landing (the S114 C
            -- board) -- the only landings left are flanks, which RB p12 forbids.
            -- S248 (owner call 2026-12-15, the rulebook's test: the BASE stays
            -- on a traced line, Movement.charge_base_on_traced_line): with that
            -- wall alone, landings up to ~90 degrees round the target keep the
            -- base on the tangent line and are legal (74 of the sweep's points
            -- below), so two more low walls (P1, P2) fill the room either side
            -- of the lane: every landing in reach whose base stays on a line
            -- now overlaps a wall, and only true flanks are left.
            card_unit("c", "player1", "Paxos Gorehorn", 0, 0)
            card_unit("tg", "player2", "Knight of Astaris", 8, 0)
            low_wall("W", 6.0, -0.3, 6.6, 0.3)
            low_wall("P1", 4.9, 0.8, 7.15, 2.3)
            low_wall("P2", 4.9, -2.3, 7.15, -0.8)
            Bot.set_level("player1", level)
            activate("c")
            assert.is_true(Movement.validate_charge("c", "tg").valid, "fixture: declarable")
            -- S248: no landing in melee reach of tg is legal (the charge door
            -- over every 5 degrees x 0.1" round tg), so "not able" is the truth
            for step = 0, 10 do
                for deg = 0, 355, 5 do
                    local a, r = math.rad(deg), 2 * R + 0.001 + step * 0.0999
                    local p = { 8 + math.cos(a) * r, 1, math.sin(a) * r }
                    local lr = Phases._charge_landing("c", "tg", p)
                    assert.is_false(lr.valid, ("fixture: a legal landing at %.2f, %.2f"):format(p[1], p[3]))
                end
            end
            assert.is_false(Movement.can_charge_any("c"), "the engine's 'if able' is no")
            assert.is_false(Bot.frenzied("c"))
            H.reset()
            assert.are.equal(0, #charges("c"))
            local r = Actions.end_activation()
            assert.is_true(r == nil or r.valid ~= false, tostring(r and r.reason))
        end)
    end
end)

-- =========================================================================
describe("S129 SH -- a shift's Hazardous price is its traced line", function()
    it("SH1. a line that crosses a piece and lands past it is priced (the landing alone was free)", function()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        hazard("HZ", 3, 0, 1, 2) -- PLACED: x 2..4 across the line to (6, 0)
        local pieces = Bot._hazard_pieces()
        assert.is_table(pieces, "fixture: a Hazardous piece")
        local mv, st = Bot.shift_hazard_cost("me", State.units.me.position, { 6, 1, 0 }, pieces)
        assert.are.equal(2, mv)
        assert.are.equal(0, st)
        local old = Bot.hazard_cost("me", nil, nil, { 6, 1, 0 }, pieces)
        assert.are.equal(0, old, "fixture: the pre-S128 landing read")
        assert.is_true(Terrain.shift_line_crosses_terrain({ 0, 1, 0 }, { 6, 1, 0 }, R, pieces[1].entry))
    end)

    it("SH2. an escape shift off a piece the base starts on is free", function()
        card_unit("me", "player1", "Cabra Mauler", 3, 0)
        hazard("HZ", 3, 0, 1, 2)
        local mv, st = Bot.shift_hazard_cost("me", State.units.me.position, { 8, 1, 0 }, Bot._hazard_pieces())
        assert.are.equal(0, mv)
        assert.are.equal(0, st)
    end)

    it("SH3. a shift that starts and ends on the piece: no crossing tick, the stay tick stands", function()
        card_unit("me", "player1", "Cabra Mauler", 3, 0)
        hazard("HZ", 3, 0, 1, 2)
        local mv, st = Bot.shift_hazard_cost("me", State.units.me.position, { 3.4, 1, 0 }, Bot._hazard_pieces())
        assert.are.equal(0, mv)
        assert.are.equal(2, st)
    end)

    it("SH5. the leave answers price a Shift by its line (Bot.shift_hazard_cost), not its landing", function()
        -- PLACED: engaged in contact; the leave read forced on; every shift
        -- line lethal by the line read, every landing dry by the old read.
        card_unit("me", "player1", "Cabra Mauler", 0, 0, { health = 2 })
        card_unit("e", "player2", "Knight of Astaris", 1.55, 0)
        hazard("HZ", 20, 20, 1, 2) -- a Hazardous piece on the board (far away)
        Bot.set_level("player1", "hard")
        activate("me")
        stub(PP, "should_leave", function()
            return true
        end)
        stub(Bot, "hazard_cost", function()
            return 0, 0
        end)
        -- (staying is dangerous, every landing safe: the danger bar passes)
        stub(PP, "threats", function(_, p)
            local x, _, z = Movement.xyz(p)
            local here = math.abs(x) < 1e-6 and math.abs(z) < 1e-6
            return { sum_now = here and 10 or 0, sum_next = 0 }
        end)
        local asked = 0
        stub(Bot, "shift_hazard_cost", function()
            asked = asked + 1
            return 2, 0
        end)
        H.reset()
        local out = PP.leave_answers("me", 2)
        assert.is_true(asked > 0, "the line read is asked")
        for _, a in ipairs(out) do
            assert.are_not.equal("shift", a.value and a.value.action, "no lethal shift")
        end
    end)

    it("SH4. a line that misses the piece is free", function()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        hazard("HZ", 3, 4, 1, 2) -- PLACED: off to the side of the line
        local mv = Bot.shift_hazard_cost("me", State.units.me.position, { 6, 1, 0 }, Bot._hazard_pieces())
        assert.are.equal(0, mv)
    end)
end)

-- =========================================================================
describe("S129 HP -- an item's +HP lost can defeat its bearer", function()
    it("HP1. Bot.hp_after_items is the engine's arithmetic (defeat at 0, survival above)", function()
        card_unit("v", "player1", "Boneclaw Raider", 0, 0)
        assert.is_true(EffectRegistry.equip_attachment("v", AMULET))
        State.units.v.health = 5
        assert.are.equal(2, Bot.hp_after_items("v", { AMULET }))
        assert.are.equal(5, Bot.hp_after_items("v", { AMULET }, { AMULET }), "lose then regain: no change")
        EffectRegistry.unequip_attachment("v", AMULET, nil, { reason = "destroy" })
        assert.are.equal(2, State.units.v.health, "the engine agrees")
    end)

    it("HP2. at health 3 the lost +3 defeats -- predicted, then the engine does it", function()
        card_unit("v", "player1", "Boneclaw Raider", 0, 0)
        assert.is_true(EffectRegistry.equip_attachment("v", AMULET))
        State.units.v.health = 3
        assert.are.equal(0, Bot.hp_after_items("v", { AMULET }))
        assert.are.equal(3, Bot.hp_after_items("v", { AMULET }, { AMULET }), "an Amulet for an Amulet: no change")
        EffectRegistry.unequip_attachment("v", AMULET, nil, { reason = "destroy" })
        assert.is_nil(State.units.v, "the engine defeats it")
    end)

    it("HP3. Barter's return answers drop the one whose holder would die, keep the rest", function()
        card_unit("v", "player1", "Boneclaw Raider", 0, 0)
        card_unit("w", "player1", "Boneclaw Raider", 3, 0)
        assert.is_true(EffectRegistry.equip_attachment("v", AMULET))
        assert.is_true(EffectRegistry.equip_attachment("w", AMULET))
        State.units.v.health = 3
        State.units.w.health = 9
        local got = Bot.barter_safe_returns({ "none", "v|" .. AMULET, "w|" .. AMULET, "Great Shield" })
        assert.are.same({ "none", "w|" .. AMULET, "Great Shield" }, got)
    end)

    it(
        "HP3b. the live Barter return prompt: Normal / Hard never answer the deadly return; Easy is unguarded",
        function()
            card_unit("v", "player1", "Boneclaw Raider", 0, 0)
            card_unit("w", "player1", "Boneclaw Raider", 3, 0)
            assert.is_true(EffectRegistry.equip_attachment("v", AMULET))
            assert.is_true(EffectRegistry.equip_attachment("w", AMULET))
            State.units.v.health = 3
            State.units.w.health = 9
            local function values(level)
                Bot.set_level("player1", level)
                local d = {
                    type = "action_select_spell_slot_mode",
                    player_key = "player1",
                    context = {
                        card_name = "Barter",
                        mandatory = true,
                        options = { { value = "none" }, { value = "v|" .. AMULET }, { value = "w|" .. AMULET } },
                    },
                }
                local out = {}
                H.reset()
                for _, a in ipairs(Bot.decision_answers(d)) do
                    if type(a.value) == "table" and a.value.card_name and tostring(a.label):find("^option ") then
                        table.insert(out, a.value.card_name)
                    end
                end
                return table.concat(out, ",")
            end
            -- ("none" last: a return is what makes the cast do anything)
            assert.are.equal("w|" .. AMULET .. ",none", values("normal"))
            assert.are.equal("w|" .. AMULET .. ",none", values("hard"))
            assert.are.equal("v|" .. AMULET .. ",w|" .. AMULET .. ",none", values("easy"))
        end
    )

    -- Engine S130: Barter by its card -- "Search your deck for an item and
    -- reveal it. You may return an item you own in play of the same rank or
    -- higher to your deck. If you do, play the revealed item without spending
    -- echo and equip it to any ally you own. Shuffle your deck." (CARD_DB);
    -- FAQ p16 BARTER: with no return the revealed item is reshuffled.
    local GAUNTLETS, HELMET, AXE = "Feral Gauntlets", "Horned Helmet", "Goredrinker Axe"
    local function barter_board()
        card_unit("c1", "player2", "Boneclaw Raider", 0, 0)
        card_unit("a2", "player2", "Boneclaw Raider", 3, 0)
        card_unit("foe", "player1", "Cabra Mauler", 20, 20)
        assert.is_true(EffectRegistry.equip_attachment("c1", GAUNTLETS)) -- elite, echo 2
        assert.is_true(EffectRegistry.equip_attachment("a2", AXE)) -- basic, echo 1
        State.players.player2.hand = { "Barter" }
        State.players.player2.deck = { HELMET, AXE }
        State.players.player2.echo = 10
        State.bot_players = { player2 = true }
    end

    it("HP4. Bot.barter_pick: the engine's options; Hard returns the weakest, never trades down", function()
        barter_board()
        Bot.set_level("player2", "normal")
        assert.are.equal("c1|" .. GAUNTLETS, Bot.barter_pick("player2", HELMET), "only the elite one may go back")
        Bot.set_level("player2", "hard")
        assert.are.equal("c1|" .. GAUNTLETS, Bot.barter_pick("player2", HELMET))
        -- a basic Axe revealed: Normal takes the engine's first, Hard the weakest
        Bot.set_level("player2", "normal")
        assert.are.equal("a2|" .. AXE, Bot.barter_pick("player2", AXE))
        Bot.set_level("player2", "hard")
        assert.are.equal("a2|" .. AXE, Bot.barter_pick("player2", AXE))
        -- Hard never trades the elite Gauntlets for a basic item
        State.units.a2.attachments = {}
        EffectRegistry.deregister_unit("a2")
        EffectRegistry.register_unit_skills("a2")
        assert.is_nil(Bot.barter_pick("player2", AXE), "a trade down")
        Bot.set_level("player2", "normal")
        assert.are.equal("c1|" .. GAUNTLETS, Bot.barter_pick("player2", AXE), "Normal: the engine's first")
        -- no item in play: nothing to return -> no pick (the cast would equip nothing)
        State.units.c1.attachments = {}
        EffectRegistry.deregister_unit("c1")
        EffectRegistry.register_unit_skills("c1")
        assert.is_nil(Bot.barter_pick("player2", AXE))
    end)

    it("HP4c. Normal / Hard never pick a return that defeats its holder (key self_harm)", function()
        card_unit("v", "player2", "Boneclaw Raider", 0, 0)
        card_unit("w", "player2", "Boneclaw Raider", 3, 0)
        assert.is_true(EffectRegistry.equip_attachment("v", AMULET))
        assert.is_true(EffectRegistry.equip_attachment("w", AMULET))
        State.units.v.health = 3 -- the Amulet's +3 is all that keeps it up
        State.players.player2.deck = { AXE }
        for _, level in ipairs({ "normal", "hard" }) do
            Bot.set_level("player2", level)
            assert.are.equal("w|" .. AMULET, Bot.barter_pick("player2", AXE), level)
        end
        State.units.w.health = 3
        Bot.set_level("player2", "hard")
        assert.is_nil(Bot.barter_pick("player2", AXE), "every return kills: no cast")
    end)

    for _, level in ipairs(LEVELS) do
        it("HP4b. the real walk, the bot answering every prompt: item, return, ally (" .. level .. ")", function()
            barter_board()
            Bot.set_level("player2", level)
            State.initiative = "player2"
            activate("c1")
            -- (the menu's own cast plan, as its Barter answer sets it)
            Bot._tried = { act = State.current_activation, unit_id = "c1", names = {} }
            Bot._cast_plan = { pk = "player2", card_name = "Barter" }
            Bot.PACE_TICKS = 0
            Phases._action_spell("player2", "Barter", nil)
            local types = {}
            for _ = 1, 8 do
                local d = State.pending_decision
                if not d or d.type == "action_choose_action" then
                    break
                end
                table.insert(types, d.type)
                Bot.tick()
            end
            local worn = {}
            for _, id in ipairs({ "c1", "a2" }) do
                for _, n in ipairs(State.units[id].attachments or {}) do
                    worn[n] = id
                end
            end
            assert.is_truthy(worn[HELMET], "the revealed Helmet is worn: " .. table.concat(types, ",") .. " " .. chat())
            assert.is_nil(worn[GAUNTLETS], "the Gauntlets went back")
            assert.are.same(
                { "action_select_spell_slot_card_name", "action_select_spell_slot_mode", "action_select_spell_target" },
                types
            )
            assert.is_falsy(chat():find("refus", 1, true), chat())
        end)
    end

    it("HP5. the HIGHEST Max Health stands (game_rules section 5): losing the smaller one costs nothing", function()
        card_unit("v", "player1", "Boneclaw Raider", 0, 0)
        assert.is_true(EffectRegistry.equip_attachment("v", "Everlasting Heart"))
        assert.is_true(EffectRegistry.equip_attachment("v", AMULET))
        State.units.v.health = 3
        local mx = State.units.v.max_health
        assert.are.equal(3, Bot.hp_after_items("v", {}), "no change: +5, not +8")
        assert.are.equal(3, Bot.hp_after_items("v", { AMULET }))
        EffectRegistry.unequip_attachment("v", AMULET, nil, { reason = "destroy" })
        assert.are.equal(mx, State.units.v.max_health, "the engine agrees: +5 stands")
        assert.are.equal(3, State.units.v.health)
    end)
end)

-- =========================================================================
describe("S129 SM / HR -- engine S130: Spirit Master's loan, Hit and Run's immediate move", function()
    -- July 2026 FAQ p31, SPIRIT MASTER: the Spirit gains the master's
    -- attachment abilities ("A: Yes"), not its own ("A: No"); the proxy attacks
    -- with the master's ACC / POW (skills.lua). The bot profiles a Spirit
    -- Master attack as the MASTER's (Bot.SKILL_MODEL: "profiled as the
    -- master's own"), so it reads the master's items and never the Spirit's.
    local function sm_board(master_item, spirit_item)
        card_unit("M", "player1", "Griza, Lingering Wound", 0, 0)
        card_unit("P", "player1", "Armored Revenant", 3, 0)
        card_unit("A", "player2", "Boneclaw Raider", 4.6, 0)
        if master_item then
            assert.is_true(EffectRegistry.equip_attachment("M", master_item))
        end
        if spirit_item then
            assert.is_true(EffectRegistry.equip_attachment("P", spirit_item))
        end
        Bot.eval_reset()
        local prof = Bot.attack_profile("M", "A", "melee", "Spirit Master")
        return prof and prof.e_dealt
    end

    ---The plain estimate (a fresh board), then a clean slate for the next one.
    local function plain()
        local v = sm_board()
        State.init()
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        return v
    end

    it("SM0. fixture: the plain estimate", function()
        assert.is_true(plain() > 0)
    end)

    it("SM1. the master's Horned Helmet (Power 1) raises the estimate", function()
        local base = plain()
        assert.is_true(sm_board("Horned Helmet") > base)
    end)

    it("SM2. the Spirit's own items do not reach the attack (its Swarm 1 / Accuracy 2 blade)", function()
        local base = plain()
        assert.are.equal(base, sm_board(nil, "Scoundrel's Blade"))
        -- and the Spirit keeps its blade afterwards (the loan is restored)
        assert.are.equal(2, EffectRegistry.has_skill("P", "Accuracy"))
        assert.is_truthy(EffectRegistry.has_skill("P", "Swarm"))
    end)

    -- SKILL_DB["Hit and Run"]: "Whenever this unit defeats an enemy, it may
    -- perform a free move." FAQ p34 ONSLAUGHT + HIT AND RUN: the move comes
    -- before the next Onslaught attack. Engine S130: action_granted_move is
    -- raised inside the attack's drain and nothing is banked.
    for _, level in ipairs(LEVELS) do
        it("HR1. the bot answers the immediate Hit and Run move at once, legally (" .. level .. ")", function()
            card_unit("S", "player2", "Twinblades Skirmisher", 0, 0)
            card_unit("A1", "player1", "Boneclaw Raider", 1.6, 0, { health = 1 })
            card_unit("far", "player1", "Cabra Mauler", 0, 20)
            State.bot_players = { player2 = true }
            State.initiative = "player2"
            Bot.set_level("player2", level)
            Bot.PACE_TICKS = 0
            activate("S")
            Combat._die_override = 15
            Combat._die_override_persist = true
            local cb = false
            Actions.perform_attack("S", "A1", "melee", function()
                cb = true
            end)
            local d = State.pending_decision
            assert.are.equal("action_granted_move", d and d.type, chat())
            local before = { State.units.S.position[1], State.units.S.position[3] }
            Bot.tick()
            assert.is_true(cb, "the attack finished once the move was answered: " .. chat())
            assert.is_falsy(chat():find("refus", 1, true), chat())
            assert.is_not_true(State.current_activation and State.current_activation.free_move, "never banked")
            assert.is_false(Actions.has_free_move())
            local moved = before[1] ~= State.units.S.position[1] or before[2] ~= State.units.S.position[3]
            assert.is_true(moved or State.pending_decision ~= d, "answered (a move or the decline)")
            Combat._die_override = nil
            Combat._die_override_persist = nil
        end)
    end
end)
