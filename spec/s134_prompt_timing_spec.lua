-- S134 -- THE PROMPTS WHOSE TIMING OR SEAT CHANGED (S130-S133), ANSWERED BY A BOT
-- SEAT AT EVERY LEVEL. The engine's last rounds moved WHEN and to WHOM several
-- prompts are raised (docs/reference/faq_july2026_engine_check.md sections
-- 1d-1g). This is legality, not style: each example drives the REAL engine to
-- raise the prompt with the bot at player2, at Easy, Normal and Hard, ticks the
-- bot through Bot.tick (the watchdog's own path), answers the human seat
-- (player1) by script, and asserts on the ENGINE's result: no bot answer
-- refused (the watchdog never moved past one), never stuck, the flow went on
-- (the caller's continuation ran) and nothing is left pending.
--
-- Every unit and item is a REAL CARD_DB row; the boards are PLACED (said at
-- each). Authority: card text > docs/reference/faq_july2026.md >
-- docs/reference/game_rules.md; each describe quotes what it depends on.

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
require("effects.pack_spells_a")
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

local LEVELS = { "easy", "normal", "hard" }
local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2, Dash, Nimble
local ROGARTH = "Rogarth, the Breaker" -- Cleave, Dash, Devastate 2; POW 6/2
local REVENANT = "Armored Revenant" -- Spirit; Cleave, Counterattack; HP 12
local KNIGHT = "Knight of Astaris" -- Protection 1, Shield Wall 1
local RAPTOR = "Bloodfeast Raptor" -- Clumsy, Dire 3, Flying, Hit and Run
local SEKTAKAR = "Sek'Takar, Scarred Arsonist" -- Bombardment 3, Pinpoint
local LONDRIEL = "Londriel, Spellwarden" -- Riposte, Spell Immunity 1; RNG 8, POW 5/3
local INGOR = "In'Gor, the Spiritbound" -- Regeneration 2, HP 16

local saved = {}
local said = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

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
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert.is_true(ok and true or false, "fixture: equip " .. item .. ": " .. tostring(why))
end

local function activate(uid, on_done)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    return Actions.begin_activation(uid, on_done)
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---Run the table: the bot seat through Bot.tick, the human seat (player1) by
---`human(d)` (nil -> resolve with nil, every prompt's default). Stops when
---`done()` is true and nothing the bot owes is left, or when nobody owes
---anything. Counts the bot answers the engine REFUSED (the watchdog moved past
---an answer of the same question: the S127 soak's measure) and records every
---decision type answered, by seat.
---@return table { refused, stuck, bot = {types}, human = {types}, steps }
local function run(done, human, max)
    local out = { refused = 0, bot = {}, human = {}, steps = 0 }
    for _ = 1, max or 60 do
        out.steps = out.steps + 1
        local d = State.pending_decision
        if d and not Bot.owns(d) then
            if done and done() then
                break
            end
            table.insert(out.human, d.type)
            local ans = nil
            if human then
                ans = human(d)
            end
            State.resolve_decision(ans)
        elseif d then
            local w0 = Bot._watch
            local i0 = w0 and w0.idx
            local w = Bot.tick()
            if w == "acted" then
                table.insert(out.bot, d.type)
            end
            local nw = Bot._watch
            if w0 and nw and nw ~= w0 and nw.key == w0.key and nw.idx > i0 then
                out.refused = out.refused + 1
            end
            if w == "stuck" then
                out.stuck = true
                break
            end
        else
            break
        end
    end
    return out
end

---The standard verdict of one driven flow.
local function legal(r, what)
    assert.are.equal(0, r.refused, what .. ": no bot answer refused: " .. chat())
    assert.is_falsy(r.stuck, what .. ": the bot never stuck: " .. chat())
    assert.is_falsy(chat():find("failed on", 1, true), what .. ": no bot fault: " .. chat())
end

local function bot_saw(r, ty)
    return count(r.bot, ty)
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
    Flow._record = nil
    Phases._action_mode = nil
    Phases._move_continuation = nil
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.husks = {}
    State._legacy_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].echo = 0
        State.players[pk].mastery = 10
    end
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot._route_hint = {}
    Bot._route_read = {}
    Bot._watch = nil
    Bot.PACE_TICKS = 0
    PP.reset_game_state()
    H.reset()
    said = {}
    stub(_G, "printToAll", function(m)
        table.insert(said, tostring(m))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    UI_Decision.hide()
    -- the engine asks a bot seat only while the bot loop drives it (S92)
    State.set_bot_driving(true)
end)

after_each(function()
    for i = #saved, 1, -1 do
        local s = saved[i]
        s.tbl[s.key] = s.val
    end
    saved = {}
    Bot.stop()
    H.reset()
    Bot.TUNE_OFF = {}
    Bot._levels = {}
    Bot._sample_memo = nil
    Bot._watch = nil
    PP.reset_game_state()
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    State._legacy_effects = {}
    State.set_bot_driving(false)
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

-- ===========================================================================
describe("S134 CL -- cleave_attack inside the killing attack's drain", function()
    -- SKILL_DB["Cleave"]: "Whenever this unit defeats a nearby enemy with a
    -- melee attack, it may perform a free melee attack." July 2026 FAQ p27,
    -- CLEAVE: "The unit must perform their free attack action immediately after
    -- defeating said enemy." FAQ p35, CLEAVE + HIT AND RUN: "can I choose the
    -- order in which both abilities would resolve? A: Yes." game_rules.md 14.4:
    -- "Same owner -> owner chooses resolution order." The bot's side is never
    -- prompted (events.lua: a bot side keeps the sorted order or its hook's).
    -- PLACED: the bot's Rogarth (Cleave) with Scout's Boots (Hit and Run) at
    -- the origin, a 1-health Raider east in contact, a full Raider west.
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": the free attack and the Hit and Run move are answered; the attack's callback runs", function()
            Bot.set_level("player2", lv)
            card_unit("c", "player2", { 0, 1, 0 }, ROGARTH)
            equip("c", "Scout's Boots")
            card_unit("d1", "player1", { 1.6, 1, 0 }, RAIDER, 1)
            card_unit("d2", "player1", { -1.6, 1, 0 }, RAIDER)
            assert.is_true(activate("c").valid)
            die(15) -- 15 + ACC vs DEF 12: a hit for 6
            local cb = false
            Actions.perform_attack("c", "d1", "melee", function()
                cb = true
            end)
            assert.is_nil(State.units.d1, "fixture: the kill")
            local r = run(function()
                return cb
            end)
            legal(r, lv)
            -- the free attack first (while still engaged), then the move: the
            -- sorted order, which no level reorders (S3.trigger_order moves
            -- only heals and self-harm)
            assert.are.same({ "cleave_attack", "action_granted_move" }, r.bot)
            assert.is_true(cb, "the killing attack's callback ran: " .. chat())
            assert.are.equal(1, bot_saw(r, "cleave_attack"), "the bot answered the free attack")
            assert.are.equal(1, bot_saw(r, "action_granted_move"), "the bot answered the Hit and Run move")
            assert.are.equal(0, count(r.human, "concurrent_trigger_order"), "the human is never asked the bot's order")
            assert.are.equal(12 - 6, State.units.d2.health, "the free attack was taken (attacks are good, BOT-g)")
            assert.is_nil(State.pending_decision, "nothing left pending")
        end)
    end
end)

-- ===========================================================================
describe("S134 CPC -- Cleave vs the defender's Counterattack: the side question", function()
    -- FAQ p35, CLEAVE + PROTECTION + COUNTERATTACK: "which of these abilities
    -- resolve first? A: The player with initiative chooses." game_rules.md
    -- 14.4: "Different owners -> initiative player chooses WHICH PLAYER
    -- resolves ALL their effects first." The engine never asks a bot
    -- initiative seat (events.lua _choose_concurrent_order: `not
    -- is_bot(init)`); a human initiative seat is asked. PLACED: the bot's
    -- Rogarth at the origin attacks a human Armored Revenant (Counterattack)
    -- in contact; the human's 2-health Knight of Astaris (Protection) beside
    -- both absorbs the hit and dies.
    local function board(lv, init)
        Bot.set_level("player2", lv)
        State.initiative = init
        card_unit("c", "player2", { 0, 1, 0 }, ROGARTH)
        card_unit("d", "player1", { 1.6, 1, 0 }, REVENANT)
        card_unit("k", "player1", { 1.0, 1, 1.4 }, KNIGHT, 2)
        assert.is_true(activate("c").valid)
        die(15)
    end
    local function human(side)
        return function(d)
            if d.type == "damage_absorb" then
                return { absorb = true }
            elseif d.type == "concurrent_trigger_side" then
                return side
            end
            return nil
        end
    end

    for _, lv in ipairs(LEVELS) do
        for _, case in ipairs({
            { init = "player2", side = nil, name = "the bot holds initiative (not asked)" },
            { init = "player1", side = "player1", name = "the human holds it, its side first" },
            { init = "player1", side = "player2", name = "the human holds it, the bot's side first" },
        }) do
            it(lv .. ": " .. case.name .. " -- the Cleave prompt is answered and the attack ends", function()
                board(lv, case.init)
                local cb = false
                local c_health = State.units.c.health
                Actions.perform_attack("c", "d", "melee", function()
                    cb = true
                end)
                local r = run(function()
                    return cb
                end, human(case.side))
                legal(r, lv)
                assert.is_nil(State.units.k, "fixture: the Knight's absorb defeated it: " .. chat())
                assert.is_true(cb, "the attack's callback ran: " .. chat())
                assert.are.equal(case.init == "player1" and 1 or 0, count(r.human, "concurrent_trigger_side"))
                assert.are.equal(1, bot_saw(r, "cleave_attack"), "the bot answered the free attack")
                assert.is_true(State.units.c.health < c_health, "the Counterattack resolved too")
                assert.is_nil(State.pending_decision)
            end)
        end
    end
end)

-- ===========================================================================
describe("S134 BP -- Bombardment's splash beside Pull on the bot's side", function()
    -- FAQ p33, BOMBARDMENT + PULL: "does its owner choose in which order both
    -- abilities resolve? A: Yes." SKILL_DB["Pull"]: "it may pull the defender
    -- up to N inches." PLACED: the bot's Sek'Takar (Bombardment) with a
    -- Trapjaw Chain (Pull 6) at the origin; two human Raiders 6" and 7.6" east.
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": no order prompt to anyone; the pull is answered; the splash lands", function()
            Bot.set_level("player2", lv)
            card_unit("s", "player2", { 0, 1, 0 }, SEKTAKAR)
            equip("s", "Trapjaw Chain")
            card_unit("t", "player1", { 6, 1, 0 }, RAIDER)
            card_unit("n", "player1", { 7.6, 1, 0 }, RAIDER)
            assert.is_true(activate("s").valid)
            die(15)
            local cb = false
            APSkills.use_skill("s", "Bombardment", { "t" }, function()
                cb = true
            end)
            local r = run(function()
                return cb
            end)
            legal(r, lv)
            assert.is_true(cb, chat())
            assert.are.equal(0, count(r.human, "concurrent_trigger_order"))
            assert.are.equal(12 - 3, State.units.n.health, "the splash: " .. chat())
            assert.is_nil(State.pending_decision)
        end)
    end
end)

-- ===========================================================================
describe("S134 HR -- Hit and Run offered to the NON-active bot seat", function()
    -- SKILL_DB["Hit and Run"]: "Whenever this unit defeats an enemy, it may
    -- perform a free move." FAQ p27, HIT AND RUN: "Can a unit trigger this
    -- ability even if it is not its activation? ... A: Yes." / "Can abilities
    -- (such as Dire) trigger this ability? A: Yes."
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": Dire kills the human's activating unit; the bot answers the move; the start completes", function()
            -- PLACED: the bot's Bloodfeast Raptor (Dire 3) at the origin, a
            -- human 3-health Raider in contact activates.
            Bot.set_level("player2", lv)
            card_unit("R", "player2", { 0, 1, 0 }, RAPTOR)
            card_unit("E", "player1", { 1.6, 1, 0 }, RAIDER, 3)
            card_unit("far", "player1", { 0, 1, 12 }, RAIDER)
            local started = false
            activate("E", function()
                started = true
            end)
            assert.is_nil(State.units.E, "fixture: Dire defeated it: " .. chat())
            assert.are.equal("player2", State.pending_decision and State.pending_decision.player_key)
            local r = run(function()
                return started
            end)
            legal(r, lv)
            assert.are.equal(1, bot_saw(r, "action_granted_move"), "the bot answered: " .. table.concat(r.bot, ","))
            assert.is_true(started, "the activation-start drain completed: " .. chat())
            assert.is_falsy(
                State.pending_decision and State.pending_decision.type == "action_granted_move",
                "one move per defeat"
            )
        end)

        it(lv .. ": the bot's Counterattack kills the human's attacker; the move is answered", function()
            -- PLACED: the bot's Armored Revenant (Counterattack) with Scout's
            -- Boots (Hit and Run); a human 1-health Raider attacks it in contact.
            Bot.set_level("player2", lv)
            card_unit("v", "player2", { 1.6, 1, 0 }, REVENANT)
            equip("v", "Scout's Boots")
            card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 1)
            card_unit("far", "player1", { 0, 1, 12 }, RAIDER)
            assert.is_true(activate("a").valid)
            die(15)
            local cb = false
            Actions.perform_attack("a", "v", "melee", function()
                cb = true
            end)
            local r = run(function()
                return cb
            end)
            legal(r, lv)
            assert.is_nil(State.units.a, "the retaliation defeated the attacker: " .. chat())
            assert.are.equal(1, bot_saw(r, "action_granted_move"), table.concat(r.bot, ","))
            assert.is_true(cb, "the attack's callback ran: " .. chat())
        end)
    end
end)

-- ===========================================================================
describe("S134 CB -- Cataclysmic Blast: the caster picks the next unit", function()
    -- CARD_DB["Cataclysmic Blast"]: "Deal 5 damage to all units within 3
    -- inches of that point." FAQ p17, CATACLISMIC BLAST: "who decides the
    -- order in which the damage is dealt to each unit? A: The player who played
    -- the spell." Engine: `action_select_spell_target`, compelled, no Cancel.
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": every pick is a listed unit; all are damaged; nothing pending", function()
            -- PLACED: the bot's Raider casts on (10, 0); three human Raiders
            -- within 3" of it.
            Bot.set_level("player2", lv)
            card_unit("c", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("a", "player1", { 10, 1, 1 }, RAIDER)
            card_unit("b", "player1", { 10, 1, -1 }, RAIDER)
            card_unit("e", "player1", { 11.5, 1, 0 }, RAIDER, 4)
            assert.is_true(activate("c").valid)
            State.players.player2.echo = 20
            State.players.player2.hand = { "Cataclysmic Blast" }
            local res = Spells.play_spell("player2", "Cataclysmic Blast", { { 10, 1, 0 } })
            assert.is_false(type(res) == "table" and res.valid == false, tostring(type(res) == "table" and res.reason))
            assert.are.equal("action_select_spell_target", State.pending_decision and State.pending_decision.type)
            local r = run(function()
                return false
            end)
            legal(r, lv)
            assert.are.equal(2, bot_saw(r, "action_select_spell_target"), "two picks for three units")
            assert.are.equal(7, State.units.a.health)
            assert.are.equal(7, State.units.b.health)
            assert.is_nil(State.units.e, "the 4-health one died")
            assert.is_nil(State.pending_decision)
        end)
    end

    for _, lv in ipairs(LEVELS) do
        it(lv .. ": the bot's own unit in the blast too -- the enemies are picked first", function()
            -- PLACED: the bot's caster far west; its own Raider "a_own" and two
            -- human Raiders "x", "y" within 3" of (10, 0). The engine's unasked
            -- order is the sorted ids (a_own first).
            Bot.set_level("player2", lv)
            card_unit("c", "player2", { -10, 1, 0 }, RAIDER)
            card_unit("a_own", "player2", { 10, 1, 1.5 }, RAIDER)
            card_unit("x", "player1", { 10, 1, -1 }, RAIDER)
            card_unit("y", "player1", { 11.5, 1, 0 }, RAIDER)
            assert.is_true(activate("c").valid)
            State.players.player2.echo = 20
            State.players.player2.hand = { "Cataclysmic Blast" }
            local order = {}
            Events.on("on_damage_dealt", function(p)
                order[#order + 1] = p.target_id
            end, { source_id = "s134_cb_spy", priority = 5 })
            Spells.play_spell("player2", "Cataclysmic Blast", { { 10, 1, 0 } })
            local r = run(function()
                return false
            end)
            legal(r, lv)
            assert.are.equal(2, bot_saw(r, "action_select_spell_target"))
            assert.are.equal("a_own", order[3], "the own unit last: " .. table.concat(order, ","))
            assert.are.equal(7, State.units.a_own.health)
            assert.is_nil(State.pending_decision)
        end)
    end

    it("hard: a Protection holder that the blast kills is damaged FIRST, so it cannot absorb", function()
        -- SKILL_DB["Protection"]: "Whenever a nearby ally suffers damage, this
        -- unit may suffer it instead." PLACED: a human 4-health Knight of
        -- Astaris (Protection) beside a human 5-health Raider, both in the
        -- blast. Knight first: it dies, then the Raider dies too. Raider
        -- first: the Knight absorbs, survives as nothing -- the human keeps
        -- the Raider.
        Bot.set_level("player2", "hard")
        card_unit("c", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("r", "player1", { 10, 1, 1 }, RAIDER, 4)
        card_unit("k", "player1", { 10, 1, -1 }, KNIGHT, 5)
        assert.is_true(activate("c").valid)
        State.players.player2.echo = 20
        State.players.player2.hand = { "Cataclysmic Blast" }
        Spells.play_spell("player2", "Cataclysmic Blast", { { 10, 1, 0 } })
        local r = run(function()
            return false
        end, function(d)
            if d.type == "damage_absorb" then
                return { absorb = true }
            end
            return nil
        end)
        legal(r, "hard")
        assert.is_nil(State.units.k, chat())
        assert.is_nil(State.units.r, "both died: " .. chat())
    end)
end)

-- ===========================================================================
describe("S134 BO -- Brutal Outburst at the activation-start step: never to a bot seat", function()
    -- FAQ BRUTAL OUTBURST: "Can you play this spell before resolving effects
    -- that trigger when you activate a unit (such as the Regeneration
    -- ability)? A: Yes." Engine (spells_swift.lua
    -- offer_activation_start_swifts): "not to a bot seat".
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": the bot holds it, a human unit activates: no prompt to the bot; the start completes", function()
            Bot.set_level("player2", lv)
            card_unit("I", "player1", { 0, 1, 0 }, INGOR, 10)
            card_unit("E", "player2", { 0, 1, 12 }, RAIDER)
            State.players.player2.hand = { "Brutal Outburst" }
            State.players.player2.echo = 20
            local raised = {}
            State._on_pending_decision = function(d)
                table.insert(raised, tostring(d and d.type) .. ":" .. tostring(d and d.player_key))
            end
            local started = false
            activate("I", function()
                started = true
            end)
            local r = run(function()
                return started
            end)
            legal(r, lv)
            assert.is_true(started, chat())
            assert.are.equal(0, count(raised, "proactive_swift_window:player2"), table.concat(raised, ", "))
            assert.are.equal(12, State.units.I.health, "Regeneration resolved")
        end)

        it(lv .. ": the bot holds it and activates its own unit: no prompt, nothing hangs", function()
            Bot.set_level("player2", lv)
            card_unit("I", "player2", { 0, 1, 0 }, INGOR, 10)
            card_unit("E", "player1", { 0, 1, 12 }, RAIDER)
            State.players.player2.hand = { "Brutal Outburst" }
            State.players.player2.echo = 20
            local raised = {}
            State._on_pending_decision = function(d)
                table.insert(raised, tostring(d and d.type) .. ":" .. tostring(d and d.player_key))
            end
            local started = false
            activate("I", function()
                started = true
            end)
            assert.is_true(started, "the start completed at once: " .. chat())
            assert.are.equal(0, count(raised, "proactive_swift_window:player2"), table.concat(raised, ", "))
            assert.are.equal(12, State.units.I.health)
        end)
    end
end)

-- ===========================================================================
describe("S134 EK -- Everkeep Reliquary offered inside an attack", function()
    -- CARD_DB "Everkeep Reliquary": "At any time during the action phase, this
    -- unit may claim and equip a relic from the relic display." FAQ EVERKEEP
    -- RELIQUARY: "Can I use this relic's ability to claim another relic while
    -- resolving an attack? A: Yes." PLACED: a Raider pair in contact; the
    -- bearer is the bot's, as the defender and as the attacker.
    for _, lv in ipairs(LEVELS) do
        for _, role in ipairs({ "defender", "attacker" }) do
            it(lv .. ": the bot's " .. role .. " bearer answers the offer; the attack completes", function()
                Bot.set_level("player2", lv)
                local atk_owner = role == "attacker" and "player2" or "player1"
                local def_owner = role == "attacker" and "player1" or "player2"
                card_unit("A", atk_owner, { 0, 1, 0 }, RAIDER)
                card_unit("D", def_owner, { 1.6, 1, 0 }, RAIDER)
                equip(role == "attacker" and "A" or "D", "Everkeep Reliquary")
                State.relic_display = { "Spelleater Mask" }
                State.relic_deck = {}
                assert.is_true(activate("A").valid)
                die(15)
                local result = nil
                Actions.perform_attack("A", "D", "melee", function(res)
                    result = res
                end)
                local r = run(function()
                    return result ~= nil
                end)
                legal(r, lv)
                assert.are.equal(1, bot_saw(r, "everkeep_reliquary"), table.concat(r.bot, ","))
                assert.is_table(result, "the attack completed: " .. chat())
                assert.is_true(State.units.D.health < 12, "and it hit")
            end)
        end
    end
end)

-- ===========================================================================
describe("S134 SI -- Spell Immunity asked of the bot's ATTACKER", function()
    -- FAQ SPELL IMMUNITY + SHIFTING WINDS: "Can Shifting Winds redirect an
    -- attack performed by a unit with Spell Immunity? A: No, unless the unit
    -- with Spell Immunity allows it." + BREWING FATE / + DISEMBODY: the same
    -- answer. The bot never allows an enemy's spell on its own attack. PLACED:
    -- the bot's Londriel (Spell Immunity, RNG 8) at the origin shoots a human
    -- Raider 7.4" east; the bot's Raider stands 5.6" beyond it (Shifting
    -- Winds' new target).
    local function board(lv, spell)
        Bot.set_level("player2", lv)
        card_unit("L", "player2", { 0, 1, 0 }, LONDRIEL)
        card_unit("D", "player1", { 7.4, 1, 0 }, RAIDER)
        card_unit("C", "player2", { 13, 1, 0 }, RAIDER)
        assert.is_true(Combat.validate_ranged_attack("L", "D").valid, "fixture: L can shoot D")
        assert.is_true(activate("L").valid)
        die(15) -- 15 + 4 vs DEF 12: a hit, POW 5
        State.players.player1.hand = { spell }
        State.players.player1.echo = 20
    end
    local SCRIPTS = {
        ["Shifting Winds"] = { { card_name = "Shifting Winds" }, { target_id = "C" } },
        ["Brewing Fate"] = { { card_name = "Brewing Fate" }, { card_name = "minus" } },
        ["Disembody"] = { { card_name = "Disembody" } },
    }

    for _, lv in ipairs(LEVELS) do
        for _, spell in ipairs({ "Shifting Winds", "Brewing Fate", "Disembody" }) do
            it(lv .. ": " .. spell .. " -- the bot ignores it; the attack lands as declared", function()
                board(lv, spell)
                local i = 0
                local result = nil
                Actions.perform_attack("L", "D", "ranged", function(res)
                    result = res
                end)
                local r = run(function()
                    return result ~= nil
                end, function()
                    i = i + 1
                    return SCRIPTS[spell][i]
                end)
                legal(r, lv)
                assert.are.equal(1, bot_saw(r, "spell_immunity"), "the attacker was asked: " .. chat())
                assert.is_table(result, "the attack completed: " .. chat())
                if lv == "easy" then
                    -- Easy forgets a may-prompt on its noise (M5.easy): either
                    -- answer is legal, and the attack lands somewhere.
                    assert.is_true(State.units.D.health < 12 or State.units.C.health < 12, chat())
                else
                    assert.are.equal(12 - 5, State.units.D.health, "a hit for 5 on the declared target: " .. chat())
                    assert.are.equal(12, State.units.C.health)
                end
            end)
        end
    end
end)

-- ===========================================================================
describe("S134 DM -- Deathshroud Mire: the bot never proposes an obscured charge", function()
    -- FAQ p18, DEATHSHROUD MIRE: "Can a unit outside of this terrain charge an
    -- enemy on this terrain? A: Only if it can trace LoS." SKILL_DB
    -- "Obscuring": "Only units on this terrain can trace line of sight through
    -- it." PLACED: the bot's Raider at the origin, a human Raider 9" east
    -- standing on a 5"-square Deathshroud Mire.
    local function mire(cx, cz, half)
        Terrain.register_terrain({
            guid = "mire_" .. tostring(cx) .. "_" .. tostring(cz),
            card_name = "Deathshroud Mire",
            owner = "player1",
            position = { cx, 0, cz },
            footprint = Geometry.make_footprint({
                {
                    { cx - half, cz - half },
                    { cx + half, cz - half },
                    { cx + half, cz + half },
                    { cx - half, cz + half },
                },
            }, { cx, cz }, 0),
            rotation_y = 0,
        })
    end

    for _, lv in ipairs(LEVELS) do
        it(lv .. ": no charge at the obscured enemy on the menu; the activation is played out", function()
            Bot.set_level("player2", lv)
            card_unit("A", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("T", "player1", { 9, 1, 0 }, RAIDER)
            mire(9, 0, 2.5)
            assert.is_false(Movement.validate_charge("A", "T").valid, "fixture: the engine refuses the charge")
            assert.is_true(activate("A").valid)
            local d = {
                type = "action_choose_action",
                player_key = "player2",
                context = { unit_id = "A", ap = State.current_activation.ap },
            }
            H.reset()
            for _, a in ipairs(Bot.decision_answers(d)) do
                local v = type(a.value) == "table" and a.value or {}
                assert.is_false(v.action == "charge", "a charge on the menu: " .. tostring(a.label))
            end
            Phases._prompt_action()
            local r = run(function()
                return State.current_activation == nil
            end)
            legal(r, lv)
            assert.is_falsy(chat():find("obscured by terrain", 1, true), chat())
        end)
    end
end)

-- ===========================================================================
describe("S134 LW -- Last Wail: the bot's answers are accepted", function()
    -- FAQ IHRENIV: "When a Spirit I own is defeated, can it perform an ability
    -- that costs AP through its Last Wail action? A: Yes." SKILL_DB "Last
    -- Wail": "you may have it perform an action that costs up to 2 AP."
    -- PLACED: the bot's 1-health Armored Revenant (a Spirit) with a Sacred
    -- Prayerbook (Pray), a bot Raider 2.5" east; a human Akhenzan Shieldmage
    -- 6" south shoots the Spirit.
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": the Wail and its granted action are answered; the attack completes", function()
            Bot.set_level("player2", lv)
            assert.is_true(Legacies.register("player2", "Last Wail"))
            card_unit("S", "player2", { 0, 1, 0 }, REVENANT, 1)
            assert.is_true(EffectRegistry.equip_attachment("S", "Sacred Prayerbook"))
            card_unit("F", "player2", { 2.5, 1, 0 }, RAIDER)
            card_unit("E", "player1", { 0, 1, -6 }, "Akhenzan Shieldmage")
            assert.is_true(activate("E").valid)
            die(15)
            local cb = false
            Actions.perform_attack("E", "S", "ranged", function()
                cb = true
            end)
            local r = run(function()
                return cb
            end)
            legal(r, lv)
            assert.is_true(cb, chat())
            assert.is_true(bot_saw(r, "last_wail") >= 1, table.concat(r.bot, ","))
            assert.is_nil(State.units.S, "the Spirit is removed")
        end)
    end
end)
