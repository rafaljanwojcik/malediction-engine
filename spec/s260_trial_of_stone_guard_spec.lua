-- S260: a thrown engine error inside Trial of Stone (or Rebounding Throw) no longer leaves the cast unfinished.
-- Recorded 2026-12-16: "If an engine error is thrown in the damage, outcome or defeat step of either swing, the
-- spell's callback never runs and the game waits." Since S257 the roll continuation can run inside SpellsSwift's
-- after-roll pass (which logs a throw and stops) and otherwise inside State.resolve_decision's pcall (which logs it
-- and marks the flow given up), so the cast's own caller never sees the throw.
--
-- The guard: the error is reported on one chat line, anything the resolver holds is released, and the cast hands
-- back exactly once (play_spell's callback runs once, its frame leaves the stack). Nothing changes when nothing
-- throws (spec/s258_spell_attack_windows_spec.lua's TS and RT tests are the control).
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12, RNG 0
local TRIAL = "Trial of Stone"
local THROW = "Rebounding Throw"
local BOOTS = "Scout's Boots"
local FAVOR = "Fortune's Favor"
local FILLER = "Valorous Command"
local BOOM = "s260 injected engine error"

local said
local real_print
local real_roll
local restores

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
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.players.player1.deck = { FILLER, FILLER, FILLER }
    State.players.player2.deck = { FILLER, FILLER, FILLER }
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    restores = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    real_roll = Combat.roll_die
end)

after_each(function()
    for i = #restores, 1, -1 do
        restores[i]()
    end
    restores = {}
    Combat.roll_die = real_roll
    _G.printToAll = real_print
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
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

---Make `tbl[key]`'s `nth` call throw (the others go through). Returns a function giving the call count.
local function throw_on(tbl, key, nth)
    local real = tbl[key]
    assert(type(real) == "function", "no function " .. key)
    local calls = 0
    tbl[key] = function(...)
        calls = calls + 1
        if calls == nth then
            error(BOOM .. " (" .. key .. " #" .. nth .. ")")
        end
        return real(...)
    end
    restores[#restores + 1] = function()
        tbl[key] = real
    end
    return function()
        return calls
    end
end

---The cast, under a pcall (a production caller's own catch): returns the play_spell callbacks seen and the error.
local function cast(pk, name, targets)
    local got = {}
    local ok, err = pcall(Spells.play_spell, pk, name, targets, function(r)
        got[#got + 1] = r or true
    end)
    return got, (not ok) and tostring(err) or nil
end

---Answer every prompt with `answer(pd)` (nil = pass) until nothing is pending.
local function drive(answer, limit)
    for _ = 1, limit or 40 do
        local pd = State.pending_decision
        if not pd then
            break
        end
        State.resolve_decision(answer(pd))
    end
end

local function reported(step)
    local s = chat()
    return s:find("[Engine] " .. step .. " failed", 1, true) ~= nil and s:find(BOOM, 1, true) ~= nil
end

---Nothing is left pending: no decision, no open cast frame, no held HP defeat, no open cast tail.
local function assert_settled(got, err, s)
    assert.is_nil(err, "the throw escaped the cast: " .. tostring(err) .. "\n" .. s)
    assert.are.equal(1, #got, "the cast hands back exactly once: " .. s)
    assert.is_nil(State.pending_decision, s)
    assert.are.equal(0, ResolutionStack.depth(), "no cast frame left open: " .. s)
    assert.are.equal(0, EffectRegistry._hp_hold or 0, "no HP defeat hold left: " .. s)
    assert.are.equal(0, #Spells._open_tails, "no cast tail left open: " .. s)
end

-- =========================================================================
-- TG. Trial of Stone
-- =========================================================================

describe("S260 TG -- a throw inside Trial of Stone's swings ends the cast once", function()
    ---Red's Raider x (active) and Blue's Raider d nearby; Red holds Trial of Stone.
    local function board(x_health, d_health, red_hand)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER, x_health)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER, d_health)
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.hand = { TRIAL }
        for _, c in ipairs(red_hand or {}) do
            table.insert(State.players.player1.hand, c)
        end
        State.players.player2.hand = {}
        activate("x")
    end

    it("TG1. the damage step of the ally's swing throws: reported, no swing back, handed back once", function()
        board()
        dice({ 19, 19 })
        local n = throw_on(Combat, "apply_damage", 1)
        local got, err = cast("player1", TRIAL, { "x", "d" })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Trial of Stone"), s)
        assert.are.equal(1, n(), "no swing back after the throw: " .. s)
        assert.are.equal(12, State.units.x.health, s)
    end)

    it("TG2. the damage step of the swing back throws: reported, handed back once", function()
        board()
        dice({ 19, 19 })
        local n = throw_on(Combat, "apply_damage", 2)
        local got, err = cast("player1", TRIAL, { "x", "d" })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Trial of Stone"), s)
        assert.are.equal(2, n(), s)
        assert.are.equal(12 - 4, State.units.d.health, "the ally's swing landed: " .. s)
    end)

    it("TG3. the defeat check of the ally's swing throws: reported, handed back once", function()
        board()
        dice({ 19, 19 })
        throw_on(Combat, "check_defeat", 1)
        local got, err = cast("player1", TRIAL, { "x", "d" })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Trial of Stone"), s)
    end)

    it("TG4. the defeat check of the swing back throws: reported, handed back once", function()
        board()
        dice({ 19, 19 })
        throw_on(Combat, "check_defeat", 2)
        local got, err = cast("player1", TRIAL, { "x", "d" })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Trial of Stone"), s)
    end)

    it("TG5. the defeat of the defender (the ally's swing) throws: reported, handed back once", function()
        board(nil, 3)
        dice({ 19, 19 })
        local n = throw_on(Combat, "process_defeat", 1)
        local got, err = cast("player1", TRIAL, { "x", "d" })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Trial of Stone"), s)
        assert.are.equal(1, n(), s)
    end)

    it("TG6. the defeat of the ally (the swing back) throws: reported, handed back once", function()
        board(3, nil)
        dice({ 19, 19 })
        local n = throw_on(Combat, "process_defeat", 1)
        local got, err = cast("player1", TRIAL, { "x", "d" })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Trial of Stone"), s)
        assert.are.equal(1, n(), s)
        assert.are.equal(12 - 4, State.units.d.health, "the ally's swing landed first: " .. s)
    end)

    it("TG7. the outcome of the ally's swing throws: reported, nobody draws, handed back once", function()
        board()
        dice({ 19, 19 })
        throw_on(Combat, "fire_attack_outcome", 1)
        local got, err = cast("player1", TRIAL, { "x", "d" })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Trial of Stone"), s)
    end)

    it("TG8. the outcome of the swing back throws: reported, handed back once", function()
        board()
        dice({ 19, 19 })
        local n = throw_on(Combat, "fire_attack_outcome", 2)
        local got, err = cast("player1", TRIAL, { "x", "d" })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Trial of Stone"), s)
        assert.are.equal(2, n(), s)
    end)

    it("TG9. the ally's damage throws after Red's own Fortune's Favor (the continuation of a swift cast)", function()
        board(nil, nil, { FAVOR })
        dice({ 3, 19 }) -- the ally: 3 + 2 = 5, a miss; Red's extra die 15: a hit
        local n = throw_on(Combat, "apply_damage", 1)
        local got, err = cast("player1", TRIAL, { "x", "d" })
        local favored = 0
        drive(function(pd)
            local w = pd.type == "swift_reaction" and pd.context and pd.context.window_type
            local tc = pd.context and pd.context.trigger_context
            if w == "after_attack_roll" and pd.player_key == "player1" and tc and tc.attacker_id == "x" then
                favored = favored + 1
                return { card_name = FAVOR, targets = { 15, "new" } }
            end
            return nil
        end)
        local s = chat()
        assert.are.equal(1, favored, "Red's Fortune's Favor was offered and cast: " .. s)
        assert_settled(got, err, s)
        assert.is_true(reported("Trial of Stone"), s)
        assert.are.equal(1, n(), s)
    end)

    ---The ally's die is overridden; the swing back's die is a REAL die_roll prompt, answered through
    ---State.resolve_decision (whose own pcall would swallow a throw) -- the swing back runs on its own stack.
    local function swing_back_from_prompt(inject)
        board()
        local i = 0
        Combat.roll_die = function(pk, cb, ctx)
            i = i + 1
            if i == 1 then
                Combat._die_override = 19
                Combat._die_override_persist = false
            end
            return real_roll(pk, cb, ctx)
        end
        local got, err = cast("player1", TRIAL, { "x", "d" })
        assert.is_nil(err, tostring(err))
        assert.are.equal(0, #got, "the cast waits on the swing back's die")
        assert.are.equal("die_roll", State.pending_decision and State.pending_decision.type, chat())
        inject()
        drive(function(pd)
            if pd.type == "die_roll" then
                return 19
            end
            return nil
        end)
        return got
    end

    it("TG11. the swing back's damage throws after its die prompt: reported, handed back once", function()
        local n
        local got = swing_back_from_prompt(function()
            n = throw_on(Combat, "apply_damage", 1)
        end)
        local s = chat()
        assert_settled(got, nil, s)
        assert.is_true(reported("Trial of Stone"), s)
        assert.are.equal(1, n(), s)
        assert.is_nil(State._decision_gave_up, "the flow went on; nothing was given up: " .. s)
    end)

    it("TG12. the outcomes throw after the swing back's die prompt: reported, handed back once", function()
        local got = swing_back_from_prompt(function()
            throw_on(Combat, "fire_attack_outcome", 1)
        end)
        local s = chat()
        assert_settled(got, nil, s)
        assert.is_true(reported("Trial of Stone"), s)
        assert.is_nil(State._decision_gave_up, s)
    end)

    it(
        "TG13. the control: the swing back from its die prompt, nothing throws -- the cast ends once as before",
        function()
            local got = swing_back_from_prompt(function() end)
            local s = chat()
            assert_settled(got, nil, s)
            assert.is_falsy(s:find("[Engine] Trial of Stone failed", 1, true), s)
            assert.are.equal(12 - 4, State.units.x.health, s)
            assert.are.equal(12 - 4, State.units.d.health, s)
        end
    )

    it("TG10. a throw in the cast's own tail (after it handed back) is not swallowed", function()
        board()
        dice({ 19, 19 })
        local got, err
        local ok, perr = pcall(function()
            Spells.play_spell("player1", TRIAL, { "x", "d" }, function()
                error(BOOM .. " (tail)")
            end)
        end)
        got, err = { ok }, perr
        local s = chat()
        assert.is_false(got[1], "the tail's own throw reaches the caller: " .. s)
        assert.is_truthy(tostring(err):find("(tail)", 1, true), tostring(err))
        assert.is_falsy(reported("Trial of Stone"), "not reported as Trial of Stone's: " .. s)
    end)
end)

-- =========================================================================
-- RG. Rebounding Throw
-- =========================================================================

describe("S260 RG -- a throw inside Rebounding Throw's attack ends the cast once", function()
    ---Red's Raider x (active) carries Scout's Boots; Blue's Raider d stands 4" away.
    local function board(d_health)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER, d_health)
        local ok = EffectRegistry.equip_attachment("x", BOOTS, nil, { reason = "transfer" })
        assert.is_true(ok and true or false, "fixture: equipped")
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.hand = { THROW }
        State.players.player2.hand = {}
        activate("x")
    end

    local function pow_left()
        return Combat.effective_stat("x", "pow_mod", { attack_type = "ranged", defender_id = "d" })
    end

    it("RG1. the damage step throws: reported, no +2 POW left, handed back once", function()
        board()
        dice({ 19 })
        throw_on(Combat, "apply_damage", 1)
        local got, err = cast("player1", THROW, { "x", "d", BOOTS })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Rebounding Throw"), s)
        assert.are.equal(0, pow_left(), s)
    end)

    it("RG2. the defeat check throws: reported, handed back once", function()
        board()
        dice({ 19 })
        throw_on(Combat, "check_defeat", 1)
        local got, err = cast("player1", THROW, { "x", "d", BOOTS })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Rebounding Throw"), s)
        assert.are.equal(0, pow_left(), s)
    end)

    it("RG3. the defeat of the target throws: reported, handed back once", function()
        board(3)
        dice({ 19 })
        local n = throw_on(Combat, "process_defeat", 1)
        local got, err = cast("player1", THROW, { "x", "d", BOOTS })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Rebounding Throw"), s)
        assert.are.equal(1, n(), s)
    end)

    it("RG4. the outcome step throws: reported, handed back once", function()
        board()
        dice({ 19 })
        throw_on(Combat, "fire_attack_outcome", 1)
        local got, err = cast("player1", THROW, { "x", "d", BOOTS })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Rebounding Throw"), s)
    end)

    it("RG5. the item's return throws under the HP-defeat hold: the hold is released, handed back once", function()
        board()
        dice({ 19 })
        local n = throw_on(EffectRegistry, "unequip_attachment", 1)
        local got, err = cast("player1", THROW, { "x", "d", BOOTS })
        local s = chat()
        assert_settled(got, err, s)
        assert.is_true(reported("Rebounding Throw"), s)
        assert.are.equal(1, n(), s)
        assert.are.equal(12 - 6, State.units.d.health, "the throw landed: " .. s)
    end)

    it("RG7. the item's return throws after a deferred Counterattack answer (its own stack)", function()
        board()
        -- The answer step stands in for a prompt (a Counterattack's retaliation offer): its `after` runs later,
        -- from the test's own pcall, as State.resolve_decision would run it.
        local pending_after = nil
        local real_answer = Templates.answer_card_attack
        Templates.answer_card_attack = function(_a, _d, _r, after)
            pending_after = after
        end
        restores[#restores + 1] = function()
            Templates.answer_card_attack = real_answer
        end
        dice({ 19 })
        throw_on(EffectRegistry, "unequip_attachment", 1)
        local got, err = cast("player1", THROW, { "x", "d", BOOTS })
        assert.is_nil(err, tostring(err))
        assert.are.equal(0, #got, "the cast waits on the answer")
        assert.is_function(pending_after)
        local ok, aerr = pcall(pending_after)
        local s = chat()
        assert_settled(got, (not ok) and tostring(aerr) or nil, s)
        assert.is_true(reported("Rebounding Throw"), s)
    end)

    it("RG6. the damage throws after Red's own Fortune's Favor (the continuation of a swift cast)", function()
        board()
        State.players.player1.hand = { THROW, FAVOR }
        dice({ 3 }) -- 3 + 2 = 5: a miss; the extra die 15: a hit
        throw_on(Combat, "apply_damage", 1)
        local got, err = cast("player1", THROW, { "x", "d", BOOTS })
        local favored = 0
        drive(function(pd)
            local w = pd.type == "swift_reaction" and pd.context and pd.context.window_type
            if w == "after_attack_roll" and pd.player_key == "player1" then
                favored = favored + 1
                return { card_name = FAVOR, targets = { 15, "new" } }
            end
            return nil
        end)
        local s = chat()
        assert.are.equal(1, favored, s)
        assert_settled(got, err, s)
        assert.is_true(reported("Rebounding Throw"), s)
        assert.are.equal(0, pow_left(), s)
    end)
end)
