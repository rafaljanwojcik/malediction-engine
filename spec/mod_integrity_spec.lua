require("mod_integrity")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("ModIntegrity._scan_for_unpatched_standee pattern", function()
    -- Both helpers live module-locally; exercise them via the public scan
    -- using a stubbed getAllObjects() that returns objects whose getData()
    -- yields the various script flavours.

    local saved_getAllObjects
    before_each(function()
        saved_getAllObjects = _G.getAllObjects
    end)
    after_each(function()
        _G.getAllObjects = saved_getAllObjects
    end)

    local function stub_objects(scripts)
        _G.getAllObjects = function()
            local out = {}
            for i, s in ipairs(scripts) do
                table.insert(out, {
                    getData = function()
                        return { LuaScript = s }
                    end,
                    getName = function()
                        return "stub-" .. i
                    end,
                    getDescription = function()
                        return ""
                    end,
                })
            end
            return out
        end
    end

    -- Real-world canonical (Variant 0) ModifyMaxHealth + the canonical
    -- ModifyHealth that lives alongside it. ModifyHealth contains the same
    -- `state.health.current = ...` line — the spec confirms we don't false-
    -- positive on this.
    local VARIANT_0 = [[
function ModifyHealth(params)
    state.health.current =math.max(0,  state.health.current + params.amount);
    SyncHealth()
end

function ModifyMaxHealth(params)
    state.health.max =math.max(0,  state.health.max + params.amount);
    SyncHealth()
end
]]

    -- Real-world buggy ModifyMaxHealth (Variant 1/2 — body shape per the
    -- mod JSON). The pair "current-bump line followed by maxHealthMod
    -- accumulator" is the unique signal. The original mod indents the
    -- buggy line with spaces-then-tab; we preserve that byte-for-byte
    -- via explicit `\t` escapes (a raw [[…]] string would also work, but
    -- the mixed-indent inside the long string trips luacheck on the
    -- surrounding source).
    local BUG_LINE = "        \tstate.health.current =math.max(0,  state.health.current + params.amount);"
    local VARIANT_BUGGY = table.concat({
        "function ModifyHealth(params)",
        "    state.health.current =math.max(0,  state.health.current + params.amount);",
        "    SyncHealth()",
        "end",
        "",
        "function ModifyMaxHealth(params)",
        "    if params.amount < 0 then",
        "        if maxHealthMod > (state.health.max*-1) then",
        "        --state.health.max =math.max(0,  state.health.max + params.amount);",
        BUG_LINE,
        "        maxHealthMod = maxHealthMod + params.amount;",
        "        SyncHealth()",
        "        end",
        "    else",
        BUG_LINE,
        "        maxHealthMod = maxHealthMod + params.amount;",
        "        SyncHealth()",
        "    end",
        "end",
        "",
    }, "\n")

    -- v1, the pre-S95 patch: maxHealthMod machinery retained, current-bump
    -- lines deleted. With the engine OFF that changes the author's behaviour,
    -- so S95 (R-6) counts it as needing a re-patch.
    local VARIANT_V1 = [[
function ModifyHealth(params)
    state.health.current =math.max(0,  state.health.current + params.amount);
    SyncHealth()
end

function ModifyMaxHealth(params)
    if params.amount < 0 then
        if maxHealthMod > (state.health.max*-1) then
        --state.health.max =math.max(0,  state.health.max + params.amount);
        maxHealthMod = maxHealthMod + params.amount;
        SyncHealth()
        end
    else
        maxHealthMod = maxHealthMod + params.amount;
        SyncHealth()
    end
end
]]

    -- v2, the S95 patch, exactly as scripts/fix_max_health_bump.py writes it
    -- (CRLF body, the author's spaces-then-tabs indent, the author's statement
    -- wrapped in the engineEnabled guard). ModifyHealth sits AFTER it here, so
    -- its bare bump is outside the ModifyMaxHealth body only if the body is cut
    -- at the next function.
    local GUARDED_LINE = '        \t\tif not Global.getVar("engineEnabled") then '
        .. "state.health.current =math.max(0,  state.health.current + params.amount); end"
    local VARIANT_V2 = table.concat({
        "function ModifyMaxHealth(params)",
        "    if params.amount < 0 then",
        "        if maxHealthMod > (state.health.max*-1) then",
        "        --state.health.max =math.max(0,  state.health.max + params.amount);",
        GUARDED_LINE,
        "        maxHealthMod = maxHealthMod + params.amount;\t",
        "        SyncHealth()",
        "        end",
        "    else",
        GUARDED_LINE,
        "        maxHealthMod = maxHealthMod + params.amount;\t",
        "        SyncHealth()",
        "    end",
        "end",
        "",
        "\tfunction ModifyHealth(params)",
        "\t\tstate.health.current =math.max(0,  state.health.current + params.amount);\t",
        "\t\tSyncHealth()",
        "\tend",
        "",
    }, "\r\n")

    -- Half applied: one branch guarded, the other still v1 (bump deleted).
    local VARIANT_HALF = VARIANT_V2:gsub(GUARDED_LINE:gsub("%p", "%%%0") .. "\r\n", "", 1)

    it("returns false on Variant 0 scripts (no quirky body present)", function()
        stub_objects({ VARIANT_0, VARIANT_0, VARIANT_0 })
        assert.is_false(ModIntegrity._scan_standees().max_health)
    end)

    it("returns true on the author's body (v0: an unguarded bump)", function()
        stub_objects({ VARIANT_0, VARIANT_BUGGY, VARIANT_0 })
        assert.is_true(ModIntegrity._scan_standees().max_health)
    end)

    it("returns true on the pre-S95 patch (v1: accumulator with its bump deleted)", function()
        stub_objects({ VARIANT_V1, VARIANT_V2 })
        assert.is_true(ModIntegrity._scan_standees().max_health)
    end)

    it("returns false on the S95 patch (v2: every bump guarded by engineEnabled)", function()
        stub_objects({ VARIANT_V2, VARIANT_V2, VARIANT_0 })
        assert.is_false(ModIntegrity._scan_standees().max_health)
    end)

    it("returns true on a half-applied v2 (one branch guarded, one deleted)", function()
        assert.are_not.equal(VARIANT_V2, VARIANT_HALF)
        stub_objects({ VARIANT_HALF })
        assert.is_true(ModIntegrity._scan_standees().max_health)
    end)

    it("does not false-positive on ModifyHealth alone (regression: 2026-05-11)", function()
        -- ModifyHealth's body is `state.health.current = math.max(0, state.health.current + params.amount)`
        -- which is identical to the inner buggy line. The detector must require
        -- the maxHealthMod accumulator on the next line to discriminate.
        local only_modify_health = [[
function ModifyHealth(params)
    state.health.current =math.max(0,  state.health.current + params.amount);
    SyncHealth()
end
]]
        stub_objects({ only_modify_health })
        assert.is_false(ModIntegrity._scan_standees().max_health)
    end)

    it("recursively walks ContainedObjects (standees usually live in bags)", function()
        _G.getAllObjects = function()
            return {
                {
                    getData = function()
                        return {
                            LuaScript = "",
                            ContainedObjects = {
                                { LuaScript = VARIANT_0 },
                                { LuaScript = VARIANT_V2 },
                                { LuaScript = VARIANT_BUGGY },
                            },
                        }
                    end,
                    getName = function()
                        return "bag-1"
                    end,
                    getDescription = function()
                        return ""
                    end,
                },
            }
        end
        assert.is_true(ModIntegrity._scan_standees().max_health)
    end)
end)

