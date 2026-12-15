-- S91 (Stage 3 milestone 4, policy stage P5; round 2, owner ruling M4-ctl-7
-- "beginner mistakes, no cap"): the EASY level wired into the bot's
-- decisions. Every Easy decision is Normal's own list, filtered, reordered or
-- with its top two attack entries swapped on Bot.noise -- except the move goal
-- (husks late and near only, rim to rim), the activation order (a poor one)
-- and the echo reserve (0). Also the round-2 review fixes: the charge door's
-- line of effect (every level), swap_top vs `tried`, the reaction canary.
--
-- Every unit is a REAL CARD_DB row (stats through Bridge._map_card_stats):
--   Boneclaw Raider     DEF 12, HP 12, POW 4/2, SPD 6
--   Cabra Mauler        DEF 11, HP 12, POW 3/2, SPD 6 (Wild Strike)
--   Citadel Crossbowman HP 8, RNG 8 (Reload)
--   Warfront Commander  Battle Cry; Liastrum Accumulator  Spell Focus
--
-- The tunables are PINNED here (not read from Bot.EASY), so a wrong value in
-- lua/bot.lua turns an example red instead of moving the fixture with it.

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
require("effects.pack_spells_a")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider"
local MAULER = "Cabra Mauler"
local CROSSBOW = "Citadel Crossbowman"
local COMMANDER = "Warfront Commander"
local ACCUMULATOR = "Liastrum Accumulator"
local BOAR = "Cursehost Boar"
local VALOROUS = "Valorous Command" -- grant_attack: spell tier 1
local UNMAKE = "Unmake" -- 10 damage: spell tier 0
local WARD = "Ward of Valcaris"
local RUNEFOLD = "Runefold Ward" -- counters any spell
local OUTBURST = "Brutal Outburst" -- proactive swift, 2 damage

-- The pinned Easy tunables.
local SWAP_P = 50
local HUSK_REACH_MOVES = 1
local CHASE_REACH = 1
local HUSK_ROUND = 1
local MOVE_FIRST_P = 50
local WARD_P = 50
local RETALIATE_P = 50

