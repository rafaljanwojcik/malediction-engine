-- S193 (online test 2026-12-05, item 6.13): the game log.
--
-- The engine kept no record of past events and TTS chat cannot be read back,
-- so how much damage Retribution sent back in round 2 could not be found out.
-- GameLog (lua/game_log.lua) keeps one line per resolved event in
-- State.game_log, bounded, saved beside State, reset by a new game, readable by
-- GameLog.text(n) and in a "Game log" Notebook tab -- and never names a card
-- that is still hidden.

require("config")
require("cards")
require("state")
require("events")
require("game_log")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("effects.legacies")
require("terrain")
require("bridge")
require("phases")
require("ui")
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

describe("S193 6.13 -- the game log", function()
    local saved_tell

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Bridge.register_event_handlers()
        GameLog.register()
        GameLog._memo = nil
        GameLog._nb_index = nil
        GameLog._nb_unflushed = 0
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        _G.printToAll = function() end
        saved_tell = Bridge.tell
        Bridge.tell = function()
            return true
        end
    end)

    after_each(function()
        State._on_pending_decision = nil
        Combat._die_override = nil
        Combat._die_override_persist = nil
        Bridge.tell = saved_tell
        _tts_mock.restore()
    end)

    local function log_text()
        return GameLog.text()
    end

    ---The position of `fragment` in the log text (plain find), asserted present.
    local function at(fragment, from)
        local i = log_text():find(fragment, from or 1, true)
        assert.is_number(i, "missing from the log: " .. fragment .. "\n--- log ---\n" .. log_text())
        return i
    end

    describe("the owner's case: Smite crit, Retribution, Andravon's Protection", function()
        ---The board of spec/s193_retribution_andravon_spec.lua: Sigrith (Red, 18)
        ---Smites Muq'Tovor (Blue, 18) on a natural 20.
        local function board()
            State.hot_seat = false
            Combat._die_override = 20
            Combat._die_override_persist = true
            State._on_pending_decision = function(d)
                UI_Decision.show(d)
            end
            local sig = State.add_test_unit({
                unit_id = "sig",
                owner = "player1",
                max_health = 18,
                card_name = "Sigrith Andravos",
                stats = { acc = 5, pow = "5/3", rng = 0, spd = 5, def = 15, hp = 18 },
                skills = {
                    { name = "Aura of Fortitude", level = 1 },
                    { name = "Heal", level = 3 },
                    { name = "Smite", level = 1 },
                },
            })
            EffectRegistry.register_unit_skills(sig)
            local muq = State.add_test_unit({
                unit_id = "muq",
                owner = "player2",
                max_health = 18,
                position = { 0.5, 1, 0 },
                card_name = "Muq'Tovor, Bodybreaker",
                stats = { acc = 4, pow = "5/3", rng = 0, spd = 6, def = 12, hp = 18 },
                skills = { { name = "Regeneration", level = 3 }, { name = "Rend", level = 5 } },
            })
            EffectRegistry.register_unit_skills(muq)
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation(sig)
            Legacies.register("player1", "Andravon's Protection")
            Legacies.register("player1", "Divine Retribution")
            State.players.player1.hand = { "Healing Light", "Great Shield" }
            State.players.player1.echo = 10
            State.players.player2.hand = { "Retribution" }
            State.players.player2.echo = 10
            APSkills.use_skill(sig, "Smite", { muq }, function() end)
            assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
            onSwiftReactionBtn1Click({ color = "Blue" })
            assert.are.equal("andravons_protection", State.pending_decision and State.pending_decision.type)
            onSwiftReactionBtn1Click({ color = "Red" })
            assert.are.equal(8, State.units.sig.health, "the engine itself: 18 - (13 - 3)")
        end

        it("records the attack, the 13, the reflection, the prevented 3 and 18 -> 8, in order", function()
            board()
            local a = at("Sigrith Andravos attacks Muq'Tovor, Bodybreaker (melee): d20 20 + ACC")
            local b = at("critical hit (rolled damage 8)", a)
            local c = at("Muq'Tovor, Bodybreaker takes 13 damage: 18 -> 5 from Sigrith Andravos", b)
            local d = at("Blue casts Retribution (reaction)", c)
            local e = at("Retribution: 13 damage back to Sigrith Andravos", d)
            local f = at("Andravon's Protection prevented 3 of 13 damage to Sigrith Andravos", e)
            at("Sigrith Andravos takes 10 damage (3 prevented of 13): 18 -> 8", f)
        end)

        it("names no card still in a hand (Great Shield stays in Red's hand)", function()
            board()
            assert.is_nil(log_text():find("Great Shield", 1, true), log_text())
            -- the discarded card's name is not logged either: the prevention line says what it did
            assert.is_nil(log_text():find("Healing Light", 1, true), log_text())
        end)

        it("each entry carries its round and phase", function()
            State.round = 2
            board()
            for _, e in ipairs(State.game_log) do
                assert.are.equal(2, e.round)
                assert.are.equal("action", e.phase)
                assert.is_string(e.text)
            end
            at("--- Round 2 ---")
        end)
    end)

    describe("events -> lines", function()
        it("a phase change, an activation, a move in inches", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", card_name = "Knight" })
            Events.fire("on_phase_change", "deploy", "action")
            Events.fire("on_activation_start", { unit_id = "u1" })
            local s = Config.SCALE_FACTOR
            Events.fire("on_move_resolved", {
                unit_id = "u1",
                origin = { x = 0, y = 1, z = 0 },
                destination = { x = 3 * s, y = 1, z = 4 * s },
            })
            Events.fire("on_activation_end", { unit_id = "u1" })
            at("Phase: deploy -> action")
            at("Red activates Knight")
            at('Knight moves 5.0" from (0.0, 0.0) to (3.0, 4.0)')
            at("Knight ends its activation")
        end)

        it("a defeat, a claim, a husk (its relic unnamed), the game end", function()
            State.add_test_unit({ unit_id = "k", owner = "player2", card_name = "Killer" })
            State.add_test_unit({ unit_id = "c", owner = "player1", card_name = "Claimer" })
            Events.fire("on_unit_defeated", { unit_id = "v", card_name = "Victim", owner = "player1", killer_id = "k" })
            Events.fire("on_husk_spawned", { husk_id = "husk_5", relic_name = "Secret Relic" })
            Events.fire(
                "on_relic_claimed",
                { unit_id = "c", husk_id = "husk_5", relic_name = "Crown", owner = "player1" }
            )
            Events.fire("on_game_over", { winner = "player2", reason = "mastery" })
            at("Victim (Red) is defeated by Killer")
            at("A husk appears (husk_5)")
            at("Claimer claims husk_5 and takes Crown")
            at("Game over: Blue wins (mastery)")
            assert.is_nil(log_text():find("Secret Relic", 1, true), "a husk's relic is face down")
        end)

        it("a spell names its unit targets, never a card-name target", function()
            State.add_test_unit({ unit_id = "t", owner = "player2", card_name = "Target Unit" })
            Events.fire("on_spell_played", {
                player_key = "player1",
                card_name = "Mind Harvest",
                card_type = "spell",
                targets = { "t", "Hidden Hand Card" },
            })
            at("Red casts Mind Harvest on Target Unit")
            assert.is_nil(log_text():find("Hidden Hand Card", 1, true), log_text())
        end)

        it("a bid card only at the reveal", function()
            Events.fire("on_card_banished", { player_key = "player2", card_name = "Other Banish", source = "spell" })
            Events.fire("on_card_banished", { player_key = "player1", card_name = "Bid Card", source = "bid" })
            at("Red bid Bid Card (revealed)")
            assert.is_nil(log_text():find("Other Banish", 1, true))
        end)

        it("Echo and Mastery changes, a round header, a full prevention, a heal", function()
            State.add_test_unit({ unit_id = "u", owner = "player1", card_name = "Healer" })
            Events.fire("on_phase_change", "a", "b") -- the baseline
            State.players.player1.echo = 7
            State.players.player2.mastery = 4
            State.round = 3
            Events.fire("on_damage_prevented", { target_id = "u", original_amount = 5 })
            Events.fire("on_health_recovered", { unit_id = "u", amount = 2, health = 9 })
            at("Red: Echo 0 -> 7")
            at("Blue: Mastery 0 -> 4")
            at("--- Round 3 ---")
            at("Healer: all 5 damage prevented")
            at("Healer recovers 2 health: 7 -> 9")
        end)

        it("a preview attack is not logged; a real one is", function()
            State.add_test_unit({ unit_id = "a", owner = "player1", card_name = "Att" })
            State.add_test_unit({ unit_id = "d", owner = "player2", card_name = "Def", position = { 0.5, 1, 0 } })
            Combat.preview_attack("a", "d", "melee", 12)
            assert.are.equal(0, #State.game_log)
            Combat.resolve_attack("a", "d", "melee", 12)
            at("Att attacks Def (melee): d20 12 + ACC")
        end)
    end)

    describe("storage", function()
        it("is bounded: never more than GameLog.MAX entries, the newest kept", function()
            for i = 1, 700 do
                GameLog.add("line " .. i)
            end
            assert.is_true(#State.game_log <= GameLog.MAX, tostring(#State.game_log))
            assert.is_true(#State.game_log >= GameLog.KEEP)
            assert.are.equal("line 700", State.game_log[#State.game_log].text)
            assert.are.equal(5, #GameLog.lines(5))
            assert.is_truthy(GameLog.text(1):find("line 700$"))
        end)

        it("is reset by a new game (State.init)", function()
            GameLog.add("old game")
            State.init()
            assert.are.same({}, State.game_log)
            assert.are.equal("", GameLog.text())
        end)

        it("survives a save and a load (main.lua onSave / onLoad)", function()
            local captured = nil
            _G.JSON.encode = function(val)
                captured = val
                return "ENCODED"
            end
            _G.JSON.decode = function(str)
                if str == "ENCODED" then
                    return captured
                end
                return nil
            end
            State.round = 2
            GameLog.add("Retribution: 13 damage back to Sigrith Andravos")
            GameLog.add("a line with a\ttab")
            local before = GameLog.text()
            local saved = onSave()
            assert.is_string(captured.game_log, "the save carries the log beside State")
            State.init()
            assert.are.equal("", GameLog.text())
            onLoad(saved)
            assert.are.equal(before, GameLog.text())
            assert.are.equal(2, State.game_log[1].round)
        end)

        it("is not in State.serialize (the undo snapshot): a logged line keeps a move's Undo clean", function()
            assert.is_nil(State.serialize().game_log)
            State.add_test_unit({ unit_id = "m", owner = "player1", card_name = "Mover" })
            State.push_undo("m")
            GameLog.add('Mover moves 3"')
            assert.is_true(State.undo_is_clean())
        end)
    end)

    describe("the Notebook tab", function()
        it("is made once, for everyone (Grey), newest line first", function()
            local added, edited = {}, {}
            _G.Notes = {
                getNotebookTabs = function()
                    return {}
                end,
                addNotebookTab = function(p)
                    added[#added + 1] = p
                    return 3
                end,
                editNotebookTab = function(p)
                    edited[#edited + 1] = p
                end,
            }
            GameLog.add("line-A")
            GameLog.add("line-B")
            GameLog.flush_notebook()
            assert.are.equal(1, #added)
            assert.are.equal("Game log", added[1].title)
            assert.are.equal("Grey", added[1].color)
            local last = edited[#edited] or added[#added]
            assert.are.equal(3, last.index or 3)
            local i2 = last.body:find("line-B", 1, true)
            local i1 = last.body:find("line-A", 1, true)
            assert.is_true(i2 < i1, last.body)
        end)

        it("is written when TTS's Notes members are not Lua functions (live: CLR userdata)", function()
            -- callable tables stand in for the CLR members: type() is "table", not "function"
            local added = {}
            local function callable(f)
                return setmetatable({}, {
                    __call = function(_, ...)
                        return f(...)
                    end,
                })
            end
            _G.Notes = {
                getNotebookTabs = callable(function()
                    return {}
                end),
                addNotebookTab = callable(function(p)
                    added[#added + 1] = p
                    return 4
                end),
                editNotebookTab = callable(function() end),
            }
            GameLog.add("line-A")
            GameLog.flush_notebook()
            assert.are.equal(1, #added, "the tab is made")
            assert.are.equal("Game log", added[1].title)
        end)

        it("keeps updating when TTS's tab index differs from addNotebookTab's return (live: 0-based)", function()
            -- live TTS: tabs are listed 0-based, addNotebookTab returned the count, and an
            -- edit with a wrong index returns false without changing anything
            local tabs = { { title = "Rules", index = 0, body = "" } }
            _G.Notes = {
                getNotebookTabs = function()
                    return tabs
                end,
                addNotebookTab = function(p)
                    tabs[#tabs + 1] = { title = p.title, index = #tabs, body = p.body }
                    return #tabs
                end,
                editNotebookTab = function(p)
                    for _, t in ipairs(tabs) do
                        if t.index == p.index then
                            t.body = p.body
                            return true
                        end
                    end
                    return false
                end,
            }
            GameLog.add("first-line")
            GameLog.flush_notebook()
            GameLog.add("second-line")
            GameLog.flush_notebook()
            assert.is_truthy(tabs[2].body:find("second-line", 1, true), tabs[2].body)
        end)

        it("triggers the rewrite when Notes is not a Lua table (live: CLR userdata)", function()
            -- a function stands in for the userdata: anything but "table"
            _G.Notes = function() end
            local calls = 0
            local real = GameLog.flush_notebook
            GameLog.flush_notebook = function()
                calls = calls + 1
                GameLog._nb_unflushed = 0
            end
            for i = 1, GameLog.NOTEBOOK_EVERY do
                GameLog.add("line-" .. i)
            end
            GameLog.flush_notebook = real
            assert.is_true(calls >= 1, "the tab rewrite never ran")
        end)

        it("is rewritten every NOTEBOOK_EVERY lines, and at once at a phase change", function()
            local writes = 0
            _G.Notes = {
                getNotebookTabs = function()
                    return { { index = 0, title = "Game log", body = "", color = "Grey" } }
                end,
                addNotebookTab = function()
                    return 9
                end,
                editNotebookTab = function()
                    writes = writes + 1
                end,
            }
            for i = 1, GameLog.NOTEBOOK_EVERY - 1 do
                GameLog.add("quiet " .. i)
            end
            assert.are.equal(0, writes, "no rewrite before NOTEBOOK_EVERY lines")
            GameLog.add("the fifth")
            assert.are.equal(1, writes)
            Events.fire("on_phase_change", "action", "end")
            assert.are.equal(2, writes, "a phase change rewrites the tab at once")
        end)
    end)
end)
