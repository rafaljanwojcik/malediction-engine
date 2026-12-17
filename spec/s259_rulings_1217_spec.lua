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