local saved = {}
local said = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function menu(uid)
    return {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
end

local function labels(list)
    local out = {}
    for _, a in ipairs(list) do
        table.insert(out, tostring(a.label))
    end
    return out
end

local function joined(list)
    return table.concat(labels(list), "|")
end

local function has_prefix(list, prefix)
    for _, l in ipairs(labels(list)) do
        if l:sub(1, #prefix) == prefix then
            return true
        end
    end
    return false
end

local function husk(id, pos)
    State.husks[id] = { guid = "g_" .. id, position = pos, active = true }
end

local function easy()
    Bot.set_level("player2", "easy")
end

local function normal()
    Bot.set_level("player2", "normal")
end

---The first round in 1..400 whose noise (the parts after the round, `tail`)
---satisfies `pred`. The spec re-derives the KEY: a changed key in bot.lua
---moves the swap to other rounds and the examples go red.
local unpack_ = table.unpack or unpack -- luacheck: ignore

local function round_where(tag, tail, pred)
    for r = 1, 3000 do
        local parts = { tag, r }
        for _, p in ipairs(tail) do
            table.insert(parts, p)
        end
        if pred(Bot.noise(unpack_(parts))) then
            return r
        end
    end
    error("no round found for " .. tag)
end

---The first round whose noise is exactly `v` (a threshold's two sides).
local function round_eq(tag, tail, v)
    return round_where(tag, tail, function(n)
        return n == v
    end)
end

local function swaps(n)
    return n < SWAP_P
end

local function keeps(n)
    return n >= SWAP_P
end

before_each(function()
    _tts_mock.snapshot()
    -- S109: this file pins the S81 / S89 deploy answers (staging list and
    -- placement points): the S109 deploy / buy plans are off here.
    Bot.TUNE_OFF =
        { player1 = { buy_plan = true, deploy_plan = true }, player2 = { buy_plan = true, deploy_plan = true } }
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
    State.round = 2
    State.initiative = "player2"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.players.player1.mastery = 0
    State.players.player2.mastery = 0
    Bot.stop()
    UI_Decision.hide()
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bot.eval_reset()
    Bot._levels = {}
    Bot._tried = nil
    Bot._cast_plan = nil
    Bot._skill_plan = nil
    for k in pairs(Bot._level_hits) do
        Bot._level_hits[k] = nil
    end
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    Bot.TUNE_OFF = {}
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot._running = false
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

---Two enemies in reach of a Raider: a 3-HP kill and a 9-HP one.
local function two_targets(card)
    card_unit("me", "player2", { 0, 1, 0 }, card or RAIDER)
    card_unit("low", "player1", { 1.6, 1, 0 }, RAIDER, 3)
    card_unit("big", "player1", { -1.6, 1, 0 }, RAIDER, 9)
    activate("me")
end

-- =========================================================================
describe("S91 Easy tunables (pinned)", function()
    it("Bot.EASY holds the measured values", function()
        assert.are.equal(SWAP_P, Bot.EASY.SWAP_P)
        assert.are.equal(HUSK_REACH_MOVES, Bot.EASY.HUSK_REACH_MOVES)
        assert.is_nil(Bot.EASY.HUSK_GAP)
        assert.are.equal(CHASE_REACH, Bot.EASY.CHASE_REACH)
        assert.is_true(Bot.EASY.ABANDON_HELD)
        assert.is_nil(Bot.EASY.ABANDON_P)
        assert.are.equal(HUSK_ROUND, Bot.EASY.HUSK_ROUND)
        assert.is_true(Bot.EASY.POOR_ORDER)
        assert.is_nil(Bot.EASY.ORDER_P)
        assert.are.equal(MOVE_FIRST_P, Bot.EASY.MOVE_FIRST_P)
        assert.are.equal(WARD_P, Bot.EASY.WARD_P)
        assert.are.equal(RETALIATE_P, Bot.EASY.RETALIATE_P)
        assert.is_true(Bot.EASY.FORGET_SKILLS)
        assert.is_true(Bot.EASY.BIG_FIRST)
        assert.is_true(Bot.EASY.NO_RESERVE)
        assert.is_nil(Bot.EASY.DEPLOY_MAX, "no deploy cap (owner ruling M4-ctl-7)")
        assert.are.equal(0, Bot.EASY.SPELL_MAX_TIER)
        assert.is_true(Bot.EASY.DROP_SKILLS["Spell Focus"])
        assert.is_true(Bot.EASY.DROP_SKILLS["Battle Cry"])
        assert.is_true(Bot.is_easy("player2") == false)
        easy()
        assert.is_true(Bot.is_easy("player2"))
        assert.is_false(Bot.is_easy("player1"))
        assert.is_false(Bot.is_easy(nil))
    end)
end)

-- =========================================================================
describe("S91 D1 -- the Easy menu swaps its top two attacks on the noise", function()
    it("a swap round: the 9-HP target first (Normal takes the kill)", function()
        two_targets()
        State.round = round_where("menu", { "me", 2 }, swaps)
        assert.are.equal("attack low|attack big|end activation", joined(Bot.action_answers(menu("me"))))
        easy()
        assert.are.equal("attack big|attack low|end activation", joined(Bot.action_answers(menu("me"))))
    end)

    it("the AP is part of the key: a round that swaps at 2 AP and keeps at 1 AP", function()
        two_targets()
        local r = nil
        for i = 1, 400 do
            if Bot.noise("menu", i, "me", 2) < SWAP_P and Bot.noise("menu", i, "me", 1) >= SWAP_P then
                r = i
                break
            end
        end
        assert.is_not_nil(r)
        State.round = r
        easy()
        assert.are.equal("attack big|attack low|end activation", joined(Bot.action_answers(menu("me"))))
        State.current_activation.ap = 1
        assert.are.equal("attack low|attack big|end activation", joined(Bot.action_answers(menu("me"))))
    end)

    it("a keep round: Normal's order", function()
        two_targets()
        State.round = round_where("menu", { "me", 2 }, keeps)
        easy()
        assert.are.equal("attack low|attack big|end activation", joined(Bot.action_answers(menu("me"))))
    end)

    it("determinism: the same inputs give the same answer twice; the round moves the noise", function()
        two_targets()
        easy()
        local seen = {}
        for r = 1, 40 do
            State.round = r
            local a = joined(Bot.action_answers(menu("me")))
            assert.are.equal(a, joined(Bot.action_answers(menu("me"))), "round " .. r)
            seen[a] = true
        end
        assert.is_true(seen["attack low|attack big|end activation"])
        assert.is_true(seen["attack big|attack low|end activation"])
    end)

    it("one attack: nothing to swap -- the attack still leads", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("low", "player1", { 1.6, 1, 0 }, RAIDER, 3)
        activate("me")
        easy()
        for r = 1, 30 do
            State.round = r
            assert.are.equal("attack low|end activation", joined(Bot.action_answers(menu("me"))))
        end
    end)

    it("never ends while it has an attack: over 60 rounds x 2 AP, the first answer attacks", function()
        for _, card in ipairs({ RAIDER, MAULER }) do
            State.init()
            State.current_phase = "action"
            State.initiative = "player2"
            State.active_player = "player2"
            two_targets(card)
            easy()
            for r = 1, 60 do
                State.round = r
                for _, ap in ipairs({ 2, 1 }) do
                    State.current_activation.ap = ap
                    local list = Bot.decision_answers(menu("me"))
                    local first = nil
                    for _, a in ipairs(list) do
                        if not a.tried then
                            first = a
                            break
                        end
                    end
                    local v = first and first.value
                    assert.is_table(v, card .. " r" .. r)
                    assert.is_true(v.action == "attack" or v.action == "skill", joined(list))
                    assert.is_true(has_prefix(list, "attack low") and has_prefix(list, "attack big"), joined(list))
                end
            end
        end
    end)
end)

-- =========================================================================
describe("S91 D2 -- the Easy menu drops what a beginner does not use", function()
    it("spells: a tier-1 grant spell is dropped, a tier-0 damage spell kept", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("low", "player1", { 1.6, 1, 0 }, RAIDER, 3)
        card_unit("big", "player1", { 0, 1, 1.6 }, RAIDER, 9)
        State.players.player2.hand = { VALOROUS, UNMAKE }
        activate("me")
        local n = Bot.action_answers(menu("me"))
        assert.is_true(has_prefix(n, "cast " .. VALOROUS), joined(n))
        assert.is_true(has_prefix(n, "cast " .. UNMAKE), joined(n))
        easy()
        local e = Bot.action_answers(menu("me"))
        assert.is_false(has_prefix(e, "cast " .. VALOROUS), joined(e))
        assert.is_true(has_prefix(e, "cast " .. UNMAKE), joined(e))
    end)

    it("Battle Cry is not used", function()
        card_unit("me", "player2", { 0, 1, 0 }, COMMANDER)
        card_unit("pal", "player2", { 5.6, 1, 1.6 }, RAIDER)
        card_unit("foe", "player1", { 5.6, 1, 0 }, RAIDER, 3)
        activate("me")
        assert.is_true(has_prefix(Bot.action_answers(menu("me")), "skill Battle Cry"))
        easy()
        local e = Bot.action_answers(menu("me"))
        assert.is_false(has_prefix(e, "skill Battle Cry"), joined(e))
        assert.is_true(has_prefix(e, "charge"), "the unit's own charge stays: " .. joined(e))
    end)

    it("Spell Focus is not used", function()
        card_unit("me", "player2", { -10, 1, -10 }, ACCUMULATOR)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        State.players.player2.echo = 1
        activate("me")
        stub(Movement, "validate_move", function()
            return { valid = false, reason = "spec: boxed in" }
        end)
        assert.is_true(has_prefix(Bot.action_answers(menu("me")), "skill Spell Focus"))
        easy()
        local e = Bot.action_answers(menu("me"))
        assert.is_false(has_prefix(e, "skill Spell Focus"), joined(e))
        assert.are.equal("end activation", labels(e)[#e])
    end)

    it("attack skills are forgotten while a plain attack is offered", function()
        two_targets(MAULER)
        State.round = round_where("menu", { "me", 2 }, keeps)
        local n = Bot.action_answers(menu("me"))
        assert.is_true(has_prefix(n, "skill Wild Strike"), joined(n))
        easy()
        local e = Bot.action_answers(menu("me"))
        assert.is_false(has_prefix(e, "skill Wild Strike"), joined(e))
        assert.are.equal("attack low|attack big|end activation", joined(e))
    end)

    it("only ATTACK skills are forgotten: Heal stays beside a plain attack", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Valcarist Priest")
        card_unit("hurt", "player2", { 0, 1, 2.5 }, RAIDER, 4)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 3)
        activate("me")
        local n = Bot.action_answers(menu("me"))
        assert.is_true(has_prefix(n, "attack foe") and has_prefix(n, "skill Heal"), "fixture: " .. joined(n))
        easy()
        local e = Bot.action_answers(menu("me"))
        assert.is_true(has_prefix(e, "skill Heal"), joined(e))
        assert.is_true(has_prefix(e, "attack foe"), joined(e))
    end)

    it("an attack skill with NO plain attack beside it is kept (the unit still attacks)", function()
        two_targets(MAULER)
        local d = menu("me")
        local only_skills = {}
        for _, a in ipairs(Bot.action_answers(d)) do
            if not (type(a.value) == "table" and a.value.action == "attack") then
                table.insert(only_skills, a)
            end
        end
        assert.is_true(has_prefix(only_skills, "skill Wild Strike"), joined(only_skills))
        easy()
        local e = Bot._E.action_answers(d, only_skills)
        assert.is_true(has_prefix(e, "skill Wild Strike"), joined(e))
    end)

    it("a Frenzied unit's compelled list is Normal's", function()
        two_targets()
        stub(Bot, "frenzied", function()
            return true
        end)
        local n = joined(Bot.action_answers(menu("me")))
        easy()
        for r = 1, 20 do
            State.round = r
            assert.are.equal(n, joined(Bot.action_answers(menu("me"))))
        end
    end)
end)

-- =========================================================================
describe("S91 D2 -- wasted AP: the beginner steps first, then shoots once", function()
    ---A Crossbowman 7" from a Raider: it can shoot now and is not engaged.
    local function shooter()
        card_unit("cb", "player2", { 0, 1, 0 }, CROSSBOW)
        card_unit("foe", "player1", { 7, 1, 0 }, RAIDER)
        activate("cb")
        assert.is_true(has_prefix(Bot.action_answers(menu("cb")), "attack foe"), "fixture: it can shoot")
    end

    it("Normal shoots; Easy at noise MOVE_FIRST_P - 1 steps first, the SAME shot still valid after", function()
        shooter()
        assert.are.equal("attack foe", labels(Bot.action_answers(menu("cb")))[1])
        easy()
        State.round = round_eq("move_first", { "cb" }, MOVE_FIRST_P - 1)
        local e = labels(Bot.action_answers(menu("cb")))
        assert.are.equal("move first", e[1])
        assert.are.equal("attack foe", e[2])
        assert.are.equal("end activation", e[#e])
        local m = Bot.action_answers(menu("cb"))[1].value.destination
        -- the step is the FIRST sampler point that keeps the shot: the
        -- straight full run ends inside the Raider's engagement range
        local samples = Bot.sample_moves("cb", Bot.move_goal("cb"))
        local first_ok = nil
        for i, c in ipairs(samples) do
            if Bot._E.keeps_attack("cb", c.destination, "foe", "ranged") then
                first_ok = i
                break
            end
        end
        assert.is_true(first_ok ~= nil and first_ok > 1, "fixture: the straight run would engage")
        assert.are.same(samples[first_ok].destination, m)
        assert.is_true(Movement.validate_move("cb", m).valid)
        -- walk it for real: the shot validates and the shooter is not engaged
        local was_at = State.units.cb.position
        State.units.cb.position = m
        Engagement.update()
        assert.is_true(Combat.validate_attack_geometry("cb", "foe", "ranged").valid)
        assert.is_false(Engagement.is_engaged("cb"))
        State.units.cb.position = was_at
        Engagement.update()
    end)

    it("keeps_attack: the same target by the same attack type, never a shot from inside an engagement", function()
        shooter()
        local E = Bot._E
        assert.is_true(E.keeps_attack("cb", { 0, 1, 0 }, "foe", "ranged"), "from where it stands")
        assert.is_false(E.keeps_attack("cb", { 5.6, 1, 0 }, "foe", "ranged"), "in the Raider's engagement range")
        assert.is_false(E.keeps_attack("cb", { -10, 1, 0 }, "foe", "ranged"), "out of range 8")
        assert.is_false(E.keeps_attack("cb", { 0, 1, 0 }, "foe", "melee"), "the wrong attack type")
        assert.are.same({ 0, 1, 0 }, State.units.cb.position, "the position is restored")
        -- the real unit table is never written, and comes back even on an error
        local unit = State.units.cb
        stub(Combat, "validate_attack_geometry", function()
            assert.are_not.equal(unit, State.units.cb, "an overlay stands in during the query")
            assert.are.same({ 3, 1, 3 }, State.units.cb.position)
            error("spec: boom")
        end)
        assert.is_false(E.keeps_attack("cb", { 3, 1, 3 }, "foe", "ranged"))
        assert.are.equal(unit, State.units.cb)
        assert.are.same({ 0, 1, 0 }, unit.position)
    end)

    it("keeps_attack: the engagement range is pinned on both sides (rim gaps 0.75 and 1.5 to the Raider)", function()
        shooter()
        local E = Bot._E
        -- the Crossbowman and the Raider both on the 0.75" fallback base;
        -- the Raider at x = 7: a centre at 7 - 1.5 - gap leaves `gap` rim to rim
        assert.are.equal(0.75, Movement.base_radius_of(State.units.cb))
        assert.are.equal(0.75, Movement.base_radius_of(State.units.foe))
        assert.is_false(E.keeps_attack("cb", { 7 - 1.5 - 0.75, 1, 0 }, "foe", "ranged"), "0.75 in (0.5, 1]: engaged")
        assert.is_true(E.keeps_attack("cb", { 7 - 1.5 - 1.5, 1, 0 }, "foe", "ranged"), "1.5 in (1, 2]: free")
    end)

    it(
        "keeps_attack overlay: writes land on the real unit; the slot is recorded during the query, cleared after",
        function()
            shooter()
            local E = Bot._E
            local unit = State.units.cb
            local seen = nil
            stub(Combat, "validate_attack_geometry", function()
                seen = Bot._overlay_slot
                State.units.cb.spec_mark = "written" -- through the overlay
                return { valid = true }
            end)
            assert.is_true(E.keeps_attack("cb", { 0, 1, 0 }, "foe", "ranged"))
            assert.is_table(seen, "the slot is recorded during the query")
            assert.are.equal("cb", seen.uid)
            assert.are.equal(unit, seen.unit)
            assert.is_nil(Bot._overlay_slot, "cleared after the restore")
            assert.are.equal(unit, State.units.cb)
            assert.are.equal("written", unit.spec_mark, "__newindex: the write reached the real unit")
            assert.are.same({ 0, 1, 0 }, unit.position)
        end
    )

    it(
        "a leftover overlay slot (an exception that bypassed pcall) is restored by the next query and by Bot.tick",
        function()
            shooter()
            local E = Bot._E
            local unit = State.units.cb
            -- simulate a slot an escaped exception left behind
            State.units.cb = setmetatable({ position = { 9, 1, 9 } }, { __index = unit, __newindex = unit })
            Bot._overlay_slot = { uid = "cb", unit = unit }
            E.keeps_attack("foe", { 7, 1, 0 }, "cb", "melee")
            assert.are.equal(unit, State.units.cb, "the next keeps_attack puts it back first")
            assert.is_nil(Bot._overlay_slot)
            State.units.cb = setmetatable({ position = { 9, 1, 9 } }, { __index = unit, __newindex = unit })
            Bot._overlay_slot = { uid = "cb", unit = unit }
            Bot.tick()
            assert.are.equal(unit, State.units.cb, "Bot.tick puts it back")
            assert.is_nil(Bot._overlay_slot)
            -- with nothing recorded, restore is a no-op
            E.restore_overlay()
            assert.are.equal(unit, State.units.cb)
        end
    )

    it("no step keeps the shot: no move-first (the attack leads)", function()
        shooter()
        easy()
        State.round = round_eq("move_first", { "cb" }, MOVE_FIRST_P - 1)
        stub(Bot, "sample_moves", function()
            return { { destination = { 5.6, 1, 0 }, remaining = 0 } } -- engaged there
        end)
        assert.are.equal("attack foe", labels(Bot.action_answers(menu("cb")))[1])
    end)

    it("a Single Minded activation never steps first (its move would lock the choice)", function()
        shooter()
        easy()
        State.round = round_eq("move_first", { "cb" }, MOVE_FIRST_P - 1)
        State.current_activation.single_minded = true
        assert.is_false(has_prefix(Bot.action_answers(menu("cb")), "move first"))
    end)

    it("the key is (round, unit) -- not the AP: a round where the two readings disagree", function()
        shooter()
        easy()
        local r = nil
        for i = 1, 3000 do
            local k = Bot.noise("move_first", i, "cb")
            local k2 = Bot.noise("move_first", i, "cb", 2)
            if k < MOVE_FIRST_P and k2 >= MOVE_FIRST_P then
                r = i
                break
            end
        end
        State.round = r
        assert.are.equal("move first", labels(Bot.action_answers(menu("cb")))[1])
    end)

    it("never ahead of an attack SKILL (no plain attack listed): only a plain attack is postponed", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 7, 1, 0 }, RAIDER)
        activate("me")
        easy()
        State.round = round_eq("move_first", { "me" }, MOVE_FIRST_P - 1)
        stub(Bot, "sample_moves", function()
            return { { destination = { 0, 1, 1 }, remaining = 6 } }
        end)
        local list = {
            { value = { action = "skill", skill_name = "Wild Strike" }, label = "skill Wild Strike foe" },
            { value = "end", label = "end activation" },
        }
        stub(Bot._E, "keeps_attack", function()
            return true -- so only the "plain attack" gate can refuse
        end)
        local out = Bot._E.move_first("me", 2, list)
        assert.are.equal("skill Wild Strike foe|end activation", joined(out))
    end)

    it("noise MOVE_FIRST_P: Normal's order", function()
        shooter()
        easy()
        State.round = round_eq("move_first", { "cb" }, MOVE_FIRST_P)
        assert.are.equal("attack foe", labels(Bot.action_answers(menu("cb")))[1])
    end)

    it("only at full AP (2): with 1 AP left the shot is never given up", function()
        shooter()
        easy()
        State.round = round_eq("move_first", { "cb" }, MOVE_FIRST_P - 1)
        State.current_activation.ap = 1
        assert.are.equal("attack foe", labels(Bot.action_answers(menu("cb")))[1])
    end)

    it("never while engaged (leaving would provoke the free hits)", function()
        card_unit("cb", "player2", { 0, 1, 0 }, CROSSBOW)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("cb")
        easy()
        State.round = round_eq("move_first", { "cb" }, MOVE_FIRST_P - 1)
        -- the sampler would offer a point (so only the engaged gate refuses)
        stub(Bot, "sample_moves", function()
            return { { destination = { -3, 1, 0 }, remaining = 4 } }
        end)
        assert.is_true(Engagement.is_engaged("cb"), "fixture: engaged")
        stub(Bot._E, "keeps_attack", function()
            return true -- so only the engaged gate can refuse
        end)
        assert.is_false(has_prefix(Bot.action_answers(menu("cb")), "move first"))
    end)

    it("never ahead of a CHARGE (only a unit that could already shoot or strike wastes the AP)", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 9, 1, 0 }, RAIDER)
        activate("me")
        easy()
        State.round = round_eq("move_first", { "me" }, MOVE_FIRST_P - 1)
        local e = labels(Bot.action_answers(menu("me")))
        assert.are.equal("charge foe", e[1], table.concat(e, "|"))
        assert.is_false(has_prefix(Bot.action_answers(menu("me")), "move first"))
    end)

    it("a spell ahead of the attacks keeps its place; the move goes just before the attack", function()
        shooter()
        State.players.player2.hand = { UNMAKE }
        easy()
        State.round = round_eq("move_first", { "cb" }, MOVE_FIRST_P - 1)
        local e = labels(Bot.action_answers(menu("cb")))
        assert.are.equal("cast " .. UNMAKE, e[1])
        assert.are.equal("move first", e[2])
        assert.are.equal("attack foe", e[3])
    end)
end)

-- =========================================================================
describe("S91 D3 -- the Easy activation order: the unit that cannot contribute goes first", function()
    local function order_board()
        card_unit("foe", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("cb", "player2", { 5, 1, 0 }, CROSSBOW) -- shoots now, 5" off
        card_unit("rd", "player2", { 0, 1, 9 }, RAIDER) -- can charge, 9" off
        card_unit("far", "player2", { 0, 1, -25 }, RAIDER) -- can do nothing
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Engagement.update()
        assert.is_true(Movement.can_charge_any("rd"), "fixture: rd can charge")
        assert.is_false(Movement.can_charge_any("far"), "fixture: far cannot")
    end

    it("Normal: shooter, charger, the rest; Easy: the idle unit, the charger, the shooter", function()
        order_board()
        assert.are.same({ "cb", "rd", "far" }, Bot.unit_order("player2"))
        easy()
        -- buckets, not distance: the shooter is the NEAREST yet goes last
        assert.are.same({ "far", "rd", "cb" }, Bot.unit_order("player2"))
        for r = 1, 20 do
            State.round = r
            assert.are.same({ "far", "rd", "cb" }, Bot.unit_order("player2"), "every round")
        end
        Bot._levels.player1 = "easy"
        assert.are.same({ "far", "rd", "cb" }, Bot.unit_order("player2"), "the other seat's level is not read")
        -- the offered list still intersects
        assert.are.same({ "rd", "cb" }, Bot.unit_order("player2", { { unit_id = "cb" }, { unit_id = "rd" } }))
    end)

    it("POOR_ORDER off: distance only", function()
        order_board()
        easy()
        local was = Bot.EASY.POOR_ORDER
        Bot.EASY.POOR_ORDER = false
        local got = Bot.unit_order("player2")
        Bot.EASY.POOR_ORDER = was
        assert.are.same({ "cb", "rd", "far" }, got)
    end)

    it("within a bucket the nearest first, ties by id; a unit with no goal counts as 99 inches", function()
        card_unit("foe", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 0, 1, -20 }, RAIDER)
        card_unit("a", "player2", { 20, 1, 0 }, RAIDER)
        card_unit("c", "player2", { 0, 1, -30 }, RAIDER)
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        easy()
        assert.are.same({ "a", "b", "c" }, Bot.unit_order("player2"), "a and b tie at 20: by id")
        -- no goal for "c": the enemy gone, a husk on the board, and c carries
        -- a relic (no husk is its objective)
        State.units.foe = nil
        husk("h", { 0, 1, -22 })
        State.units.c.attachments = { "Boots of Celerity" }
        assert.is_nil(Bot.move_goal("c"))
        assert.are.same({ "b", "a", "c" }, Bot.unit_order("player2"), "c has no goal: 99, last")
    end)
end)

-- =========================================================================
describe("S91 D4 -- the Easy move goal: husks only within one move of claim range, from HUSK_ROUND", function()
    local HR = 0.4 -- Placement.HUSK_BASE_RADIUS
    ---`me` with a 1.25" base (not the 0.75" default, so a wrong radius SOURCE
    ---shows), an enemy 16" off, a husk whose rim gap to `me` is `gap`.
    ---S129 amendment (engine S128): the enemy was 15" off (rim 13: outside the
    ---old 2 x SPD = 12 chase reach); the charge reach is now 2 x SPD + melee
    ---reach = 13 (July 2026 rulebook p22 CHARGE step 2: "... and is able to
    ---get in melee reach with 2x [SPD]."), so it stands 16" off (rim 14) to
    ---stay out of it as the board intends.
    local function husk_board(gap)
        State.units = {}
        State.husks = {}
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        State.units.me.base_radius = 1.25
        card_unit("foe", "player1", { 16, 1, 0 }, RAIDER)
        husk("h", { 0, 1, 1.25 + HR + gap })
        State.round = HUSK_ROUND
    end

    it("fixture: the engine's own husk radius", function()
        assert.are.equal(HR, Placement.HUSK_BASE_RADIUS)
    end)

    ---The reach threshold for a rim gap: claim range + REACH_MOVES x SPD.
    local function reach_at(spd)
        return Config.HUSK_CLAIM_RANGE + HUSK_REACH_MOVES * spd
    end

    it("fixture: the Raider's SPD is 6 and the claim range 1", function()
        husk_board(1)
        assert.are.equal(6, Combat.effective_stat("me", "spd"))
        assert.are.equal(1, Config.HUSK_CLAIM_RANGE)
    end)

    it("a husk one move from claim range is the goal; a hair farther is not (Normal: both)", function()
        husk_board(reach_at(6) - 0.05)
        assert.are.equal("husk", Bot.move_goal("me").kind)
        easy()
        assert.are.equal("husk", Bot.move_goal("me").kind)
        husk_board(reach_at(6) + 0.05)
        assert.are.equal("enemy", Bot.move_goal("me").kind)
        normal()
        assert.are.equal("husk", Bot.move_goal("me").kind)
    end)

    it("the gap is rim to rim, minus the claim range, against ONE move (both sides, 0.01 inch)", function()
        easy()
        husk_board(reach_at(6) - 0.01)
        assert.are.equal("husk", Bot.move_goal("me").kind)
        husk_board(reach_at(6) + 0.01)
        assert.are.equal("enemy", Bot.move_goal("me").kind)
        husk_board(Config.HUSK_CLAIM_RANGE + 0.3)
        assert.are.equal("husk", Bot.move_goal("me").kind, "a husk just outside claim range too")
    end)

    it("the move is the unit's EFFECTIVE SPD (a slowed unit's reach shrinks)", function()
        easy()
        husk_board(reach_at(3) - 0.05)
        local real = Combat.effective_stat
        stub(Combat, "effective_stat", function(uid, stat, ...)
            if stat == "spd" then
                return 3
            end
            return real(uid, stat, ...)
        end)
        assert.are.equal("husk", Bot.move_goal("me").kind)
        husk_board(reach_at(3) + 0.05)
        assert.are.equal("enemy", Bot.move_goal("me").kind)
    end)

    it("a stationary unit (SPD 0) reaches nothing beyond claim range (and abandons what it holds)", function()
        easy()
        local real = Combat.effective_stat
        stub(Combat, "effective_stat", function(uid, stat, ...)
            if stat == "spd" then
                return 0
            end
            return real(uid, stat, ...)
        end)
        husk_board(reach_at(0) + 0.05)
        assert.are.equal("enemy", Bot.move_goal("me").kind)
        husk_board(reach_at(0) - 0.05)
        assert.are.equal("enemy", Bot.move_goal("me").kind, "held: abandoned while an enemy is on the board")
    end)

    it("ABANDON_HELD: a unit in claim range of a husk walks off it for the enemy (Normal holds it)", function()
        husk_board(Config.HUSK_CLAIM_RANGE - 0.05)
        assert.are.equal("husk", Bot.move_goal("me").kind)
        easy()
        assert.are.equal("enemy", Bot.move_goal("me").kind)
        -- the boundary: just outside claim range it is a goal again
        husk_board(Config.HUSK_CLAIM_RANGE + 0.05)
        assert.are.equal("husk", Bot.move_goal("me").kind)
        -- with no enemy on the board the held husk stays the goal
        husk_board(Config.HUSK_CLAIM_RANGE - 0.05)
        State.units.foe = nil
        assert.are.equal("husk", Bot.move_goal("me").kind)
    end)

    it("CHASE_REACH: no husk while the nearest enemy is within one charge reach (rim to rim)", function()
        -- me: base 1.25, SPD 6 -> charge reach 13 (S129: 2 x SPD + melee
        -- reach, RB p22 CHARGE step 2; was 12); the foe's base 0.75
        local function chase_board(rim)
            husk_board(2)
            State.units.foe.base_radius = 0.75
            State.units.foe.position = { 1.25 + 0.75 + rim, 1, 0 }
        end
        local charge = Config.CHARGE_SPEED_MULTIPLIER * 6 + Config.MELEE_RANGE
        chase_board(CHASE_REACH * charge - 0.05)
        assert.are.equal("husk", Bot.move_goal("me").kind, "Normal: the nearer husk")
        easy()
        assert.are.equal("enemy", Bot.move_goal("me").kind)
        chase_board(CHASE_REACH * charge + 0.05)
        assert.are.equal("husk", Bot.move_goal("me").kind)
        -- the reach is the unit's effective SPD
        local real = Combat.effective_stat
        stub(Combat, "effective_stat", function(uid, stat, ...)
            if stat == "spd" then
                return 3
            end
            return real(uid, stat, ...)
        end)
        chase_board(CHASE_REACH * (Config.CHARGE_SPEED_MULTIPLIER * 3 + Config.MELEE_RANGE) + 0.05)
        assert.are.equal("husk", Bot.move_goal("me").kind)
        chase_board(CHASE_REACH * (Config.CHARGE_SPEED_MULTIPLIER * 3 + Config.MELEE_RANGE) - 0.05)
        assert.are.equal("enemy", Bot.move_goal("me").kind)
    end)

    it("husks only from HUSK_ROUND on (objectives chased late)", function()
        husk_board(1.5)
        easy()
        State.round = HUSK_ROUND
        assert.are.equal("husk", Bot.move_goal("me").kind)
        State.round = HUSK_ROUND + 3
        assert.are.equal("husk", Bot.move_goal("me").kind)
        if HUSK_ROUND > 1 then
            State.round = HUSK_ROUND - 1
            assert.are.equal("enemy", Bot.move_goal("me").kind)
        end
    end)

    it("with no enemy on the board Easy walks to a husk at any range and any round", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        husk("far", { 0, 1, 25 })
        husk("h", { 0, 1, 20 })
        State.round = 1
        easy()
        local g = Bot.move_goal("me")
        assert.are.equal("husk", g.kind)
        assert.are.equal("h", g.id, "the nearest")
        assert.are.equal(HR, g.radius)
        assert.is_true(#Bot.sample_moves("me", g) > 0, "and it moves toward it")
    end)

    it("...but a relic carrier with no enemy left has no goal -- as at Normal (not 'never idle')", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        husk("h", { 0, 1, 20 })
        State.units.me.attachments = { "Boots of Celerity" }
        assert.is_nil(Bot.move_goal("me"))
        easy()
        assert.is_nil(Bot.move_goal("me"))
    end)

    it("the enemy goal carries the enemy's own base radius", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 10, 1, 0 }, RAIDER)
        State.units.foe.base_radius = 1.6
        easy()
        local g = Bot.move_goal("me")
        assert.are.equal("foe", g.id)
        assert.are.equal(1.6, g.radius)
    end)

    it("an enemy nearer than the husk wins at both levels", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.5, 1, 0 }, RAIDER)
        husk("h", { 0, 1, 1.9 })
        easy()
        assert.are.equal("enemy", Bot.move_goal("me").kind)
    end)

    it("a unit that cannot carry a relic never goes for a husk", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 10, 1, 0 }, RAIDER)
        husk("h", { 0, 1, 1 })
        State.units.me.attachments = { "Boots of Celerity" } -- a real relic card
        assert.are.equal("relic", CARD_DB["Boots of Celerity"].card_type)
        easy()
        assert.are.equal("enemy", Bot.move_goal("me").kind)
    end)
