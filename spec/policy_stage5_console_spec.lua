-- Learned policy / play console: a piloted seat's swift answers recorded (scripts/bot_match/recorder.lua
-- wrap_swift) and the console's answer shapes (scripts/play_console/shapes.lua).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local Rec = Game.Recorder
local S = dofile("scripts/play_console/shapes.lua")

describe("learned policy: a piloted seat's swift answers", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    it("are recorded as rows of kind swift, the answer unchanged, the chooser restored on stop", function()
        local real_r, real_p = SpellsSwift.bot_reaction_chooser, SpellsSwift.bot_proactive_chooser
        local calls = {}
        SpellsSwift.bot_reaction_chooser = function(pk)
            calls[#calls + 1] = pk
            return (pk == "player1") and "Price of Devotion" or nil
        end
        SpellsSwift.bot_proactive_chooser = function()
            return "Quick Step", "fin"
        end
        local rows = {}
        local h = Rec.install({
            emit = function(r)
                table.insert(rows, r)
            end,
            pilots = { player1 = "spec-pilot" },
        })
        local ctx = {
            window_type = "ally_lethal_damage",
            trigger_context = { target_id = "u1" },
            available_swifts = { "Price of Devotion", { card_name = "Ward" } },
        }
        assert.are.equal("Price of Devotion", SpellsSwift.bot_reaction_chooser("player1", ctx))
        assert.is_nil(SpellsSwift.bot_reaction_chooser("player2", ctx))
        local n, fin =
            SpellsSwift.bot_proactive_chooser("player1", { unit_id = "u2", available_swifts = { "Quick Step" } })
        assert.are.equal("Quick Step", n)
        assert.are.equal("fin", fin, "every return value passes through")
        h.stop()
        local sw = {}
        for _, r in ipairs(rows) do
            if r.kind == "swift" then
                sw[#sw + 1] = r
            end
        end
        assert.are.equal(2, #sw, "the piloted seat's two calls; the bot seat's none")
        assert.are.equal("player1", sw[1].seat)
        assert.are.equal("ally_lethal_damage", sw[1].window_type)
        assert.are.same({ "Price of Devotion", "Ward" }, sw[1].offered)
        assert.are.equal("Price of Devotion", sw[1].answer)
        assert.are.equal("u1", sw[1].unit)
        assert.is_true(sw[2].proactive)
        assert.are.equal("Quick Step", sw[2].answer)
        assert.are.same({ "player1", "player2" }, calls)
        assert.are.equal("Price of Devotion", SpellsSwift.bot_reaction_chooser("player1", ctx))
        local before = #rows
        SpellsSwift.bot_reaction_chooser("player1", ctx)
        assert.are.equal(before, #rows, "after stop nothing is recorded")
        SpellsSwift.bot_reaction_chooser, SpellsSwift.bot_proactive_chooser = real_r, real_p
    end)

    it("a recorder without pilots leaves the choosers alone", function()
        local f = function() end
        local real = SpellsSwift.bot_reaction_chooser
        SpellsSwift.bot_reaction_chooser = f
        local h = Rec.install({ emit = function() end })
        assert.are.equal(f, SpellsSwift.bot_reaction_chooser)
        h.stop()
        SpellsSwift.bot_reaction_chooser = real
    end)
end)

describe("play console: accepted answer shapes", function()
    local menu = {
        type = "action_choose_action",
        context = {
            available_active_relics = {
                { button_id = "everkeep", kind = "relic_swap", relic_name = "Everkeep Reliquary" },
            },
            available_legacies = { { legacy_name = "Andravon" } },
        },
    }
    local answers = {
        { label = "move", value = { action = "move", destination = { 1, 1.1, 2 } } },
        { label = "end activation", value = "end" },
    }

    it("accepts an offered shape and a listed relic / legacy button, nothing else", function()
        assert.is_true(S.ok(menu, answers, { action = "move", destination = { 5, 1.1, 5 } }))
        assert.is_true(S.ok(menu, answers, "end"))
        assert.is_true(S.ok(menu, answers, { action = "relic", relic_button = "everkeep" }))
        assert.is_true(S.ok(menu, answers, { action = "legacy", legacy_name = "Andravon" }))
        assert.is_false(S.ok(menu, answers, { action = "relic", relic_button = "fang" }))
        assert.is_false(S.ok(menu, answers, { action = "relic_swap", button_id = "everkeep" }))
        assert.is_false(S.ok(menu, answers, { action = "relic", relic_name = "Everkeep Reliquary" }))
        assert.is_false(S.ok(menu, answers, { action = "move", target = 1 }))
        assert.is_false(S.ok(menu, answers, "decline"))
    end)

    it("lists the relic shape among the accepted ones", function()
        local shapes = {}
        for _, a in ipairs(S.accepted(menu, answers)) do
            shapes[a.shape] = a.example
        end
        assert.are.same({ action = "relic", relic_button = "everkeep" }, shapes["{relic|action,relic_button}"])
        assert.is_not_nil(shapes["str:end"])
        assert.is_not_nil(shapes["{move|action,destination}"])
    end)

    it("reads the engine's re-prompt line, and only for that decision type", function()
        local l = "[decision] action_choose_action: no branch handles this answer (x) — re-prompting."
        assert.is_true(S.refused("action_choose_action", { "other", l }))
        assert.is_false(S.refused("deploy_select", { l }))
        assert.is_false(S.refused("action_choose_action", { "[decision] action_choose_action: giving up" }))
        assert.are.equal(3, S.MAX_REFUSALS, "the engine's MAX_UNRECOGNISED_REPROMPTS")
    end)
end)

describe("play console: the bot's dead fallbacks are never offered at an action menu", function()
    local dead = {
        { label = "first target", value = { target_id = "u1" } },
        { label = "first target (list)", value = { targets = { "u1" } } },
    }
    local live = {
        { label = "move", value = { action = "move", destination = { 1, 1.1, 2 } } },
        { label = "attack u1", value = { action = "attack", target_id = "u1" } },
        { label = "end activation", value = "end" },
    }
    local function list()
        local t = {}
        for _, a in ipairs(live) do
            t[#t + 1] = a
        end
        for _, a in ipairs(dead) do
            t[#t + 1] = a
        end
        return t
    end

    it("drops them from an action menu's list, keeps them for any other prompt", function()
        local got = S.offered({ type = "action_choose_action" }, list(), Rec.is_dead_answer)
        assert.are.equal(#live, #got)
        for i, a in ipairs(live) do
            assert.are.equal(a, got[i])
        end
        local other = S.offered({ type = "action_select_spell_target" }, list(), Rec.is_dead_answer)
        assert.are.equal(#live + #dead, #other)
    end)

    it("a live console lists none at a menu where the bot's own list has them", function()
        local is_win = package.config:sub(1, 1) == "\\"
        local tmp = ((os.getenv("TEMP") or os.getenv("TMPDIR") or "/tmp"):gsub("\\", "/"))
            .. "/console_dead_"
            .. tostring(os.time())
            .. "_"
            .. tostring(math.floor(os.clock() * 1e6))
        local function win(path)
            return is_win and (path:gsub("/", "\\")) or path
        end
        if is_win then
            os.execute('mkdir "' .. win(tmp .. "/out") .. '" 2>nul')
        else
            os.execute('mkdir -p "' .. tmp .. '/out" 2>/dev/null')
        end
        local chunk = tmp .. "/1.lua"
        local fh = assert(io.open(chunk, "w"))
        fh:write([[
setmetatable(C.auto, { __index = function(_, k) return k ~= "action_choose_action" end })
rawset(C.auto, "placement", true)
go()
local is_dead = GAME_REF.Recorder.is_dead_answer
local menus, raw_dead, listed_dead = 0, 0, 0
for _ = 1, 400 do
    local item = C.pending
    local d = item and item.decision
    if not (d and d.type == "action_choose_action") then
        break
    end
    menus = menus + 1
    local ok, raw = pcall(Bot.answers, item)
    local here = 0
    for _, a in ipairs(ok and raw or {}) do
        if is_dead(a) then
            here = here + 1
        end
    end
    ans()
    for _, a in ipairs(C.answers or {}) do
        if is_dead(a) then
            listed_dead = listed_dead + 1
        end
    end
    raw_dead = raw_dead + here
    if here > 0 then
        break
    end
    pick(1)
end
C.buf = {}
p("RESULT " .. menus .. " " .. raw_dead .. " " .. listed_dead)
]])
        fh:close()
        local lines = tmp .. "/stdin.txt"
        fh = assert(io.open(lines, "w"))
        fh:write("1 " .. chunk .. "\n")
        fh:close()
        local cmd = 'lua scripts/play_console/console.lua . "'
            .. tmp
            .. '" p1=sigrith:hard p2=thundersteps:hard me=player1 seed=7 record=0 < "'
            .. win(lines)
            .. '"'
        os.execute(cmd)
        local rf = io.open(tmp .. "/out/1.txt", "r")
        local text = rf and rf:read("*a") or ""
        if rf then
            rf:close()
        end
        if is_win then
            os.execute('rmdir /s /q "' .. win(tmp) .. '" 2>nul')
        else
            os.execute('rm -rf "' .. tmp .. '"')
        end
        local menus, raw_dead, listed_dead = text:match("RESULT (%d+) (%d+) (%d+)")
        assert.is_not_nil(menus, "console output: " .. text:sub(1, 600))
        assert.is_true(tonumber(raw_dead) > 0, "precondition: the bot's list held a dead fallback")
        assert.are.equal(0, tonumber(listed_dead))
    end)
end)
