-- S258: the owner's ruling of 2026-12-16 ("any attack is an attack regardless if its granted") applied to the two
-- spells that build their own attack rolls. Each attack opens the defender's three reaction windows, in a normal
-- attack's order: `attack_declared` (Rush of Salvation, Shifting Winds), `after_attack_roll` (Brewing Fate,
-- Fortune's Favor) and `hit_scored` (Disembody).
--
--   TS  Trial of Stone: "An ally performs a melee attack. Then the defender performs a melee attack against that
--       ally. The owner of the unit that dealt the highest damage draws a card." Two attacks, each with its windows;
--       the roles are reversed for the swing back.
--   RT  Rebounding Throw: "An ally equipped with an item performs a ranged attack with +2 POW against an enemy within
--       6 inches. After resolving the attack, return the equipped item to its owner's hand." One ranged attack; a
--       Shifting Winds redirect moves it, and the item still comes back after it.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12, RNG 0
local TRIAL = "Trial of Stone"
local THROW = "Rebounding Throw"
local BOOTS = "Scout's Boots"
local RUSH = "Rush of Salvation"
local WINDS = "Shifting Winds"
local BREW = "Brewing Fate"
local FAVOR = "Fortune's Favor"
local DISEMBODY = "Disembody"
local FILLER = "Valorous Command"

local said
local real_print
local real_roll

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
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    real_roll = Combat.roll_die
end)

