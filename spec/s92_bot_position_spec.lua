-- S92 (Stage 3, milestone 5, stage 3a): the bot casts position-slot spells and
-- uses the point skills.
--
-- WHAT IS UNDER TEST
--   1. The engine primitive (phases.lua): both position decisions carry a pure
--      `context.check(dest) -> ok, reason` -- the spell slot's (free: the
--      bounds envelope, then the def's position_filter on the walk's REAL
--      answers; anchored: the filter) and the skill door's (shape, nudge
--      refusal, edge pull + room, the skill's reach; its third return is the
--      point the resolver gets). The door's callback is built on the same
--      read, and the AGREEMENT is pinned on a grid of points per shipped card:
--      check(p) is true exactly when the door accepts { destination = p }.
--   2. The bot (bot.lua, "S92 (Stage 3a)" section): Bot.POSITION_CASTS
--      (Cataclysmic Blast, Telekinesis, Trample Through, Dimension Breach,
--      Answer the Call) are castable WITH A PLAN; Teleport / Overrun /
--      Relocate are kind "point". Each drives the real door end to end on
--      real CARD_DB units; refused points fall back in rank order and never
--      loop; Easy / Normal / Hard as ruled; one plan stays well under 50 ms.
--
-- Rulings recorded here (S92 brief, stage 3a):
--   * Mind Harvest stays excluded ("position slot"): its value is the
--     opponent's hidden hand (BOT-m) and its point is the OPPONENT's answer.
--   * Closures in a pending decision's context are safe: State.serialize never
--     writes pending_decision, and Flow's record copies scalars only.
--   * Easy: SPELL_MAX_TIER 0 already drops every position cast (all five are
--     tier 2); ruling M5-ctl-9 (fix round): under FORGET_SKILLS an Easy seat
--     does not plan the point skills either (canary forget_point_skills).
--   * Hard uses Normal's position choice; its one difference is a provoking
--     point skill while engaged, allowed under RETALIATION_RISK_P.
--
-- ⚠️ SEEDED: the Teleport "reach an attack" scenario sets the activation's AP
-- to 3 (a bonus AP) -- with the printed 2 AP the skill spends the whole
-- activation, so no attack can follow it. The point_husk cover (fix round,
-- MINOR-5) SEEDS a Relocate skill and a slow SPD onto a relic-free Boneclaw
-- Raider: with shipped cards point_husk is unreachable (Teleport rides only
-- on Umbral Cloak, a relic -- its bearer cannot claim; Relocate only on the
-- Clumsy Behemoth), but content can grant either skill, so the path stays and
-- is covered. Everything else is reached through Actions.begin_activation and
-- the real menu.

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

local RAIDER = "Boneclaw Raider" -- unit, elite, 6 echo, 12 HP, melee, SPD 6
local CHEAP_UNIT = "Cursehost Boar" -- unit, 2 echo
local SHRIEKERS = "Murder of Shriekers" -- unit, 6 HP, SPD 8, Overrun, Flying, no attack
local BEHEMOTH = "Behemoth Khuyakine" -- unit, 14 HP, SPD 5, Relocate, Clumsy
local CLOAK = "Umbral Cloak" -- relic: Flying, Teleport

