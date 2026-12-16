-- S205 (Nar'Tak stage 8): Heavy -- Helena, Bane of the Striga.
--
--   "Heavy: Whenever a forced movement would affect this unit, it may ignore that effect. (Pushing, pulling,
--   placing, and swapping are forced movement effects.)"
--
-- Rulings (docs/decisions.md, Nar'Tak stage 8; plan ruling 11):
--   * no prompt: a forced move of a Heavy unit caused by an ENEMY's effect is always ignored, by its own side's
--     effect always made (a recorded simplification of "may");
--   * only the movement is ignored: the damage and the other parts of the same effect still apply;
--   * the effect's controller is passed to the primitives (`opts.by`: a seat or a unit), never guessed from the
--     active player; a swap with a Heavy unit an enemy's effect would move does not happen at all (both stay);
--   * an ignored move moves nothing, fires no on_move_resolved (so "pulled by it" follow-ups do not fire) and says
--     so in chat and the game log.
--
-- One test per forced-move site (Movement.force_push / force_pull / teleport_unit and the two swaps), and a source
-- fence: every production call passes its controller.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local HELENA = "Helena, Bane of the Striga" -- Heavy, hp 18
local RAIDER = "Boneclaw Raider" -- hp 12
local MAULER = "Cabra Mauler" -- Knockback 4, acc 3
local WEAVER = "Momentum Weaver" -- Pull 5, Knockback 5, rng 10
local ATHAN = "Athan, Prime Decimator" -- Focused Blast, Repelled 4
local BEHEMOTH = "Behemoth Khuyakine" -- Relocate 2
local NARIEV = "Nariev, Master of the Grotesque" -- Swap Spellbound
local SENTINEL = "Arcane Sentinel" -- a Spellbound unit
local PUMMELER = "Anga Pummeler" -- Tremor 2

local said, moves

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
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local saved_print
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    said = {}
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    moves = {}
    Events.on("on_move_resolved", function(p)
        moves[#moves + 1] = tostring(p.unit_id) .. ":" .. tostring(p.force_type)
    end, { source_id = "s205_heavy_moves", priority = 99 })
end)

after_each(function()
    _G.printToAll = saved_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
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

local function grant_heavy(id)
    EffectRegistry.grant_skill(id, { source_id = "s205_heavy_grant:" .. id, skill_name = "Heavy", level = 1 })
end

local function x(id)
    local p = State.units[id].position
    return p[1] or p.x
end

local function z(id)
    local p = State.units[id].position
    return p[3] or p.z
end

local function near(a, b, eps)
    return math.abs(a - b) <= (eps or 0.01)
end

local function begin(uid)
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

local function moved(id)
    for _, m in ipairs(moves) do
        if m:sub(1, #id + 1) == id .. ":" then
            return true
        end
    end
    return false
end

local function heavy_lines()
    local n = 0
    for _, l in ipairs(said) do
        if l:find("is Heavy and ignores", 1, true) then
            n = n + 1
        end
    end
    return n
end

-- =========================================================================
describe("S205 Heavy: the rule", function()
    it("H0. Heavy is implemented (a builtin read at the move) and Helena has it", function()
        assert.is_true(EffectRegistry.is_skill_implemented("Heavy"))
        card_unit("he", "player2", { 0, 1, 0 }, HELENA)
        assert.is_truthy(EffectRegistry.has_skill("he", "Heavy"))
    end)

    it("H1. heavy_ignores: an enemy's effect (seat or unit) yes; own side's, none, or no Heavy: no", function()
        card_unit("he", "player2", { 0, 1, 0 }, HELENA)
        card_unit("own", "player2", { 0, 1, 5 }, RAIDER)
        card_unit("foe", "player1", { 5, 1, 0 }, RAIDER)
        assert.is_true(Movement.heavy_ignores("he", "player1"))
        assert.is_true(Movement.heavy_ignores("he", "foe"))
        assert.is_false(Movement.heavy_ignores("he", "player2"))
        assert.is_false(Movement.heavy_ignores("he", "own"))
        assert.is_false(Movement.heavy_ignores("he", nil))
        assert.is_false(Movement.heavy_ignores("own", "player1"), "no Heavy")
        assert.is_false(Movement.heavy_ignores("nobody", "player1"))
    end)
end)

-- =========================================================================
describe("S205 Heavy: the primitives", function()
    it("H2. force_push by an enemy: nothing moves, no event, one line; own side, or no Heavy: moves", function()
        card_unit("he", "player2", { 2, 1, 0 }, HELENA)
        card_unit("rd", "player2", { 2, 1, 6 }, RAIDER)
        local r = Movement.force_push("he", { 0, 1, 0 }, 2, { by = "player1" })
        assert.is_false(r.moved)
        assert.is_true(r.heavy)
        assert.are.equal(0, r.moved_inches)
        assert.is_true(near(x("he"), 2))
        assert.is_false(moved("he"))
        assert.are.equal(1, heavy_lines(), chat())
        assert.is_truthy(chat():find("Helena, Bane of the Striga is Heavy and ignores the push", 1, true), chat())

        local r2 = Movement.force_push("he", { 0, 1, 0 }, 2, { by = "player2" })
        assert.is_true(r2.moved)
        assert.is_true(moved("he"))

        local r3 = Movement.force_push("rd", { 0, 1, 6 }, 2, { by = "player1" })
        assert.is_true(r3.moved)
    end)

    it("H3. force_pull by an enemy is ignored (no Trapjaw-style follow-up); by its own side it pulls", function()
        card_unit("he", "player2", { 6, 1, 0 }, HELENA)
        card_unit("wv", "player1", { 0, 1, 0 }, WEAVER)
        local r = Movement.force_pull("he", { 0, 1, 0 }, 3, 1.6, { puller_id = "wv", by = "player1" })
        assert.is_false(r.moved)
        assert.is_true(r.heavy)
        assert.is_true(near(x("he"), 6))
        assert.is_false(moved("he"), "no on_move_resolved: nothing 'pulled by it' happened")
        assert.is_truthy(chat():find("ignores the pull", 1, true), chat())
        local r2 = Movement.force_pull("he", { 0, 1, 0 }, 3, 1.6, { by = "player2" })
        assert.is_true(r2.moved)
    end)

    it("H4. teleport_unit (a place) by an enemy is ignored; by its own side it places", function()
        card_unit("he", "player2", { 0, 1, 0 }, HELENA)
        local r = Movement.teleport_unit("he", { 5, 1, 5 }, { by = "player1" })
        assert.is_false(r.moved)
        assert.is_true(r.heavy)
        assert.is_true(near(x("he"), 0))
        assert.is_truthy(chat():find("ignores the place", 1, true), chat())
        local r2 = Movement.teleport_unit("he", { 5, 1, 5 }, { by = "player2" })
        assert.is_true(r2.moved)
        assert.is_true(near(x("he"), 5))
    end)

    it("H5. a swap: one Heavy unit an enemy's effect would move blocks the whole swap; own side's swap goes", function()
        card_unit("he", "player2", { 0, 1, 0 }, HELENA)
        card_unit("rd", "player1", { 5, 1, 0 }, RAIDER)
        assert.is_true(Movement.heavy_blocks_swap("rd", "he", "player1"))
        assert.is_truthy(chat():find("ignores the swap", 1, true), chat())
        assert.is_false(Movement.heavy_blocks_swap("rd", "he", "player2"))
        card_unit("r2", "player2", { 0, 1, 6 }, RAIDER)
        assert.is_false(Movement.heavy_blocks_swap("rd", "r2", "player1"), "no Heavy unit")
    end)
end)

-- =========================================================================
describe("S205 Heavy: every forced-move site", function()
    it("K1. Knockback (an enemy's free hit): no push prompt, Helena stays, the hit still lands", function()
        card_unit("mm", "player1", { 0, 1, 0 }, MAULER)
        card_unit("he", "player2", { 1.6, 1, 0 }, HELENA)
        begin("he")
        local asked = {}
        State._decision_auto_resolver = function(d)
            asked[#asked + 1] = d.type
            if d.type == "knockback_decision" then
                return 4
            end
            return nil
        end
        Combat._die_override = 20
        Combat._die_override_persist = true
        Combat.resolve_retaliation("mm", "he", function() end, "free_hit")
        for _, t in ipairs(asked) do
            assert.are_not.equal("knockback_decision", t)
        end
        assert.is_true(near(x("he"), 1.6))
        assert.is_true(State.units.he.health < 18, "the hit still lands")
        assert.are.equal(1, heavy_lines(), chat())
    end)

    it("K1c. control: the same free hit on a Raider asks and pushes", function()
        card_unit("mm", "player1", { 0, 1, 0 }, MAULER)
        card_unit("rd", "player2", { 1.6, 1, 0 }, RAIDER, 40)
        begin("rd")
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "knockback_decision" then
                asked = asked + 1
                return 2
            end
            return nil
        end
        Combat._die_override = 20
        Combat._die_override_persist = true
        Combat.resolve_retaliation("mm", "rd", function() end, "free_hit")
        assert.are.equal(1, asked)
        assert.is_true(x("rd") > 3)
    end)

    it("P1. Pull (an enemy bearer's ranged hit): no pull prompt, Helena stays", function()
        card_unit("wv", "player1", { 0, 1, 0 }, WEAVER)
        card_unit("he", "player2", { 8, 1, 0 }, HELENA)
        card_unit("rd", "player2", { 8, 1, 6 }, RAIDER)
        local asked = {}
        State._decision_auto_resolver = function(d)
            asked[#asked + 1] = d.type .. ":" .. tostring(d.context and d.context.target_id)
            if d.type == "pull_decision" then
                return 5
            end
            return nil
        end
        for _, tid in ipairs({ "he", "rd" }) do
            local ev = {
                attacker_id = "wv",
                target_id = tid,
                attack_type = "ranged",
                result = { result_type = "hit", damage = 1, is_critical = false },
                defeated = false,
                retaliators = {},
                continuations = {},
            }
            Events.fire("on_attack_resolved", ev)
            for _, cont in ipairs(ev.continuations) do
                cont(function() end)
            end
        end
        assert.are.same({ "pull_decision:rd" }, asked, "only the Raider is asked about")
        assert.is_true(near(x("he"), 8))
        assert.is_true(x("rd") < 8, "control: the Raider is pulled")
    end)

    it("R1. Repelled pushes its own bearer even when it is Heavy (its own effect)", function()
        card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER, 40)
        grant_heavy("at")
        begin("at")
        Combat._die_override = 15
        Combat._die_override_persist = true
        State._decision_auto_resolver = function()
            return nil
        end
        APSkills.use_skill("at", "Focused Blast", { "en" }, function() end)
        assert.is_true(x("at") < -1, "pushed 4 inches away: " .. tostring(x("at")) .. "\n" .. chat())
        assert.are.equal(0, heavy_lines())
    end)

    it("T1. Teleport (Umbral Cloak) places its own Heavy bearer", function()
        card_unit("he", "player1", { 0, 1, 0 }, HELENA)
        EffectRegistry.equip_attachment("he", "Umbral Cloak")
        begin("he")
        local res
        APSkills.use_skill("he", "Teleport", { { 6, 1, 4 } }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, chat())
        assert.is_true(near(x("he"), 6))
    end)

    it("RL1. Relocate places its own Heavy bearer, and the blast still deals its damage", function()
        card_unit("bh", "player1", { 0, 1, 0 }, BEHEMOTH)
        card_unit("en", "player2", { 7.6, 1, 0 }, RAIDER)
        grant_heavy("bh")
        begin("bh")
        local res
        APSkills.use_skill("bh", "Relocate", { { 6, 1, 0 } }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason) .. chat())
        assert.is_true(near(x("bh"), 6))
        assert.are.equal(10, State.units.en.health)
    end)

    it("SS1. Swap Spellbound swaps with its own Heavy Spellbound ally", function()
        card_unit("na", "player1", { 0, 1, 0 }, NARIEV)
        card_unit("sb", "player1", { 4, 1, 0 }, SENTINEL)
        grant_heavy("sb")
        begin("na")
        local res
        APSkills.use_skill("na", "Swap Spellbound", { "sb" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.is_true(near(x("na"), 4))
        assert.is_true(near(x("sb"), 0))
    end)

    it("TR1. Tremor: the enemy Helena takes the damage and stays; its own side's Helena is pushed", function()
        card_unit("pm", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("he", "player2", { 1.6, 1, 0 }, HELENA)
        card_unit("h2", "player1", { -1.6, 1, 0 }, HELENA)
        begin("pm")
        local res
        APSkills.use_skill("pm", "Tremor", {}, function(r)
            res = r
        end)
        local guard = 0
        while State.pending_decision and guard < 5 do
            guard = guard + 1
            local d = State.pending_decision
            local pick = nil
            for _, o in ipairs((d.context or {}).valid_targets or {}) do
                pick = pick or (type(o) == "table" and o.unit_id) or o
            end
            State.resolve_decision({ target_id = pick })
        end
        assert.is_table(res, chat())
        assert.are.equal(16, State.units.he.health)
        assert.are.equal(16, State.units.h2.health)
        assert.is_true(near(x("he"), 1.6), "the enemy Helena stays")
        assert.is_true(x("h2") < -3, "its own Helena is pushed: " .. tostring(x("h2")))
        assert.are.equal(1, heavy_lines(), chat())
    end)

    it("HB1. Heartstab Blast: the enemy Helena takes 3 and stays; the caster's own Helena is pushed", function()
        card_unit("cs", "player1", { -8, 1, -8 }, RAIDER)
        card_unit("ally", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("he", "player2", { 1.6, 1, 0 }, HELENA)
        card_unit("h2", "player1", { -1.6, 1, 0 }, HELENA)
        begin("cs")
        State.players.player1.hand = { "Heartstab Blast" }
        State.players.player1.echo = 10
        State._decision_auto_resolver = function()
            return nil
        end
        Spells.play_spell("player1", "Heartstab Blast", { "ally" })
        assert.are.equal(15, State.units.he.health, chat())
        assert.is_true(near(x("he"), 1.6))
        assert.is_true(x("h2") < -3)
    end)

    it("TK1. Telekinesis: an enemy Helena is not placed (the echo is spent); its own caster's Helena is", function()
        card_unit("cs", "player1", { -8, 1, -8 }, RAIDER)
        card_unit("he", "player2", { 0, 1, 0 }, HELENA)
        card_unit("h2", "player1", { 0, 1, 6 }, HELENA)
        begin("cs")
        State.players.player1.hand = { "Telekinesis", "Telekinesis" }
        State.players.player1.echo = 20
        Spells.play_spell("player1", "Telekinesis", { "he", { 3, 1, 0 } })
        assert.is_true(near(x("he"), 0))
        assert.are.equal(1, heavy_lines(), chat())
        assert.are.equal(1, #State.players.player1.hand, "the spell is cast (and paid)")
        Actions.end_activation()
        begin("h2")
        Spells.play_spell("player1", "Telekinesis", { "h2", { 3, 1, 6 } })
        assert.is_true(near(x("h2"), 3), chat())
    end)

    it("AT1. Amblis Transposition: a swap with an enemy Helena does not happen; with its own it does", function()
        card_unit("cs", "player1", { -8, 1, -8 }, RAIDER)
        card_unit("rd", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("he", "player2", { 5, 1, 0 }, HELENA)
        card_unit("h2", "player1", { 0, 1, 5 }, HELENA)
        begin("cs")
        State.players.player1.hand = { "Amblis Transposition", "Amblis Transposition" }
        State.players.player1.echo = 20
        Spells.play_spell("player1", "Amblis Transposition", { "rd", "he" })
        assert.is_true(near(x("rd"), 0), "the Raider stays too")
        assert.is_true(near(x("he"), 5))
        assert.is_false(moved("rd"))
        assert.are.equal(1, heavy_lines(), chat())
        assert.are.equal(1, #State.players.player1.hand, "the spell is cast (and paid)")
        Actions.end_activation()
        begin("h2")
        Spells.play_spell("player1", "Amblis Transposition", { "rd", "h2" })
        assert.is_true(near(z("rd"), 5))
        assert.is_true(near(z("h2"), 0))
    end)

    it("TD1. Thunderous Devastation: the upgraded hit lands on Helena, no push is offered, she stays", function()
        card_unit("at", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("he", "player2", { 1.6, 1, 0 }, HELENA)
        begin("at")
        local asked = {}
        State._decision_auto_resolver = function(d)
            asked[#asked + 1] = d.type
            if d.type == "knockback_decision" then
                return 3
            end
            return nil
        end
        State.players.player1.hand = { "Thunderous Devastation" }
        State.players.player1.echo = 10
        Spells.play_spell("player1", "Thunderous Devastation", { "at" })
        Combat._die_override = 15 -- 15 + 2 = 17 >= 14: a hit, upgraded to a critical hit (4 + 2)
        Actions.perform_attack("at", "he", "melee", function() end)
        for _, t in ipairs(asked) do
            assert.are_not.equal("knockback_decision", t)
        end
        assert.are.equal(18 - 6, State.units.he.health, chat())
        assert.is_true(near(x("he"), 1.6))
    end)
end)

-- =========================================================================
-- Fix round (review F2 / F3): an enemy Heavy unit is no target for an effect whose ONLY result is moving it
-- (Telekinesis, both Amblis Transposition slots); the resolver gates stay as the backstop.
describe("S205 Heavy: no target for an effect that only moves it", function()
    local told, saved_tell
    before_each(function()
        told = {}
        saved_tell = Phases._tell_seat
        Phases._tell_seat = function(pk, msg)
            told[#told + 1] = tostring(pk) .. ":" .. tostring(msg)
        end
    end)
    after_each(function()
        Phases._tell_seat = saved_tell
    end)

    local function ids(list)
        local out = {}
        for _, v in ipairs(list or {}) do
            out[#out + 1] = type(v) == "table" and (v.unit_id or v.id) or v
        end
        table.sort(out)
        return out
    end

    ---The engine's candidates for slot `i` of `card` cast by `pk`, the answers so far `answers`.
    local function slot_cands(pk, card, i, answers)
        local def = Spells.DEFINITIONS[card]
        local synth = assert(Phases._unit_slot_synth(card, def, def.target_slots[i], i, answers or {}, {}, nil, pk))
        return ids(Phases._get_valid_spell_targets(pk, synth))
    end

    local function told_text()
        return table.concat(told, "\n")
    end

    it("TK2. Telekinesis' unit slot: never an enemy Heavy unit; its own Heavy unit and an enemy Raider are", function()
        card_unit("cs", "player1", { -8, 1, -8 }, RAIDER)
        card_unit("he", "player2", { 0, 1, 0 }, HELENA)
        card_unit("en", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("h2", "player1", { 0, 1, 6 }, HELENA)
        assert.are.same({ "cs", "en", "h2" }, slot_cands("player1", "Telekinesis", 1))
        -- control: the other seat casting it moves its own Helena and may move Red's Raider, never Red's Helena
        assert.are.same({ "cs", "en", "he" }, slot_cands("player2", "Telekinesis", 1))
    end)

    it("TK3. the seat is told why (the walk's picker): the Heavy unit is named, once, before the pick", function()
        card_unit("cs", "player1", { -8, 1, -8 }, RAIDER)
        card_unit("he", "player2", { 0, 1, 0 }, HELENA)
        State.players.player1.hand = { "Telekinesis" }
        State.players.player1.echo = 10
        Phases._walk_target_slots("player1", "Telekinesis", Spells.DEFINITIONS.Telekinesis, {
            on_targets = function() end,
            on_cancel = function() end,
        })
        assert.are.equal("action_select_spell_target", State.pending_decision and State.pending_decision.type)
        assert.are.same({ "cs" }, ids(State.pending_decision.context.valid_targets))
        assert.are.equal(1, #told, told_text())
        assert.is_truthy(told[1]:find("player1:", 1, true), told_text())
        assert.is_truthy(told[1]:find(HELENA, 1, true), told_text())
        assert.is_truthy(told[1]:find("Heavy: ignores forced movement", 1, true), told_text())
        -- the agent view's rows at the same prompt: the own Raider only, never Helena
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player1"
        local d = State.pending_decision
        local rows = AgentView.options({ pk = "player1", kind = "decision", decision = d })
        local text = {}
        for _, o in ipairs(rows) do
            text[#text + 1] = tostring(o.label) .. " " .. tostring(o.target or "")
        end
        local all = table.concat(text, " | ")
        assert.is_nil(all:find("Helena", 1, true), all)
        assert.is_truthy(all:find("Boneclaw Raider", 1, true) or all:find("M1", 1, true), all)
    end)

    it("TK3c. control: no Heavy enemy on the board, no line", function()
        card_unit("cs", "player1", { -8, 1, -8 }, RAIDER)
        card_unit("en", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("h2", "player1", { 0, 1, 6 }, HELENA)
        Phases._walk_target_slots("player1", "Telekinesis", Spells.DEFINITIONS.Telekinesis, {
            on_targets = function() end,
            on_cancel = function() end,
        })
        assert.are.same({ "cs", "en", "h2" }, ids(State.pending_decision.context.valid_targets))
        assert.are.equal(0, #told, told_text())
    end)

    it("AT2. Amblis Transposition: neither slot offers an enemy Heavy unit; its own Heavy unit is offered", function()
        card_unit("cs", "player1", { -20, 1, -20 }, RAIDER)
        card_unit("rd", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("he", "player2", { 5, 1, 0 }, HELENA)
        card_unit("en", "player2", { -5, 1, 0 }, RAIDER)
        card_unit("h2", "player1", { 0, 1, 5 }, HELENA)
        assert.are.same({ "cs", "en", "h2", "rd" }, slot_cands("player1", "Amblis Transposition", 1))
        assert.are.same({ "en", "h2" }, slot_cands("player1", "Amblis Transposition", 2, { "rd" }))
        -- control: the other seat's cast offers its own Helena in both slots
        assert.is_truthy(table.concat(slot_cands("player2", "Amblis Transposition", 1), ","):find("he", 1, true))
        assert.is_truthy(
            table.concat(slot_cands("player2", "Amblis Transposition", 2, { "rd" }), ","):find("he", 1, true)
        )
    end)

    it("AT2b. slot 2 left with only an enemy Heavy unit: the cast is not made and the seat is told why", function()
        card_unit("cs", "player1", { -20, 1, -20 }, RAIDER)
        card_unit("rd", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("he", "player2", { 5, 1, 0 }, HELENA)
        local cancelled, cast = false, nil
        Phases._walk_target_slots("player1", "Amblis Transposition", Spells.DEFINITIONS["Amblis Transposition"], {
            fixed = { [1] = "rd" },
            on_targets = function(t)
                cast = t
            end,
            on_cancel = function()
                cancelled = true
            end,
        })
        assert.is_true(cancelled, told_text())
        assert.is_nil(cast)
        assert.is_truthy(told_text():find("No valid targets", 1, true), told_text())
        assert.is_truthy(told_text():find("Heavy: ignores forced movement", 1, true), told_text())
    end)

    it(
        "AT3. the backstop with the enemy Heavy unit in the FIRST slot: no swap, both stay, the echo is spent",
        function()
            card_unit("cs", "player1", { -8, 1, -8 }, RAIDER)
            card_unit("rd", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("he", "player2", { 5, 1, 0 }, HELENA)
            begin("cs")
            State.players.player1.hand = { "Amblis Transposition" }
            State.players.player1.echo = 20
            Spells.play_spell("player1", "Amblis Transposition", { "he", "rd" })
            assert.is_true(near(x("he"), 5), "Helena stays")
            assert.is_true(near(x("rd"), 0), "the Raider stays too")
            assert.is_false(moved("rd"))
            assert.is_false(moved("he"))
            assert.are.equal(1, heavy_lines(), chat())
            assert.are.equal(0, #State.players.player1.hand, "the spell is cast (and paid)")
        end
    )

    it("SS2. Swap Spellbound never offers an enemy unit (an ally filter): Heavy cannot reach its pick", function()
        card_unit("na", "player1", { 0, 1, 0 }, NARIEV)
        card_unit("sb", "player2", { 4, 1, 0 }, SENTINEL)
        grant_heavy("sb")
        assert.is_false(APSkills.is_valid_target("na", "Swap Spellbound", "sb"))
        card_unit("s2", "player1", { 0, 1, 4 }, SENTINEL)
        grant_heavy("s2")
        assert.is_true(APSkills.is_valid_target("na", "Swap Spellbound", "s2"), "control: its own Heavy ally")
    end)
end)

-- =========================================================================
describe("S205 Heavy: the source fence", function()
    local function read(rel)
        local f = assert(io.open(rel, "r"))
        local s = f:read("*a")
        f:close()
        return s
    end

    ---Every call `Movement.<name>(` in `src` with its balanced argument text.
    local function calls(src, name)
        local out = {}
        local pat = "Movement%." .. name .. "%("
        local i = 1
        while true do
            local s, e = src:find(pat, i)
            if not s then
                break
            end
            local depth, j = 1, e + 1
            while depth > 0 and j <= #src do
                local ch = src:sub(j, j)
                if ch == "(" then
                    depth = depth + 1
                elseif ch == ")" then
                    depth = depth - 1
                end
                j = j + 1
            end
            local line_start = src:sub(1, s):match(".*\n()") or 1
            local prefix = src:sub(line_start, s - 1)
            if not prefix:find("%-%-") then
                out[#out + 1] = src:sub(s, j - 1)
            end
            i = j
        end
        return out
    end

    ---Every engine source file (lua/**/*.lua), by a recursive listing; the build order is the fallback.
    local function engine_files()
        local files, seen = {}, {}
        local function add(rel)
            rel = rel:gsub("\\", "/")
            local at = rel:find("/lua/", 1, true)
            if at then
                rel = rel:sub(at + 1)
            end
            if rel:match("^lua/.+%.lua$") and not seen[rel] then
                seen[rel], files[#files + 1] = true, rel
            end
        end
        if type(io.popen) == "function" then
            local cmd = (package.config:sub(1, 1) == "\\") and [[dir /b /s lua\*.lua]] or [[find lua -name "*.lua"]]
            local ok, ph = pcall(io.popen, cmd)
            if ok and ph then
                for line in (ph:read("*a") or ""):gmatch("[^\r\n]+") do
                    add(line)
                end
                ph:close()
            end
        end
        if #files == 0 then
            for rel in read("lua/_build_order.txt"):gmatch("[^\r\n]+") do
                rel = rel:match("^%s*(.-)%s*$")
                if rel ~= "" and rel:sub(1, 1) ~= "#" then
                    add("lua/" .. rel)
                end
            end
        end
        table.sort(files)
        return files
    end

    ---Does a call's argument text name a real `by` field with a value (not `by = nil`)?
    local function passes_by(c)
        return c:find("[{,%s]by%s*=") ~= nil and c:find("[{,%s]by%s*=%s*nil[%s,}]") == nil
    end

    it("F1. every production force_push / force_pull / teleport_unit call passes its controller (`by`)", function()
        local files = engine_files()
        assert.is_true(#files >= 40, "the listing saw " .. #files .. " files")
        local seen, by_file = 0, {}
        for _, f in ipairs(files) do
            local src = read(f)
            for _, name in ipairs({ "force_push", "force_pull", "teleport_unit" }) do
                for _, c in ipairs(calls(src, name)) do
                    -- the primitives' own definitions (`function Movement.force_push(unit_id, ...)`) are not calls
                    local def = f == "lua/movement.lua" and src:find("function " .. c:gsub("%p", "%%%0"), 1) ~= nil
                    if not def then
                        seen = seen + 1
                        by_file[f] = true
                        assert.is_true(passes_by(c), f .. ": " .. c)
                    end
                end
            end
        end
        assert.is_true(seen >= 13, "the census saw " .. seen .. " calls")
        assert.is_true(by_file["lua/effects/spells.lua"] and by_file["lua/effects/registry.lua"] or false)
    end)

    it("F1b. the fence's matcher: a real `by` field only", function()
        assert.is_true(passes_by("Movement.force_push(u, p, 2, { by = pk })"))
        assert.is_true(passes_by("Movement.teleport_unit(u, d, {\n by = owner,\n})"))
        assert.is_false(passes_by("Movement.force_push(u, p, 2, { pushed_by = pk })"), "a field ending in by")
        assert.is_false(passes_by("Movement.force_push(u, p, 2, { by = nil })"))
        assert.is_false(passes_by("Movement.force_push(u, p, 2)"))
        assert.is_false(passes_by("Movement.force_push(u, p, 2, { standby=1 })"))
    end)

    it("F2. both swaps ask Movement.heavy_blocks_swap before they write", function()
        local sk = read("lua/effects/skills.lua")
        local body = sk:match('_skill_resolvers%["swap_spellbound"%].-\nend\n')
        assert.is_truthy(body and body:find("Movement.heavy_blocks_swap(", 1, true))
        local sp = read("lua/effects/spells.lua")
        local body2 = sp:match('_resolvers%["amblis_transposition"%].-\nend\n')
        assert.is_truthy(body2 and body2:find("Movement.heavy_blocks_swap(", 1, true))
    end)
end)

-- S255 (owner, 2026-12-16): a Knockback whose push cannot move the target at all raised the distance prompt anyway.
-- Now no prompt; one line in chat says so; the hit lands as before.
describe("S255 Knockback with no room to push", function()
    local function blocked_board()
        card_unit("mm", "player1", { 0, 1, 0 }, MAULER)
        card_unit("rd", "player2", { 1.6, 1, 0 }, RAIDER, 40)
        local gap = Movement.base_radius_of(State.units.rd) + Movement.base_radius_of(State.units.mm) + 0.01
        card_unit("wall", "player1", { 1.6 + Movement.to_tts(gap), 1, 0 }, MAULER)
        begin("rd")
    end

    local function free_hit()
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "knockback_decision" then
                asked = asked + 1
                return 2
            end
            return nil
        end
        Combat._die_override = 20
        Combat._die_override_persist = true
        local done = false
        Combat.resolve_retaliation("mm", "rd", function()
            done = true
        end, "free_hit")
        return asked, done
    end

    it("KB1. a base right behind the target: no prompt, a chat line, the hit lands", function()
        blocked_board()
        assert.is_true(Movement.push_room("rd", State.units.mm.position, 4) < 0.05, "fixture: no room")
        local asked, done = free_hit()
        assert.are.equal(0, asked)
        assert.is_true(done)
        assert.is_true(near(x("rd"), 1.6))
        assert.is_true(State.units.rd.health < 40, "the hit still lands")
        assert.is_truthy(chat():find("Boneclaw Raider cannot be pushed", 1, true), chat())
    end)

    it("KB2. with room behind it the prompt comes and no such line is said", function()
        card_unit("mm", "player1", { 0, 1, 0 }, MAULER)
        card_unit("rd", "player2", { 1.6, 1, 0 }, RAIDER, 40)
        begin("rd")
        assert.is_true(Movement.push_room("rd", State.units.mm.position, 4) > 3.9)
        local asked = free_hit()
        assert.are.equal(1, asked)
        assert.is_nil(chat():find("cannot be pushed", 1, true))
    end)
end)
