-- S141 -- three July 2026 FAQ answers about swift timing, spec-first, every
-- unit and spell a REAL CARD_DB row.
--
--   FA  BRUTAL OUTBURST after the attack roll. FAQ p17, BRUTAL OUTBURST: "Q: Can
--       I play this card after seeing my attack roll result? A: Yes." CARD_DB
--       "Brutal Outburst": "Deal 2 damage to a unit. During this activation, it
--       gets +3 ACC". The attacker's seat is offered it after the roll and
--       before the result: the +3 ACC applies to THIS roll.
--   MB  MARTYR'S BLESSING + BRUTAL OUTBURST. FAQ p34: "Unit A has 2 health. Unit
--       B has Martyr's Blessing. They are both allies to each other. Unit B is
--       defeated. Can the opponent play Brutal Outburst to defeat Unit A before
--       that unit is healed from Martyr's Blessing? A: Yes."
--   NC  CONSUME CARCASS + NECROMANCY. FAQ p36: "When a unit uses the Necromancy
--       ability, can I use my Consume Carcass spell with Quicken to remove the
--       unit card from the discard pile that was targeted by Necromancy, thus
--       banishing the target and having Necromancy bring nothing to the
--       battlefield? A: Yes."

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
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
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

local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2
local HERALD = "Herald of Salvation" -- Martyr's Blessing 5 (allies within 3"), DEF 13
local MORRIDA = "Countess Morrida Umberland" -- Necromancy
local KINSHIP = "Disgraced Kinship" -- a basic Fallen unit card
local OUTBURST = "Brutal Outburst"
local CARCASS = "Consume Carcass"
local WARD = "Runefold Ward" -- counters a spell (any type)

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Bot.set_level("player1", nil)
    Bot.set_level("player2", nil)
    Terrain.reset()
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
    State.units[id].guid = "g_" .. id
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
    Actions.begin_activation(uid)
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

---An auto-resolver: every `proactive_swift_window` is logged as
---"<step>:<seat>" and answered by `steps[step]` (a card name, or nil = Pass);
---a unit pick takes `unit_pick`; a slot pick takes the next of `slot_picks`;
---a swift_reaction takes `reactions[window]`; anything else nil.
local function driver(opts)
    local log = {}
    local slot_i = 0
    State._decision_auto_resolver = function(d)
        if d.type == "proactive_swift_window" then
            local step = d.context and d.context.step or "quiet"
            table.insert(log, step .. ":" .. tostring(d.player_key))
            if opts.on_step then
                opts.on_step(step, d)
            end
            local name = opts.steps and opts.steps[step]
            if name then
                return { card_name = name }
            end
            return nil
        elseif d.type == "action_select_spell_target" or d.type == "action_select_spell_slot_unit" then
            if opts.on_targets then
                opts.on_targets(d)
            end
            return { target_id = opts.unit_pick }
        elseif type(d.type) == "string" and d.type:find("^action_select_spell_slot_") then
            slot_i = slot_i + 1
            local v = opts.slot_picks and opts.slot_picks[slot_i]
            return v and { card_name = v } or nil
        elseif d.type == "swift_reaction" then
            local w = d.context and d.context.window_type
            local name = opts.reactions and opts.reactions[w]
            return name and { card_name = name } or nil
        end
        return nil
    end
    return log
end

local function has(log, entry)
    for _, e in ipairs(log) do
        if e == entry then
            return true
        end
    end
    return false
end