local saved = {}
local said

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    -- SEEDED skills (the S92 fix round's point_husk cover only -- see header).
    for _, name in ipairs(extra_skills or {}) do
        table.insert(skills, { name = name, level = 1 })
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

local function husk(id, pos)
    State.husks[id] = { guid = "g_" .. id, position = pos, active = true }
end

---The whole per-test world reset (also called inside a grid loop: one fresh
---board per probed point).
local function reset_world()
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
    Phases._pending_position_spell = nil
    Phases._pending_position_skill = nil
    State.current_phase = "action"
    State.initiative = "player2"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player2.echo = 20
    if Bot._P then
        Bot._P.cache = nil
    end
end

local function activate(uid)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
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

---The menu answers' words: "spell:<name>" / "skill:<name>" / the action.
local function words(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        local v = a.value
        if type(v) == "table" and v.action == "spell" then
            table.insert(out, "spell:" .. v.card_name)
        elseif type(v) == "table" and v.action == "skill" then
            table.insert(out, "skill:" .. v.skill_name)
        elseif type(v) == "table" then
            table.insert(out, tostring(v.action))
        else
            table.insert(out, tostring(v))
        end
    end
    return out
end

local function has(list, word)
    for _, w in ipairs(list) do
        if w == word then
            return true
        end
    end
    return false
end

---Tick the bot until `pred()` or `max` ticks; returns the types it acted on.
local function tick_until(pred, max)
    local seen = {}
    for _ = 1, max or 20 do
        if pred() then
            return seen
        end
        local d = State.pending_decision
        local w = Bot.tick()
        if w == "acted" and d then
            table.insert(seen, d.type)
        end
        if w == "idle" or w == "stuck" then
            break
        end
    end
    return seen
end

local function count(list, ty)
    local n = 0
    for _, t in ipairs(list) do
        if t == ty then
            n = n + 1
        end
    end
    return n
end

local function rim(a, b)
    return Movement.to_inches(Movement.distance(State.units[a].position, State.units[b].position))
        - Movement.base_radius_of(State.units[a])
        - Movement.base_radius_of(State.units[b])
end

before_each(function()
    _tts_mock.snapshot()
    reset_world()
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot.set_level("player2", "normal")
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
-- 1. The primitive: context.check agrees with the door, point for point
-- =========================================================================

local function grid(cx, cz, half, step)
    local out = {}
    local x = cx - half
    while x <= cx + half + 1e-9 do
        local z = cz - half
        while z <= cz + half + 1e-9 do
            table.insert(out, { x, 1, z })
            z = z + step
        end
        x = x + step
    end
    return out
end

---Walk the SHIPPED def of `name` to its position slot (answering the slots
---before it with `pre`), then answer `p`. Returns check(p), accepted.
local function spell_probe(name, board, pre, p)
    reset_world()
    board()
    local got = {}
    Phases._walk_target_slots("player2", name, Spells.DEFINITIONS[name], {
        on_targets = function(t)
            got.targets = t
        end,
        on_cancel = function()
            got.cancel = true
        end,
        on_refused = function()
            got.refused = true
        end,
    })
    for _, a in ipairs(pre) do
        State.resolve_decision(a)
    end
    local d = State.pending_decision
    assert.are.equal("action_select_spell_slot_position", d and d.type, name .. ": not at the position slot")
    assert.are.equal("function", type(d.context.check), name .. ": no context.check")
    local ok = d.context.check(p)
    State.resolve_decision({ destination = p })
    return ok == true, got.targets ~= nil, got
end

local function spell_agreement(name, board, pre, points)
    local yes, no = 0, 0
    for _, p in ipairs(points) do
        local ok, accepted = spell_probe(name, board, pre, p)
        assert.are.equal(
            accepted,
            ok,
            name .. " at (" .. p[1] .. ", " .. p[3] .. "): check " .. tostring(ok) .. ", door " .. tostring(accepted)
        )
        if ok then
            yes = yes + 1
        else
            no = no + 1
        end
    end
    -- A grid that only ever agrees on one answer pins nothing.
    assert.is_true(yes > 0 and no > 0, name .. ": the grid must hold both outcomes (" .. yes .. "/" .. no .. ")")
end

-- S92 (M5-ctl-11): the hard timing contract is the CHECK budget
-- (POSITION_CHECK_BUDGET / POSITION_DECISION_CHECKS). Wall clock in a shared
-- busted run is noisy, so the time asserts only catch a runaway planner; the
-- measured 50 ms target (busted, Lua 5.4) is reported in docs/progress/phase_3e.md.
-- S179: 250 -> 1000. The suite now runs as four shards at once (S176) and the slowest planner reads 260-330 ms
-- there (about 190 ms alone): three failures in three days, none of them a planner change. A runaway planner is
-- seconds, and the check budget above is what bounds the work.
local TIME_CAP_MS = 1000

describe("S92 primitive -- spell position slots: check(p) <=> the door accepts p", function()
    it("Cataclysmic Blast (free, the bounds envelope alone)", function()
        local pts = {}
        for _, x in ipairs({ -16.2, -15.4, -14, 0, 14, 15.4, 16.2 }) do
            for _, z in ipairs({ -16.2, -15.4, 0, 15.4, 16.2 }) do
                table.insert(pts, { x, 1, z })
            end
        end
        spell_agreement("Cataclysmic Blast", function()
            card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        end, {}, pts)
    end)

    it("Dimension Breach (free, bounds + the base-in-bounds filter, after its card slot)", function()
        local pts = {}
        for _, x in ipairs({ -15.6, -14.6, -14.1, 0, 14.1, 14.6, 15.6 }) do
            for _, z in ipairs({ -14.6, 0, 14.1, 14.6 }) do
                table.insert(pts, { x, 1, z })
            end
        end
        spell_agreement("Dimension Breach", function()
            card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
            State.players.player2.hand = { "Dimension Breach", CHEAP_UNIT }
        end, { { card_name = CHEAP_UNIT } }, pts)
    end)

    it("Telekinesis (anchored on the unit slot 1 named: 5 inches + room)", function()
        spell_agreement("Telekinesis", function()
            card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
            card_unit("foe", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("wall", "player1", { 3, 1, 0 }, RAIDER)
        end, { { target_id = "foe" } }, grid(0, 0, 6, 1.5))
    end)

    it("Trample Through (anchored: SPD, the line, bounds, no model at the end)", function()
        spell_agreement("Trample Through", function()
            card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("foe", "player1", { 3, 1, 0 }, RAIDER)
        end, { { target_id = "me" } }, grid(0, 0, 7, 1.75))
    end)

    it("Answer the Call (anchored on slot 2: 1 inch rim, bounds, no overlap)", function()
        spell_agreement("Answer the Call", function()
            card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
            Engagement.update()
            State.players.player2.hand = { "Answer the Call", CHEAP_UNIT }
        end, { { card_name = CHEAP_UNIT }, { target_id = "me" } }, grid(0, 0, 3.5, 0.7))
    end)

    it("a nil destination is never 'ok' (it is a decline at the door)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        Phases._walk_target_slots("player2", "Cataclysmic Blast", Spells.DEFINITIONS["Cataclysmic Blast"], {})
        local d = State.pending_decision
        assert.is_false((d.context.check(nil)))
        assert.is_false((d.context.check("nonsense")))
        assert.is_true((d.context.check({ 1, 1, 1 })))
    end)
end)

---Raise the SHIPPED skill door for `uid`'s `name`, probe `p` with
---context.check, answer it, and report check(p), accepted, both points.
local function skill_probe(name, board, uid, p)
    reset_world()
    board()
    local landed, called = nil, false
    stub(Phases, "_action_skill", function(_, _, targets)
        called = true
        landed = targets and targets[1]
    end)
    Phases._prompt_skill_position(uid, name, APSkills.DEFINITIONS[name])
    local d = State.pending_decision
    assert.are.equal("action_select_skill_position", d and d.type)
    local ok, _, dest = d.context.check(p)
    State.resolve_decision({ destination = p })
    -- One stub per probe: restore it now (after_each restores the rest).
    local last = table.remove(saved)
    last.tbl[last.key] = last.val
    return ok == true, called, dest, landed
end

local function skill_agreement(name, board, uid, points)
    local yes, no = 0, 0
    for _, p in ipairs(points) do
        local ok, accepted, dest, landed = skill_probe(name, board, uid, p)
        local at = name .. " at (" .. p[1] .. ", " .. p[3] .. ")"
        assert.are.equal(accepted, ok, at .. ": check " .. tostring(ok) .. ", door " .. tostring(accepted))
        if ok then
            yes = yes + 1
            assert.are.same(landed, dest, at .. ": the check's point is the resolver's")
        else
            no = no + 1
        end
    end
    assert.is_true(yes > 0 and no > 0, name .. ": the grid must hold both outcomes (" .. yes .. "/" .. no .. ")")
end

describe("S92 primitive -- the skill position door: check(p) <=> the door accepts p", function()
    it("Teleport (no reach: shape, the stack refusal, edge pull, room)", function()
        local pts = grid(0, 0, 16, 2)
        table.insert(pts, { 3, 1, 0 }) -- dead on another unit: too deep to nudge
        table.insert(pts, { 4.2, 1, 0 }) -- a shallow overlap: nudged, accepted
        table.insert(pts, { 15.3, 1, 0 }) -- overhanging the edge: pulled
        skill_agreement("Teleport", function()
            card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
            EffectRegistry.equip_attachment("me", CLOAK)
            card_unit("foe", "player1", { 3, 1, 0 }, RAIDER)
        end, "me", pts)
    end)

    it("Overrun (SPD, room, the pass-over path)", function()
        skill_agreement("Overrun", function()
            card_unit("me", "player2", { 0, 1, 0 }, SHRIEKERS)
            card_unit("foe", "player1", { 3, 1, 0 }, RAIDER)
        end, "me", grid(0, 0, 9, 1.5))
    end)

    it("Relocate (12 inches, room)", function()
        skill_agreement("Relocate", function()
            card_unit("me", "player2", { 0, 1, 0 }, BEHEMOTH)
            card_unit("foe", "player1", { 5, 1, 0 }, RAIDER)
        end, "me", grid(0, 0, 14, 2))
    end)

    it("is pure: probing commits nothing (no nudge, no move, no AP)", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        EffectRegistry.equip_attachment("me", CLOAK)
        card_unit("foe", "player1", { 3, 1, 0 }, RAIDER)
        activate("me")
        Phases._prompt_skill_position("me", "Teleport", APSkills.DEFINITIONS["Teleport"])
        local d = State.pending_decision
        local ap = State.current_activation.ap
        local p = { 4.2, 1, 0 }
        local ok, _, dest = d.context.check(p)
        assert.is_true(ok)
        assert.are_not.same(p, dest, "fixture: the shallow overlap is nudged")
        assert.are.same({ 4.2, 1, 0 }, p, "the probed point is not written")
        assert.are.same({ 0, 1, 0 }, State.units.me.position)
        assert.are.equal(ap, State.current_activation.ap)
        assert.are.equal(d, State.pending_decision, "still the same prompt")
        assert.is_false((d.context.check({})))
    end)
end)

-- =========================================================================
-- 2. The bot: position casts, end to end through the real door
-- =========================================================================

describe("S92 bot -- position casts", function()
    it("Mind Harvest stays excluded; the five planned casts are not", function()
        assert.are.equal("position slot", Bot.spell_exclusion("Mind Harvest"))
        for name in pairs(Bot.POSITION_CASTS) do
            assert.is_nil(Bot.spell_exclusion(name), name)
            assert.is_not_nil(CARD_DB[name], "fixture drift: " .. name)
        end
    end)

    it("Cataclysmic Blast: centred to kill two enemies; never cast at no net gain", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER, 5)
        card_unit("b", "player1", { 6.6, 1, 5 }, RAIDER, 5)
        State.players.player2.hand = { "Cataclysmic Blast" }
        activate("me")
        Phases._prompt_action()
        assert.are.same({ action = "spell", card_name = "Cataclysmic Blast" }, Bot.choose(State.pending_decision))
        local seen = tick_until(function()
            return State.current_activation.spell_played
                and State.pending_decision ~= nil
                and State.pending_decision.type == "action_choose_action"
        end)
        assert.are.equal(1, count(seen, "action_select_spell_slot_position"))
        assert.is_true(State.units.a == nil or State.units.a.health <= 0, "a died")
        assert.is_true(State.units.b == nil or State.units.b.health <= 0, "b died")
        assert.are.equal(12, State.units.me.health)
        assert.are.equal(16, State.players.player2.echo)
        assert.is_true(Bot._last_position_plan.checks <= Bot.POSITION_CHECK_BUDGET)
        assert.are.equal(1, Bot._position_uses.player2["Cataclysmic Blast"])
    end)

    it("Cataclysmic Blast: an own unit inside every blast that reaches the enemy -> not offered", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER)
        card_unit("pal", "player2", { 5, 1, 6.6 }, RAIDER)
        State.players.player2.hand = { "Cataclysmic Blast" }
        activate("me")
        assert.is_nil(Bot.position_cast_plan("player2", "me", "Cataclysmic Blast"))
        assert.is_false(has(words(menu("me")), "spell:Cataclysmic Blast"))
        -- The pal steps away: the blast is worth its echo again.
        State.units.pal.position = { -5, 1, 10 }
        Bot._P.cache = nil
        assert.is_true(has(words(menu("me")), "spell:Cataclysmic Blast"))
    end)

    it("Telekinesis: pulls the enemy that would claim a husk out of claim range", function()
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 1.5, 1, 0 }, RAIDER)
        -- S92 fix round (MINOR-2): only an EXHAUSTED claimant is worth the card.
        State.units.foe.exhausted = true
        assert.is_true(Endgame.can_claim_relic("foe", "h1").valid, "fixture: a live claim")
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        Phases._prompt_action()
        assert.are.same({ action = "spell", card_name = "Telekinesis" }, Bot.choose(State.pending_decision))
        local seen = tick_until(function()
            return State.current_activation.spell_played
        end)
        assert.are.equal(1, count(seen, "action_select_spell_target"))
        assert.are.equal(1, count(seen, "action_select_spell_slot_position"))
        assert.is_false(Endgame.can_claim_relic("foe", "h1").valid, "the claim is gone")
        assert.is_true(Movement.to_inches(Movement.distance({ 1.5, 1, 0 }, State.units.foe.position)) <= 5.001)
        assert.are.same({ -10, 1, -10 }, State.units.me.position)
    end)

    it("Telekinesis: no husk claim to deny and nobody to put on one -> not offered", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 1.5, 1, 0 }, RAIDER)
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        assert.is_false(has(words(menu("me")), "spell:Telekinesis"))
    end)

    it("Telekinesis: an exhausted own unit 3 inches out is put in claim range of the open husk", function()
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.units.pal.exhausted = true
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        Phases._prompt_action()
        tick_until(function()
            return State.current_activation.spell_played
        end)
        assert.is_true(Endgame.can_claim_relic("pal", "h1").valid, "pal can claim now")
    end)

    it("Trample Through: the active ally shifts through a killable enemy", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 3, 1, 0 }, RAIDER, 3)
        State.players.player2.hand = { "Trample Through" }
        activate("me")
        Phases._prompt_action()
        assert.are.same({ action = "spell", card_name = "Trample Through" }, Bot.choose(State.pending_decision))
        local seen = tick_until(function()
            return State.current_activation.spell_played
        end)
        assert.are.equal(1, count(seen, "action_select_spell_slot_position"))
        assert.is_true(State.units.foe == nil or State.units.foe.health <= 0, "trampled to death")
        assert.is_true(State.units.me.position[1] > 3, "the ally ended past it")
        assert.are.equal(12, State.units.me.health)
    end)

    it("Trample Through: only own units on the line -> not offered", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("pal", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 14, 1, 14 }, RAIDER)
        State.players.player2.hand = { "Trample Through" }
        activate("me")
        assert.is_nil(Bot.position_cast_plan("player2", "me", "Trample Through"))
    end)

    it("Dimension Breach: deploys the hand unit in claim range of the open husk", function()
        husk("h1", { 8, 1, 8 })
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { -12, 1, 12 }, RAIDER)
        State.players.player2.hand = { "Dimension Breach", CHEAP_UNIT }
        activate("me")
        Phases._prompt_action()
        assert.are.same({ action = "spell", card_name = "Dimension Breach" }, Bot.choose(State.pending_decision))
        local seen = tick_until(function()
            return State.current_activation.spell_played
        end)
        assert.are.equal(1, count(seen, "action_select_spell_slot_card_name"))
        assert.are.equal(1, count(seen, "action_select_spell_slot_position"))
        local placed = nil
        for id, u in pairs(State.units) do
            if u.card_name == CHEAP_UNIT and u.owner == "player2" then
                placed = id
            end
        end
        assert.is_not_nil(placed, "the unit was deployed")
        assert.is_true(
            Movement.is_within_position(placed, State.husks.h1.position, Config.HUSK_CLAIM_RANGE, 0.4),
            "in claim range"
        )
        assert.are.equal(20 - 4 - CARD_DB[CHEAP_UNIT].echo_cost, State.players.player2.echo)
    end)

    it("Dimension Breach: no husk -> not offered; a unit it cannot also pay for -> not offered", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        State.players.player2.hand = { "Dimension Breach", CHEAP_UNIT }
        activate("me")
        assert.is_nil(Bot.position_cast_plan("player2", "me", "Dimension Breach"))
        husk("h1", { 8, 1, 8 })
        Bot._P.cache = nil
        assert.is_not_nil(Bot.position_cast_plan("player2", "me", "Dimension Breach"))
        State.players.player2.echo = 5 -- 4 for the spell + 2 for the unit > 5
        Bot._P.cache = nil
        assert.is_nil(Bot.position_cast_plan("player2", "me", "Dimension Breach"))
    end)

    it("Answer the Call: reinforces the engaged ally within 1 inch (rim), off every base", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.hand = { "Answer the Call", CHEAP_UNIT }
        activate("me")
        assert.is_true(Engagement.is_engaged("me"), "fixture: engaged")
        Phases._prompt_action()
        assert.are.same({ action = "spell", card_name = "Answer the Call" }, Bot.choose(State.pending_decision))
        local seen = tick_until(function()
            return State.current_activation.spell_played
        end)
        assert.are.equal(1, count(seen, "action_select_spell_target"))
        assert.are.equal(1, count(seen, "action_select_spell_slot_position"))
        local placed = nil
        for id, u in pairs(State.units) do
            if u.card_name == CHEAP_UNIT then
                placed = id
            end
        end
        assert.is_not_nil(placed)
        assert.is_true(rim(placed, "me") <= Config.REINFORCEMENT_RANGE + 0.001)
        assert.is_true(rim(placed, "foe") >= -0.001, "not on the enemy's base")
    end)

    it("Easy never casts a position spell (SPELL_MAX_TIER drops tier 2); Normal and Hard do", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER, 5)
        State.players.player2.hand = { "Cataclysmic Blast" }
        activate("me")
        assert.is_true(has(words(menu("me")), "spell:Cataclysmic Blast"))
        Bot.set_level("player2", "hard")
        assert.is_true(has(words(menu("me")), "spell:Cataclysmic Blast"))
        Bot.set_level("player2", "easy")
        assert.is_false(has(words(menu("me")), "spell:Cataclysmic Blast"))
    end)

    it("a refused point falls back to the next, and the cast still resolves", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER, 5)
        State.players.player2.hand = { "Cataclysmic Blast" }
        activate("me")
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick()) -- the menu: the cast's plan is armed
        local pos = Bot._cast_plan.point_plan
        assert.is_true(#pos.points >= 1)
        -- A point the door refuses (off the battlefield), FIRST; the live
        -- probe is stubbed open so it is sent and the DOOR refuses it.
        table.insert(pos.points, 1, { 40, 1, 0 })
        stub(Phases, "spell_position_check", function()
            return true
        end)
        local seen = tick_until(function()
            return State.current_activation.spell_played
        end, 10)
        assert.are.equal(2, count(seen, "action_select_spell_slot_position"), "refused once, then the next")
        assert.is_true(pos.tried_points[Bot._P.key({ 40, 1, 0 })])
        assert.is_true(State.units.a == nil or State.units.a.health <= 0)
    end)

    it("every planned point refused: the cast is cancelled after them, never looped", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER, 5)
        State.players.player2.hand = { "Cataclysmic Blast" }
        activate("me")
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        Bot._cast_plan.point_plan.points = { { 40, 1, 0 }, { 41, 1, 0 }, { 42, 1, 0 } }
        stub(Phases, "spell_position_check", function()
            return true
        end)
        local seen = tick_until(function()
            local d = State.pending_decision
            return d ~= nil and d.type == "action_choose_action"
        end, 12)
        assert.are.equal(4, count(seen, "action_select_spell_slot_position"), "three points, then the cancel")
        assert.is_false(State.current_activation.spell_played)
        assert.are.equal(20, State.players.player2.echo, "nothing paid")
        assert.is_true(has(State.players.player2.hand, "Cataclysmic Blast"))
        -- Not offered again at this AP (the tried set).
        local d = State.pending_decision
        assert.are_not.same({ action = "spell", card_name = "Cataclysmic Blast" }, Bot.choose(d))
    end)

    it("an unplanned compelled point (Mind Harvest at the opponent's seat) keeps the centre", function()
        local d = {
            type = "action_select_spell_slot_position",
            player_key = "player2",
            context = { card_name = "Mind Harvest", free = true, mandatory = true },
        }
        assert.are.same({ destination = { 0, 1, 0 } }, Bot.choose(d))
        d.context.mandatory = false
        assert.are.equal("cancel", Bot.choose(d))
    end)
