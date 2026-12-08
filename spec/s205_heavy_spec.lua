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

    it("F1. every production force_push / force_pull / teleport_unit call passes its controller (`by`)", function()
        local files = {
            "lua/effects/registry.lua",
            "lua/effects/templates.lua",
            "lua/effects/skills.lua",
            "lua/effects/spells.lua",
            "lua/effects/spells_swift.lua",
            "lua/effects/legacies.lua",
            "lua/actions.lua",
            "lua/phases.lua",
            "lua/combat.lua",
        }
        local seen = 0
        for _, f in ipairs(files) do
            local src = read(f)
            for _, name in ipairs({ "force_push", "force_pull", "teleport_unit" }) do
                for _, c in ipairs(calls(src, name)) do
                    seen = seen + 1
                    assert.is_truthy(c:find("by =", 1, true), f .. ": " .. c)
                end
            end
        end
        assert.is_true(seen >= 13, "the census saw " .. seen .. " calls")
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
