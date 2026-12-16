-- S258: the owner's ruling of 2026-12-16 ("any attack is an attack regardless if its granted") applied to the
-- AP-skill attacks (lua/effects/skills.lua). Every skill whose text says "performs a (melee / ranged) attack" opens
-- the defender's three attack windows, in a normal attack's order:
--
--   attack_declared   Rush of Salvation ("As an opponent declares an attack against an ally, another ally may
--                     perform a move ... it absorbs the damage that would be dealt to the defender") and Shifting
--                     Winds ("As an opponent declares the target of a ranged attack, redirect that attack to a
--                     different unit within 6 inches of the original target") -- before a ranged attack's free hits;
--   after_attack_roll Brewing Fate (+/-3 ACC) and Fortune's Favor (an extra die);
--   hit_scored        Disembody ("As a hit is scored against an ally, treat that hit as a graze").
--
-- Multi-attack skills: Onslaught ("up to three separate melee attacks") and Sweep ("two separate melee attacks")
-- open the windows once per attack; Bombardment is one attack (its splash is not an attack).
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12
local RUSH = "Rush of Salvation"
local WINDS = "Shifting Winds"
local BREW = "Brewing Fate"
local FAVOR = "Fortune's Favor"
local DISEMBODY = "Disembody"
local HEAL = "Healing Light"
local FILLER = "Valorous Command"
local BIG = 40 -- every defender / absorber health: no fixture unit dies by accident

local said
local real_print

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
    State.remote_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].deck = { FILLER, FILLER, FILLER }
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].echo = 20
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
end)

