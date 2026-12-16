-- S35: starting a new game must not inherit the previous one.
--
-- MEASURED LIVE IN TTS: `State.init()`'s only production caller is `onLoad`, and
-- the mod's own start chain (game-mode button -> seeker select -> confirm ->
-- "Start the Game") clears nothing. A unit and a husk seeded as leftovers from a
-- previous game were still present after the whole chain, and `State.round` was
-- still 6 -- the new game began on round 6. Not a bot-only concern: any human who
-- finishes a game and starts another without reloading the save gets the previous
-- game's board.
--
-- THE HAZARD the fix has to dodge: a bare `Events.reset()` destroys the seventeen
-- MODULE-LOAD subscriptions (endgame x1, phases x4, ui x4, bridge x3, placement
-- x2, spells x3 -- counted by loading lua/_build_order.txt and walking
-- Events._handlers, plus main's on_game_over from onLoad) and the engine stops
-- working.
-- So the reset restores a PRISTINE SNAPSHOT captured once at onLoad instead --
-- which re-arms the module-load set exactly AND drops the per-unit / per-cast
-- handlers that leak one set per defeated unit for the life of the session.
--
-- Both halves of that are asserted below. A test that only checks the leaked
-- handler is gone would pass for `Events.reset()`, which is the wrong fix.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.effects.registry")
require("lua.effects.stat_mods")
require("lua.phases")
require("lua.movement")
require("lua.geometry")
require("lua.engagement")
require("lua.combat")
require("lua.effects.templates")
require("lua.effects.resolution")
require("lua.actions")
require("lua.endgame")
require("lua.effects.spells")
require("lua.effects.spells_swift")
require("lua.effects.legacies")
require("lua.terrain")
require("lua.placement")
require("lua.bridge")
require("lua.bidding")
require("lua.hud_compat")
require("lua.ui")
require("lua.setup")
require("lua.setup_compat")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S35 new-game reset", function()
    local ui_writes

    -- The clone/stub surface `Setup.start_standard` needs, lifted from
    -- spec/setup_spec.lua so this file exercises the REAL entry point rather
    -- than a stand-in for it.
    local function stub_tts_objects()
        _G.getObjectFromGUID = function(guid)
            return {
                guid = guid,
                clone = function()
                    return {
                        getGUID = function()
                            return guid .. "_clone"
                        end,
                        getName = function()
                            return ""
                        end,
                        setRotation = function() end,
                        setLock = function() end,
                        lock = function() end,
                        getPosition = function()
                            return { 0, 0, 0 }
                        end,
                        shuffle = function() end,
                        takeObject = function()
                            return {}
                        end,
                        createButton = function() end,
                        clearButtons = function() end,
                        getButtons = function()
                            return {}
                        end,
                        removeButton = function() end,
                        getRotation = function()
                            return { x = 0, y = 0, z = 0 }
                        end,
                        setRotationSmooth = function() end,
                        setPositionSmooth = function() end,
                        getObjects = function()
                            return {}
                        end,
                        tag = "",
                        type = "",
                    }
                end,
                getPosition = function()
                    return { 0, 0, 0 }
                end,
                setPosition = function() end,
                lock = function() end,
                getRotation = function()
                    return { x = 0, y = 0, z = 0 }
                end,
                setRotationSmooth = function() end,
                createButton = function() end,
                clearButtons = function() end,
                getButtons = function()
                    return {}
                end,
                removeButton = function() end,
                getObjects = function()
                    return {}
                end,
            }
        end
        ui_writes = {}
        _G.UI.setAttribute = function(id, attr, value)
            table.insert(ui_writes, { id = id, attr = attr, value = value })
        end
        _G.UI.show = function(id)
            table.insert(ui_writes, { id = id, attr = "active", value = "true" })
        end
        _G.UI.hide = function(id)
            table.insert(ui_writes, { id = id, attr = "active", value = "false" })
        end
        _G.UI.setXml = function() end
        _G.UI.getXml = function()
            return ""
        end
    end

    ---Last value written for one panel/attribute pair, or nil.
    ---@param id string
    ---@param attr string
    ---@return string|nil
    local function last_ui_write(id, attr)
        local found = nil
        for _, w in ipairs(ui_writes) do
            if w.id == id and w.attr == attr then
                found = w.value
            end
        end
        return found
    end

    ---Rebuild the handler surface the engine has purely from MODULE LOAD, then
    ---capture it the way `onLoad` does. `Events.reset()` in a spec's setup wipes
    ---the real one, and only some of the seventeen have a re-registration entry
    ---point -- the rest are covered by the sentinel in the handler test.
    local function rebuild_module_load_handlers()
        Bridge.register_event_handlers()
        Placement._register_event_handlers()
        Spells._register_cleanup()
        Spells._register_quicken_tracking()
        EffectRegistry._register_knockback_generic()
    end

    ---@return string|nil name of some unit card in CARD_DB
    local function find_unit_card()
        for name, data in pairs(CARD_DB or {}) do
            if data.card_type == "unit" then
                return name
            end
        end
        return nil
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        stub_tts_objects()
    end)

    -- =========================================================
    -- The measured bug: leftovers survive the whole start chain
    -- =========================================================
    describe("Setup.start_standard clears the previous game", function()
        before_each(function()
            State.add_test_unit({ unit_id = "leftover_unit", owner = "player1" })
            State.add_test_husk({ husk_id = "leftover_husk" })
            State.round = 6
            State.current_phase = "action"
            State.setup_started = true
            State.game_result = { winner = "player1", reason = "relic_dominance" }
            State.current_activation = { unit_id = "leftover_unit", ap = 2 }
            State.players.player1.echo = 17
            State.players.player1.mastery = 33
            State.players.player1.discard = { "Some Spell" }
        end)

        it("does not carry a leftover unit into the new game", function()
            Setup.start_standard()
            assert.is_nil(
                State.units["leftover_unit"],
                "measured live: a unit seeded as a previous-game leftover was still in State.units "
                    .. "after the entire game-mode -> seeker -> Start the Game chain"
            )
        end)

        it("does not carry a leftover husk into the new game", function()
            Setup.start_standard()
            assert.is_nil(State.husks["leftover_husk"], "the previous game's husks are still contesting relics")
        end)

        it("restarts at round 1", function()
            Setup.start_standard()
            assert.are.equal(1, State.round, "measured live: the new game began on round 6")
        end)

        it("returns to the setup phase with setup_started cleared", function()
            Setup.start_standard()
            assert.are.equal("setup", State.current_phase)
            assert.is_false(State.setup_started)
        end)

        it("clears the previous game's result", function()
            Setup.start_standard()
            assert.is_nil(State.game_result, "a finished game's verdict would end the new one on its first check")
        end)

        it("clears a leftover activation", function()
            Setup.start_standard()
            assert.is_nil(State.current_activation)
        end)

        it("resets both seats' echo, mastery and piles", function()
            Setup.start_standard()
            assert.are.equal(0, State.players.player1.echo)
            assert.are.equal(0, State.players.player1.mastery)
            assert.are.equal(0, #State.players.player1.discard)
        end)
    end)

    -- =========================================================
    -- The hazard: snapshot/restore, not a bare Events.reset()
    -- =========================================================
    describe("event handler lifecycle", function()
        it("keeps module-load handlers alive across a reset", function()
            rebuild_module_load_handlers()
            local module_load_fired = false
            Events.on("s35_reset_probe", function()
                module_load_fired = true
            end, { source_id = "s35_module_load_sentinel" })
            Setup.capture_pristine_events()

            Setup.reset_for_new_game()

            Events.fire("s35_reset_probe", {})
            assert.is_true(
                module_load_fired,
                "a bare Events.reset() would have destroyed this -- and with it the seventeen engine "
                    .. "subscriptions the modules register at load time"
            )
        end)

        it("keeps the real module-load source ids registered across a reset", function()
            rebuild_module_load_handlers()
            Setup.capture_pristine_events()

            Setup.reset_for_new_game()

            for _, source_id in ipairs({
                "bridge_spell_card_to_discard",
                "bridge_reactive_swift_to_discard",
                "placement_halo_spawn",
                "placement_halo_remove",
                "spells_cleanup",
                "spells_quicken_discard",
                "spells_quicken_defeat",
            }) do
                assert.is_not_nil(
                    Events._handlers_by_source[source_id],
                    "module-load subscription " .. source_id .. " did not survive the reset"
                )
            end
        end)

        -- ORDERING, and it is not obvious. The pristine snapshot is taken in
        -- onLoad BEFORE `EffectRegistry.rehydrate_after_load()`, deliberately --
        -- rehydrate registers a handler per unit restored from the save, and
        -- enshrining those as "pristine" would have a reset restore handlers for
        -- units it had just deleted. The cost is that the ONE engine-wide
        -- handler rehydrate also installs, generic Knockback, is not in the
        -- snapshot either; `EffectRegistry.reset()` puts it back, which only
        -- works while that call sits AFTER the bus restore. Swap the two and
        -- Knockback goes silent for every game after the first.
        it("re-arms the engine-wide Knockback handler the snapshot cannot carry", function()
            rebuild_module_load_handlers()
            Events.off("skill:Knockback:generic")
            Setup.capture_pristine_events()
            assert.is_nil(
                Events._handlers_by_source["skill:Knockback:generic"],
                "the snapshot was supposed to be taken without it -- this test proves nothing otherwise"
            )

            Setup.reset_for_new_game()

            assert.is_not_nil(
                Events._handlers_by_source["skill:Knockback:generic"],
                "EffectRegistry.reset() must run AFTER the bus restore, or the restore wipes the "
                    .. "handler it just registered"
            )
        end)

        it("drops a handler registered during play", function()
            rebuild_module_load_handlers()
            Setup.capture_pristine_events()
            local play_fired = false
            Events.on("s35_reset_probe", function()
                play_fired = true
            end, { source_id = "unit:leftover_unit:Retaliate" })

            Setup.reset_for_new_game()

            Events.fire("s35_reset_probe", {})
            assert.is_false(
                play_fired,
                "every defeated unit leaks its handlers permanently today -- 600 cumulative defeats "
                    .. "measured a 600x Events.fire slowdown"
            )
            assert.is_nil(Events._handlers_by_source["unit:leftover_unit:Retaliate"])
        end)

        -- The capture point is an ORDERING invariant inside onLoad and there is
        -- no way to observe it from here without running onLoad itself, so it is
        -- pinned against the source the way MG-4's State-field scan is.
        --
        -- What goes wrong if it slips: `main.lua` subscribes `on_game_over`
        -- during onLoad, and anything registered AFTER the capture is treated as
        -- belonging to the game in progress and dropped by the reset. Move the
        -- capture up one block and the SECOND game silently has no game-over
        -- overlay -- the game ends and nothing appears on screen.
        it("captures the snapshot after main.lua's own onLoad subscription", function()
            local fh = io.open("lua/main.lua", "r")
            assert.is_not_nil(fh, "could not read lua/main.lua")
            local src = fh:read("*a")
            fh:close()

            local game_over_at = src:find('source_id = "main_game_over_ui"', 1, true)
            local capture_at = src:find("Setup.capture_pristine_events()", 1, true)
            assert.is_not_nil(game_over_at, "main.lua no longer registers main_game_over_ui")
            assert.is_not_nil(capture_at, "main.lua no longer captures the pristine handler set")
            assert.is_true(
                game_over_at < capture_at,
                "every onLoad-time Events.on must sit ABOVE Setup.capture_pristine_events(), or a "
                    .. "new game drops it -- this one is the game-over overlay"
            )
        end)

        it("leaves the bus alone when no pristine snapshot was ever captured", function()
            rebuild_module_load_handlers()
            local fired = false
            Events.on("s35_reset_probe", function()
                fired = true
            end, { source_id = "s35_no_snapshot_sentinel" })

            Setup._pristine_events = nil
            Setup.reset_for_new_game()

            Events.fire("s35_reset_probe", {})
            assert.is_true(
                fired,
                "with no snapshot to restore, the reset must not wipe the bus -- that would leave a "
                    .. "test VM (or a mid-onLoad reset) with no engine at all"
            )
        end)
    end)

    -- =========================================================
    -- Two consecutive games do not interfere
    -- =========================================================
    describe("two consecutive games", function()
        it("hands game 2 a clean slate", function()
            rebuild_module_load_handlers()
            Setup.capture_pristine_events()

            -- Game 1, played and finished.
            local uid = State.add_test_unit({ unit_id = "g1_unit", owner = "player1" })
            State.add_test_husk({ husk_id = "g1_husk" })
            State.round = 9
            State.game_result = { winner = "player2", reason = "mastery" }
            Engagement._engaged_pairs["g1_unit|g1_enemy"] = true
            EffectRegistry.register({ source_id = "g1_effect", unit_id = uid, skill_name = "Retaliate" })
            State.terrain_pieces = { { id = "t1", guid = "abc", skills = {} } }
            table.insert(Spells._activation_effects, "spell:g1:temp")
            Bridge._card_owners["deadbeef"] = "player1"
            Bridge._base_radius_cache["deadbeef"] = 0.9
            Bridge._deck_objects.player1 = { stub = true }
            Bridge._deck_guids.player1 = "deck1"
            Bridge._bid_card_objects.player1 = { stub = true }
            Bridge._bid_zone_highlighted.player1 = true
            Bridge._pending_spell_drop = { guid = "cafe", player_key = "player1" }
            Bridge.show_movement_range("g1_unit", 4)
            table.insert(Bridge._unit_buttons, { guid = "deadbeef", unit_id = "g1_unit", btn_type = "activate" })
            Combat._roll_waiters.player1 = function() end
            Actions._saved_activation = { unit_id = "g1_unit" }
            Phases._action_mode = "charge"
            Phases._move_continuation = function() end
            Legacies._last_wail_active = true
            ResolutionStack.push({ type = "spell", source_id = "g1_stranded_cast" })
            UI_Decision.show_bid_confirm("player1", "Some Spell", nil)

            -- Game 2 begins.
            Setup.start_standard()

            assert.are.equal(0, #State.terrain_pieces, "terrain")
            assert.is_nil(next(State.units), "units")
            assert.is_nil(next(State.husks), "husks")
            assert.is_nil(next(Engagement._engaged_pairs), "engagement pairs")
            assert.is_nil(next(EffectRegistry._by_unit), "per-unit effects")
            assert.are.equal(0, #Spells._activation_effects, "activation effects")
            assert.is_nil(next(Bridge._card_owners), "card owners")
            assert.is_nil(next(Bridge._base_radius_cache), "base radius cache")
            assert.is_nil(Bridge._deck_objects.player1, "cached deck object")
            assert.is_nil(Bridge._deck_guids.player1, "cached deck GUID")
            assert.is_nil(Bridge._bid_card_objects.player1, "physical bid card")
            assert.is_false(Bridge._bid_zone_highlighted.player1, "bid zone highlight")
            assert.is_nil(Bridge._pending_spell_drop, "armed spell-drop capture")
            assert.is_nil(Bridge._movement_range, "movement-range overlay")
            assert.are.equal(0, #Bridge._unit_buttons, "engine-created unit buttons")
            assert.is_nil(next(Combat._roll_waiters), "die-roll waiters")
            assert.is_nil(Actions._saved_activation, "saved sub-activation")
            assert.is_nil(Phases._action_mode, "action mode")
            assert.is_nil(Phases._move_continuation, "stashed move continuation")
            assert.is_false(Legacies._last_wail_active, "last wail latch")
            assert.are.equal(0, ResolutionStack.depth(), "stranded resolution frame")
            assert.is_false(UI_Decision.is_bid_confirm_active(), "confirm dialog latched open")
        end)

        -- The four `_*_confirm` upvalues are read as ROUTING GATES by main.lua's
        -- drop handlers, so one left latched by a game that ended mid-dialog
        -- sends the next game's first card drop into a dialog about a card that
        -- is not on the table. Covered per-latch because they are four separate
        -- assignments and a partial clear is the likely mistake.
        it("drops every confirm dialog latched open by the previous game", function()
            UI_Decision.show_bid_confirm("player1", "A Spell", nil)
            UI_Decision.show_deploy_confirm("player1", "A Unit", nil, { 0, 1, 0 })
            UI_Decision.show_place_confirm("player1", 1, "A Unit", nil)
            UI_Decision.show_equip_confirm("player1", "An Item", "g1_unit", nil)

            Setup.reset_for_new_game()

            assert.is_false(UI_Decision.is_bid_confirm_active(), "bid confirm")
            assert.is_false(UI_Decision.is_deploy_confirm_active(), "deploy confirm")
            assert.is_false(UI_Decision.is_place_confirm_active(), "place confirm")
            assert.is_false(UI_Decision.is_equip_confirm_active(), "equip confirm")
        end)

        -- `Setup.start_standard` CLONES a fresh pair of d20s, so every cached
        -- die GUID names a die belonging to the game that just ended. The cache
        -- self-heals only when the old object is gone; while both are on the
        -- table the stale entry wins and the new game's rolls are read off the
        -- previous game's die.
        it("re-resolves each seat's d20 instead of trusting the previous game's", function()
            local function die(guid, tint)
                return {
                    name = "Die_20",
                    getGUID = function()
                        return guid
                    end,
                    getColorTint = function()
                        return tint
                    end,
                    getPosition = function()
                        return { x = 0 }
                    end,
                }
            end
            local red = { r = 1, g = 0, b = 0 }
            local old_die, new_die = die("old_red_d20", red), die("new_red_d20", red)
            local on_table = { old_die }
            _G.getAllObjects = function()
                return on_table
            end
            _G.getObjectFromGUID = function(guid)
                -- Both dice remain resolvable: the old one is still lying on the
                -- table where the finished game left it.
                if guid == "old_red_d20" then
                    return old_die
                end
                if guid == "new_red_d20" then
                    return new_die
                end
                return nil
            end
            assert.are.equal("old_red_d20", Bridge.get_player_die("player1").getGUID())

            Setup.reset_for_new_game()

            on_table = { new_die }
            assert.are.equal(
                "new_red_d20",
                Bridge.get_player_die("player1").getGUID(),
                "the cached GUID still resolves, so nothing invalidates it on its own"
            )
        end)

        -- ⚠️ THE ONE COLLABORATOR TEST IN THIS FILE, and it is here because
        -- spells_swift.lua's `_open_reaction` is a file-local with two GETTERS
        -- and no setter -- nothing outside that file can put a window into the
        -- state this is meant to clear, short of driving a reaction to the point
        -- where an unwind strands it. What the real clear does is already
        -- covered through `SpellsSwift.reset()`; what is unproven without this
        -- is that the game reset calls it at all, which is exactly the line a
        -- future edit would drop.
        it("clears a stranded reaction window", function()
            local called = false
            local saved = SpellsSwift.clear_open_reaction
            SpellsSwift.clear_open_reaction = function()
                called = true
                saved()
            end
            Setup.reset_for_new_game()
            SpellsSwift.clear_open_reaction = saved
            assert.is_true(
                called,
                "a window left open by an interrupted resolution keeps the proactive cast gate "
                    .. "unlocked for that window for the rest of the session"
            )
        end)

        -- Terrain skill handlers are per-PIECE Events subscriptions registered
        -- at drop time. On the snapshot path the bus restore removes them
        -- anyway, so `Terrain.reset()` inside the reset would be inert and
        -- untestable -- EXCEPT on the documented no-snapshot path, where the bus
        -- is deliberately left alone. That is the case this drives, and it is
        -- the only thing that makes the call more than decoration.
        it("unregisters terrain skill handlers even with no snapshot to restore", function()
            Setup._pristine_events = nil
            Terrain.register_terrain({
                guid = "terrain_g1",
                skills = { "Boosting" },
                position = { 0, 1, 0 },
                radius = 3,
            })
            assert.is_not_nil(
                Events._handlers_by_source["terrain:terrain_g1:boosting"],
                "the Boosting listener was never registered -- this test proves nothing"
            )

            Setup.reset_for_new_game()

            assert.is_nil(
                Events._handlers_by_source["terrain:terrain_g1:boosting"],
                "a +2 SPD listener for a terrain piece the new game has never heard of"
            )
        end)

        it("re-opens placement at the first terrain stage with drops shut", function()
            State.placement = { stage = "done", turn = 2, completed = true, _drops_open = true }
            Setup.start_standard()
            assert.are.equal(Placement.STAGES[1], State.placement.stage)
            assert.is_false(State.placement.completed)
            assert.is_false(Placement.drops_open())
        end)

        -- Driven through reset_for_new_game DIRECTLY, not through
        -- start_standard, and that is the point: `completed` is `false` only if
        -- Placement.reset() runs AFTER State.init(). Run it before and init()
        -- overwrites State.placement with its own thinner table, where
        -- `completed` is absent -- and `completed` is the reload guard in
        -- Placement.activate, so a second real game could never place terrain.
        --
        -- Measured while mutating: with start_standard still carrying its own
        -- second Placement.reset() call, swapping the order inside the reset was
        -- INVISIBLE to every test that went through start_standard. The
        -- duplicate is gone and this drives the entry point confirmPlayAgain
        -- uses.
        it("rebuilds the full placement table when called directly", function()
            State.placement = { stage = "done", turn = 2, completed = true, _drops_open = true }
            Setup.reset_for_new_game()
            assert.is_false(State.placement.completed, "Placement.reset() ran before State.init() wiped it")
            assert.is_false(State.placement._drops_open, "the drop channel must start shut")
            assert.are.equal(Placement.STAGES[1], State.placement.stage)
        end)
    end)

    -- =========================================================
    -- Counters restart rather than continue
    -- =========================================================
    describe("counters", function()
        it("restarts husk ids at husk_1", function()
            State._husk_counter = 7
            Setup.start_standard()
            assert.are.equal(
                "husk_1",
                Endgame._next_husk_id(),
                "the second game's first husk would otherwise be husk_8"
            )
        end)

        it("restarts deployed unit ids at _1", function()
            local card_name = find_unit_card()
            assert.is_not_nil(card_name, "CARD_DB has no unit card to deploy")
            local slug = card_name:gsub("%s+", "_"):lower()

            State.players.player1.hand = { card_name }
            State.players.player1.echo = 99
            local first = Bridge.deploy_unit("player1", card_name, { 0, 1, 0 })
            assert.is_true(first.valid, "game 1 deploy failed: " .. tostring(first.reason))
            assert.are.equal("deployed_" .. slug .. "_1", first.unit_id)

            Setup.start_standard()

            State.players.player1.hand = { card_name }
            State.players.player1.echo = 99
            local second = Bridge.deploy_unit("player1", card_name, { 0, 1, 0 })
            assert.is_true(second.valid, "game 2 deploy failed: " .. tostring(second.reason))
            assert.are.equal(
                "deployed_" .. slug .. "_1",
                second.unit_id,
                "the deploy counter is a module-local nothing re-initialises, so game 2's first "
                    .. "deploy was numbered _2"
            )
        end)
    end)

    -- =========================================================
    -- PLAY AGAIN
    -- =========================================================
    describe("the PLAY AGAIN button", function()
        it("asks for confirmation rather than restarting immediately", function()
            State.round = 9
            playAgain()
            assert.are.equal(
                "true",
                last_ui_write("playAgainConfirm", "active"),
                "the mod's XmlUI has a playAgainConfirm panel and a cancelPlayAgain that hides it; "
                    .. "nothing opened it"
            )
            assert.are.equal(9, State.round, "playAgain itself must not reset -- the Yes button does")
        end)

        it("resets the engine and returns the seat to the main menu on confirm", function()
            rebuild_module_load_handlers()
            Setup.capture_pristine_events()
            State.add_test_unit({ unit_id = "finished_game_unit" })
            State.round = 9
            State.current_phase = "end"
            State.setup_started = true
            State.game_result = { winner = "player1", reason = "mastery" }

            confirmPlayAgain()

            assert.is_nil(State.units["finished_game_unit"], "the finished game's units")
            assert.are.equal(1, State.round)
            assert.are.equal("setup", State.current_phase)
            assert.is_nil(State.game_result)
            assert.are.equal("false", last_ui_write("playAgainConfirm", "active"), "confirm dialog left open")
            assert.are.equal("false", last_ui_write("engineHud", "active"), "engine HUD left up over the menu")
            assert.are.equal("true", last_ui_write("mainMenu", "active"), "never returned to the main menu")
        end)

        -- S47 F1, found live: the engine XML is appended AFTER the mod's, so the
        -- 500x300 opaque gameOverOverlay at MiddleCenter is drawn over the mod's
        -- 540x160 playAgainConfirm at the same centre. A player who presses PLAY
        -- AGAIN on the game-over screen sees nothing happen.
        it("hides the game-over overlay before opening the confirm, and Cancel brings it back", function()
            State.game_result = { winner = "player1", reason = "mastery" }
            State.current_phase = "game_over"

            playAgain()

            local overlay_off, confirm_on = nil, nil
            for i, w in ipairs(ui_writes) do
                if w.id == "gameOverOverlay" and w.attr == "active" and w.value == "false" and not overlay_off then
                    overlay_off = i
                end
                if w.id == "playAgainConfirm" and w.attr == "active" and w.value == "true" and not confirm_on then
                    confirm_on = i
                end
            end
            assert.is_truthy(confirm_on, "the confirm dialog was not opened")
            assert.is_truthy(overlay_off, "the game-over overlay was left over the confirm dialog")
            assert.is_true(overlay_off < confirm_on, "the overlay must go down BEFORE the confirm comes up")

            cancelPlayAgain()

            assert.are.equal("false", last_ui_write("playAgainConfirm", "active"), "confirm dialog left open")
            assert.are.equal("true", last_ui_write("gameOverOverlay", "active"), "Cancel did not restore the overlay")
        end)

        it("Cancel does not raise the game-over overlay when no game has ended", function()
            State.game_result = nil
            State.current_phase = "action"

            playAgain()
            cancelPlayAgain()

            for _, w in ipairs(ui_writes) do
                assert.is_false(
                    w.id == "gameOverOverlay" and w.attr == "active" and w.value == "true",
                    "the overlay was raised mid-game by a cancelled PLAY AGAIN"
                )
            end
        end)
    end)

    -- S47 F2, found live in both games: declare_winner sets current_phase =
    -- "game_over" but nothing refreshes the HUD strip, so it keeps reading the
    -- last phase ("Phase: ACTION", "P1 Turn") under the overlay.
    describe("the HUD strip at game over", function()
        it("reads GAME OVER once the winner is declared", function()
            State.round = 3
            State.current_phase = "game_over"

            UI_Decision.show_game_over("player1", "mastery")

            assert.are.equal("Phase: GAME OVER", last_ui_write("enginePhase", "text"))
            assert.are.equal("true", last_ui_write("gameOverOverlay", "active"))
        end)
    end)

    -- =========================================================
    -- S35 review round: what the first cut of the reset missed
    -- =========================================================
    describe("review round", function()
        -- F1. Bridge._reinforcement_anchors was the ONE member of the six-layer
        -- Bridge._render_overlays family the reset did not clear -- and the
        -- reset's own hide_movement_range / show_deployment_zones(false) calls
        -- REPAINT the shared vector channel, so the reset itself put game 1's
        -- green anchor rings back onto game 2's empty board. It self-heals only
        -- at game 2's first Phases._prompt_deploy_place, so the rings sit there
        -- through terrain placement, husk placement, both mulligans and the
        -- setup bid -- the stretch where the vector overlay IS the instruction.
        it("takes the previous game's reinforcement rings down with the other overlays", function()
            State.round = 2
            State.add_test_unit({ unit_id = "anchor_unit", owner = "player1" })
            Bridge.show_reinforcement_anchors("player1")
            assert.are.equal(1, #Bridge._reinforcement_anchors.list, "precondition: no ring was painted")

            local last_paint = nil
            _G.Global.setVectorLines = function(lines)
                last_paint = lines
            end

            Setup.reset_for_new_game()

            assert.are.equal(0, #Bridge._reinforcement_anchors.list, "the anchor list survived the reset")
            assert.is_not_nil(last_paint, "the reset must repaint the shared vector channel at least once")
            assert.are.equal(
                0,
                #last_paint,
                "the reset repainted game 1's reinforcement rings onto game 2's board -- measured: one ring "
                    .. "for the unit the reset had just deleted"
            )
        end)

        -- F3. The three action-HUD panels survived with the previous game's
        -- unit's contents and stayed active="true" on screen. UI_Decision.hide()
        -- covers enginePrompt, both card-pick popups, swift-reaction, knockback,
        -- the seat badge and the relic-claim sub-step -- not these three. Clicks
        -- are inert (every handler gates on a live action_choose_action), so the
        -- harm is visual; it self-heals at the next _show_hud_prompt, i.e. not
        -- before game 2's setup_ready prompt.
        it("takes the previous game's action-HUD panels down", function()
            UI_Decision._show_skill_panel({ { skill_name = "Whirlwind", ap_cost = 1, level = 1 } })
            UI_Decision._show_active_relic_panel({ { button_id = "engineRelicBtn1", label = "Fang" } })
            UI_Decision._show_legacy_panel({ { button_id = "engineLegacyBtn1", label = "Wail" } })
            UI_Decision._toggle_skill_panel()
            UI_Decision._toggle_relic_panel()
            UI_Decision._toggle_legacy_panel()
            assert.are.equal("Whirlwind", UI_Decision._skill_slot(1), "precondition: the skill panel is empty")
            assert.is_true(UI_Decision._is_skill_panel_expanded(), "precondition: the panel is collapsed")

            Setup.reset_for_new_game()

            assert.is_nil(UI_Decision._skill_slot(1), "game 1's skills still answer clicks in game 2")
            assert.is_nil(UI_Decision._relic_slot(1), "game 1's active relics")
            assert.is_nil(UI_Decision._legacy_slot(1), "game 1's legacy abilities")
            assert.is_false(UI_Decision._is_skill_panel_expanded(), "skill panel left expanded")
            assert.is_false(UI_Decision._is_relic_panel_expanded(), "relic panel left expanded")
            assert.is_false(UI_Decision._is_legacy_panel_expanded(), "legacy panel left expanded")
            assert.are.equal("false", last_ui_write("engineSkills", "active"), "engineSkills left on screen")
            assert.are.equal(
                "false",
                last_ui_write("engineActiveRelics", "active"),
                "engineActiveRelics left on screen"
            )
            assert.are.equal("false", last_ui_write("engineLegacies", "active"), "engineLegacies left on screen")
        end)

        -- F4. All six Phases._pending_* holders survived while the reset cleared
        -- their partner half (Phases._action_mode). Four have writers and no
        -- readers and two are double-gated on _action_mode, so the asymmetry is
        -- the drift risk rather than a live defect -- except the marker below.
        -- 🔴 `UI_Decision.hide()` was the ONE step of the reset body with no
        -- cover at all -- deleting the call left 5383/0 -- which also made R6's
        -- "everything else in the reset body is covered" measurably false.
        -- Nothing else clears the relic-claim sub-step, so a game that ended
        -- between picking the claiming unit and picking the relic source hands
        -- game 2 a latched selection naming a unit that no longer exists, and
        -- ui.lua:6083 reads exactly that pair to route the next click.
        it("clears a half-answered relic claim", function()
            -- The selection is assigned before the prompt render, so it latches
            -- whether or not the render succeeds in a headless VM.
            pcall(UI_Decision.set_relic_claim_selection, "g1_claimer", nil, { type = "relic_claim" })
            assert.is_not_nil(UI_Decision.get_relic_claim_selection(), "precondition: nothing was latched")

            Setup.reset_for_new_game()

            assert.is_nil(
                UI_Decision.get_relic_claim_selection(),
                "game 1's relic-claim selection survived: ui.lua's click router reads this pair, so game 2's "
                    .. "first relic click resolves against a unit that no longer exists"
            )
            assert.is_nil(UI_Decision.get_relic_claim_sub_step(), "game 1's relic-claim sub-step survived")
        end)

        it("clears every Phases._pending_* holder beside _action_mode", function()
            Phases._pending_position_spell = { unit_id = "g1" }
            Phases._pending_position_skill = { unit_id = "g1", skill_name = "Reposition" }
            Phases._pending_reforge_skill = { unit_id = "g1", skill_name = "Reforge" }
            Phases._pending_discard_spell_skill = { unit_id = "g1", skill_name = "Channel" }
            Phases._pending_necromancy_skill = { unit_id = "g1", skill_name = "Necromancy" }
            Phases._pending_call_spellbound_skill = { unit_id = "g1", skill_name = "Call Spellbound" }

            Setup.reset_for_new_game()

            assert.is_nil(Phases._pending_position_spell, "free-position spell holder")
            assert.is_nil(Phases._pending_position_skill, "position-skill holder")
            assert.is_nil(Phases._pending_reforge_skill, "reforge holder")
            assert.is_nil(Phases._pending_discard_spell_skill, "discard-spell holder")
            assert.is_nil(Phases._pending_necromancy_skill, "necromancy holder")
            assert.is_nil(Phases._pending_call_spellbound_skill, "call-spellbound holder")
        end)

        -- 🔴 F4's one live half. _pending_position_spell.marker is a spawned
        -- MALEDICTION_TARGET_MARKER, and the only thing in the engine that
        -- destroys one is main.lua's onLoad sweep -- which a new game never
        -- runs. main.lua's _handle_action_unit_drop matches the answer token BY
        -- NAME, never by the held reference, so game 1's orphan is
        -- indistinguishable from the fresh one and WILL answer game 2's
        -- free-position prompt.
        it("destroys an orphaned free-position target marker", function()
            local destroyed = {}
            local orphan = {
                getName = function()
                    return "MALEDICTION_TARGET_MARKER"
                end,
            }
            local bystander = {
                getName = function()
                    return "Some Standee"
                end,
            }
            _G.getAllObjects = function()
                return { orphan, bystander }
            end
            _G.destroyObject = function(obj)
                table.insert(destroyed, obj)
            end
            -- S46: the reset now opens with a physical teardown whose GUID doors
            -- (e.g. Config.GUIDS.*_tracker_active) would resolve through the
            -- tts_mock's answer-anything getObjectFromGUID and destroy mock
            -- objects too. An empty GUID world isolates the marker sweep.
            _G.getObjectFromGUID = function()
                return nil
            end
            Phases._pending_position_spell = { marker = orphan }

            Setup.reset_for_new_game()

            assert.are.equal(1, #destroyed, "the orphan marker survived into game 2")
            assert.are.equal(orphan, destroyed[1], "the sweep destroyed the wrong object")
        end)

        -- 🔴 THE HALF THE FIRST FIX LEFT OPEN, found by the independent verifier.
        -- The sweep matched the name EXACTLY while main.lua's `_is_target_marker`
        -- strips the " <digits>" duplicate suffix before comparing. TTS renames a
        -- second object sharing a Nickname, so two markers alive at once (a
        -- give-up that stranded one, then a fresh prompt) leave an orphan the
        -- DOOR still recognises and the SWEEP does not -- which is precisely the
        -- hazard the sweep exists to close, re-opened for the suffixed case. The
        -- two halves have to share one key.
        it("destroys a suffixed orphan marker the drop door would still answer", function()
            local destroyed = {}
            local suffixed = {
                getName = function()
                    return "MALEDICTION_TARGET_MARKER 2"
                end,
            }
            local bystander = {
                getName = function()
                    return "MALEDICTION_TARGET_MARKER_DECOY"
                end,
            }
            _G.getAllObjects = function()
                return { suffixed, bystander }
            end
            _G.destroyObject = function(obj)
                table.insert(destroyed, obj)
            end
            -- S46: the reset now opens with a physical teardown whose GUID doors
            -- (e.g. Config.GUIDS.*_tracker_active) would resolve through the
            -- tts_mock's answer-anything getObjectFromGUID and destroy mock
            -- objects too. An empty GUID world isolates the marker sweep.
            _G.getObjectFromGUID = function()
                return nil
            end

            Setup.reset_for_new_game()

            assert.are.equal(
                1,
                #destroyed,
                "a 'MALEDICTION_TARGET_MARKER 2' orphan survived the reset -- main.lua's door strips the "
                    .. "duplicate suffix before matching, so it can still answer game 2's free-position prompt"
            )
            assert.are.equal(suffixed, destroyed[1], "the sweep destroyed the wrong object")
        end)

        -- The property behind the test above, pinned at the source so the two
        -- halves cannot drift apart again: both sides strip the same pattern.
        it("keys the sweep and the drop door on the same stripped name", function()
            local function read(path)
                local fh = io.open(path, "r")
                assert.is_not_nil(fh, "could not read " .. path)
                local src = fh:read("*a")
                fh:close()
                return src
            end
            assert.is_not_nil(
                read("lua/phases.lua"):find('gsub("%s+%d+$", "")', 1, true),
                "the marker sweep no longer strips the TTS duplicate suffix, so it cannot see a '... 2' orphan "
                    .. "that main.lua's door would still accept as an answer"
            )
            assert.is_not_nil(
                read("lua/main.lua"):find('gsub("%s+%d+$", "")', 1, true),
                "main.lua's target-marker door no longer strips the suffix"
            )
        end)

        -- ONE sweep, TWO callers. main.lua's onLoad had the only copy; inlining
        -- a second one in the reset is exactly the drift this file's other
        -- source-pinned tests exist to stop.
        it("sweeps orphan markers through the shared helper from main.lua too", function()
            local fh = io.open("lua/main.lua", "r")
            assert.is_not_nil(fh, "could not read lua/main.lua")
            local src = fh:read("*a")
            fh:close()
            assert.is_not_nil(
                src:find("Phases.destroy_orphan_target_markers()", 1, true),
                "main.lua's onLoad must call the same helper the reset calls, not its own copy of the sweep"
            )
            assert.is_nil(
                src:find('name == "MALEDICTION_TARGET_MARKER"', 1, true),
                "main.lua still carries an inlined copy of the name sweep"
            )
        end)

        -- F5 / R7. Three physical slot ledgers survived. Two of them leak one
        -- permanently-reserved slot per abandoned game: _deployed_card_target
        -- self-prunes STRING holders against live State.units, but a
        -- `holder == true` (an in-flight take) is reserved for the life of the
        -- SESSION. bridge.lua's "bounded leak, accepted... self-limiting because
        -- takes are rare" was written for once-per-session; the reset makes it
        -- once-per-GAME, against a row capped at twelve slots after which cards
        -- strand.
        it("clears the three physical slot ledgers", function()
            Bridge._claimed_standee_return["g1_standee"] = { position = { 0, 1, 0 }, rotation = { 0, 0, 0 } }
            Bridge._pool_pending_slots.player1 = { [0] = true }
            Bridge._deployed_card_slots.player1 = { [0] = true }

            Setup.reset_for_new_game()

            assert.is_nil(next(Bridge._claimed_standee_return), "claimed-standee return positions")
            assert.is_nil(next(Bridge._pool_pending_slots), "in-flight tray reservations")
            assert.is_nil(
                next(Bridge._deployed_card_slots),
                "an in-flight deployed-card slot is reserved for the life of the session, and the row caps "
                    .. "at twelve"
            )
        end)

        -- The other half of the same rule: the physical FIXTURES must survive.
        -- Bridge.spawn_bid_zones is idempotent only because it finds the cached
        -- GUID still resolving -- clear it and the next commit_start_game spawns
        -- a SECOND ScriptingTrigger on top of the first.
        it("keeps the physical-fixture caches a new game must reuse", function()
            Bridge._bid_zone_guids.player1 = "bidzone_guid"
            Bridge._bid_zone_guids.player2 = "bidzone_guid"
            Bridge._pile_label_guids.player1_discard = "label_guid"

            Setup.reset_for_new_game()

            assert.are.equal(
                "bidzone_guid",
                Bridge._bid_zone_guids.player1,
                "spawn_bid_zones would spawn a SECOND trigger on top of the first"
            )
            assert.are.equal("label_guid", Bridge._pile_label_guids.player1_discard, "pile labels are fixtures too")
        end)

        -- F6. phases.lua's re-prompt bounds are keyed by decision type and
        -- survive. The observable window is narrow -- _note_prompt_raised clears
        -- a type's streak on the next ordinary raise of that type -- so this is
        -- pinned as hygiene against the ONE shape that escapes it: a game that
        -- ends with _reraise_pending still armed makes game 2's first raise of
        -- that type read as a re-prompt, which KEEPS the inherited streak and
        -- spends game 2's budget on game 1's rejections.
        it("clears the re-prompt bounds so game 2 starts on the full budget", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "streak_unit", owner = "player1", position = { 0, 1, 0 } })
            State.current_activation = { unit_id = "streak_unit", ap = 2, skill_usage = {} }
            State._decision_auto_resolver = function(d)
                if d.type ~= "action_choose_action" then
                    return nil
                end
                return "attack"
            end
            Phases._prompt_action()
            State._decision_auto_resolver = nil
            local before = Phases._reprompt_bounds()
            assert.is_true(
                (before.streak["action_choose_action"] or 0) > 0,
                "precondition: no streak accumulated, so this test proves nothing"
            )

            Setup.reset_for_new_game()

            -- ONE shape assertion rather than two, deliberately. The STREAK half
            -- is what carries the cover: deleting the clear turns this red.
            -- The `reraise_pending` half CANNOT be made to go red on its own and
            -- it is worth saying why rather than shipping a green assertion that
            -- proves nothing: every _bounded_reraise caller re-raises as its
            -- literal next statement (a contract its doc block states and
            -- re-checks), and the re-raise's first act is _note_prompt_raised,
            -- which consumes the arm. So no public path leaves it set. It is
            -- cleared anyway as the belt to the streak's braces -- a future
            -- caller that ignores that contract is exactly the shape that makes
            -- an inherited streak reachable.
            assert.are.same(
                { streak = {} },
                Phases._reprompt_bounds(),
                "game 1's consecutive-rejection counters survived into game 2"
            )
        end)

        -- R1. The reset is a THIRD State.init() caller and did not pick up the
        -- partner State.init()'s own contract requires. init() hard-sets
        -- State.hot_seat = true as the PRE-DETECTION default, and
        -- Bridge.refresh_hot_seat's doc block names exactly two callers that put
        -- it right (main.lua onLoad, Setup.commit_start_game). Without a third,
        -- a genuine two-human game is dropped back into hot-seat mode for the
        -- whole reset window, silently disarming every per-seat gate in ui.lua.
        it("re-derives hot-seat mode instead of leaving init()'s pre-detection default", function()
            _G.Player = {
                Red = { seated = true },
                Blue = { seated = true },
            }
            _G.getSeatedPlayers = function()
                return { "Red", "Blue" }
            end
            State.set_hot_seat(false)

            Setup.reset_for_new_game()

            assert.is_false(
                State.hot_seat,
                "State.init() re-forces hot_seat = true, so a two-human game loses its per-seat gates"
            )
        end)

        -- R2. The reset's position at the TOP of Setup.start_standard is
        -- load-bearing for a reason that was neither documented nor tested.
        -- Endgame.init_relic_deck writes State.relic_display / State.relic_deck
        -- further DOWN the same function and State.init() wipes both, so moving
        -- the reset call below it -- still inside start_standard, still before
        -- any deck unpack -- leaves the display empty and relic dominance
        -- unreachable for the whole game. Measured under that mutation: the full
        -- suite stayed at 5365/0, completely silent.
        it("leaves start_standard with a stocked relic deck and a four-card display", function()
            Setup.start_standard()

            assert.are.equal(
                4,
                #State.relic_display,
                "the relic display is empty -- the reset ran AFTER Endgame.init_relic_deck and State.init() "
                    .. "wiped it, so relic dominance is unreachable for the whole game"
            )
            assert.is_true(#State.relic_deck > 0, "the relic deck is empty: nothing to refill the display from")
        end)

        -- R5. gameOverOverlay was taken down by confirmPlayAgain but not by
        -- reset_for_new_game, which is billed as the single entry point. The
        -- player path is fine today only because start_standard is reachable
        -- solely through confirmPlayAgain -- but the reset is a public entry
        -- point the bridge and a Stage-3 bot loop call directly.
        it("takes the game-over overlay down", function()
            Setup.reset_for_new_game()

            assert.are.equal(
                "false",
                last_ui_write("gameOverOverlay", "active"),
                "the previous game's verdict is still on screen over the new game"
            )
        end)

        -- R6. UI_Decision.reset_seat_cue() had NO regression cover: dropping it
        -- left the suite at 5365/0. The badge half is covered by hide(), which
        -- clears it anyway -- what only reset_seat_cue does is re-arm the
        -- HAND-OFF TOAST, whose whole purpose is that a stale badge is
        -- affirmatively wrong rather than merely invisible.
        it("re-arms the seat hand-off toast", function()
            local toasts = {}
            _G.broadcastToAll = function(msg)
                table.insert(toasts, msg)
            end
            UI_Decision.show_bid_confirm("player1", "A Spell", nil)
            assert.are.equal(1, #toasts, "precondition: the first prompt did not announce the seat at all")

            Setup.reset_for_new_game()

            UI_Decision.show_bid_confirm("player1", "A Spell", nil)
            assert.are.equal(
                2,
                #toasts,
                "game 2's first prompt for that seat said nothing: _seat_toast_owner still held game 1's key"
            )
        end)
    end)

    -- =========================================================
    -- F2 / R3 -- the game epoch: work SCHEDULED by game 1 must not
    -- complete into game 2
    -- =========================================================
    --
    -- The reset cancelled NO scheduled work, and this work is exactly what
    -- `Setup.reset_for_new_game` made reachable: neither `Setup.start_standard`
    -- nor `Setup.confirm_seeker_selection` was ever written to be re-entrant,
    -- because until the reset landed there was no way to run either twice in one
    -- VM. Both reviewers found this independently.
    describe("the game epoch", function()
        ---Park every Wait.frames callback instead of running it, and hand back
        ---the list. `spec/tts_mock.lua` runs Wait.frames INLINE (only Wait.time
        ---has an opt-in defer), so a spec that wants to see the gap between
        ---"scheduled" and "fired" has to make that gap itself.
        ---@return table[] pending list of parked callbacks, in schedule order
        local function park_wait_frames()
            local pending = {}
            _G.Wait.frames = function(fn)
                table.insert(pending, fn)
            end
            return pending
        end

        -- 🔴 THE DESIGN CONSTRAINT, pinned as its own test because the wrong
        -- version LOOKS correct and is completely inert. `State.init()` is
        -- called by BOTH onLoad and the reset, so `State._game_epoch = 0` there
        -- would hand game 2 the same value game 1's closures are holding: every
        -- guard below would compare equal and pass every tail straight through.
        -- Mutate the init line to `= 0` or `= 1` and this is the test that goes
        -- red.
        it("mints a NEW epoch per game rather than assigning a constant", function()
            local e0 = State._game_epoch
            Setup.reset_for_new_game()
            local e1 = State._game_epoch
            Setup.reset_for_new_game()
            local e2 = State._game_epoch

            assert.are.equal("number", type(e1), "State.init() must give the epoch a home (MG-4) and a number")
            assert.are_not.equal(e0, e1, "the reset did not move the epoch at all")
            assert.are_not.equal(
                e1,
                e2,
                "State.init() assigns a CONSTANT: a game-1 closure holding it matches game 2's value, so every "
                    .. "epoch guard is inert while looking correct"
            )
        end)

        -- (a) start_standard's relic take is deferred five frames and reads the
        -- module upvalue `relic_deck_obj` at CALL time, so game 1's parked body
        -- takes four MORE cards off game 2's deck.
        it("does not let the previous game's relic take fire against the new game's deck", function()
            local takes = 0
            _G.getObjectFromGUID = function(guid)
                local function stub()
                    return {
                        getGUID = function()
                            return guid .. "_clone"
                        end,
                        getName = function()
                            return ""
                        end,
                        setRotation = function() end,
                        lock = function() end,
                        setLock = function() end,
                        getPosition = function()
                            return { 0, 0, 0 }
                        end,
                        shuffle = function() end,
                        takeObject = function()
                            takes = takes + 1
                            return {}
                        end,
                        getObjects = function()
                            return {}
                        end,
                        clearButtons = function() end,
                        createButton = function() end,
                        getButtons = function()
                            return {}
                        end,
                        removeButton = function() end,
                    }
                end
                local obj = stub()
                obj.clone = function()
                    return stub()
                end
                return obj
            end
            local pending = park_wait_frames()

            Setup.start_standard() -- game 1: parks its relic take
            local parked_by_game_1 = #pending
            assert.is_true(parked_by_game_1 > 0, "precondition: start_standard deferred nothing at all")

            Setup.start_standard() -- game 2: resets, then parks its own

            for _, fn in ipairs(pending) do
                fn()
            end

            assert.are.equal(
                4,
                takes,
                "measured live: takeObject fired EIGHT times, so game 2's face-up relic display got eight "
                    .. "cards where §3.4 says four"
            )
        end)

        -- 🔴 THE TWO INNER GUARDS, added after the independent verifier found
        -- both mutation-SILENT: unwrapping either left 5383/0. The outer guard
        -- cannot cover them -- it is checked once, five frames in, and each inner
        -- boundary is a window a reset can land in AFTER that check passed. Both
        -- inner tails reach `Bridge.discover_relic_display`, which overwrites
        -- State.relic_display_guids / _slots against whatever is on the table, so
        -- an abandoned game's callbacks re-point game 2's display at game 1's
        -- cards.
        ---Stub relic deck that records each take's callback so the inner
        ---boundaries can be driven one at a time.
        local function relic_probe()
            local p = { takes = 0, take_callbacks = {}, discovered = 0 }
            _G.getObjectFromGUID = function(guid)
                local function stub()
                    return {
                        getGUID = function()
                            return guid .. "_clone"
                        end,
                        getName = function()
                            return ""
                        end,
                        setRotation = function() end,
                        lock = function() end,
                        setLock = function() end,
                        getPosition = function()
                            return { 0, 0, 0 }
                        end,
                        shuffle = function() end,
                        takeObject = function(_, params)
                            p.takes = p.takes + 1
                            local prm = params
                            if type(_) == "table" and prm == nil then
                                prm = _
                            end
                            if type(prm) == "table" and prm.callback_function then
                                table.insert(p.take_callbacks, prm.callback_function)
                            end
                            return {}
                        end,
                        getObjects = function()
                            return {}
                        end,
                        clearButtons = function() end,
                        createButton = function() end,
                        getButtons = function()
                            return {}
                        end,
                        removeButton = function() end,
                    }
                end
                local obj = stub()
                obj.clone = function()
                    return stub()
                end
                return obj
            end
            return p
        end

        it("does not schedule the discover pass from a take callback the previous game parked", function()
            local p = relic_probe()
            local pending = park_wait_frames()

            Setup.start_standard()
            for _, fn in ipairs(pending) do
                fn()
            end
            assert.are.equal(4, #p.take_callbacks, "precondition: the four take callbacks were not captured")

            local parked_before = #pending
            Setup.reset_for_new_game()
            for _, fn in ipairs(p.take_callbacks) do
                fn()
            end

            assert.are.equal(
                parked_before,
                #pending,
                "the abandoned game's take callback still scheduled its discover pass, which re-points game 2's "
                    .. "relic display at game 1's cards"
            )
        end)

        it("still schedules the discover pass when no new game has started", function()
            -- The control. Without it the guard above could be an off-switch
            -- rather than a game boundary, and the suite would never notice.
            local p = relic_probe()
            local pending = park_wait_frames()

            Setup.start_standard()
            for _, fn in ipairs(pending) do
                fn()
            end
            local parked_before = #pending
            for _, fn in ipairs(p.take_callbacks) do
                fn()
            end

            assert.is_true(
                #pending > parked_before,
                "the take callbacks scheduled no discover pass at all -- the epoch guard is rejecting the "
                    .. "game's OWN work, which is worse than the bug it fixes"
            )
        end)

        it("asks that discover pass to SYNC the logical lists -- setup is allowed to, nothing later is", function()
            -- S45 fix round: `Bridge.discover_relic_display(sync_logical)` rewrites
            -- State.relic_display / State.relic_deck from the table ONLY when asked,
            -- because `Bridge.show_relic_display_buttons` re-discovers on every relic
            -- prompt render and a claim's two animations make the board a worse
            -- authority than the engine for as long as they last. Setup's settle
            -- callback is one of exactly two callers that may ask (the other is
            -- `Endgame.init_relic_deck`), and without this example that argument is
            -- covered by nothing at all: this call sits behind two nested
            -- `Wait.frames` and two epoch guards, and the examples above stub the
            -- function and count calls.
            local p = relic_probe()
            local pending = park_wait_frames()
            -- Entries, not bare values: `table.insert(args, nil)` appends NOTHING, so
            -- a spy that records the argument directly cannot see the call this
            -- example exists to measure.
            local args = {}
            local prev = Bridge.discover_relic_display
            Bridge.discover_relic_display = function(sync_logical)
                table.insert(args, { sync = sync_logical })
            end
            finally(function()
                Bridge.discover_relic_display = prev
            end)

            Setup.start_standard()
            for _, fn in ipairs(pending) do
                fn()
            end
            local parked_before = #pending
            for _, fn in ipairs(p.take_callbacks) do
                fn()
            end
            assert.is_true(#pending > parked_before, "precondition: no discover hop was scheduled")
            local calls_before = #args

            pending[#pending]()

            assert.are.equal(calls_before + 1, #args, "the hop must call discovery exactly once")
            assert.is_true(
                args[#args].sync == true,
                "the settle callback must pass sync_logical = true, or a fresh game's engine lists keep "
                    .. "init_relic_deck's logical shuffle while the table shows four different relics"
            )
        end)

        -- =========================================================
        -- S45 fix round 2 / NB-1 -- the settle hop RE-ARMS until the scan sees a
        -- whole display.
        -- =========================================================
        --
        -- This hop is the ONLY sync site that runs in a live game: S45 took the
        -- flag away from `Bridge.show_relic_display_buttons`' render-time
        -- re-discovery (the board is a worse authority than the engine mid-claim),
        -- and `Endgame.init_relic_deck`'s own `true` call runs BEFORE the four
        -- cards are dealt, so it finds zero. And the sync is gated on finding
        -- EXACTLY `Config.RELIC_DISPLAY_SIZE` cards.
        --
        -- So: one card still sliding into place 30 frames after the fourth
        -- `takeObject` callback sits outside RELIC_DISPLAY_SCAN_Z_MIN..MAX, the
        -- scan returns 3, and `State.relic_display` keeps
        -- `Endgame.init_relic_deck`'s logical shuffle -- four relic names
        -- unrelated to the four cards on the table -- for the rest of the game.
        -- Every display claim then misses in `State.relic_display_guids` and no
        -- card ever moves: CA-57's symptom, with a beacon instead of silence.
        -- Before this fix the return value was simply discarded and nothing
        -- retried.
        ---Drive start_standard to the parked settle hop and hand it back.
        ---@param p table the relic_probe
        ---@param pending table[] the park_wait_frames list
        ---@return function hop
        local function drive_to_the_settle_hop(p, pending)
            Setup.start_standard()
            for _, fn in ipairs(pending) do
                fn()
            end
            assert.are.equal(4, #p.take_callbacks, "precondition: the four take callbacks were not captured")
            local before = #pending
            for _, fn in ipairs(p.take_callbacks) do
                fn()
            end
            assert.is_true(#pending > before, "precondition: no settle hop was scheduled")
            return pending[#pending]
        end

        it("re-arms the settle hop while the scan finds less than a whole display", function()
            local p = relic_probe()
            local pending = park_wait_frames()
            local hop = drive_to_the_settle_hop(p, pending)

            -- Stubbed AFTER start_standard on purpose: `Endgame.init_relic_deck`
            -- calls discovery itself from inside it (endgame.lua:308), so a stub
            -- armed any earlier would have that call in its count.
            local counts = { 3, 3, 4 }
            local calls = 0
            local prev = Bridge.discover_relic_display
            Bridge.discover_relic_display = function()
                calls = calls + 1
                return counts[calls] or 4
            end
            finally(function()
                Bridge.discover_relic_display = prev
            end)

            local armed = #pending
            hop()
            assert.are.equal(1, calls, "the hop must call discovery exactly once per attempt")
            assert.is_true(#pending > armed, "a three-card scan must re-arm the hop, not abandon the game to CA-57")
            armed = #pending
            pending[#pending]()
            assert.are.equal(2, calls)
            assert.is_true(#pending > armed, "and again while the display is still short")
            armed = #pending
            pending[#pending]()

            assert.are.equal(3, calls, "the third attempt is the one that sees the settled display")
            assert.are.equal(armed, #pending, "a whole display must STOP the chain -- this one re-arms forever")
        end)

        it("gives up after a bounded number of attempts, and names the count it found", function()
            local p = relic_probe()
            local pending = park_wait_frames()
            local hop = drive_to_the_settle_hop(p, pending)

            local calls = 0
            local prev = Bridge.discover_relic_display
            Bridge.discover_relic_display = function()
                calls = calls + 1
                return 3
            end
            local said = {}
            local prev_print = _G.printToAll
            _G.printToAll = function(msg)
                table.insert(said, tostring(msg))
            end
            finally(function()
                Bridge.discover_relic_display = prev
                _G.printToAll = prev_print
            end)

            -- Drain the chain. The cap on THIS loop is far above the engine's own
            -- bound, so reaching it is the failure: an unbounded re-arm would keep
            -- scheduling a frame hop for the rest of the session.
            local next_hop = hop
            local drained = 0
            while next_hop and drained < 50 do
                drained = drained + 1
                local armed = #pending
                next_hop()
                next_hop = (#pending > armed) and pending[#pending] or nil
            end

            assert.is_true(drained < 50, "the re-arm is unbounded -- a display that never settles retries forever")
            assert.is_true(calls > 1, "precondition: it never retried at all")
            -- AMENDED S254: 10 settle attempts plus the ONE later scan booked on
            -- giving up (Setup.retry_relic_display_scan). The drain above follows
            -- that booking too, and it books nothing further.
            assert.is_true(calls <= 11, "the bound has to stay small; this one took " .. tostring(calls))
            local line = nil
            for _, msg in ipairs(said) do
                if msg:find("[Setup]", 1, true) and msg:find("display cards", 1, true) then
                    line = msg
                end
            end
            assert.is_not_nil(
                line,
                "giving up has to be said out loud, or the game is silently in the CA-57 state. lines seen: "
                    .. table.concat(said, " | ")
            )
            assert.is_not_nil(line:find("3", 1, true), "the beacon must name the count it found: " .. tostring(line))
        end)

        it("treats an OVER-count as unsettled too: it retries to the bound and names the count", function()
            -- S45 re-review 2: `>=` treated eight cards (two games' -- CA-7) as a
            -- settled display and printed nothing. A partial AND an over-full scan
            -- must both re-arm and give up out loud.
            local p = relic_probe()
            local pending = park_wait_frames()
            local hop = drive_to_the_settle_hop(p, pending)

            local calls = 0
            local prev = Bridge.discover_relic_display
            Bridge.discover_relic_display = function()
                calls = calls + 1
                return 8
            end
            local said = {}
            local prev_print = _G.printToAll
            _G.printToAll = function(msg)
                table.insert(said, tostring(msg))
            end
            finally(function()
                Bridge.discover_relic_display = prev
                _G.printToAll = prev_print
            end)

            local next_hop = hop
            local drained = 0
            while next_hop and drained < 50 do
                drained = drained + 1
                local armed = #pending
                next_hop()
                next_hop = (#pending > armed) and pending[#pending] or nil
            end

            assert.is_true(drained < 50, "the re-arm is unbounded on an over-count")
            assert.is_true(calls > 1, "an over-count scan was treated as a settled display (no retry)")
            -- AMENDED S254: 10 settle attempts plus the ONE later scan booked on
            -- giving up (Setup.retry_relic_display_scan). The drain above follows
            -- that booking too, and it books nothing further.
            assert.is_true(calls <= 11, "the bound has to stay small; this one took " .. tostring(calls))
            local line = nil
            for _, msg in ipairs(said) do
                if msg:find("[Setup]", 1, true) and msg:find("display cards", 1, true) then
                    line = msg
                end
            end
            assert.is_not_nil(line, "an over-count that never settles must be said out loud")
            assert.is_not_nil(line:find("8", 1, true), "the beacon must name the count it found: " .. tostring(line))
        end)

        it("does not run the previous game's relic-display discover pass", function()
            local p = relic_probe()
            local pending = park_wait_frames()
            local prev = Bridge.discover_relic_display
            Bridge.discover_relic_display = function()
                p.discovered = p.discovered + 1
            end
            finally(function()
                Bridge.discover_relic_display = prev
            end)

            Setup.start_standard()
            for _, fn in ipairs(pending) do
                fn()
            end
            local before_hop = #pending
            for _, fn in ipairs(p.take_callbacks) do
                fn()
            end
            assert.is_true(#pending > before_hop, "precondition: no discover hop was scheduled")
            local hop = pending[#pending]

            Setup.reset_for_new_game()
            -- Baseline AFTER the reset: Endgame.init_relic_deck calls
            -- discover_relic_display on its own during start_standard
            -- (endgame.lua:161), so only the delta across the hop is evidence.
            local baseline = p.discovered
            hop()

            assert.are.equal(
                baseline,
                p.discovered,
                "the abandoned game's discover pass ran against game 2's table, overwriting "
                    .. "State.relic_display_guids / _slots with whatever game 1 left lying there"
            )
        end)

        -- (b) confirm_seeker_selection activates playAgainPanel BEFORE it
        -- schedules the per-seat unpack, so PLAY AGAIN is on screen for the
        -- whole multi-second bag unpack. This one needs no timing race.
        --
        -- 🔴 WHY THIS IS A SWEEP AND NOT ONE SCENARIO. The unpack is the longest
        -- deferred chain in the engine -- eight async boundaries (the clone
        -- settle, three top-level takes, two sub-bag settles, the per-model
        -- takes, the sequential card extraction) -- and the reset can land on any
        -- of them. A test that resets at ONE boundary passes while every other
        -- guard is missing, because the guard downstream of it catches the work.
        -- So: reset at each boundary in turn and assert the abandoned game does
        -- no further work from there on. Removing ANY single guard turns exactly
        -- one iteration red.
        it("does no further unpack work after a new game starts, whichever boundary it lands on", function()
            ---A queue-driven fake of the bag/deck/model surface the unpack
            ---drives, counting every unit of work the chain performs.
            local function make_probe()
                local queue, work = {}, 0
                local function park(fn)
                    if fn then
                        table.insert(queue, fn)
                    end
                end
                local function bump()
                    work = work + 1
                end

                local model_obj = {
                    getGUID = function()
                        return "model_1"
                    end,
                    setPosition = function()
                        bump()
                    end,
                    setRotation = function() end,
                    setGMNotes = function() end,
                    setLock = function() end,
                }
                local models_bag = {
                    getObjects = function()
                        bump()
                        return { { guid = "m1" } }
                    end,
                    takeObject = function(p)
                        bump()
                        park(function()
                            p.callback_function(model_obj)
                        end)
                    end,
                    destruct = function()
                        bump()
                    end,
                }
                local terrain_bag = {
                    getObjects = function()
                        bump()
                        return {}
                    end,
                }
                local card_obj = {
                    getGUID = function()
                        return "extracted_card"
                    end,
                }
                local deck_obj = {
                    getData = function()
                        bump()
                        return { ContainedObjects = { { GUID = "c1", CardID = "999999" } } }
                    end,
                    shuffle = function()
                        bump()
                    end,
                    takeObject = function(p)
                        bump()
                        park(function()
                            p.callback_function(card_obj)
                        end)
                    end,
                }
                local bag = {
                    getObjects = function()
                        bump()
                        return {
                            { guid = "mb", name = "Models" },
                            { guid = "tb", name = "Terrain" },
                            { guid = "db", name = "Deck" },
                        }
                    end,
                    takeObject = function(p)
                        bump()
                        local obj = deck_obj
                        if p.guid == "mb" then
                            obj = models_bag
                        elseif p.guid == "tb" then
                            obj = terrain_bag
                        end
                        park(function()
                            p.callback_function(obj)
                        end)
                    end,
                    destruct = function()
                        bump()
                    end,
                }

                _G.getObjectFromGUID = function()
                    return {
                        clone = function()
                            return bag
                        end,
                    }
                end
                -- Scheduling counts as work. Two of the boundaries in this chain
                -- (the Models and Terrain take callbacks) do nothing but stage
                -- an object and schedule the NEXT hop -- so without this a guard
                -- removed from either is invisible, and the sweep would be
                -- claiming cover it does not have.
                _G.Wait.frames = function(fn)
                    bump()
                    park(fn)
                end
                Placement.capture_terrain_tray = function()
                    bump()
                end

                return {
                    step = function()
                        local fn = table.remove(queue, 1)
                        if fn then
                            fn()
                        end
                        return fn ~= nil
                    end,
                    pending = function()
                        return #queue
                    end,
                    work = function()
                        return work
                    end,
                    on_complete = function()
                        bump()
                    end,
                }
            end

            -- A CardID the extractor recognises, so the sequential card-extract
            -- hop (which writes Bridge._card_owners) is actually driven.
            local seeker_name = nil
            for name, data in pairs(CARD_DB or {}) do
                if data.card_type == "seeker" then
                    seeker_name = name
                    break
                end
            end
            assert.is_not_nil(seeker_name, "CARD_DB has no seeker card, so the extract branch cannot be driven")

            -- How deep the chain goes when nothing interrupts it.
            local total_boundaries = 0
            do
                CARD_ID_MAP["999999"] = seeker_name
                local probe = make_probe()
                Setup.unpack_deck_box("box_guid", "Red", probe.on_complete)
                while probe.step() and total_boundaries < 50 do
                    total_boundaries = total_boundaries + 1
                end
            end
            assert.is_true(
                total_boundaries >= 6,
                "the probe only reached "
                    .. total_boundaries
                    .. " deferred boundaries -- the chain is not "
                    .. "being driven, so this sweep proves nothing"
            )

            for boundary = 1, total_boundaries do
                State.init()
                Events.reset()
                CARD_ID_MAP["999999"] = seeker_name
                local probe = make_probe()
                Setup.unpack_deck_box("box_guid", "Red", probe.on_complete)
                for _ = 1, boundary - 1 do
                    probe.step()
                end

                Setup.reset_for_new_game()

                -- Read AFTER the reset: the reset is entitled to do work of its
                -- own, and what is being measured is only what the ABANDONED
                -- game's parked tails go on to do.
                local work_before = probe.work()
                local drained = 0
                while probe.step() and drained < 60 do
                    drained = drained + 1
                end

                assert.are.equal(
                    work_before,
                    probe.work(),
                    "a new game started while the unpack was parked at boundary "
                        .. boundary
                        .. " of "
                        .. total_boundaries
                        .. ", and the abandoned game kept unpacking into it -- those callbacks write "
                        .. "legacy_card / echo / seeker_card / Bridge._card_owners and end by raising "
                        .. "setup_ready, whose callback is Setup.commit_start_game()"
                )
                assert.is_nil(State.players.player1.legacy_card, "boundary " .. boundary .. ": legacy_card")
                assert.is_nil(State.players.player1.seeker_card, "boundary " .. boundary .. ": seeker_card")
                assert.is_nil(next(Bridge._card_owners), "boundary " .. boundary .. ": card owners")
            end
        end)

        -- The same window, one step further out: even if an unpack somehow
        -- completes, the setup_ready raise it funnels into must not land in an
        -- engine that reset seconds ago and is showing the main menu.
        it("does not raise setup_ready for a game that was reset mid-unpack", function()
            local captured = nil
            local saved_unpack = Setup.unpack_deck_box
            Setup.unpack_deck_box = function(_guid, _color, on_complete)
                captured = on_complete
            end
            -- Through the API the generated onSeekerRed_<key> globals call, so
            -- this test does not have to name one of twenty-two of them.
            Setup.select_seeker("red", "sigrith")
            Setup.confirm_seeker_selection()
            Setup.unpack_deck_box = saved_unpack
            assert.is_not_nil(captured, "precondition: confirm_seeker_selection scheduled no unpack")
            assert.is_nil(State.pending_decision, "precondition: setup_ready was raised before the unpack finished")

            Setup.reset_for_new_game()
            captured()

            assert.is_nil(
                State.pending_decision,
                "the abandoned game raised setup_ready over the main menu -- answering it runs "
                    .. "Setup.commit_start_game() against a game nobody started"
            )
        end)

        -- (c) Bidding._reveal_and_pause defers the presentational tail AND the
        -- flow continuation through a 1.5 s Wait.time. playAgainConfirm is a
        -- modal that stays open until Yes/No, so a player can leave it open
        -- across the reveal and press Yes inside the pause.
        it("does not run the previous game's bid-reveal continuation", function()
            _tts_mock.wait_time_defer(true)
            local continued = false
            Bidding._reveal_and_pause({ { player_key = "player1", card_name = "A Spell" } }, nil, function()
                continued = true
            end)
            assert.are.equal(1, _tts_mock.wait_time_pending(), "precondition: the reveal pause was not deferred")

            Setup.reset_for_new_game()
            _tts_mock.wait_time_step()

            assert.is_false(
                continued,
                "the game-1 continuation ran against the fresh game -- driven for real, it moved a game that "
                    .. "had just been reset to round 1 / setup on to phase = deploy"
            )
        end)

        -- The control the three tests above need to mean anything: the guard
        -- must be a game boundary, not a blanket off-switch. Nothing here resets
        -- between schedule and fire, so every tail must still run.
        it("still runs a deferred tail when no new game has started", function()
            _tts_mock.wait_time_defer(true)
            local continued = false
            Bidding._reveal_and_pause({ { player_key = "player1", card_name = "A Spell" } }, nil, function()
                continued = true
            end)

            _tts_mock.wait_time_step()

            assert.is_true(continued, "the epoch guard is refusing tails inside the game that scheduled them")
        end)
    end)
end)