end)

-- =========================================================================
-- 3. The bot: point skills
-- =========================================================================

describe("S92 bot -- point skills", function()
    it("Overrun: the Shriekers fly through a killable enemy", function()
        card_unit("me", "player2", { 0, 1, 0 }, SHRIEKERS)
        card_unit("foe", "player1", { 4, 1, 0 }, RAIDER, 2)
        activate("me")
        Phases._prompt_action()
        assert.are.same({ action = "skill", skill_name = "Overrun" }, Bot.choose(State.pending_decision))
        local seen = tick_until(function()
            return State.units.foe == nil or State.units.foe.health <= 0
        end)
        assert.are.equal(1, count(seen, "action_select_skill_position"))
        assert.is_true(State.units.me.position[1] > 4)
        assert.are.equal(1, Bot._position_uses.player2["Overrun"])
    end)

    it("Overrun: nothing to pass over but its own -> not offered", function()
        card_unit("me", "player2", { 0, 1, 0 }, SHRIEKERS)
        card_unit("pal", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { -14, 1, 14 }, RAIDER)
        activate("me")
        assert.is_nil(Bot.point_skill_plan("me", "player2", "Overrun"))
        assert.is_false(has(words(menu("me")), "skill:Overrun"))
    end)

    it("Relocate: the Behemoth lands beside two enemies out of its charge reach", function()
        card_unit("me", "player2", { 0, 1, 0 }, BEHEMOTH)
        card_unit("f1", "player1", { 13, 1, 0 }, RAIDER)
        card_unit("f2", "player1", { 13, 1, 1.6 }, RAIDER)
        activate("me")
        Phases._prompt_action()
        local w = words(State.pending_decision)
        assert.is_false(has(w, "charge"), "fixture: no charge")
        assert.are.same({ action = "skill", skill_name = "Relocate" }, Bot.choose(State.pending_decision))
        tick_until(function()
            return State.units.f1.health < 12
        end)
        assert.are.equal(10, State.units.f1.health)
        assert.are.equal(10, State.units.f2.health)
    end)

    it("Relocate provokes: an engaged Normal never plans it; Hard does while the free hits are survivable", function()
        card_unit("me", "player2", { 0, 1, 0 }, BEHEMOTH)
        card_unit("weak", "player1", { 1.8, 1, 0 }, RAIDER)
        card_unit("f1", "player1", { 11, 1, 0 }, RAIDER)
        card_unit("f2", "player1", { 11, 1, 1.6 }, RAIDER)
        activate("me")
        assert.is_true(Engagement.is_engaged("me"), "fixture: engaged")
        assert.is_nil(Bot.point_skill_plan("me", "player2", "Relocate"))
        Bot.set_level("player2", "hard")
        Bot._level_hits.player2 = nil
        assert.is_not_nil(Bot.point_skill_plan("me", "player2", "Relocate"))
        assert.is_true((Bot._level_hits.player2 or {}).point_skill_retaliation >= 1, "the Hard canary")
        -- Lethal free hits: Hard refuses too.
        State.units.me.health = 1
        assert.is_nil(Bot.point_skill_plan("me", "player2", "Relocate"))
    end)

    it("Teleport (Umbral Cloak): never to a husk (a relic bearer), but to an attack with a bonus AP", function()
        husk("h1", { 10, 1, 10 })
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        EffectRegistry.equip_attachment("me", CLOAK)
        card_unit("foe", "player1", { 13, 1, -13 }, RAIDER, 4)
        activate("me")
        assert.is_nil(Bot.point_skill_plan("me", "player2", "Teleport"), "2 AP, a relic bearer: nothing")
        State.current_activation.ap = 3 -- SEEDED bonus AP (see the header)
        Phases._prompt_action()
        assert.are.same({ action = "skill", skill_name = "Teleport" }, Bot.choose(State.pending_decision))
        tick_until(function()
            return rim("me", "foe") <= Config.MELEE_RANGE
        end, 6)
        assert.is_true(rim("me", "foe") <= Config.MELEE_RANGE + 0.001, "in melee reach")
        assert.are.equal(1, State.current_activation.ap, "an attack left")
    end)

    -- S92 fix round, ruling M5-ctl-9 (MINOR-6): Easy forgets the point skills.
    it("Easy does not plan a point skill (FORGET_SKILLS; canary); Normal does", function()
        card_unit("me", "player2", { 0, 1, 0 }, SHRIEKERS)
        card_unit("foe", "player1", { 4, 1, 0 }, RAIDER, 2)
        activate("me")
        assert.is_true(has(words(menu("me")), "skill:Overrun"))
        Bot.set_level("player2", "easy")
        Bot._level_hits.player2 = nil
        assert.is_false(has(words(menu("me")), "skill:Overrun"))
        assert.is_true(((Bot._level_hits.player2 or {}).forget_point_skills or 0) >= 1, "the Easy canary")
    end)

    it("a refused skill point re-arms uncounted: the next point is sent, the tried one is never resent", function()
        card_unit("me", "player2", { 0, 1, 0 }, SHRIEKERS)
        card_unit("foe", "player1", { 4, 1, 0 }, RAIDER, 2)
        card_unit("rock", "player1", { -6, 1, -6 }, RAIDER)
        activate("me")
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        local plan = Bot._skill_plan
        assert.are.equal("Overrun", plan.skill_name)
        -- Dead on another unit: the door's stack refusal (an UNCOUNTED re-arm).
        table.insert(plan.points, 1, { -6, 1, -6 })
        stub(Phases, "skill_position_check", function()
            return true
        end)
        local seen = tick_until(function()
            return State.units.foe == nil or State.units.foe.health <= 0
        end, 10)
        assert.are.equal(2, count(seen, "action_select_skill_position"))
        assert.is_true(plan.tried_points[Bot._P.key({ -6, 1, -6 })])
    end)

    it("every skill point refused: back to the menu after them, the skill not offered again", function()
        card_unit("me", "player2", { 0, 1, 0 }, SHRIEKERS)
        card_unit("foe", "player1", { 4, 1, 0 }, RAIDER, 2)
        card_unit("r1", "player1", { -6, 1, -6 }, RAIDER)
        card_unit("r2", "player1", { -6, 1, 6 }, RAIDER)
        card_unit("r3", "player1", { 6, 1, -6 }, RAIDER)
        activate("me")
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        Bot._skill_plan.points = { { -6, 1, -6 }, { -6, 1, 6 }, { 6, 1, -6 } }
        stub(Phases, "skill_position_check", function()
            return true
        end)
        local seen = tick_until(function()
            local d = State.pending_decision
            return d ~= nil and d.type == "action_choose_action"
        end, 12)
        assert.are.equal(4, count(seen, "action_select_skill_position"), "three points, then the cancel")
        assert.are.equal(2, State.current_activation.ap, "nothing spent")
        assert.are_not.same({ action = "skill", skill_name = "Overrun" }, Bot.choose(State.pending_decision))
    end)

    it("a point prompt for another unit or skill gets the generic cancel", function()
        card_unit("me", "player2", { 0, 1, 0 }, SHRIEKERS)
        activate("me")
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
        Bot._skill_plan = { pk = "player2", unit_id = "other", skill_name = "Overrun", points = { { 1, 1, 1 } } }
        local d = {
            type = "action_select_skill_position",
            player_key = "player2",
            context = { unit_id = "me", skill_name = "Overrun" },
        }
        assert.are.equal("cancel", Bot.choose(d))
    end)
end)

