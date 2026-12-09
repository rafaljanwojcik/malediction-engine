-- S202 -- the bot and the agent with Anga Pummeler's Tremor (Nar'Tak stage 5).
--
--   B1  Bot.SKILL_KINDS.Tremor is "area": a skill-menu entry with no target, offered when it damages more enemy
--       health than own health and hits at least one enemy (Bot.tremor_gain). With the last AP, or with no attack to
--       make, it comes first; with 2 AP and an attack to make, the attack comes first (the push would carry the
--       enemy out of the Pummeler's reach) and Tremor is not offered.
--   B2  The damage-order prompt (Spells._damage_in_caster_order, context.order_pick): the bot lists every offered
--       unit, the enemies first, its own last.
--   B3  PP.SKILL_TAGS: Tremor "brawler"; Spotter "none".
--   B4  The agent view: the Tremor row names the units it would hit now; with none nearby it says it does nothing;
--       the order prompt says what it is, naming Tremor and its damage.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PUMMELER = "Anga Pummeler"
local RAIDER = "Boneclaw Raider" -- HP 12
local RAVAGER = "Anga Ravager" -- cost 6
local SEEKER = "Nar'Tak Bluebane"
local RESISTANT = "Stitched Corpse" -- Resistance 1

local PRISTINE_EVENTS = Events.snapshot()

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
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

local function activate_door(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Phases._action_activate(State.units[uid].owner, uid)
    assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
end

---The activation's last AP, on the live activation and on the raised menu's context (the menu reads its own).
local function last_ap()
    State.current_activation.ap = 1
    State.pending_decision.context.ap = 1
end

local function answers(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        out[#out + 1] = a.value
    end
    return out
end

local function index_of_tremor(d)
    for i, v in ipairs(answers(d)) do
        if type(v) == "table" and v.action == "skill" and v.skill_name == "Tremor" then
            return i
        end
    end
    return nil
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
    State.round = 2
    State.current_phase = "action"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.bot_players = {}
    State.initiative = "player1"
    State.active_player = "player2"
    State._on_pending_decision = nil
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    Phases._action_mode = nil
    Bot._skill_plan = nil
    Bot.eval_reset()
end)

after_each(function()
    State.set_bot_driving(false)
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.activation_spell_effects = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Bot._skill_plan = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

-- ===========================================================================
describe("S202 B1 -- the bot's menu and Tremor", function()
    it("Tremor is kind 'area' in the bot's skill table", function()
        assert.are.equal("area", Bot.SKILL_KINDS["Tremor"])
    end)

    it("two enemies nearby, the last AP: Tremor is the first answer", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player1", { 0, 1, -2.4 }, RAIDER)
        activate_door("P")
        last_ap()
        assert.are.equal(1, index_of_tremor(State.pending_decision))
    end)

    it("2 AP and an attack to make: the attack first, Tremor not offered yet", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player1", { 0, 1, -2.4 }, RAIDER)
        activate_door("P")
        assert.are.equal(2, State.current_activation.ap)
        local first = answers(State.pending_decision)[1]
        assert.are.equal("attack", type(first) == "table" and first.action or first)
        assert.is_nil(index_of_tremor(State.pending_decision))
    end)

    it("more own health than enemy health in the blast: not offered (control: the same board as enemies)", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER)
        card_unit("A2", "player2", { 0, 1, -2.4 }, RAIDER)
        activate_door("P")
        last_ap()
        assert.is_nil(index_of_tremor(State.pending_decision))
        local g = Bot.tremor_gain("P", "player2")
        assert.are.same({ 2, 4, 1 }, { g.enemy, g.own, g.enemies })
        State.units.A2.owner = "player1"
        Bot.eval_reset()
        assert.are.equal(1, index_of_tremor(State.pending_decision))
    end)

    it("only own units nearby: not offered; nobody nearby: not offered", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER, 1)
        activate_door("P")
        last_ap()
        assert.is_nil(index_of_tremor(State.pending_decision))
        State.units.A1 = nil
        assert.is_nil(index_of_tremor(State.pending_decision))
    end)

    it("an enemy worn to 1 health counts 1, not the full 2", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER, 1)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER)
        activate_door("P")
        local g = Bot.tremor_gain("P", "player2")
        assert.are.same({ 1, 2, 1 }, { g.enemy, g.own, g.enemies })
    end)

    -- Fix round (F1): defeats are scored in mastery terms (Bot.hazard_value: a lethal hit costs the unit's whole kill
    -- value, Combat.defeat_mastery and the rest; a survivor its chip share), enemies for, own units against.
    it("the reviewer's probe: an own Ravager at 1 health beside two full enemies: not offered (it dies)", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("R", "player2", { -2.3, 1, 0 }, RAVAGER, 1)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player1", { 0, 1, -2.4 }, RAIDER)
        activate_door("P")
        last_ap()
        local g = Bot.tremor_gain("P", "player2")
        assert.are.same({ 4, 1, 2 }, { g.enemy, g.own, g.enemies }, "fixture: more enemy health than own")
        assert.is_true(g.value < 0, tostring(g.value))
        assert.is_nil(index_of_tremor(State.pending_decision))
        -- control: the same Ravager an enemy (a kill, not a loss)
        State.units.R.owner = "player1"
        Bot.eval_reset()
        assert.is_true(Bot.tremor_gain("P", "player2").value > 0)
        assert.is_number(index_of_tremor(State.pending_decision), "offered (a sure kill attack may rank above it)")
    end)

    it("never when it would defeat the bot's own Seeker, however much it does to the enemy", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("K", "player2", { -2.3, 1, 0 }, SEEKER, 1)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAVAGER, 2)
        card_unit("E3", "player1", { 0, 1, -2.4 }, RAVAGER, 2)
        card_unit("E4", "player1", { 0, 1, 2.4 }, RAVAGER, 2)
        activate_door("P")
        last_ap()
        local victims = APSkills.tremor_victims("P")
        assert.are.same({ "E1", "E3", "E4", "K" }, victims, "fixture: the Seeker is in the blast")
        local g = Bot.tremor_gain("P", "player2")
        assert.is_true(g.own_seeker, "the Seeker would be defeated")
        assert.is_true(g.value > 0, "fixture: the value alone would take it (the veto refuses it): " .. g.value)
        assert.is_nil(index_of_tremor(State.pending_decision))
        -- control: the Seeker healthy enough to live: offered
        State.units.K.health = 10
        Bot.eval_reset()
        assert.is_false(Bot.tremor_gain("P", "player2").own_seeker)
        assert.is_number(index_of_tremor(State.pending_decision), "offered (a sure kill attack may rank above it)")
    end)

    it("the tie: as much enemy health as own and nobody defeated is not worth an AP", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER)
        activate_door("P")
        last_ap()
        local g = Bot.tremor_gain("P", "player2")
        assert.are.same({ 2, 2, 1 }, { g.enemy, g.own, g.enemies })
        assert.are.equal(0, g.value)
        assert.is_nil(index_of_tremor(State.pending_decision))
    end)

    it("a health tie, nobody defeated, a positive value (a sturdier own unit): still not worth an AP", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAVAGER)
        activate_door("P")
        last_ap()
        local g = Bot.tremor_gain("P", "player2")
        assert.are.same({ 2, 2, 1, 0 }, { g.enemy, g.own, g.enemies, g.defeats })
        assert.is_true(g.value > 0, "fixture: the value alone would take it: " .. g.value)
        assert.is_nil(index_of_tremor(State.pending_decision))
        -- control: the own Ravager out of the blast: offered
        State.units.A1.position = { -6, 1, 0 }
        Bot.eval_reset()
        assert.is_number(index_of_tremor(State.pending_decision))
    end)

    it("Resistance reduces what a victim takes, unless the Pummeler is Relentless", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RESISTANT)
        activate_door("P")
        assert.are.equal(1, Bot.tremor_gain("P", "player2").enemy, "Resistance 1 takes 1 of the 2")
        EffectRegistry.grant_skill("P", { source_id = "s202_relentless", skill_name = "Relentless" })
        assert.are.equal(2, Bot.tremor_gain("P", "player2").enemy, "Relentless: the full 2")
    end)