end)

-- =========================================================================
describe("S91 D7 -- Easy stages the costliest unit first (after the seeker)", function()
    local KNIGHT = "Knight of Astaris"
    local function sel()
        return Bot.decision_answers({
            type = "deploy_select",
            player_key = "player2",
            context = {
                deployable = {
                    { card_name = BOAR, echo_cost = 2 },
                    { card_name = RAIDER, echo_cost = 6 },
                    { card_name = KNIGHT, echo_cost = 5 },
                    { card_name = MAULER, echo_cost = 4 },
                },
            },
        })
    end

    it("Normal: seeker, then cheapest; Easy: seeker, then costliest; Done stays last", function()
        State.round = 1
        State.players.player2.seeker_card = KNIGHT
        local n = "stage Knight of Astaris|stage Cursehost Boar|stage Cabra Mauler|stage Boneclaw Raider|done staging"
        assert.are.equal(n .. "|generic", joined(sel()))
        easy()
        local e = "stage Knight of Astaris|stage Boneclaw Raider|stage Cabra Mauler|stage Cursehost Boar|done staging"
        assert.are.equal(e .. "|generic", joined(sel()))
    end)

    it("no cap: with units already staged every affordable unit is still offered", function()
        State.round = 3
        State.players.player2.seeker_card = KNIGHT
        State.deploy_state = { staged = { player2 = { { card_name = RAIDER }, { card_name = BOAR } } } }
        easy()
        assert.are.equal(
            "stage Knight of Astaris|stage Boneclaw Raider|stage Cabra Mauler|stage Cursehost Boar|done staging"
                .. "|generic",
            joined(sel())
        )
    end)

    it("equal costs keep Normal's order (by name)", function()
        State.players.player2.seeker_card = "Thundersteps"
        local d = {
            type = "deploy_select",
            player_key = "player2",
            context = {
                deployable = {
                    { card_name = MAULER, echo_cost = 4 },
                    { card_name = BOAR, echo_cost = 2 },
                    { card_name = RAIDER, echo_cost = 4 },
                },
            },
        }
        easy()
        assert.are.equal(
            "stage Boneclaw Raider|stage Cabra Mauler|stage Cursehost Boar|done staging|generic",
            joined(Bot.decision_answers(d))
        )
    end)

    it("no seeker in the list: costliest first from the top", function()
        State.players.player2.seeker_card = "Thundersteps"
        easy()
        assert.are.equal(
            "stage Boneclaw Raider|stage Knight of Astaris|stage Cabra Mauler|stage Cursehost Boar|done staging"
                .. "|generic",
            joined(sel())
        )
    end)
end)