-- =========================================================================
-- 4. Cost: one plan stays well under one tick
-- =========================================================================

describe("S92 bot -- the plans are bounded", function()
    it("a crowded board: every planner within the check budget (and under the runaway time cap)", function()
        for i = 1, 3 do
            husk("h" .. i, { -8 + 8 * (i - 1), 1, 0 })
        end
        local n = 0
        for x = -12, 12, 6 do
            for _, z in ipairs({ -9, 9 }) do
                n = n + 1
                card_unit("e" .. n, "player1", { x, 1, z + 1.7 }, RAIDER, 5)
                n = n + 1
                card_unit("o" .. n, "player2", { x + 1.7, 1, z }, (n % 4 == 0) and SHRIEKERS or RAIDER)
            end
        end
        card_unit("me", "player2", { 0, 1, -4 }, BEHEMOTH)
        card_unit("fly", "player2", { 0, 1, 4 }, SHRIEKERS)
        Engagement.update()
        State.players.player2.hand = { CHEAP_UNIT }
        activate("me")
        local worst = 0
        for name in pairs(Bot.POSITION_CASTS) do
            -- One card in hand at a time: each planner measured on its own,
            -- best of three (a wall-clock spike is not the planner's cost).
            State.players.player2.hand = { name, CHEAP_UNIT }
            local best_ms, lp = math.huge, nil
            for _ = 1, 3 do
                Bot._P.cache = nil
                Bot._last_position_plan = nil
                -- S122: a full collection first -- late in a full (shuffled)
                -- busted run the heap is large and a collection cycle landing
                -- inside the timed call read as the planner's cost (measured
                -- worst 184-190 ms alone, both before and after the S121
                -- engine change; the flake was the heap, not the plan).
                collectgarbage("collect")
                Bot.position_cast_plan("player2", "me", name)
                lp = Bot._last_position_plan
                best_ms = math.min(best_ms, lp.ms)
            end
            assert.are.equal(name, lp.name)
            assert.is_true(lp.checks <= Bot.POSITION_CHECK_BUDGET + 1, name .. ": " .. lp.checks .. " checks")
            assert.is_true(best_ms < TIME_CAP_MS, name .. ": " .. string.format("%.1f", best_ms) .. " ms")
            worst = math.max(worst, best_ms)
        end
        for _, pair in ipairs({ { "me", "Relocate" }, { "fly", "Overrun" } }) do
            local ms = math.huge
            for _ = 1, 3 do
                collectgarbage("collect")
                local t0 = os.clock()
                Bot.point_skill_plan(pair[1], "player2", pair[2])
                ms = math.min(ms, (os.clock() - t0) * 1000)
            end
            assert.is_true(ms < TIME_CAP_MS, pair[2] .. ": " .. string.format("%.1f", ms) .. " ms")
            worst = math.max(worst, ms)
        end
        -- Reported by the build (busted --verbose prints nothing; the number
        -- is recorded in the stage report).
        assert.is_true(worst < TIME_CAP_MS)
    end)
end)