after_each(function()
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

local function cast(pk, name, targets)
    local got = {}
    Spells.play_spell(pk, name, targets, function(r)
        got[#got + 1] = r or true
    end)
    return got
end

---Spy on every window SpellsSwift is asked to open (the call goes through). `hook(w, ctx)` runs first.
local function window_spy(hook)
    local calls = {}
    local real = SpellsSwift.check_timing_window
    SpellsSwift.check_timing_window = function(w, ctx, ...)
        calls[#calls + 1] = { window = w, attacker_id = ctx and ctx.attacker_id, target_id = ctx and ctx.target_id }
        if hook then
            hook(w, ctx)
        end
        return real(w, ctx, ...)
    end
    local function n(w, aid)
        local k = 0
        for _, c in ipairs(calls) do
            if c.window == w and (aid == nil or c.attacker_id == aid) then
                k = k + 1
            end
        end
        return k
    end
    local function restore()
        SpellsSwift.check_timing_window = real
    end
    return n, restore, calls
end

---Answer every prompt with `answer(pd)` (nil = pass) until nothing is pending. Returns the prompts seen.
local function drive(answer, limit)
    local seen = {}
    for _ = 1, limit or 40 do
        local pd = State.pending_decision
        if not pd then
            break
        end
        seen[#seen + 1] = pd.type
            .. "@"
            .. tostring(pd.player_key)
            .. ":"
            .. tostring(pd.context and pd.context.window_type)
        State.resolve_decision(answer(pd))
    end
    return seen
end

local function window_of(pd)
    return pd.type == "swift_reaction" and pd.context and pd.context.window_type or nil
end

local function attacker_of(pd)
    local tc = pd.context and pd.context.trigger_context
    return tc and tc.attacker_id
end

local function hand_size(pk)
    return #State.players[pk].hand
end

local function count(list, name)
    local k = 0
    for _, v in ipairs(list) do
        if v == name then
            k = k + 1
        end
    end
    return k
end

-- =========================================================================
-- TS. Trial of Stone
-- =========================================================================

describe("S258 TS -- Trial of Stone's two attacks open the reaction windows", function()
    ---Red's Raider x (active) and Blue's Raider d nearby; Red holds Trial of Stone.
    local function board(red_hand, blue_hand)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.hand = { TRIAL }
        for _, c in ipairs(red_hand or {}) do
            table.insert(State.players.player1.hand, c)
        end
        State.players.player2.hand = {}
        for _, c in ipairs(blue_hand or {}) do
            table.insert(State.players.player2.hand, c)
        end
        activate("x")
    end

    it("TS1. each swing opens attack_declared, after_attack_roll and hit_scored once; the cast ends once", function()
        board()
        dice({ 19, 19 })
        local n, restore = window_spy()
        local got = cast("player1", TRIAL, { "x", "d" })
        restore()
        local s = chat()
        assert.are.equal(1, n("attack_declared", "x"), s)
        assert.are.equal(1, n("attack_declared", "d"), s)
        assert.are.equal(1, n("after_attack_roll", "x"), s)
        assert.are.equal(1, n("after_attack_roll", "d"), s)
        assert.are.equal(1, n("hit_scored", "x"), s)
        assert.are.equal(1, n("hit_scored", "d"), s)
        assert.are.equal(12 - 4, State.units.d.health, s)
        assert.are.equal(12 - 4, State.units.x.health, s)
        assert.are.equal(1, #got, s)
        assert.is_nil(State.pending_decision)
    end)

    it("TS2. Blue's Rush of Salvation on the ally's swing: the absorber takes it, the absorb counts", function()
        board(nil, { RUSH })
        card_unit("ab", "player2", { 6, 1, 0 }, RAIDER)
        dice({ 19, 19 })
        local got = cast("player1", TRIAL, { "x", "d" })
        assert.are.equal(0, #got, "the cast waits on the declared window")
        local rushed = 0
        local seen = drive(function(pd)
            if window_of(pd) == "attack_declared" and attacker_of(pd) == "x" then
                rushed = rushed + 1
                return { card_name = RUSH, targets = { "ab", { 1.6, 1, 1.6 } } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, rushed, s)
        assert.are.equal(12, State.units.d.health, "the defender is untouched: " .. s)
        assert.are.equal(12 - 4, State.units.ab.health, "the absorber took the hit: " .. s)
        assert.are.equal(12 - 4, State.units.x.health, "the defender still swung back: " .. s)
        -- 4 absorbed vs 4: a tie, nobody draws (the absorb counts, FAQ p24)
        assert.are.equal(0, hand_size("player1"), s)
        assert.are.equal(0, hand_size("player2"), s)
        assert.are.equal(1, #got, s)
    end)

    it("TS3. Red's Rush of Salvation on the swing back: Red's absorber takes it; the cast ends once", function()
        board({ RUSH })
        card_unit("ab", "player1", { -6, 1, 0 }, RAIDER)
        dice({ 19, 19 })
        local got = cast("player1", TRIAL, { "x", "d" })
        local rushed = 0
        local seen = drive(function(pd)
            if window_of(pd) == "attack_declared" and attacker_of(pd) == "d" then
                rushed = rushed + 1
                return { card_name = RUSH, targets = { "ab", { 0, 1, 1.6 } } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, rushed, s)
        assert.are.equal(12 - 4, State.units.d.health, s)
        assert.are.equal(12, State.units.x.health, "the ally is untouched: " .. s)
        assert.are.equal(12 - 4, State.units.ab.health, s)
        assert.are.equal(1, #got, s)
    end)

    it("TS4. Blue's Brewing Fate -3 ACC turns the ally's hit into a graze; Blue's unit dealt more and draws", function()
        board(nil, { BREW })
        dice({ 10, 10 }) -- 10 + 2 = 12 vs DEF 12: a hit; -3: a graze
        local got = cast("player1", TRIAL, { "x", "d" })
        local brewed = 0
        local seen = drive(function(pd)
            if window_of(pd) == "after_attack_roll" and attacker_of(pd) == "x" and pd.player_key == "player2" then
                brewed = brewed + 1
                return { card_name = BREW, targets = { "minus" } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, brewed, s)
        assert.are.equal(12 - 2, State.units.d.health, "a graze: " .. s)
        assert.are.equal(12 - 4, State.units.x.health, "the swing back hit: " .. s)
        assert.are.equal(1, hand_size("player2"), "Blue drew: " .. s)
        assert.are.equal(0, hand_size("player1"), s)
        assert.are.equal(1, #got, s)
    end)

    it("TS4b. Red's Brewing Fate -3 ACC on the swing back: a graze; Red's ally dealt more and Red draws", function()
        board({ BREW })
        dice({ 10, 10 })
        local got = cast("player1", TRIAL, { "x", "d" })
        local brewed = 0
        local seen = drive(function(pd)
            if window_of(pd) == "after_attack_roll" and attacker_of(pd) == "d" and pd.player_key == "player1" then
                brewed = brewed + 1
                return { card_name = BREW, targets = { "minus" } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, brewed, s)
        assert.are.equal(12 - 4, State.units.d.health, s)
        assert.are.equal(12 - 2, State.units.x.health, "the swing back grazed: " .. s)
        assert.are.equal(1, hand_size("player1"), "Red drew: " .. s)
        assert.are.equal(1, #got, s)
    end)

    it("TS5. Red's Disembody on the swing back's hit: a graze; Red's ally dealt more and Red draws", function()
        board({ DISEMBODY })
        dice({ 19, 19 })
        local got = cast("player1", TRIAL, { "x", "d" })
        local used = 0
        local seen = drive(function(pd)
            if window_of(pd) == "hit_scored" and attacker_of(pd) == "d" then
                used = used + 1
                return { card_name = DISEMBODY }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, used, s)
        assert.are.equal(12 - 2, State.units.x.health, "the hit became a graze: " .. s)
        assert.are.equal(12 - 4, State.units.d.health, s)
        assert.are.equal(1, hand_size("player1"), "Red drew: " .. s)
        assert.are.equal(1, #got, s)
    end)

    it("TS6. the defender leaves while the ally's declared window is open: no swings, no draw, once", function()
        board()
        dice({ 19, 19 })
        local n, restore = window_spy(function(w, ctx)
            if w == "attack_declared" and ctx.attacker_id == "x" then
                State.units.d = nil
            end
        end)
        local got = cast("player1", TRIAL, { "x", "d" })
        restore()
        local s = chat()
        assert.are.equal(0, n("after_attack_roll"), "no roll: " .. s)
        assert.are.equal(12, State.units.x.health, s)
        assert.are.equal(0, hand_size("player1") + hand_size("player2"), s)
        assert.are.equal(1, #got, s)
        assert.is_nil(State.pending_decision)
    end)

    it("TS7. the ally leaves in its own after-roll window: no damage, no swing back, nobody draws, once", function()
        board()
        dice({ 19, 19 })
        local n, restore = window_spy(function(w, ctx)
            if w == "after_attack_roll" and ctx.attacker_id == "x" then
                State.units.x = nil
            end
        end)
        local got = cast("player1", TRIAL, { "x", "d" })
        restore()
        local s = chat()
        assert.are.equal(12, State.units.d.health, s)
        assert.are.equal(0, n("attack_declared", "d"), "no swing back: " .. s)
        assert.are.equal(0, hand_size("player1") + hand_size("player2"), s)
        assert.are.equal(1, #got, s)
    end)

    it("TS8. the Rush absorber leaves before the damage: the defender takes it after all, once", function()
        board(nil, { RUSH })
        card_unit("ab", "player2", { 6, 1, 0 }, RAIDER)
        dice({ 19, 19 })
        local _, restore = window_spy(function(w, ctx)
            if w == "hit_scored" and ctx.attacker_id == "x" then
                State.units.ab = nil
            end
        end)
        local got = cast("player1", TRIAL, { "x", "d" })
        local seen = drive(function(pd)
            if window_of(pd) == "attack_declared" and attacker_of(pd) == "x" then
                return { card_name = RUSH, targets = { "ab", { 1.6, 1, 1.6 } } }
            end
            return nil
        end)
        restore()
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.is_nil(State.units.ab, s)
        assert.are.equal(12 - 4, State.units.d.health, s)
        assert.are.equal(1, #got, s)
    end)
end)

-- =========================================================================
-- RT. Rebounding Throw
-- =========================================================================

describe("S258 RT -- Rebounding Throw's attack opens the reaction windows", function()
    ---Red's Raider x (active) carries Scout's Boots; Blue's Raider d stands 4" away (within 6, not nearby).
    local function board(red_hand, blue_hand)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER)
        local ok = EffectRegistry.equip_attachment("x", BOOTS, nil, { reason = "transfer" })
        assert.is_true(ok and true or false, "fixture: equipped")
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.hand = { THROW }
        for _, c in ipairs(red_hand or {}) do
            table.insert(State.players.player1.hand, c)
        end
        State.players.player2.hand = {}
        for _, c in ipairs(blue_hand or {}) do
            table.insert(State.players.player2.hand, c)
        end
        activate("x")
    end

    local function pow_left()
        return Combat.effective_stat("x", "pow_mod", { attack_type = "ranged", defender_id = "d" })
    end

    it("RT1. the throw opens attack_declared, after_attack_roll and hit_scored once; the item comes back", function()
        board()
        dice({ 19 })
        local n, restore = window_spy()
        local got = cast("player1", THROW, { "x", "d", BOOTS })
        restore()
        local s = chat()
        assert.are.equal(1, n("attack_declared", "x"), s)
        assert.are.equal(1, n("after_attack_roll", "x"), s)
        assert.are.equal(1, n("hit_scored", "x"), s)
        assert.are.equal(12 - 6, State.units.d.health, "a hit, 4 + 2: " .. s)
        assert.are.equal(1, count(State.players.player1.hand, BOOTS), s)
        assert.are.equal(1, #got, s)
        assert.are.equal(0, pow_left())
    end)

    it("RT2. Blue's Rush of Salvation: the absorber takes the throw; the item comes back once", function()
        board(nil, { RUSH })
        card_unit("ab", "player2", { 9, 1, 0 }, RAIDER)
        dice({ 19 })
        local got = cast("player1", THROW, { "x", "d", BOOTS })
        assert.are.equal(0, #got, "the cast waits on the declared window")
        local rushed = 0
        local seen = drive(function(pd)
            if window_of(pd) == "attack_declared" then
                rushed = rushed + 1
                return { card_name = RUSH, targets = { "ab", { 5.6, 1, 0 } } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, rushed, s)
        assert.are.equal(12, State.units.d.health, s)
        assert.are.equal(12 - 6, State.units.ab.health, s)
        assert.are.equal(1, count(State.players.player1.hand, BOOTS), s)
        assert.are.equal(1, #got, s)
        assert.are.equal(0, pow_left())
    end)

    it(
        "RT3. Blue's Shifting Winds redirects the throw out of its 6 inches; it lands there, the item returns",
        function()
            board(nil, { WINDS })
            -- t2 is 5" behind d: within 6" of d, 9" from the thrower (the range is not re-checked, FAQ p23)
            card_unit("t2", "player2", { 9, 1, 0 }, RAIDER)
            dice({ 19 })
            local got = cast("player1", THROW, { "x", "d", BOOTS })
            local winds = 0
            local seen = drive(function(pd)
                if window_of(pd) == "attack_declared" then
                    winds = winds + 1
                    return { card_name = WINDS, targets = { "t2" } }
                end
                return nil
            end)
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            assert.are.equal(1, winds, s)
            assert.are.equal(12, State.units.d.health, s)
            assert.are.equal(12 - 6, State.units.t2.health, "the redirected throw keeps its +2 POW: " .. s)
            assert.are.equal(1, count(State.players.player1.hand, BOOTS), s)
            assert.are.equal(1, #got, s)
            assert.are.equal(0, pow_left())
        end
    )

    it("RT4. Red's own Fortune's Favor after its roll: the extra die turns a miss into a hit", function()
        board({ FAVOR })
        dice({ 3 }) -- 3 + 2 = 5: a miss; the extra 15: a hit
        local got = cast("player1", THROW, { "x", "d", BOOTS })
        local favored = 0
        local seen = drive(function(pd)
            if window_of(pd) == "after_attack_roll" and pd.player_key == "player1" then
                favored = favored + 1
                return { card_name = FAVOR, targets = { 15, "new" } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, favored, s)
        assert.are.equal(12 - 6, State.units.d.health, s)
        assert.are.equal(1, #got, s)
    end)

    it("RT5. Blue's Disembody on the throw's hit: a graze that keeps the +2 POW", function()
        board(nil, { DISEMBODY })
        dice({ 19 })
        local got = cast("player1", THROW, { "x", "d", BOOTS })
        local used = 0
        local seen = drive(function(pd)
            if window_of(pd) == "hit_scored" then
                used = used + 1
                return { card_name = DISEMBODY }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, used, s)
        assert.are.equal(12 - 4, State.units.d.health, "graze 2 + 2: " .. s)
        assert.are.equal(1, count(State.players.player1.hand, BOOTS), s)
        assert.are.equal(1, #got, s)
        assert.are.equal(0, pow_left())
    end)

    it("RT6. the target leaves in the declared window: no throw; the item still comes back, once", function()
        board()
        dice({ 19 })
        local n, restore = window_spy(function(w, ctx)
            if w == "attack_declared" and ctx.attacker_id == "x" then
                State.units.d = nil
            end
        end)
        local got = cast("player1", THROW, { "x", "d", BOOTS })
        restore()
        local s = chat()
        assert.are.equal(0, n("after_attack_roll"), s)
        assert.are.equal(1, count(State.players.player1.hand, BOOTS), s)
        assert.are.equal(1, #got, s)
        assert.are.equal(0, pow_left())
    end)

    it("RT7. the redirect target leaves in the after-roll window: no damage, the item returns, once", function()
        board(nil, { WINDS })
        card_unit("t2", "player2", { 9, 1, 0 }, RAIDER)
        dice({ 19 })
        local _, restore = window_spy(function(w, ctx)
            if w == "after_attack_roll" and ctx.target_id == "t2" then
                State.units.t2 = nil
            end
        end)
        local got = cast("player1", THROW, { "x", "d", BOOTS })
        local seen = drive(function(pd)
            if window_of(pd) == "attack_declared" then
                return { card_name = WINDS, targets = { "t2" } }
            end
            return nil
        end)
        restore()
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(12, State.units.d.health, s)
        assert.are.equal(1, count(State.players.player1.hand, BOOTS), s)
        assert.are.equal(1, #got, s)
        assert.are.equal(0, pow_left())
    end)
end)