-- ===========================================================================
describe("S141 FA -- BRUTAL OUTBURST after seeing the attack roll (FAQ p17)", function()
    -- R attacks D in melee. die 9: 9 + ACC 2 = 11 vs DEF 12, a graze; with the
    -- +3 ACC, 14 vs 12, a hit (POW 4).
    local function board(r_health, d_health)
        card_unit("R", "player1", { 0, 1, 0 }, RAIDER, r_health)
        card_unit("D", "player2", { 1.6, 1, 0 }, RAIDER, d_health)
        activate("R")
        die(9)
        State.players.player1.hand = { OUTBURST }
        State.players.player1.echo = 20
        State.players.player2.hand = {}
    end

    local function attack()
        local calls, last = 0, nil
        Actions.perform_attack("R", "D", "melee", function(r)
            calls = calls + 1
            last = r
        end)
        return function()
            return calls, last
        end
    end

    it("FA1. played on the attacker after the roll: the miss becomes a hit (+3 ACC on THIS roll)", function()
        board()
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "R" })
        local res = attack()
        local calls, r = res()
        assert.is_true(has(log, "after_attack_roll:player1"), "the attacker's seat was offered: " .. chat())
        assert.are.equal(1, calls, "the attack finished once")
        assert.are.equal(9, r.die_value)
        assert.are.equal(5, r.acc, "ACC 2 + 3: " .. chat())
        assert.are.equal("hit", r.result_type)
        assert.are.equal(12 - 2, State.units.R.health, "the 2 damage is dealt as usual")
        assert.are.equal(12 - 4, State.units.D.health, "the hit's POW 4")
        assert.are.equal(1, count(State.players.player1.discard, OUTBURST))
        assert.are.equal(0, count(State.players.player1.hand, OUTBURST))
    end)

    it("FA2. a Pass: the roll is scored as rolled, the card stays in hand", function()
        board()
        local log = driver({})
        local res = attack()
        local calls, r = res()
        assert.is_true(has(log, "after_attack_roll:player1"), chat())
        assert.are.equal(1, calls)
        assert.are.equal(2, r.acc)
        assert.are.equal("graze", r.result_type)
        assert.are.equal(1, count(State.players.player1.hand, OUTBURST))
        assert.are.equal(12, State.units.R.health)
    end)

    it("FA3. no offer when the seat cannot play it: not held, no echo; never the defender's seat", function()
        board()
        State.players.player1.hand = { "Shifting Winds" }
        local log = driver({})
        attack()
        assert.is_false(has(log, "after_attack_roll:player1"), "not held")

        reset_all()
        board()
        State.players.player1.echo = 0
        log = driver({})
        attack()
        assert.is_false(has(log, "after_attack_roll:player1"), "no echo")

        reset_all()
        board()
        State.players.player1.hand = {}
        State.players.player2.hand = { OUTBURST }
        State.players.player2.echo = 20
        log = driver({})
        attack()
        assert.is_false(has(log, "after_attack_roll:player2"), "the FAQ asks about MY attack roll")
    end)

    it("FA4. Reactions off for the seat: no prompt, the roll is scored as rolled", function()
        board()
        State.players.player1.swift_prompts = false
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "R" })
        local res = attack()
        local calls, r = res()
        assert.is_false(has(log, "after_attack_roll:player1"))
        assert.are.equal(1, calls)
        assert.are.equal("graze", r.result_type)
    end)

    it("FA5. a bot attacker at every level: never prompted, the attack completes", function()
        for _, level in ipairs({ "easy", "normal", "hard" }) do
            reset_all()
            board()
            Bot.set_level("player1", level)
            State.bot_players = { player1 = true }
            assert.is_true(State.is_bot("player1"), "fixture: a bot seat")
            local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "R" })
            local res = attack()
            local calls = res()
            assert.is_false(has(log, "after_attack_roll:player1"), level)
            assert.are.equal(1, calls, level)
            Bot.set_level("player1", nil)
        end
    end)

    it("FA6. the 2 damage defeats the DEFENDER mid-attack: the attack ends cleanly, once", function()
        board(nil, 2)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "D" })
        local res = attack()
        local calls, r = res()
        assert.is_nil(State.units.D, "defeated by the Outburst: " .. chat())
        assert.are.equal(1, calls)
        assert.is_true(r.valid and r.cancelled == true, "a cancelled attack, AP spent")
        assert.is_nil(State.pending_decision and State.pending_decision.type == "die_roll" or nil)
    end)

    it("FA7. the 2 damage defeats the ATTACKER: the attack ends cleanly, once", function()
        board(2)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "R" })
        local res = attack()
        local calls, r = res()
        assert.is_nil(State.units.R, chat())
        assert.are.equal(1, calls)
        assert.is_true(r.valid and r.cancelled == true)
        assert.are.equal(12, State.units.D.health, "no attack damage from a removed attacker")
    end)

    it("FA8. the Outburst is countered: no +3, the roll is scored as rolled, once", function()
        board()
        State.players.player2.hand = { WARD }
        State.players.player2.echo = 20
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "R", reactions = { spell_play = WARD } })
        local res = attack()
        local calls, r = res()
        assert.are.equal(1, count(State.players.player2.discard, WARD), "fixture: the Ward was played: " .. chat())
        assert.are.equal(1, calls)
        assert.are.equal(2, r.acc)
        assert.are.equal("graze", r.result_type)
        assert.are.equal(12, State.units.R.health)
    end)

    it("FA9. the prompt is census class B (mid-attack, a closure) and its answer is one-shot", function()
        board()
        local calls = 0
        Actions.perform_attack("R", "D", "melee", function()
            calls = calls + 1
        end)
        local d = State.pending_decision
        assert.are.equal("proactive_swift_window", d and d.type, chat())
        assert.are.equal("after_attack_roll", d.context.step)
        assert.are.equal("player1", d.player_key)
        assert.are.same({ OUTBURST }, d.context.available_swifts)
        local rec = Flow.capture()
        assert.are.equal("B", rec.pending.class, "a reload abandons the attack, as a swift_reaction here does")
        local cb, refused = d.callback, d.on_refused
        State.resolve_decision(nil)
        assert.are.equal(1, calls)
        pcall(cb, nil)
        pcall(cb, { card_name = OUTBURST })
        pcall(refused)
        assert.are.equal(1, calls, "a second answer, a late cast or a late refusal runs nothing")
        assert.are.equal(1, count(State.players.player1.hand, OUTBURST), "nothing was cast after the Pass")
        assert.is_nil(State.pending_decision, "and no target pick was raised for a late cast")
    end)
