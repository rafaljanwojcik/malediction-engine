-- S259: four owner rulings of 2026-12-17 (docs/decisions.md, "Owner rulings of 2026-12-17").
--
--   RT  Rebounding Throw by an ENGAGED thrower: its engaged enemies get their free hits first (FAQ p11 "Can units
--       make ranged attacks while engaged? A: Yes, provoking retaliation."). The throw is declared first, then the
--       free hits, then the roll (rules 6.3). A thrower a free hit defeats does not throw, and its item does not
--       come back (FAQ REBOUNDING THROW: "... defeated before resolving that attack ... A: No.").
--   OW  Overwhelm exhausts the defender on every result (hit, graze, crit hit, crit graze), when the defender is of
--       the user's rank or lower. The card: "This unit performs a ranged attack. If the defender is of this unit's
--       rank or lower, exhaust the defender."
--   BB  Bombardment's splash does not also hit the Rush of Salvation runner that absorbed the attack.
--   EN  Entrap the Mind: the real owner's units do not Overwatch, Counterattack or Riposte their own unit while the
--       enemy controls it.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite, ACC 2, POW 4/2, DEF 12, HP 12, RNG 0
local RESEARCHER = "Reckless Researcher" -- elite, ACC 3, RNG 4, Overwhelm
local ARSONIST = "Sek'Takar, Scarred Arsonist" -- unique, ACC 3, RNG 8, Bombardment
local SENTINEL = "Arcane Sentinel" -- basic, Overwatch, RNG 10
local REVENANT = "Armored Revenant" -- basic, Cleave, Counterattack
local LANCER = "Warden's Lancer" -- basic, DEF 13, Riposte
local THROW = "Rebounding Throw"
local BOOTS = "Scout's Boots"
local RUSH = "Rush of Salvation"
local FILLER = "Valorous Command"
local BIG = 40

local said
local real_print
local real_roll
local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function reset_all()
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
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].deck = { FILLER, FILLER, FILLER }
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
    end
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    real_roll = Combat.roll_die
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Combat.roll_die = real_roll
    _G.printToAll = real_print
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    State.remote_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    State.initiative = State.units[uid].owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

