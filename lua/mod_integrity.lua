-- ModIntegrity: on-load checks that warn when the mod is missing a
-- required out-of-band patch (mod-side data the engine can't fix at runtime).
--
-- A Workshop re-download overwrites Mods/Workshop/3408533548.json and reverts
-- every mod-side patch at once, so each patch that can silently regress needs
-- a detector here. Both current checks scan the same standee scripts, so they
-- share a single getAllObjects() walk.
--
-- 1. ModifyMaxHealth bump (`scripts/fix_max_health_bump.py`): 438 of the
--    mod's 516 standee model scripts (v14.2.2) ship a `ModifyMaxHealth` body
--    that also bumps `state.health.current` by `params.amount`. The engine
--    pairs ModifyMaxHealth(+N) with ModifyHealth(+N) to honor the "Max Health
--    +N raises both current and max" rule, so with the engine ON those
--    standees double-bump current on equip (Everlasting Heart lands a unit at
--    22/17 instead of 17/17). S95 (ruling R-6) made the patch conditional
--    ("v2"): each bump is wrapped as
--    `if not Global.getVar("engineEnabled") then <bump> end`, so with the
--    engine OFF the author's behaviour is back. v0 (the author's text) and v1
--    (the pre-S95 patch, which deleted the bump lines) both need a re-patch.
--
-- 2. HP-bar click (`scripts/disable_standee_hp_clicks.py`): the HUD's
--    `_HealthBar_Text` element ships with `onClick='UI_ModifyHealth'`, so a
--    player can click the bar and mutate the standee's internal
--    `state.health.current` directly. Every engine write is a delta
--    (HudCompat.modify_health), never an absolute set, so with the engine ON
--    the drift between State.units[id].health and the bar is permanent. v2
--    points the attribute at `UI_ModifyHealthGuarded`, a wrapper that returns
--    early while `engineEnabled` is set and otherwise calls the author's
--    handler. v0 (the author's attribute) and v1 (attribute deleted) both
--    need a re-patch.

ModIntegrity = {}

-- The current-bump line ALSO appears inside the canonical `ModifyHealth`
-- body, so the max-health check reads only the `ModifyMaxHealth` function: from
-- its definition to the next `function ` in the script (or the end). Inside it,
-- every `maxHealthMod` accumulator must have a GUARDED bump. `%s*` in Lua
-- patterns matches the tabs and spaces between tokens.
local MH_BUMP_PATTERN = "state%.health%.current%s*=%s*math%.max%(0,"
    .. "%s*state%.health%.current%s*%+%s*params%.amount%)"
local MH_GUARDED_PATTERN = 'if not Global%.getVar%("engineEnabled"%) then%s*' .. MH_BUMP_PATTERN
local MH_ACCUMULATOR_PATTERN = "maxHealthMod%s*=%s*maxHealthMod%s*%+%s*params%.amount"

---@param text string
---@param pattern string
---@return integer
local function count_matches(text, pattern)
    local n = 0
    for _ in text:gmatch(pattern) do
        n = n + 1
    end
    return n
end

---@param script string|nil
---@return boolean needs_patch True if this script's ModifyMaxHealth is the author's (v0) or the old patch (v1).
local function script_is_buggy(script)
    if type(script) ~= "string" or script == "" then
        return false
    end
    local start = script:find("function ModifyMaxHealth", 1, true)
    if not start then
        return false
    end
    local stop = script:find("function ", start + 1, true)
    local body = script:sub(start, stop and (stop - 1) or #script)
    -- Every accumulator needs its own guarded bump. That one count catches v0
    -- (bumps present, none guarded), v1 (bumps deleted) and a half-applied v2.
    -- The one-line variant (78 standees) has no accumulator and no bump, and
    -- is fine as it is. (A separate "unguarded bump" count was measured
    -- redundant on every real body: each bump sits beside an accumulator.)
    return count_matches(body, MH_ACCUMULATOR_PATTERN) > count_matches(body, MH_GUARDED_PATTERN)
end

-- v0: the author's attribute. The closing quote keeps it from matching the v2
-- attribute `onClick='UI_ModifyHealthGuarded'` (plain find, no pattern magic).
local HP_CLICK_ATTR = " onClick='UI_ModifyHealth'"
local HP_GUARDED_ATTR = " onClick='UI_ModifyHealthGuarded'"
local HP_GUARDED_FN = "function UI_ModifyHealthGuarded("

---@param script string|nil
---@return boolean needs_patch True if this script's HP bar is the author's click (v0) or the old patch (v1).
local function script_has_hp_click(script)
    if type(script) ~= "string" or script == "" then
        return false
    end
    if script:find(HP_CLICK_ATTR, 1, true) then
        return true
    end
    -- v1: a `_HealthBar_Text` element with no onClick at all, up to its text.
    for attrs in script:gmatch("_HealthBar_Text'(.-) text='") do
        if not attrs:find("onClick=", 1, true) then
            return true
        end
    end
    -- A half-applied v2: the attribute points at a wrapper that is not defined.
    return script:find(HP_GUARDED_ATTR, 1, true) ~= nil and script:find(HP_GUARDED_FN, 1, true) == nil
end

-- 3. Pack CardID renumbering (`scripts/fix_pack_card_ids.py`): the v14.2.2
--    Reinforcement Pack cards ship on sheets 150-177 / CardIDs 15000-17700,
--    13 of which collide with existing physical cards (17600 is also Price
--    of Devotion, 15000 is also Thundersteps, ...). CARD_ID_MAP is flat and
--    CardID-first, so unrenumbered pack cards make the engine silently play
--    the wrong card. The patch moves them to sheets 900-927 / 90000-92700,
--    keyed by FaceURL — the only safe discriminator, since existing physical
--    cards legitimately use CustomDeck keys in the 150-180 range.
local PACK_FACE_URLS = {}
for _, ugc in ipairs({
    "10762624642284426851/471090EB6B769E5D1C9AF9BA67B810E4A84E30EA",
    "13937269257499039076/C87DE3BA1609D98B3CA0A9FA53A61A941E2C942B",
    "10542502470519908777/83AA93D17677E666E221F053CC152B6C559633A9",
    "10737574045777333389/51AC71351DEA46B150CC8ECC942FE4E78FC6DCAB",
    "16316452429677176686/86D475B9B65F3A759BA622D4845FC35B5ED4883E",
    "16021403150658506695/44A75D6D42D75B4DF9F6B14D33DF006ABEB4C767",
    "13712195140759367807/378DA0F4B158615DABAE7D96591EC3BCDFC874DD",
    "18204314483835724118/35D55E48475C14B2720D614DC81C7F1A75BC7106",
    "12054123905896623345/45682D30F6F646E5EDE187ECEFD47761B2DBC65B",
    "11170280814198724450/D30579D0FDF4D41DF4C281897877E199FBF129DB",
    "10660051327564540421/367D47EEB15DA5A185C5B27659AF73627505645C",
    "11033333513099101587/6DB0DF38DE086E02861DDBC3AC883E63C8E1AD9C",
    "16608989488152006972/73DDFA795947E3C64C091B875E4B9A5BDE6CE5BD",
    "15171645887217952950/048AFC31B6DABC3E50DF8B0B4F7FB63D31CFC6D2",
    "12702150446113405807/6F0D2F370EF9C79281C4469008DF7053AE7A4FF2",
    "9495340938668525026/342F98A28D7520F675C18913B798B492A9E816EE",
    "15270738192567627628/2DDCDE2C05791492E325F511ECE879A3D05A167F",
    "14488613511118679174/A11A74DFDB90F5187F912BC1A61DB066137667B4",
    "17028355090497824238/0C5C3272A713809EEBCA38FCEAA4250EC7348555",
    "17272614517425054510/38C1BEAABB99C002D7B188D469BBB717B7052076",
    "17080206083953366562/406AA42F84C99132319FF5325475A5E63B3C0985",
    "16345776919080764514/9D01CBAE3850F47A468FD1EC0D5A25ADB6D5693A",
    "17462198241892769637/39A0341997328A2E0C99DC9D8B7973F249775877",
    "13741874615008015944/361F6B10EA5D6D04447A7F161876F8BD2D234CB9",
    "16762856364986660427/20052EBDA78162CEDEAF8F7538CA44A5EF817BF8",
    "16165160746662191400/42CBF7AA6D72299A982742562B869F3982F43C21",
    "11560998242618857490/318DCA27C308998B0FED4B6BAC3B15EEF84DD39B",
    "16497692014373762524/1FE7D31E2317355570880D7408B575F717CADDBE",
}) do
    PACK_FACE_URLS["https://steamusercontent-a.akamaihd.net/ugc/" .. ugc .. "/"] = true
end

-- 3b. The 11 November 2026 update, same patcher. Five relics came back on new
--     sheets (keys 150-154: 15000 is also Thundersteps, and CARD_ID_MAP knows
--     none of them); the patch puts them back on the keys they had (135, 137,
--     138, 141, 145), so they read as the same five relics. The Mad Jonru deck
--     sits on key 180, which is Londriel's; the patch moves it to 928.
--     Face URL -> the one key it may sit on.
local MOVED_FACE_KEYS = {}
for ugc, key in pairs({
    ["11362177550351597993/1C9ED6920DE8621743D3E0D4FEF54A5C3E925157"] = 135, -- Tempest Scepter
    ["18303643330135201891/37754374FC6A5AD248A7EDBC6B566D52073513AE"] = 137, -- Veilpiercer
    ["10066336998752965201/6E91FE36B1D2304F2C5BE45EB0C866ABDFA9DC29"] = 138, -- Everlasting Heart
    ["16922249678423591175/6684226C9A020E6283D69DA812030FB60EFB8AC8"] = 141, -- Everkeep Reliquary
    ["14813938669034911875/6B9CBA4232A5D42FFD35A8A0BB27229827CC9A61"] = 145, -- Trapjaw Chain
    ["18213187699459706227/8CF03623F83440FB07E37AC0229FAF1154CA6E9A"] = 928, -- Mad Jonru deck sheet
}) do
    MOVED_FACE_KEYS["https://steamusercontent-a.akamaihd.net/ugc/" .. ugc .. "/"] = key
end

---@param node table A getData() node (object or ContainedObjects entry).
---@return boolean stale True if a pack face still sits on an un-renumbered CustomDeck key.
local function node_has_stale_pack_ids(node)
    local cd = node.CustomDeck
    if type(cd) ~= "table" then
        return false
    end
    for k, sheet in pairs(cd) do
        if type(sheet) == "table" and PACK_FACE_URLS[sheet.FaceURL or ""] then
            local key = tonumber(k)
            if key and key < 900 then
                return true
            end
        end
        local want = type(sheet) == "table" and MOVED_FACE_KEYS[sheet.FaceURL or ""] or nil
        if want and tonumber(k) ~= want then
            return true
        end
    end
    return false
end

-- Walk a getData() result, calling visit() on each data node (the root and
-- every ContainedObjects entry, recursively). Short-circuits when visit()
-- returns true.
-- 4. Aura script write (`scripts/fix_aura_script_write.py`): every standee
--    and husk script spawns its aura ring in `showAura()` and installs a
--    follower script on it with `setLuaScript`. Tabletop Simulator 2.0 stops a
--    script that copies code able to write scripts, and the game setup clones
--    the husks: the Global script is stopped when a game mode is chosen (the
--    author's own mod too). The patch removes the install; the model moves its
--    ring itself (`AuraFollowTick`).
---@param script string|nil
---@return boolean needs_patch True if this script still installs a script on its aura ring.
local function script_writes_aura_script(script)
    if type(script) ~= "string" or script == "" then
        return false
    end
    return script:find("function showAura()", 1, true) ~= nil and script:find("setLuaScript(", 1, true) ~= nil
end

---@param data table|nil
---@param visit fun(node: table): boolean
---@return boolean stopped
local function walk_data(data, visit)
    if type(data) ~= "table" then
        return false
    end
    if visit(data) then
        return true
    end
    local contained = data.ContainedObjects
    if type(contained) == "table" then
        for _, child in ipairs(contained) do
            if walk_data(child, visit) then
                return true
            end
        end
    end
    return false
end

---Scan top-level objects (and their containers recursively) for standee
---scripts that are missing either mod-side patch. A Workshop update reverts
---both at once, so a single walk collects both verdicts — short-circuiting on
---the first hit would hide the other regression.
---@return table results { max_health: boolean, max_health_sample: string|nil,
---                        hp_click: boolean, hp_click_sample: string|nil }
function ModIntegrity._scan_standees()
    local results = {
        max_health = false,
        max_health_sample = nil,
        hp_click = false,
        hp_click_sample = nil,
        pack_ids = false,
        pack_ids_sample = nil,
        aura_script = false,
        aura_script_sample = nil,
    }

    local all = getAllObjects()
    if type(all) ~= "table" then
        return results
    end

    for _, obj in ipairs(all) do
        if results.max_health and results.hp_click and results.pack_ids and results.aura_script then
            break
        end
        local ok, data = pcall(function()
            return obj.getData()
        end)
        if ok and type(data) == "table" then
            local found_max_health, found_hp_click, found_pack_ids, found_aura = false, false, false, false
            walk_data(data, function(node)
                local script = node.LuaScript
                if type(script) == "string" then
                    if not results.max_health and script_is_buggy(script) then
                        found_max_health = true
                    end
                    if not results.hp_click and script_has_hp_click(script) then
                        found_hp_click = true
                    end
                    if not results.aura_script and script_writes_aura_script(script) then
                        found_aura = true
                    end
                end
                if not results.pack_ids and node_has_stale_pack_ids(node) then
                    found_pack_ids = true
                end
                -- Stop this object's walk only once nothing more can be learned.
                return (results.max_health or found_max_health)
                    and (results.hp_click or found_hp_click)
                    and (results.pack_ids or found_pack_ids)
                    and (results.aura_script or found_aura)
            end)

            if found_max_health or found_hp_click or found_pack_ids or found_aura then
                -- Try to surface a recognisable name. The root object's own
                -- LuaScript may not be the offending one; just use whatever
                -- top-level nickname this object has.
                local ok_nick, nick = pcall(function()
                    return obj.getName() or obj.getDescription() or ""
                end)
                local sample = (ok_nick and nick ~= "") and nick or nil
                if found_max_health then
                    results.max_health = true
                    results.max_health_sample = results.max_health_sample or sample
                end
                if found_hp_click then
                    results.hp_click = true
                    results.hp_click_sample = results.hp_click_sample or sample
                end
                if found_pack_ids then
                    results.pack_ids = true
                    results.pack_ids_sample = results.pack_ids_sample or sample
                end
                if found_aura then
                    results.aura_script = true
                    results.aura_script_sample = results.aura_script_sample or sample
                end
            end
        end
    end
    return results
end

local RED = { r = 1, g = 0.3, b = 0.3 }

---@param lines string[]
---@param sample string|nil
local function report(lines, sample)
    if sample then
        table.insert(lines, 2, "Detected on: '" .. sample .. "' (and likely others).")
    end
    for _, line in ipairs(lines) do
        printToAll(line, RED)
    end
end

---Run all integrity checks. Called once from main.onLoad. Failures print a
---loud chat warning and a one-shot broadcast banner; the engine keeps running
---so the host can read the diagnostic and apply the fix without restarting.
function ModIntegrity.check_all()
    local results = ModIntegrity._scan_standees()
    if not (results.max_health or results.hp_click or results.pack_ids or results.aura_script) then
        return
    end

    if results.max_health then
        report({
            "[Malediction] WARNING — mod patch missing.",
            "Some standees carry a ModifyMaxHealth body that is not engine-aware (the author's, or the",
            "pre-S95 patch). With the rules engine ON a Max-Health relic double-bumps current HP",
            "(e.g. Everlasting Heart shows 22/17 instead of 17/17); with it OFF the mod must play as the author's.",
            "To fix, run from the project root:",
            "    python scripts/fix_max_health_bump.py",
            "Then quit TTS and reopen the mod so the patched scripts reload.",
            "(See docs/dev/mod_patches.md for details.)",
        }, results.max_health_sample)
    end

    if results.hp_click then
        report({
            "[Malediction] WARNING — mod patch missing.",
            "Some standees wire the HP bar without the engine guard (the author's onClick='UI_ModifyHealth',",
            "or the pre-S95 patch with no click at all). With the rules engine ON a click changes HP",
            "behind the engine's back; with it OFF the bar must be clickable as in the author's mod.",
            "To fix, run from the project root:",
            "    python scripts/disable_standee_hp_clicks.py",
            "Then quit TTS and reopen the mod so the patched scripts reload.",
            "(See docs/dev/mod_patches.md for details.)",
        }, results.hp_click_sample)
    end

    if results.pack_ids then
        report({
            "[Malediction] WARNING — mod patch missing.",
            "Reinforcement Pack cards, the five relics re-issued in November 2026 or the Mad Jonru deck",
            "still carry the author's CardIDs, which collide with existing cards or name none — the",
            "engine would silently play the wrong card (e.g. 17600 reads as Price of Devotion).",
            "To fix, run from the project root:",
            "    python scripts/fix_pack_card_ids.py",
            "Then quit TTS and reopen the mod so the renumbered cards reload.",
            "(See docs/dev/mod_patches.md for details.)",
        }, results.pack_ids_sample)
    end

    if results.aura_script then
        report({
            "[Malediction] WARNING — mod patch missing.",
            "Standee and husk scripts still install a script on their aura ring (setLuaScript).",
            "Tabletop Simulator 2.0 stops the game's script for that as soon as a game mode is chosen.",
            "To fix, run from the project root:",
            "    python scripts/fix_aura_script_write.py",
            "Then quit TTS and reopen the mod so the patched scripts reload.",
            "(See docs/dev/mod_patches.md for details.)",
        }, results.aura_script_sample)
    end

    broadcastToAll("Malediction: mod patch missing — see chat log.", RED)
end