after_each(function()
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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function ap()
    return State.current_activation and State.current_activation.ap
end

---Spy on every window SpellsSwift is asked to open (the call goes through).
local function window_spy()
    local calls = {}
    local real = SpellsSwift.check_timing_window
    SpellsSwift.check_timing_window = function(w, ctx, ...)
        calls[#calls + 1] = { window = w, attacker_id = ctx and ctx.attacker_id }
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
    return n, restore
end

---Answer every prompt with `answer(pd)` (nil = pass / decline) until nothing is pending.
local function drive(answer, limit)
    local seen = {}
    for _ = 1, limit or 40 do
        local pd = State.pending_decision
        if not pd then
            break
        end
        seen[#seen + 1] = pd.type .. "@" .. tostring(pd.player_key)
        State.resolve_decision(answer(pd))
    end
    return seen
end

local function is_window(pd, w, attacker_id)
    if not (pd.type == "swift_reaction" and pd.context and pd.context.window_type == w) then
        return false
    end
    -- the attack the window belongs to (Feign Opening's retaliation rolls first)
    local tc = pd.context.trigger_context
    return attacker_id == nil or (type(tc) == "table" and tc.attacker_id == attacker_id)
end

local function has_handler(event, source_id)
    for _, h in ipairs(Events._handlers[event] or {}) do
        if h.source_id == source_id then
            return true
        end
    end
    return false
end

-- =========================================================================
-- The skills. Each builds its board (attacker "x" of player1, active; defender "d" of player2) and returns how to use
-- it. `attacker` is the unit the windows name (the Spirit for Spirit Master); `first(r)` digs the first attack's
-- result out of the skill's callback result; `extra(r, absorber)` is the damage the skill adds on top of the
-- result's damage (the riders that follow the damage).
-- =========================================================================

local function plain(r)
    return r
end

local function first_of_many(r)
    return r and r.attacks and r.attacks[1] and r.attacks[1].result
end

local function zero()
    return 0
end

local MELEE_D = { 1.6, 1, 0 }
local RANGED_D = { 0, 1, 6 }

local SKILLS = {
    {
        name = "Wild Strike",
        card = "Bloodfrenzy Berserker",
        kind = "melee",
        d = MELEE_D,
        targets = { "d" },
        -- "On a hit, this attack deals 2 extra damage."
        extra = function(r)
            return (r.result_type == "hit" or r.result_type == "crit_hit") and 2 or 0
        end,
    },
    {
        name = "Smite",
        card = "Sigrith Andravos",
        kind = "melee",
        d = MELEE_D,
        targets = { "d" },
        -- "deals 5 extra damage"
        extra = function()
            return 5
        end,
    },
    {
        name = "Onslaught",
        card = "Astaris Battlemaster",
        kind = "melee",
        d = MELEE_D,
        targets = { "d" },
        first = first_of_many,
        extra = zero,
    },
    {
        name = "Sweep",
        card = "Epher, the Setting Sun",
        kind = "melee",
        d = MELEE_D,
        targets = { "d", "d2" },
        attacks = 2,
        board = function()
            card_unit("d2", "player2", { -1.6, 1, 0 }, RAIDER, BIG)
        end,
        first = first_of_many,
        extra = zero,
    },
    {
        name = "Overwhelm",
        card = "Reckless Researcher", -- RNG 4
        kind = "ranged",
        d = { 0, 1, 3.5 },
        targets = { "d" },
        extra = zero,
    },
    {
        name = "Bombardment",
        card = "Sek'Takar, Scarred Arsonist", -- RNG 8
        kind = "ranged",
        d = RANGED_D,
        targets = { "d" },
        -- "On a hit, it deals 3 damage to each other unit within 3 inches of the defender": an absorber standing
        -- nearby the defender is such a unit.
        extra = function(r, absorber)
            if absorber and (r.result_type == "hit" or r.result_type == "crit_hit") then
                return 3
            end
            return 0
        end,
    },
    {
        name = "Spirit Master",
        card = "Griza, Lingering Wound",
        kind = "melee",
        attacker = "p",
        d = { 4.6, 1, 0 },
        targets = { "p", "d" },
        board = function()
            card_unit("p", "player1", { 3, 1, 0 }, "Thrice Murdered")
        end,
        extra = zero,
    },
    {
        name = "Focused Blast",
        card = "Athan, Prime Decimator",
        kind = "ranged",
        d = RANGED_D,
        targets = { "d" },
        extra = function()
            return 5
        end,
    },
    {
        name = "Fervor",
        card = "Knight of the Takras",
        kind = "melee",
        d = MELEE_D,
        targets = { "d", 1 },
        extra = function()
            return 1
        end,
    },
    {
        name = "Discharge Spell",
        card = "Ka'Raa, Eyes of Avakra", -- RNG 8: a ranged attack from 6"
        kind = "ranged",
        d = RANGED_D,
        targets = { "d", HEAL },
        board = function()
            State.players.player1.hand = { HEAL }
        end,
        extra = function()
            return 2
        end,
    },
    {
        name = "Feign Opening",
        card = "Champion of Drav",
        kind = "melee",
        d = MELEE_D,
        targets = { "d" },
        -- the extra damage is what the retaliation dealt; read off the attacker
        extra = function()
            local x = State.units.x
            return x and ((x.max_health or 0) - (x.health or 0)) or 0
        end,
    },
    {
        name = "Demand Spell",
        card = "Helena, Bane of the Striga",
        kind = "melee",
        d = MELEE_D,
        targets = { "d" },
        -- the defender's owner holds no spell to discard here, so the decline: 2 extra
        extra = function()
            return 2
        end,
    },
}

---Build `sk`'s board with `hand` in Blue's (the defender's) hand. Returns the user id (Griza for Spirit Master).
local function board(sk, hand)
    card_unit("x", "player1", { 0, 1, 0 }, sk.card)
    card_unit("d", "player2", sk.d, RAIDER, BIG)
    if sk.board then
        sk.board()
    end
    State.players.player2.hand = {}
    for _, c in ipairs(hand or {}) do
        table.insert(State.players.player2.hand, c)
    end
    activate("x")
    return "x"
end

---Use the skill; returns the list of callback results.
local function use(sk)
    local got = {}
    APSkills.use_skill("x", sk.name, sk.targets, function(r)
        got[#got + 1] = r
    end)
    return got
end

local function att(sk)
    return sk.attacker or "x"
end

local function first(sk, r)
    return (sk.first or plain)(r)
end

-- Rush of Salvation: the absorber starts out of the way and runs to a point nearby the defender.
local function rush_point(sk)
    return { sk.d[1], 1, sk.d[3] + 1.6 }
end

for _, sk in ipairs(SKILLS) do
    describe("S258 " .. sk.name .. " -- the attack windows", function()
        it(sk.name .. " W1. opens attack_declared once, the roll and the hit windows", function()
            board(sk)
            die(19)
            local n, restore = window_spy()
            local got = use(sk)
            drive(function()
                return nil
            end)
            restore()
            local s = chat()
            assert.are.equal(1, #got, s)
            assert.is_true(got[1].valid ~= false, tostring(got[1].reason) .. "\n" .. s)
            -- one per attack: Sweep makes two
            assert.are.equal(sk.attacks or 1, n("attack_declared", att(sk)), s)
            assert.is_true(n("after_attack_roll", att(sk)) >= 1, s)
            assert.are.equal(sk.attacks or 1, n("hit_scored", att(sk)), s)
        end)

        it(sk.name .. " W2. Rush of Salvation: the absorber takes the damage and the riders; once", function()
            board(sk, { RUSH })
            card_unit("ab", "player2", { sk.d[1] + 5, 1, sk.d[3] }, RAIDER, BIG)
            die(19)
            local ap0 = ap()
            local got = use(sk)
            local rushed = 0
            local seen = drive(function(pd)
                if is_window(pd, "attack_declared") and rushed == 0 then
                    rushed = rushed + 1
                    return { card_name = RUSH, targets = { "ab", rush_point(sk) } }
                end
                return nil
            end)
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            assert.are.equal(1, rushed, s)
            assert.are.equal(1, #got, s)
            local r = first(sk, got[1])
            assert.is_table(r, s)
            assert.are.equal(BIG, State.units.d.health, "the defender takes nothing: " .. s)
            local want = r.damage + sk.extra(r, "ab")
            assert.is_true(want > 0, s)
            assert.are.equal(BIG - want, State.units.ab.health, "the absorber takes the whole figure: " .. s)
            assert.is_true(ap() < ap0, "the AP stay spent")
        end)

        it(sk.name .. " W3. Brewing Fate's -3 ACC reaches the skill's roll", function()
            board(sk, { BREW })
            die(15)
            local seen_opts = {}
            local real = Combat.resolve_attack
            Combat.resolve_attack = function(a, t, ty, dv, opts)
                if a == att(sk) and not (type(opts) == "table" and opts.preview) then
                    seen_opts[#seen_opts + 1] = opts or false
                end
                return real(a, t, ty, dv, opts)
            end
            local got = use(sk)
            local brewed = 0
            local seen = drive(function(pd)
                if is_window(pd, "after_attack_roll", att(sk)) and brewed == 0 then
                    brewed = brewed + 1
                    return { card_name = BREW, targets = { "minus" } }
                end
                return nil
            end)
            Combat.resolve_attack = real
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            assert.are.equal(1, brewed, s)
            assert.are.equal(1, #got, s)
            assert.is_table(seen_opts[1], s)
            assert.are.equal(-3, seen_opts[1].acc_bonus, s)
        end)

        it(sk.name .. " W4. Fortune's Favor's extra die is the die the skill resolves with", function()
            board(sk, { FAVOR })
            die(19)
            local got = use(sk)
            local favored = 0
            local seen = drive(function(pd)
                if is_window(pd, "after_attack_roll", att(sk)) and favored == 0 then
                    favored = favored + 1
                    return { card_name = FAVOR, targets = { 1, "new" } }
                end
                return nil
            end)
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            assert.are.equal(1, favored, s)
            local r = first(sk, got[1])
            assert.is_table(r, s)
            assert.are.equal(1, r.die_value, s)
            assert.are.equal("crit_graze", r.result_type, s)
        end)

        it(sk.name .. " W5. Disembody turns the skill's hit into a graze", function()
            board(sk, { DISEMBODY })
            die(19)
            local got = use(sk)
            local played = 0
            local seen = drive(function(pd)
                if is_window(pd, "hit_scored") and played == 0 then
                    played = played + 1
                    return { card_name = DISEMBODY }
                end
                return nil
            end)
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            assert.are.equal(1, played, s)
            local r = first(sk, got[1])
            assert.is_table(r, s)
            assert.are.equal("graze", r.result_type, s)
            assert.is_true(r.converted_to_graze, s)
            assert.are.equal(BIG - r.damage - sk.extra(r), State.units.d.health, s)
        end)

        if sk.kind == "ranged" then
            it(
                sk.name .. " W6. Shifting Winds moves the whole attack to the new target (range not re-checked)",
                function()
                    board(sk, { WINDS })
                    -- t2: within 6" of d, further away from x; d out of a Bombardment splash around t2
                    card_unit("t2", "player2", { sk.d[1], 1, sk.d[3] + 5.5 }, RAIDER, BIG)
                    die(19)
                    local got = use(sk)
                    local wound = 0
                    local seen = drive(function(pd)
                        if is_window(pd, "attack_declared") and wound == 0 then
                            wound = wound + 1
                            return { card_name = WINDS, targets = { "t2" } }
                        end
                        return nil
                    end)
                    local s = table.concat(seen, ", ") .. "\n" .. chat()
                    assert.are.equal(1, wound, s)
                    assert.are.equal(1, #got, s)
                    local r = first(sk, got[1])
                    assert.is_table(r, s)
                    assert.are.equal(BIG, State.units.d.health, "the original target is not attacked: " .. s)
                    assert.is_true(State.units.t2.health < BIG, "the new target is: " .. s)
                end
            )
        end
    end)
end

-- =========================================================================
-- Riders that name "the defender"
-- =========================================================================

describe("S258 riders", function()
    it("R1. Overwhelm under Rush: the DEFENDER is exhausted, the absorber is not", function()
        local sk = SKILLS[5]
        board(sk, { RUSH })
        card_unit("ab", "player2", { 5, 1, 3.5 }, RAIDER, BIG)
        die(19)
        use(sk)
        local rushed = 0
        drive(function(pd)
            if is_window(pd, "attack_declared") then
                rushed = rushed + 1
                return { card_name = RUSH, targets = { "ab", rush_point(sk) } }
            end
            return nil
        end)
        assert.are.equal(1, rushed, chat())
        assert.is_true(State.units.ab.health < BIG, "the absorber took the hit: " .. chat())
        assert.is_true(State.units.d.exhausted == true, chat())
        assert.is_falsy(State.units.ab.exhausted, chat())
    end)

    it("R2. Overwhelm redirected by Shifting Winds exhausts the new defender", function()
        local sk = SKILLS[5]
        board(sk, { WINDS })
        card_unit("t2", "player2", { 0, 1, 7.5 }, RAIDER, BIG)
        die(19)
        use(sk)
        drive(function(pd)
            if is_window(pd, "attack_declared") then
                return { card_name = WINDS, targets = { "t2" } }
            end
            return nil
        end)
        assert.is_true(State.units.t2.exhausted == true, chat())
        assert.is_falsy(State.units.d.exhausted, chat())
    end)

    it("R3. Bombardment redirected: the splash lands around the new defender", function()
        local sk = SKILLS[6]
        board(sk, { WINDS })
        card_unit("t2", "player2", { 0, 1, 11.5 }, RAIDER, BIG)
        card_unit("near_t2", "player2", { 1.6, 1, 12.5 }, RAIDER, BIG)
        die(19)
        local got = use(sk)
        drive(function(pd)
            if is_window(pd, "attack_declared") then
                return { card_name = WINDS, targets = { "t2" } }
            end
            return nil
        end)
        local s = chat()
        assert.are.equal("hit", got[1].result_type, s)
        assert.are.equal(BIG - 3, State.units.near_t2.health, s)
        assert.are.equal(BIG, State.units.d.health, s)
    end)

    it("R4. a ranged skill attack by an engaged unit: declared first, then the engaged enemy's free hit", function()
        local sk = SKILLS[5]
        board(sk)
        card_unit("eng", "player2", { -1.6, 1, 0 }, RAIDER, BIG)
        Engagement.update()
        local order = {}
        local real_w = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(wt, ctx, ...)
            if wt == "attack_declared" then
                order[#order + 1] = "declared:" .. tostring(ctx and ctx.attacker_id)
            end
            return real_w(wt, ctx, ...)
        end
        local real_r = Combat.resolve_retaliation
        Combat.resolve_retaliation = function(rid, tid, cb, kind, opts)
            order[#order + 1] = tostring(kind) .. ":" .. tostring(rid)
            return real_r(rid, tid, cb, kind, opts)
        end
        die(19)
        use(sk)
        drive(function()
            return nil
        end)
        SpellsSwift.check_timing_window = real_w
        Combat.resolve_retaliation = real_r
        local s = table.concat(order, ", ")
        assert.are.equal("declared:x", order[1], s)
        assert.are.equal("free_hit:eng", order[2], s)
    end)
end)

-- =========================================================================
-- Several attacks: one declared window per attack
-- =========================================================================

describe("S258 multi-attack skills", function()
    it("M1. Onslaught's three separate attacks open attack_declared three times", function()
        local sk = SKILLS[3]
        board(sk)
        card_unit("d2", "player2", { -1.6, 1, 0 }, RAIDER, BIG)
        die(19)
        local n, restore = window_spy()
        local got = {}
        APSkills.use_skill("x", "Onslaught", { "d", "d2", "d" }, function(r)
            got[#got + 1] = r
        end)
        drive(function()
            return nil
        end)
        restore()
        assert.are.equal(1, #got, chat())
        assert.are.equal(3, #got[1].attacks, chat())
        assert.are.equal(3, n("attack_declared", "x"))
        assert.are.equal(3, n("hit_scored", "x"))
    end)

    it("M2. Sweep's two attacks open attack_declared twice", function()
        local sk = SKILLS[4]
        board(sk)
        die(19)
        local n, restore = window_spy()
        local got = use(sk)
        drive(function()
            return nil
        end)
        restore()
        assert.are.equal(1, #got, chat())
        assert.are.equal(2, #got[1].attacks, chat())
        assert.are.equal(2, n("attack_declared", "x"))
    end)

    it("M3. Bombardment is one attack: its splash opens no declared window", function()
        local sk = SKILLS[6]
        board(sk)
        card_unit("near", "player2", { 1.6, 1, 7 }, RAIDER, BIG)
        die(19)
        local n, restore = window_spy()
        local got = use(sk)
        drive(function()
            return nil
        end)
        restore()
        assert.are.equal(BIG - 3, State.units.near.health, chat())
        assert.are.equal(1, #got)
        assert.are.equal(1, n("attack_declared"))
    end)
end)

-- =========================================================================
-- Removed while a window is open: every path hands back exactly once
-- =========================================================================

describe("S258 gone cases", function()
    it("G1. Smite: the target leaves during the after-roll window -- cancelled once, AP spent, no ACC leak", function()
        local sk = SKILLS[2]
        board(sk, { BREW })
        die(15)
        local ap0 = ap()
        local got = use(sk)
        drive(function(pd)
            if is_window(pd, "after_attack_roll") then
                State.units.d = nil
            end
            return nil
        end)
        assert.are.equal(1, #got, chat())
        assert.is_true(got[1].valid)
        assert.is_true(got[1].cancelled)
        assert.is_true(ap() < ap0)
        assert.is_false(has_handler("on_compute_stat", "smite_acc:x"))
    end)

    it("G2. Bombardment: the redirect target is gone when the free hits end -- cancelled once, nobody hit", function()
        local sk = SKILLS[6]
        board(sk, { WINDS })
        card_unit("t2", "player2", { 0, 1, 10 }, RAIDER, BIG)
        card_unit("eng", "player2", { -1.6, 1, 0 }, RAIDER, BIG)
        Engagement.update()
        local real_r = Combat.resolve_retaliation
        Combat.resolve_retaliation = function(rid, tid, cb, kind, opts)
            State.units.t2 = nil
            return real_r(rid, tid, cb, kind, opts)
        end
        die(19)
        local got = use(sk)
        drive(function(pd)
            if is_window(pd, "attack_declared") then
                return { card_name = WINDS, targets = { "t2" } }
            end
            return nil
        end)
        Combat.resolve_retaliation = real_r
        assert.are.equal(1, #got, chat())
        assert.is_true(got[1].cancelled, chat())
        assert.are.equal(BIG, State.units.d.health)
    end)

    it("G3. Wild Strike: the absorber is gone before the damage -- the defender takes it, once", function()
        local sk = SKILLS[1]
        board(sk, { RUSH })
        card_unit("ab", "player2", { 6.6, 1, 0 }, RAIDER, BIG)
        die(19)
        local real_roll = Combat.roll_die
        Combat.roll_die = function(...)
            State.units.ab = nil
            return real_roll(...)
        end
        local got = use(sk)
        local rushed = 0
        drive(function(pd)
            if is_window(pd, "attack_declared") then
                rushed = rushed + 1
                return { card_name = RUSH, targets = { "ab", rush_point(sk) } }
            end
            return nil
        end)
        Combat.roll_die = real_roll
        assert.are.equal(1, rushed, chat())
        assert.are.equal(1, #got, chat())
        local r = got[1]
        assert.is_true(r.valid, chat())
        assert.are.equal(BIG - r.damage - sk.extra(r), State.units.d.health, chat())
        assert.is_false(has_handler("on_compute_stat", "wild_strike_acc:x"))
    end)

    it(
        "G4. Onslaught: the first target leaves during the after-roll window -- the next attack goes on, once",
        function()
            local sk = SKILLS[3]
            board(sk, { BREW })
            card_unit("d2", "player2", { -1.6, 1, 0 }, RAIDER, BIG)
            die(15)
            local got = {}
            APSkills.use_skill("x", "Onslaught", { "d", "d2" }, function(r)
                got[#got + 1] = r
            end)
            local gone = false
            drive(function(pd)
                if is_window(pd, "after_attack_roll") and not gone then
                    gone = true
                    State.units.d = nil
                end
                return nil
            end)
            assert.are.equal(1, #got, chat())
            assert.is_true(got[1].valid)
            assert.are.equal(1, #got[1].attacks, chat())
            assert.is_true(State.units.d2.health < BIG, chat())
        end
    )

    it(
        "G5. Spirit Master: the target leaves during the after-roll window -- cancelled once, the loan closed",
        function()
            local sk = SKILLS[7]
            board(sk, { BREW })
            die(15)
            local got = use(sk)
            drive(function(pd)
                if is_window(pd, "after_attack_roll") then
                    State.units.d = nil
                end
                return nil
            end)
            assert.are.equal(1, #got, chat())
            assert.is_true(got[1].cancelled)
            assert.is_nil(next(EffectRegistry._open_loans))
            assert.is_false(has_handler("on_compute_stat", "spirit_master_acc:x"))
        end
    )

    it("G6. Sweep: the attacker leaves during the declared window -- once, valid, no ACC leak", function()
        local sk = SKILLS[4]
        board(sk, { RUSH })
        card_unit("ab", "player2", { 6.6, 1, 0 }, RAIDER, BIG)
        die(19)
        local got = use(sk)
        drive(function(pd)
            if is_window(pd, "attack_declared") then
                State.units.x = nil
            end
            return nil
        end)
        assert.are.equal(1, #got, chat())
        assert.is_true(got[1].valid ~= false)
        assert.is_false(has_handler("on_compute_stat", "sweep_acc:x"))
        assert.are.equal(BIG, State.units.d.health)
    end)
end)