describe("ModIntegrity HP-click patch detection", function()
    -- `scripts/disable_standee_hp_clicks.py` strips ` onClick='UI_ModifyHealth'`
    -- from the HP-bar <Text> element of every RSS_Model script, so clicking the
    -- bar can't mutate the standee's internal health behind the engine's back.
    -- A Workshop update restores the attribute (2026-08-02: 936 occurrences
    -- across 468 standees), so this needs the same on-load detection as the
    -- ModifyMaxHealth patch.

    local saved_getAllObjects
    before_each(function()
        saved_getAllObjects = _G.getAllObjects
    end)
    after_each(function()
        _G.getAllObjects = saved_getAllObjects
    end)

    local function stub_objects(scripts)
        _G.getAllObjects = function()
            local out = {}
            for i, s in ipairs(scripts) do
                table.insert(out, {
                    getData = function()
                        return { LuaScript = s }
                    end,
                    getName = function()
                        return "stub-" .. i
                    end,
                    getDescription = function()
                        return ""
                    end,
                })
            end
            return out
        end
    end

    -- Real-world unpatched HUD builder: the attribute sits between the height
    -- and text attributes of the `_HealthBar_Text` element, inside a Lua long
    -- string. Both the compact and full HUD carry one copy.
    local UNPATCHED = table.concat({
        "RSS_Class = 'Model';",
        "[[<Text id=']] .. color .. [[_HealthBar_Text' fontSize='18' height=\"20\""
            .. " onClick='UI_ModifyHealth' text=']] .. state.health.current.. [[/]]",
        "function UI_ModifyHealth(p,alt) if alt ~= '-3' then ModifyHealth({amount=0}) end end",
    }, "\n")

    -- v1, the pre-S95 patch: the attribute is gone but the handler FUNCTION
    -- remains. With the engine OFF the bar must be clickable, so S95 (R-6)
    -- counts it as needing a re-patch.
    local V1 = table.concat({
        "RSS_Class = 'Model';",
        "[[<Text id=']] .. color .. [[_HealthBar_Text' fontSize='18' height=\"20\""
            .. " text=']] .. state.health.current.. [[/]]",
        "function UI_ModifyHealth(p,alt) if alt ~= '-3' then ModifyHealth({amount=0}) end end",
    }, "\n")

    -- v2, the S95 patch: both elements point at the guarded wrapper, which is
    -- defined right after the author's handler.
    local V2 = table.concat({
        "RSS_Class = 'Model';",
        "[[<Text id=']] .. color .. [[_HealthBar_Text' fontSize='18' height=\"20\""
            .. " onClick='UI_ModifyHealthGuarded' text=']] .. state.health.current.. [[/]]",
        "[[<Text id=']] .. color .. [[_HealthBar_Text' fontSize='25' height=\"30\""
            .. " onClick='UI_ModifyHealthGuarded' text=']] .. state.health.current.. [[/]]",
        "\tfunction UI_ModifyHealth(p,alt) if alt ~= '-3' then ModifyHealth({amount=0}) end end",
        '\tfunction UI_ModifyHealthGuarded(p,alt) if Global.getVar("engineEnabled") then return end '
            .. "UI_ModifyHealth(p,alt) end",
    }, "\r\n")

    it("returns true when a standee still carries the author's onClick (v0)", function()
        stub_objects({ V2, UNPATCHED, V2 })
        assert.is_true(ModIntegrity._scan_standees().hp_click)
    end)

    it("returns true on the pre-S95 patch (v1: no onClick on the bar)", function()
        stub_objects({ V2, V1, V2 })
        assert.is_true(ModIntegrity._scan_standees().hp_click)
    end)

    it("returns false on the S95 patch (v2: the guarded wrapper)", function()
        stub_objects({ V2, V2, V2 })
        assert.is_false(ModIntegrity._scan_standees().hp_click)
    end)

    it("returns true when the guarded attribute has no wrapper function to call", function()
        local no_fn = V2:gsub("\r\n\tfunction UI_ModifyHealthGuarded[^\r]*", "")
        assert.are_not.equal(V2, no_fn)
        stub_objects({ no_fn })
        assert.is_true(ModIntegrity._scan_standees().hp_click)
    end)

    it("does not false-positive on the surviving UI_ModifyHealth handler", function()
        -- No HP bar element at all, only the handler: nothing to patch here.
        stub_objects({ "function UI_ModifyHealth(p,alt) ModifyHealth({amount=0}) end" })
        assert.is_false(ModIntegrity._scan_standees().hp_click)
    end)

    it("recursively walks ContainedObjects (standees live in bags)", function()
        _G.getAllObjects = function()
            return {
                {
                    getData = function()
                        return {
                            LuaScript = "",
                            ContainedObjects = {
                                { LuaScript = V2 },
                                { LuaScript = UNPATCHED },
                            },
                        }
                    end,
                    getName = function()
                        return "bag-1"
                    end,
                    getDescription = function()
                        return ""
                    end,
                },
            }
        end
        assert.is_true(ModIntegrity._scan_standees().hp_click)
    end)

    it("reports both patch regressions from a single scan", function()
        local both = table.concat({
            "RSS_Class = 'Model';",
            "[[_HealthBar_Text' height=\"20\" onClick='UI_ModifyHealth' text=']]",
            "function ModifyMaxHealth(params)",
            "        \tstate.health.current =math.max(0,  state.health.current + params.amount);",
            "        maxHealthMod = maxHealthMod + params.amount;",
            "end",
        }, "\n")
        stub_objects({ both })
        local results = ModIntegrity._scan_standees()
        assert.is_true(results.max_health)
        assert.is_true(results.hp_click)
    end)

    it("keeps scanning for the second issue after the first is found", function()
        -- Short-circuiting on the first hit would miss a regression that only
        -- appears on a later object.
        local only_max_health = table.concat({
            "function ModifyMaxHealth(params)",
            "        \tstate.health.current =math.max(0,  state.health.current + params.amount);",
            "        maxHealthMod = maxHealthMod + params.amount;",
            "end",
        }, "\n")
        stub_objects({ only_max_health, UNPATCHED })
        local results = ModIntegrity._scan_standees()
        assert.is_true(results.max_health)
        assert.is_true(results.hp_click)
    end)
end)