end)

-- ===========================================================================
describe("S202 B2 -- the bot's damage order", function()
    it("enemies first, its own unit last; every offered unit is listed", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER)
        activate_door("P")
        State.resolve_decision({ action = "skill", skill_name = "Tremor" })
        local d = State.pending_decision
        assert.are.equal("action_select_spell_target", d and d.type)
        local got = {}
        for _, v in ipairs(answers(d)) do
            got[#got + 1] = type(v) == "table" and v.target_id or v
        end
        assert.are.same({ "E1", "A1" }, { got[1], got[2] }, table.concat(got, ","))
        -- fix round (F6): the answers name Tremor, not Cataclysmic Blast's "blast" (the agent's option labels)
        local labels = {}
        for _, a in ipairs(Bot.decision_answers(d)) do
            labels[#labels + 1] = tostring(a.label)
        end
        assert.are.same({ "Tremor E1", "Tremor own A1" }, { labels[1], labels[2] }, table.concat(labels, " | "))
        local AV = fresh_av()
        AV.C.me = "player2"
        local opts = AV.options({ pk = "player2", kind = "decision", decision = d })
        local seen = {}
        for _, o in ipairs(opts or {}) do
            seen[#seen + 1] = tostring(o.label)
        end
        local all = table.concat(seen, " | ")
        assert.is_nil(all:lower():find("blast", 1, true), all)
        assert.is_nil(all:lower():find("spell", 1, true), all)
        State.resolve_decision(Bot.choose(d))
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        assert.are.equal(10, State.units.E1.health)
        assert.are.equal(10, State.units.A1.health)
    end)
end)

-- ===========================================================================
describe("S202 B2b -- the bot does not use a granted Tremor (builder's call)", function()
    for _, level in ipairs({ "normal", "hard" }) do
        it("the engine offers Tremor on the granted prompt; the " .. level .. " bot never answers it", function()
            card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
            card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
            card_unit("E3", "player1", { 0, 1, -2.4 }, RAIDER)
            card_unit("G", "player2", { -12, 1, 0 }, RAIDER)
            activate_door("G")
            local entry = { unit_id = "P", action = "ap_action", ap_budget = 1 }
            State.current_activation.granted_actions = State.current_activation.granted_actions or {}
            table.insert(State.current_activation.granted_actions, entry)
            Phases._run_granted_ap_action(entry, function() end)
            local d = State.pending_decision
            assert.are.equal("action_granted_ap_choose", d and d.type)
            local offered = false
            for _, s in ipairs(d.context.available_skills or {}) do
                offered = offered or s.skill_name == "Tremor"
            end
            assert.is_true(offered, "control: the engine offers it")
            Bot._levels.player2 = level
            local ok, err = pcall(function()
                for _, v in ipairs(answers(d)) do
                    assert.is_false(type(v) == "table" and v.action == "skill" and v.skill_name == "Tremor")
                end
            end)
            Bot._levels.player2 = nil
            assert(ok, err)
        end)
    end
end)

-- ===========================================================================
describe("S202 B3 -- positional tags", function()
    it("Tremor is a brawler's skill, Spotter places nobody; both units have a job", function()
        assert.are.equal("brawler", Bot._PP.SKILL_TAGS["Tremor"])
        assert.are.equal("none", Bot._PP.SKILL_TAGS["Spotter"])
        assert.is_true(Bot._PP.card_roles(PUMMELER).brawler ~= nil)
    end)
end)

-- ===========================================================================
describe("S202 B4 -- the agent view", function()
    local function tremor_row(AV)
        local out = AV.options({ pk = "player2", decision = State.pending_decision })
        for _, o in ipairs(out or {}) do
            if o.kind == "skill" and o.skill == "Tremor" then
                return o
            end
        end
        return nil
    end

    it("the Tremor row carries its text and names the units it hits now, own ones marked", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER)
        activate_door("P")
        local AV = fresh_av()
        AV.C.me = "player2"
        local o = tremor_row(AV)
        assert.is_table(o, "a Tremor row")
        local t = tostring(o.text)
        assert.truthy(t:find("each other unit nearby", 1, true), t)
        assert.truthy(t:find("hits now:", 1, true), t)
        assert.truthy(t:find(AV.code("E1"), 1, true), t)
        assert.truthy(t:find(AV.code("A1") .. " (yours)", 1, true), t)
        assert.is_nil(o.why_not)
    end)

    it("nobody nearby: the row says it does nothing now", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 6, 1, 0 }, RAIDER)
        activate_door("P")
        local AV = fresh_av()
        AV.C.me = "player2"
        local o = tremor_row(AV)
        assert.is_table(o)
        assert.are.equal(false, o.useful)
        assert.truthy(tostring(o.why_not):find("no other unit nearby", 1, true), tostring(o.why_not))
    end)

    it("the order prompt says what it is: Tremor's damage to every listed unit", function()
        local AV = fresh_av()
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = {
                card_name = PUMMELER,
                prompt = "Tremor — choose the next unit to damage",
                valid_targets = {},
                mandatory = true,
                order_pick = { source = "Tremor", damage = 2 },
            },
        }
        local info = AV.prompt_info({ pk = "player2", kind = "decision", decision = d }, d, d.context, {})
        info = type(info) == "table" and table.concat(info, "\n") or tostring(info)
        assert.truthy(info:find("every listed unit takes 2 from Tremor", 1, true), info)
        assert.is_nil(info:find("played the spell", 1, true), info)
    end)