-- =========================================================================
-- 5. S92 fix round (independent review: MAJOR-1, MINOR-1..7)
-- =========================================================================

---A square terrain region centred at (cx, cz), half-width `h`.
local function square_region(guid, cx, cz, h, kind)
    local poly = { { cx - h, cz - h }, { cx + h, cz - h }, { cx + h, cz + h }, { cx - h, cz + h } }
    Terrain.register_terrain({
        guid = guid,
        card_name = "Test Block " .. guid,
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = { { kind = kind or "tall", polygon = poly } },
        skills = {},
    })
end

local function breach_plan()
    Bot._P.cache = nil
    return Bot.position_cast_plan("player2", "me", "Dimension Breach")
end

local function inches(a, b)
    return Movement.to_inches(Movement.distance(a, b))
end

describe("S92 fix round -- Dimension Breach's own room checks (MAJOR-1, MINOR-4, W25/W28)", function()
    local function breach_board()
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        State.players.player2.hand = { "Dimension Breach", CHEAP_UNIT }
        activate("me")
    end
    local r = Bot.DEPLOY_SAFE_RADIUS

    -- Each obstacle sits on the ring's -x side: the plan's tie order (x
    -- ascending) would pick exactly those points without the check.
    it("never a point on another unit's base", function()
        breach_board()
        card_unit("rock", "player2", { -2.6, 1, 0 }, RAIDER)
        local plan = breach_plan()
        assert.is_not_nil(plan)
        for _, p in ipairs(plan.points) do
            assert.is_true(inches(p, State.units.rock.position) >= r + 0.75 - 0.001)
        end
    end)

    it("never a point inside a tall region", function()
        breach_board()
        square_region("blk", -2.3, 0, 0.5, "tall")
        assert.is_true((Terrain.circle_overlaps_region({ -2, 1, 0 }, r, { tall = true })), "fixture: on the ring")
        local plan = breach_plan()
        assert.is_not_nil(plan)
        for _, p in ipairs(plan.points) do
            assert.is_false((Terrain.circle_overlaps_region(p, r, { tall = true, short = true })))
        end
    end)

    it("never a point an enemy engages", function()
        breach_board()
        card_unit("foe", "player1", { -4.2, 1, 0 }, RAIDER)
        local plan = breach_plan()
        assert.is_not_nil(plan)
        for _, p in ipairs(plan.points) do
            assert.is_false(Movement.is_within_position("foe", p, Config.ENGAGEMENT_RANGE, r))
        end
    end)

    for _, R in ipairs({ 0.5, 2.0 }) do
        it("the card's REAL base radius (" .. R .. "): off the husk's base, rim within claim range", function()
            breach_board()
            local orig = Bridge.get_base_radius
            stub(Bridge, "get_base_radius", function(guid)
                if guid == "sg1" then
                    return R
                end
                return orig(guid)
            end)
            stub(_G, "getAllObjects", function()
                return {
                    {
                        type = "Figurine",
                        getGUID = function()
                            return "sg1"
                        end,
                        getName = function()
                            return CHEAP_UNIT .. " 2"
                        end,
                    },
                }
            end)
            assert.are.equal(R, Bot._P.card_radius(CHEAP_UNIT))
            local plan = breach_plan()
            assert.is_not_nil(plan)
            local h = State.husks.h1
            local hphys = Movement.base_radius_of(h, 0.4)
            for _, p in ipairs(plan.points) do
                local d = inches(p, h.position)
                assert.is_true(d >= hphys + R - 0.001, "off the husk's physical base")
                assert.is_true(d - R - 0.4 <= Config.HUSK_CLAIM_RANGE, "rim within claim range")
            end
        end)
    end

    it("a husk whose physical base is too wide to claim beside: no point at all", function()
        breach_board()
        -- 1.5" physical husk base: the ring outside it leaves the deployed rim
        -- 1.2" from the 0.4" claim circle -- past HUSK_CLAIM_RANGE everywhere.
        local orig = Bridge.get_base_radius
        stub(Bridge, "get_base_radius", function(guid)
            if guid == "g_h1" then
                return 1.5
            end
            return orig(guid)
        end)
        assert.is_nil(breach_plan())
    end)

    it("deploys the COSTLIEST affordable unit, and that card is the one answered", function()
        husk("h1", { 8, 1, 8 })
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        State.players.player2.hand = { "Dimension Breach", CHEAP_UNIT, RAIDER }
        activate("me")
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(RAIDER, Bot._cast_plan.point_plan.card_pick)
        local d = State.pending_decision
        assert.are.equal("action_select_spell_slot_card_name", d.type)
        assert.are.same({ card_name = RAIDER }, Bot.choose(d))
        tick_until(function()
            return State.current_activation.spell_played
        end)
        local raiders = 0
        for _, u in pairs(State.units) do
            if u.owner == "player2" and u.card_name == RAIDER then
                raiders = raiders + 1
            end
        end
        assert.are.equal(2, raiders, "the Raider was deployed")
    end)
end)