describe("ModIntegrity pack-CardID renumber detection", function()
    -- scripts/fix_pack_card_ids.py moves the v14.2.2 Reinforcement Pack cards
    -- to sheets 900-927 / CardIDs 90000-92700 because the author's ids collide
    -- with 13 existing physical cards. A Workshop update reverts that, and the
    -- engine then silently plays the wrong card — so the regression needs the
    -- same on-load banner as the other two patches. Detection is by FaceURL
    -- (only the 28 pack faces count) on a CustomDeck key below 900: existing
    -- physical cards legitimately use keys 150-180, so the key alone is not a
    -- signal.

    local saved_getAllObjects
    before_each(function()
        saved_getAllObjects = _G.getAllObjects
    end)
    after_each(function()
        _G.getAllObjects = saved_getAllObjects
    end)

    local PACK_URL =
        "https://steamusercontent-a.akamaihd.net/ugc/10762624642284426851/471090EB6B769E5D1C9AF9BA67B810E4A84E30EA/"

    local function stub_bag(cards)
        _G.getAllObjects = function()
            return {
                {
                    getData = function()
                        return { LuaScript = "", ContainedObjects = cards }
                    end,
                    getName = function()
                        return "pack-bag"
                    end,
                    getDescription = function()
                        return ""
                    end,
                },
            }
        end
    end

    it("returns true for a pack face still on an un-renumbered key", function()
        stub_bag({
            { CustomDeck = { ["150"] = { FaceURL = PACK_URL } }, CardID = 15000 },
        })
        assert.is_true(ModIntegrity._scan_standees().pack_ids)
    end)

    it("returns false once the pack card is renumbered", function()
        stub_bag({
            { CustomDeck = { ["900"] = { FaceURL = PACK_URL } }, CardID = 90000 },
        })
        assert.is_false(ModIntegrity._scan_standees().pack_ids)
    end)

    -- The 11 November 2026 update: five relics came back on new sheets (keys
    -- 150-154; 15000 is also Thundersteps) and the Mad Jonru deck sits on key
    -- 180, which is Londriel's. The patch moves the relics back to the keys
    -- CARD_ID_MAP knows (135, 137, 138, 141, 145) and Mad Jonru to 928.
    local RELIC_URL =
        "https://steamusercontent-a.akamaihd.net/ugc/11362177550351597993/1C9ED6920DE8621743D3E0D4FEF54A5C3E925157/"
    local JONRU_URL =
        "https://steamusercontent-a.akamaihd.net/ugc/18213187699459706227/8CF03623F83440FB07E37AC0229FAF1154CA6E9A/"

    it("returns true for a November relic still on the author's key", function()
        stub_bag({ { CustomDeck = { ["150"] = { FaceURL = RELIC_URL } }, CardID = 15000 } })
        assert.is_true(ModIntegrity._scan_standees().pack_ids)
    end)

    it("returns false once that relic is back on its old key", function()
        stub_bag({ { CustomDeck = { ["135"] = { FaceURL = RELIC_URL } }, CardID = 13500 } })
        assert.is_false(ModIntegrity._scan_standees().pack_ids)
    end)

    it("returns true for a relic moved to a key that is not its own", function()
        stub_bag({ { CustomDeck = { ["900"] = { FaceURL = RELIC_URL } }, CardID = 90000 } })
        assert.is_true(ModIntegrity._scan_standees().pack_ids)
    end)

    it("returns true for the Mad Jonru sheet on Londriel's key, false once moved", function()
        stub_bag({ { CustomDeck = { ["180"] = { FaceURL = JONRU_URL } }, CardID = 18004 } })
        assert.is_true(ModIntegrity._scan_standees().pack_ids)
        stub_bag({ { CustomDeck = { ["928"] = { FaceURL = JONRU_URL } }, CardID = 92804 } })
        assert.is_false(ModIntegrity._scan_standees().pack_ids)
    end)

    it("does not false-positive on non-pack sheets using low keys", function()
        -- Seeker-sheet decks legitimately use keys in the 150-180 range.
        stub_bag({
            {
                CustomDeck = {
                    ["170"] = { FaceURL = "https://steamusercontent-a.akamaihd.net/ugc/999/SEEKERSHEET/" },
                },
                CardID = 17024,
            },
        })
        assert.is_false(ModIntegrity._scan_standees().pack_ids)
    end)
end)

