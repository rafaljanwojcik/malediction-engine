-- S278: view GAPS (one short conditional line each) from round 7 of the pilot reports (scratchpad triage
-- faults7/triage.md, group 1).
-- Every fixture unit is a REAL CARD_DB row; decisions are the engine's own (raised by the engine, or built with the
-- fields its raiser sets).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S278_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12, Dash, Nimble, pow h4/g2
local GREED = "Tragedy of Greed" -- a Spirit
local GRIZA = "Griza, Lingering Wound" -- Spirit Master
local ARTILLERIST = "Conclave Artillerist" -- Spell Strike, a shooter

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
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    State.husks = {}
    State.activation_spell_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.activation_spell_effects = {}
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV.cur = AV.cur or { id = 0 }
    return AV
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
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local SHIELDMAGE = "Akhenzan Shieldmage" -- Resistance 1
local RAPTOR = "Bloodfeast Raptor" -- Dire 3
local PENITENT = "Revalis Penitent" -- Decaying 2
local PRIEST = "Valcarist Priest" -- Heal
local INGOR = "In'Gor, the Spiritbound" -- Regeneration

local function info_of(AV, d, pk)
    local s = AV.prompt_info({ pk = pk or "player1", kind = "decision", decision = d }, d, d.context or {}, {})
    return type(s) == "table" and table.concat(s, " | ") or tostring(s or "")
end