---The dice, in roll order (the last one repeats).
local function dice(list)
    local i = 0
    Combat.roll_die = function(pk, cb, ctx)
        i = i + 1
        Combat._die_override = list[i] or list[#list]
        Combat._die_override_persist = false
        return real_roll(pk, cb, ctx)
    end
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

---Answer every prompt with `answer(pd)` (nil = pass / decline) until nothing (or the action menu) is pending.
local function drive(answer, limit)
    local seen = {}
    for _ = 1, limit or 40 do
        local pd = State.pending_decision
        if not pd then
            break
        end
        seen[#seen + 1] = pd.type .. "@" .. tostring(pd.player_key)
        if pd.type == "action_choose_action" or pd.type == "action_select_unit" then
            break
        end
        State.resolve_decision(answer and answer(pd) or nil)
    end
    return seen
end

local function pass()
    return nil
end

local function count(list, name)
    local k = 0
    for _, v in ipairs(list or {}) do
        if v == name then
            k = k + 1
        end
    end
    return k
end

local function is_window(pd, w)
    return pd.type == "swift_reaction" and pd.context and pd.context.window_type == w
end

-- =========================================================================
-- RT. Rebounding Throw by an engaged thrower
-- =========================================================================

describe("S259 RT -- Rebounding Throw: an engaged thrower draws its free hits first", function()
    ---Red's Raider x (active) carries Scout's Boots; Blue's Raider d stands 4" away. With `engaged`, Blue's Raider
    ---eng stands next to x.
    local function board(engaged, x_health)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER, x_health)
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER)
        if engaged then
            card_unit("eng", "player2", { -1.6, 1, 0 }, RAIDER)
        end
        local ok = EffectRegistry.equip_attachment("x", BOOTS, nil, { reason = "transfer" })
        assert.is_true(ok and true or false, "fixture: equipped")
        State.players.player1.echo = 10
        State.players.player1.hand = { THROW }
        activate("x")
        if engaged then
            assert.are.same({ "eng" }, Engagement.check_retaliation("x", "ranged_attack").retaliators)
        end
    end

    ---Record the order: the declared window, the free hits, the roll window.
    local function order_spy()
        local order = {}
        local real_w = SpellsSwift.check_timing_window
        stub(SpellsSwift, "check_timing_window", function(wt, ctx, ...)
            if wt == "attack_declared" or wt == "after_attack_roll" then
                order[#order + 1] = wt .. ":" .. tostring(ctx and ctx.attacker_id)
            end
            return real_w(wt, ctx, ...)
        end)
        local real_r = Combat.resolve_retaliation
        stub(Combat, "resolve_retaliation", function(rid, tid, cb, kind, opts)
            order[#order + 1] = tostring(kind) .. ":" .. tostring(rid)
            return real_r(rid, tid, cb, kind, opts)
        end)
        return order
    end

    local function cast(targets)
        local got = {}
        Spells.play_spell("player1", THROW, targets, function(r)
            got[#got + 1] = r or true
        end)
        return got
    end

    it(
        "RT1. declared, then the engaged enemy's free hit, then the throw's roll; both land, the item returns",
        function()
            board(true)
            dice({ 15, 19 }) -- the free hit: 15 + 2 vs DEF 12, a hit (4); the throw: 19, a hit (4 + 2)
            local order = order_spy()
            local got = cast({ "x", "d", BOOTS })
            drive(pass)
            local s = table.concat(order, ", ") .. "\n" .. chat()
            assert.are.equal("attack_declared:x", order[1], s)
            assert.are.equal("free_hit:eng", order[2], s)
            -- the free hit's own windows sit between; the throw's roll comes after it
            local roll_at, hit_at = nil, nil
            for i, o in ipairs(order) do
                if o == "after_attack_roll:x" then
                    roll_at = roll_at or i
                end
                if o == "free_hit:eng" then
                    hit_at = hit_at or i
                end
            end
            assert.is_truthy(roll_at, s)
            assert.is_true(hit_at < roll_at, s)
            assert.are.equal(12 - 4, State.units.x.health, "the free hit landed: " .. s)
            assert.are.equal(12 - 6, State.units.d.health, "the throw landed: " .. s)
            assert.are.equal(1, count(State.players.player1.hand, BOOTS), s)
            assert.are.equal(1, #got, s)
            assert.is_nil(Events._handlers_by_source["rebounding_pow:x"], "the +2 POW is off")
        end
    )

    it("RT2. a thrower the free hit defeats does not throw; the item is not returned; the spell ends once", function()
        board(true, 3)
        dice({ 15, 19 })
        local order = order_spy()
        local got = cast({ "x", "d", BOOTS })
        drive(pass)
        local s = table.concat(order, ", ") .. "\n" .. chat()
        assert.is_nil(State.units.x, "the thrower fell to the free hit: " .. s)
        assert.are.equal(12, State.units.d.health, "no throw: " .. s)
        for _, o in ipairs(order) do
            assert.are_not.equal("after_attack_roll:x", o, "no throw roll: " .. s)
        end
        assert.are.equal(0, count(State.players.player1.hand, BOOTS), "the item is not returned: " .. s)
        assert.are.equal(1, count(State.players.player1.discard, BOOTS), "it goes with the defeat: " .. s)
        assert.are.equal(1, #got, "resolver_done once: " .. s)
        assert.is_nil(Events._handlers_by_source["rebounding_pow:x"], "the +2 POW is off")
        assert.are.equal(0, EffectRegistry._hp_hold, "no hold left open")
        assert.is_nil(State.pending_decision, s)
    end)

    ---The agent view's rows for the real slot-1 prompt ("which ally throws an item?"), raised by the cast itself.
    ---Returns the row for x and the prompt's slot-2 rows when `answer_x` (x picked).
    local function view_rows(answer_x)
        Phases._action_spell("player1", THROW, nil)
        local pd = State.pending_decision
        assert.is_table(pd, "PRECONDITION: the thrower prompt")
        assert.are.equal("action_select_spell_target", pd.type)
        assert.are.equal(Spells.DEFINITIONS[THROW].target_slots[1].prompt, pd.context.prompt)
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        AV._rc = {}
        AV.cur = AV.cur or { id = 0 }
        local ok, rows, rows2 = pcall(function()
            local row = nil
            for _, o in ipairs(AV.options({ pk = "player1", decision = State.pending_decision })) do
                if o.target and AV.uid_of(o.target) == "x" then
                    row = o
                end
            end
            local second = nil
            if answer_x then
                State.resolve_decision({ target_id = "x" })
                local pd2 = State.pending_decision
                assert.is_table(pd2, "PRECONDITION: the enemy prompt")
                assert.are.equal(Spells.DEFINITIONS[THROW].target_slots[2].prompt, pd2.context.prompt)
                second = AV.options({ pk = "player1", decision = pd2 })
            end
            return row, second
        end)
        rawset(_G, "AgentView", nil)
        assert(ok, rows)
        return rows, rows2
    end

    local function stop_texts(row)
        local t = {}
        for _, s in ipairs(row and row.stops or {}) do
            t[#t + 1] = type(s) == "table" and tostring(s.text) or tostring(s)
        end
        return table.concat(t, " || ")
    end

    it("RTV1. the agent view: an engaged thrower's row carries the free-hit fact; the enemy rows do not", function()
        board(true)
        local row, second = view_rows(true)
        assert.is_table(row, "x is offered")
        local txt = tostring(row.text)
        assert.truthy(txt:find("gets a free hit before it shoots", 1, true), txt)
        assert.truthy(txt:find("a thrower defeated first does not throw and its item is not returned", 1, true), txt)
        assert.are.equal("", stop_texts(row), "at 12 health the one free hit cannot kill: no stop")
        -- slot 2 (the enemy) is left alone: eng is offered there and is itself engaged (with x), so a slot-blind
        -- block would hang its own free-hit fact on that row
        local targets = 0
        for _, o in ipairs(second or {}) do
            if o.target then
                targets = targets + 1
            end
            assert.falsy(tostring(o.text):find("free hit", 1, true), "slot 2 untouched: " .. tostring(o.text))
        end
        assert.are.equal(2, targets, "PRECONDITION: the enemy rows, d and eng")
    end)

    it("RTV2. the agent view: an unengaged thrower's row has no free-hit text", function()
        board(false)
        local row = view_rows(false)
        assert.is_table(row, "x is offered")
        assert.falsy(tostring(row.text):find("free hit", 1, true), tostring(row.text))
        assert.are.equal("", stop_texts(row))
    end)

    it("RTV3. the agent view: a thrower the free hits may kill carries the stop", function()
        board(true, 3)
        local row = view_rows(false)
        assert.is_table(row, "x is offered")
        local st = stop_texts(row)
        assert.truthy(st:find("LETHAL possible", 1, true), st)
        assert.truthy(st:find("a thrower defeated first does not throw and its item is not returned", 1, true), st)
    end)

    it("RT3. an unengaged thrower: no free hit; the throw as before", function()
        board(false)
        dice({ 19 })
        local order = order_spy()
        local got = cast({ "x", "d", BOOTS })
        drive(pass)
        local s = table.concat(order, ", ") .. "\n" .. chat()
        assert.are.same({ "attack_declared:x", "after_attack_roll:x" }, order, s)
        assert.are.equal(12, State.units.x.health, s)
        assert.are.equal(12 - 6, State.units.d.health, s)
        assert.are.equal(1, count(State.players.player1.hand, BOOTS), s)
        assert.are.equal(1, #got, s)
    end)
end)

-- =========================================================================
-- OW. Overwhelm exhausts on any result
-- =========================================================================

describe("S259 OW -- Overwhelm exhausts the defender on every result", function()
    ---Red's Reckless Researcher x (elite) shoots `card` at 3.5".
    local function shoot(card, die_value)
        card_unit("x", "player1", { 0, 1, 0 }, RESEARCHER)
        card_unit("d", "player2", { 0, 1, 3.5 }, card, BIG)
        activate("x")
        die(die_value)
        local got = {}
        APSkills.use_skill("x", "Overwhelm", { "d" }, function(r)
            got[#got + 1] = r
        end)
        drive(pass)
        assert.are.equal(1, #got, chat())
        assert.is_true(got[1].valid ~= false, tostring(got[1].reason))
        return got[1]
    end

    -- ACC 3 vs DEF 12: 19 a hit, 5 a graze (8), 1 a critical graze, 20 a critical hit.
    local cases = { { 19, "hit" }, { 5, "graze" }, { 1, "crit_graze" }, { 20, "crit_hit" } }

    for _, c in ipairs(cases) do
        it("OW1. a " .. c[2] .. " exhausts a defender of the same rank (elite)", function()
            local r = shoot(RAIDER, c[1])
            assert.are.equal(c[2], r.result_type, chat())
            assert.is_true(State.units.d.exhausted == true, chat())
        end)
        it("OW2. a " .. c[2] .. " does not exhaust a defender of a higher rank (unique)", function()
            local r = shoot(ARSONIST, c[1])
            assert.are.equal(c[2], r.result_type, chat())
            assert.is_falsy(State.units.d.exhausted, chat())
        end)
    end

    it("OW3. damage fully prevented: the defender is still exhausted (no damage condition)", function()
        Events.on("on_damage_about_to_be_dealt", function(p)
            if p.target_id == "d" then
                p.amount = 0
            end
        end, { source_id = "s259_prevent", priority = 2 })
        local r = shoot(RAIDER, 5)
        assert.are.equal("graze", r.result_type, chat())
        assert.are.equal(BIG, State.units.d.health, "PRECONDITION: no damage: " .. chat())
        assert.is_true(State.units.d.exhausted == true, chat())
    end)

    it("OW4. an attack cancelled before its roll (the target gone in the declared window) exhausts nothing", function()
        card_unit("x", "player1", { 0, 1, 0 }, RESEARCHER)
        card_unit("d", "player2", { 0, 1, 3.5 }, RAIDER, BIG)
        card_unit("other", "player2", { 0, 1, 6 }, RAIDER, BIG)
        activate("x")
        die(19)
        local real_w = SpellsSwift.check_timing_window
        local gone_unit = nil
        stub(SpellsSwift, "check_timing_window", function(wt, ctx, ...)
            if wt == "attack_declared" and ctx and ctx.attacker_id == "x" then
                gone_unit = State.units.d
                State.units.d = nil
            end
            return real_w(wt, ctx, ...)
        end)
        local got = {}
        APSkills.use_skill("x", "Overwhelm", { "d" }, function(r)
            got[#got + 1] = r
        end)
        drive(pass)
        assert.are.equal(1, #got, chat())
        assert.is_true(got[1].cancelled == true, chat())
        assert.is_falsy(gone_unit.exhausted, chat())
        assert.is_falsy(State.units.other.exhausted, chat())
    end)
end)

-- =========================================================================
-- BB. Bombardment and a Rush of Salvation runner
-- =========================================================================

describe("S259 BB -- Bombardment's splash leaves out the Rush of Salvation absorber", function()
    ---Red's Sek'Takar x shoots Blue's d at 6"; Blue's o stands within 3" of d; Blue's ab starts away (Rush runner)
    ---or, without Rush, stands at the run point as a bystander.
    local function board(rush)
        card_unit("x", "player1", { 0, 1, 0 }, ARSONIST)
        card_unit("d", "player2", { 0, 1, 6 }, RAIDER, BIG)
        card_unit("o", "player2", { -1.6, 1, 6.5 }, RAIDER, BIG)
        if rush then
            card_unit("ab", "player2", { 5, 1, 6 }, RAIDER, BIG)
            State.players.player2.hand = { RUSH }
        else
            card_unit("ab", "player2", { 0, 1, 7.6 }, RAIDER, BIG)
        end
        activate("x")
        die(19)
        local got = {}
        APSkills.use_skill("x", "Bombardment", { "d" }, function(r)
            got[#got + 1] = r
        end)
        local rushed = 0
        local seen = drive(function(pd)
            if rush and is_window(pd, "attack_declared") and rushed == 0 then
                rushed = rushed + 1
                return { card_name = RUSH, targets = { "ab", { 0, 1, 7.6 } } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(rush and 1 or 0, rushed, s)
        assert.are.equal(1, #got, s)
        assert.are.equal("hit", got[1].result_type, s)
        return got[1], s
    end

    it("BB1. the absorber takes only the attack's damage, not the splash; the other unit takes 3", function()
        local r, s = board(true)
        assert.is_true(Movement.is_within("d", "ab", 3), "PRECONDITION: the runner stands within 3 of d: " .. s)
        assert.are.equal(0, count(r.splash_targets, "ab"), s)
        assert.are.equal(1, count(r.splash_targets, "o"), s)
        assert.are.equal(BIG, State.units.d.health, "the defender takes nothing: " .. s)
        assert.are.equal(BIG - r.damage, State.units.ab.health, "the absorber: the attack only: " .. s)
        assert.are.equal(BIG - 3, State.units.o.health, s)
    end)

    it("BB2. no absorber: every other unit within 3 inches takes 3, as before", function()
        local r, s = board(false)
        assert.are.equal(1, count(r.splash_targets, "ab"), s)
        assert.are.equal(1, count(r.splash_targets, "o"), s)
        assert.are.equal(BIG - r.damage, State.units.d.health, s)
        assert.are.equal(BIG - 3, State.units.ab.health, s)
        assert.are.equal(BIG - 3, State.units.o.health, s)
    end)
end)

-- =========================================================================
-- EN. Entrap the Mind: the real owner's units make no reaction attack on their own unit
-- =========================================================================

describe("S259 EN -- Entrap the Mind: no Overwatch, Counterattack or Riposte from the real owner", function()
    ---Red's c1 (active, far away) has taken Blue's Raider t through Entrap the Mind.
    local function control()
        card_unit("c1", "player1", { 20, 1, 20 }, RAIDER, 30)
        card_unit("t", "player2", { 0, 1, 0 }, RAIDER, 30)
        activate("c1")
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "t"))
        assert.are.equal("player1", State.units.t.owner, "PRECONDITION: controlled")
        assert.are.equal("player2", State.units.t._entrapped_true_owner)
        Engagement.update()
    end

    ---Back with its owner side: t reads as an ordinary Red unit (the control case: an ordinary enemy of Blue).
    local function uncontrol()
        State.units.t._entrapped_true_owner = nil
        Engagement.update()
    end

    local function granted_move(dest)
        local res = nil
        Actions.execute_granted_ap_action("t", "move", { destination = dest }, function(r)
            res = r
        end)
        local seen = drive(pass)
        return res, seen
    end

    it("EN0. the shared predicate", function()
        control()
        card_unit("h", "player2", { -6, 1, 0 }, SENTINEL, 30)
        card_unit("r", "player1", { 6, 1, 0 }, RAIDER, 30)
        assert.is_true(State.is_real_owner_unit_of_controlled("h", "t"))
        assert.is_true(State.is_real_owner_unit_of_controlled(State.units.h, State.units.t))
        assert.is_false(State.is_real_owner_unit_of_controlled("r", "t"), "the controller's unit")
        assert.is_false(State.is_real_owner_unit_of_controlled("t", "h"), "h is not controlled")
        assert.is_false(State.is_real_owner_unit_of_controlled(nil, "t"))
        uncontrol()
        assert.is_false(State.is_real_owner_unit_of_controlled("h", "t"))
    end)

    describe("Overwatch", function()
        local function holder_board()
            control()
            card_unit("h", "player2", { -6, 1, 0 }, SENTINEL, 30)
        end

        ---Count the Overwatch prompts RAISED (enqueued), whether or not the queue's revalidate later drops them:
        ---each gate (handler, _overwatch_next, revalidate) must stop the offer on its own.
        local function raised_spy()
            local n = 0
            local real_e = State.enqueue_decision
            stub(State, "enqueue_decision", function(entry)
                if type(entry) == "table" and entry.type == "overwatch" then
                    n = n + 1
                end
                return real_e(entry)
            end)
            return function()
                return n
            end
        end

        it("EN1b. the handler raises no prompt and starts no chain for the controlled unit's move", function()
            holder_board()
            local raised = raised_spy()
            local resumed = 0
            stub(Phases, "_resume_after_move", function()
                resumed = resumed + 1
            end)
            State.units.t.position = { -3, 1, 0 }
            Events.fire("on_move_resolved", { unit_id = "t" })
            assert.are.equal(0, raised())
            assert.are.equal(0, resumed, "no chain started: nothing to resume")
            assert.is_nil(State.pending_decision)
            -- control: an ordinary enemy's move raises it
            uncontrol()
            Events.fire("on_move_resolved", { unit_id = "t" })
            assert.are.equal(1, raised())
        end)

        it("EN1. the real owner's holder is not offered a shot when its controlled unit moves in band", function()
            holder_board()
            die(15)
            local res, seen = granted_move({ -3, 1, 0 })
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            assert.is_table(res, s)
            assert.are.equal(-3, (Movement.xyz(State.units.t.position)), "PRECONDITION: the move happened: " .. s)
            assert.is_true(Movement.is_within("h", "t", 10), "PRECONDITION: in band: " .. s)
            for _, p in ipairs(seen) do
                assert.is_nil(p:find("overwatch", 1, true), s)
            end
            assert.is_falsy(State.units.h.exhausted, s)
            assert.are.equal(30, State.units.t.health, s)
        end)

        it(
            "EN1v. the agent view's Overwatch warning (AgentView.overwatch_at) leaves the real owner's holder out",
            function()
                holder_board()
                dofile("lua/agent_view.lua")
                local AV = AgentView
                AV.C.me = "player1"
                AV._rc = {}
                local ok, err = pcall(function()
                    assert.are.equal(0, #AV.overwatch_at("t", { -3, 1, 0 }))
                    uncontrol()
                    local ow = AV.overwatch_at("t", { -3, 1, 0 })
                    assert.are.equal(1, #ow, "control: an ordinary enemy's landing is warned")
                    assert.are.equal("h", ow[1].holder)
                end)
                rawset(_G, "AgentView", nil)
                assert(ok, err)
            end
        )

        it("EN1c. control: an ordinary enemy's move in band is offered the shot", function()
            holder_board()
            uncontrol()
            die(15)
            local _, seen = granted_move({ -3, 1, 0 })
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            local offered = false
            for _, p in ipairs(seen) do
                if p:find("overwatch@player2", 1, true) then
                    offered = true
                end
            end
            assert.is_true(offered, s)
        end)

        ---Two Blue holders; the move fires while t reads as an ordinary Red unit, so the first holder's prompt is up
        ---and the second waits in the chain's queue. Then t is back under control (`controlled_again`).
        local function queued(controlled_again)
            control()
            uncontrol()
            card_unit("h1", "player2", { -6, 1, 0 }, SENTINEL, 30)
            card_unit("h2", "player2", { -6, 1, 3 }, SENTINEL, 30)
            local resumed = 0
            stub(Phases, "_resume_after_move", function()
                resumed = resumed + 1
            end)
            Events.fire("on_move_resolved", { unit_id = "t" })
            local pd = State.pending_decision
            assert.is_table(pd, "PRECONDITION: the first holder's prompt")
            assert.are.equal("overwatch", pd.type)
            local first = pd.unit_id
            local second = (first == "h1") and "h2" or "h1"
            assert.are.equal(1, #Templates.get_overwatch_queue(), "PRECONDITION: the second holder is queued")
            if controlled_again then
                State.units.t._entrapped_true_owner = "player2"
            end
            local raised = raised_spy()
            State.resolve_decision({ overwatch = false })
            return second, function()
                return resumed
            end, raised
        end

        it("EN2. the queued path (_overwatch_next): the real owner's queued holder is not offered", function()
            local _, resumed, raised = queued(true)
            assert.is_nil(State.pending_decision, chat())
            assert.are.equal(0, raised(), "not even raised (the revalidate gate is not what stops it)")
            assert.are.equal(1, resumed(), "the mover's flow resumes once")
        end)

        it("EN2c. control: the queued holder IS offered for an ordinary enemy", function()
            local second = queued(false)
            assert.is_table(State.pending_decision, chat())
            assert.are.equal("overwatch", State.pending_decision.type)
            assert.are.equal(second, State.pending_decision.unit_id)
        end)

        ---One Blue holder whose prompt is queued behind an unrelated prompt; t is back under control before it is
        ---promoted (the revalidate gate).
        local function revalidated(controlled_again)
            control()
            uncontrol()
            card_unit("h", "player2", { -6, 1, 0 }, SENTINEL, 30)
            local resumed = 0
            stub(Phases, "_resume_after_move", function()
                resumed = resumed + 1
            end)
            State.set_pending_decision({ type = "s259_hold", player_key = "player1", callback = function() end })
            Events.fire("on_move_resolved", { unit_id = "t" })
            assert.are.equal("s259_hold", State.pending_decision.type)
            assert.are.equal(1, #State._decision_queue, "PRECONDITION: the overwatch prompt is queued")
            if controlled_again then
                State.units.t._entrapped_true_owner = "player2"
            end
            State.resolve_decision(nil)
            return function()
                return resumed
            end
        end

        it(
            "EN3. the revalidate path: a queued prompt is dropped once its mover is the holder's own controlled unit",
            function()
                local resumed = revalidated(true)
                assert.is_nil(State.pending_decision, chat())
                assert.are.equal(1, resumed(), "the mover's flow resumes once")
            end
        )

        it("EN3c. control: promoted for an ordinary enemy", function()
            revalidated(false)
            assert.is_table(State.pending_decision, chat())
            assert.are.equal("overwatch", State.pending_decision.type)
        end)
    end)

    describe("Counterattack and Riposte", function()
        ---The controlled t attacks Blue's `card` (a free attack: Counterattack / Riposte answer those, S145).
        local function attack(card, die_value, ordinary)
            control()
            card_unit("v", "player2", { -1.6, 1, 0 }, card, BIG)
            if ordinary then
                uncontrol()
            end
            local answered = 0
            local real_r = Combat.resolve_retaliation
            stub(Combat, "resolve_retaliation", function(rid, tid, cb, kind, opts)
                if rid == "v" and tid == "t" and kind == "retaliation" then
                    answered = answered + 1
                end
                return real_r(rid, tid, cb, kind, opts)
            end)
            die(die_value)
            local res = nil
            Actions._resolve_free_attack("t", "v", "melee", nil, function(r)
                res = r
            end)
            drive(pass)
            assert.is_table(res, chat())
            assert.is_true(res.valid ~= false, tostring(res.reason))
            return res, answered
        end

        it("EN4. the real owner's Counterattack unit does not answer its controlled unit's hit", function()
            local res, answered = attack(REVENANT, 19)
            assert.are.equal("hit", res.result_type, chat())
            assert.are.equal(0, answered, chat())
            assert.are.equal(30, State.units.t.health, chat())
            assert.is_false(Templates.retaliation_reaches("v", "t"))
        end)

        it("EN4c. control: it answers an ordinary enemy's hit", function()
            local res, answered = attack(REVENANT, 19, true)
            assert.are.equal("hit", res.result_type, chat())
            assert.are.equal(1, answered, chat())
        end)

        it("EN5. the real owner's Riposte unit does not answer its controlled unit's graze", function()
            local res, answered = attack(LANCER, 5)
            assert.are.equal("graze", res.result_type, chat())
            assert.are.equal(0, answered, chat())
        end)

        it("EN5c. control: it answers an ordinary enemy's graze", function()
            local res, answered = attack(LANCER, 5, true)
            assert.are.equal("graze", res.result_type, chat())
            assert.are.equal(1, answered, chat())
        end)

        it("EN6. a card attack (Templates.answer_card_attack): no answer from the real owner's unit", function()
            control()
            card_unit("v", "player2", { -1.6, 1, 0 }, REVENANT, BIG)
            local answered = 0
            stub(Combat, "resolve_retaliation", function(_rid, _tid, cb)
                answered = answered + 1
                cb()
            end)
            local done = 0
            Templates.answer_card_attack("t", "v", { result_type = "hit" }, function()
                done = done + 1
            end)
            assert.are.equal(0, answered)
            assert.are.equal(1, done)
            uncontrol()
            Templates.answer_card_attack("t", "v", { result_type = "hit" }, function()
                done = done + 1
            end)
            assert.are.equal(1, answered, "control: an ordinary enemy is answered")
            assert.are.equal(2, done)
        end)
    end)
end)

-- =========================================================================
-- TS. Tempest Scepter path attacks deal ATTACK damage (owner ruling 2026-12-17: "it's a regular attack")
-- =========================================================================
-- The card: "Whenever this unit performs a ranged attack, it resolves a free ranged attack against each unit through
-- which line of sight was traced." Each path attack's damage is `source = "attack"` (was "relic"), so everything
-- that reads attack damage reads it: Retribution and Echo of Sarstan (the path unit's seat), Divine Retribution on
-- a fully prevented path attack, Caldera's Fist, Hit and Run (offered after the defeat: a path attack fires no
-- on_attack_resolved, `source_context.no_attack_resolved`).

describe("S259 TS -- a Tempest Scepter path attack is attack damage", function()
    ---Red's pb (Tempest Scepter) shoots Blue's en at 8"; `mid` stands on the line at 4" (Blue's unless `mid_owner`).
    local function board(opts)
        opts = opts or {}
        card_unit("pb", "player1", { 0, 1, 0 }, ARSONIST, opts.pb_health or BIG)
        card_unit("mid", opts.mid_owner or "player2", { 4, 1, 0 }, opts.mid_card or RAIDER, opts.mid_health or BIG)
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER, BIG)
        for _, item in ipairs(opts.items or {}) do
            local ok, why = EffectRegistry.equip_attachment("pb", item, nil, { reason = "transfer" })
            assert(ok, tostring(why))
        end
        local ok, why = EffectRegistry.equip_attachment("pb", "Tempest Scepter")
        assert(ok, tostring(why))
        activate("pb")
        assert.is_true(Combat.validate_ranged_attack("pb", "en").valid, "PRECONDITION: pb can shoot en")
    end

    local function shoot()
        local calls = { n = 0 }
        Actions.perform_attack("pb", "en", "ranged", function()
            calls.n = calls.n + 1
        end)
        return calls
    end

    ---A swift prompt's window and the defender it names (nil for another prompt).
    local function window_of(pd)
        if pd.type ~= "swift_reaction" then
            return nil, nil
        end
        local tc = pd.context and pd.context.trigger_context or {}
        return pd.context.window_type, tc.target_id
    end

    ---Every damage context the path unit `uid` is dealt (on_damage_about_to_be_dealt payloads).
    local function damage_spy(uid)
        local seen = {}
        Events.on("on_damage_about_to_be_dealt", function(p)
            if p.target_id == uid then
                seen[#seen + 1] = { source = p.source, sc = p.source_context, by = p.source_unit_id }
            end
        end, { source_id = "spec:s259_ts_spy", priority = 1 })
        return seen
    end

    it("TS0. the path attack's damage carries source 'attack' and a ranged attack's source_context", function()
        die(19)
        board()
        local seen = damage_spy("mid")
        local calls = shoot()
        drive(pass)
        assert.are.equal(1, #seen, chat())
        assert.are.equal("attack", seen[1].source)
        assert.are.equal("pb", seen[1].by)
        assert.are.equal("ranged", seen[1].sc.attack_type, "Caldera's Fist recomputes by it")
        assert.is_table(seen[1].sc.attack)
        assert.are.equal(seen[1].sc.attack.result_type, seen[1].sc.attack_result)
        assert.is_true(seen[1].sc.no_attack_resolved, "a path attack fires no on_attack_resolved")
        assert.are.equal(1, calls.n)
    end)

    it("TS1. an enemy path unit's seat is offered Retribution as it suffers the damage; it reflects on pb", function()
        die(19)
        board()
        State.players.player2.hand = { "Retribution" }
        local offered, played = 0, 0
        local calls = shoot()
        local seen = drive(function(pd)
            local w, tid = window_of(pd)
            if w == "damage_suffered" and tid == "mid" then
                offered = offered + 1
                played = played + 1
                return { card_name = "Retribution" }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, offered, s)
        local lost = BIG - State.units.mid.health
        assert.is_true(lost > 0, s)
        assert.are.equal(BIG - lost, State.units.pb.health, "the same amount back to the bearer: " .. s)
        assert.are.equal(1, calls.n, s)
    end)

    it("TS1b. an enemy path unit's seat is offered Echo of Sarstan before the damage", function()
        die(19)
        board()
        State.players.player2.hand = { "Echo of Sarstan" }
        local offered = 0
        local calls = shoot()
        local seen = drive(function(pd)
            local w, tid = window_of(pd)
            if w == "damage_about_to_be_dealt" and tid == "mid" then
                offered = offered + 1
            end
            return nil
        end)
        assert.are.equal(1, offered, table.concat(seen, ", "))
        assert.are.equal(1, calls.n)
    end)

    it(
        "TS1c. the bearer's OWN unit on the path: its seat (the bearer's) is offered Retribution, as for any "
            .. "attack damage on a unit (the window's responder is the damaged unit's owner)",
        function()
            die(19)
            board({ mid_owner = "player1" })
            State.players.player1.hand = { "Retribution" }
            local offered = 0
            local calls = shoot()
            local seen = drive(function(pd)
                local w, tid = window_of(pd)
                if w == "damage_suffered" and tid == "mid" then
                    offered = offered + 1
                    assert.are.equal("player1", pd.player_key)
                end
                return nil
            end)
            assert.are.equal(1, offered, table.concat(seen, ", "))
            assert.are.equal(1, calls.n)
        end
    )

    describe("Divine Retribution", function()
        ---Every on_damage_about_to_be_dealt on `uid` is fully prevented (a stand-in for a ward).
        local function prevent_on(uid)
            Events.on("on_damage_about_to_be_dealt", function(p)
                if p.target_id == uid then
                    p.amount = 0
                end
            end, { source_id = "spec:s259_ts_ward", priority = 1 })
        end

        it(
            "TS2. a fully prevented path attack on an enemy offers that enemy Divine Retribution; it attacks pb",
            function()
                die(19)
                Legacies.register("player2", "Divine Retribution")
                board({ mid_card = ARSONIST })
                prevent_on("mid")
                local offers = 0
                local calls = shoot()
                local seen = drive(function(pd)
                    if pd.type == "divine_retribution" then
                        offers = offers + 1
                        return { attack = true }
                    end
                    return nil
                end)
                local s = table.concat(seen, ", ") .. "\n" .. chat()
                assert.are.equal(1, offers, s)
                assert.are.equal(BIG, State.units.mid.health, "prevented: " .. s)
                assert.is_true(State.units.pb.health < BIG, "mid's Divine Retribution attack hit pb: " .. s)
                assert.are.equal(1, calls.n, s)
            end
        )

        it(
            "TS2b. the bearer's own unit on the path, fully prevented: no Divine Retribution (not an enemy attack; "
                .. "the ally cannot attack a friendly unit)",
            function()
                die(19)
                Legacies.register("player1", "Divine Retribution")
                board({ mid_owner = "player1", mid_card = ARSONIST })
                prevent_on("mid")
                local offers = 0
                local calls = shoot()
                drive(function(pd)
                    if pd.type == "divine_retribution" then
                        offers = offers + 1
                        return { attack = true }
                    end
                    return nil
                end)
                assert.are.equal(0, offers, chat())
                assert.are.equal(1, calls.n)
            end
        )

        it(
            "TS2c. both seats hold Divine Retribution and every attack is prevented: the chain stops; one hand-back",
            function()
                die(19)
                Legacies.register("player1", "Divine Retribution")
                Legacies.register("player2", "Divine Retribution")
                board({ mid_card = ARSONIST })
                prevent_on("mid")
                prevent_on("pb")
                local offers = 0
                local calls = shoot()
                drive(function(pd)
                    if pd.type == "divine_retribution" then
                        offers = offers + 1
                        return { attack = true }
                    end
                    return nil
                end, 200)
                assert.is_true(offers >= 2, "the answer is answered: " .. offers)
                assert.is_true(offers <= Legacies.DIVINE_RETRIBUTION_MAX_CHAIN + 1, "bounded: " .. offers)
                assert.are.equal(1, calls.n, chat())
                assert.are.equal(0, Legacies._divine_retribution_chain or 0, "every link released")
            end
        )
    end)

    it("TS3. a path attack that defeats an enemy offers the bearer's Hit and Run (Scout's Boots)", function()
        die(19)
        board({ items = { BOOTS }, mid_health = 1 })
        assert.is_truthy(EffectRegistry.has_skill("pb", "Hit and Run"), "fixture: Scout's Boots")
        local offers = 0
        local calls = shoot()
        local seen = drive(function(pd)
            if pd.type == "action_granted_move" and pd.context and pd.context.title == "Hit and Run" then
                offers = offers + 1
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.is_nil(State.units.mid, "the path attack defeated mid: " .. s)
        assert.are.equal(1, offers, s)
        assert.are.equal(1, calls.n, s)
    end)

    it("TS4. Caldera's Fist is offered on a path attack's damage (the bearer's item)", function()
        die(19)
        Legacies.register("player1", "Caldera's Fist")
        board({ items = { BOOTS } })
        local offers = 0
        local calls = shoot()
        drive(function(pd)
            if pd.type == "calderas_fist" and pd.context.target_id == "mid" then
                offers = offers + 1
            end
            return nil
        end)
        assert.are.equal(1, offers, chat())
        assert.are.equal(1, calls.n)
    end)

    it("TS5. a 'next attack' bonus (Rites of Might) is spent by the main shot; the path attack gets none", function()
        die(19)
        board()
        Spells.arm_activation_effect("rites_of_might", { target_id = "pb", engaged_count = 2, used = false })
        local bonus = {}
        local real_resolve = Combat.resolve_attack
        stub(Combat, "resolve_attack", function(a, t, ty, d, o)
            local r = real_resolve(a, t, ty, d, o)
            if not (o and o.preview) then
                bonus[#bonus + 1] = t .. "=" .. tostring(r.bonus_damage or 0)
            end
            return r
        end)
        local calls = shoot()
        drive(pass)
        assert.are.same({ "en=2", "mid=0" }, bonus)
        assert.are.equal(1, calls.n)
    end)

    it("TS6. the agent's journal line for the path damage carries no '(relic)' tag", function()
        die(19)
        board()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        AV._rc = {}
        AV.install("player1")
        local calls = shoot()
        drive(pass)
        local all = table.concat(AV.journal_events("player1"), " | ")
        rawset(_G, "AgentView", nil)
        assert.is_true(State.units.mid.health < BIG, all)
        assert.is_falsy(all:find("(relic)", 1, true), all)
        assert.are.equal(1, calls.n)
    end)

    it(
        "TS7. Caldera's Fist destroys the bearer's Hunter's Bow on a path attack: +2, and the bow's ranged POW comes "
            .. "off (the recompute reads attack_type = ranged)",
        function()
            die(19)
            Legacies.register("player1", "Caldera's Fist")
            board({ items = { "Hunter's Bow" } })
            -- the figures from the real stats, not assumed: the path hit with the bow, and without it
            local with_bow = Combat.resolve_attack("pb", "mid", "ranged", 19, { preview = true })
            assert.are.equal("hit", with_bow.result_type)
            -- no attack_type: Ranged Expert does not apply
            local bow_pow = with_bow.damage - Legacies._attack_damage_now("pb", "mid", with_bow, nil)
            assert.is_true(bow_pow > 0, "PRECONDITION: the bow's Ranged Expert adds POW on a ranged attack")
            local expected = with_bow.damage - bow_pow + 2
            local picked = 0
            local calls = shoot()
            local seen = drive(function(pd)
                if pd.type == "calderas_fist" and pd.context.target_id == "mid" then
                    for _, o in ipairs(pd.context.options) do
                        if o.label:find("Hunter's Bow (+2", 1, true) then
                            picked = picked + 1
                            return { card_name = o.name }
                        end
                    end
                end
                return nil
            end)
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            assert.are.equal(1, picked, s)
            assert.are.equal(expected, BIG - State.units.mid.health, "with the bow " .. with_bow.damage .. ": " .. s)
            assert.are.equal(BIG - with_bow.damage, State.units.en.health, "the main shot had the bow: " .. s)
            assert.are.equal(1, calls.n, s)
        end
    )

    describe("the path is attacked in order along the line, nearest the bearer first", function()
        ---pb shoots en at 8"; `near` at 3" and `far` at 5.5" on the line, created in `order`.
        local function line_board(near, far, near_first, pb_health)
            card_unit("pb", "player1", { 0, 1, 0 }, ARSONIST, pb_health or BIG)
            local spots = { { near, 3 }, { far, 5.5 } }
            if not near_first then
                spots = { spots[2], spots[1] }
            end
            for _, sp in ipairs(spots) do
                card_unit(sp[1], "player2", { sp[2], 1, 0 }, RAIDER, BIG)
            end
            card_unit("en", "player2", { 8, 1, 0 }, RAIDER, BIG)
            local ok, why = EffectRegistry.equip_attachment("pb", "Tempest Scepter")
            assert(ok, tostring(why))
            activate("pb")
        end

        local function rolled_order()
            local order = {}
            local real_resolve = Combat.resolve_attack
            stub(Combat, "resolve_attack", function(a, t, ty, d, o)
                if not (o and o.preview) and t ~= "en" then
                    order[#order + 1] = t
                end
                return real_resolve(a, t, ty, d, o)
            end)
            return order
        end

        for _, ids in ipairs({ { "a", "b" }, { "b", "a" }, { "p1", "p2" }, { "p2", "p1" } }) do
            for _, near_first in ipairs({ true, false }) do
                local near, far = ids[1], ids[2]
                it(
                    "TS8. near "
                        .. near
                        .. ", far "
                        .. far
                        .. ", "
                        .. (near_first and "near" or "far")
                        .. " created first: the near unit is rolled first",
                    function()
                        die(19)
                        line_board(near, far, near_first)
                        local order = rolled_order()
                        shoot()
                        drive(pass)
                        assert.are.same({ near, far }, order)
                    end
                )
            end
        end

        for _, first in ipairs({ "b", "a" }) do
            it("TS8b. two units level along the line (same t): by unit id, " .. first .. " created first", function()
                die(19)
                card_unit("pb", "player1", { 0, 1, 0 }, ARSONIST, BIG)
                local other = first == "a" and "b" or "a"
                card_unit(first, "player2", { 4, 1, first == "a" and 0.4 or -0.4 }, RAIDER, BIG)
                card_unit(other, "player2", { 4, 1, other == "a" and 0.4 or -0.4 }, RAIDER, BIG)
                card_unit("en", "player2", { 8, 1, 0 }, RAIDER, BIG)
                local ok, why = EffectRegistry.equip_attachment("pb", "Tempest Scepter")
                assert(ok, tostring(why))
                activate("pb")
                local order = rolled_order()
                shoot()
                drive(pass)
                assert.are.same({ "a", "b" }, order, chat())
            end)
        end

        -- S261 (S260 review): the agent view's line (AgentView.tempest_line) breaks a tie along the line the engine's
        -- way, by unit id (legacies.lua's path sort), so units level on the line (five: Lua's sort permutes equal keys
        -- from four up) read in the order they are attacked whatever order they were created in.
        local made_orders = { { "c", "b", "a", "e", "d" }, { "a", "b", "c", "d", "e" }, { "e", "d", "c", "b", "a" } }
        for _, made in ipairs(made_orders) do
            it(
                "TS8c. five units level along the line, made "
                    .. table.concat(made)
                    .. ": the agent's line is "
                    .. "the engine's order, by unit id",
                function()
                    die(19)
                    card_unit("pb", "player1", { 0, 1, 0 }, ARSONIST, BIG)
                    local z = { a = 0.4, b = 0.2, c = 0, d = -0.2, e = -0.4 }
                    for _, id in ipairs(made) do
                        card_unit(id, "player2", { 4, 1, z[id] }, RAIDER, BIG)
                    end
                    card_unit("en", "player2", { 8, 1, 0 }, RAIDER, BIG)
                    local ok, why = EffectRegistry.equip_attachment("pb", "Tempest Scepter")
                    assert(ok, tostring(why))
                    activate("pb")
                    dofile("lua/agent_view.lua")
                    local AV = AgentView
                    AV.C.me = "player1"
                    local line = AV.tempest_line("pb", "en")
                    rawset(_G, "AgentView", nil)
                    assert.are.same({ "a", "b", "c", "d", "e" }, line)
                    local order = rolled_order()
                    shoot()
                    drive(pass)
                    assert.are.same(line, order, chat())
                end
            )
        end

        for _, ids in ipairs({ { "a", "b" }, { "b", "a" } }) do
            it(
                "TS9. near "
                    .. ids[1]
                    .. ": the bearer killed by Retribution on the NEAR unit's damage does not "
                    .. "attack the far one",
                function()
                    local near, far = ids[1], ids[2]
                    die(19)
                    line_board(near, far, false, 5)
                    State.players.player2.hand = { "Retribution" }
                    local reflected_for = nil
                    local calls = shoot()
                    local seen = drive(function(pd)
                        local w, tid = window_of(pd)
                        if w == "damage_suffered" and (tid == near or tid == far) and reflected_for == nil then
                            reflected_for = tid
                            return { card_name = "Retribution" }
                        end
                        return nil
                    end)
                    local s = table.concat(seen, ", ") .. "\n" .. chat()
                    assert.are.equal(near, reflected_for, s)
                    assert.is_nil(State.units.pb, "Retribution defeated the bearer: " .. s)
                    assert.is_true(State.units[near].health < BIG, s)
                    assert.are.equal(BIG, State.units[far].health, "the far unit is not attacked: " .. s)
                    assert.are.equal(1, calls.n, s)
                end
            )
        end
    end)
end)