end)

-- ===========================================================================
describe("S141 MB -- MARTYR'S BLESSING + BRUTAL OUTBURST (FAQ p34)", function()
    -- E (player2) attacks B, a 1-health Herald of Salvation; A, a 2-health ally
    -- of B, stands within 3". die 19: a hit, B is defeated, Martyr's Blessing 5.
    local function board(a_pos)
        card_unit("B", "player1", { 0, 1, 0 }, HERALD, 1)
        card_unit("A", "player1", a_pos or { 2.5, 1, 0 }, RAIDER, 2)
        card_unit("E", "player2", { -1.6, 1, 0 }, RAIDER)
        assert.is_true(Movement.is_within("B", "A", 3) == (a_pos == nil), "fixture: A within 3 of B")
        activate("E")
        die(19)
        State.players.player2.hand = { OUTBURST }
        State.players.player2.echo = 20
        State.players.player1.hand = {}
    end

    local function attack()
        local calls = 0
        Actions.perform_attack("E", "B", "melee", function()
            calls = calls + 1
        end)
        return calls
    end

    it("MB1. the opponent is offered Outburst before the heal: 2 damage defeats A first", function()
        board()
        local log = driver({ steps = { martyrs_blessing = OUTBURST }, unit_pick = "A" })
        local calls = attack()
        assert.is_true(has(log, "martyrs_blessing:player2"), "offered before the heal: " .. chat())
        assert.is_nil(State.units.B)
        assert.is_nil(State.units.A, "defeated before Martyr's Blessing healed it: " .. chat())
        assert.are.equal(1, calls, "the attack finished once")
        assert.are.equal(1, count(State.players.player2.discard, OUTBURST))
    end)

    it("MB2. a Pass: Martyr's Blessing heals A", function()
        board()
        local log = driver({})
        local calls = attack()
        assert.is_true(has(log, "martyrs_blessing:player2"), chat())
        assert.are.equal(7, State.units.A.health, "2 + 5")
        assert.are.equal(1, calls)
        assert.are.equal(1, count(State.players.player2.hand, OUTBURST))
    end)

    it("MB3. no Outburst held, or no ally to heal: no prompt, the heal resolves", function()
        board()
        State.players.player2.hand = { "Shifting Winds" }
        local log = driver({})
        attack()
        assert.is_false(has(log, "martyrs_blessing:player2"))
        assert.are.equal(7, State.units.A.health)

        reset_all()
        board({ 12, 1, 12 })
        log = driver({})
        attack()
        assert.is_false(has(log, "martyrs_blessing:player2"), "nobody to heal: nothing to answer")
    end)

    it("MB4. a bot opponent at every level: never prompted, the heal resolves", function()
        for _, level in ipairs({ "easy", "normal", "hard" }) do
            reset_all()
            board()
            Bot.set_level("player2", level)
            State.bot_players = { player2 = true }
            local log = driver({ steps = { martyrs_blessing = OUTBURST }, unit_pick = "A" })
            local calls = attack()
            assert.is_false(has(log, "martyrs_blessing:player2"), level)
            assert.are.equal(7, State.units.A.health, level)
            assert.are.equal(1, calls, level)
            Bot.set_level("player2", nil)
        end
    end)

    it("MB5. the prompt is census class B (inside the defeat drain)", function()
        board()
        -- No auto-resolver: each prompt stays pending. The attacker's own
        -- after-roll offer comes first (player2 holds the Outburst); Pass it.
        local passed_roll = false
        Actions.perform_attack("E", "B", "melee", function() end)
        local d = State.pending_decision
        if d and d.type == "proactive_swift_window" and d.context.step == "after_attack_roll" then
            passed_roll = true
            State.resolve_decision(nil)
            d = State.pending_decision
        end
        assert.is_true(passed_roll, "fixture: the attacker's after-roll offer came first")
        assert.are.equal("proactive_swift_window", d and d.type, chat())
        assert.are.equal("martyrs_blessing", d.context.step)
        assert.are.equal("player2", d.player_key)
        assert.are.equal("B", Flow.capture().pending.class)
        State.resolve_decision(nil)
        assert.are.equal(7, State.units.A.health)
    end)
end)

