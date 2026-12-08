-- S92 (Stage 3 milestone 5, stage 3b): the bot pays casts with Soul Sacrifice
-- and Catalyst, answers Soul Tethering, the optional "may" prompts, and
-- notices a new attention signal.
--
-- Rulings (session owner, M5 ledger):
--   M5-ctl-3  the engine's `State.is_bot` early-returns for the optional
--             prompts are gone; the bot answers through the normal pending
--             decision (Bot.tick), never a silent hook.
--   M5-ctl-4  Normal and Hard get every new choice; Easy answers a new "may"
--             only on its MAY_P coin (Bot.noise) -- except Persist.
--   M5-ctl-5  Persist is ALWAYS accepted, at every level.
--   M5-ctl-6  Salvage and Demand Confession are no longer wasted casts.
--   M5-ctl-2  a new attention prints one "[Bot]" line; the bot keeps playing.
--
-- Every fixture is a REAL CARD_DB row. Each example names what it catches.
--
-- Fix round (independent review): M-1 (a bot paying a swift / inside a window
-- is never prompted), m-1 boundary cover, m-2 (Spell Immunity reads the
-- caster), m-3 (M5-ctl-10: an undriven bot seat keeps the old behaviour),
-- m-4 (the kill read), m-5 (a bot's Necrophage / Convoke is queued only when
-- it would pick). The review's mutations W16 and W22 are EQUIVALENT mutants
-- (ruled by the reviewer: no input tells them apart), so they have no example.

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
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.convoke")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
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

local GRIZA = "Griza, Lingering Wound" -- seeker, 14 HP: Soul Sacrifice
local ACC = "Liastrum Accumulator" -- basic: Catalyst 2, Spell Focus 1
local RAIDER = "Boneclaw Raider" -- 12 HP, POW 4
local HEAL = "Healing Light" -- channel 2, an ally recovers 5
local BOAR = "Cursehost Boar" -- unit, 2 echo
local SENTRIES = "Gilded Sentries" -- elite, Sentinel 1
local SCOURGE = "Expiatrine Scourge" -- attachment: Penance 2
local DEAD = "Dead-at-Arms" -- basic Fallen, Persist 1, Swarm 1
local KINSHIP = "Disgraced Kinship" -- basic Fallen, Onslaught 1
local SHADE = "Umberland Shade" -- basic Fallen, Flying 1, Phasing 1
local CORPSE = "Stitched Corpse" -- basic Fallen, Clumsy, Resistance, Swarm 2

local saved = {}
local said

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
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

local function ptype()
    return State.pending_decision and State.pending_decision.type
end

---Tick the real loop until `pred()` or `n` ticks.
local function tick_until(pred, n)
    for _ = 1, n or 20 do
        if pred() then
            return true
        end
        Bot._cooldown = 0
        Bot.tick()
    end
    return pred()
end

---The bot's first answer value for a decision table.
local function first(d)
    local a = Bot.decision_answers(d)[1]
    return a and a.value
end

local function said_with(fragment)
    local n = 0
    for _, l in ipairs(said) do
        if l:find(fragment, 1, true) then
            n = n + 1
        end
    end
    return n
end

