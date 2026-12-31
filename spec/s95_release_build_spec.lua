-- S95 Stage C (docs/progress/phase_3g.md R-8): the release build.
--
-- `python scripts/build_lua.py --release` leaves the developer tooling out of
-- the Global script (build_lua.DEV_MODULES: debug_spawn, debug_overlay,
-- test_harness) and sets MALEDICTION_RELEASE first thing. (S350: card_spawn_db
-- ships: the Decks screen builds decks from it.) This
-- spec builds BOTH flavours with the real Python into a temp file and loads the
-- built text itself, section by section, into a sandbox environment with the
-- TTS mock -- so what is judged is the build product, not a module list this
-- spec keeps in step by hand. (The whole script cannot be one chunk here: PUC
-- Lua refuses more than 200 top-level locals in a chunk, MoonSharp does not.)
--
-- The sandbox matters: busted runs every spec in one Lua state, so TestRunner /
-- DebugOverlay from other spec files can sit in the real _G. In the sandbox,
-- `_G` is the sandbox, and a dev global exists only if the build defined it.
--
-- The dev flavour is the control for every release assertion: the same loader
-- sees 3 battlefield buttons and a consumed `!show` there, so a "none" in the
-- release cannot be a loader that sees nothing.

local DEV_SECTIONS = { "debug_spawn.lua", "debug_overlay.lua", "test_harness.lua" }
local AUTHOR_SECTION = "author Global (mod_extracts/global_script.lua, verbatim)"
local RELEASE_SECTION = "release build (build_lua.py --release)"

local function tmp_path(tag)
    local dir = os.getenv("TEMP") or os.getenv("TMP") or "."
    local sep = package.config:sub(1, 1)
    return dir .. sep .. string.format("s95_release_build_%s_%d.lua", tag, math.random(1, 1e9))
end

---Run build_lua.py into a temp file and return the built text.
---@param release boolean
---@return string
local function build(release)
    local out = tmp_path(release and "rel" or "dev")
    local cmd = 'python scripts/build_lua.py --out "' .. out .. '"' .. (release and " --release" or "") .. " 2>&1"
    local ph = assert(io.popen(cmd), "io.popen is needed to run the build")
    local log = ph:read("a")
    ph:close()
    local f = io.open(out, "rb")
    assert(f, "the build wrote nothing (" .. cmd .. "):\n" .. tostring(log))
    local text = f:read("a")
    f:close()
    os.remove(out)
    return (text:gsub("\r\n", "\n"))
end

