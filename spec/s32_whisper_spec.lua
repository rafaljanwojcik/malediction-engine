-- S32 fix round: the private notice must never be able to strand a window.
--
-- 🔴 THE BLOCKER, FOUND BY DRIVING THE REAL GAME AND NOT BY ANY TEST.
-- `broadcastToColor` THROWS in TTS -- "Player Blue does not exist" -- whenever
-- NOBODY IS SEATED at the colour it is handed. In hot-seat play, which is this
-- mod's normal mode, the responder's chair is empty most of the time: the single
-- human is moved between Red and Blue by `Bridge.switch_seat_for_player`, so
-- whichever seat is not currently acting is unoccupied.
--
-- MEASURED LIVE, S32: with player2's reaction prompts switched off, killing a
-- player1 unit reached the suppression notice, `broadcastToColor` threw, and the
-- throw propagated out of `check_timing_window` -- which is called from
-- `Combat.process_defeat`'s `_finalize_defeat`, OUTSIDE the continuation drain's
-- pcall. The defeat stopped dead: the victim sat on the board at 0 HP with
-- `_defeating = true`, its card never reached the discard, no mastery was
-- awarded, and no decision was pending. A hard freeze, from a courtesy message.
--
-- TWO THINGS ARE WRONG AND BOTH ARE FIXED HERE.
--  1. A chat message must never be able to strand a game flow. `Bridge.whisper`
--     swallows its own failures end to end, exactly as `Bridge.refresh_hot_seat`
--     already does and for the same reason.
--  2. The message still has to REACH someone. Dropping it silently when the
--     responder's colour is empty would make the feature invisible in hot-seat,
--     which is the mode it is normally played in. In hot seat there is one human
--     and no hidden information between the two seats, so the public channel IS
--     the private one. Online with nobody in that chair there is genuinely nobody
--     to tell, and the OPPONENT must not be told -- the message names a card in
--     the responder's hand.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("actions")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("effects.legacies")
require("phases")
require("terrain")
require("endgame")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S32 the private notice cannot strand a window", function()
    local said
    local whispers

    ---Install a Player table where exactly `seated_colors` are occupied, and a
    ---`broadcastToColor` that THROWS for any other colour -- which is what TTS
    ---itself does.
    ---@param seated_colors string[]
    local function seat(seated_colors)
        local set = {}
        for _, c in ipairs(seated_colors) do
            set[c] = true
        end
        local players = {}
        for _, c in ipairs({ "Red", "Blue", "White", "Green", "Grey" }) do
            players[c] = { color = c, seated = set[c] == true }
        end
        _G.Player = players
        _G.getSeatedPlayers = function()
            return seated_colors
        end
        _G.broadcastToColor = function(msg, color, tint)
            if not set[color] then
                error("Error in BroadcastToColor: Player " .. tostring(color) .. " does not exist.")
            end
            table.insert(whispers, { msg = msg, color = color, tint = tint })
        end
    end

    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_guid = "card_" .. uid,
            card_name = opts.card_name or uid,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.health or 20,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = opts.max_health or 20 },
            skills = {},
        }
        return uid
    end

    local function said_anything_about(needle)
        for _, m in ipairs(said) do
            if type(m) == "string" and m:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Terrain.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        State.current_phase = "action"
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        said = {}
        whispers = {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        Bridge.return_standee_to_origin = function()
            return true
        end
        Bridge.move_card_to_discard = function()
            return true
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- =====================================================================
    -- Bridge.whisper
    -- =====================================================================

    describe("Bridge.whisper", function()
        it("reaches the seat privately when a human is sitting there", function()
            seat({ "Red", "Blue" })
            State.set_hot_seat(false)
            assert.is_true(Bridge.whisper("player2", "a secret"))
            assert.are.equal(1, #whispers)
            assert.are.equal("Blue", whispers[1].color)
            assert.are.equal(0, #said, "and never to the public chat")
        end)

        it("falls back to the public chat in HOT SEAT when that chair is empty", function()
            -- The normal case in this mod: Bridge.switch_seat_for_player moves
            -- the single human, so the seat that is not acting is unoccupied.
            -- With one human there is no hidden information between the seats.
            seat({ "Red" })
            State.set_hot_seat(true)
            assert.is_true(Bridge.whisper("player2", "a secret"))
            assert.are.equal(0, #whispers, "there is no Blue player to whisper to")
            assert.is_true(said_anything_about("a secret"), "but the one human must still be told")
        end)

        it("does not even ATTEMPT a broadcast at an empty chair", function()
            -- ⚠️ THE SEATED CHECK IS A FAST PATH, NOT THE GUARANTEE, and this is
            -- the assertion that says which. Mutation testing showed that
            -- deleting `seat.seated` changed no outcome at all -- the pcall below
            -- it catches the throw and the fallback runs anyway -- so without
            -- this test the check reads as load-bearing when it is not. What it
            -- buys is that the engine does not rely on TTS throwing to decide who
            -- is at the table, which is what makes the live "0 private attempts,
            -- 1 public" measurement true rather than incidental.
            seat({ "Red" })
            State.set_hot_seat(true)
            local attempts = 0
            local throwing = _G.broadcastToColor
            _G.broadcastToColor = function(...)
                attempts = attempts + 1
                return throwing(...)
            end
            Bridge.whisper("player2", "a secret")
            assert.are.equal(0, attempts, "an unoccupied colour is never handed to broadcastToColor")
        end)

        it("says NOTHING online when that chair is empty", function()
            -- There is genuinely nobody to tell, and the opponent must not be
            -- told: the message names a card in the responder's hand.
            seat({ "Red" })
            State.set_hot_seat(false)
            assert.is_false(Bridge.whisper("player2", "a secret"))
            assert.are.equal(0, #whispers)
            assert.are.equal(0, #said, "the opponent must not learn what was in that hand")
        end)

        it("swallows a throw from broadcastToColor rather than propagating it", function()
            -- Belt and braces ON TOP of the seated check: a chat message must
            -- never be able to unwind a game flow, whatever TTS does with it.
            -- The seated check alone is not enough -- a stale Player wrapper can
            -- report `seated` and still throw.
            seat({ "Blue" })
            _G.broadcastToColor = function()
                error("simulated CLR fault")
            end
            State.set_hot_seat(false)
            assert.is_false(Bridge.whisper("player2", "a secret"), "online, a failed whisper reports failure")
            assert.are.equal(0, #said, "and does not leak to the table as a consolation")

            -- In hot seat the same throw falls through to the public chat, which
            -- there is the private one.
            State.set_hot_seat(true)
            assert.is_true(Bridge.whisper("player2", "a secret"))
            assert.is_true(said_anything_about("a secret"))
        end)

        it("is inert for an unknown seat", function()
            seat({ "Red", "Blue" })
            assert.is_false(Bridge.whisper("player9", "a secret"))
            assert.is_false(Bridge.whisper(nil, "a secret"))
            assert.are.equal(0, #whispers)
        end)
    end)

    -- =====================================================================
    -- The window that the throw used to strand
    -- =====================================================================

    describe("the suppressed-window notice", function()
        ---A player1 unit about to die, with a live Back for More in player2's
        ---hand and their reaction prompts switched OFF.
        local function seed_suppressed_defeat()
            local victim = make_unit("v1", "player1", { health = 1, card_name = "Shieldbearer" })
            make_unit("k1", "player2")
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = { "Dead-at-Arms" }
            State.players.player2.echo = 10
            State.players.player2.swift_prompts = false
            return victim
        end

        it("completes the defeat even though nobody is seated at the responder's colour", function()
            -- 🔴 THE REGRESSION PIN. Before the fix `broadcastToColor` threw out
            -- of check_timing_window, which is called from _finalize_defeat
            -- OUTSIDE the continuation drain's pcall -- so process_defeat
            -- unwound and the victim was left on the board at 0 HP with
            -- `_defeating = true` and nothing pending. Measured live in TTS.
            seat({ "Red" })
            State.set_hot_seat(true)
            local victim = seed_suppressed_defeat()

            local done = 0
            Combat.process_defeat(victim, "k1", function()
                done = done + 1
            end)

            assert.is_nil(State.units[victim], "the defeat must complete")
            assert.are.equal(1, done, "and the caller's tail must run exactly once")
            assert.is_nil(State.pending_decision, "with prompts off, nothing is asked")
            assert.are.equal(1, #State.players.player2.hand, "the reaction stays in hand")
            assert.are.equal(10, State.players.player2.echo)
        end)

        it("still tells the suppressed seat what it missed", function()
            seat({ "Red", "Blue" })
            State.set_hot_seat(false)
            local victim = seed_suppressed_defeat()

            Combat.process_defeat(victim, "k1", function() end)

            local told = false
            for _, w in ipairs(whispers) do
                if w.color == "Blue" and w.msg:find("Back for More", 1, true) then
                    told = true
                end
            end
            assert.is_true(told, "the responder must learn which reaction they missed")
            for _, w in ipairs(whispers) do
                assert.are_not.equal("Red", w.color, "and the opponent must never learn it")
            end
        end)

        it("does not stall when broadcastToColor throws for a seated colour too", function()
            seat({ "Red", "Blue" })
            State.set_hot_seat(false)
            _G.broadcastToColor = function()
                error("simulated CLR fault")
            end
            local victim = seed_suppressed_defeat()

            local done = 0
            Combat.process_defeat(victim, "k1", function()
                done = done + 1
            end)

            assert.is_nil(State.units[victim], "a failed chat line must not cost the game its defeat")
            assert.are.equal(1, done)
        end)
    end)
end)
