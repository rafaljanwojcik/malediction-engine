-- S300: planeval10 fault triage, groups A1 (lua/agent_view.lua option list / choice info / forced rows), B
-- (lua/phases.lua) and C (lua/effects/legacies.lua). Every fixture unit is a REAL CARD_DB row.
--
--   R1  Rushdown's extra attack (cleave_attack, context.source = "Rushdown"): the option list carries one attack row
--       per listed target, no "targets E" row (the bot's generic { targets = { id } } fallback the engine never
--       read), and the row says Rushdown, not "cleave".
--   R2  The engine: an answer naming the target in the wrong shape ({ targets = { id } }) re-raises the prompt
--       (bounded) instead of dropping the grant in silence; "decline" still declines. Same for the retaliation
--       Cleave prompt.
--   H   A push / pull row's Hazardous damage "as it enters" follows the engine's entering rule (terrain.lua: a base
--       that already overlapped the piece at its start is not entering it).
--   S   Stone's Dominance's draw prompt names the Legacy, not "(nil)", and has no ".." before "Choose one".
--   T   Relentless Surge is not offered for a unit whose printed SPD is null (Primal Totem): rules "SPD '-' ->
--       cannot move" (docs/reference/game_rules.md Null Stats); a unit with SPD keeps the offer.
--   N   Speak no Evil's swift row flags an activating enemy with Spell Immunity (the engine asks it and an ignore
--       voids the whole spell: effects/spells_swift.lua _ATTACKER_IMMUNE_EFFECTS.speak_no_evil).
--   K   A Knockback prompt of a unit that also has Pull says a Pull prompt may follow on the same hit.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S300_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local NARTAK = "Nar'Tak Bluebane"
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12, SPD 6
local MASHR = "Mashr"
local TOTEM = "Primal Totem" -- stats: defense 8, health 8 only (no SPD)
local GUARDIAN = "Gateway Guardian" -- Spell Immunity
local WEAVER = "Momentum Weaver" -- Knockback and Pull
local FILLER = "Healing Light"

local saved = {}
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

local function view(me)
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function order_for(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
end

local function activate_door(uid)
    order_for(uid)
    Phases._action_activate(State.units[uid].owner, uid)
end

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local function value_of(AV, o)
    local v = o.send
    if v == nil and o.i then
        v = (AV.cur.list[o.i] or {}).value
    end
    return v
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    APSkills.reset()
    Terrain.reset()
    State.round = 2
    State.current_phase = "action"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.bot_players = {}
    State.initiative = "player1"
    State.active_player = "player2"
    State._on_pending_decision = nil
    State._decision_auto_resolver = nil
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].echo = 20
        State.players[pk].deck = { FILLER, FILLER, FILLER }
    end
    Phases._action_mode = nil
    Phases._charge_skill_armed = nil
    Bot._skill_plan = nil
    Bot.eval_reset()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.set_bot_driving(false)
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State.current_activation = nil
    State.activation_spell_effects = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Phases._charge_skill_armed = nil
    Bot._skill_plan = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end)

---Nar'Tak `N` (player2) charges the Raider `E` (player1) with Rushdown on a forced hit; E survives, so the extra
---attack's prompt is up.
local function rushdown_prompt()
    card_unit("N", "player2", { 0, 1, 0 }, NARTAK)
    card_unit("E", "player1", { 9, 1, 0 }, RAIDER)
    card_unit("A", "player2", { 9, 1, 1.6 }, RAIDER)
    activate_door("N")
    assert.are.equal("action_choose_action", ptype())
    Combat._die_override = 10
    Combat._die_override_persist = true
    State.resolve_decision({
        action = "charge",
        destination = {
            9 - 0.3 - Movement.base_radius_of(State.units.N) - Movement.base_radius_of(State.units.E),
            1,
            0,
        },
        skill_name = "Rushdown",
    })
    local d = State.pending_decision
    assert.are.equal("cleave_attack", d and d.type, "fixture: the Rushdown prompt is up")
    assert.are.equal("Rushdown", d.context.source)
    assert.is_true(Actions.has_free_melee_attack(), "fixture: the grant is held")
    return d
end

