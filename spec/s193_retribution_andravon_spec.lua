-- S193 (online test 2026-12-05, item 4.3): Retribution reflected into
-- Andravon's Protection, driven the way a seat drives it.
--
-- The live report: Sigrith (Red) Smites Muq'Tovor (Blue) for a critical 13,
-- Blue casts Retribution from the SWIFT REACTION side panel, and Red answers
-- "ANDRAVON'S PROTECTION -- discard a card to prevent 3 of 13" from the
-- "DISCARD A CARD" card-pick panel. Sigrith must end on 18 - (13 - 3) = 8.
--
-- Every step goes through the global a seat's click calls:
--   * the Smite is APSkills.use_skill with a critical d20 (the skills panel's
--     own door), so the hit runs _apply_skill_attack_damage -> the async
--     Combat.apply_damage -> the `damage_suffered` window;
--   * Blue's cast is onSwiftReactionBtn1Click({ color = "Blue" });
--   * Red's discard is onSwiftReactionBtn1Click({ color = "Red" }) -- the
--     "DISCARD A CARD" panel is the shared card-pick panel, which IS the
--     engineSwiftReaction panel (ui.lua _show_card_pick_panel), not
--     engineDiscardPick;
--   * Red's decline is onDecisionBtn1({ color = "Red" }).
--
-- Then the three chat lines 4.3 asked for: the two resolved facts (public)
-- and the private "waiting" note to the seat whose damage is held up.

require("config")
require("cards")
require("state")
require("events")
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

describe("S193 4.3 -- Retribution into Andravon's Protection, through the seat's own clicks", function()
    local chat, told, saved_tell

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
        Combat._die_override = 20 -- a critical hit: 13 with Smite's 5
        Combat._die_override_persist = true
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end
        chat = {}
        _G.printToAll = function(msg)
            chat[#chat + 1] = tostring(msg)
        end
        told = {}
        saved_tell = Bridge.tell
        Bridge.tell = function(who, msg)
            told[#told + 1] = { who = who, msg = msg }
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

    local function said(fragment)
        for _, line in ipairs(chat) do
            if line:find(fragment, 1, true) then
                return true
            end
        end
        return false
    end

    ---The owner's board: Sigrith (Red, 18) next to Muq'Tovor (Blue, 18); Red
    ---holds Andravon's legacies and two cards, Blue holds Retribution.
    ---@param online boolean
    local function board(online)
        State.hot_seat = not online
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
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
        local result
        APSkills.use_skill(sig, "Smite", { muq }, function(r)
            result = r
        end)
        return function()
            return result
        end
    end

    ---Blue clicks Retribution on the SWIFT REACTION panel; Red's prompt is up.
    local function blue_casts_retribution()
        local d = State.pending_decision
        assert.are.equal("swift_reaction", d and d.type, "Blue's window is up after the crit")
        assert.are.equal("player2", d.player_key)
        onSwiftReactionBtn1Click({ color = "Blue" })
        d = State.pending_decision
        assert.are.equal("andravons_protection", d and d.type, "the reflected 13 waits on Red's choice")
        assert.are.equal("player1", d.player_key)
        assert.are.equal(13, d.context.damage)
        assert.are.equal(3, d.context.prevent)
    end

    for _, online in ipairs({ true, false }) do
        local mode = online and "online" or "hot seat"

        it("the discard from the card-pick panel prevents 3 of 13: Sigrith 18 -> 8 (" .. mode .. ")", function()
            local result = board(online)
            assert.are.equal(5, State.units.muq.health, "the crit landed 13")
            blue_casts_retribution()
            assert.are.equal(18, State.units.sig.health, "nothing lands before Red answers")

            onSwiftReactionBtn1Click({ color = "Red" })

            assert.is_nil(State.pending_decision, "the chain closed")
            assert.are.equal(8, State.units.sig.health, "18 - (13 - 3); 18 means the whole reflection vanished")
            assert.are.same({ "Great Shield" }, State.players.player1.hand, "the picked card left the hand")
            assert.is_true(
                State.players.player1.discard[#State.players.player1.discard] == "Healing Light",
                "and went to the discard"
            )
            assert.is_true(result() and result().valid, "the Smite's own tail ran")
        end)

        it("Decline lands the whole 13: Sigrith 18 -> 5 (" .. mode .. ")", function()
            board(online)
            blue_casts_retribution()
            onDecisionBtn1({ color = "Red" })
            assert.are.equal(5, State.units.sig.health)
            assert.are.equal(2, #State.players.player1.hand, "nothing discarded")
        end)
    end

    describe("the chat lines", function()
        it("prints the reflection and the prevention as public facts", function()
            board(true)
            blue_casts_retribution()
            assert.is_true(said("Retribution: 13 damage back to Sigrith Andravos"), table.concat(chat, "\n"))
            onSwiftReactionBtn1Click({ color = "Red" })
            assert.is_true(said("Andravon's Protection prevented 3 of 13"), table.concat(chat, "\n"))
        end)

        it("prints no prevention line on a decline", function()
            board(true)
            blue_casts_retribution()
            onDecisionBtn1({ color = "Red" })
            assert.is_false(said("Andravon's Protection prevented"), table.concat(chat, "\n"))
        end)

        it("online: tells the waiting seat privately, without naming the reaction", function()
            board(true)
            blue_casts_retribution()
            local note = nil
            for _, t in ipairs(told) do
                if t.msg:find("Waiting for", 1, true) then
                    note = t
                end
            end
            assert.is_table(note, "Blue was told the damage is waiting")
            assert.are.equal("player2", note.who, "the note goes to the seat whose damage waits")
            assert.are.equal("Waiting for Red: a reaction to the damage", note.msg)
            assert.is_nil(note.msg:find("Andravon", 1, true), "the note must not name the reaction")
            assert.is_false(said("Waiting for"), "and it never reaches the public chat")
        end)

        it("hot seat: no waiting note (one human sees the prompt)", function()
            board(false)
            blue_casts_retribution()
            for _, t in ipairs(told) do
                assert.is_nil(t.msg:find("Waiting for", 1, true), t.msg)
            end
        end)

        it("online: a bot chooser gets no waiting note (it answers at once)", function()
            State.bot_players = { player1 = true }
            State._decision_auto_resolver = nil
            -- The bot loop is not loaded here; drive the prompt by hand after
            -- checking the note was skipped at the raise.
            board(true)
            blue_casts_retribution()
            for _, t in ipairs(told) do
                assert.is_nil(t.msg:find("Waiting for", 1, true), t.msg)
            end
            State.bot_players = {}
        end)
    end)
end)
