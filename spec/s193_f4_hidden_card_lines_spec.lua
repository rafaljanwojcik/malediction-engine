-- S193 review (2026-12-05 review of 86788df), fixer F4.
--
--   R-H2  a chat line that names a card still in a hand (or a looked-at deck
--         card) goes to its owner only (Bridge.tell: printToColor online,
--         printToAll in hot seat), never to the table;
--   R-H2b the dragged card of a cast is revealed when the cast is ACCEPTED
--         (paid, Spells.pay_cast_cost), not when it is dropped;
--   NIT-4 Spells.cast_line reads `targets` only when `dispatched_targets` is
--         missing; a cast every unit target ignored says "(no effect)";
--   NIT-5 Andravon's Protection's "waiting" line is sent only when its prompt
--         is really shown (a promotion out of the queue), once.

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

describe("S193 F4 -- lines naming hidden cards, the cast reveal, the cast line", function()
    local chat, told, saved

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
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        State.hot_seat = false
        chat = {}
        _G.printToAll = function(msg)
            chat[#chat + 1] = tostring(msg)
        end
        told = {}
        saved = {
            tell = Bridge.tell,
            reveal_card = Bridge.reveal_card,
            release_spell_drop = Bridge.release_spell_drop,
            return_bid_card_to_hand = Bridge.return_bid_card_to_hand,
            show_attack_target_buttons = Bridge.show_attack_target_buttons,
            clear_unit_buttons = Bridge.clear_unit_buttons,
            pending_spell_drop = Bridge._pending_spell_drop,
            prompt_action = Phases._prompt_action,
            prompt_deploy_equip = Phases._prompt_deploy_equip,
            get_equip_targets = Phases._get_equip_targets,
            get_valid_spell_targets = Phases._get_valid_spell_targets,
            can_play_spell = Spells.can_play_spell,
            play_spell = Spells.play_spell,
            hunters_apply = Spells._hunters_sense_apply,
            attachment_implementation = EffectRegistry.attachment_implementation,
            equip_attachment = EffectRegistry.equip_attachment,
        }
        Bridge.tell = function(who, msg)
            told[#told + 1] = { who = who, msg = tostring(msg) }
            return true
        end
        Bridge.release_spell_drop = function() end
        Bridge.return_bid_card_to_hand = function() end
        Bridge.show_attack_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
        Phases._prompt_action = function() end
        Phases._prompt_deploy_equip = function() end
    end)

    after_each(function()
        Bridge.tell = saved.tell
        Bridge.reveal_card = saved.reveal_card
        Bridge.release_spell_drop = saved.release_spell_drop
        Bridge.return_bid_card_to_hand = saved.return_bid_card_to_hand
        Bridge.show_attack_target_buttons = saved.show_attack_target_buttons
        Bridge.clear_unit_buttons = saved.clear_unit_buttons
        Bridge._pending_spell_drop = saved.pending_spell_drop
        Phases._prompt_action = saved.prompt_action
        Phases._prompt_deploy_equip = saved.prompt_deploy_equip
        Phases._get_equip_targets = saved.get_equip_targets
        Phases._get_valid_spell_targets = saved.get_valid_spell_targets
        Spells.can_play_spell = saved.can_play_spell
        Spells.play_spell = saved.play_spell
        Spells._hunters_sense_apply = saved.hunters_apply
        Spells.DEFINITIONS["Zz Secret Spell"] = nil
        EffectRegistry.attachment_implementation = saved.attachment_implementation
        EffectRegistry.equip_attachment = saved.equip_attachment
        State.pending_decision = nil
        State._decision_queue = {}
        _tts_mock.restore()
    end)

    ---Assert `name` reached `seat` privately and never the public chat.
    local function private_to(seat, name)
        local hit = false
        for _, t in ipairs(told) do
            if t.who == seat and t.msg:find(name, 1, true) then
                hit = true
            end
        end
        assert.is_true(hit, "told " .. seat .. " about " .. name .. "; told: " .. #told)
        for _, line in ipairs(chat) do
            assert.is_nil(line:find(name, 1, true), "public line names the hidden card: " .. line)
        end
    end

    describe("R-H2: refusals of a cast that was never accepted", function()
        it("'Cannot cast X: <reason>' goes to the caster only", function()
            Spells.can_play_spell = function()
                return { valid = false, reason = "not enough echo" }
            end
            Phases._action_spell("player1", "Healing Light", nil)
            private_to("player1", "Cannot cast Healing Light")
        end)

        it("'X: cast cancelled' goes to the caster only", function()
            Spells.DEFINITIONS["Zz Secret Spell"] = { effect = "none" }
            Spells.can_play_spell = function()
                return { valid = true }
            end
            Spells.play_spell = function(_pk, _name, _targets, callback)
                callback({ valid = false, reason = "cancelled" })
            end
            Phases._action_spell("player2", "Zz Secret Spell", nil)
            private_to("player2", "Zz Secret Spell: cast cancelled")
        end)

        it("'No valid targets for X' goes to the caster only", function()
            Phases._get_valid_spell_targets = function()
                return {}
            end
            Phases._prompt_spell_target("player1", "Zz Secret Spell", { target_filter = "enemy" }, {
                on_cancel = function() end,
            })
            private_to("player1", "No valid targets for Zz Secret Spell")
        end)

        it("a target walk's abort reason goes to the caster only", function()
            Phases._walk_target_slots(
                "player2",
                "Zz Secret Spell",
                { target_slots = { { kind = "mode", options = {} } } },
                { on_cancel = function() end }
            )
            private_to("player2", "No modes available for Zz Secret Spell")
        end)

        it("the proactive window's 'cast cancelled' goes to the caster only", function()
            Spells.DEFINITIONS["Zz Secret Spell"] = { effect = "none" }
            Spells.play_spell = function(_pk, _name, _targets, callback)
                callback({ valid = false, reason = "cancelled" })
            end
            SpellsSwift._proactive_window_cast("player2", "Zz Secret Spell", function() end)
            private_to("player2", "Zz Secret Spell: cast cancelled")
        end)
    end)

    describe("R-H2: a refused destination goes to the seat answering it", function()
        local saved_paint

        before_each(function()
            saved_paint = Bridge.show_spell_target_buttons
            Bridge.show_spell_target_buttons = function() end
            Bridge._pending_spell_drop = nil
            _G.spawnObject = function()
                return _tts_mock.make_object({ guid = "marker1" })
            end
        end)

        after_each(function()
            Bridge.show_spell_target_buttons = saved_paint
            Phases._pending_position_spell = nil
            Phases._action_mode = nil
        end)

        it("an anchored slot's refusal: the caster", function()
            State.add_test_unit({ unit_id = "a1", owner = "player1", guid = "guid_a1", position = { 2, 1, 3 } })
            Phases._walk_target_slots("player1", "Zz Secret Spell", {
                target_slots = {
                    { kind = "unit", filter = "allies", prompt = "choose an ally" },
                    {
                        kind = "position",
                        prompt = "drag the ally",
                        position_filter = function()
                            return false
                        end,
                    },
                },
            }, { on_cancel = function() end, on_targets = function() end })
            State.resolve_decision({ target_id = "a1" })
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            State.resolve_decision({ destination = { 40, 1, 40 } })
            private_to("player1", "Zz Secret Spell: that destination is not legal")
        end)

        local function free_walk(filter)
            Phases._walk_target_slots("player1", "Zz Secret Spell", {
                target_slots = {
                    {
                        kind = "position",
                        free = true,
                        answered_by = "opponent",
                        prompt = "drag the marker",
                        position_filter = filter,
                    },
                },
                -- S273: no cast door here (nothing is paid), so the opponent's slot is
                -- asked in the walk rather than held for after a payment.
            }, { no_defer = true, on_cancel = function() end, on_targets = function() end })
            assert.are.equal("player2", State.pending_decision.player_key)
        end

        it("a free slot answered by the opponent: off the battlefield, told to that seat", function()
            free_walk(function()
                return true
            end)
            State.resolve_decision({ destination = { 20, 1, 0 } })
            private_to("player2", "Zz Secret Spell: that point is not on the battlefield")
        end)

        it("a free slot answered by the opponent: a refused point, told to that seat", function()
            free_walk(function()
                return false
            end)
            State.resolve_decision({ destination = { 2, 1, 0 } })
            private_to("player2", "Zz Secret Spell: that destination is not legal")
        end)
    end)

    describe("R-H2: the deploy-equip refusals", function()
        local ITEM = "Amulet of Vigor" -- an attachment, echo cost 1

        it("not enough echo at the drop", function()
            State.players.player1.echo = 0
            Phases._deploy_equip_drop("player1", ITEM, nil)
            private_to("player1", "Not enough echo to equip " .. ITEM)
        end)

        it("not an attachment", function()
            Phases._deploy_equip_drop("player2", "Healing Light", nil)
            private_to("player2", "Only attachment cards can be equipped here: Healing Light")
        end)

        it("an attachment the engine cannot honour", function()
            EffectRegistry.attachment_implementation = function()
                return { dead = true }
            end
            Phases._deploy_equip_drop("player1", ITEM, nil)
            private_to("player1", "Cannot equip " .. ITEM)
        end)

        it("no valid targets", function()
            State.players.player1.echo = 5
            Phases._get_equip_targets = function()
                return {}
            end
            Phases._deploy_equip_drop("player1", ITEM, nil)
            private_to("player1", "No valid targets to equip " .. ITEM)
        end)

        it("a target no longer valid at the confirm", function()
            Phases._get_equip_targets = function()
                return { { unit_id = "u1" } }
            end
            Phases._prompt_deploy_equip_target("player2", ITEM, nil)
            State.resolve_decision({ target_id = "u2", confirmed = true })
            private_to("player2", "Target no longer valid for " .. ITEM)
        end)

        it("not enough echo at the confirm", function()
            State.players.player2.echo = 0
            Phases._deploy_equip_execute("player2", ITEM, "u1", nil)
            private_to("player2", "Not enough echo to equip " .. ITEM)
        end)

        it("the equip itself refused", function()
            State.players.player1.echo = 5
            State.players.player1.hand = { ITEM }
            EffectRegistry.equip_attachment = function()
                return false, "slot full"
            end
            Phases._deploy_equip_execute("player1", ITEM, "u1", nil)
            private_to("player1", "Cannot equip " .. ITEM .. ": slot full")
            assert.are.same({ ITEM }, State.players.player1.hand, "refunded")
        end)
    end)

    describe("R-H2: looked-at cards stay the caster's", function()
        it("Hunter's Sense: the fallback keep is named to the caster only", function()
            Spells._hunters_sense_apply = function() end
            Spells._hunters_sense_rechoose("player1", { "Kept Card", "Other Card" }, "Drawn Spell", function() end)
            assert.is_not_nil(State.pending_decision)
            State.resolve_decision({ card_name = "Not In The Window" })
            private_to("player1", "Kept Card")
        end)

        it("Hunter's Sense: a keep outside the window is named to the caster only", function()
            State.players.player1.deck = { "Deck A", "Deck B", "Deck C" }
            Spells._resolvers.hunters_sense({}, { "Bogus Keep" }, "player1", function() end)
            private_to("player1", "Bogus Keep")
        end)

        it("Choice of Brutality: a keep outside the window is named to the caster only", function()
            State.players.player2.deck = { "Deck A", "Deck B" }
            Spells._resolvers.choice_of_brutality({}, { "Bogus Keep" }, "player2", function() end)
            private_to("player2", "Bogus Keep")
        end)

        it("Choice of Brutality: the card Ark's Vision left is named to the caster only", function()
            State.players.player1.deck = { "Left Card", "Deck B" }
            local window, keep = Spells._choice_of_brutality_after_look(
                "player1",
                { "Drawn Spell", "Left Card" },
                "Drawn Spell",
                {
                    drawn = true,
                    index = 1,
                    name = "Drawn Spell",
                }
            )
            assert.are.same({ "Left Card" }, window)
            assert.are.equal("Left Card", keep)
            private_to("player1", "Left Card")
        end)

        it("Choice of Brutality: a keep the mirror could not pull is named to the caster only", function()
            local saved_mirror = Phases.mirror_deck_keep_and_banish
            Phases.mirror_deck_keep_and_banish = function(_pk, _top, _keep, _ban, on_done)
                on_done({ keep = false, banish = true })
            end
            State.players.player1.deck = { "Keep Me", "Ban Me" }
            local finished = false
            local ok = pcall(
                Spells._choice_of_brutality_apply,
                "player1",
                { "Keep Me", "Ban Me" },
                "Keep Me",
                nil,
                true,
                function()
                    finished = true
                end
            )
            Phases.mirror_deck_keep_and_banish = saved_mirror
            assert.is_true(ok)
            assert.is_true(finished)
            private_to("player1", "Keep Me")
        end)
    end)

    describe("R-H2: hot seat and a partial load keep the public line", function()
        it("hot seat: the real Bridge.tell prints to the table", function()
            Bridge.tell = saved.tell
            State.hot_seat = true
            State.players.player1.echo = 0
            Phases._deploy_equip_drop("player1", "Amulet of Vigor", nil)
            local hit = false
            for _, line in ipairs(chat) do
                hit = hit or line:find("Not enough echo to equip Amulet of Vigor", 1, true) ~= nil
            end
            assert.is_true(hit, table.concat(chat, "\n"))
        end)

        it("no Bridge.tell: printToAll", function()
            Bridge.tell = nil
            Phases._tell_seat("player1", "a line", nil)
            Spells.tell_seat("player1", "another line", nil)
            assert.are.same({ "a line", "another line" }, chat)
        end)
    end)

    describe("R-H2b: the dragged card is revealed when the cast is paid", function()
        local revealed, card_obj

        before_each(function()
            revealed = {}
            card_obj = { guid = "card1" }
            _G.getObjectFromGUID = function(g)
                if g == "card1" then
                    return card_obj
                end
                return nil
            end
            Bridge.reveal_card = function(obj)
                revealed[#revealed + 1] = obj
                return true
            end
        end)

        local function capture(pk, name)
            Bridge._pending_spell_drop = { guid = "card1", player_key = pk, card_name = name }
        end

        it("a paid cast reveals its captured card", function()
            capture("player1", "Healing Light")
            State.players.player1.echo = 5
            local paid = nil
            Spells.pay_cast_cost("player1", "Healing Light", 3, false, function(ok)
                paid = ok
            end)
            assert.is_true(paid)
            assert.are.same({ card_obj }, revealed)
        end)

        it("a refused payment does not reveal it", function()
            capture("player1", "Healing Light")
            State.players.player1.echo = 0
            local paid = nil
            Spells.pay_cast_cost("player1", "Healing Light", 3, false, function(ok)
                paid = ok
            end)
            assert.is_false(paid)
            assert.are.same({}, revealed)
        end)

        it("another seat's or another card's payment does not reveal it", function()
            capture("player1", "Healing Light")
            State.players.player2.echo = 5
            State.players.player1.echo = 5
            Spells.pay_cast_cost("player2", "Healing Light", 1, false, function() end)
            Spells.pay_cast_cost("player1", "Some Other Spell", 1, false, function() end)
            assert.are.same({}, revealed)
        end)

        it("a real cast is revealed before on_spell_played (before the counter window)", function()
            State.add_test_unit({
                unit_id = "ally1",
                owner = "player1",
                card_name = "Sigrith Andravos",
                max_health = 18,
            })
            State.units.ally1.health = 10
            EffectRegistry.register_unit_skills("ally1")
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation("ally1")
            State.players.player1.echo = 10
            table.insert(State.players.player1.hand, "Healing Light")
            capture("player1", "Healing Light")
            local at_played = nil
            Events.on("on_spell_played", function()
                at_played = #revealed
            end, { source_id = "s193_f4_probe", priority = 1 })
            Spells.play_spell("player1", "Healing Light", { "ally1" }, function() end)
            assert.are.equal(1, at_played)
        end)

        it("a cast refused before payment reveals nothing", function()
            capture("player1", "Healing Light")
            Spells.can_play_spell = function()
                return { valid = false, reason = "no" }
            end
            Phases._action_spell("player1", "Healing Light", nil)
            assert.are.same({}, revealed)
        end)
    end)

    describe("NIT-4: the cast line reads what was dispatched", function()
        local function line(data)
            data.player_key = data.player_key or "player1"
            data.card_name = data.card_name or "Chain Bolt"
            return Spells.cast_line(data)
        end

        before_each(function()
            State.add_test_unit({ unit_id = "a", owner = "player2", card_name = "Knight" })
        end)

        it("a cast every unit target ignored says (no effect)", function()
            assert.are.equal(
                "Red casts Chain Bolt (no effect).",
                line({ targets = { "a" }, dispatched_targets = {}, cancelled = false })
            )
        end)

        it("no dispatched list at all falls back to the targets", function()
            assert.are.equal("Red casts Chain Bolt on Knight.", line({ targets = { "a" }, cancelled = false }))
        end)

        -- Owner, 2026-12-03: the Normal bot cast Consume Carcass in his activation and it read as a rule fault.
        describe("a channel cast in the other seat's activation says why (Quicken)", function()
            -- Red's activation throughout: the record has no seat of its own (Actions.activate_unit), the active
            -- seat is State.active_player
            before_each(function()
                State.active_player = "player1"
            end)

            local function quick(card, seat, act)
                State.current_activation = act
                return Spells.cast_line({ player_key = seat, card_name = card, targets = {}, dispatched_targets = {} })
            end

            it("Consume Carcass: a unit card entered a discard pile", function()
                assert.are.equal(
                    "Blue casts Consume Carcass (Quicken: a unit card entered a discard pile this activation).",
                    quick("Consume Carcass", "player2", { unit_id = "x", unit_discarded_this_activation = true })
                )
            end)

            it("Ravenous Swarm: an ally of the caster was defeated", function()
                assert.are.equal(
                    "Blue casts Ravenous Swarm (Quicken: an ally was defeated this activation).",
                    quick("Ravenous Swarm", "player2", { unit_id = "x", defeated_allies = { { owner = "player2" } } })
                )
            end)

            it("For Hate's Sake: an opponent played a channel", function()
                -- its module (effects/nartak_spells) is not loaded here: the row carries the card's own condition
                local had = Spells.DEFINITIONS["For Hate's Sake"]
                Spells.DEFINITIONS["For Hate's Sake"] = had or { quicken = { condition = "opponent_channel_played" } }
                local said =
                    quick("For Hate's Sake", "player2", { unit_id = "x", channels_played_by = { player1 = true } })
                Spells.DEFINITIONS["For Hate's Sake"] = had
                assert.are.equal(
                    "Blue casts For Hate's Sake (Quicken: an opponent played a channel this activation).",
                    said
                )
            end)

            it("the reason comes before the price note", function()
                State.current_activation = { unit_id = "x", unit_discarded_this_activation = true }
                assert.are.equal(
                    "Blue casts Consume Carcass (Quicken: a unit card entered a discard pile this activation)"
                        .. " (price 5).",
                    Spells.cast_line({
                        player_key = "player2",
                        card_name = "Consume Carcass",
                        targets = {},
                        cost_note = "price 5",
                    })
                )
            end)

            it("in the caster's own activation nothing is added, whatever happened in it", function()
                assert.are.equal(
                    "Red casts Consume Carcass.",
                    quick("Consume Carcass", "player1", { unit_id = "x", unit_discarded_this_activation = true })
                )
            end)

            it("with no activation, or a card with no Quicken, nothing is added", function()
                assert.are.equal("Blue casts Consume Carcass.", quick("Consume Carcass", "player2", nil))
                assert.are.equal(
                    "Blue casts Chain Bolt.",
                    quick("Chain Bolt", "player2", { unit_id = "x", unit_discarded_this_activation = true })
                )
            end)
        end)

        it("a cast with no unit targets is a plain line", function()
            assert.are.equal("Red casts Chain Bolt.", line({ targets = {}, dispatched_targets = {} }))
        end)

        it("names what was dispatched, not the whole target list", function()
            State.add_test_unit({ unit_id = "b", owner = "player2", card_name = "Priest" })
            assert.are.equal(
                "Red casts Chain Bolt on Priest.",
                line({ targets = { "a", "b" }, dispatched_targets = { "b" } })
            )
        end)
    end)

    describe("NIT-5: the damage-waiting line follows a live prompt", function()
        local payload

        local function arm()
            State.add_test_unit({ unit_id = "u1", owner = "player1", card_name = "Sigrith Andravos" })
            State.players.player1.hand = { "Any Card" }
            Legacies._register_andravons_protection("player1")
            payload = { target_id = "u1", amount = 5, continuations = {} }
            Events.fire("on_damage_about_to_be_dealt", payload)
            assert.are.equal(1, #payload.continuations)
        end

        local function waiting_lines()
            local n = 0
            for _, t in ipairs(told) do
                if t.who == "player2" and t.msg:find("Waiting for Red", 1, true) then
                    n = n + 1
                end
            end
            return n
        end

        it("the prompt is up: the other seat is told once", function()
            arm()
            payload.continuations[1](function() end)
            assert.are.equal("andravons_protection", State.pending_decision and State.pending_decision.type)
            assert.are.equal(1, waiting_lines())
        end)

        it("the prompt is queued behind another: told when it is shown, once", function()
            arm()
            State.set_pending_decision({ type = "die_roll", player_key = "player2", callback = function() end })
            payload.continuations[1](function() end)
            assert.are.equal("die_roll", State.pending_decision.type)
            assert.are.equal(0, waiting_lines(), "not shown yet")
            State.resolve_decision(7)
            assert.are.equal("andravons_protection", State.pending_decision and State.pending_decision.type)
            assert.are.equal(1, waiting_lines())
        end)

        it("a queued prompt dropped as stale (the damage gone): nobody is told", function()
            arm()
            State.set_pending_decision({ type = "die_roll", player_key = "player2", callback = function() end })
            local done = false
            payload.continuations[1](function()
                done = true
            end)
            payload.amount = 0
            State.resolve_decision(7)
            assert.is_nil(State.pending_decision)
            assert.is_true(done, "the damage drain advanced")
            assert.are.equal(0, waiting_lines())
        end)

        it("the enqueue is refused (game over): nobody is told", function()
            arm()
            State.game_result = { winner = "player2", reason = "test" }
            payload.continuations[1](function() end)
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, waiting_lines())
        end)
    end)
end)