-- ===========================================================================
describe("S300 R1: the Rushdown extra-attack option list", function()
    it("one attack row per target, no { targets } row, labelled Rushdown", function()
        local d = rushdown_prompt()
        local AV = view("player2")
        local out = AV.options({ pk = "player2", decision = d })
        local attack_rows, list_rows, decline = 0, 0, 0
        for _, o in ipairs(out or {}) do
            local v = value_of(AV, o)
            if type(v) == "table" and v.targets ~= nil then
                list_rows = list_rows + 1
            elseif type(v) == "table" and v.target_id == "E" then
                attack_rows = attack_rows + 1
                assert.truthy(tostring(o.label):find("Rushdown attack", 1, true), o.label)
                assert.is_nil(tostring(o.label):find("cleave", 1, true), o.label)
            elseif v == "decline" or o.kind == "decline" then
                decline = decline + 1
            end
        end
        assert.are.equal(0, list_rows, AV.json(out))
        assert.are.equal(1, attack_rows, AV.json(out))
        assert.are.equal(1, decline, AV.json(out))
        assert.are.equal(2, #out, AV.json(out))
    end)

    it("control: a plain Cleave prompt keeps the 'cleave' word", function()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        local d = {
            type = "cleave_attack",
            player_key = "player1",
            context = { unit_id = "C", card_name = RAIDER, targets = { { unit_id = "E", attack_type = "melee" } } },
        }
        local AV = view("player1")
        local out = AV.options({ pk = "player1", decision = d })
        local found = false
        for _, o in ipairs(out or {}) do
            local v = value_of(AV, o)
            assert.is_false(type(v) == "table" and v.targets ~= nil, AV.json(out))
            if type(v) == "table" and v.target_id == "E" then
                found = true
                assert.truthy(tostring(o.label):find("^cleave "), o.label)
            end
        end
        assert.is_true(found, AV.json(out))
    end)
end)

-- ===========================================================================
describe("S300 R2: an unrecognised cleave_attack answer never declines in silence", function()
    it("{ targets = { E } } re-raises the Rushdown prompt; the grant stays; 'decline' declines", function()
        rushdown_prompt()
        local attacks = 0
        stub(Actions, "perform_attack", function()
            attacks = attacks + 1
        end)
        State.resolve_decision({ targets = { "E" } })
        assert.are.equal("cleave_attack", ptype())
        assert.are.equal(0, attacks)
        assert.is_true(Actions.has_free_melee_attack(), "the grant is not dropped")
        State.resolve_decision("decline")
        assert.are_not.equal("cleave_attack", ptype())
        assert.is_false(Actions.has_free_melee_attack())
        assert.are.equal(0, attacks)
    end)

    it("the re-raise is bounded: the same wrong answer gives up and drops the grant once", function()
        rushdown_prompt()
        stub(Actions, "perform_attack", function() end)
        local n = 0
        while ptype() == "cleave_attack" and n < 10 do
            State.resolve_decision({ targets = { "E" } })
            n = n + 1
        end
        assert.is_true(n > 1 and n < 10, "re-raised, then gave up (" .. n .. ")")
        assert.is_false(Actions.has_free_melee_attack())
    end)

    it("a valid pair still attacks", function()
        rushdown_prompt()
        local got = nil
        stub(Actions, "perform_attack", function(uid, tid, at)
            got = { uid, tid, at }
        end)
        State.resolve_decision({ target_id = "E", attack_type = "melee" })
        assert.are.same({ "N", "E", "melee" }, got)
    end)

    it("the retaliation Cleave prompt re-raises a { targets } answer; 'decline' hands back", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        stub(Phases, "_get_cleave_targets", function()
            return { { unit_id = "E", attack_type = "melee" } }
        end)
        local free = 0
        stub(Actions, "_resolve_free_attack", function()
            free = free + 1
        end)
        local back = 0
        Phases._drain_retaliation_cleave("R", function()
            back = back + 1
        end)
        assert.are.equal("cleave_attack", ptype())
        State.resolve_decision({ targets = { "E" } })
        assert.are.equal("cleave_attack", ptype())
        assert.are.equal(0, back)
        assert.are.equal(0, free)
        State.resolve_decision("decline")
        assert.are.equal(1, back)
        assert.are.equal(0, free)
    end)

    -- S322 (review cover gap): the unit_id arm of _cleave_misshaped_attack
    it("{ unit_id = E } re-raises the Rushdown prompt; the grant stays", function()
        rushdown_prompt()
        local attacks = 0
        stub(Actions, "perform_attack", function()
            attacks = attacks + 1
        end)
        State.resolve_decision({ unit_id = "E" })
        assert.are.equal("cleave_attack", ptype())
        assert.are.equal(0, attacks)
        assert.is_true(Actions.has_free_melee_attack(), "the grant is not dropped")
    end)

    -- S322 (review cover gap): the _note_prompt_raised at the top of _drain_retaliation_cleave. Each fresh
    -- retaliation Cleave prompt starts its own count: the same misshaped answer gives up after as many answers the
    -- second time as the first, and hands back once each time.
    it("a fresh retaliation Cleave prompt starts its own bound; each gives up once and hands back", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        stub(Phases, "_get_cleave_targets", function()
            return { { unit_id = "E", attack_type = "melee" } }
        end)
        local free = 0
        stub(Actions, "_resolve_free_attack", function()
            free = free + 1
        end)
        local function run()
            local back, n = 0, 0
            Phases._drain_retaliation_cleave("R", function()
                back = back + 1
            end)
            while ptype() == "cleave_attack" and n < 10 do
                State.resolve_decision({ targets = { "E" } })
                n = n + 1
            end
            return n, back
        end
        local n1, back1 = run()
        assert.is_true(n1 > 1 and n1 < 10, "re-raised, then gave up (" .. n1 .. ")")
        assert.are.equal(1, back1)
        local n2, back2 = run()
        assert.are.equal(n1, n2, "the second prompt's bound starts afresh")
        assert.are.equal(1, back2)
        assert.are.equal(0, free)
    end)
end)

-- ===========================================================================
describe("S300 H: a push row's Hazardous 'as it enters' follows the engine's entering rule", function()
    local function hazard(guid, cx, cz, half)
        Terrain.register_terrain({
            guid = guid,
            card_name = "Noxious Test",
            position = { cx, 0, cz },
            radius = half,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
    end

    local function push_rows(AV, stop_z)
        stub(Movement, "forced_move_stop", function(_tid, _dx, _dz, want)
            return { distance_inches = want, stop_pos = { 0, 1, stop_z(want) } }
        end)
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { target_id = "t", attacker_id = "a", max_inches = 1, pending_damage = 2 },
        }
        return AV.full_options({ pk = "player1", decision = d })
    end

    it("a target already standing in the piece, pushed within it: nothing as it enters", function()
        card_unit("a", "player1", { 0, 1, -3 }, MASHR)
        card_unit("t", "player2", { 0, 1, 0 }, MASHR)
        hazard("hz", 0, 0, 4)
        local AV = view("player1")
        local rows = push_rows(AV, function(k)
            return k
        end)
        local txt = tostring(rows[1].text)
        assert.is_nil(txt:find("3 as it enters", 1, true), txt)
        assert.truthy(txt:find("Hazardous 3", 1, true), txt)
        assert.truthy(txt:find("3 if it starts its activation there", 1, true), txt)
    end)

    it("control: a target pushed into the piece from outside takes 3 as it enters", function()
        card_unit("a", "player1", { 0, 1, -6 }, MASHR)
        card_unit("t", "player2", { 0, 1, -4.2 }, MASHR)
        hazard("hz", 0, 0, 3)
        local AV = view("player1")
        local rows = push_rows(AV, function(_k)
            return -2.4
        end)
        local txt = tostring(rows[1].text)
        assert.truthy(txt:find("Hazardous 3: 3 as it enters, 3 more", 1, true), txt)
    end)
end)

-- ===========================================================================
describe("S300 S: Stone's Dominance's draw prompt", function()
    it("names the Legacy, no '(nil)', no '..'", function()
        local d = {
            type = "ability_choice",
            player_key = "player1",
            context = {
                source = "Stone's Dominance",
                card_name = "Guise of the Videre",
                text = "An attack of your ally dealt 9 damage (8+): you may draw a card.",
                options = {
                    { key = "draw", label = "Draw a card" },
                    { key = "decline", label = "Decline", decline = true },
                },
                default = "decline",
            },
        }
        local AV = view("player1")
        local s = AV.CHOICE_INFO.ability_choice({ pk = "player1", decision = d }, d, d.context)
        assert.is_nil(s:find("nil", 1, true), s)
        assert.is_nil(s:find("..", 1, true), s)
        assert.truthy(s:find("STONE'S DOMINANCE (Guise of the Videre)", 1, true), s)
        assert.truthy(s:find("draw a card. Choose one", 1, true), s)
    end)
end)

-- ===========================================================================
describe("S300 T: Relentless Surge and a unit with no SPD", function()
    it("a Primal Totem's activation raises no Relentless Surge prompt", function()
        Legacies.register("player1", "Relentless Surge")
        card_unit("tot", "player1", { 0, 1, 0 }, TOTEM)
        card_unit("foe", "player2", { 0, 1, 14 }, RAIDER)
        State.players.player1.hand = { FILLER }
        assert.is_true(Combat.printed_stat_is_null("tot", "spd"), "fixture: the Totem's SPD is null")
        activate_door("tot")
        assert.are_not.equal("relentless_surge", ptype())
        for _, q in ipairs(State._decision_queue or {}) do
            assert.are_not.equal("relentless_surge", q.type)
        end
        assert.are.same({ FILLER }, State.players.player1.hand)
    end)

    it("control: a unit with SPD is offered the Surge", function()
        Legacies.register("player1", "Relentless Surge")
        card_unit("mover", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player2", { 0, 1, 14 }, RAIDER)
        State.players.player1.hand = { FILLER }
        activate_door("mover")
        assert.are.equal("relentless_surge", ptype())
    end)
end)

-- ===========================================================================
describe("S300 N: Speak no Evil on an activating enemy with Spell Immunity", function()
    local function window(enemy_card)
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("g", "player2", { 0, 1, 10 }, enemy_card)
        State.players.player1.hand = { "Speak no Evil" }
        order_for("g")
        local r = Actions.begin_activation("g")
        assert.is_true(r and r.valid ~= false, "fixture: g activates")
        State.pending_decision = nil
        State._decision_queue = {}
        return {
            type = "swift_reaction",
            player_key = "player1",
            context = {
                window_type = "enemy_activation_start",
                available_swifts = { "Speak no Evil" },
                trigger_context = { unit_id = "g" },
                unit_id = "g",
            },
        }
    end

    it("the row says the enemy may ignore it", function()
        local d = window(GUARDIAN)
        local AV = view("player1")
        local rows = AV.full_options({ pk = "player1", decision = d })
        local row = nil
        for _, o in ipairs(rows) do
            if o.card == "Speak no Evil" then
                row = o
            end
        end
        assert.is_table(row, AV.json(rows))
        assert.are.equal(AV.code("g"), row.immune, AV.json(row))
        assert.truthy(tostring(row.text):find("SPELL IMMUNITY: " .. AV.code("g"), 1, true), row.text)
    end)

    it("control: an enemy without Spell Immunity gets no flag", function()
        local d = window(RAIDER)
        local AV = view("player1")
        local rows = AV.full_options({ pk = "player1", decision = d })
        for _, o in ipairs(rows) do
            if o.card == "Speak no Evil" then
                assert.is_nil(o.immune)
                assert.is_nil(tostring(o.text):find("SPELL IMMUNITY", 1, true), o.text)
            end
        end
    end)
end)

-- ===========================================================================
describe("S300 K: a Knockback prompt names the Pull that may follow", function()
    it("a Momentum Weaver's Knockback prompt says a Pull prompt may follow", function()
        card_unit("w", "player1", { 0, 1, 0 }, WEAVER)
        card_unit("t", "player2", { 0, 1, 6 }, RAIDER)
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { attacker_id = "w", target_id = "t", max_inches = 4, pending_damage = 3 },
        }
        local AV = view("player1")
        local s = AV.CHOICE_INFO.knockback_decision({ pk = "player1", decision = d }, d, d.context)
        assert.truthy(tostring(s):find("KNOCKBACK", 1, true), s)
        assert.truthy(tostring(s):find("a Pull", 1, true), s)
    end)

    it("control: Knockback without Pull says nothing of a Pull", function()
        card_unit("w", "player1", { 0, 1, 0 }, WEAVER)
        card_unit("t", "player2", { 0, 1, 6 }, RAIDER)
        local orig = EffectRegistry.has_skill
        stub(EffectRegistry, "has_skill", function(uid, name)
            if name == "Pull" then
                return nil
            end
            return orig(uid, name)
        end)
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { attacker_id = "w", target_id = "t", max_inches = 4, pending_damage = 3 },
        }
        local AV = view("player1")
        local s = AV.CHOICE_INFO.knockback_decision({ pk = "player1", decision = d }, d, d.context)
        assert.is_nil(tostring(s):find("Pull", 1, true), s)
    end)
end)