describe("S92 fix round -- Telekinesis (MINOR-2, MINOR-3, W5, W10, W24)", function()
    it("an UNEXHAUSTED claimant is not worth the card", function()
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 1.5, 1, 0 }, RAIDER)
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        assert.is_true(Endgame.can_claim_relic("foe", "h1").valid)
        assert.is_nil(Bot.position_cast_plan("player2", "me", "Telekinesis"))
        State.units.foe.exhausted = true
        Bot._P.cache = nil
        assert.is_not_nil(Bot.position_cast_plan("player2", "me", "Telekinesis"))
    end)

    it("the MOST VALUABLE exhausted claimant, not the first by id", function()
        husk("h1", { -6, 1, 0 })
        husk("h2", { 6, 1, 0 })
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("a_cheap", "player1", { -4.5, 1, 0 }, CHEAP_UNIT)
        card_unit("z_big", "player1", { 4.5, 1, 0 }, RAIDER)
        State.units.a_cheap.exhausted = true
        State.units.z_big.exhausted = true
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        assert.is_true(Bot._P.unit_value("z_big", "player2") > Bot._P.unit_value("a_cheap", "player2"))
        local plan = Bot.position_cast_plan("player2", "me", "Telekinesis")
        assert.are.equal("z_big", plan.unit_pick)
    end)

    it("the drop point is outside EVERY husk's claim range for that enemy", function()
        -- The claim is at h2 (the LAST husk by id); h1 sits where the points
        -- farthest from h2 fall.
        husk("h2", { 0, 1, 0 })
        husk("h1", { 6.6, 1, 0.9 })
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("foe", "player1", { 1.5, 1, 0 }, RAIDER)
        State.units.foe.exhausted = true
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        local plan = Bot.position_cast_plan("player2", "me", "Telekinesis")
        assert.are.equal("foe", plan.unit_pick)
        for _, p in ipairs(plan.points) do
            for _, hid in ipairs({ "h1", "h2" }) do
                assert.is_true(inches(p, State.husks[hid].position) - 0.75 - 0.4 > Config.HUSK_CLAIM_RANGE, hid)
            end
        end
    end)

    it("the drop point never engages one of the bot's weak units", function()
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("foe", "player1", { 1.5, 1, 0 }, RAIDER)
        State.units.foe.exhausted = true
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        local best = Bot.position_cast_plan("player2", "me", "Telekinesis").points[1]
        -- A 1-HP own unit 1.6" past the best point (rim 0.1": engaged there),
        -- on the side away from the husk.
        local dx, dz = best[1] - 0, best[3] - 0
        local len = math.sqrt(dx * dx + dz * dz)
        card_unit("frail", "player2", { best[1] + 1.6 * dx / len, 1, best[3] + 1.6 * dz / len }, RAIDER, 1)
        assert.is_true(Movement.is_within_position("frail", best, Config.ENGAGEMENT_RANGE, 0.75), "fixture")
        Bot._P.cache = nil
        local plan = Bot.position_cast_plan("player2", "me", "Telekinesis")
        assert.is_not_nil(plan)
        for _, p in ipairs(plan.points) do
            assert.is_false(Movement.is_within_position("frail", p, Config.ENGAGEMENT_RANGE, 0.75))
        end
    end)

    it("onto a husk: never a unit that walks there itself this round", function()
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        assert.is_falsy(State.units.pal.exhausted)
        assert.is_nil(Bot.position_cast_plan("player2", "me", "Telekinesis"), "pal has not activated: it walks")
        State.units.pal.exhausted = true
        Bot._P.cache = nil
        assert.is_not_nil(Bot.position_cast_plan("player2", "me", "Telekinesis"))
    end)

    it("onto a husk: never the active unit when it can walk there (W24)", function()
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        assert.is_true(State.units.me.exhausted == true, "fixture: activation exhausts at once")
        assert.is_nil(Bot.position_cast_plan("player2", "me", "Telekinesis"))
    end)

    it("onto a husk: never a husk an enemy stands in claim range of (claim rule 5)", function()
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { -1.5, 1, 0 }, RAIDER)
        State.units.pal.exhausted = true
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        local plan = Bot.position_cast_plan("player2", "me", "Telekinesis")
        assert.is_true(plan == nil or plan.unit_pick ~= "pal")
        State.units.foe.position = { -12, 1, 12 }
        Bot._P.cache = nil
        assert.are.equal("pal", Bot.position_cast_plan("player2", "me", "Telekinesis").unit_pick)
    end)

    it("onto a husk: never into an enemy's engagement (W5)", function()
        -- The ring points nearest pal (the plan's best) are the ones the
        -- enemy engages; it is out of the husk's claim range itself.
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("pal", "player2", { -4.5, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { -1.9, 1, 2.3 }, RAIDER)
        assert.is_true(Movement.is_within_position("foe", { -1.65, 1, 0 }, Config.ENGAGEMENT_RANGE, 0.75), "fixture")
        State.units.pal.exhausted = true
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        local plan = Bot.position_cast_plan("player2", "me", "Telekinesis")
        assert.are.equal("pal", plan.unit_pick)
        for _, p in ipairs(plan.points) do
            assert.is_false(Movement.is_within_position("foe", p, Config.ENGAGEMENT_RANGE, 0.75))
        end
    end)

    it("the live context.check re-judges every planned point (W10)", function()
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 1.5, 1, 0 }, RAIDER)
        State.units.foe.exhausted = true
        State.players.player2.hand = { "Telekinesis" }
        activate("me")
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick()) -- the menu
        assert.are.equal("acted", Bot.tick()) -- the unit slot
        local d = State.pending_decision
        assert.are.equal("action_select_spell_slot_position", d.type)
        local first = Bot._cast_plan.point_plan.points[1]
        -- A unit lands on the first planned point after planning.
        card_unit("late", "player1", { first[1], 1, first[3] }, RAIDER)
        local offered = 0
        for _, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.destination then
                offered = offered + 1
                assert.are_not.equal(Bot._P.key(first), Bot._P.key(a.value.destination))
            end
        end
        assert.is_true(offered >= 1, "the other points are still offered")
    end)
end)

