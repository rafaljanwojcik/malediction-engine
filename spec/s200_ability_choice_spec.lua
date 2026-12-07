-- S200 -- the generic `ability_choice` decision type (Nar'Tak stage 3; Stance is its first source).
--
-- Shape (effects/templates.lua Templates.ability_choice): labelled buttons, one per option (2 to 4);
-- context = { source, unit_id, card_name, title, text, options = { {key, label, tooltip?, decline?} }, default,
-- mandatory?, data? }; the answer is the option's key (trimmed, case-insensitive; a label works too).
-- Owner-routed: the prompt belongs to `player_key`, which may be the seat that is NOT active. The fallback
-- (`default`, else the `decline` option, else the first) answers `{auto = true}` and an unrenderable prompt; an
-- answer naming no option is REFUSED and the prompt raised again (bounded: the fourth in a row takes the
-- fallback); a lost moment calls back nil; a reload loses a non-mandatory prompt (Flow class B) with one notice
-- naming the source (a mandatory one is settled: spec/s200_ravager_knight_spec.lua R5).
--
-- Covered here: the answer parser, the raise / callback contract, the HUD (mocked UI), the owner routing for
-- a synthetic NOT-active owner, the waiting line, the agent view (rows and the facts line), the bot's answer
-- and the reload. The Stance raise itself is spec/s200_ravager_knight_spec.lua.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local KNIGHT = "Knight of the Takras"
local RAIDER = "Boneclaw Raider"

local PRISTINE_EVENTS = Events.snapshot()

local said
local real_print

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

local function chat()
    return table.concat(said, "\n")
end

local function line_with(needle)
    for _, l in ipairs(said) do
        if l:find(needle, 1, true) then
            return l
        end
    end
    return nil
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
end

local OPTIONS = {
    { key = "left", label = "Go left", tooltip = "the left way" },
    { key = "right", label = "Go right" },
    { key = "stay", label = "Stay", tooltip = "nothing happens" },
}

---A synthetic choice owned by `pk` (not tied to any skill): records what on_choice got.
local function raise(pk, extra)
    local got = {}
    local o = {
        player_key = pk,
        unit_id = "foe",
        source = "Test Rite",
        card_name = RAIDER,
        title = "Test Rite: choose for " .. RAIDER,
        options = OPTIONS,
        default = "stay",
        on_choice = function(key)
            got[#got + 1] = key == nil and "<nil>" or key
        end,
    }
    for k, v in pairs(extra or {}) do
        o[k] = v
    end
    if o.no_default then
        o.default = nil
        o.no_default = nil
    end
    Templates.ability_choice(o)
    return got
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
    Flow._record = nil
    State.round = 2
    State.current_phase = "action"
    State.bot_players = {}
    State.initiative = "player1"
    State.active_player = "player1"
    State._on_pending_decision = nil
    State._decision_auto_resolver = nil
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    State.set_bot_driving(false)
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.activation_spell_effects = {}
    State.bot_players = {}
    State._on_pending_decision = nil
    Flow._record = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

-- ===========================================================================
describe("S200 AC1 -- the answer and the callback", function()
    it(
        "ability_choice_key: a key, {key}, {card_name}, {value} and a label name an option; nothing else does",
        function()
            local k = Templates.ability_choice_key
            assert.are.equal("left", k(OPTIONS, "left"))
            assert.are.equal("right", k(OPTIONS, { key = "right" }))
            assert.are.equal("right", k(OPTIONS, { card_name = "right" }))
            assert.are.equal("stay", k(OPTIONS, { value = "stay" }))
            assert.are.equal("left", k(OPTIONS, "Go left"))
            -- S200 fix round (F4b): case-insensitive and trimmed, for the key and the label
            assert.are.equal("left", k(OPTIONS, "  LEFT "))
            assert.are.equal("right", k(OPTIONS, "go RIGHT"))
            assert.are.equal("stay", k(OPTIONS, { card_name = " Stay" }))
            assert.is_nil(k(OPTIONS, "up"))
            assert.is_nil(k(OPTIONS, { auto = true }))
            assert.is_nil(k(OPTIONS, nil))
            assert.is_nil(k(nil, "left"))
        end
    )

    it("the raise: owner, unit and the context shape; the key resolves once", function()
        local got = raise("player2")
        local d = State.pending_decision
        assert.are.equal("ability_choice", d.type)
        assert.are.equal("player2", d.player_key)
        assert.are.equal("foe", d.unit_id)
        assert.are.equal("Test Rite", d.context.source)
        assert.are.equal("foe", d.context.unit_id)
        assert.are.equal(3, #d.context.options)
        assert.are.same({ key = "left", label = "Go left", tooltip = "the left way" }, d.context.options[1])
        assert.are.equal("stay", d.context.default)
        State.resolve_decision({ card_name = "right" })
        assert.are.same({ "right" }, got)
    end)

    -- S200 fix round (F4b): an answer naming no option is REFUSED -- the prompt is raised again, a chat line
    -- names the valid answers -- rather than resolved to the default.
    it("an answer naming no option is refused: the prompt stays up, the chat names the answers", function()
        local got = raise("player2")
        State.resolve_decision("decline")
        assert.are.same({}, got, "nothing resolved")
        assert.are.equal("ability_choice", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key, "still that seat's prompt")
        local l = line_with("Test Rite") or ""
        assert.is_truthy(l:find("left (Go left)", 1, true), chat())
        assert.is_truthy(l:find("stay (Stay)", 1, true), chat())
        State.resolve_decision("right")
        assert.are.same({ "right" }, got, "the re-raised prompt answers once")
        assert.is_nil(State.pending_decision)
    end)

    it("a refused answer keeps its place: re-raised ahead of what was queued behind it", function()
        local got = raise("player1")
        local menu_seen = false
        State._decision_queue = {
            {
                type = "action_choose_action",
                player_key = "player1",
                _queued = true,
                callback = function()
                    menu_seen = true
                end,
            },
        }
        State.resolve_decision({ nonsense = true })
        assert.are.equal("ability_choice", State.pending_decision and State.pending_decision.type)
        assert.is_false(menu_seen)
        State.resolve_decision("stay")
        assert.are.same({ "stay" }, got)
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
    end)

    it("the refusal is bounded: a sender that never names an option ends at the default (no stall)", function()
        local got = raise("player1")
        for _ = 1, 3 do
            State.resolve_decision("up")
            assert.are.equal("ability_choice", State.pending_decision and State.pending_decision.type)
        end
        State.resolve_decision("up")
        assert.are.same({ "stay" }, got)
        assert.is_nil(State.pending_decision)
    end)

    it("an answering loop that only sends junk (the inline auto-resolver) ends at the default, once", function()
        local calls = 0
        State._decision_auto_resolver = function()
            calls = calls + 1
            return "junk"
        end
        local got = raise("player1")
        State._decision_auto_resolver = nil
        assert.are.same({ "stay" }, got)
        assert.are.equal(4, calls, "three refusals, then the default")
    end)

    it("the bot's {auto = true} takes the default (kept)", function()
        local got = raise("player1")
        State.resolve_decision({ auto = true })
        assert.are.same({ "stay" }, got)
    end)

    it("an unrenderable prompt takes the default (on_refused)", function()
        State._on_pending_decision = function(d)
            if d.type == "ability_choice" then
                error("no UI")
            end
        end
        local got = raise("player1")
        assert.are.same({ "stay" }, got)
        assert.is_nil(State.pending_decision)
    end)

    it("a moment that has passed (`live` false): on_choice(nil), once, whatever the answer", function()
        local alive = true
        local got = raise("player1", {
            live = function()
                return alive
            end,
        })
        alive = false
        State.resolve_decision("left")
        assert.are.same({ "<nil>" }, got)
    end)
end)

-- ===========================================================================
-- S200 fix round (F4a): a choice the card lets the seat decline (the later yes / no uses, at the seat that is
-- NOT active). The decline option is flagged `decline = true`: shown last, and what an unanswered prompt of a
-- NON-mandatory source resolves to unless `default` names something else.
describe("S200 AC1b -- a declinable choice (decline = true)", function()
    local YES_NO = {
        { key = "no", label = "No", decline = true },
        { key = "yes", label = "Yes" },
    }

    local function raise_yn(extra)
        local o = { options = YES_NO, no_default = true }
        for k, v in pairs(extra or {}) do
            o[k] = v
            if k == "default" then
                o.no_default = nil
            end
        end
        return raise("player2", o)
    end

    it("the decline option is listed last and keeps its flag", function()
        raise_yn()
        local opts = State.pending_decision.context.options
        assert.are.same({ "yes", "no" }, { opts[1].key, opts[2].key })
        assert.is_true(opts[2].decline)
        assert.is_nil(opts[1].decline)
        assert.is_nil(State.pending_decision.context.default, "no default named")
    end)

    it("unrenderable (on_refused) with no default: the decline", function()
        State._on_pending_decision = function(d)
            if d.type == "ability_choice" then
                error("no UI")
            end
        end
        local got = raise_yn()
        assert.are.same({ "no" }, got)
    end)

    it("{auto = true} with no default: the decline; with default = yes: yes", function()
        local got = raise_yn()
        State.resolve_decision({ auto = true })
        assert.are.same({ "no" }, got)
        local got2 = raise_yn({ default = "yes" })
        State.resolve_decision({ auto = true })
        assert.are.same({ "yes" }, got2)
    end)

    it("a real answer: yes", function()
        local got = raise_yn()
        State.resolve_decision("Yes")
        assert.are.same({ "yes" }, got)
    end)

    it("the agent view lists the decline last (its label sorts first)", function()
        raise_yn()
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player2"
        local d = State.pending_decision
        local opts = AgentView.options({ pk = "player2", kind = "decision", decision = d })
        local sends = {}
        for _, o in ipairs(opts) do
            sends[#sends + 1] = o.send
        end
        assert.are.same({ "yes", "no" }, sends)
        local info = AgentView.prompt_info({ pk = "player2", kind = "decision", decision = d }, d, d.context, opts)
        assert.is_truthy(info:find("default: No", 1, true), info)
    end)

    it("the agent view orders the decline last per option, whatever order the context lists them in", function()
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player2"
        local d = {
            type = "ability_choice",
            player_key = "player2",
            context = { source = "Test Rite", options = YES_NO },
        }
        local opts = AgentView.options({ pk = "player2", kind = "decision", decision = d })
        local sends = {}
        for _, o in ipairs(opts) do
            sends[#sends + 1] = o.send
        end
        assert.are.same({ "yes", "no" }, sends)
    end)

    it("the bot, for a source it has no rule for: the default, else the decline, else the first", function()
        State.bot_players = { player2 = true }
        raise_yn()
        assert.are.equal("no", Bot.choose(State.pending_decision), "no default: the decline")
        State.pending_decision = nil
        raise_yn({ default = "yes" })
        assert.are.equal("yes", Bot.choose(State.pending_decision), "the default")
        State.pending_decision = nil
        raise("player2", { no_default = true })
        assert.are.equal("left", Bot.choose(State.pending_decision), "neither: the first")
    end)
end)

-- ===========================================================================
describe("S200 AC2 -- the HUD (mocked UI)", function()
    local texts, actives, saved_set

    before_each(function()
        texts, actives = {}, {}
        saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            elseif attr == "active" then
                actives[id] = val
            end
        end
    end)

    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    it("renders the title, each option's tooltip and one slot per option; no Decline (mandatory)", function()
        local d = {
            type = "ability_choice",
            player_key = "player1",
            context = {
                source = "Test Rite",
                title = "Test Rite: choose for " .. RAIDER,
                options = OPTIONS,
                default = "stay",
            },
        }
        assert.is_true(UI_Decision.show(d))
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("TEST RITE: CHOOSE FOR BONECLAW RAIDER", 1, true), t)
        assert.is_truthy(t:find("Go left: the left way", 1, true), t)
        assert.is_truthy(t:find("Stay: nothing happens", 1, true), t)
        assert.is_nil(t:find("\n", 1, true), "one line, as every HUD prompt")
        assert.are.equal("false", actives.enginePromptBtn1, "no Decline")
        assert.are.equal("Go left", texts.engineSwiftReactionBtn1)
        assert.are.equal("Go right", texts.engineSwiftReactionBtn2)
        assert.are.equal("Stay", texts.engineSwiftReactionBtn3)
        assert.are.equal("false", actives.engineSwiftReactionBtn4)
    end)

    it("a slot click resolves the option's key", function()
        local got = raise("player1")
        assert.is_true(UI_Decision.show(State.pending_decision))
        onSwiftReactionBtn2Click({ color = "Red" })
        assert.are.same({ "right" }, got)
    end)

    it("an empty option list paints the Continue fault exit; it answers the default", function()
        local got = {}
        State.set_pending_decision({
            type = "ability_choice",
            player_key = "player1",
            context = { source = "Test Rite", options = {}, default = "stay" },
            callback = function(c)
                got[#got + 1] = c
            end,
        })
        assert.is_true(UI_Decision.show(State.pending_decision))
        assert.are.equal("Continue", texts.enginePromptBtn1)
        assert.are.equal("true", actives.enginePromptBtn1)
        onDecisionBtn1({ color = "Red" })
        assert.are.same({ { auto = true } }, got)
    end)

    it("renders from an empty context (the in-TTS render sweep), and the sweep lists it", function()
        assert.is_true(UI_Decision.show({ type = "ability_choice", player_key = "player1", context = {} }))
        local f = assert(io.open("lua/test_harness.lua", "r"))
        local src = f:read("*a")
        f:close()
        local list = src:match("S37_RENDERABLE_TYPES.-S37_RENDERABLE_TYPES_END")
        assert.is_truthy(list and list:find('"ability_choice"', 1, true), "S37_RENDERABLE_TYPES lists it")
    end)

    it("owner routing: a choice owned by the seat that is NOT active is that seat's prompt", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("foe", "player2", { 12, 1, 0 }, RAIDER)
        State.active_player = "player1"
        raise("player2")
        assert.is_true(UI_Decision.show(State.pending_decision))
        assert.are.equal("player2", UI_Decision.prompt_seat())
        -- the other seat's line: a reaction-like choice of the non-activating seat reads the generic line
        assert.are.equal(UI_Decision.WAITING_GENERIC_TEXT, UI_Decision.waiting_text("player2"))
        assert.is_nil(UI_Engine.TURN_OWNER_TYPES.ability_choice, "never moves the turn strip")
    end)

    it("the waiting line for the ACTIVATING seat's own choice names the unit it activates", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("foe", "player2", { 12, 1, 0 }, RAIDER)
        activate_door("kn")
        assert.are.equal("ability_choice", State.pending_decision.type)
        assert.are.equal("Red is activating " .. KNIGHT, UI_Decision.waiting_text("player1"))
    end)
end)

-- ===========================================================================
describe("S200 AC3 -- the agent view", function()
    local function av(me)
        dofile("lua/agent_view.lua")
        AgentView.C.me = me
        return AgentView
    end

    it("is public, lists one row per option (sent as its key) and a facts line naming source, unit, options", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("foe", "player2", { 12, 1, 0 }, RAIDER)
        activate_door("kn")
        local d = State.pending_decision
        assert.are.equal("ability_choice", d.type)
        local AV = av("player1")
        assert.are.equal("public", AV.CHOICE_CLASS.ability_choice)
        local it = { pk = d.player_key, kind = "decision", decision = d }
        local opts = AV.options(it)
        local sends, labels = {}, {}
        for _, o in ipairs(opts) do
            sends[#sends + 1] = o.send
            labels[#labels + 1] = o.label
        end
        assert.are.same({ "acc", "spd" }, sends)
        assert.is_truthy(labels[1]:find("+2 Accuracy", 1, true), labels[1])
        assert.is_truthy(labels[1]:find("ACC this activation", 1, true), labels[1])
        assert.is_truthy(labels[2]:find("+2 Speed", 1, true), labels[2])
        local info = AV.prompt_info(it, d, d.context or {}, opts) or ""
        assert.is_truthy(info:find("STANCE (", 1, true), info)
        assert.is_truthy(info:find(KNIGHT, 1, true), info)
        assert.is_truthy(info:find("activating", 1, true), info)
        assert.is_truthy(info:find("+2 ACC", 1, true), "the card's own text: " .. info)
        assert.is_truthy(info:find("+2 Accuracy / +2 Speed", 1, true), info)
        -- S200 fix round (F4c): the default is named by its label, not its key
        local def_label = (d.context.default == "acc") and "+2 Accuracy" or "+2 Speed"
        assert.is_truthy(info:find("(default: " .. def_label .. ")", 1, true), info)
        assert.is_nil(info:find("takes acc", 1, true), info)
    end)
end)

-- ===========================================================================
describe("S200 AC4 -- the bot", function()
    it("has an answer path: SPECIFIC, and a GENERIC answer that names no option (the default)", function()
        assert.is_function(Bot.SPECIFIC.ability_choice)
        assert.are.same({ { auto = true } }, Bot.GENERIC.ability_choice)
    end)

    -- S200 fix round (F4a): an unknown source takes its `default` first (here "stay"), then the options in order.
    it("a source it has no rule for: its default first, then the options in order", function()
        raise("player2")
        State.bot_players = { player2 = true }
        assert.are.equal("stay", Bot.choose(State.pending_decision))
        local answers = Bot.decision_answers(State.pending_decision)
        local vals = {}
        for _, a in ipairs(answers) do
            vals[#vals + 1] = a.value
        end
        assert.are.same({ "stay", "left", "right" }, { vals[1], vals[2], vals[3] })
    end)

    it("an empty context still has a deliverable answer (the census rule)", function()
        local answers = Bot.decision_answers({ type = "ability_choice", player_key = "player2", context = {} })
        assert.is_true(#answers > 0)
    end)
end)

-- ===========================================================================
describe("S200 AC5 -- reload (class B)", function()
    local store
    local function deep(v)
        if type(v) ~= "table" then
            return v
        end
        local out = {}
        for k, x in pairs(v) do
            out[k] = deep(x)
        end
        return out
    end

    before_each(function()
        store = {}
        local n = 0
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S200ACJSON#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            local v = store[s]
            if v == nil then
                return nil
            end
            return deep(v)
        end
    end)

    it("a lost choice of the NOT-active seat: one notice naming its source, its callback never runs", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("foe", "player2", { 12, 1, 0 }, RAIDER)
        activate_door("kn")
        State.resolve_decision("acc")
        assert.are.equal("action_choose_action", State.pending_decision.type)
        -- the synthetic choice of the other seat, raised ahead of the menu (a reaction would be)
        local menu = State.pending_decision
        State.pending_decision = nil
        local got = raise("player2")
        assert.are.equal("player2", State.pending_decision.player_key)
        State._decision_queue = { menu }
        assert.are.equal("B", Flow.CLASS.ability_choice)

        local saved = onSave()
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)

        assert.are.same({}, got, "a lost prompt never calls back")
        assert.is_truthy(line_with("Reloaded: Blue's Test Rite choice was abandoned."), chat())
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
    end)
end)
