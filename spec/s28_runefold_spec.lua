-- S28 Wave 3, Stage E -- Runefold Acquisition (#5): the engine defects AND the
-- UI wiring that finally makes the legacy reachable from a seat.
--
-- THE STATE OF PLAY BEFORE THIS STAGE. `Legacies.play_runefold_spell` existed
-- and NOTHING called it, so the printed ability ("you may play basic or elite
-- spells from your discard pile by spending 1 extra echo, whenever you could
-- normally play that spell") could not be used by any player. The handoff said
-- the engine worked and only needed UI. It did not:
--
--   1. Echo was deducted and the card promoted discard -> hand BEFORE any
--      legality check -- the real gate lives inside Spells.play_spell. A
--      refusal therefore charged the player AND permanently moved a card out
--      of their discard pile into their hand. That is the regression these
--      specs care about most, so it is asserted on both piles and on echo.
--   2. `Spells.play_spell` was called with NO callback, so the counter-spell
--      window could not suspend -- it silently killed the opponent's counter.
--   3. The free-cast flag was set to the blanket `true`. S28 Stage A scoped
--      that flag to the caster precisely because an unscoped flag prices the
--      OPPONENT's counter-swift at 0 echo (spells.lua, Spells.get_echo_cost).
--   4. The physical card never reached the banish slot -- only the logical
--      list moved, so engine and table disagreed forever after.
--   5. The rank filter's `or not rank` arm admitted RANK-LESS spells. That is
--      not a hypothetical: `Unmake` (5 echo, "Deal 10 damage to a unit") has
--      no rank in CARD_DB, and the printed text excludes it.
--
-- And it saved/restored `channel_played`, which would let a Runefold channel
-- be cast on top of a channel already played this activation. One channel per
-- activation, from either source.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("effects.active_relics")
require("phases")
require("endgame")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S28 E -- Runefold Acquisition", function()
    local ui_calls
    local banish_calls

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        ui_calls = {}
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end

        banish_calls = {}
        Bridge.move_card_from_discard_to_banish = function(pk, card_name)
            table.insert(banish_calls, { player_key = pk, card_name = card_name })
            return true
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- =====================================================
    -- Helpers
    -- =====================================================

    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    local function last_attr(id, attr)
        local found = nil
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                found = c.val
            end
        end
        return found
    end

    ---player1 activates a real unit through Actions.begin_activation, with the
    ---legacy registered FIRST so the `on_activation_start` handler is the thing
    ---that arms `_runefold_available` -- the same route a seated player takes.
    ---@param discard string[] Card names seeded into player1's discard
    ---@param echo? integer
    ---@return string caster unit id
    local function seed(discard, echo)
        Legacies.register("player1", "Runefold Acquisition")
        local caster = State.add_test_unit({
            unit_id = "rune_caster",
            owner = "player1",
            position = { 0, 1, 0 },
            max_health = 10,
        })
        State.add_test_unit({
            unit_id = "rune_enemy",
            owner = "player2",
            position = { 4, 1, 0 },
            max_health = 10,
        })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation(caster)
        for _, c in ipairs(discard or {}) do
            table.insert(State.players.player1.discard, c)
        end
        State.players.player1.echo = echo or 20
        State.players.player2.echo = 20
        return caster
    end

    -- =====================================================
    -- 1. The real gate runs BEFORE anything is spent or moved
    -- =====================================================

    it("arms itself from the real activation-start handler", function()
        seed({ "Writhing Pain" })
        assert.is_true(State.current_activation._runefold_available)
    end)

    it("a REFUSED cast leaves the card in the discard and spends no echo", function()
        seed({ "Writhing Pain" })
        -- The refusal: a channel was already played this activation, which is
        -- exactly what Spells.can_play_spell rejects -- and what the old
        -- save/restore of channel_played papered over.
        State.current_activation.channel_played = true
        local echo_before = State.players.player1.echo

        local result = Legacies.play_runefold_spell("player1", "Writhing Pain", {})

        assert.is_false(result.valid, "a second channel this activation is not a legal Runefold cast")
        assert.are.equal(echo_before, State.players.player1.echo, "a refused cast must cost nothing")
        assert.are.equal(
            1,
            count_in(State.players.player1.discard, "Writhing Pain"),
            "THE REGRESSION: a refused cast must leave the card in the DISCARD"
        )
        assert.are.equal(
            0,
            count_in(State.players.player1.hand, "Writhing Pain"),
            "and must never promote a discard card into the hand"
        )
        assert.are.equal(0, #State.players.player1.banish)
    end)

    it("a refusal from an out-of-phase cast is equally lossless", function()
        seed({ "Writhing Pain" })
        State.current_phase = "end"
        local echo_before = State.players.player1.echo

        local result = Legacies.play_runefold_spell("player1", "Writhing Pain", {})

        assert.is_false(result.valid)
        assert.are.equal(echo_before, State.players.player1.echo)
        assert.are.equal(1, count_in(State.players.player1.discard, "Writhing Pain"))
        assert.are.equal(0, count_in(State.players.player1.hand, "Writhing Pain"))
    end)

    -- =====================================================
    -- 2. The counter-spell window
    -- =====================================================

    it("passes a callback to play_spell so the counter window can suspend", function()
        seed({ "Writhing Pain" })
        local saw = { called = false, callback = nil }
        local real = Spells.play_spell
        Spells.play_spell = function(pk, name, targets, callback)
            saw.called = true
            saw.callback = callback
            return real(pk, name, targets, callback)
        end

        Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        Spells.play_spell = real
        assert.is_true(saw.called)
        assert.are.equal(
            "function",
            type(saw.callback),
            "with no callback the counter-spell window cannot suspend -- the opponent loses it"
        )
    end)

    it("opens a LIVE counter window the opponent can actually answer", function()
        seed({ "Twin Flames" }, 10)
        table.insert(State.players.player2.hand, "Runefold Ward")
        State.players.player2.echo = 10

        local queue = {}
        State._on_pending_decision = function(d)
            table.insert(queue, d)
        end

        local result = Legacies.play_runefold_spell("player1", "Twin Flames", { "rune_enemy" })

        local window = nil
        for _, d in ipairs(queue) do
            if d.type == "swift_reaction" then
                window = d
            end
        end
        assert.is_table(window, "a callback-less cast silently kills the opponent's counter window")
        assert.are.equal("player2", window.player_key)
        assert.is_nil(result, "the cast suspends on the window instead of resolving straight past it")
        assert.are.equal(0, #State.players.player1.banish, "nothing may be banished while the window is open")

        window.callback(nil) -- the opponent passes
        assert.are.equal(1, count_in(State.players.player1.banish, "Twin Flames"), "the tail rides the callback")
        assert.are.equal(1, #banish_calls)
    end)

    -- =====================================================
    -- 3. The free-cast flag is SCOPED to the caster
    -- =====================================================

    it("scopes the free-cast flag to the caster, so the opponent is not discounted", function()
        seed({ "Writhing Pain" })
        local seen = { flag = "unset", opponent_cost = nil }
        local real = Spells.play_spell
        Spells.play_spell = function(pk, name, targets, callback)
            seen.flag = State.current_activation._free_next_spell
            seen.opponent_cost = Spells.get_echo_cost("player2", "Neutralizing Ward")
            return real(pk, name, targets, callback)
        end

        Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        Spells.play_spell = real
        assert.are.equal("player1", seen.flag, "the blanket `true` prices the OPPONENT's counter-swift at 0")
        assert.is_true((seen.opponent_cost or 0) > 0, "player2's counter-swift must still cost player2 echo")
        assert.is_nil(State.current_activation._free_next_spell, "and the flag is handed back after the cast")
    end)

    -- =====================================================
    -- 4. Echo, banish -- logical AND physical
    -- =====================================================

    it("charges base + 1 and banishes the card, physically as well as logically", function()
        seed({ "Writhing Pain" }, 10)

        local result = Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        assert.is_true(result.valid)
        assert.are.equal(7, State.players.player1.echo, "Writhing Pain costs 2, so Runefold costs 3")
        assert.are.equal(0, count_in(State.players.player1.discard, "Writhing Pain"))
        assert.are.equal(0, count_in(State.players.player1.hand, "Writhing Pain"))
        assert.are.equal(1, count_in(State.players.player1.banish, "Writhing Pain"))
        assert.are.equal(1, #banish_calls, "the PHYSICAL card must follow the logical one to the banish slot")
        assert.are.equal("player1", banish_calls[1].player_key)
        assert.are.equal("Writhing Pain", banish_calls[1].card_name)
    end)

    it("fires on_spell_played_from_discard so Molech's Augury can see it", function()
        seed({ "Writhing Pain" })
        local seen = {}
        Events.on("on_spell_played_from_discard", function(data)
            table.insert(seen, data)
        end, { source_id = "spec:runefold_augury" })

        Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].player_key)
        assert.are.equal("Writhing Pain", seen[1].card_name)
    end)

    -- =====================================================
    -- 5. channel_played is NOT restored
    -- =====================================================

    it("does NOT restore channel_played -- one channel per activation, either source", function()
        seed({ "Writhing Pain" })
        assert.is_false(State.current_activation.channel_played)

        Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        assert.is_true(
            State.current_activation.channel_played,
            "a Runefold channel consumes the activation's channel, same as one cast from hand"
        )
    end)

    -- =====================================================
    -- 6. The rank filter
    -- =====================================================

    -- Unmake carried NO rank when these two were written; since the S35
    -- rank truthing it reads rank "unique", so the pair now exercises the
    -- UNIQUE-RANK exclusion arm of "basic or elite" (and no spell row is
    -- rank-less any more -- the rank-less class these titles used to name
    -- is empty by data).
    it("does not offer a unique-rank spell (Unmake, rank 'unique' since S35)", function()
        seed({ "Twin Flames", "Unmake" })

        local offered = Legacies.get_runefold_spells("player1")

        assert.are.equal(1, #offered, "only the basic/elite card is a legal Runefold pick")
        assert.are.equal("Twin Flames", offered[1])
    end)

    it("refuses a unique-rank spell even when named directly", function()
        seed({ "Unmake" })

        local result = Legacies.play_runefold_spell("player1", "Unmake", { "rune_enemy" })

        assert.is_false(result.valid)
        assert.are.equal(1, count_in(State.players.player1.discard, "Unmake"))
        assert.are.equal(20, State.players.player1.echo)
    end)

    it("offers elite as well as basic, and skips non-spells", function()
        seed({ "Writhing Pain", "Twin Flames", "Runefold Gauntlet" })

        local offered = Legacies.get_runefold_spells("player1")

        assert.are.equal(2, #offered)
        assert.are.equal(0, count_in(offered, "Runefold Gauntlet"))
    end)

    -- =====================================================
    -- 7. The UI half: the engineLegacies panel
    -- =====================================================

    it("surfaces an engineLegacies button during action_choose_action", function()
        seed({ "Twin Flames" })
        Phases._prompt_action()
        UI_Decision.show(State.pending_decision)

        assert.are.equal("action_choose_action", State.pending_decision.type)
        local legacies = State.pending_decision.context.available_legacies
        assert.is_table(legacies)
        assert.are.equal(1, #legacies, "Runefold Acquisition must have a seat-reachable button")
        assert.are.equal("runefold", legacies[1].kind)
        assert.are.equal("true", last_attr("engineLegacies", "active"), "and the panel must actually paint")
    end)

    it("hides the engineLegacies panel when no discard spell is playable", function()
        seed({})
        Phases._prompt_action()
        UI_Decision.show(State.pending_decision)

        assert.are.equal(0, #State.pending_decision.context.available_legacies)
        assert.are.equal("false", last_attr("engineLegacies", "active"))
    end)

    it("onLegacyBtn1Click raises the runefold picker", function()
        seed({ "Twin Flames" })
        Phases._prompt_action()
        UI_Decision.show(State.pending_decision)
        UI_Decision._toggle_legacy_panel()

        onLegacyBtn1Click(nil)

        assert.is_table(State.pending_decision)
        assert.are.equal("runefold_pick", State.pending_decision.type)
        assert.are.equal("player1", State.pending_decision.player_key)
    end)

    -- =====================================================
    -- 8. The picker PAGINATES -- a truncated legal choice is a bug
    -- =====================================================

    it("makes every one of 8 legal choices reachable through the paginating panel", function()
        local eight = {
            "Twin Flames",
            "Writhing Pain",
            "Shatter",
            "Healing Light",
            "Barter",
            "Convoke",
            "Mind Harvest",
            "Telekinesis",
        }
        seed(eight)
        Phases._prompt_runefold_pick("rune_caster")
        UI_Decision.show(State.pending_decision)

        assert.are.equal(8, #State.pending_decision.context.entries)
        assert.are.equal(
            "false",
            last_attr("engineDiscardPick", "active") or "false",
            "the discard picker truncates at 6 -- G4 says use the paginating panel"
        )
        local more = last_attr("engineSwiftReactionBtn6", "text")
        assert.is_truthy(
            more and string.find(more, "More", 1, true),
            "with 8 entries the last slot must become the More control, not an 8th truncated-away card"
        )

        -- Walk every page via the More control on the last slot and collect
        -- what a player could actually click.
        local reachable = {}
        for _ = 1, 3 do
            for slot = 1, 5 do
                local label = last_attr("engineSwiftReactionBtn" .. slot, "text")
                if label and label ~= "" then
                    reachable[label] = true
                end
            end
            onSwiftReactionBtn6Click(nil)
        end

        for _, name in ipairs(eight) do
            local found = false
            for label in pairs(reachable) do
                if string.find(label, name, 1, true) then
                    found = true
                end
            end
            assert.is_true(found, name .. " must be reachable in the picker")
        end
    end)

    it("offers no channel once one has been played, so the picker cannot open dead", function()
        seed({ "Twin Flames", "Writhing Pain" })
        State.current_activation.channel_played = true

        assert.are.equal(
            0,
            #Legacies.get_available_actions("rune_caster"),
            "the button must not paint when every reachable card would be refused"
        )

        Phases._prompt_runefold_pick("rune_caster")
        assert.are.equal(
            "action_choose_action",
            State.pending_decision.type,
            "an empty picker hands straight back to the action prompt"
        )
    end)

    -- =====================================================
    -- 9. Cancelling loses nothing
    -- =====================================================

    it("declining the picker spends nothing and returns to the action prompt", function()
        seed({ "Twin Flames" })
        Phases._prompt_runefold_pick("rune_caster")

        State.resolve_decision("decline")

        assert.are.equal(20, State.players.player1.echo)
        assert.are.equal(1, count_in(State.players.player1.discard, "Twin Flames"))
        assert.are.equal(0, count_in(State.players.player1.hand, "Twin Flames"))
        assert.are.equal(0, #State.players.player1.banish)
        assert.are.equal("action_choose_action", State.pending_decision.type)
    end)

    it("cancelling the TARGET step after picking a card also loses nothing", function()
        seed({ "Twin Flames" })
        Phases._prompt_runefold_pick("rune_caster")
        State.resolve_decision({ card_name = "Twin Flames" })

        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        State.resolve_decision("cancel")

        assert.are.equal(20, State.players.player1.echo, "no echo may be spent before the cast commits")
        assert.are.equal(1, count_in(State.players.player1.discard, "Twin Flames"))
        assert.are.equal(0, count_in(State.players.player1.hand, "Twin Flames"))
        assert.are.equal(0, #banish_calls)
        assert.are.equal("action_choose_action", State.pending_decision.type)
    end)

    it("picking then targeting drives the whole cast from the seat", function()
        seed({ "Twin Flames" }, 10)
        Phases._prompt_runefold_pick("rune_caster")
        State.resolve_decision({ card_name = "Twin Flames" })
        State.resolve_decision({ targets = { "rune_enemy" } })

        assert.are.equal(7, State.players.player1.echo, "Twin Flames costs 2, Runefold makes it 3")
        assert.are.equal(1, count_in(State.players.player1.banish, "Twin Flames"))
        assert.are.equal(1, #banish_calls)
    end)
end)

-- =========================================================
-- S28 Stage E fix round -- the reviewer's findings
-- =========================================================

describe("S28 E fix round -- Runefold Acquisition", function()
    local banish_calls

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        _G.UI.setAttribute = function() end

        banish_calls = {}
        Bridge.move_card_from_discard_to_banish = function(pk, card_name)
            table.insert(banish_calls, { player_key = pk, card_name = card_name })
            return true
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---Every copy of `name` player1 can still account for.
    local function copies(name)
        local p = State.players.player1
        return count_in(p.hand, name) + count_in(p.discard, name) + count_in(p.banish, name)
    end

    local function seed(discard, echo)
        Legacies.register("player1", "Runefold Acquisition")
        local caster = State.add_test_unit({
            unit_id = "rune_caster",
            owner = "player1",
            position = { 0, 1, 0 },
            max_health = 10,
        })
        State.add_test_unit({
            unit_id = "rune_enemy",
            owner = "player2",
            position = { 4, 1, 0 },
            max_health = 10,
        })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation(caster)
        for _, c in ipairs(discard or {}) do
            table.insert(State.players.player1.discard, c)
        end
        State.players.player1.echo = echo or 20
        State.players.player2.echo = 20
        return caster
    end

    -- =====================================================
    -- BLOCKER: _banish() destroyed a card
    -- =====================================================

    it("conserves the card total across a committed cast, with a duplicate in hand", function()
        seed({ "Writhing Pain" }, 10)
        -- Basic spells allow 3 copies (docs/reference/game_rules.md), so a
        -- second copy sitting in hand while the discard copy is Runefolded is
        -- an ordinary position, not a contrived one.
        table.insert(State.players.player1.hand, "Writhing Pain")
        assert.are.equal(2, copies("Writhing Pain"))

        local result = Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        assert.is_true(result.valid)
        assert.are.equal(2, copies("Writhing Pain"), "THE BLOCKER: two cards in, one out -- _banish ate the hand copy")
        assert.are.equal(1, count_in(State.players.player1.hand, "Writhing Pain"), "the hand copy is untouched")
        assert.are.equal(1, count_in(State.players.player1.banish, "Writhing Pain"))
        assert.are.equal(0, count_in(State.players.player1.discard, "Writhing Pain"))
        assert.are.equal(1, #banish_calls)
    end)

    -- =====================================================
    -- The countered-cast ruling
    -- =====================================================

    it("does NOT banish a COUNTERED cast -- it resolved none of its effects", function()
        seed({ "Twin Flames" }, 10)
        table.insert(State.players.player2.hand, "Runefold Ward")
        State.players.player2.echo = 10

        local window = nil
        State._on_pending_decision = function(d)
            if d.type == "swift_reaction" then
                window = d
            end
        end

        local result = Legacies.play_runefold_spell("player1", "Twin Flames", { "rune_enemy" })
        assert.is_nil(result, "the cast suspends on the live counter window")
        assert.is_table(window)

        window.callback({ card_name = "Runefold Ward" })

        assert.are.equal(
            0,
            count_in(State.players.player1.banish, "Twin Flames"),
            "after resolving its effects, banish that spell -- a countered spell resolves none"
        )
        assert.are.equal(0, #banish_calls, "and the physical card must not move to the banish slot either")
        assert.are.equal(1, count_in(State.players.player1.discard, "Twin Flames"), "it comes to rest in the discard")
        assert.are.equal(7, State.players.player1.echo, "the echo is still spent -- the spell WAS played")
    end)

    it("still banishes an UNCOUNTERED cast through the same live window", function()
        seed({ "Twin Flames" }, 10)
        table.insert(State.players.player2.hand, "Runefold Ward")
        State.players.player2.echo = 10

        local window = nil
        State._on_pending_decision = function(d)
            if d.type == "swift_reaction" then
                window = d
            end
        end

        Legacies.play_runefold_spell("player1", "Twin Flames", { "rune_enemy" })
        window.callback(nil) -- the opponent declines

        assert.are.equal(1, count_in(State.players.player1.banish, "Twin Flames"))
        assert.are.equal(1, #banish_calls)
    end)

    it("play_spell reports cancelled on the result so a caller can tell the two apart", function()
        seed({}, 10)
        table.insert(State.players.player1.hand, "Twin Flames")
        table.insert(State.players.player2.hand, "Runefold Ward")
        State.players.player2.echo = 10

        local window = nil
        State._on_pending_decision = function(d)
            if d.type == "swift_reaction" then
                window = d
            end
        end

        local seen = nil
        Spells.play_spell("player1", "Twin Flames", { "rune_enemy" }, function(r)
            seen = r
        end)
        window.callback({ card_name = "Runefold Ward" })

        assert.is_table(seen)
        assert.is_true(seen.valid, "a countered cast is still a legal play, not a refusal")
        assert.is_true(seen.cancelled, "and it must say so")
    end)

    it("play_spell reports cancelled=false on an ordinary resolved cast", function()
        seed({}, 10)
        table.insert(State.players.player1.hand, "Writhing Pain")

        local seen = nil
        Spells.play_spell("player1", "Writhing Pain", { "rune_enemy" }, function(r)
            seen = r
        end)

        assert.is_table(seen)
        assert.is_true(seen.valid)
        assert.is_false(seen.cancelled)
    end)

    -- =====================================================
    -- A throw inside play_spell must not strand the cast
    -- =====================================================

    it("a throwing on_spell_played handler leaves nothing spent, moved or flagged", function()
        seed({ "Writhing Pain" }, 10)
        Events.on("on_spell_played", function()
            error("beacon: handler exploded")
        end, { source_id = "spec:runefold_throw" })

        local completed = {}
        local result = Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" }, function(r)
            table.insert(completed, r)
        end)

        assert.is_table(result, "the throw must not unwind past play_runefold_spell")
        assert.is_false(result.valid)
        assert.are.equal(1, #completed, "on_complete still runs exactly once")
        assert.are.equal(10, State.players.player1.echo, "the surcharge is refunded")
        assert.are.equal(1, count_in(State.players.player1.discard, "Writhing Pain"))
        assert.are.equal(0, count_in(State.players.player1.hand, "Writhing Pain"))
        assert.are.equal(0, #State.players.player1.banish)
        assert.is_nil(State.current_activation._free_next_spell, "the free-cast flag must not stay up")
    end)

    it("a throwing on_card_discarded handler does not DUPLICATE the card", function()
        seed({ "Writhing Pain" }, 10)
        Events.on("on_card_discarded", function()
            error("beacon: discard handler exploded")
        end, { source_id = "spec:runefold_discard_throw" })

        local result = Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        assert.is_table(result)
        assert.is_false(result.valid)
        assert.are.equal(
            1,
            copies("Writhing Pain"),
            "the cast tail already moved it hand -> discard; a blind re-insert makes two"
        )
        assert.is_nil(State.current_activation._free_next_spell)
    end)

    -- =====================================================
    -- Coverage the reviewer proved absent by mutation
    -- =====================================================

    it("restores the card and the echo when play_spell refuses AFTER the gate passed", function()
        seed({ "Writhing Pain" }, 10)
        -- The gate PASSES: channel_played is false when can_play_runefold
        -- probes. This handler then closes the channel window from inside the
        -- surcharge deduction, so the real refusal happens inside
        -- Spells.play_spell and `_restore` is the only thing that can put the
        -- position back.
        Events.on("on_echo_spent", function()
            if State.current_activation then
                State.current_activation.channel_played = true
            end
        end, { source_id = "spec:runefold_slam" })

        local result = Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        assert.is_false(result.valid)
        assert.are.equal(10, State.players.player1.echo, "_restore refunds the surcharge")
        assert.are.equal(1, count_in(State.players.player1.discard, "Writhing Pain"), "_restore returns the card")
        assert.are.equal(0, count_in(State.players.player1.hand, "Writhing Pain"))
        assert.are.equal(0, #State.players.player1.banish)
    end)

    it("the completion tail is one-shot -- a second callback runs none of it again", function()
        seed({ "Writhing Pain" }, 10)
        -- #banish and #banish_calls ALONE do not pin this: `_banish` now bails
        -- when the card is no longer in the discard, so it is idempotent on its
        -- own and a second tail run leaves both at 1 even with `tail_ran`
        -- deleted (measured). The observables that actually separate the two
        -- are the ones with no such guard -- the Molech's Augury event and the
        -- caller's own completion.
        local augury = 0
        Events.on("on_spell_played_from_discard", function()
            augury = augury + 1
        end, { source_id = "spec:runefold_oneshot_augury" })

        local completed = 0
        local captured = nil
        local real = Spells.play_spell
        Spells.play_spell = function(pk, name, targets, callback)
            captured = callback
            return real(pk, name, targets, callback)
        end

        Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" }, function()
            completed = completed + 1
        end)
        Spells.play_spell = real

        assert.are.equal("function", type(captured))
        captured({ valid = true })

        assert.are.equal(1, count_in(State.players.player1.banish, "Writhing Pain"), "the tail must not run twice")
        assert.are.equal(1, #banish_calls)
        assert.are.equal(1, augury, "a second tail run would re-trigger Molech's Augury")
        assert.are.equal(1, completed, "and re-enter the caller's continuation")
    end)

    it("hands an OUTER free-cast grant back rather than blanket-clearing it", function()
        seed({ "Writhing Pain" }, 10)
        -- Scoped to the OTHER player on purpose: a "player1" grant would zero
        -- Spells.get_echo_cost and mis-price the surcharge (see the warning on
        -- `_runefold_cost`), which is a different bug from the one under test.
        State.current_activation._free_next_spell = "player2"

        Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        assert.are.equal(
            "player2",
            State.current_activation._free_next_spell,
            "a blanket clear would eat an outer grant; the saved value must come back"
        )
        assert.are.equal(7, State.players.player1.echo, "and the other player grant does not discount this cast")
    end)

    it("drops the undo point once the cast commits", function()
        seed({ "Writhing Pain" }, 10)

        Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        assert.is_false(
            State.undo_available,
            "play_spell snapshot is of the surcharge-paid, card-in-hand intermediate no player can reach"
        )
        assert.is_nil(State.undo_snapshot)
    end)

    it("prices the surcharge on top of a discount, not on top of the printed cost", function()
        seed({ "Writhing Pain" }, 10)
        State.current_activation.spell_focus_active = true

        local result = Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        assert.is_true(result.valid)
        assert.are.equal(8, State.players.player1.echo, "Writhing Pain 2, Spell Focus -1, Runefold +1 => 2 charged")
    end)
end)

-- =========================================================
-- S28 Wave 3 -- the guards an INDEPENDENT verifier proved unfenced.
--
-- Each `it` below was written against a mutation that the Wave 3 verifier ran
-- and watched pass: revert the guard, run busted, suite stays green. Every one
-- of them was reverted-and-confirmed-RED here before being restored.
-- =========================================================

describe("S28 Wave 3 -- Runefold regression pins", function()
    local banish_calls

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        _G.UI.setAttribute = function() end

        banish_calls = {}
        Bridge.move_card_from_discard_to_banish = function(pk, card_name)
            table.insert(banish_calls, { player_key = pk, card_name = card_name })
            return true
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---Every copy of `name` player1 can still account for, across all four piles.
    local function copies(name)
        local p = State.players.player1
        return count_in(p.hand, name) + count_in(p.discard, name) + count_in(p.banish, name) + count_in(p.deck, name)
    end

    local function seed(discard, echo)
        Legacies.register("player1", "Runefold Acquisition")
        local caster = State.add_test_unit({
            unit_id = "rune_caster",
            owner = "player1",
            position = { 0, 1, 0 },
            max_health = 10,
        })
        State.add_test_unit({
            unit_id = "rune_enemy",
            owner = "player2",
            position = { 4, 1, 0 },
            max_health = 10,
        })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation(caster)
        for _, c in ipairs(discard or {}) do
            table.insert(State.players.player1.discard, c)
        end
        State.players.player1.echo = echo or 20
        State.players.player2.echo = 20
        return caster
    end

    ---Arm player2 with the game's counter-swift and capture the window it is
    ---offered in.
    local function arm_counter()
        table.insert(State.players.player2.hand, "Runefold Ward")
        State.players.player2.echo = 10
        local captured = {}
        State._on_pending_decision = function(d)
            if d.type == "swift_reaction" then
                captured.window = d
            end
        end
        return captured
    end

    -- 🔴 S32 STAGE D: THE ELITE-SWIFT PROBE IS Somber Surrender, NOT Seize the
    -- Initiative.
    --
    -- Seize the Initiative is reaction-only (`first_activator_declared`), and
    -- after Stage D two separate rules now refuse it here: `can_play_spell`
    -- rejects a reaction-only swift outside its window, and Runefold
    -- Acquisition no longer lists one at all (a reaction has nothing to react to
    -- on your own turn). Left in place these four tests would have gone green
    -- against a cast that never happened -- including the two that assert an
    -- ABSENCE of banishing, which is precisely the pin this section exists for.
    --
    -- Somber Surrender is the same shape on every axis these tests use: swift,
    -- ELITE, 3 echo (so the Runefold surcharge arithmetic below is unchanged at
    -- 4), and `sacrifice_heal` HAS a `_swift_resolvers` entry -- which is the
    -- property that makes the cast take the monkey-patched branch rather than
    -- the channel emitter, and the whole reason this section exists.
    local ELITE_SWIFT = "Somber Surrender"

    local function assert_elite_swift_probe()
        local card = CARD_DB[ELITE_SWIFT]
        local def = Spells.DEFINITIONS[ELITE_SWIFT]
        assert.is_not_nil(card)
        assert.are.equal("swift", card.card_type)
        assert.are.equal("elite", card.rank, "Runefold only reaches basic and elite")
        assert.are.equal(3, card.echo_cost, "the surcharge arithmetic below assumes 3 + 1")
        assert.is_nil(def.timing, ELITE_SWIFT .. " must be castable proactively")
        assert.is_not_nil(
            SpellsSwift._swift_resolvers[def.effect],
            "the probe must take the MONKEY-PATCHED swift branch, or this section tests nothing"
        )
    end

    -- =====================================================
    -- 1. THE SWIFT PATH REPORTS `cancelled` (the S28 Wave 3 one-liner)
    --
    -- `SpellsSwift._register_resolvers` MONKEY-PATCHES `Spells.play_spell` and
    -- diverts every card with a `_swift_resolvers` entry away from the channel
    -- emitter that S28 taught to carry `cancelled`. The swift branch builds its
    -- own `sync_result`, and it reported a bare `{ valid = true }` -- so a
    -- countered swift was indistinguishable from a resolved one, and Runefold
    -- Acquisition banished all 20 Runefold-eligible elite swifts after they had
    -- been countered, against its printed "after RESOLVING its effects".
    -- =====================================================

    it("reports cancelled=true from the SWIFT branch of play_spell, not just the channel one", function()
        assert_elite_swift_probe()
        seed({}, 10)
        table.insert(State.players.player1.hand, ELITE_SWIFT)
        local counter = arm_counter()

        local seen = nil
        Spells.play_spell("player1", ELITE_SWIFT, {}, function(r)
            seen = r
        end)
        assert.is_table(counter.window, "precondition: player2 is offered the counter window")
        counter.window.callback({ card_name = "Runefold Ward" })

        assert.is_table(seen)
        assert.is_true(seen.valid, "a countered cast is still a legal play, not a refusal")
        assert.is_true(seen.cancelled, "the swift branch built its own result and dropped the flag")
    end)

    it("reports cancelled=false from the SWIFT branch when nobody answers", function()
        assert_elite_swift_probe()
        seed({}, 10)
        table.insert(State.players.player1.hand, ELITE_SWIFT)

        local seen = nil
        Spells.play_spell("player1", ELITE_SWIFT, {}, function(r)
            seen = r
        end)

        assert.is_table(seen)
        assert.is_true(seen.valid)
        assert.is_false(seen.cancelled, "`cancelled` must be present and false, never absent")
    end)

    it("does NOT banish a countered SWIFT Runefold -- 20 elite swifts were being eaten", function()
        assert_elite_swift_probe()
        -- The probe: elite, swift, 3 echo -> 4 through Runefold, and its effect
        -- has a `_swift_resolvers` entry, so this cast takes
        -- the monkey-patched branch rather than the channel emitter.
        seed({ ELITE_SWIFT }, 10)
        local counter = arm_counter()

        local result = Legacies.play_runefold_spell("player1", ELITE_SWIFT, {})
        assert.is_nil(result, "the cast suspends on the live counter window")
        assert.is_table(counter.window)
        counter.window.callback({ card_name = "Runefold Ward" })

        assert.are.equal(
            0,
            count_in(State.players.player1.banish, ELITE_SWIFT),
            "a countered swift resolves none of its effects, so it is not banished"
        )
        assert.are.equal(0, #banish_calls, "and the physical card must not move to the banish slot either")
        assert.are.equal(1, count_in(State.players.player1.discard, ELITE_SWIFT), "it comes to rest in the discard")
        assert.are.equal(6, State.players.player1.echo, "the echo is still spent -- the spell WAS played")
    end)

    it("still banishes an UNCOUNTERED swift Runefold, so the pin above is not vacuous", function()
        assert_elite_swift_probe()
        seed({ ELITE_SWIFT }, 10)
        local counter = arm_counter()

        Legacies.play_runefold_spell("player1", ELITE_SWIFT, {})
        assert.is_table(counter.window)
        counter.window.callback(nil) -- the opponent declines

        assert.are.equal(1, count_in(State.players.player1.banish, ELITE_SWIFT))
        assert.are.equal(1, #banish_calls)
        assert.are.equal(0, count_in(State.players.player1.discard, ELITE_SWIFT))
    end)

    -- =====================================================
    -- 2. L10 -- `_banish` must not MANUFACTURE a banish entry
    --
    -- The cast's own tail moves the card hand -> discard and fires
    -- `on_card_discarded` BEFORE the caller's callback (spells.lua's
    -- `post_resolved`, and the swift twin in spells_swift.lua). A handler on
    -- that event is free to move the card somewhere else. `_banish` then finds
    -- nothing in the discard, and without its `if not removed` gate it inserts
    -- into `banish` anyway: one card in, two out.
    -- =====================================================

    it("does not manufacture a banish entry for a card a handler moved out of the discard", function()
        seed({ "Writhing Pain" }, 10)
        Events.on("on_card_discarded", function(data)
            if data.card_name ~= "Writhing Pain" then
                return
            end
            local d = State.players.player1.discard
            for i = #d, 1, -1 do
                if d[i] == "Writhing Pain" then
                    table.remove(d, i)
                    table.insert(State.players.player1.deck, "Writhing Pain")
                    break
                end
            end
        end, { source_id = "spec:runefold_recycler" })

        local result = Legacies.play_runefold_spell("player1", "Writhing Pain", { "rune_enemy" })

        assert.is_true(result.valid)
        assert.are.equal(1, copies("Writhing Pain"), "one card in, one card out -- _banish must not conjure a copy")
        assert.are.equal(1, count_in(State.players.player1.deck, "Writhing Pain"), "the handler's move stands")
        assert.are.equal(0, #State.players.player1.banish, "nothing came out of the discard, so nothing banishes")
        assert.are.equal(0, #banish_calls, "and the PHYSICAL mirror must not fire for a card that never moved")
    end)

    -- =====================================================
    -- 3. L12 -- Molech's Augury must not trigger off a COUNTERED cast
    --
    -- "After you RESOLVE a spell played from your discard pile" -- the same
    -- ruling that keeps a countered spell out of the banish keeps the event
    -- from firing. The existing countered-cast spec asserts only the piles, so
    -- hoisting this `Events.fire` out of the `if not cancelled` arm was green.
    -- =====================================================

    it("fires no on_spell_played_from_discard for a COUNTERED cast", function()
        seed({ "Twin Flames" }, 10)
        local counter = arm_counter()
        local augury = 0
        Events.on("on_spell_played_from_discard", function()
            augury = augury + 1
        end, { source_id = "spec:runefold_augury_cancelled" })

        Legacies.play_runefold_spell("player1", "Twin Flames", { "rune_enemy" })
        assert.is_table(counter.window)
        counter.window.callback({ card_name = "Runefold Ward" })

        assert.are.equal(0, augury, "Molech's Augury reads 'after you RESOLVE'; a countered spell resolves nothing")
    end)

    it("still fires it for an UNCOUNTERED cast through the same live window", function()
        seed({ "Twin Flames" }, 10)
        local counter = arm_counter()
        local augury = 0
        Events.on("on_spell_played_from_discard", function()
            augury = augury + 1
        end, { source_id = "spec:runefold_augury_resolved" })

        Legacies.play_runefold_spell("player1", "Twin Flames", { "rune_enemy" })
        counter.window.callback(nil)

        assert.are.equal(1, augury)
    end)

    -- =====================================================
    -- 4. L13 -- the free-cast hand-back is scoped to the activation that
    --           opened the cast
    --
    -- `Actions.begin_sub_activation` (Last Wail, Entrap the Mind) swaps
    -- `State.current_activation` for a fresh table and parks the original in
    -- `Actions._saved_activation`. A Runefold cast suspended on a counter
    -- window can therefore have its tail run against an activation it does not
    -- own.
    --
    -- WHAT THIS PINS, precisely. The `State.current_activation == act` identity
    -- test is the house convention (legacies.lua:872 and :3742, spells.lua:2628
    -- all carry the same guard around the same flag). The FIRST assertion is
    -- the property that matters and is unarguable: the tail must not write
    -- through to whatever activation happens to be current. The SECOND pins the
    -- guard exactly as written -- and see the handoff note: because
    -- `end_sub_activation` restores `act`, "leave the stale table alone" means
    -- the caster's own free-cast grant is still up when their activation
    -- resumes. Restoring it unconditionally would be safer. The assertion is
    -- here so the line cannot change silently, not because the behaviour it
    -- records is settled.
    -- =====================================================

    it("does not hand the free-cast flag back through a SWAPPED-IN activation", function()
        seed({ "Twin Flames" }, 10)
        local act = State.current_activation
        local counter = arm_counter()

        Legacies.play_runefold_spell("player1", "Twin Flames", { "rune_enemy" })
        assert.is_table(counter.window)
        assert.are.equal("player1", act._free_next_spell, "precondition: the scoped grant is up while suspended")

        assert.is_true(Actions.begin_sub_activation("rune_enemy", 1))
        local sub = State.current_activation
        assert.are_not.equal(act, sub, "precondition: the cast's activation is no longer the current one")
        sub._free_next_spell = "player2"

        counter.window.callback({ card_name = "Runefold Ward" })

        assert.are.equal(
            "player2",
            sub._free_next_spell,
            "the tail must not reach into an activation the cast never opened"
        )
        assert.are.equal("player1", act._free_next_spell, "nor write to the suspended one while it is not current")
    end)

    it("DOES hand it back when the same activation is still current", function()
        seed({ "Twin Flames" }, 10)
        local act = State.current_activation
        local counter = arm_counter()

        Legacies.play_runefold_spell("player1", "Twin Flames", { "rune_enemy" })
        counter.window.callback({ card_name = "Runefold Ward" })

        assert.is_nil(act._free_next_spell, "the ordinary path still restores the saved value")
    end)
end)