describe("ModIntegrity aura script-write detection (TTS 2.0 script guard)", function()
    -- scripts/fix_aura_script_write.py removes the `b.setLuaScript([[...]])` every
    -- standee / husk script runs in showAura(). TTS 2.0 stops the Global script for
    -- it when setup clones the husks, so a reverted patch needs the on-load banner.

    local saved_getAllObjects
    before_each(function()
        saved_getAllObjects = _G.getAllObjects
    end)
    after_each(function()
        _G.getAllObjects = saved_getAllObjects
    end)

    local function stub_nodes(nodes)
        _G.getAllObjects = function()
            return {
                {
                    getData = function()
                        return { LuaScript = "", ContainedObjects = nodes }
                    end,
                    getName = function()
                        return "tray"
                    end,
                    getDescription = function()
                        return ""
                    end,
                },
            }
        end
    end

    local AUTHOR = table.concat({
        "function showAura()",
        "    spawnObject({callback_function=function(b)",
        "        b.setVar('parent',self)",
        "        b.setLuaScript([[ function onUpdate() end ]])",
        "    end})",
        "end",
    }, "\n")
    local PATCHED = table.concat({
        "function AuraFollowTick() end",
        "function showAura()",
        "    spawnObject({callback_function=function(b)",
        "        b.setDescription('RSS_Aura')",
        "    end})",
        "end",
    }, "\n")

    it("flags the author's script (setLuaScript inside a showAura script)", function()
        stub_nodes({ { LuaScript = PATCHED }, { LuaScript = AUTHOR } })
        local results = ModIntegrity._scan_standees()
        assert.is_true(results.aura_script)
        assert.are.equal("tray", results.aura_script_sample)
    end)

    it("is quiet on the patched script", function()
        stub_nodes({ { LuaScript = PATCHED }, { LuaScript = PATCHED } })
        assert.is_false(ModIntegrity._scan_standees().aura_script)
    end)

    it("is quiet on a script that writes a script but has no aura (not a standee)", function()
        stub_nodes({ { LuaScript = "function f(b) b.setLuaScript('x') end" } })
        assert.is_false(ModIntegrity._scan_standees().aura_script)
    end)

    it("still reports it when another patch is missing on an earlier object", function()
        local hp = "[[_HealthBar_Text' height=\"20\" onClick='UI_ModifyHealth' text=']]"
        stub_nodes({ { LuaScript = hp }, { LuaScript = AUTHOR } })
        local results = ModIntegrity._scan_standees()
        assert.is_true(results.hp_click)
        assert.is_true(results.aura_script)
    end)

    it("check_all names the patcher to run", function()
        stub_nodes({ { LuaScript = AUTHOR } })
        local lines = {}
        local saved_print, saved_broadcast = _G.printToAll, _G.broadcastToAll
        _G.printToAll = function(text)
            lines[#lines + 1] = text
        end
        _G.broadcastToAll = function() end
        ModIntegrity.check_all()
        _G.printToAll, _G.broadcastToAll = saved_print, saved_broadcast
        assert.is_truthy(table.concat(lines, "\n"):find("python scripts/fix_aura_script_write.py", 1, true))
    end)
end)