end)

-- ===========================================================================
-- Playtest fix round (2026-12-09): the Tremor order prompt is mandatory; the answer list offered "cancel".
-- Review fix (REV76): the bot's OWN list keeps the generic cancel last -- after a refused pick it is the watchdog's
-- exit (Bot.tick moves down the list; with nothing left the seat reads "stuck") -- and the rows a player picks from
-- (the console's S.offered, the agent's AB.C.offered) leave it out while there is another answer
-- (Bot.without_compelled_cancel).
describe("S202 PT -- a mandatory unit pick: no cancel row; the bot keeps its exit", function()
    local SHAPES = dofile("scripts/play_console/shapes.lua")

    local function has_cancel(vals)
        for _, v in ipairs(vals) do
            if v == "cancel" then
                return true
            end
        end
        return false
    end

    local function values_of(list)
        local out = {}
        for _, a in ipairs(list or {}) do
            out[#out + 1] = a.value
        end
        return out
    end

    ---The console's rows (S.offered, as C.offered calls it) and the agent's (AgentView.options' list).
    local function rows(d)
        local console = values_of(SHAPES.offered(d, Bot.decision_answers(d), Game.Recorder.is_dead_answer))
        local AV = fresh_av()
        AV.C.me = d.player_key
        AV.options({ pk = d.player_key, decision = d })
        return console, values_of(AV.cur.list)
    end

    local function tremor_prompt()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player1", { 0, 1, -2.4 }, RAIDER)
        activate_door("P")
        State.resolve_decision({ action = "skill", skill_name = "Tremor" })
        local d = State.pending_decision
        assert.are.equal("action_select_spell_target", d and d.type)
        assert.is_true(d.context.mandatory == true)
        return d
    end

    ---Run `fn` with the spell-target policy replaced by `answer_fn`.
    local function with_policy(answer_fn, fn)
        local real = Bot.SPECIFIC.action_select_spell_target
        Bot.SPECIFIC.action_select_spell_target = answer_fn
        local ok, err = pcall(fn)
        Bot.SPECIFIC.action_select_spell_target = real
        assert(ok, err)
    end

    it("Tremor's order prompt: the units are the rows (console and agent), no 'cancel' among them", function()
        local d = tremor_prompt()
        local console, agent = rows(d)
        assert.is_true(#console >= 2, "the units")
        assert.is_false(has_cancel(console), "console")
        assert.are.equal(#console, #agent)
        assert.is_false(has_cancel(agent), "agent")
    end)

    it("R2. the bot's own list keeps 'cancel' LAST, behind the picks: a refused pick is never 'stuck'", function()
        local d = tremor_prompt()
        local vals = answers(d)
        assert.are.equal("cancel", vals[#vals], "the generic exit is last")
        with_policy(function()
            return { { value = { target_id = "NOT_OFFERED" }, label = "stale" } }
        end, function()
            vals = answers(d)
        end)
        -- the refused pick is answer 1; Bot.tick's next answer (idx + 1) is the cancel the engine's bounded re-raise
        -- turns into on_cancel
        assert.are.equal(2, #vals, "list: " .. tostring(#vals))
        assert.are.equal("cancel", vals[2])
    end)

    it("R1. a cancellable spell-target prompt WITH a pick keeps 'cancel' in every list", function()
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { valid_targets = { "E1" }, max_targets = 1, prompt = "x" },
        }
        with_policy(function()
            return { { value = { target_id = "E1" }, label = "pick" } }
        end, function()
            assert.is_true(has_cancel(answers(d)), "the bot's own list")
            local console, agent = rows(d)
            assert.is_true(has_cancel(console), "console")
            assert.is_true(has_cancel(agent), "agent")
        end)
    end)

    it("a mandatory prompt the policy has NO pick for keeps 'cancel' in the rows: the only exit", function()
        local d = tremor_prompt()
        with_policy(function()
            return {}
        end, function()
            local vals = answers(d)
            assert.are.same({ "cancel" }, vals)
            local console, agent = rows(d)
            assert.are.same({ "cancel" }, console)
            assert.are.same({ "cancel" }, agent)
        end)
    end)
end)

-- Playtest fix round (2026-12-09, item I): the deploy plan placed a Hunter's Scenthound (Clumsy: cannot claim) at a
-- husk -- a flanker reads as the "claimer" class, whose base score is the distance to the nearest open husk.
describe("S202 PT-I -- a unit that cannot claim is never placed by its husk distance", function()
    it("Hunter's Scenthound: the point nearer the objective beats the point at the husk", function()
        local PP = Bot._PP
        local tags = PP.card_roles("Hunter's Scenthound")
        assert.is_true(tags.cannot_claim == true, "Clumsy")
        assert.are.equal("claimer", PP.dp_class(tags), "fixture: a flanker class")
        State.husks = { h1 = { position = { 10, 1, -10 } } }
        local ctx = { pk = "player1", round = 1, own = {}, foes = {}, open = { "h1" }, target = { 0, 1, 10 } }
        local at_husk = { 10, 1, -10 }
        local toward = { 0, 1, -6 }
        local s_husk = PP.dp_base_score("player1", "Hunter's Scenthound", tags, "claimer", at_husk, 0.75, ctx)
        local s_toward = PP.dp_base_score("player1", "Hunter's Scenthound", tags, "claimer", toward, 0.75, ctx)
        assert.is_true(s_toward > s_husk, "toward " .. tostring(s_toward) .. " vs husk " .. tostring(s_husk))
        -- control: a unit that can claim keeps the husk pull
        local ctags = PP.card_roles("Hunter's Scenthound")
        ctags = setmetatable({ cannot_claim = false }, { __index = ctags })
        local c_husk = PP.dp_base_score("player1", "Hunter's Scenthound", ctags, "claimer", at_husk, 0.75, ctx)
        local c_toward = PP.dp_base_score("player1", "Hunter's Scenthound", ctags, "claimer", toward, 0.75, ctx)
        assert.is_true(c_husk > c_toward, "claimer control " .. tostring(c_husk) .. " vs " .. tostring(c_toward))
    end)
end)
