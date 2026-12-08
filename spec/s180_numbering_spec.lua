-- luacheck: ignore
-- S180-B (the owner's ruling: "the bridge numbers what it shows; only the agent seat's own resolutions count"):
-- the agent seat's re-raise test ("that answer was refused; asked again") reads the seat's OWN answers, never a
-- counter the other seat's hidden activity moves. Differential: the same game with and without the other seat's
-- silent hand-gated prompt (every AgentView.HAND_GATED type, raised and declined out of the agent's sight): every
-- packet the agent seat's sink gets, and every body built from it, is identical.
-- Set-up copied from spec/s178_r8_spec.lua (its first 265 lines, the web parts left out).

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
require("effects.pack_spells_a")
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
require("agent_view")
require("agent_link")
require("agent_snapshot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- 12 HP
local SECRET_HAND = "Healing Light" -- Red's hand
local SECRET_DECK = "Diehard" -- Red's deck

local saved = {}
local said

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function unstub_all()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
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

local function tick(n)
    local w = nil
    for _ = 1, n or 1 do
        Bot._cooldown = 0
        w = Bot.tick()
    end
    return w
end

local function reset()
    State.init()
    State._game_epoch = 1 -- (the two games of a differential run in one process: the same epoch)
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
    -- (each run of a differential starts from the same flow count: the two games are run in one process)
    Phases._flow_serial = 0
    Flow._record = nil
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    Bot._remote_reset()
    Bot._levels = {}
    Bot.vs_bot = false
    Bot._watch = nil
    State.bot_players = {}
    State.remote_players = {}
    Bot.remote_sink = nil
    Bot.remote_options = nil
end

---Blue's REAL action menu, raised by the engine (Red's Raider far away).
local function blue_menu()
    card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
    State.players.player1.hand = { SECRET_HAND }
    State.players.player1.deck = { SECRET_DECK }
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    State.active_player = "player2"
    State.initiative = "player2"
    Engagement.update()
    local res = Actions.begin_activation("T")
    assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
    Phases._prompt_action()
    local d = State.pending_decision
    assert(d and d.type == "action_choose_action" and d.player_key == "player2", "fixture: Blue's menu")
    return d
end

before_each(function()
    _tts_mock.snapshot()
    reset()
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(_G.UI, "setAttribute", function() end)
end)

after_each(function()
    unstub_all()
    Bot.stop()
    State.set_bot_driving(false)
    Bot._levels = {}
    Bot.vs_bot = false
    Bot.remote_sink = nil
    Bot.remote_options = nil
    Bot._remote_reset()
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

---Every leaf of a snapshot text by its path ("root.key.key"), tables walked through their refs (each once per path):
---a copy of spec/s178_r8_spec.lua's (the AU1 audit). Table addresses and the cache lists are not leaves.
local function leaves(text)
    local g = AgentSnapshot.decode(text)
    local out = {}
    local function walk(v, path, depth, onpath)
        if type(v) ~= "table" then
            out[path] = tostring(v)
            return
        end
        if v.r == nil or depth > 40 then
            local ks = {}
            for k in pairs(v) do
                ks[#ks + 1] = tostring(k)
            end
            table.sort(ks)
            out[path] = "{" .. table.concat(ks, ",") .. "}"
            for k, x in pairs(v) do
                if type(x) ~= "table" then
                    out[path .. "." .. tostring(k)] = tostring(x)
                end
            end
            return
        end
        if onpath[v.r] then
            out[path] = "<cycle>"
            return
        end
        onpath[v.r] = true
        local t = g.tabs[v.r]
        out[path] = "<t>"
        for i = 1, #t[1] do
            local k = t[1][i]
            local kname = type(k) == "table" and ("<" .. (k.a or "t") .. ">") or tostring(k)
            walk(t[2][i], path .. "." .. kname, depth + 1, onpath)
        end
        onpath[v.r] = nil
    end
    for k, v in pairs(g.roots) do
        -- (~anchors / ~order number the event handlers by their registration in this PROCESS: the second game of a
        -- differential registers them anew, so they differ by run order alone; within one game AU1 (s178_r8)
        -- shows the hidden prompt leaves them as they were)
        if k ~= "~anchors" and k ~= "~order" then
            walk(v, k, 0, {})
        end
    end
    local list = {}
    for k, v in pairs(out) do
        list[#list + 1] = k .. "=" .. v
    end
    table.sort(list)
    return table.concat(list, "\n")
end

---Blue the agent seat (the mod's AgentView provider), a sink that keeps every packet and the body the mod builds
---from it in TTS (the mirror-off body). Returns the list the sink fills.
local function agent_blue()
    AgentView.install("player2")
    AgentView.rows_defer = nil -- the rows built in TTS (the mirror-off path; the mirror's own is test_s180.py)
    assert(Bot.set_remote("player2", true))
    Bot.stop()
    State.set_bot_driving(true)
    local got = {}
    Bot.set_remote_sink(function(p)
        -- what leaves TTS with the mirror on (the snapshot the mod posts for this packet), taken before the body
        local oks, snap = pcall(AgentSnapshot.capture, { seat = "player2", settle = false })
        local okb, b = pcall(AgentView.payload, p)
        got[#got + 1] = {
            packet = AgentView.json(p),
            snap = oks and leaves(snap) or ("fault " .. tostring(snap)),
            body = okb and AgentView.json(b) or ("fault " .. tostring(b)),
            p = p,
        }
    end)
    -- (each game of a differential names its own sink: the function index is built afresh)
    AgentSnapshot.reset_fn_index()
    return got
end

---Red's hand-gated prompt, raised (it waits for Red, a human seat) and declined at the HUD's door.
local function red_hidden(ty)
    State.set_pending_decision({
        type = ty,
        player_key = "player1",
        context = { unit_id = "R" },
        callback = function() end,
    })
    assert(State.pending_decision and State.pending_decision.type == ty, "fixture: Red's prompt raised")
end
local function red_declines(ty)
    assert(State.pending_decision and State.pending_decision.type == ty, "fixture: Red's prompt in front")
    if UI_Decision and UI_Decision.resolve then
        UI_Decision.resolve("decline")
    else
        State.resolve_decision("decline")
    end
    assert.is_nil(State.pending_decision, "fixture: Red's prompt gone")
end

local HG = {}
for ty in pairs(AgentView.HAND_GATED) do
    HG[#HG + 1] = ty
end
table.sort(HG)

---Packets and bodies of one run as one text (each record on its line), for an exact compare.
local function stream(got)
    local out = {}
    for i, g in ipairs(got) do
        out[#out + 1] = i .. " PACKET " .. g.packet
        out[#out + 1] = i .. " SNAPSHOT " .. g.snap
        out[#out + 1] = i .. " BODY " .. g.body
    end
    return table.concat(out, "\n")
end

-- =========================================================================
-- D1. The agent's answer is taken; the engine (in the variant) first asks Red its hidden question; then it asks Blue
-- the same question again (the answer was not carried out). The re-ask follows Blue's own answer directly, whatever
-- Red did out of sight: "refused" in both games, the same id, the same bodies.
-- =========================================================================
describe(
    "S180 D1 -- a re-ask straight off the agent's answer reads the same with or without Red's hidden prompt",
    function()
        ---@param ty string|nil the hidden prompt's type (nil: the game without it)
        ---@param async boolean|nil the engine takes the answer a frame later (a carry): Blue's menu resolves after the
        ---answer's delivery returned
        local function run(ty, async)
            reset()
            unstub_all()
            stub(_G, "printToAll", function(msg)
                table.insert(said, tostring(msg))
            end)
            stub(_G.UI, "setAttribute", function() end)
            local got = agent_blue()
            local d1 = blue_menu()
            tick()
            assert(#got == 1, "fixture: Blue's menu sent once")
            local p = got[1].p
            -- the engine takes the answer (Blue's menu resolved); in the variant its next step is Red's hidden question
            d1.callback = function()
                if ty then
                    red_hidden(ty)
                end
            end
            local real_act = Bot._act
            Bot._act = function()
                if not async then
                    State.resolve_decision("staged")
                end
                return true
            end
            local ok = Bot.remote_answer(p.id, p.gen, { code = "1", seq = 1 })
            Bot._act = real_act
            assert(ok, "fixture: the answer delivered")
            tick(2)
            if async then
                assert(State.pending_decision == d1, "fixture: the answer is still being carried out")
                State.resolve_decision("staged")
            end
            tick(2) -- Blue has nothing in front (nothing, or Red's prompt)
            if ty then
                red_declines(ty)
            end
            -- the engine asks Blue the same question again: a new table, the same public state
            Phases._prompt_action()
            assert(State.pending_decision and State.pending_decision.player_key == "player2", "fixture: re-asked")
            assert(State.pending_decision ~= d1, "fixture: a new table")
            tick()
            return got
        end

        for _, ty in ipairs(HG) do
            it("D1 (" .. ty .. ")", function()
                local without = run(nil)
                local with = run(ty)
                assert.are.equal(2, #without, "fixture: the re-ask reached the sink")
                assert.is_true(without[2].p.refused == true, "fixture: without Red's prompt the re-ask is a refusal")
                assert.are.equal(stream(without), stream(with))
            end)
        end

        -- D1b: the answer taken a frame later (its own table resolved after the delivery returned): the same
        for _, ty in ipairs(HG) do
            it("D1b async (" .. ty .. ")", function()
                local without = run(nil, true)
                local with = run(ty, true)
                assert.are.equal(2, #without, "fixture: the re-ask reached the sink")
                assert.is_true(without[2].p.refused == true, "fixture: without Red's prompt the re-ask is a refusal")
                assert.are.equal(stream(without), stream(with))
            end)
        end
    end
)

-- =========================================================================
-- D2. The seat's own count stays in TTS (no build reads it; nothing new ships)
-- =========================================================================
describe("S180 D2 -- the remote seat's own-answer count never ships", function()
    it("D2. Bot._remote.own and an answer's w.own are not in the capture", function()
        agent_blue()
        blue_menu()
        tick()
        local R = Bot._remote
        R.own = 37373
        R.cur.w = { own = 37374, seq_before = 1, seq_after = 2, decision = R.cur.decision }
        local text = AgentSnapshot.capture({ seat = "player2", settle = false })
        assert.is_nil(text:find("37373", 1, true), "Bot._remote.own shipped")
        assert.is_nil(text:find("37374", 1, true), "cur.w.own shipped")
        -- what the builds read of the remote seat still ships
        assert.is_truthy(text:find('"own"', 1, true) == nil, "no field named own in the capture")
    end)
end)

-- =========================================================================
-- D3 / D4. What counts between the agent's answer and a re-ask of the same question: the seat's OWN answers only.
-- D3: Blue's own die (the built-in bot rolls it for the remote seat) resolved in between -> a new question.
-- D4: Red, a BOT seat, answers its own prompt (a die) in between -> still the refusal of Blue's answer (the other
-- seat's resolutions never count, public or hidden: the owner's ruling).
-- =========================================================================
describe("S180 D3 / D4 -- only the agent seat's own answers make a re-ask a new question", function()
    ---Blue answers; the engine takes it and then raises `pk`'s die; the die's resolution asks Blue the same again.
    local function run(pk)
        local got = agent_blue()
        if pk == "player1" then
            Bot.set_seat("player1", true)
            Bot.stop()
        end
        local d1 = blue_menu()
        tick()
        assert(#got == 1, "fixture: Blue's menu sent once")
        local p = got[1].p
        d1.callback = function()
            State.set_pending_decision({
                type = "die_roll",
                player_key = pk,
                context = { reason = "s180 roll" },
                callback = function()
                    Phases._prompt_action()
                end,
            })
        end
        local real_act = Bot._act
        Bot._act = function()
            State.resolve_decision("staged")
            return true
        end
        assert(Bot.remote_answer(p.id, p.gen, { code = "1", seq = 1 }))
        Bot._act = real_act
        assert.are.equal("die_roll", State.pending_decision and State.pending_decision.type, "fixture: the die")
        for _ = 1, 30 do
            if #got >= 2 then
                break
            end
            tick()
        end
        assert.are.equal(2, #got, "fixture: the re-ask reached the sink")
        return got[2].p
    end

    it("D3. Blue's own die rolled by the bot in between: the re-ask is a new question (no refusal)", function()
        local p2 = run("player2")
        assert.is_falsy(p2.refused)
        assert.are.equal(0, p2.refusals)
    end)

    it("D4. Red's die (a bot seat's own answer) in between: still the refusal of Blue's answer", function()
        local p2 = run("player1")
        assert.is_true(p2.refused == true)
        assert.are.equal(1, p2.refusals)
    end)
end)