-- ===========================================================================
describe("S141 NC -- CONSUME CARCASS + NECROMANCY (FAQ p36)", function()
    -- M (player1) uses Necromancy on the Disgraced Kinship in its discard. A
    -- unit card entered a discard pile this activation, so player2's Consume
    -- Carcass has Quicken ("can be played at any time you could play a swift").
    local function board(quickened)
        card_unit("M", "player1", { 0, 1, 0 }, MORRIDA)
        card_unit("F", "player2", { 0, 1, 14 }, RAIDER, 6) -- player2's ally to heal
        assert.is_true(EffectRegistry.card_has_subtype(CARD_DB[KINSHIP], "Fallen"), "fixture: a Fallen unit")
        assert.is_true(EffectRegistry.has_skill("M", "Necromancy") and true, "fixture: M has Necromancy")
        activate("M")
        -- SEEDED: the Quicken condition ("If a unit card entered a discard pile
        -- during this activation") is the flag the engine's discard writer sets.
        State.current_activation.unit_discarded_this_activation = (quickened ~= false)
        State.players.player1.discard = { KINSHIP }
        State.players.player1.hand = {}
        State.players.player2.hand = { CARCASS }
        State.players.player2.echo = 20
    end

    local function raise()
        local calls, last = 0, nil
        local ap_before = State.current_activation.ap
        APSkills.use_skill("M", "Necromancy", { KINSHIP }, function(r)
            calls = calls + 1
            last = r
        end)
        return calls, last, ap_before
    end

    local function raised_units()
        local n = 0
        for uid in pairs(State.units) do
            if uid:find("_necro_") then
                n = n + 1
            end
        end
        return n
    end

    it("NC1. the opponent banishes the target first: Necromancy brings nothing, its AP spent", function()
        board()
        local log = driver({
            steps = { necromancy = CARCASS },
            slot_picks = { "player1", KINSHIP },
            unit_pick = "F",
        })
        local calls, r, ap_before = raise()
        assert.is_true(has(log, "necromancy:player2"), "offered between the pick and the deploy: " .. chat())
        assert.are.equal(1, calls)
        assert.are.equal(0, count(State.players.player1.discard, KINSHIP), "banished: " .. chat())
        assert.are.equal(0, raised_units(), "nothing brought to the battlefield")
        assert.is_true(r.valid ~= false, "not a refusal: " .. tostring(r.reason))
        assert.are.equal(ap_before - 2, State.current_activation.ap, "Necromancy's 2 AP spent")
        assert.are.equal(9, State.units.F.health, "Consume Carcass healed its ally 3")
    end)

    it("NC2. a Pass: the unit is deployed", function()
        board()
        local log = driver({})
        local calls, r = raise()
        assert.is_true(has(log, "necromancy:player2"), chat())
        assert.are.equal(1, calls)
        assert.is_true(r.valid)
        assert.are.equal(1, raised_units())
        assert.are.equal(1, count(State.players.player2.hand, CARCASS))
    end)

    it("NC3. Consume Carcass not quickened (no unit card entered a discard): no prompt", function()
        board(false)
        local log = driver({ steps = { necromancy = CARCASS }, slot_picks = { "player1", KINSHIP }, unit_pick = "F" })
        raise()
        assert.is_false(has(log, "necromancy:player2"))
        assert.are.equal(1, raised_units())
    end)

    it("NC4. a bot opponent at every level: never prompted, the unit is deployed", function()
        for _, level in ipairs({ "easy", "normal", "hard" }) do
            reset_all()
            board()
            Bot.set_level("player2", level)
            State.bot_players = { player2 = true }
            local log =
                driver({ steps = { necromancy = CARCASS }, slot_picks = { "player1", KINSHIP }, unit_pick = "F" })
            local calls = raise()
            assert.is_false(has(log, "necromancy:player2"), level)
            assert.are.equal(1, calls, level)
            assert.are.equal(1, raised_units(), level)
            Bot.set_level("player2", nil)
        end
    end)

    it("NC5. the prompt is census class B; a Pass after it deploys once", function()
        board()
        local calls = 0
        APSkills.use_skill("M", "Necromancy", { KINSHIP }, function()
            calls = calls + 1
        end)
        local d = State.pending_decision
        assert.are.equal("proactive_swift_window", d and d.type, chat())
        assert.are.equal("necromancy", d.context.step)
        assert.are.equal("player2", d.player_key)
        assert.are.equal("B", Flow.capture().pending.class)
        local cb = d.callback
        State.resolve_decision(nil)
        pcall(cb, nil)
        assert.are.equal(1, calls)
        assert.are.equal(1, raised_units())
    end)
end)

-- ===========================================================================
describe("S141 UI -- the HUD sentence names the step, never the seat", function()
    it("UI1. after the roll / before the heal / before the deploy", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("B", "player1", { 3, 1, 0 }, HERALD)
        card_unit("M", "player1", { 6, 1, 0 }, MORRIDA)
        local texts = {}
        local real = UI.setAttribute
        _G.UI.setAttribute = function(id, attr, value)
            if id == "enginePromptText" and attr == "text" then
                table.insert(texts, value)
            end
            return real(id, attr, value)
        end
        local cases = {
            {
                step = "after_attack_roll",
                unit_id = "R",
                want = "after Boneclaw Raider's attack roll, before the result",
            },
            {
                step = "martyrs_blessing",
                unit_id = "R",
                source_unit_id = "B",
                want = "before Herald of Salvation's Martyr's Blessing heals",
            },
            {
                step = "necromancy",
                unit_id = "M",
                card_name = KINSHIP,
                want = "Necromancy deploys Disgraced Kinship",
            },
        }
        for i, c in ipairs(cases) do
            UI_Decision._show_proactive_swift_window({
                type = "proactive_swift_window",
                player_key = "player2",
                context = {
                    step = c.step,
                    unit_id = c.unit_id,
                    source_unit_id = c.source_unit_id,
                    card_name = c.card_name,
                    available_swifts = { OUTBURST },
                },
            })
            local t = tostring(texts[i])
            assert.is_truthy(t:find(c.want, 1, true), c.step .. ": " .. t)
            assert.is_falsy(t:find("Red", 1, true) or t:find("Blue", 1, true), "the badge names the seat: " .. t)
        end
        _G.UI.setAttribute = real
    end)
end)

-- ===========================================================================
describe("S141 fix round -- regression cover", function()
    local function fa_board(d_health)
        card_unit("R", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("D", "player2", { 1.6, 1, 0 }, RAIDER, d_health)
        activate("R")
        die(9)
        State.players.player1.hand = { OUTBURST }
        State.players.player1.echo = 20
        State.players.player2.hand = {}
    end

    it("FX1. a Brewing Fate -3 installed before an Outburst that ends the attack is removed with it", function()
        fa_board(2)
        State.players.player2.hand = { "Brewing Fate" }
        State.players.player2.echo = 20
        driver({
            steps = { after_attack_roll = OUTBURST },
            unit_pick = "D",
            reactions = { after_attack_roll = "Brewing Fate" },
            slot_picks = { "minus" },
        })
        local r
        Actions.perform_attack("R", "D", "melee", function(res)
            r = res
        end)
        assert.are.equal(1, count(State.players.player2.discard, "Brewing Fate"), "fixture: Fate played: " .. chat())
        assert.is_nil(State.units.D, "fixture: the Outburst defeated D")
        assert.is_true(r and r.cancelled == true)
        assert.are.equal(2, Combat.effective_stat("R", "acc", {}), "the -3 does not outlive the cancelled roll")
    end)

    it("FX2. a displaced after-roll offer moves on: the attack is scored once", function()
        fa_board()
        local calls = 0
        Actions.perform_attack("R", "D", "melee", function()
            calls = calls + 1
        end)
        assert.are.equal("after_attack_roll", State.pending_decision and State.pending_decision.context.step)
        local noop = function() end
        State.set_pending_decision({ type = "persist", player_key = "player2", context = {}, callback = noop })
        assert.are.equal(1, calls, "the clobbered offer refused itself and the roll was scored: " .. chat())
        assert.are.equal(12 - 2, State.units.D.health, "a graze, as rolled")
    end)

    it("FX3. the S133 activation-start offer displaced: the activation-start triggers still resolve", function()
        card_unit("I", "player1", { 0, 1, 0 }, "In'Gor, the Spiritbound", 10)
        card_unit("E", "player2", { 0, 1, 12 }, RAIDER)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        State.players.player2.hand = { OUTBURST }
        State.players.player2.echo = 20
        Actions.begin_activation("I", function() end)
        assert.are.equal("activation_start", State.pending_decision and State.pending_decision.context.step)
        local noop = function() end
        State.set_pending_decision({ type = "persist", player_key = "player1", context = {}, callback = noop })
        assert.are.equal(12, State.units.I.health, "Regeneration 2 resolved after the displacement: " .. chat())
    end)

    local function mb_board()
        card_unit("B", "player1", { 0, 1, 0 }, HERALD, 1)
        card_unit("A", "player1", { 2.5, 1, 0 }, RAIDER, 2)
        card_unit("E", "player2", { -1.6, 1, 0 }, RAIDER)
        activate("E")
        die(19)
        State.players.player2.hand = { OUTBURST }
        State.players.player2.echo = 20
        State.players.player1.hand = {}
    end

    it("FX4. the dying Herald is not an Outburst target at the Martyr's Blessing step", function()
        mb_board()
        local listed = nil
        driver({
            steps = { martyrs_blessing = OUTBURST },
            unit_pick = "A",
            on_targets = function(d)
                listed = {}
                for _, t in ipairs((d.context and d.context.valid_targets) or {}) do
                    listed[type(t) == "table" and (t.unit_id or t.target_id) or t] = true
                end
            end,
        })
        Actions.perform_attack("E", "B", "melee", function() end)
        assert.is_table(listed, "the picker was raised: " .. chat())
        assert.is_true(listed.A == true, "fixture: A is listed")
        assert.is_nil(listed.B, "a unit whose defeat is resolving is not a target")
    end)

    -- AMENDED S146 (owner ruling 2026-11-17, R2): the Martyr's Blessing offer
    -- now opens while a spell resolves too (FAQ p34 is unconditional; game_rules
    -- 7.2 "Swift spells and abilities can interrupt any step of any resolution
    -- sequence"). Was: no offer inside the spell's resolution. A Pass here; the
    -- cast itself is spec/s146_owner_rulings_spec.lua MS1.
    it("FX5. S146: the Martyr's Blessing offer opens while the Herald dies to a resolving spell", function()
        mb_board()
        State.players.player2.hand = { "Ravenous Swarm", OUTBURST }
        local log = driver({})
        local r = Spells.play_spell("player2", "Ravenous Swarm", { "B", "E" })
        assert.is_true(r and r.valid ~= false, tostring(r and r.reason))
        assert.is_nil(State.units.B, "fixture: the Swarm defeated B: " .. chat())
        assert.is_true(has(log, "martyrs_blessing:player2"), "offered inside the spell's resolution")
        assert.are.equal(7, State.units.A.health, "the heal resolved after the Pass")
    end)

    it("FX6. R-9: no Martyr's Blessing offer while the Herald dies inside a reaction window", function()
        -- player2's Herald attacks player1's Raider X; X's owner answers with
        -- Retribution (damage_suffered), which defeats the 1-health Herald inside
        -- that window. player1 also holds an Outburst.
        card_unit("H", "player2", { 0, 1, 0 }, HERALD, 1)
        card_unit("A2", "player2", { 2.5, 1, 0 }, RAIDER, 2)
        card_unit("X", "player1", { -1.6, 1, 0 }, RAIDER)
        activate("H")
        die(19)
        State.players.player1.hand = { "Retribution", OUTBURST }
        State.players.player1.echo = 20
        State.players.player2.hand = {}
        local log = driver({
            steps = { martyrs_blessing = OUTBURST },
            unit_pick = "A2",
            reactions = { damage_suffered = "Retribution" },
        })
        Actions.perform_attack("H", "X", "melee", function() end)
        assert.are.equal(1, count(State.players.player1.discard, "Retribution"), "fixture: Retribution: " .. chat())
        assert.is_nil(State.units.H, "fixture: Retribution defeated the Herald")
        assert.is_false(has(log, "martyrs_blessing:player1"), "inside the reaction window")
        assert.are.equal(7, State.units.A2.health)
    end)

    local function nc_board(discard)
        card_unit("M", "player1", { 0, 1, 0 }, MORRIDA)
        card_unit("F", "player2", { 0, 1, 14 }, RAIDER, 6)
        activate("M")
        State.current_activation.unit_discarded_this_activation = true -- SEEDED (as NC1)
        State.players.player1.discard = discard
        State.players.player1.hand = {}
        State.players.player2.hand = { CARCASS }
        State.players.player2.echo = 20
    end

    local function necro()
        local calls, last = 0, nil
        local ap_before = State.current_activation.ap
        APSkills.use_skill("M", "Necromancy", { KINSHIP }, function(r)
            calls = calls + 1
            last = r
        end)
        local n = 0
        for uid in pairs(State.units) do
            if uid:find("_necro_") then
                n = n + 1
            end
        end
        return calls, last, ap_before, n
    end

    it("FX7. two copies in the discard: the banished target is not replaced by the other copy", function()
        nc_board({ KINSHIP, KINSHIP })
        driver({ steps = { necromancy = CARCASS }, slot_picks = { "player1", KINSHIP }, unit_pick = "F" })
        local calls, r, ap_before, raised = necro()
        assert.are.equal(1, calls)
        assert.are.equal(1, count(State.players.player1.discard, KINSHIP), "one banished, one left: " .. chat())
        assert.are.equal(0, raised, "FAQ p36: Necromancy brings nothing")
        assert.is_true(r.valid ~= false and r.cancelled == true, tostring(r.reason))
        assert.are.equal(ap_before - 2, State.current_activation.ap)
    end)

    it("FX8. Consume Carcass banishes a DIFFERENT card: Necromancy deploys its own target", function()
        nc_board({ KINSHIP, RAIDER })
        driver({ steps = { necromancy = CARCASS }, slot_picks = { "player1", RAIDER }, unit_pick = "F" })
        local calls, r, _, raised = necro()
        assert.are.equal(0, count(State.players.player1.discard, RAIDER), "fixture: the Raider card was banished")
        assert.are.equal(1, calls)
        assert.is_true(r.valid and not r.cancelled, tostring(r.reason))
        assert.are.equal(1, raised)
    end)

    it("FX9. the caster removed during the offer: a use with nothing deployed, AP spent", function()
        nc_board({ KINSHIP })
        -- SEEDED: nothing at this step can remove the caster today; the path is
        -- defensive, so the removal is written directly.
        driver({
            on_step = function(step)
                if step == "necromancy" then
                    State.units.M = nil
                end
            end,
        })
        local ap_before = State.current_activation.ap
        local calls, r = 0, nil
        APSkills.use_skill("M", "Necromancy", { KINSHIP }, function(res)
            calls = calls + 1
            r = res
        end)
        assert.are.equal(1, calls)
        assert.is_true(r.valid ~= false and r.cancelled == true, tostring(r.reason))
        assert.are.equal(1, count(State.players.player1.discard, KINSHIP))
        assert.are.equal(ap_before - 2, State.current_activation.ap, "no refund")
    end)

    it("FX10. no deploy space on the second pass: cancelled, not refused (no AP back)", function()
        nc_board({ KINSHIP })
        -- SEEDED: Consume Carcass moves nothing, so the space cannot vanish at this
        -- step today; an unreadable caster position stands in for "no space".
        driver({
            on_step = function(step)
                if step == "necromancy" then
                    State.units.M.position = {}
                end
            end,
        })
        local ap_before = State.current_activation.ap
        local calls, r = 0, nil
        APSkills.use_skill("M", "Necromancy", { KINSHIP }, function(res)
            calls = calls + 1
            r = res
        end)
        assert.are.equal(1, calls)
        assert.is_true(r.valid ~= false and r.cancelled == true, tostring(r.reason))
        assert.are.equal(ap_before - 2, State.current_activation.ap, "no refund")
    end)
end)