describe("S278 gaps: activation damage", function()
    before_each(fresh)
    after_each(teardown)

    it("G34. Decaying to 1-2 hp: the next forced activation is named lethal", function()
        card_unit("p", "player1", { 0, 1, 0 }, PENITENT, 3)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        local AV = view("player1")
        local ad = AV.activation_damage("p")
        assert.truthy(ad and ad.text:find("its activation next round defeats it", 1, true), AV.json(ad or {}))
        State.units.p.health = 9
        AV = view("player1")
        ad = AV.activation_damage("p")
        assert.is_nil(ad and ad.text:find("next round defeats", 1, true), AV.json(ad or {}))
    end)

    it(
        "G34 boundary. Decaying leaves exactly its own level: the next activation's damage lands on 0, lethal",
        function()
            -- verifier item 4d: hp 4, Decaying 2 -> 2; next round 2 - 2 = 0 is defeat (the <= 0 boundary)
            card_unit("p", "player1", { 0, 1, 0 }, PENITENT, 4)
            card_unit("e", "player2", { 20, 1, 0 }, MASHR)
            local AV = view("player1")
            local ad = AV.activation_damage("p")
            assert.truthy(ad and ad.text:find("(hp 4 -> 2", 1, true), "PRECONDITION: Decaying 2: " .. AV.json(ad or {}))
            assert.truthy(ad.text:find("its activation next round defeats it", 1, true), AV.json(ad))
            -- one more health (hp 5 -> 3, next round 3 - 2 = 1) survives it
            State.units.p.health = 5
            AV = view("player1")
            ad = AV.activation_damage("p")
            assert.truthy(ad and ad.text:find("(hp 5 -> 3", 1, true), "PRECONDITION: " .. AV.json(ad or {}))
            assert.is_nil(ad.text:find("next round defeats", 1, true), AV.json(ad))
        end
    )

    it("G55. an aura's damage net of Resistance says the printed level and the reduction", function()
        card_unit("m", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("r", "player2", { 1.6, 1, 0 }, RAPTOR)
        Engagement.update()
        local AV = view("player1")
        local ad = AV.activation_damage("m")
        assert.is_table(ad, "PRECONDITION: Dire reaches it")
        assert.truthy(ad.text:find("(3 - 1 Resistance)", 1, true), ad.text)
    end)
end)

describe("S278 gaps: prompts and lines", function()
    before_each(fresh)
    after_each(teardown)

    it("G40. the enemy's Persist answer names the unit and what it does", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.6, 1, 0 }, "Dead-at-Arms", 1)
        local AV = view("player1")
        local d = { type = "persist", unit_id = "e", player_key = "player2", context = { target_id = "e", amount = 4 } }
        local t = AV.opp_answer_text(d, "persist", { persist = true }, "persist")
        -- S292: the unit is a seat-neutral mark, so each seat reads its own id.
        assert.truthy(tostring(t):find("\1e\1 (Dead-at-Arms) uses Persist", 1, true), tostring(t))
    end)

    it("G43. a free-hit offer says it is a free hit", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.4, 1, 0 }, MASHR)
        local AV = view("player1")
        local d = {
            type = "retaliation_offer",
            player_key = "player1",
            unit_id = "m",
            context = { kind = "free_hit", retaliator_card = MASHR, target_card = MASHR, target_id = "e" },
        }
        local st = AV.prompt_stakes(d)
        assert.truthy(tostring(st and st.attacks_note):find("why: a free hit (rules 6.6", 1, true), AV.json(st or {}))
    end)

    it("G46. a ward's prevented line gives the damage left after the other reductions", function()
        card_unit("m", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        local AV = view("player1")
        local got = {}
        AV.install_prevent_log(function(txt)
            got[#got + 1] = txt
        end)
        Spells.arm_activation_effect("resonant_guard", { target_id = "m", spell_count = 2 })
        Combat.apply_damage("m", 4, { source = "spell" })
        local all = table.concat(got, " | ")
        assert.truthy(all:find("prevented", 1, true), "PRECONDITION: the ward's line: " .. all)
        -- 4 damage, a ward of 2 and Resistance 1 (in either order): it takes 1
        assert.truthy(all:find("its other reductions took 1: it takes 1", 1, true), all)
        AV._prevent_hooked = nil
    end)

    it("G51. a damaged ally out of Heal's reach is named with its distance", function()
        card_unit("h", "player1", { 0, 1, 0 }, PRIEST)
        card_unit("a", "player1", { 12, 1, 0 }, MASHR, 2)
        card_unit("e", "player2", { -20, 1, 0 }, MASHR)
        local AV = view("player1")
        local d = {
            type = "action_select_skill_target",
            player_key = "player1",
            context = { unit_id = "h", skill_name = "Heal", valid_targets = { { unit_id = "h" } } },
        }
        local t = info_of(AV, d)
        assert.truthy(t:find("NOT A TARGET of Heal", 1, true) and t:find(AV.code("a"), 1, true), t)
    end)

    it("G54. a shooter placed engaged is told its shots draw free hits", function()
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR)
        local AV = view("player1")
        local f = AV.deploy_point_facts("player1", ARTILLERIST, { 0, 1, 0 }, 0.6, true)
        assert.truthy(f and f.text:find("a shooter", 1, true), AV.json(f or {}))
        local g = AV.deploy_point_facts("player1", MASHR, { 0, 1, 0 }, 0.6, true)
        assert.is_nil(g and g.text:find("a shooter", 1, true), AV.json(g or {}))
    end)

    it("G58. Echo of Sarstan names the deck's spells it cannot find", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        State.players.player1.deck = { "Pact of Demise", "Healing Light" }
        local AV = view("player1")
        local d = { type = "echo_of_sarstan", player_key = "player1", context = {} }
        local t = info_of(AV, d)
        assert.truthy(t:find("not searchable here (basic or elite spells only): Pact of Demise (unique)", 1, true), t)
    end)

    it("G61. Deadly Bargain's return of a Spirit its echo cannot deploy says so", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA, 1)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        State.players.player1.echo = 3
        local AV = view("player1")
        local prompt = Spells.DEFINITIONS["Deadly Bargain"].target_slots[2].prompt
        local w = AV.bargain_spirit_note("player1", GREED, prompt)
        assert.truthy(tostring(w):find("no deploy step will follow", 1, true), tostring(w))
        State.players.player1.echo = 20
        assert.is_nil(AV.bargain_spirit_note("player1", GREED, prompt))
    end)

    it("G64. Somber Surrender's top amount is marked lethal", function()
        local AV = view("player1")
        local d = {
            type = "action_select_spell_slot_number",
            player_key = "player1",
            context = {
                card_name = "Somber Surrender",
                prompt = "Somber Surrender — how much damage?",
                options = { { value = 1, label = "1" }, { value = 2, label = "2" }, { value = 3, label = "3" } },
            },
        }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local top = nil
        for _, o in ipairs(opts or {}) do
            if tostring(o.label):find("^amount 3") then
                top = o
            end
        end
        assert.truthy(top and tostring(top.text):find("all its health: defeats it", 1, true), AV.json(opts or {}))
    end)
end)