describe("S92 fix round -- point skills (MINOR-1, MINOR-5, W27, W26)", function()
    it("a Hard unit holding a contested husk never leaves it by a point skill; Normal may", function()
        husk("h1", { 1.5, 1, 0 })
        card_unit("me", "player2", { 0, 1, 0 }, BEHEMOTH)
        card_unit("c", "player1", { 6, 1, 0 }, RAIDER)
        card_unit("f1", "player1", { 0, 1, 11 }, RAIDER)
        card_unit("f2", "player1", { 1.6, 1, 11 }, RAIDER)
        activate("me")
        assert.is_true(Bot._H.holding("me"), "fixture: a contested holder")
        assert.is_not_nil(Bot.point_skill_plan("me", "player2", "Relocate"))
        Bot.set_level("player2", "hard")
        Bot._level_hits.player2 = nil
        assert.is_nil(Bot.point_skill_plan("me", "player2", "Relocate"))
        assert.is_true(((Bot._level_hits.player2 or {}).point_skill_hold or 0) >= 1)
    end)

    it("Overrun is a MOVE: an engaged Normal unit never plans it (W27)", function()
        card_unit("me", "player2", { 0, 1, 0 }, SHRIEKERS)
        card_unit("adj", "player1", { 0, 1, 1.6 }, RAIDER)
        card_unit("foe", "player1", { 4, 1, 0 }, RAIDER, 2)
        activate("me")
        assert.is_true(Engagement.is_engaged("me"), "fixture: engaged")
        assert.is_nil(Bot.point_skill_plan("me", "player2", "Overrun"))
    end)

    it("Overrun never ends more than 2 inches farther from the goal (W26)", function()
        husk("h1", { -3, 1, 0 })
        card_unit("me", "player2", { 0, 1, 0 }, SHRIEKERS)
        card_unit("foe", "player1", { 4, 1, 0 }, RAIDER, 2)
        activate("me")
        assert.are.equal("husk", Bot.move_goal("me").kind, "fixture: the husk is the goal")
        assert.is_nil(Bot.point_skill_plan("me", "player2", "Overrun"))
    end)

    -- SEEDED (see the header): a relic-free Raider given Relocate and SPD 3.
    local function relocate_husk_board()
        husk("h1", { 0, 1, 0 })
        card_unit("me", "player2", { -9, 1, 0 }, RAIDER, nil, { "Relocate" })
        State.units.me.stats.spd = 3
        card_unit("far", "player1", { 13, 1, 13 }, RAIDER)
        activate("me")
    end

    it("point_husk: a Relocate onto the husk that blasts no own unit (W12)", function()
        relocate_husk_board()
        card_unit("pal", "player2", { -3.0, 1, 0 }, RAIDER)
        local plan = Bot.point_skill_plan("me", "player2", "Relocate")
        assert.is_not_nil(plan)
        assert.are.equal("onto husk", plan.why)
        for _, p in ipairs(plan.points) do
            local _, _, dest = Phases.skill_position_check("me", "Relocate", p)
            assert.is_false(Movement.is_within_position("pal", dest, Bot.RELOCATE_NEARBY_INCHES, 0.75))
        end
    end)

    it("point_husk: never onto a husk an enemy stands in claim range of (claim rule 5)", function()
        relocate_husk_board()
        assert.are.equal("onto husk", Bot.point_skill_plan("me", "player2", "Relocate").why)
        card_unit("c", "player1", { 1.5, 1, 0 }, RAIDER)
        local plan = Bot.point_skill_plan("me", "player2", "Relocate")
        assert.is_true(plan == nil or plan.why ~= "onto husk")
    end)
end)

describe("S92 fix round -- Trample Through (W13, W3), fallbacks (W11), counters", function()
    it("Trample never ends more than 2 inches farther from the ally's goal (W13)", function()
        husk("h1", { -2.5, 1, 0 })
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 3, 1, 0 }, RAIDER, 3)
        State.players.player2.hand = { "Trample Through" }
        activate("me")
        assert.are.equal("husk", Bot.move_goal("me").kind, "fixture: the husk is the goal")
        assert.is_nil(Bot.position_cast_plan("player2", "me", "Trample Through"))
    end)

    -- The bot's pass-over prediction against the resolver's real damage, a
    -- bystander 1.2 and 1.7 inches off the line. AMENDED S288 (December 2026
    -- FAQ p32, TRAMPLE THROUGH: the whole base of the shifting unit counts):
    -- the resolver's test is the swept base (both 0.75in radii: 1.5in), no
    -- longer a 0.5in centre margin, so the offsets moved from 0.45 / 0.62.
    for _, off in ipairs({ 1.2, 1.7 }) do
        it("the trample prediction is the resolver's (bystander " .. off .. " off the line)", function()
            card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("foe", "player1", { 4, 1, 0 }, RAIDER, 3)
            card_unit("by", "player1", { 2, 1, off }, RAIDER)
            State.players.player2.hand = { "Trample Through" }
            activate("me")
            local plan = Bot.position_cast_plan("player2", "me", "Trample Through")
            local predicted = false
            for _, id in ipairs(Bot._P.trample_passed("me", { 0, 1, 0 }, plan.points[1])) do
                predicted = predicted or id == "by"
            end
            Phases._prompt_action()
            tick_until(function()
                return State.current_activation.spell_played
            end)
            assert.are.equal(predicted, State.units.by.health < 12, "prediction vs resolver")
            assert.are.equal(off < 1.5, predicted)
        end)
    end

    it("a plan keeps fallback points and the prompt offers more than one (W11)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER, 5)
        State.players.player2.hand = { "Cataclysmic Blast" }
        activate("me")
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        assert.is_true(#Bot._cast_plan.point_plan.points >= 2)
        local n = 0
        for _, a in ipairs(Bot.decision_answers(State.pending_decision)) do
            if type(a.value) == "table" and a.value.destination then
                n = n + 1
            end
        end
        assert.is_true(n >= 2, "fallback points offered")
    end)

    it("the harness counters: sent once, and resolved once the cast is played", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER, 5)
        State.players.player2.hand = { "Cataclysmic Blast" }
        Bot._position_uses.player2 = nil
        Bot._position_resolved.player2 = nil
        activate("me")
        Phases._prompt_action()
        tick_until(function()
            return State.current_activation.spell_played
        end)
        assert.are.equal(1, Bot._position_uses.player2["Cataclysmic Blast"])
        assert.are.equal(1, Bot._position_resolved.player2["Cataclysmic Blast"])
    end)

    it("a cast whose every point is refused is sent but never resolved", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER, 5)
        State.players.player2.hand = { "Cataclysmic Blast" }
        Bot._position_uses.player2 = nil
        Bot._position_resolved.player2 = nil
        activate("me")
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        Bot._cast_plan.point_plan.points = { { 40, 1, 0 } }
        stub(Phases, "spell_position_check", function()
            return true
        end)
        tick_until(function()
            local d = State.pending_decision
            return d ~= nil and d.type == "action_choose_action"
        end, 8)
        assert.are.equal(1, Bot._position_uses.player2["Cataclysmic Blast"])
        assert.is_nil((Bot._position_resolved.player2 or {})["Cataclysmic Blast"])
    end)
end)

describe("S92 fix round -- the whole menu decision is bounded", function()
    it(
        "five position cards in hand on a crowded board: the decision budget holds (and the runaway time cap)",
        function()
            for i = 1, 3 do
                husk("h" .. i, { -8 + 8 * (i - 1), 1, 0 })
            end
            local n = 0
            for x = -12, 12, 6 do
                for _, z in ipairs({ -9, 9 }) do
                    n = n + 1
                    card_unit("e" .. n, "player1", { x, 1, z + 1.7 }, RAIDER, 5)
                    State.units["e" .. n].exhausted = true
                    n = n + 1
                    card_unit("o" .. n, "player2", { x + 1.7, 1, z }, RAIDER)
                end
            end
            card_unit("me", "player2", { 0, 1, -4 }, RAIDER)
            Engagement.update()
            State.players.player2.hand = {
                "Cataclysmic Blast",
                "Telekinesis",
                "Trample Through",
                "Dimension Breach",
                "Answer the Call",
                CHEAP_UNIT,
            }
            State.players.player2.echo = 40
            activate("me")
            -- Best of three (a wall-clock spike is not the decision's cost).
            local ms = math.huge
            for _ = 1, 3 do
                Bot._P.cache = nil
                collectgarbage("collect")
                local t0 = os.clock()
                Bot.decision_answers(menu("me"))
                ms = math.min(ms, (os.clock() - t0) * 1000)
            end
            assert.is_true(ms < TIME_CAP_MS, string.format("menu %.1f ms", ms))
            assert.is_true((Bot._P.cache.checks or 0) <= Bot.POSITION_DECISION_CHECKS + Bot.POSITION_CHECK_BUDGET)
        end
    )
end)

describe("S92 fix round -- the per-decision plan cap", function()
    it("only the cheapest POSITION_PLANS_PER_DECISION untried position cards are planned", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER, 5)
        State.players.player2.hand =
            { "Cataclysmic Blast", "Telekinesis", "Trample Through", "Answer the Call", CHEAP_UNIT }
        activate("me")
        assert.are.equal(2, Bot.POSITION_PLANS_PER_DECISION)
        -- Answer the Call (2) and Telekinesis (3) take the two turns; the
        -- Blast (4) is not planned this decision although it has a plan.
        assert.is_nil(Bot.position_cast_plan("player2", "me", "Cataclysmic Blast"))
        local rank = Bot._P.cache.rank
        assert.are.equal(1, rank["Answer the Call"])
        assert.are.equal(2, rank["Telekinesis"])
        -- Both tried at this AP: the next decision plans the next ones.
        local act = State.current_activation
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
        Bot._tried.names["spell:Answer the Call@" .. tostring(act.ap)] = true
        Bot._tried.names["spell:Telekinesis@" .. tostring(act.ap)] = true
        Bot._P.cache = nil
        assert.is_not_nil(Bot.position_cast_plan("player2", "me", "Cataclysmic Blast"))
    end)
end)