-- =========================================================================
describe("S91 D6 -- Easy keeps no echo back", function()
    it("a 6-echo unit in hand: Normal holds 6 and cannot cast Unmake (5) from 6; Easy casts it", function()
        two_targets()
        State.players.player2.hand = { UNMAKE, RAIDER }
        State.players.player2.echo = 6
        assert.are.equal(6, Bot.echo_reserve("player2"))
        assert.is_false(has_prefix(Bot.action_answers(menu("me")), "cast " .. UNMAKE))
        easy()
        assert.are.equal(0, Bot.echo_reserve("player2"))
        assert.is_true(has_prefix(Bot.action_answers(menu("me")), "cast " .. UNMAKE))
    end)
end)

-- =========================================================================
describe("S91 D9 / D10 -- Easy target prompts swap their top two", function()
    it("skill targets (Wild Strike): swapped on a swap round, Normal's on a keep round", function()
        two_targets(MAULER)
        local d = {
            type = "action_select_skill_target",
            player_key = "player2",
            context = {
                unit_id = "me",
                skill_name = "Wild Strike",
                valid_targets = { "low", "big" },
                mandatory = true,
            },
        }
        State.round = round_where("skill_target", { "me", "Wild Strike", 2 }, swaps)
        assert.are.equal("target low", labels(Bot.decision_answers(d))[1])
        easy()
        assert.are.equal("target big", labels(Bot.decision_answers(d))[1])
        State.round = round_where("skill_target", { "me", "Wild Strike", 2 }, keeps)
        assert.are.equal("target low", labels(Bot.decision_answers(d))[1])
    end)

    it("skill targets: the activation's AP is part of the key (an example at 1 AP)", function()
        two_targets(MAULER)
        local d = {
            type = "action_select_skill_target",
            player_key = "player2",
            context = {
                unit_id = "me",
                skill_name = "Wild Strike",
                valid_targets = { "low", "big" },
                mandatory = true,
            },
        }
        local r = nil
        for i = 1, 3000 do
            if
                Bot.noise("skill_target", i, "me", "Wild Strike", 1) < SWAP_P
                and Bot.noise("skill_target", i, "me", "Wild Strike", 2) >= SWAP_P
            then
                r = i
                break
            end
        end
        State.round = r
        State.current_activation.ap = 1
        easy()
        assert.are.equal("target big", labels(Bot.decision_answers(d))[1])
    end)

    it("Cleave", function()
        two_targets()
        local d =
            { type = "cleave_attack", player_key = "player2", context = { unit_id = "me", targets = { "low", "big" } } }
        State.round = round_where("cleave", { "me", "me", 2 }, swaps)
        assert.are.equal("cleave low", labels(Bot.decision_answers(d))[1])
        easy()
        assert.are.equal("cleave big", labels(Bot.decision_answers(d))[1])
        State.round = round_where("cleave", { "me", "me", 2 }, keeps)
        assert.are.equal("cleave low", labels(Bot.decision_answers(d))[1])
    end)

    it("a granted attack", function()
        two_targets()
        local d = {
            type = "action_granted_attack_target",
            player_key = "player2",
            context = {
                unit_id = "me",
                targets = { { unit_id = "low", attack_type = "melee" }, { unit_id = "big", attack_type = "melee" } },
            },
        }
        State.round = round_where("granted_attack", { "me", "me", 2 }, swaps)
        assert.are.equal("granted attack low", labels(Bot.decision_answers(d))[1])
        easy()
        assert.are.equal("granted attack big", labels(Bot.decision_answers(d))[1])
        State.round = round_where("granted_attack", { "me", "me", 2 }, keeps)
        assert.are.equal("granted attack low", labels(Bot.decision_answers(d))[1])
    end)

    it("a granted AP action", function()
        two_targets()
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = {
                unit_id = "me",
                ap_budget = 1,
                targets = { { unit_id = "low", attack_type = "melee" }, { unit_id = "big", attack_type = "melee" } },
            },
        }
        State.round = round_where("granted_ap", { "me", 1 }, swaps)
        assert.are.equal("granted attack low", labels(Bot.decision_answers(d))[1])
        easy()
        assert.are.equal("granted attack big", labels(Bot.decision_answers(d))[1])
        State.round = round_where("granted_ap", { "me", 1 }, keeps)
        assert.are.equal("granted attack low", labels(Bot.decision_answers(d))[1])
    end)