local saved_pace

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
    Phases._move_continuation = nil
    Phases._reactive_chargers = {}
    Flow._record = nil
    State.current_phase = "action"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player1 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    Bot._levels = {}
    Bot._level_hits = {}
    Bot._answer_counts = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    -- The specs drive Bot.tick by hand (the loop is parked), so the engine is
    -- told the bot seats are driven (M5-ctl-10) -- an undriven example says so.
    State.set_bot_driving(true)
    saved_pace = Bot.PACE_TICKS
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
    stub(Phases, "_prompt_action", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.set_bot_driving(false)
    Bot.PACE_TICKS = saved_pace
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
-- B. Payments
-- =========================================================================

---Griza (the bot, player1) active; a damaged ally a1; an enemy far away.
local function griza_board(opts)
    opts = opts or {}
    card_unit("griza", "player1", { 0, 1, 0 }, GRIZA, opts.griza_health)
    card_unit("a1", "player1", { 10, 1, 10 }, RAIDER, 4)
    card_unit("p2u", "player2", opts.enemy_pos or { -20, 1, -20 }, RAIDER)
    State.players.player1.echo = opts.echo or 0
    activate("griza")
    hand("player1", HEAL)
end

local function castable(pk, uid, name)
    for _, s in ipairs(Bot.castable_spells(pk, uid)) do
        if s.card_name == name then
            return true
        end
    end
    return false
end

describe("S92 B -- Soul Sacrifice for the bot", function()
    it("B1. Normal: a cast echo cannot pay is castable when the sacrifice is safe", function()
        griza_board({ echo = 0 })
        -- catches: _castable still echo-only (the route widening reverted)
        assert.is_true(castable("player1", "griza", HEAL))
        assert.are.equal("sacrifice", Bot._cast_route("player1", "griza", 2, 0, 0))
    end)

    it("B2. Hard gets the same; Easy pays echo only (and says so on the canary)", function()
        griza_board({ echo = 0 })
        Bot.set_level("player1", "hard")
        assert.is_true(castable("player1", "griza", HEAL))
        Bot.set_level("player1", "easy")
        -- catches: Easy widened too (M5-ctl-4), or the Easy branch off the canary
        assert.is_false(castable("player1", "griza", HEAL))
        assert.is_true((Bot._level_hits.player1 or {}).pay_route > 0)
    end)

    it("B3. never below the margin: health - cost < 2 is not castable", function()
        griza_board({ echo = 0, griza_health = 3 })
        -- catches: SACRIFICE_MARGIN ignored (3 - 2 = 1 left)
        assert.is_false(castable("player1", "griza", HEAL))
        assert.is_nil(Bot._cast_route("player1", "griza", 2, 0, 0))
    end)

    it("B4. never under a lethal engaged threat", function()
        -- Griza 7: 5 left after the cost; an engaged Raider hits for 4 -> safe.
        griza_board({ echo = 0, griza_health = 7, enemy_pos = { 1.6, 1, 0 } })
        assert.is_true(Engagement.is_engaged("griza"))
        assert.is_true(Bot._M5.sacrifice_safe("griza", 2))
        -- 6: 4 left, the Raider's 4 is lethal.
        State.units.griza.health = 6
        -- catches: the engaged-threat clause dropped
        assert.is_false(Bot._M5.sacrifice_safe("griza", 2))
        assert.is_false(castable("player1", "griza", HEAL))
    end)

    it("B5. the real loop: the prompt is raised at the bot seat and the bot sacrifices", function()
        griza_board({ echo = 0 })
        local got = {}
        Spells.play_spell("player1", HEAL, { "a1" }, function(r)
            table.insert(got, r)
        end)
        -- catches: the engine's bot gate back (no prompt at a bot seat)
        assert.are.equal("soul_sacrifice", ptype())
        assert.is_true(tick_until(function()
            return #got > 0
        end))
        assert.is_true(got[1].valid)
        assert.are.equal(12, State.units.griza.health)
        assert.are.equal(0, State.players.player1.echo)
        assert.are.equal(1, Bot._answer_counts.soul_sacrifice)
    end)

    it("B6. echo covers the cast and keeps the reserve: the bot declines (pays echo)", function()
        griza_board({ echo = 5 })
        local got = {}
        Spells.play_spell("player1", HEAL, { "a1" }, function(r)
            table.insert(got, r)
        end)
        assert.are.equal("soul_sacrifice", ptype())
        tick_until(function()
            return #got > 0
        end)
        -- catches: an always-sacrifice answer
        assert.are.equal(14, State.units.griza.health)
        assert.are.equal(3, State.players.player1.echo)
    end)

    it("B7. paying echo would break the deploy reserve: the bot sacrifices instead", function()
        griza_board({ echo = 3 })
        hand("player1", BOAR) -- the reserve: 2 echo for the Boar
        assert.are.equal(2, Bot.echo_reserve("player1"))
        local got = {}
        Spells.play_spell("player1", HEAL, { "a1" }, function(r)
            table.insert(got, r)
        end)
        tick_until(function()
            return #got > 0
        end)
        -- catches: the deploy-reserve clause of the answer dropped
        assert.are.equal(12, State.units.griza.health)
        assert.are.equal(3, State.players.player1.echo)
    end)

    it("B8. a swift pays echo whenever echo can (BOT3-ctl-7)", function()
        griza_board({ echo = 0 })
        local d = {
            type = "soul_sacrifice",
            player_key = "player1",
            unit_id = "griza",
            context = { card_name = "Drown in Oblivion", cost = 2, unit_id = "griza", echo = 5 },
        }
        State.players.player1.echo = 5
        hand("player1", BOAR)
        -- catches: an alternative payment mid swift window
        assert.are.same({ sacrifice = false }, first(d))
    end)
end)

describe("S92 B -- Catalyst for the bot", function()
    ---The bot's active Raider `act`, its Accumulator `acc` 7" east (rim 5.5").
    local function acc_board(echo, enemy_pos)
        card_unit("act", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("acc", "player1", { 7, 1, 0 }, ACC)
        card_unit("ally", "player1", { 0, 1, 3 }, RAIDER, 4)
        card_unit("p2u", "player2", enemy_pos or { -20, 1, -20 }, RAIDER)
        State.players.player1.echo = echo
        activate("act")
        hand("player1", HEAL)
    end

    it("C1. the engine offers a bot seat its bearers now; the cast is castable at the reduced price", function()
        acc_board(0)
        -- catches: catalyst_bearers' bot gate back
        assert.are.same({ "acc" }, Spells.catalyst_bearers("player1"))
        assert.are.equal("catalyst", Bot._cast_route("player1", "act", 2, 0, 0))
        assert.is_true(castable("player1", "act", HEAL))
    end)

    it("C2. the real loop: a needed discount is taken -- the Accumulator exhausted, no echo spent", function()
        acc_board(0)
        local got = {}
        Spells.play_spell("player1", HEAL, { "ally" }, function(r)
            table.insert(got, r)
        end)
        assert.are.equal("catalyst", ptype())
        assert.is_true(tick_until(function()
            return #got > 0
        end))
        assert.is_true(got[1].valid)
        assert.is_true(State.units.acc.exhausted == true)
        assert.are.equal(9, State.units.ally.health)
        assert.are.equal(1, Bot._answer_counts.catalyst)
    end)

    it("C3. not needed and the bearer has an attack of its own: declined", function()
        acc_board(10, { 8.6, 1, 0 }) -- an enemy in the Accumulator's reach
        local got = {}
        Spells.play_spell("player1", HEAL, { "ally" }, function(r)
            table.insert(got, r)
        end)
        assert.are.equal("catalyst", ptype())
        tick_until(function()
            return #got > 0
        end)
        -- catches: an always-exhaust answer
        assert.is_false(State.units.acc.exhausted == true)
        assert.are.equal(8, State.players.player1.echo)
    end)

    it("C4. a swift is never discounted unless a No would cancel it (BOT3-ctl-7)", function()
        acc_board(10)
        local d = {
            type = "catalyst",
            player_key = "player1",
            unit_id = "acc",
            context = { card_name = "Drown in Oblivion", cost = 2, unit_id = "acc", echo = 0 },
        }
        assert.are.same({ exhaust = false }, first(d))
        d.context.cancel_on_no = true
        -- catches: cancel_on_no ignored (a decline would cancel the cast)
        assert.are.same({ exhaust = true }, first(d))
    end)
end)

-- =========================================================================
-- C. Soul Tethering
-- =========================================================================

describe("S92 C -- Soul Tethering", function()
    ---The bot's Dead-at-Arms `dar` active, an enemy in its reach.
    local function tether_board()
        card_unit("dar", "player1", { 0, 1, 0 }, DEAD)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        hand("player1", KINSHIP, SHADE, CORPSE)
    end

    it("T1. the real loop: Onslaught copied onto the ACTIVATING unit, Kinship discarded", function()
        tether_board()
        Legacies._register_soul_tethering("player1")
        activate("dar")
        assert.are.equal("soul_tethering", ptype())
        assert.is_true(tick_until(function()
            return EffectRegistry.has_skill("dar", "Onslaught") ~= false and ptype() == nil
        end))
        -- catches: the planned card / ally / skill not carried across the steps
        assert.is_truthy(EffectRegistry.has_skill("dar", "Onslaught"))
        assert.are.equal(KINSHIP, State.players.player1.discard[#State.players.player1.discard])
        assert.are.equal(1, Bot._answer_counts.soul_tethering)
        assert.are.equal(1, Bot._answer_counts.soul_tethering_ally)
        assert.are.equal(1, Bot._answer_counts.soul_tethering_skill)
    end)

    it("T2. declined when the activating unit is not on offer", function()
        tether_board()
        card_unit("other", "player1", { 10, 1, 10 }, RAIDER)
        activate("other")
        local d = {
            type = "soul_tethering",
            player_key = "player1",
            context = { discardable = { KINSHIP, SHADE }, allies = { "dar" } },
        }
        -- catches: tethering onto some other ally than the activating unit
        assert.are.equal("decline", first(d))
    end)

    it("T3. never the deploy reserve's card; a skill worth nothing is never copied", function()
        card_unit("dar", "player1", { 0, 1, 0 }, DEAD)
        activate("dar")
        State.players.player1.hand = { KINSHIP }
        local d = {
            type = "soul_tethering",
            player_key = "player1",
            context = { discardable = { KINSHIP }, allies = { "dar" } },
        }
        -- catches: M5.reserve_card ignored (the only unit card in hand)
        assert.are.equal("decline", first(d))
        State.players.player1.hand = { CORPSE, BOAR }
        d.context.discardable = { CORPSE }
        -- Corpse: Clumsy (0), Swarm (dar has it: 0), Resistance (guard 1).
        assert.are.same({ card_name = CORPSE }, first(d))
        local ds = {
            type = "soul_tethering_skill",
            player_key = "player1",
            context = { card_name = CORPSE, ally_id = "dar", skills = { "Clumsy", "Resistance", "Swarm" } },
        }
        -- catches: Clumsy or the already-held Swarm copied
        assert.are.same({ card_name = "Resistance" }, first(ds))
    end)

    it("T4. Easy forgets on its coin, and says so on the canary", function()
        tether_board()
        activate("dar")
        Bot.set_level("player1", "easy")
        local d = {
            type = "soul_tethering",
            player_key = "player1",
            context = { discardable = { KINSHIP, SHADE }, allies = { "dar" } },
        }
        -- The coin's key: the round AND the decision resolve counter (the
        -- per-event part), so two prompts of one round are not one coin.
        -- Pinned over a grid: dropping either part flips some cell.
        local seen = { remember = 0, forget = 0 }
        for round = 1, 6 do
            for count = 0, 5 do
                State.round = round
                State._decision_resolve_count = count
                local coin = Bot.noise("may", "soul_tethering", round, count, "nil", "nil", "nil", "nil")
                local remember = coin < Bot.EASY.MAY_P
                seen[remember and "remember" or "forget"] = seen[remember and "remember" or "forget"] + 1
                assert.are.same(remember and { card_name = KINSHIP } or "decline", first(d), round .. "/" .. count)
            end
        end
        assert.is_true(seen.remember > 0 and seen.forget > 0, "both sides of the coin occur")
        assert.is_true((Bot._level_hits.player1 or {}).may_soul_tethering > 0)
    end)
end)

-- =========================================================================
-- D. The optional prompts
-- =========================================================================

describe("S92 D -- Persist (M5-ctl-5)", function()
    it("P1. every level accepts", function()
        local d = { type = "persist", player_key = "player1", unit_id = "x", context = { target_id = "x", amount = 9 } }
        for _, lvl in ipairs({ "easy", "normal", "hard" }) do
            Bot.set_level("player1", lvl)
            -- catches: the generic decline (the unit dies), or an Easy coin on it
            assert.are.same({ persist = true }, first(d), lvl)
        end
    end)

    it("P2. the real loop: a lethal hit on the bot's Dead-at-Arms leaves it at 1", function()
        card_unit("actor", "player2", { 20, 1, 20 }, RAIDER)
        card_unit("dar", "player1", { -20, 1, -20 }, DEAD)
        activate("actor")
        local done = 0
        Combat.apply_damage("dar", 99, { source = "attack", source_unit_id = "actor" }, function()
            done = done + 1
        end)
        assert.is_true(tick_until(function()
            return done > 0
        end))
        assert.is_not_nil(State.units.dar)
        assert.are.equal(1, State.units.dar.health)
    end)
end)

describe("S92 D -- Penance", function()
    local function pen_d(max)
        return {
            type = "penance",
            player_key = "player1",
            unit_id = "sc",
            context = { unit_id = "sc", target_id = "t", attack_type = "melee", max = max or 2 },
        }
    end

    it("N1. pays the smallest amount that makes the kill likely", function()
        card_unit("sc", "player1", { 0, 1, 0 }, RAIDER)
        assert(EffectRegistry.equip_attachment("sc", SCOURGE))
        card_unit("t", "player2", { 1.6, 1, 0 }, RAIDER)
        local M5 = Bot._M5
        -- Find a health where paying decides the kill, and the least it takes.
        local hp, need = nil, nil
        for h = 2, 12 do
            State.units.t.health = h
            if M5.kill_p("sc", "t", "melee", 0) < 0.5 then
                for n = 1, 2 do
                    if M5.kill_p("sc", "t", "melee", n) >= 0.5 then
                        hp, need = h, n
                        break
                    end
                end
            end
            if hp then
                break
            end
        end
        assert.is_not_nil(hp, "fixture: no health where Penance decides the kill")
        State.units.t.health = hp
        -- catches: no penance answer, or more than the least amount paid
        assert.are.same({ amount = need }, first(pen_d(2)))
        State.units.t.health = 1
        -- catches: paying for a kill the attack already makes
        assert.are.equal("decline", first(pen_d(2)))
        State.units.t.health = 40
        assert.are.equal("decline", first(pen_d(2)))
    end)

    it("N2. never below the margin", function()
        card_unit("sc", "player1", { 0, 1, 0 }, RAIDER, 2)
        assert(EffectRegistry.equip_attachment("sc", SCOURGE))
        card_unit("t", "player2", { 1.6, 1, 0 }, RAIDER, 6)
        -- catches: SACRIFICE_MARGIN ignored (2 - 1 = 1 left)
        assert.are.equal("decline", first(pen_d(2)))
    end)
end)

describe("S92 D -- Sentinel on the human's turn", function()
    it("S1. the real loop: the human's attack resolves, the bot's Sentries charges and kills", function()
        State.bot_players = { player2 = true }
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("bt", "player2", { 2, 1, 0 }, RAIDER)
        card_unit("gs", "player2", { 0, 1, 8 }, SENTRIES)
        activate("ra")
        Actions.perform_attack("ra", "bt", "melee", function() end)
        -- catches: the sentinel gate back (never queued for a bot seat)
        assert.is_true(tick_until(function()
            return State.units.ra == nil
        end, 40))
        assert.is_true(State.units.gs.exhausted == true)
        assert.are.equal(1, Bot._answer_counts.sentinel)
    end)

    it("S2. no kill and a bearer with its own attack: declined", function()
        card_unit("gs", "player1", { 0, 1, 8 }, SENTRIES)
        card_unit("ra", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("near", "player2", { 0, 1, 10.4 }, RAIDER)
        local d = {
            type = "sentinel",
            player_key = "player1",
            unit_id = "gs",
            context = { unit_id = "gs", target_id = "ra" },
        }
        -- catches: an always-charge answer
        assert.are.same({ charge = false }, first(d))
        State.units.ra.health = 1
        assert.are.same({ charge = true }, first(d))
    end)
end)

describe("S92 D -- the other prompts (policy on real units)", function()
    it("O1. damage_absorb: only a lethal hit the protector survives", function()
        card_unit("p", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("t", "player1", { 2, 1, 0 }, RAIDER, 3)
        local d = {
            type = "damage_absorb",
            player_key = "player1",
            context = { bearer_id = "p", target_id = "t", damage = 5 },
        }
        assert.are.same({ absorb = true }, first(d))
        d.context.damage = 2
        -- catches: absorbing a hit the ally survives
        assert.are.same({ absorb = false }, first(d))
        d.context.damage = 12
        -- catches: the protector dying for it
        assert.are.same({ absorb = false }, first(d))
    end)

    it("O2. distract: a lethal hit only, never when 1 damage still kills", function()
        card_unit("t", "player1", { 2, 1, 0 }, RAIDER, 4)
        local d =
            { type = "distract", player_key = "player1", unit_id = "h", context = { target_id = "t", damage = 4 } }
        assert.are.same({ distract = true }, first(d))
        d.context.damage = 3
        assert.are.same({ distract = false }, first(d))
        State.units.t.health = 1
        d.context.damage = 4
        assert.are.same({ distract = false }, first(d))
    end)

    it("O3. overwatch: the +2 shot only when it is a likely kill (holder busy)", function()
        card_unit("h", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("m", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        local d = { type = "overwatch", player_key = "player1", unit_id = "h", context = { mover_id = "m" } }
        assert.are.same({ overwatch = true }, first(d))
        State.units.m.health = 40
        -- catches: an always-shoot answer
        assert.are.same({ overwatch = false }, first(d))
    end)

    it("O4. spell_immunity: ignores a harmful spell, never a heal", function()
        local d = { type = "spell_immunity", player_key = "player1", context = { spell_name = "Unmake" } }
        assert.are.same({ ignore = true }, first(d))
        d.context.spell_name = HEAL
        -- catches: ignoring the bot's own heal
        assert.are.same({ ignore = false }, first(d))
    end)

    it("O5. choice_of_malady: exhaust an idle target; a unit with an attack lets them draw", function()
        card_unit("t", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local d = { type = "choice_of_malady", player_key = "player1", unit_id = "t", context = { unit_id = "t" } }
        -- catches: an always-exhaust answer
        assert.are.same({ exhaust = false }, first(d))
        stub(Bot._M5, "idle", function()
            return true
        end)
        assert.are.same({ exhaust = true }, first(d))
    end)

    it("O6. calderas_fist: +2 for a kill on an enemy, -2 to save an own unit", function()
        card_unit("e", "player2", { 0, 1, 0 }, RAIDER, 5)
        card_unit("o", "player1", { 9, 1, 0 }, RAIDER, 3)
        local opts = { { label = "Fist (+2 dmg)", name = "cf1" }, { label = "Fist (-2 dmg)", name = "cf2" } }
        local d = {
            type = "calderas_fist",
            player_key = "player1",
            context = { target_id = "e", damage = 3, options = opts },
        }
        assert.are.same({ card_name = "cf1" }, first(d))
        d.context.target_id, d.context.damage = "o", 4
        assert.are.same({ card_name = "cf2" }, first(d))
        d.context.damage = 9
        -- catches: -2 on a hit it cannot save from
        assert.are.equal("decline", first(d))
    end)

    it("O7. andravons_protection: discards a dead card to survive; never a unit card", function()
        card_unit("t", "player1", { 0, 1, 0 }, RAIDER, 4)
        State.players.player1.hand = { BOAR, "Corpse Explosion" }
        local d = {
            type = "andravons_protection",
            player_key = "player1",
            context = { target_id = "t", damage = 5, prevent = 3 },
        }
        assert.are.same({ card_name = "Corpse Explosion" }, first(d))
        State.players.player1.hand = { BOAR }
        -- catches: a unit card discarded
        assert.are.equal("decline", first(d))
    end)

    it("O8. the yes-always prompts and the card picks", function()
        assert.are.same({ attack = true }, first({ type = "divine_retribution", player_key = "player1", context = {} }))
        assert.are.same({ draw = true }, first({ type = "hammerhafts_heritage_draw", player_key = "player1" }))
        State.players.player1.echo = 2
        assert.are.same(
            { card_name = CORPSE },
            first({ type = "call_the_fallen", player_key = "player1", context = { matches = { KINSHIP, CORPSE } } })
        )
        assert.are.same(
            { card_name = KINSHIP },
            first({
                type = "convoke_fallen",
                player_key = "player1",
                context = { entries = { { name = CORPSE }, { name = KINSHIP } } },
            })
        )
        assert.are.same(
            { card_name = "Unmake" },
            first({
                type = "demand_confession_reveal",
                player_key = "player1",
                context = { entries = { { name = HEAL }, { name = "Unmake" } } },
            })
        )
        assert.are.same(
            { card_name = HEAL },
            first({
                type = "demand_confession_answer",
                player_key = "player1",
                context = { entries = { { name = HEAL } } },
            })
        )
    end)

    it("O9. top-of-deck peeks: a dead spell leaves the top, anything else stays", function()
        local d = { type = "deaths_whisper", player_key = "player1", context = { card = "Corpse Explosion" } }
        assert.are.same({ place = "bottom" }, first(d))
        d.context.card = HEAL
        assert.are.same({ place = "top" }, first(d))
        assert.are.same(
            { place = "discard" },
            first({ type = "molechs_augury", player_key = "player1", context = { card = "Corpse Explosion" } })
        )
    end)

    it("O10. necrophage: the discard card with a useful skill; nothing useful -> decline", function()
        card_unit("n", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local d = {
            type = "necrophage",
            player_key = "player1",
            context = { unit_id = "n", entries = { { name = "player1|" .. SHADE }, { name = "player2|" .. KINSHIP } } },
        }
        assert.are.same({ card_name = "player2|" .. KINSHIP }, first(d))
        d.context.entries = { { name = "player1|" .. BOAR } }
        assert.are.equal("decline", first(d))
    end)
end)

describe("S92 D -- the prompts that pick a unit or a card", function()
    it("Q1. unleash: a likely kill is charged; no kill and a busy bearer declines", function()
        card_unit("dv", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("weak", "player2", { 5, 1, 0 }, RAIDER, 1)
        card_unit("tough", "player2", { -5, 1, 0 }, RAIDER)
        card_unit("near", "player2", { 0, 1, 1.6 }, RAIDER)
        local d = {
            type = "unleash",
            player_key = "player1",
            unit_id = "dv",
            context = { unit_id = "dv", entries = { { name = "tough" }, { name = "weak" } } },
        }
        assert.are.same({ card_name = "weak" }, first(d))
        d.context.entries = { { name = "tough" } }
        -- catches: an always-charge answer (the bearer has its own attack)
        assert.are.equal("decline", first(d))
    end)

    it("Q2. command_beast: the offered Beast a move helps; one with an attack already -> decline", function()
        card_unit("b1", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("far", "player2", { 30, 1, 30 }, RAIDER)
        local d = {
            type = "command_beast",
            player_key = "player1",
            unit_id = "ia",
            context = { unit_id = "ia", entries = { { name = "b1" } } },
        }
        assert.are.same({ card_name = "b1" }, first(d))
        card_unit("adj", "player2", { 1.6, 1, 0 }, RAIDER)
        -- catches: commanding a move the Beast does not need (it can attack)
        assert.are.equal("decline", first(d))
    end)

    it("Q3. mystic_reverberation: a heal on the most damaged own unit; a harmful spell on an enemy", function()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("a2", "player1", { 3, 1, 0 }, RAIDER, 10)
        card_unit("e1", "player2", { 9, 1, 0 }, RAIDER)
        local d = {
            type = "mystic_reverberation",
            player_key = "player1",
            context = { card_name = HEAL, entries = { { name = "a2" }, { name = "a1" }, { name = "e1" } } },
        }
        -- catches: healing an enemy, or the less damaged ally first
        assert.are.same({ card_name = "a1" }, first(d))
        d.context.card_name = "Liastrum Discharge"
        assert.are.same({ card_name = "e1" }, first(d))
    end)

    it("Q4. chaotic_impulse: a castable spell is played (plan armed); an excluded one is not", function()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 3)
        activate("a1")
        local d = { type = "chaotic_impulse", player_key = "player1", context = { card = HEAL } }
        local a = Bot.decision_answers(d)[1]
        assert.are.same({ play = true }, a.value)
        a.before()
        assert.are.equal(HEAL, Bot._cast_plan and Bot._cast_plan.card_name)
        d.context.card = "Corpse Explosion"
        -- catches: playing a spell the bot never casts
        assert.are.same({ play = false }, first(d))
    end)

    it("Q5. liastrum_transmuter: a playable spell the bot would cast; nothing it would -> decline", function()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 3)
        activate("a1")
        State.players.player1.echo = 5
        local d = {
            type = "liastrum_transmuter",
            player_key = "player1",
            context = { playable = { "Corpse Explosion", HEAL }, discount = 2 },
        }
        assert.are.same({ card_name = HEAL }, first(d))
        d.context.playable = { "Corpse Explosion" }
        assert.are.equal("decline", first(d))
    end)

    it("Q6. Caldera's Fist, the real raise: the context names the target and the bot's +2 kills", function()
        card_unit("att", "player1", { 0, 1, 0 }, RAIDER)
        assert(EffectRegistry.equip_attachment("att", SCOURGE))
        card_unit("tgt", "player2", { 1.6, 1, 0 }, RAIDER, 5)
        Legacies.register("player1", "Caldera's Fist")
        local done = 0
        Combat.apply_damage("tgt", 3, { source = "attack", source_unit_id = "att" }, function()
            done = done + 1
        end)
        assert.are.equal("calderas_fist", ptype())
        -- catches: the engine context without the target (the bot cannot read lethality)
        assert.are.equal("tgt", State.pending_decision.context.target_id)
        -- round 12d: and the attacker (the damage's source), for the mod's journal
        assert.are.equal("att", State.pending_decision.context.attacker_id)
        assert.is_true(tick_until(function()
            return done > 0
        end))
        assert.is_true(State.units.tgt == nil or State.units.tgt.health <= 0, "the +2 made the kill")
    end)
end)

describe("S92 D -- Salvage is no longer a wasted cast (M5-ctl-6)", function()
    it("V1. the real loop: the bot's Salvage returns a card to its hand", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        activate("c")
        State.players.player1.deck = {}
        State.players.player1.discard = { HEAL }
        hand("player1", "Salvage")
        local got = {}
        Spells.play_spell("player1", "Salvage", {}, function(r)
            table.insert(got, r)
        end)
        -- catches: the salvage_pick bot gate back
        assert.are.equal("salvage_pick", ptype())
        assert.is_true(tick_until(function()
            return #got > 0
        end))
        local n = 0
        for _, c in ipairs(State.players.player1.hand) do
            if c == HEAL then
                n = n + 1
            end
        end
        assert.are.equal(1, n)
    end)
end)

-- =========================================================================
-- RP-10: the attention check (M5-ctl-2)
-- =========================================================================

-- =========================================================================
-- S92 fix round (independent review): M-1, m-1 .. m-5
-- =========================================================================

local WARD = "Ward of Valcaris" -- swift 3, prevent 5
local NEUTRALIZE = "Neutralizing Ward" -- swift 3
local BOAR_2 = BOAR -- unit, 2 echo (the deploy reserve)
local DEFILER = "Barrow Defiler" -- Necrophage

describe("S92 fix M-1 -- a bot paying a SWIFT is never prompted (BOT3-ctl-8 / G47)", function()
    it("W1. a silent reaction through a real window: an Accumulator beside the human's unit raises nothing", function()
        State.bot_players = { player2 = true }
        Bot._running = true
        card_unit("actor", "player1", { 20, 1, 20 }, RAIDER)
        card_unit("acc", "player2", { 24, 1, 20 }, ACC) -- rim 2.5" of the ACTIVE unit
        card_unit("mine", "player2", { -20, 1, -20 }, RAIDER, 4)
        activate("actor")
        State.players.player2.echo = 20
        State.players.player2.hand = { WARD }
        assert.are.same({ "acc" }, Spells.catalyst_bearers("player2"), "fixture: the bearer is on offer")
        local done = 0
        Combat.apply_damage("mine", 6, { source = "attack", source_unit_id = "actor" }, function()
            done = done + 1
        end)
        -- catches: a Catalyst offer raised at the bot seat mid-window
        assert.is_nil(ptype(), "no decision raised")
        assert.are.equal(1, done)
        assert.are.equal(3, State.units.mine.health, "the Ward was cast: 6 - 5 = 1 landed")
        assert.are.equal(17, State.players.player2.echo, "full price, no discount")
        assert.is_false(State.units.acc.exhausted == true)
    end)

    it("W2. the Griza case: a swift's cost is paid by the automatic rule, unprompted", function()
        griza_board({ echo = 0 })
        card_unit("acc", "player1", { 7, 1, 0 }, ACC)
        local got = {}
        Spells.pay_cast_cost("player1", NEUTRALIZE, 3, true, function(ok)
            table.insert(got, ok)
        end)
        -- catches: Spells.bot_may_ask letting a swift prompt the bot
        assert.is_nil(ptype())
        assert.are.same({ true }, got)
        assert.are.equal(11, State.units.griza.health, "the old rule: echo short -> sacrifice")
        assert.is_false(State.units.acc.exhausted == true)
        assert.is_false(Spells.bot_may_ask("player1", NEUTRALIZE))
        assert.is_true(Spells.bot_may_ask("player1", HEAL), "the bot's own channel cast IS asked")
        -- A channel paid while a reaction window is open (a tutored or free
        -- cast inside it) is not the bot's menu cast either.
        stub(SpellsSwift, "open_reaction_window", function()
            return "damage_about_to_be_dealt"
        end)
        -- catches: the open-window clause of Spells.bot_may_ask dropped
        assert.is_false(Spells.bot_may_ask("player1", HEAL))
    end)

    it("W3. the busy-slot half of the automatic rule: a taken slot is never clobbered", function()
        griza_board({ echo = 0 })
        local holder = { type = "zz_holder", player_key = "player2", callback = function() end }
        State.set_pending_decision(holder)
        local got = {}
        Spells.pay_cast_cost("player1", HEAL, 2, true, function(ok)
            table.insert(got, ok)
        end)
        -- catches: the pending-slot clause dropped (soul_sacrifice raised over it)
        assert.are.equal(holder, State.pending_decision)
        assert.are.same({ true }, got)
        assert.are.equal(12, State.units.griza.health)
    end)
end)

describe("S92 fix m-1 -- boundaries", function()
    it("W4. paying echo that leaves EXACTLY the deploy reserve does not break it: no sacrifice", function()
        griza_board({ echo = 4 })
        hand("player1", BOAR_2)
        local got = {}
        Spells.play_spell("player1", HEAL, { "a1" }, function(r)
            table.insert(got, r)
        end)
        tick_until(function()
            return #got > 0
        end)
        -- catches: `<` -> `<=` in the sacrifice answer's reserve clause
        assert.are.equal(14, State.units.griza.health)
        assert.are.equal(2, State.players.player1.echo)
    end)

    it("W5. the Catalyst's reserve boundary, and an idle bearer is spent", function()
        card_unit("act", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("acc", "player1", { 7, 1, 0 }, ACC)
        card_unit("foe", "player2", { 8.6, 1, 0 }, RAIDER) -- the bearer has an attack: not idle
        activate("act")
        State.players.player1.echo = 4
        State.players.player1.hand = { BOAR_2 }
        local d = {
            type = "catalyst",
            player_key = "player1",
            unit_id = "acc",
            context = { card_name = HEAL, cost = 2, unit_id = "acc", echo = 4 },
        }
        -- catches: `<` -> `<=` in the catalyst's reserve clause
        assert.are.same({ exhaust = false }, first(d))
        stub(Bot._M5, "idle", function()
            return true
        end)
        -- catches: the `or M5.idle(bid)` clause dropped
        assert.are.same({ exhaust = true }, first(d))
    end)

    it("W6. the sacrifice route keeps the echo reserve too", function()
        griza_board({ echo = 1 })
        -- catches: the route's `echo >= reserve` clause dropped
        assert.is_nil(Bot._cast_route("player1", "griza", 2, 1, 2))
        assert.are.equal("sacrifice", Bot._cast_route("player1", "griza", 2, 2, 2))
    end)

    it("W7. overwatch: a mover only the +2 kills is shot", function()
        card_unit("h", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("m", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 0, 1, -1.6 }, RAIDER) -- the holder is busy (not idle)
        local M5 = Bot._M5
        local hp = nil
        for h = 2, 12 do
            State.units.m.health = h
            if M5.kill_p("h", "m", "melee", { pow = 0 }) < 0.5 and M5.kill_p("h", "m", "melee", { pow = 2 }) >= 0.5 then
                hp = h
                break
            end
        end
        assert.is_not_nil(hp, "fixture: no health only the +2 decides")
        local d = { type = "overwatch", player_key = "player1", unit_id = "h", context = { mover_id = "m" } }
        -- catches: the +2 dropped from the kill read
        assert.are.same({ overwatch = true }, first(d))
    end)

    it("W8. call_the_fallen: a card costing EXACTLY the echo is affordable now", function()
        State.players.player1.echo = 3
        local d = { type = "call_the_fallen", player_key = "player1", context = { matches = { CORPSE, KINSHIP } } }
        -- catches: `<=` -> `<` (Kinship, cost 3, would wait behind Corpse)
        assert.are.same({ card_name = KINSHIP }, first(d))
    end)

    it("W9. soul tethering: an equal skill value goes to the less deployable (costlier) card", function()
        card_unit("dar", "player1", { 0, 1, 0 }, DEAD)
        activate("dar")
        State.players.player1.hand = { SHADE, CORPSE, BOAR_2 }
        local d = {
            type = "soul_tethering",
            player_key = "player1",
            context = { discardable = { CORPSE, SHADE }, allies = { "dar" } },
        }
        -- Shade (Phasing) and Corpse (Resistance) are both worth 1 to dar.
        -- catches: the cost tie-break reversed or dropped (Corpse sorts first by name)
        assert.are.same({ card_name = SHADE }, first(d))
    end)

    it("W10. penance: the margin -- one health too few declines, enough pays", function()
        card_unit("sc", "player1", { 0, 1, 0 }, RAIDER)
        assert(EffectRegistry.equip_attachment("sc", SCOURGE))
        card_unit("t", "player2", { 1.6, 1, 0 }, RAIDER)
        local M5 = Bot._M5
        local hp, need = nil, nil
        for h = 2, 12 do
            State.units.t.health = h
            if M5.kill_p("sc", "t", "melee", { extra = 0 }) < 0.5 then
                for n = 1, 2 do
                    if M5.kill_p("sc", "t", "melee", { extra = n }) >= 0.5 then
                        hp, need = h, n
                        break
                    end
                end
            end
            if hp then
                break
            end
        end
        assert.is_not_nil(hp)
        State.units.t.health = hp
        local d = {
            type = "penance",
            player_key = "player1",
            unit_id = "sc",
            context = { unit_id = "sc", target_id = "t", attack_type = "melee", max = 2 },
        }
        State.units.sc.health = need + Bot.SACRIFICE_MARGIN - 1
        -- catches: the margin ignored (1 health left after paying)
        assert.are.equal("decline", first(d))
        State.units.sc.health = need + Bot.SACRIFICE_MARGIN
        assert.are.same({ amount = need }, first(d))
    end)

    it("W11. mystic_reverberation: a heal is never repeated on an undamaged ally", function()
        card_unit("a3", "player1", { 0, 1, 0 }, RAIDER)
        local d = {
            type = "mystic_reverberation",
            player_key = "player1",
            context = { card_name = HEAL, entries = { { name = "a3" } } },
        }
        -- catches: the damaged-only clause dropped
        assert.are.equal("decline", first(d))
    end)

    it("W12. salvage_pick: a card the bot would play before one it never casts", function()
        local d = {
            type = "salvage_pick",
            player_key = "player1",
            context = { entries = { { name = "Corpse Explosion" }, { name = HEAL } } },
        }
        -- Both cost 2; by name Corpse Explosion would come first.
        -- catches: the excluded spell not moved to the back
        assert.are.same({ card_name = HEAL }, first(d))
    end)

    it("W13. necrophage: an equal value prefers the opponent's discard", function()
        card_unit("n", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local d = {
            type = "necrophage",
            player_key = "player1",
            context = {
                unit_id = "n",
                entries = { { name = "player1|" .. KINSHIP }, { name = "player2|" .. KINSHIP } },
            },
        }
        -- catches: the tie-break reversed or dropped (player1| sorts first)
        assert.are.same({ card_name = "player2|" .. KINSHIP }, first(d))
    end)
end)

describe("S92 fix m-4 -- the kill read", function()
    it("K1. a POW modifier never lands on a critical graze (Config.CRIT_GRAZE_DAMAGE, no pow_mod)", function()
        card_unit("h", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("m", "player2", { 1.6, 1, 0 }, RAIDER)
        State.units.m.health = Config.CRIT_GRAZE_DAMAGE + 2
        local expect = 0
        for face = 1, 20 do
            local r = Combat.preview_attack("h", "m", "melee", face)
            local dmg = r.damage + ((r.result_type ~= "crit_graze") and 2 or 0)
            if dmg >= State.units.m.health then
                expect = expect + 1
            end
        end
        -- catches: +2 added to the natural 1 too
        assert.are.equal(expect / 20, Bot._M5.kill_p("h", "m", "melee", { pow = 2 }))
        assert.is_true(expect < 20, "fixture: the natural 1 does not kill")
    end)

    it("K2. the damage-time reads apply: Resistance takes 1 off every face", function()
        card_unit("h", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("c", "player2", { 1.6, 1, 0 }, CORPSE) -- Resistance 1
        local hp = 4
        State.units.c.health = hp
        local expect, raw = 0, 0
        for face = 1, 20 do
            local r = Combat.preview_attack("h", "c", "melee", face)
            if math.max(0, r.damage - 1) >= hp then
                expect = expect + 1
            end
            if r.damage >= hp then
                raw = raw + 1
            end
        end
        assert.is_true(raw > expect, "fixture: some face kills only without Resistance")
        -- catches: the mitigation step dropped
        assert.are.equal(expect / 20, Bot._M5.kill_p("h", "c", "melee"))
    end)
end)

describe("S92 fix m-2 -- Spell Immunity never refuses the bot's OWN spell", function()
    it("I1. the caster is read from the resolution frame", function()
        local d = { type = "spell_immunity", player_key = "player1", context = { spell_name = "Unmake" } }
        ResolutionStack.push({ type = "spell", source_id = "Unmake", context = { player_key = "player1" } })
        -- catches: an own harmful spell ignored
        assert.are.same({ ignore = false }, first(d))
        ResolutionStack.reset()
        ResolutionStack.push({ type = "spell", source_id = "Unmake", context = { player_key = "player2" } })
        assert.are.same({ ignore = true }, first(d))
        ResolutionStack.reset()
    end)

    it("I2. with no frame, the bot's own cast plan names the caster", function()
        local d = { type = "spell_immunity", player_key = "player1", context = { spell_name = "Unmake" } }
        stub(Bot, "_cast_plan", { pk = "player1", card_name = "Unmake" })
        assert.are.same({ ignore = false }, first(d))
    end)
end)

describe("S92 fix m-3 (M5-ctl-10) -- an undriven bot seat keeps the old behaviour", function()
    -- One example per gate family lives beside each engine pin as its "u"
    -- twin (s76_q2 P8u, s77_b1 S9u / U10u / C8u, s77_b3 A3u, s74_necrophage
    -- D4u, s74_fn F1au / F1cu, s73 P5u, s78_p2 SV8u / DC5u / DC10u / CM4u,
    -- s77_b2 B1u / B2u, s72 S-ku / S-k2u, s74_fs FX3bu / FX3cu). Here: the
    -- predicate and the loop's writes.
    it("D1. Bot.start / Bot.stop drive the predicate; a human seat is never 'undriven'", function()
        State.set_bot_driving(false)
        assert.is_true(State.bot_undriven("player1"))
        assert.is_false(State.bot_answers("player1"))
        Bot.start()
        assert.is_true(State.bot_answers("player1"))
        Bot.stop()
        -- catches: Bot.stop not clearing the flag
        assert.is_true(State.bot_undriven("player1"))
        assert.is_false(State.bot_undriven("player2"), "player2 is human")
        State.init()
        State.set_bot_driving(true)
        State.init()
        -- the flag outlives a game boundary (the loop does)
        assert.is_true(State._bot_driving)
    end)

    it("D2. a stopped bot's Soul Sacrifice / Catalyst: the old automatic payment, no prompt", function()
        State.set_bot_driving(false)
        griza_board({ echo = 0 })
        local got = {}
        Spells.play_spell("player1", HEAL, { "a1" }, function(r)
            table.insert(got, r)
        end)
        -- catches: an undriven bot prompted (nobody would answer)
        assert.is_nil(ptype())
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(12, State.units.griza.health)
    end)
end)

describe("S92 fix m-5 -- a bot's Necrophage / Convoke is queued only when it would pick", function()
    it("N1. Necrophage: nothing useful in any discard -> no thunk (no side question for the human)", function()
        card_unit("bd", "player1", { 0, 1, 0 }, DEFILER)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        State.current_activation = { unit_id = "bd" }
        State.players.player2.discard = { BOAR }
        local conts = {}
        Necrophage._on_activation_start("player1", { unit_id = "bd", continuations = conts })
        -- catches: the bot_would_pick check dropped
        assert.are.equal(0, #conts)
        State.players.player2.discard = { KINSHIP }
        Necrophage._on_activation_start("player1", { unit_id = "bd", continuations = conts })
        assert.are.equal(1, #conts, "a pick the policy would make is queued")
        -- the human seat is unchanged: queued whatever the discard holds
        State.bot_players = {}
        State.players.player2.discard = { BOAR }
        conts = {}
        Necrophage._on_activation_start("player1", { unit_id = "bd", continuations = conts })
        assert.are.equal(1, #conts)
        State.current_activation = nil
    end)

    it("N2. Convoke: the hook answers with the policy (no eligible pick -> false)", function()
        assert.is_function(ConvokeFallen.bot_would_pick)
        assert.is_true(ConvokeFallen.bot_would_pick("player1", "x", { CORPSE }))
        assert.is_false(ConvokeFallen.bot_would_pick("player1", "x", {}))
    end)
end)

describe("S92 RP-10 -- the bot's attention check", function()
    it("A1. a new attention prints ONE [Bot] line naming the card and the belief; the bot keeps playing", function()
        State.note_attention({ source = "Salvage", card = HEAL, class = "retry_failed", believed = "in hand" })
        Bot._cooldown = 0
        local w = Bot.tick()
        assert.are_not.equal("stuck", w)
        assert.are.equal(1, said_with("[Bot] table check: " .. HEAL .. " -- the engine believes in hand"))
        Bot._cooldown = 0
        Bot.tick()
        -- catches: the line repeated every tick (no baseline)
        assert.are.equal(1, said_with("[Bot] table check"))
    end)

    it("A2. an attention raised before Bot.start is old; a new game re-baselines silently", function()
        State.note_attention({ source = "x", card = "old", believed = "b" })
        Bot.start()
        Bot.stop()
        Bot._cooldown = 0
        Bot.tick()
        -- catches: Bot.start not re-baselining
        assert.are.equal(0, said_with("[Bot] table check"))
        State.init()
        State.bot_players = { player1 = true }
        Bot._cooldown = 0
        Bot.tick()
        assert.are.equal(0, said_with("[Bot] table check"))
        State.note_attention({ source = "y", card = "new", believed = "b" })
        Bot._cooldown = 0
        Bot.tick()
        assert.are.equal(1, said_with("[Bot] table check: new"))
    end)

    it("A4. a give-up is _check_gave_up's to report: no table-check line for it", function()
        State.note_decision_gave_up("action_select_unit", "unrecognised_answer_streak")
        Bot._cooldown = 0
        Bot.tick()
        -- catches: the gave_up class not filtered (a second line for one event)
        assert.are.equal(0, said_with("[Bot] table check"))
        State.note_attention({ source = "Relic", card = "Amulet", class = "desync", believed = "worn" })
        State.note_decision_gave_up("action_select_unit", "unrecognised_answer_streak")
        Bot._cooldown = 0
        Bot.tick()
        -- the table repair still gets its line, though a give-up came after it
        assert.are.equal(1, said_with("[Bot] table check: Amulet"))
    end)

    it(
        "A5. the baseline is per GAME: a new game's first attention is announced at the old count, or below it",
        function()
            State.note_attention({ source = "x", card = "g1", believed = "b" })
            Bot._cooldown = 0
            Bot.tick()
            assert.are.equal(1, said_with("[Bot] table check: g1"))
            -- A new game whose first attention brings the count back to the old baseline.
            State.init()
            State.bot_players = { player1 = true }
            State.note_attention({ source = "y", card = "g2", believed = "b" })
            assert.are.equal(1, State._attention_count)
            Bot._cooldown = 0
            Bot.tick()
            -- catches: re-baselining only on count ~= seen (1 == 1 swallowed it)
            assert.are.equal(1, said_with("[Bot] table check: g2"))
            State.note_attention({ source = "y", card = "g2b", believed = "b" })
            Bot._cooldown = 0
            Bot.tick()
            assert.are.equal(1, said_with("[Bot] table check: g2b"))
            -- A new game that drops BELOW the old baseline (2 -> 1).
            State.init()
            State.bot_players = { player1 = true }
            State.note_attention({ source = "z", card = "g3", believed = "b" })
            Bot._cooldown = 0
            Bot.tick()
            -- catches: a count drop re-baselining silently past the new game's first
            assert.are.equal(1, said_with("[Bot] table check: g3"))
            Bot._cooldown = 0
            Bot.tick()
            assert.are.equal(1, said_with("[Bot] table check: g3"))
        end
    )

    it("A3. not a bot game: no line", function()
        State.bot_players = {}
        State.note_attention({ source = "x", card = "c", believed = "b" })
        Bot._cooldown = 0
        Bot.tick()
        assert.are.equal(0, said_with("[Bot] table check"))
    end)
end)