-- S92 verifier (MINOR-1): a planned position cast PAID by Catalyst or Soul
-- Sacrifice. The before_each above ends with Bot.stop() (an undriven bot is
-- never offered either payment), so these drive the seat explicitly.
describe("S92 verifier -- a driven position cast paid by Catalyst / Soul Sacrifice", function()
    before_each(function()
        State.set_bot_driving(true)
    end)
    after_each(function()
        State.set_bot_driving(false)
    end)

    local function blast_done()
        return State.current_activation.spell_played
            and State.pending_decision ~= nil
            and State.pending_decision.type == "action_choose_action"
    end

    it("echo 2 + an idle Liastrum Accumulator beside the caster: route catalyst, the blast resolves", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("acc", "player2", { -7.5, 1, -10 }, "Liastrum Accumulator")
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER, 5)
        card_unit("b", "player1", { 6.6, 1, 5 }, RAIDER, 5)
        State.players.player2.hand = { "Cataclysmic Blast" }
        State.players.player2.echo = 2
        activate("me")
        assert.are.equal("catalyst", Bot._cast_route("player2", "me", 4, 2, Bot.echo_reserve("player2")))
        local entry = nil
        for _, e in ipairs(Bot.castable_spells("player2", "me")) do
            if e.card_name == "Cataclysmic Blast" then
                entry = e
            end
        end
        assert.is_not_nil(entry, "castable")
        assert.is_not_nil(entry.point_plan, "castable WITH a plan")
        Phases._prompt_action()
        local seen = tick_until(blast_done)
        assert.are.equal("action_choose_action", seen[1])
        assert.are.equal(1, count(seen, "action_select_spell_slot_position"))
        -- S134 (engine S132): July 2026 FAQ p17, CATACLISMIC BLAST: "who decides
        -- the order in which the damage is dealt to each unit? A: The player who
        -- played the spell." Two units in the blast: the caster picks the next
        -- one (action_select_spell_target, compelled), once -- the last is dealt
        -- unasked. The bot's pick is a listed unit (both die, below).
        assert.are.same({
            "action_choose_action",
            "action_select_spell_slot_position",
            "catalyst",
            "action_select_spell_target",
        }, seen)
        assert.is_true(State.units.acc.exhausted == true, "the Accumulator paid")
        assert.are.equal(0, State.players.player2.echo)
        assert.is_true(State.units.a == nil or State.units.a.health <= 0, "a died")
        assert.is_true(State.units.b == nil or State.units.b.health <= 0, "b died")
        assert.are.equal(1, Bot._position_resolved.player2["Cataclysmic Blast"])
    end)

    it("Griza active, echo 0: route sacrifice, she pays 4 health and the blast resolves", function()
        card_unit("griza", "player2", { -10, 1, -10 }, "Griza, Lingering Wound")
        card_unit("a", "player1", { 5, 1, 5 }, RAIDER, 5)
        card_unit("b", "player1", { 6.6, 1, 5 }, RAIDER, 5)
        State.players.player2.hand = { "Cataclysmic Blast" }
        State.players.player2.echo = 0
        activate("griza")
        assert.are.equal("sacrifice", Bot._cast_route("player2", "griza", 4, 0, Bot.echo_reserve("player2")))
        local entry = nil
        for _, e in ipairs(Bot.castable_spells("player2", "griza")) do
            if e.card_name == "Cataclysmic Blast" then
                entry = e
            end
        end
        assert.is_not_nil(entry, "castable")
        assert.is_not_nil(entry.point_plan, "castable WITH a plan")
        Phases._prompt_action()
        local seen = tick_until(blast_done)
        assert.are.equal("action_choose_action", seen[1])
        assert.are.equal(1, count(seen, "action_select_spell_slot_position"))
        -- S134 (engine S132): July 2026 FAQ p17, CATACLISMIC BLAST: "who decides
        -- the order in which the damage is dealt to each unit? A: The player who
        -- played the spell." Two units in the blast: the caster picks the next
        -- one (action_select_spell_target, compelled), once -- the last is dealt
        -- unasked. The bot's pick is a listed unit (both die, below).
        assert.are.same({
            "action_choose_action",
            "action_select_spell_slot_position",
            "soul_sacrifice",
            "action_select_spell_target",
        }, seen)
        assert.are.equal(14 - 4, State.units.griza.health)
        assert.are.equal(0, State.players.player2.echo)
        assert.is_true(State.units.a == nil or State.units.a.health <= 0, "a died")
        assert.is_true(State.units.b == nil or State.units.b.health <= 0, "b died")
        assert.are.equal(1, Bot._position_resolved.player2["Cataclysmic Blast"])
    end)
end)

-- S92 verifier (MINOR-3): the free slot's bounds envelope is pinned in
-- ABSOLUTE terms. The agreement grid above cannot see an edge that moves --
-- check and door share Phases._spell_position_status, so both move with it.
describe("S92 verifier -- the free-slot bounds envelope edge (bounds +/- the tolerance)", function()
    it("Cataclysmic Blast: just inside the tolerance is accepted, just past it refused, on every side", function()
        local bb = Config.BATTLEFIELD_BOUNDS
        local tol = Config.PLACEMENT_AUTOCORRECT_TOLERANCE
        assert.are.same({ min_x = -15, max_x = 15, min_z = -15, max_z = 15 }, bb, "fixture drift: bounds")
        assert.are.equal(0.5, tol, "fixture drift: tolerance")
        local eps = 0.05
        local sides = {
            { "min_x", { bb.min_x - tol + eps, 1, 0 }, { bb.min_x - tol - eps, 1, 0 } },
            { "max_x", { bb.max_x + tol - eps, 1, 0 }, { bb.max_x + tol + eps, 1, 0 } },
            { "min_z", { 0, 1, bb.min_z - tol + eps }, { 0, 1, bb.min_z - tol - eps } },
            { "max_z", { 0, 1, bb.max_z + tol - eps }, { 0, 1, bb.max_z + tol + eps } },
        }
        local board = function()
            card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        end
        for _, s in ipairs(sides) do
            local ok_in, acc_in = spell_probe("Cataclysmic Blast", board, {}, s[2])
            assert.is_true(ok_in, s[1] .. ": check refuses a point inside the tolerance")
            assert.is_true(acc_in, s[1] .. ": the door refuses a point inside the tolerance")
            local ok_out, acc_out = spell_probe("Cataclysmic Blast", board, {}, s[3])
            assert.is_false(ok_out, s[1] .. ": check accepts a point past the tolerance")
            assert.is_false(acc_out, s[1] .. ": the door accepts a point past the tolerance")
        end
    end)
end)