end)

-- =========================================================================
describe("S91 D11 / D12 -- Easy reactions", function()
    local function verdict(window, tctx, avail)
        stub(Spells, "can_play_spell", function()
            return { valid = true }
        end)
        local a = Bot.reaction_answers({
            type = "swift_reaction",
            player_key = "player2",
            context = { window_type = window, trigger_context = tctx, available_swifts = avail },
        })[1]
        return a and a.value.card_name or "<nil>"
    end

    before_each(function()
        card_unit("actor", "player1", { 20, 1, 20 }, RAIDER)
        card_unit("mine", "player2", { -20, 1, -20 }, RAIDER, 4)
    end)

    it("no counters: Normal counters a 5-echo Unmake, Easy lets it resolve", function()
        State.players.player2.hand = { RUNEFOLD }
        local tctx = { player_key = "player1", card_name = UNMAKE, card_type = "channel" }
        assert.are.equal(RUNEFOLD, verdict("spell_play", tctx, { RUNEFOLD }))
        easy()
        assert.are.equal("<nil>", verdict("spell_play", tctx, { RUNEFOLD }))
    end)

    it("the lethal ward on a seeded coin; the coin is stable for the same hit", function()
        State.players.player2.hand = { WARD }
        local tctx = { target_id = "mine", amount = 6, source = "attack", source_unit_id = "actor" }
        local function coin(r)
            return Bot.noise("ward", r, "mine", 6, "actor")
        end
        local cast = round_where("ward", { "mine", 6, "actor" }, function(n)
            return n < WARD_P
        end)
        local skip = round_where("ward", { "mine", 6, "actor" }, function(n)
            return n >= WARD_P
        end)
        assert.is_true(coin(cast) < WARD_P and coin(skip) >= WARD_P)
        State.round = skip
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", tctx, { WARD }))
        easy()
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", tctx, { WARD }))
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", tctx, { WARD }), "the re-ask agrees")
        State.round = cast
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", tctx, { WARD }))
        -- the amount is part of the key: a round where 6 wards and 7 does not
        local r = nil
        for i = 1, 400 do
            if
                Bot.noise("ward", i, "mine", 6, "actor") < WARD_P
                and Bot.noise("ward", i, "mine", 7, "actor") >= WARD_P
            then
                r = i
                break
            end
        end
        State.round = r
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", tctx, { WARD }))
        tctx.amount = 7
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", tctx, { WARD }))
        -- a non-lethal hit: Normal's decline, no coin
        tctx.amount = 2
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", tctx, { WARD }))
    end)

    it("no quiet-point swift: Normal casts Brutal Outburst at a 2-HP enemy, Easy nothing", function()
        card_unit("weak", "player1", { 10, 1, 10 }, RAIDER, 2)
        State.players.player2.hand = { OUTBURST }
        State.players.player2.echo = 20
        State.bot_players = { player2 = true }
        Bot._running = true
        stub(Spells, "can_play_spell", function()
            return { valid = true }
        end)
        assert.are.equal(OUTBURST, (Bot.proactive_swift_choice("player2", { available_swifts = { OUTBURST } })))
        easy()
        assert.is_nil((Bot.proactive_swift_choice("player2", { available_swifts = { OUTBURST } })))
    end)

    it("the free retaliation hit is taken on a seeded coin, forfeited otherwise", function()
        local d = {
            type = "retaliation_offer",
            player_key = "player2",
            unit_id = "mine",
            context = { kind = "ranged_attack", target_id = "actor" },
        }
        local key = { "mine", "actor", "ranged_attack" }
        local take = round_where("retaliate", key, function(n)
            return n < RETALIATE_P
        end)
        local skip = round_where("retaliate", key, function(n)
            return n >= RETALIATE_P
        end)
        State.round = skip
        assert.are.equal("retaliate", labels(Bot.decision_answers(d))[1])
        easy()
        assert.are.equal("forfeit", labels(Bot.decision_answers(d))[1])
        assert.are.equal("retaliate", labels(Bot.decision_answers(d))[2], "the swing stays as the fallback")
        State.round = take
        assert.are.equal("retaliate", labels(Bot.decision_answers(d))[1])
    end)
end)