describe("S278 gaps: menus and plans", function()
    before_each(fresh)
    after_each(teardown)

    it("G48. a channel the echo cannot pay is named with its price", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.4, 1, 0 }, MASHR)
        State.players.player1.hand = { "Valorous Command" }
        State.players.player1.echo = 1
        activate("a")
        Phases._prompt_action()
        local AV = view("player1")
        local d = State.pending_decision
        AV.options({ pk = "player1", kind = "decision", decision = d })
        local g = AV.json(AV.cur.gated or {})
        assert.truthy(g:find("cast Valorous Command", 1, true) and g:find("echo 1", 1, true), g)
    end)

    it("G57b. Griza at hp up to the cost: the cast row says echo pays", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA, 2)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR)
        State.players.player1.hand = { "Valorous Command" }
        activate("g")
        Phases._prompt_action()
        local AV = view("player1")
        local d = State.pending_decision
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.kind == "spell" and o.card == "Valorous Command" then
                row = o
            end
        end
        -- verifier item 2: a missing precondition fails, it never goes pending
        assert.is_table(row, "PRECONDITION: a Valorous Command row in this fixture")
        assert.truthy(
            tostring(row.text):find("paid with echo: Soul Sacrifice needs health above the cost", 1, true),
            AV.json(row)
        )
    end)

    it("G60. a charge landing near a husk says how far from it", function()
        State.husks.h1 = { husk_id = "h1", position = { 8, 1, 2 }, active = true }
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 8, 1, 0 }, MASHR)
        activate("a")
        Phases._prompt_action()
        local AV = view("player1")
        local d = State.pending_decision
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.kind == "charge" and o.target == AV.code("b") then
                row = o
            end
        end
        assert.is_table(row, "PRECONDITION: a charge")
        assert.truthy(tostring(row.text):find("from h1 (claim range 1", 1, true), AV.json(row))
    end)

    it("G47. a granted move of the active unit with AP left offers 'move to reach'", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 5, 1, 0 }, MASHR)
        activate("a")
        local AV = view("player1")
        local d = {
            type = "action_granted_move",
            player_key = "player1",
            context = { unit_id = "a", card_name = MASHR, no_retaliation = false, max_inches = 6 },
        }
        State.pending_decision = d
        local found = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if tostring(o.label):find("move to reach " .. AV.code("e"), 1, true) then
                found = o
            end
        end
        assert.is_table(found)
        -- review L10: the form a plan step types ("move to reach E1 melee"), never "(melee)" (a card name to the
        -- bridge), with the row's enemy and kind as fields
        assert.are.equal("move to reach " .. AV.code("e") .. " melee", found.label)
        assert.are.equal(AV.code("e"), found.reach_target)
        assert.are.equal("melee", found.reach_kind)
    end)

    it("G31. a granted-attack card in hand is named in the kill plan", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.4, 1, 0 }, MASHR)
        State.players.player1.hand = { "Valorous Command" }
        activate("a")
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        assert.truthy(kp.text:find("Valorous Command (2): an attack by", 1, true), kp.text)
    end)

    it("G31 Rebounding Throw. only an ally holding an item is named (the card throws an item)", function()
        -- verifier item 4e: b holds Feral Gauntlets, a and c hold nothing; all three are within 6" of the target
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("b", "player1", { 0, 1, 3 }, MASHR)
        assert(EffectRegistry.equip_attachment("b", "Feral Gauntlets", nil, { reason = "transfer" }))
        card_unit("c", "player1", { 0, 1, -3 }, MASHR)
        card_unit("e", "player2", { 1.4, 1, 0 }, MASHR)
        State.players.player1.hand = { "Rebounding Throw" }
        activate("a")
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        local line = kp.text:match("Rebounding Throw %([^)]*%): a ranged attack with %+2 POW by [^;\n]*")
        assert.truthy(line, "PRECONDITION: the card is named: " .. kp.text)
        assert.truthy(line:find(AV.code("b"), 1, true), line)
        assert.is_nil(line:find(AV.code("a"), 1, true), line)
        assert.is_nil(line:find(AV.code("c"), 1, true), line)
    end)

    it("G35. the target's Regeneration between steps is named, also when it starts the plan unhurt", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 0, 1, 3 }, RAIDER)
        -- review L2: at full health (b1i_s7's In'Gor), where AB.activation_damage alone gives no fact
        card_unit("i", "player2", { 1.6, 1, 1.5 }, INGOR)
        assert.are.equal(State.units.i.max_health, State.units.i.health, "PRECONDITION: unhurt")
        State.initiative = "player2"
        State.active_player = "player2"
        local AV = view("player1")
        local kp = AV.kill_plan("i")
        assert.truthy(kp.text:find("turn order: 1 enemy activation", 1, true), "PRECONDITION: " .. kp.text)
        local line = kp.text:match("ACTIVATION HEAL %(not in the chance above%): [^\n]*")
        assert.truthy(line and line:find(AV.code("i") .. " recovers up to", 1, true), kp.text)
        assert.truthy(line:find("(Regeneration +", 1, true), line)
    end)
end)