---Split a built script at its `-- ===== name =====` markers.
---@return table sections { {name=, text=}, ... } in build order
local function sections_of(text)
    local out, cur = {}, nil
    for line in (text .. "\n"):gmatch("(.-)\n") do
        local name = line:match("^%-%- ===== (.-) =====$")
        if name then
            cur = { name = name, lines = {} }
            out[#out + 1] = cur
        elseif cur then
            cur.lines[#cur.lines + 1] = line
        end
    end
    for _, s in ipairs(out) do
        s.text = table.concat(s.lines, "\n")
        s.lines = nil
    end
    return out
end

local function names_of(sections)
    local out = {}
    for _, s in ipairs(sections) do
        out[#out + 1] = s.name
    end
    return out
end

local function has(list, x)
    for _, v in ipairs(list) do
        if v == x then
            return true
        end
    end
    return false
end

local STD = {
    "assert",
    "error",
    "ipairs",
    "pairs",
    "next",
    "pcall",
    "xpcall",
    "print",
    "rawequal",
    "rawget",
    "rawset",
    "rawlen",
    "select",
    "setmetatable",
    "getmetatable",
    "tonumber",
    "tostring",
    "type",
    "load",
    "loadfile",
    "dofile",
    "require",
    "collectgarbage",
    "_VERSION",
    "string",
    "table",
    "math",
    "os",
    "io",
    "coroutine",
    "debug",
    "utf8",
    "package",
}

---Load every section of a built script into a fresh sandbox, in order.
---@return table env
local function load_into_sandbox(sections)
    local env = {}
    for _, k in ipairs(STD) do
        env[k] = _G[k]
    end
    env.unpack = table.unpack
    env._G = env
    assert(loadfile("spec/tts_mock.lua", "t", env))()
    for _, s in ipairs(sections) do
        local chunk, err = load(s.text, "=" .. s.name, "t", env)
        assert(chunk, "section " .. s.name .. " does not compile: " .. tostring(err))
        local ok, run_err = pcall(chunk)
        assert(ok, "section " .. s.name .. " threw at load: " .. tostring(run_err))
    end
    return env
end

---onLoad through the installed dispatcher, with a combined save that has the
---engine switch ON. Returns the number of battlefield buttons created.
local function load_engine_on(env)
    local buttons = 0
    env.getObjectFromGUID = function(guid)
        if guid == env.Config.GUIDS.battlefield then
            return {
                createButton = function()
                    buttons = buttons + 1
                end,
                clearButtons = function() end,
            }
        end
        return nil
    end
    env.JSON.decode = function(s)
        if s == "ENGINE-ON" then
            return { engine_mode = { enabled = true } }
        end
        return nil
    end
    env.onLoad("ENGINE-ON")
    assert(env.EngineMode.enabled == true, "the save should have switched the engine on")
    return buttons
end

describe("S95 R-8: the release build", function()
    local built = {}
    local function get(flavour)
        if not built[flavour] then
            local text = build(flavour == "release")
            built[flavour] = { text = text, sections = sections_of(text) }
        end
        return built[flavour]
    end

    it("leaves out exactly the dev modules, and nothing else", function()
        local dev, rel = names_of(get("dev").sections), names_of(get("release").sections)
        for _, name in ipairs(DEV_SECTIONS) do
            assert.is_true(has(dev, name), "control: the dev build has the " .. name .. " section")
            assert.is_false(has(rel, name), "the release build has no " .. name .. " section")
        end
        local expected = {}
        for _, name in ipairs(dev) do
            if not has(DEV_SECTIONS, name) then
                expected[#expected + 1] = name
            end
        end
        table.insert(expected, 1, RELEASE_SECTION)
        assert.are.same(expected, rel)
        assert.is_true(has(rel, "mod_integrity.lua"), "ModIntegrity ships: it guards a release")
        assert.is_true(has(rel, AUTHOR_SECTION), "the author Global ships verbatim")
        assert.is_false(has(dev, RELEASE_SECTION), "a dev build sets no release flag")
    end)

    it("loads without the dev modules and defines none of their globals", function()
        local env = load_into_sandbox(get("release").sections)
        assert.is_true(env.MALEDICTION_RELEASE)
        assert.is_nil(env.TestRunner)
        assert.is_nil(env.DebugOverlay)
        assert.is_nil(env.DebugSpawn)
        assert.is_table(env.ModIntegrity)
        -- S350: the card faces and the deck lists ship (the Decks screen builds decks from them)
        assert.is_table(env.CARD_SPAWN_DB)
        assert.is_table(env.CARD_SPAWN_DB["Tarok Beast"])
        assert.is_table(env.DECK_LISTS)
        assert.is_table(env.DECK_LISTS.thundersteps)
        assert.is_function(env.DeckBuild.deck_object_data)
        local dev = load_into_sandbox(get("dev").sections)
        assert.is_table(dev.TestRunner, "control: the dev build defines TestRunner")
        assert.is_table(dev.DebugOverlay, "control: the dev build defines DebugOverlay")
        assert.is_nil(dev.MALEDICTION_RELEASE)
    end)

    it("onLoad with the engine on creates no battlefield dev buttons", function()
        local env = load_into_sandbox(get("release").sections)
        assert.are.equal(0, load_engine_on(env))
        -- setup.lua's re-create after a clearButtons lands on the same global.
        env.create_battlefield_debug_buttons()
        local dev = load_into_sandbox(get("dev").sections)
        assert.are.equal(3, load_engine_on(dev), "control: Run Tests / Show Regions / Auto Husks")
    end)

    it("the ! chat commands are inert and ordinary chat passes through", function()
        local env = load_into_sandbox(get("release").sections)
        load_engine_on(env)
        local red = { color = "Red", steam_name = "r" }
        assert.is_nil(env.onChat("!show", red), "not consumed: no DebugOverlay")
        assert.is_nil(env.onChat("!give unit Tarok Beast", red))
        assert.is_nil(env.onChat("good game", red))
        local dev = load_into_sandbox(get("dev").sections)
        load_engine_on(dev)
        assert.is_false(dev.onChat("!show", red), "control: the dev build consumes !show")
        assert.is_nil(dev.onChat("good game", red))
    end)

    it("runTests / listTests / onDebugRunTests refuse without touching the switch", function()
        local env = load_into_sandbox(get("release").sections)
        load_engine_on(env)
        env.EngineMode.set_enabled(false)
        local encoded = {}
        env.JSON.encode = function(v)
            encoded[#encoded + 1] = v
            return "ENCODED"
        end
        assert.are.equal("ENCODED", env.runTests("all"))
        assert.are.equal("ENCODED", env.listTests())
        env.onDebugRunTests()
        assert.is_false(env.EngineMode.enabled, "a refused runTests leaves the engine off")
        assert.are.equal(2, #encoded)
        assert.are.equal("no test harness in this build", encoded[1].error)
        assert.are.equal("no test harness in this build", encoded[2].error)
    end)

    -- S95 review F14: make_release.py wraps the Global of the pristine file it
    -- is GIVEN, not the tracked mod_extracts/global_script.lua, and warns when
    -- the two differ. The patchers are skipped (PATCHERS = ()); everything
    -- else is the real build into a temp output.
    local function make_release(author_lua, objects_json)
        local pristine = tmp_path("pristine"):gsub("%.lua$", ".json")
        local out = tmp_path("out"):gsub("%.lua$", ".json")
        local driver = tmp_path("driver"):gsub("%.lua$", ".py")
        local f = assert(io.open(driver, "wb"))
        f:write(table.concat({
            "import json, pathlib, sys",
            "sys.path.insert(0, 'scripts')",
            "import make_release as m",
            "author = pathlib.Path(sys.argv[1]).read_bytes().decode('utf-8')",
            "pathlib.Path(sys.argv[2]).write_text(json.dumps({'SaveName': 'x', 'LuaScript': author, "
                .. "'LuaScriptState': '', 'XmlUI': '<Panel id=\"mainMenu\" />', "
                .. "'ObjectStates': json.loads(pathlib.Path(sys.argv[4]).read_text(encoding='utf-8'))}), "
                .. "encoding='utf-8')",
            "m.PATCHERS = ()",
            "rc = m.build(pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]))",
            "script = json.loads(pathlib.Path(sys.argv[3]).read_text(encoding='utf-8'))['LuaScript']",
            "print('RC', rc)",
            "xml = json.loads(pathlib.Path(sys.argv[3]).read_text(encoding='utf-8'))['XmlUI']",
            "print('XML_KEEPS_AUTHOR', xml.startswith('<Panel id=\"mainMenu\" />'))",
            "print('OVERLAYS', xml.count('id=\"engineLoadingOverlay\"'))",
            "print('OVERLAY_ACTIVE', 'raycastTarget=\"true\" active=\"true\"' in xml)",
            "print('OVERLAY_HINT', 'Please wait until the engine code loads.' in xml)",
            "print('SENTINELS', xml.count('id=\"engineXmlBlockStart\"'), xml.count('id=\"engineXmlBlockEnd\"'))",
            "assets = json.loads(pathlib.Path(sys.argv[3]).read_text(encoding='utf-8')).get('CustomUIAssets') or []",
            "names = sorted(a['Name'] for a in assets if a['URL'].startswith('https://steam'))",
            "print('MENU_ASSETS', len(names), names[0], names[12], names[-1])",
            "print('ASSET_TYPES', sorted(set(a['Type'] for a in assets)))",
            "print('HAS_MARK', 'S95_F14_PRISTINE_MARK' in script)",
            "print('HAS_EXTRACT', 'function setupBasic' in script)",
        }, "\n"))
        f:close()
        local author_file = tmp_path("author")
        f = assert(io.open(author_file, "wb"))
        f:write(author_lua)
        f:close()
        local objects_file = tmp_path("objects")
        f = assert(io.open(objects_file, "wb"))
        f:write(objects_json or "[]")
        f:close()
        local ph = assert(
            io.popen(
                'python "'
                    .. driver
                    .. '" "'
                    .. author_file
                    .. '" "'
                    .. pristine
                    .. '" "'
                    .. out
                    .. '" "'
                    .. objects_file
                    .. '" 2>&1'
            )
        )
        local log = ph:read("a")
        ph:close()
        for _, p in ipairs({ pristine, out, driver, author_file, objects_file }) do
            os.remove(p)
        end
        return log
    end

    it("make_release wraps the pristine file's own Global and warns that the extract is stale (F14)", function()
        local log = make_release("-- S95_F14_PRISTINE_MARK\nfunction onSave() return '' end\n")
        assert.truthy(log:find("RC 0", 1, true), log)
        assert.truthy(log:find("HAS_MARK True", 1, true), log)
        assert.truthy(log:find("HAS_EXTRACT False", 1, true), "the tracked extract was wrapped: " .. log)
        assert.truthy(log:find("WARNING: .-global_script%.lua is stale"), log)
    end)

    -- 2026-12-07: TTS shows a save's own XmlUI from the first frame, and the
    -- engine's document lands seconds later, so the release save carries the
    -- loading overlay itself, between the sentinels main.lua strips.
    it("make_release puts the loading overlay, declared active, into the save's own XmlUI", function()
        local log = make_release("function onSave() return '' end\n")
        assert.truthy(log:find("RC 0", 1, true), log)
        assert.truthy(log:find("XML_KEEPS_AUTHOR True", 1, true), log)
        assert.truthy(log:find("OVERLAYS 1", 1, true), log)
        assert.truthy(log:find("OVERLAY_ACTIVE True", 1, true), log)
        assert.truthy(log:find("OVERLAY_HINT True", 1, true), log)
        assert.truthy(log:find("SENTINELS 1 1", 1, true), log)
    end)

    -- S231 (2026-12-10): the seeker menu's art (portraits, badges) is declared in the
    -- release save's own CustomUIAssets (as the mod declares its own), so a
    -- first load does not depend on the engine adding them at run time. The
    -- names and addresses are read from lua/setup.lua, the one place they live.
    it("make_release declares the seeker menu art in the save's CustomUIAssets", function()
        local log = make_release("function onSave() return '' end\n")
        assert.truthy(log:find("RC 0", 1, true), log)
        -- AMENDED 2026-12-28: 59 (+ Workshop icon, 24 loading pictures, Malediction Stats logo, magnifier)
        -- AMENDED S407 (2026-12-29): 61 (+ the Top ranked icon, + the Male Lab icon); round 5: 69 (+ the eight credit
        -- badges, engineMenu_badge_*, which sort first)
        -- AMENDED S418: 72 (+ the two Male Lab pictures by source, and the shine, engineShine, sorted last)
        assert.truthy(log:find("MENU_ASSETS 72 engineMenu_badge_base engineMenu_learn engineShine", 1, true), log)
        assert.truthy(log:find("ASSET_TYPES [0]", 1, true), log)
    end)

    -- 2026-12-07: a release build does not run ModIntegrity in the game (it
    -- froze the opening menu for 4 s), so make_release runs the same Lua check
    -- on the save it built and refuses a save with a patch missing.
    it("make_release runs the mod-patch check and passes a clean save", function()
        local log = make_release(
            "function onSave() return '' end\n",
            [=[[{"Nickname":"Bag","ContainedObjects":[{"Nickname":"ok","LuaScript":"function f() end"}]}]]=]
        )
        assert.truthy(log:find("RC 0", 1, true), log)
        assert.truthy(log:find("mod-patch check", 1, true), log)
    end)

    it("make_release refuses a save whose standee still has the author's HP-bar click", function()
        local log = make_release(
            "function onSave() return '' end\n",
            [=[[{"Nickname":"Bag","ContainedObjects":[{"Nickname":"s",]=]
                .. [=["LuaScript":"<Text id=x onClick='UI_ModifyHealth' />"}]}]]=]
        )
        assert.is_nil(log:find("RC 0", 1, true), log)
        assert.truthy(log:find("ERROR: mod patch missing: hp_click", 1, true), log)
    end)

    it("make_release prints no stale warning when the extract matches (CRLF-normalised)", function()
        local fh = assert(io.open("mod_extracts/global_script.lua", "rb"))
        local extract = fh:read("a")
        fh:close()
        local log = make_release((extract:gsub("\r\n", "\n"):gsub("\n", "\r\n")))
        assert.truthy(log:find("RC 0", 1, true), log)
        assert.truthy(log:find("HAS_EXTRACT True", 1, true), log)
        assert.is_nil(log:find("is stale", 1, true), log)
    end)

    it("--release never targets the dev save or the Workshop mod", function()
        local cmd = "python -c \"import sys; sys.path.insert(0, 'scripts'); import build_lua as b; "
            .. "print(b._is_dev_target(b.DEFAULT_SAVE), b._is_dev_target(b.DEFAULT_MOD), "
            .. "b._is_dev_target('Saves/Malediction_Rules_Engine.json'))\" 2>&1"
        local ph = assert(io.popen(cmd))
        local out = ph:read("a")
        ph:close()
        assert.are.equal("True True False", (out:gsub("%s+$", "")))
    end)
end)