-- =========================================================================
describe("S91 round 2 -- review fixes", function()
    ---The review's repro on real units: a thin TALL wall in the last inch
    ---before the target (x 6.9..7.15", |z| <= 0.55"), the target 8" off.
    ---@param pens boolean|nil S248: also the two low walls of spec/s92_charge_loe_spec.lua
    local function wall_board(pens)
        Bridge._base_radius_cache = {}
        stub(Bridge, "get_base_radius", function()
            return 0.75
        end)
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("t", "player2", { 8, 1, 0 }, RAIDER)
        local poly = { { 6.9, -0.55 }, { 7.15, -0.55 }, { 7.15, 0.55 }, { 6.9, 0.55 } }
        local fp = Geometry.make_footprint({ poly }, { 7.0, 0 }, 0)
        Terrain.register_terrain({
            guid = "wall",
            card_name = "Wall",
            position = { 7.0, 0, 0 },
            footprint = fp,
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
        if pens then
            -- S248: low walls (movement obstacles, transparent to sight) either
            -- side of the lane, x 4.9..7.15, |z| 0.8..2.3 -- see s92's pens()
            for i, z in ipairs({ 1, -1 }) do
                local z0, z1 = math.min(0.8 * z, 2.3 * z), math.max(0.8 * z, 2.3 * z)
                local pp = { { 4.9, z0 }, { 7.15, z0 }, { 7.15, z1 }, { 4.9, z1 } }
                Terrain.register_terrain({
                    guid = "pen" .. i,
                    card_name = "Pen " .. i,
                    position = { 6.025, 0, (z0 + z1) / 2 },
                    footprint = Geometry.make_footprint({ pp }, { 6.025, (z0 + z1) / 2 }, 0),
                    regions = { { kind = "short", polygon = pp } },
                    skills = {},
                })
            end
        end
        Engagement.update()
        local r = Actions.begin_activation("c")
        assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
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

    -- S92 (owner ruling 1): the LoE trace these examples pinned on the bot's
    -- door now lives in the ENGINE's landing predicate
    -- (Movement.validate_charge_destination clause 5), which the bot's door
    -- (Phases._charge_landing) runs. The examples are amended to that: the
    -- engine refuses the landing, the bot offers nothing, and a Frenzied unit
    -- is no longer compelled into it (spec/s92_charge_loe_spec.lua holds the
    -- engine-side cover).
    it("fix 1 (every level): a charge whose landing has no line of effect to the target is not offered", function()
        wall_board()
        assert.is_true(Movement.validate_charge("c", "t").valid, "fixture: the charge itself validates")
        -- the melee-reach stop the landing search used to return (x 5.5)
        local stop = { 5.5, 1, 0 }
        local loe = Movement.has_loe_to_base(stop, State.units.t.position, 0.75, {})
        assert.is_false(loe.clear, "fixture: no LoE from the stop")
        local land, why = Movement.charge_landing_point("c", "t")
        assert.is_nil(land, "S92: the engine computes no landing")
        assert.is_truthy(tostring(why):find("no line of effect", 1, true), tostring(why))
        local door = Phases._charge_landing("c", "t", stop)
        assert.is_false(door.valid, "S92: the charge door refuses the stop")
        assert.is_truthy(tostring(door.reason):find("no line of effect", 1, true), tostring(door.reason))
        -- AMENDED S250: was "no level offers a charge here". Since 2026-12-15 the
        -- landing is judged by its base (Movement.charge_base_on_traced_line):
        -- behind this tall wall alone a landing ~10 degrees off the lane keeps
        -- its base on the clear line past the wall's edge and has LoE round it
        -- (see the Frenzied case below) -- the click-to-charge aid offers it,
        -- and S250 makes every level take that landing. What this case pins is
        -- unchanged: the doomed stop is never offered; every offered landing is
        -- one the door accepts (LoE included). With the pens filling that room
        -- no level offers a charge at all.
        local function offered_ok(level)
            Bot.set_level("player1", level)
            local c = charges("c")
            assert.are.equal(1, #c, level)
            assert.is_false(c[1].destination[1] == 5.5 and c[1].destination[3] == 0, level .. ": the doomed stop")
            local door2 = Phases._charge_landing("c", "t", c[1].destination)
            assert.is_true(door2.valid, level .. ": " .. tostring(door2.reason))
        end
        offered_ok("normal")
        offered_ok("easy")
        offered_ok("hard")
    end)

    it("fix 1 (S250): with the pens filling the room round the wall, no level offers a charge", function()
        wall_board(true)
        assert.is_true(Movement.validate_charge("c", "t").valid, "fixture: the charge itself validates")
        for _, level in ipairs({ "normal", "easy", "hard" }) do
            Bot.set_level("player1", level)
            assert.are.equal(0, #charges("c"), level)
        end
    end)

    it("fix 1: the same board without the wall offers the charge (the filter is the LoE, nothing else)", function()
        wall_board()
        Terrain.reset()
        assert.are.equal(1, #charges("c"))
    end)

    it("fix 1 (S92): Frenzied is not compelled into a no-LoE charge, and none is offered", function()
        -- Was: "a Frenzied unit keeps its LoE-blind compelled charge (it
        -- could not End otherwise)". S92 made the compulsion LoE-aware
        -- (Movement.can_charge_any composes the landing predicate), so the
        -- exemption is gone: the unit is not compelled and the door refuses.
        -- S248 (owner call 2026-12-15, the rulebook's test: the BASE stays on a
        -- traced line, Movement.charge_base_on_traced_line): behind the tall
        -- wall alone a landing ~10 degrees off the lane keeps the base on the
        -- clear line past the wall's edge and has LoE round it -- a legal
        -- charge, so the unit IS able. The pens fill that room (s92 F1).
        wall_board(true)
        assert.is_false(Movement.can_charge_any("c"), "S92: not able")
        assert.is_false(Actions.frenzied_charge_required("c"))
        -- even forced down the Frenzied branch, the door offers no charge
        stub(Bot, "frenzied", function()
            return true
        end)
        assert.are.equal(0, #charges("c"))
        local d = {
            type = "action_charge_pick_target",
            player_key = "player1",
            context = { unit_id = "c", candidates = { "t" }, destination = { 5.5, 1, 0 } },
        }
        Bot._charge_plan = nil
        assert.is_false(has_prefix(Bot.decision_answers(d), "charge t"))
    end)

    it("fix 1: the pick-target fallbacks drop a candidate with no LoE from the landing", function()
        wall_board()
        Terrain.reset()
        -- S92 fix round m1: the melee-reach stop, NOT the computed contact
        -- point (x 6.49), whose base overlaps the wall once it is back -- that
        -- landing is refused by the overlap clause and never reaches the LoE.
        local dest = { 5.5, 1, 0 }
        local d = {
            type = "action_charge_pick_target",
            player_key = "player1",
            context = { unit_id = "c", candidates = { "t" }, destination = dest },
        }
        Bot._charge_plan = nil
        assert.are.equal("charge t", labels(Bot.decision_answers(d))[1])
        local poly = { { 6.9, -0.55 }, { 7.15, -0.55 }, { 7.15, 0.55 }, { 6.9, 0.55 } }
        Terrain.register_terrain({
            guid = "wall",
            card_name = "Wall",
            position = { 7.0, 0, 0 },
            footprint = Geometry.make_footprint({ poly }, { 7.0, 0 }, 0),
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
        -- S92: the real door refuses (its landing predicate traces the LoE);
        -- the bot no longer stubs a door that accepts and traces on its own.
        assert.is_false(has_prefix(Bot.decision_answers(d), "charge t"))
    end)

    it("fix 1: the door traces from its FINAL point to the target's base with the target's own radius", function()
        -- S92: the trace is the engine's (clause 5), run by Phases._charge_landing
        -- on the point AFTER the overlap nudge -- pinned by nudging the drop.
        wall_board()
        Terrain.reset()
        State.units.t.base_radius = 1.1 -- not the 0.75 default: a wrong radius SOURCE shows
        State.units.c.guid = "g_c"
        State.units.t.guid = "g_t"
        local final = { 5.2, 1, 0.1 }
        stub(Bridge, "clamp_to_no_overlap", function()
            return final, true
        end)
        local seen = nil
        local real = Movement.has_loe_to_base
        stub(Movement, "has_loe_to_base", function(o, tp, r, ex)
            if tp == State.units.t.position and r == 1.1 then
                seen = { o = o, tp = tp, r = r, ex = ex }
            end
            return real(o, tp, r, ex)
        end)
        local door = Phases._charge_landing("c", "t", { 5.0, 1, 0 })
        assert.is_true(door.valid, tostring(door.reason))
        assert.is_table(seen, "the door traced")
        assert.are.equal(final, seen.o, "from the door's final point")
        assert.are.equal(State.units.t.position, seen.tp)
        assert.are.equal(1.1, seen.r)
        assert.are.same({ "g_c", "g_t" }, seen.ex)
    end)

    it("fix 2: swap_top picks the pair regardless of `tried` (a re-ask keeps the swapped order)", function()
        local E = Bot._E
        local function sk(n, tried)
            return { value = { action = "skill", skill_name = n }, label = n, tried = tried }
        end
        local r = round_where("menu", { "u", 2 }, swaps)
        local first = E.swap_top(
            { sk("Wild Strike"), sk("Smite"), { value = "end", label = "end" } },
            E.is_offence,
            "menu",
            r,
            "u",
            2
        )
        assert.are.equal("Smite|Wild Strike|end", joined(first))
        -- Smite (sent first) is now tried; the engine refused it; re-ask.
        local second = E.swap_top(
            { sk("Wild Strike"), sk("Smite", true), { value = "end", label = "end" } },
            E.is_offence,
            "menu",
            r,
            "u",
            2
        )
        assert.are.equal("Smite|Wild Strike|end", joined(second))
        local idx = 1
        while second[idx].tried do
            idx = idx + 1
        end
        assert.are.equal("Wild Strike", second[idx].label, "the re-ask sends the other attack, not End")
    end)

    it("fix 3: every Easy reaction bumps the canary -- a damage window Normal declines included", function()
        card_unit("mine", "player2", { 0, 1, 0 }, RAIDER)
        easy()
        Bot.reaction_answers({
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "damage_about_to_be_dealt",
                trigger_context = { target_id = "mine", amount = 1, source = "attack" },
                available_swifts = {},
            },
        })
        assert.are.equal(1, Bot._level_hits.player2.reaction)
        assert.is_nil(Bot._level_hits.player2.ward, "no lethal ward was weighed")
    end)

    it("fix 3: the granted-AP lister's nested granted-attack ask is not an Easy branch", function()
        two_targets()
        easy()
        Bot.decision_answers({
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = { unit_id = "me", ap_budget = 1, targets = { { unit_id = "low", attack_type = "melee" } } },
        })
        assert.are.equal(1, Bot._level_hits.player2.granted_ap)
        assert.is_nil(Bot._level_hits.player2.granted_attack)
        assert.are.equal(0, Bot._E.in_granted_ap)
    end)

    it("fix 4: Fervor is forgotten on the granted-AP menu as on the unit's own (a plain attack offered)", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Siro, Hand of Law")
        card_unit("low", "player1", { 1.6, 1, 0 }, RAIDER, 3)
        State.players.player2.echo = 20
        activate("me")
        local own = Bot.action_answers(menu("me"))
        assert.is_true(has_prefix(own, "skill Fervor"), "fixture: Normal uses Fervor: " .. joined(own))
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = {
                unit_id = "me",
                ap_budget = 2,
                available_skills = { "Fervor" },
                targets = { { unit_id = "low", attack_type = "melee" } },
            },
        }
        assert.is_true(has_prefix(Bot.decision_answers(d), "skill Fervor"), "fixture: Normal's grant uses it")
        easy()
        assert.is_false(has_prefix(Bot.action_answers(menu("me")), "skill Fervor"))
        local g = Bot.decision_answers(d)
        assert.is_false(has_prefix(g, "skill Fervor"), joined(g))
        assert.are.equal("granted attack low", labels(g)[1])
    end)
end)

-- =========================================================================
describe("S91 round 2 -- per-term cover (the tests lens' survivors)", function()
    it("is_offence: attack, attack skill and charge yes; utility skill, move, spell and End no", function()
        local E = Bot._E
        assert.is_true(E.is_offence({ value = { action = "attack", target_id = "x" } }))
        assert.is_true(E.is_offence({ value = { action = "skill", skill_name = "Wild Strike" } }))
        assert.is_true(E.is_offence({ value = { action = "charge" } }))
        assert.is_false(E.is_offence({ value = { action = "skill", skill_name = "Curse" } }))
        assert.is_false(E.is_offence({ value = { action = "skill", skill_name = "Heal" } }))
        assert.is_false(E.is_offence({ value = { action = "move" } }))
        assert.is_false(E.is_offence({ value = { action = "spell", card_name = UNMAKE } }))
        assert.is_false(E.is_offence({ value = "end" }))
    end)

    it("is_granted_attack: a painted attack and an attack skill row yes; a move, Heal row and a decline no", function()
        local E = Bot._E
        assert.is_true(E.is_granted_attack({ value = { target_id = "x", attack_type = "melee" } }))
        assert.is_true(E.is_granted_attack({ value = { action = "skill", skill_name = "Wild Strike" } }))
        assert.is_false(E.is_granted_attack({ value = { action = "skill", skill_name = "Heal" } }))
        assert.is_false(E.is_granted_attack({ value = { action = "skill", skill_name = "Curse" } }))
        assert.is_false(E.is_granted_attack({ value = { action = "skill", skill_name = "Battle Cry" } }))
        assert.is_false(E.is_granted_attack({ value = { destination = { 1, 1, 1 } } }))
        assert.is_false(E.is_granted_attack({ value = { target_id = "x", destination = { 1, 1, 1 } } }))
        assert.is_false(E.is_granted_attack({ value = false }))
    end)

    it("a tier-2 utility spell (Dark Bindings) is dropped", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, BOAR)
        State.players.player2.hand = { "Dark Bindings" }
        activate("me")
        assert.is_true(has_prefix(Bot.action_answers(menu("me")), "cast Dark Bindings"), "fixture")
        easy()
        assert.is_false(has_prefix(Bot.action_answers(menu("me")), "cast Dark Bindings"))
    end)

    it("the granted-AP budget is part of the swap key", function()
        two_targets()
        local function d(budget)
            return {
                type = "action_granted_ap_choose",
                player_key = "player2",
                context = {
                    unit_id = "me",
                    ap_budget = budget,
                    targets = {
                        { unit_id = "low", attack_type = "melee" },
                        { unit_id = "big", attack_type = "melee" },
                    },
                },
            }
        end
        local r = nil
        for i = 1, 3000 do
            if Bot.noise("granted_ap", i, "me", 1) < SWAP_P and Bot.noise("granted_ap", i, "me", 2) >= SWAP_P then
                r = i
                break
            end
        end
        State.round = r
        easy()
        assert.are.equal("granted attack big", labels(Bot.decision_answers(d(1)))[1])
        assert.are.equal("granted attack low", labels(Bot.decision_answers(d(2)))[1])
    end)

    it("the coins' two sides: noise P - 1 takes the branch, noise P does not (swap, ward, retaliation)", function()
        two_targets()
        easy()
        State.round = round_eq("menu", { "me", 2 }, SWAP_P - 1)
        assert.are.equal("attack big|attack low|end activation", joined(Bot.action_answers(menu("me"))))
        State.round = round_eq("menu", { "me", 2 }, SWAP_P)
        assert.are.equal("attack low|attack big|end activation", joined(Bot.action_answers(menu("me"))))
        -- the retaliation coin
        local rd = {
            type = "retaliation_offer",
            player_key = "player2",
            unit_id = "me",
            context = { kind = "melee", target_id = "low" },
        }
        State.round = round_eq("retaliate", { "me", "low", "melee" }, RETALIATE_P - 1)
        assert.are.equal("retaliate", labels(Bot.decision_answers(rd))[1])
        State.round = round_eq("retaliate", { "me", "low", "melee" }, RETALIATE_P)
        assert.are.equal("forfeit", labels(Bot.decision_answers(rd))[1])
        -- the ward coin (6 into 4: lethal, the Ward saves)
        State.units.me.health = 4
        State.players.player2.hand = { WARD }
        stub(Spells, "can_play_spell", function()
            return { valid = true }
        end)
        local function ward()
            local a = Bot.reaction_answers({
                type = "swift_reaction",
                player_key = "player2",
                context = {
                    window_type = "damage_about_to_be_dealt",
                    trigger_context = { target_id = "me", amount = 6, source = "attack", source_unit_id = "low" },
                    available_swifts = { WARD },
                },
            })[1]
            return a and a.value.card_name or "<nil>"
        end
        State.round = round_eq("ward", { "me", 6, "low" }, WARD_P - 1)
        assert.are.equal(WARD, ward())
        State.round = round_eq("ward", { "me", 6, "low" }, WARD_P)
        assert.are.equal("<nil>", ward())
    end)

    it("a non-attack skill's targets (Heal) keep Normal's order at Easy", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Valcarist Priest")
        card_unit("a", "player2", { 2, 1, 0 }, RAIDER, 4)
        card_unit("b", "player2", { -2, 1, 0 }, RAIDER, 6)
        card_unit("foe", "player1", { 20, 1, 20 }, RAIDER)
        activate("me")
        local d = {
            type = "action_select_skill_target",
            player_key = "player2",
            context = { unit_id = "me", skill_name = "Heal", valid_targets = { "a", "b" }, mandatory = true },
        }
        local n = joined(Bot.decision_answers(d))
        easy()
        for r = 1, 30 do
            State.round = r
            assert.are.equal(n, joined(Bot.decision_answers(d)))
        end
    end)
end)

-- =========================================================================
describe("S91 Normal identity and the canary", function()
    it("an Easy seat on the OTHER side leaves the S89 golden fingerprints alone", function()
        local G = dofile("spec/helpers/s89_golden.lua")
        local before = G.run_all()
        Bot.set_level("player1", "easy")
        local after = G.run_all()
        for name, want in pairs(before) do
            assert.are.equal(want, after[name], name)
        end
        assert.is_nil(Bot._level_hits.player2, "the Normal seat never bumps the canary")
    end)

    -- S93 (M6 stage 2): Normal now chooses the claim by the relic value table
    -- (ruling M6-S2-h), so "exactly as Normal" no longer holds by design; an
    -- Easy seat keeps the S81 answer byte for byte (owner ruling M6-own-2).
    -- Boots of Celerity is worth 3 to a melee unit, below the deck's mean, so
    -- Normal draws from the deck.
    it("an Easy unit standing at a husk claims its relic exactly as the S81 rule does", function()
        local d = {
            type = "relic_claim",
            player_key = "player2",
            context = {
                claimable = { { unit_id = "me", husk_id = "h" } },
                available_relics = { "Boots of Celerity" },
                deck_has_cards = true,
            },
        }
        assert.are.equal("claim deck for me", labels(Bot.decision_answers(d))[1])
        easy()
        -- S127 (amended): the S81 answers less the Pass -- RB July 2026 p16 "A
        -- unit must claim a relic if all four of these conditions are true";
        -- FAQ p14 RELICS "Can a unit intentionally not claim a relic even
        -- though it is able to? A: No." (the engine refuses it, S121).
        assert.are.same({ "claim Boots of Celerity", "claim deck" }, {
            labels(Bot.decision_answers(d))[1],
            labels(Bot.decision_answers(d))[2],
            labels(Bot.decision_answers(d))[3],
        })
    end)

    it("every Easy branch bumps its own tag", function()
        easy()
        two_targets(MAULER)
        husk("h", { 0, 1, 1 })
        Bot.action_answers(menu("me"))
        Bot.unit_order("player2")
        Bot.move_goal("me")
        Bot.decision_answers({
            type = "action_select_skill_target",
            player_key = "player2",
            context = {
                unit_id = "me",
                skill_name = "Wild Strike",
                valid_targets = { "low", "big" },
                mandatory = true,
            },
        })
        Bot.decision_answers({
            type = "cleave_attack",
            player_key = "player2",
            context = { unit_id = "me", targets = { "low", "big" } },
        })
        Bot.decision_answers({
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = { unit_id = "me", ap_budget = 1, targets = { { unit_id = "low", attack_type = "melee" } } },
        })
        Bot.decision_answers({
            type = "action_granted_attack_target",
            player_key = "player2",
            context = { unit_id = "me", targets = { { unit_id = "low", attack_type = "melee" } } },
        })
        Bot.decision_answers({
            type = "retaliation_offer",
            player_key = "player2",
            unit_id = "me",
            context = { kind = "melee", target_id = "low" },
        })
        stub(Spells, "can_play_spell", function()
            return { valid = true }
        end)
        State.players.player2.hand = { RUNEFOLD, WARD }
        State.units.me.health = 2
        Bot.reaction_answers({
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "spell_play",
                trigger_context = { player_key = "player1", card_name = UNMAKE },
                available_swifts = { RUNEFOLD },
            },
        })
        Bot.reaction_answers({
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "damage_about_to_be_dealt",
                trigger_context = { target_id = "me", amount = 3, source = "attack", source_unit_id = "low" },
                available_swifts = { WARD },
            },
        })
        State.bot_players = { player2 = true }
        Bot._running = true
        Bot.proactive_swift_choice("player2", { available_swifts = {} })
        Bot.echo_reserve("player2")
        Bot.decision_answers({
            type = "deploy_select",
            player_key = "player2",
            context = { deployable = { { card_name = BOAR, echo_cost = 2 } } },
        })
        local t = Bot._level_hits.player2
        assert.is_table(t)
        for _, tag in ipairs({
            "action_menu",
            "unit_order",
            "move_goal",
            "skill_target",
            "cleave",
            "granted_ap",
            "granted_attack",
            "retaliation",
            "reaction",
            "counter",
            "ward",
            "proactive",
            "deploy",
            "echo_reserve",
        }) do
            assert.is_true((t[tag] or 0) > 0, "Easy bumped " .. tag)
        end
        assert.is_nil(Bot._level_hits.player1, "the other seat stays clean")
        assert.is_nil(State._level_hits, "never in State")
    end)
end)
