-- S28 Stage A, task A5 -- Echo of Sarstan's PLAYER PICKER (the UI half of #8).
--
-- THE FINDING. After A4 the resolver waits for its own free cast, but it still
-- decides WHAT to cast on the player's behalf:
--
--     if not chosen then
--         -- Auto-pick first match (fallback)
--         chosen = matches[1]
--     end
--
-- `targets[1]` is the only way to name a card, and from a real seat it is
-- ALWAYS nil -- the swift-reaction panel's slot click resolves
-- `{ card_name = <the swift> }` and nothing else (ui.lua,
-- _on_swift_reaction_slot_click), which is A3's known gap. So every live Echo
-- of Sarstan searched the deck and cast whichever matching spell happened to
-- sit nearest the top. The card says "search your deck for a basic or elite
-- spell"; searching is the player's decision, and the engine was making it.
--
-- THE WIRING. The picker is the SHARED, PAGINATING card-pick panel
-- (UI_Decision._show_card_pick_panel + CARD_PICK_TYPES), the same one Call
-- Spellbound / Call the Fallen use, for the reason engine contract G4 gives:
-- the sibling discard picker TRUNCATES at 6, and a deck can legitimately hold
-- more than six distinct basic/elite spells -- a truncated legal choice is a
-- correctness bug, not cosmetic overflow.
--
-- CANCELLING. The prompt needs an exit that cannot strand A4's completion:
-- the resolver owns `resolver_done` from the moment it raises the prompt, so
-- Decline (and a prompt that cannot be rendered at all) must run that tail
-- exactly once, with the searched card still in the deck.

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
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S28 A5 -- Echo of Sarstan's player picker", function()
    local ui_calls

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
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        ui_calls = {}
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    local function find_last_call(id, attr)
        local found = nil
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                found = c
            end
        end
        return found
    end

    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    local function make_unit(opts)
        local uid = State.add_test_unit(opts or {})
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    ---player1 is mid-activation (so `State.current_activation` exists and can
    ---carry the free-cast flag); player2 is the Echo caster, holding `spells`
    ---in DECK ORDER -- which is the order `Phases._search_deck` returns and
    ---therefore the order the picker paginates.
    ---@param spells string[] Card names to seed into player2's deck
    local function seed(spells)
        local attacker = make_unit({
            unit_id = "echo_attacker",
            owner = "player1",
            position = { 0, 1, 0 },
            max_health = 10,
        })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation(attacker)
        make_unit({
            unit_id = "echo_ally",
            owner = "player2",
            position = { 6, 1, 0 },
            max_health = 10,
        })
        for _, s in ipairs(spells or {}) do
            table.insert(State.players.player2.deck, s)
        end
        State.players.player2.echo = 12
    end

    ---Drive Echo through A1's shared dispatcher -- the ONE place a swift's
    ---completion is defined. `counter.n` counts `resolver_done`, which is the
    ---tail a stranded picker would lose.
    local function play_echo(targets, counter)
        SpellsSwift.resolve_swift_effect(
            Spells.DEFINITIONS["Echo of Sarstan"],
            "Echo of Sarstan",
            targets or {},
            "player2",
            nil,
            function()
                counter.n = counter.n + 1
            end
        )
    end

    -- =====================================================
    -- 1. The picker is RAISED rather than auto-chosen
    -- =====================================================

    it("raises a picker instead of auto-choosing when the player named no card", function()
        seed({ "Ward of Valcaris", "Resonant Guard" })
        local tail = { n = 0 }

        play_echo({}, tail)

        assert.is_table(State.pending_decision, "Echo must ASK which spell to search out, not pick for the player")
        assert.are.equal("echo_of_sarstan", State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key, "the picker belongs to the CASTER's seat")
        assert.are.same({ "Ward of Valcaris", "Resonant Guard" }, State.pending_decision.context.matches)

        -- Nothing has been committed while the prompt is up.
        assert.are.equal(0, tail.n, "the swift must not complete while its own picker is on screen")
        assert.are.equal(1, count_in(State.players.player2.deck, "Ward of Valcaris"))
        assert.are.equal(1, count_in(State.players.player2.deck, "Resonant Guard"))
        assert.are.equal(0, #State.players.player2.hand)
    end)

    it("de-dupes the picker by name so duplicate copies do not eat slots", function()
        seed({ "Ward of Valcaris", "Ward of Valcaris", "Resonant Guard" })
        local tail = { n = 0 }

        play_echo({}, tail)

        assert.is_table(State.pending_decision, "Echo must ASK which spell to search out")
        assert.are.same({ "Ward of Valcaris", "Resonant Guard" }, State.pending_decision.context.matches)
    end)

    -- =====================================================
    -- 2. The choice reaches the resolver
    -- =====================================================

    it("routes the chosen card -- NOT the first match -- into the free cast", function()
        seed({ "Ward of Valcaris", "Resonant Guard" })
        local tail = { n = 0 }

        play_echo({}, tail)
        -- Deliberately the SECOND entry: an auto-pick would answer "Ward".
        State.resolve_decision({ card_name = "Resonant Guard" })
        -- S28 Wave 1: an allies-filtered spell tutored by Echo now asks WHERE
        -- it lands rather than being cast with an empty target list.
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        State.resolve_decision({ target_id = "echo_ally" })

        assert.are.equal(0, count_in(State.players.player2.deck, "Resonant Guard"), "the picked card left the deck")
        assert.are.equal(1, count_in(State.players.player2.discard, "Resonant Guard"), "and was cast")
        assert.are.equal(1, count_in(State.players.player2.deck, "Ward of Valcaris"), "the unpicked card stayed put")
        assert.are.equal(12, State.players.player2.echo, "the searched spell is cast WITHOUT spending echo")
        assert.are.equal(1, tail.n)
        assert.is_nil(State.current_activation._free_next_spell, "the free-cast flag must be handed back")
    end)

    it("ignores a card the player was never offered", function()
        seed({ "Ward of Valcaris" })
        local tail = { n = 0 }

        play_echo({}, tail)
        State.resolve_decision({ card_name = "Twin Flames" })

        assert.are.equal(1, count_in(State.players.player2.deck, "Ward of Valcaris"), "nothing may leave the deck")
        assert.are.equal(0, #State.players.player2.hand)
        assert.are.equal(1, tail.n, "an off-list answer must still complete the swift, not strand it")
    end)

    -- =====================================================
    -- 3. The UI half: a real handler, a real panel, real buttons
    -- =====================================================

    it("has a UI handler, a Decline button and the shared card-pick panel", function()
        seed({ "Ward of Valcaris", "Resonant Guard" })
        local tail = { n = 0 }

        play_echo({}, tail)
        assert.is_table(State.pending_decision, "Echo must ASK which spell to search out")
        local rendered = UI_Decision.show(State.pending_decision)

        assert.is_true(rendered, "an unhandled decision type parks the whole decision queue behind it (G4)")
        assert.are.equal("true", find_last_call("enginePrompt", "active").val)
        assert.are.equal("Decline", find_last_call("enginePromptBtn1", "text").val)
        assert.are.equal("true", find_last_call("engineSwiftReaction", "active").val)
        assert.are.equal("Ward of Valcaris", find_last_call("engineSwiftReactionBtn1", "text").val)
        assert.are.equal("Resonant Guard", find_last_call("engineSwiftReactionBtn2", "text").val)
    end)

    it("resolves through the panel's real slot-click global", function()
        seed({ "Ward of Valcaris", "Resonant Guard" })
        local tail = { n = 0 }
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end

        play_echo({}, tail)
        onSwiftReactionBtn2Click()
        State.resolve_decision({ target_id = "echo_ally" })

        assert.are.equal(0, count_in(State.players.player2.deck, "Resonant Guard"))
        assert.are.equal(1, count_in(State.players.player2.discard, "Resonant Guard"))
        assert.are.equal(1, tail.n)
    end)

    -- =====================================================
    -- 4. Pagination: nothing legal may be unreachable (G4)
    -- =====================================================

    it("keeps every legal choice reachable when there are more than six", function()
        -- S28 Wave 1: the list is now seven cards Echo is allowed to offer
        -- inside a damage window. Neutralizing Ward (`spell_play`), Brewing
        -- Fate and Fortune's Favor (`after_attack_roll`) belong to other
        -- windows and are filtered out at the search, so they cannot stand in
        -- for "a seventh entry" any more. Retribution is last on purpose: it
        -- takes no target, so the click that proves entry 7 is reachable also
        -- proves it is castable, with no nested target pick in between.
        -- S126: Retribution LEFT this list -- it now answers `damage_suffered`,
        -- after the damage (July 2026 FAQ p22, RETRIBUTION: "Q: Can I play
        -- Retribution before suffering damage? A: No."), so Echo's "would
        -- suffer" window cannot offer it. Drown in Oblivion (elite, any time,
        -- no target) is the seventh entry in its place.
        local seven = {
            "Ward of Valcaris",
            "Resonant Guard",
            "Diehard",
            "Death Undone",
            "Adrenaline Rush",
            "Barter",
            "Drown in Oblivion",
        }
        seed(seven)
        local tail = { n = 0 }
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end

        play_echo({}, tail)

        assert.is_table(State.pending_decision, "Echo must ASK which spell to search out")
        assert.are.same(seven, State.pending_decision.context.matches, "the engine must offer all seven, not six")

        -- Page 1 paints entries 1..5; slot 6 is the "More" control, not a
        -- truncated sixth entry.
        assert.are.equal("Ward of Valcaris", find_last_call("engineSwiftReactionBtn1", "text").val)
        assert.are.equal("Adrenaline Rush", find_last_call("engineSwiftReactionBtn5", "text").val)
        assert.truthy(
            find_last_call("engineSwiftReactionBtn6", "text").val:find("More"),
            "slot 6 must page, or entries 6 and 7 are unofferable"
        )

        onSwiftReactionBtn6Click()
        assert.is_table(State.pending_decision, "the More control must page, not resolve")
        assert.are.equal("Barter", find_last_call("engineSwiftReactionBtn1", "text").val)
        assert.are.equal("Drown in Oblivion", find_last_call("engineSwiftReactionBtn2", "text").val)

        -- The SEVENTH entry -- the one a truncating picker loses entirely.
        onSwiftReactionBtn2Click()

        assert.is_nil(State.pending_decision)
        assert.are.equal(0, count_in(State.players.player2.deck, "Drown in Oblivion"), "entry 7 was really castable")
        assert.are.equal(1, count_in(State.players.player2.discard, "Drown in Oblivion"))
        assert.are.equal(1, tail.n)
    end)

    -- =====================================================
    -- 5. Cancelling loses nothing and completes exactly once
    -- =====================================================

    it("loses nothing when the player declines, and completes exactly once", function()
        seed({ "Ward of Valcaris", "Resonant Guard" })
        local tail = { n = 0 }
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end

        play_echo({}, tail)
        onDecisionBtn1() -- the Decline button the HUD actually paints

        assert.are.equal(1, tail.n, "Decline must run A4's tail exactly once")
        assert.is_nil(State.pending_decision)
        assert.are.equal(1, count_in(State.players.player2.deck, "Ward of Valcaris"), "the deck is untouched")
        assert.are.equal(1, count_in(State.players.player2.deck, "Resonant Guard"))
        assert.are.equal(0, #State.players.player2.hand, "nothing was revealed into hand")
        assert.are.equal(0, #State.players.player2.discard)
        assert.are.equal(12, State.players.player2.echo, "declining costs no further echo")
        assert.are.equal(Config.AP_PER_ACTIVATION, State.current_activation.ap, "a swift reaction never spends AP")
        assert.is_nil(State.current_activation._free_next_spell, "no free cast happened, so no flag may be left up")
    end)

    it("completes exactly once when the picker cannot be rendered", function()
        seed({ "Ward of Valcaris" })
        local tail = { n = 0 }

        local captured = {}
        State._on_pending_decision = function(d)
            if d.type == "echo_of_sarstan" then
                captured.decision = d
                error("simulated HUD render failure")
            end
        end

        play_echo({}, tail)

        assert.is_not_nil(captured.decision, "the picker must have been attempted")
        assert.is_function(captured.decision.on_refused, "a resolver that owns resolver_done owes on_refused a tail")
        assert.are.equal(1, tail.n, "a refused picker must neither strand (0) nor double-complete (2) the swift")
        assert.is_nil(State.pending_decision)
        assert.are.equal(0, #State._decision_queue)
        assert.are.equal(1, count_in(State.players.player2.deck, "Ward of Valcaris"))
    end)

    -- =====================================================
    -- 6. The scripted path is untouched (bot / Spell Recall / specs)
    -- =====================================================

    it("does not prompt when the caller already named a legal card", function()
        seed({ "Ward of Valcaris", "Resonant Guard" })
        local tail = { n = 0 }

        play_echo({ "Resonant Guard", "echo_ally" }, tail)

        assert.is_nil(
            State.pending_decision,
            "a named card AND a named target must raise neither picker on top of the other"
        )
        assert.are.equal(0, count_in(State.players.player2.deck, "Resonant Guard"))
        assert.are.equal(1, count_in(State.players.player2.discard, "Resonant Guard"))
        assert.are.equal(1, tail.n)
    end)

    -- =====================================================
    -- 7. Reachability: the picker surfaces in the REAL chain
    -- =====================================================

    it("surfaces mid-attack, off the payload a real swift-reaction click actually sends", function()
        -- A3 made `damage_about_to_be_dealt` a 4-arg (async) window from
        -- Actions.perform_attack, so this is the chain a live Echo of Sarstan
        -- travels. The elected payload here is `{ card_name = ... }` and
        -- NOTHING else -- exactly what _on_swift_reaction_slot_click sends,
        -- which is why `targets[1]` is always nil from a seat and why the
        -- auto-pick was reached on every single live cast.
        local attacker = make_unit({
            unit_id = "echo_p1",
            owner = "player1",
            position = { 0, 0, 0 },
            stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
        })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation(attacker)
        make_unit({
            unit_id = "echo_p2",
            owner = "player2",
            health = 20,
            max_health = 20,
            position = { 0.5, 0, 0 },
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
        })
        table.insert(State.players.player2.deck, "Ward of Valcaris")
        table.insert(State.players.player2.deck, "Resonant Guard")
        table.insert(State.players.player2.hand, "Echo of Sarstan")
        State.players.player2.echo = 10

        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                State._decision_auto_resolver = nil
                return { card_name = "Echo of Sarstan" }
            end
            return nil
        end
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end

        Combat._die_override = 15
        Actions.perform_attack(attacker, "echo_p2", "melee", function() end)
        Combat._die_override = nil

        assert.is_table(State.pending_decision, "the picker must reach the seat off a bare card click")
        assert.are.equal("echo_of_sarstan", State.pending_decision.type)
        assert.are.equal("true", find_last_call("engineSwiftReaction", "active").val, "and it must be painted")

        onSwiftReactionBtn2Click()

        assert.are.equal(0, count_in(State.players.player2.deck, "Resonant Guard"), "the PLAYER's pick was honoured")
        assert.are.equal(1, count_in(State.players.player2.deck, "Ward of Valcaris"), "not the auto-picked first match")
        assert.are.equal(7, State.players.player2.echo, "Echo itself cost 3; the searched spell cost nothing")
    end)

    it("still completes synchronously, with no picker, when the deck holds nothing legal", function()
        seed({ "TestUnit" })
        local tail = { n = 0 }

        play_echo({}, tail)

        assert.is_nil(State.pending_decision, "an empty search must not raise an empty picker")
        assert.are.equal(1, tail.n)
        assert.are.equal(1, count_in(State.players.player2.deck, "TestUnit"))
    end)

    -- =====================================================
    -- 8. S28 Wave 1 -- what Echo may legally search out, and what it does
    --    with the card once it has it.
    --
    -- Three seat branches were measured as losses in the Wave 1 review:
    --   * REACTION-ONLY PICKS. The deck filter tested only card_type and rank,
    --     so it offered every reaction swift in the deck -- including ones
    --     whose window is somewhere else entirely. Picking Curse of Lethargy
    --     (`enemy_activation_start`) wrote the debuff onto whatever activation
    --     happened to be current, which during a defensive Echo can be the
    --     CASTER's own: measured at 1 of their own AP plus the 3 echo.
    --   * TARGETED PICKS. `spell_targets` was `targets[2] and {targets[2]} or {}`,
    --     and `targets[2]` is nil from a seat, so a tutored Ward of Valcaris was
    --     cast at NOTHING and burned.
    --   * CHANNEL PICKS. can_play_spell refuses a channel outside its owner's
    --     activation, so it silently landed in hand with no explanation.
    -- =====================================================

    it("does not offer a swift whose window is not the one Echo is standing in", function()
        -- Curse of Lethargy is `enemy_activation_start`, Brewing Fate is
        -- `after_attack_roll`, Neutralizing Ward is `spell_play`. None of them
        -- has anything to react to inside a damage window.
        seed({ "Curse of Lethargy", "Brewing Fate", "Neutralizing Ward", "Ward of Valcaris" })
        local tail = { n = 0 }

        play_echo({}, tail)

        assert.is_table(State.pending_decision)
        assert.are.same(
            { "Ward of Valcaris" },
            State.pending_decision.context.matches,
            "only the card that is legal in THIS window may be offered"
        )
    end)

    it("still offers the wards that share Echo's own window", function()
        -- The blanket "no reaction-only swifts" rule that Spell Recall uses
        -- would delete exactly the cards Echo of Sarstan exists to fetch.
        seed({ "Ward of Valcaris", "Diehard", "Resonant Guard" })
        local tail = { n = 0 }

        play_echo({}, tail)

        assert.are.same({ "Ward of Valcaris", "Diehard", "Resonant Guard" }, State.pending_decision.context.matches)
    end)

    it("still offers proactive and any_time spells", function()
        -- Death Undone is `any_time`; Adrenaline Rush is a channel and has no
        -- timing table at all. Neither is a reaction, so neither is filtered.
        seed({ "Death Undone", "Adrenaline Rush" })
        local tail = { n = 0 }

        play_echo({}, tail)

        assert.are.same({ "Death Undone", "Adrenaline Rush" }, State.pending_decision.context.matches)
    end)

    it("asks WHERE the tutored ward goes instead of casting it at nothing", function()
        seed({ "Ward of Valcaris" })
        local tail = { n = 0 }
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end

        play_echo({}, tail)
        onSwiftReactionBtn1Click()

        assert.is_table(State.pending_decision, "the ward needs a target and only the player can name it")
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        assert.are.equal("Ward of Valcaris", State.pending_decision.context.card_name)
        assert.are.equal("player2", State.pending_decision.player_key, "the CASTER picks")
        assert.are.equal(0, tail.n, "and the swift has not completed while its own picker is up")

        State.resolve_decision({ target_id = "echo_ally" })

        assert.are.equal(1, tail.n)
        assert.are.equal(1, count_in(State.players.player2.discard, "Ward of Valcaris"), "the ward was cast")
        assert.are.equal(12, State.players.player2.echo, "and cast for free")

        -- The proof it actually landed: the prevention handler is live.
        Combat.apply_damage("echo_ally", 4, { source = "spell" })
        assert.are.equal(10, State.units.echo_ally.health, "prevention 5 ate all 4 -- 6 means the ward hit nothing")
    end)

    it("casts the tutored spell free even when the caster has no echo left", function()
        -- The free-cast flag has to go up BEFORE the legality check, because
        -- Spells.can_play_spell prices the card through Spells.get_echo_cost.
        -- Checked with the flag still down, a caster who spent their last echo
        -- on Echo of Sarstan itself would be told "insufficient echo" for a
        -- cast the card says costs nothing.
        seed({ "Ward of Valcaris" })
        State.players.player2.echo = 0
        local tail = { n = 0 }
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end

        play_echo({}, tail)
        onSwiftReactionBtn1Click()
        assert.is_table(
            State.pending_decision,
            "the ward must reach its target pick, not be refused for echo it does not need"
        )
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        State.resolve_decision({ target_id = "echo_ally" })

        assert.are.equal(1, count_in(State.players.player2.discard, "Ward of Valcaris"), "the ward was cast")
        assert.are.equal(0, State.players.player2.echo)
        assert.are.equal(1, tail.n)
    end)

    it("keeps the tutored card and completes when the target pick is cancelled", function()
        seed({ "Ward of Valcaris" })
        local tail = { n = 0 }
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end

        play_echo({}, tail)
        onSwiftReactionBtn1Click()
        assert.are.equal("action_select_spell_target", State.pending_decision.type)

        State.resolve_decision("cancel")

        assert.are.equal(1, tail.n, "a cancelled pick must complete the swift exactly once")
        assert.is_nil(State.pending_decision)
        assert.are.equal(1, count_in(State.players.player2.hand, "Ward of Valcaris"), "the search still happened")
        assert.are.equal(0, count_in(State.players.player2.discard, "Ward of Valcaris"), "but nothing was cast")
        assert.is_nil(State.current_activation._free_next_spell, "and the free-cast flag was handed back")
    end)

    it("completes exactly once when the target picker cannot be rendered", function()
        seed({ "Ward of Valcaris" })
        local tail = { n = 0 }
        State._on_pending_decision = function(d)
            if d.type == "action_select_spell_target" then
                error("simulated HUD render failure")
            end
            UI_Decision.show(d)
        end

        play_echo({}, tail)
        onSwiftReactionBtn1Click()

        assert.are.equal(1, tail.n, "a refused target picker must neither strand (0) nor double-complete (2)")
        assert.is_nil(State.pending_decision)
        assert.is_nil(State.current_activation._free_next_spell)
    end)

    it("S266: a revealed channel is played in the enemy's activation (owner ruling 2026-12-18)", function()
        -- player1's unit is the one activating (see `seed`). Until S266 the
        -- channel stayed in hand here ("not your unit's activation"); the owner
        -- ruled the revealed spell is played anyway, so the caster is asked
        -- where it lands, exactly as for a ward.
        seed({ "Adrenaline Rush" })
        local tail = { n = 0 }
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end

        play_echo({}, tail)
        onSwiftReactionBtn1Click()

        assert.is_table(State.pending_decision, "the channel reaches its target pick")
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        assert.are.equal("Adrenaline Rush", State.pending_decision.context.card_name)
        assert.are.equal("player2", State.pending_decision.player_key, "the CASTER picks")
        assert.are.equal(0, tail.n, "the swift waits for its own cast")

        State.resolve_decision("cancel")
        assert.are.equal(1, tail.n)
        assert.are.equal(1, count_in(State.players.player2.hand, "Adrenaline Rush"), "a cancelled pick keeps it")
        assert.is_nil(State.current_activation._free_next_spell)
        assert.is_nil(State.current_activation._extra_channel_for, "the one-cast grant is handed back")
    end)

    it("leaves a revealed spell in hand and says why when it still cannot be played (Speak no Evil)", function()
        -- S266: the channel timing no longer refuses (above); what can still
        -- refuse is everything else Spells.can_play_spell checks. The card's
        -- own text puts "Add it to your hand" BEFORE "Play the revealed spell"
        -- -- so half the card still lands. What was missing was the telling.
        seed({ "Adrenaline Rush" })
        local real_ban = Spells.spell_ban
        Spells.spell_ban = function()
            return true
        end
        local tail = { n = 0 }
        local said = {}
        local original_print = _G.printToAll
        _G.printToAll = function(msg, ...)
            table.insert(said, tostring(msg))
            return original_print(msg, ...)
        end
        State._on_pending_decision = function(d)
            UI_Decision.show(d)
        end

        play_echo({}, tail)
        onSwiftReactionBtn1Click()
        _G.printToAll = original_print
        Spells.spell_ban = real_ban

        assert.are.equal(1, tail.n)
        assert.is_nil(State.pending_decision, "an uncastable card must not raise a target picker for nothing")
        assert.are.equal(1, count_in(State.players.player2.hand, "Adrenaline Rush"), "the tutor half still landed")
        assert.are.equal(0, count_in(State.players.player2.discard, "Adrenaline Rush"), "and it was NOT burned")
        assert.is_nil(State.current_activation._free_next_spell)

        local explained = false
        for _, msg in ipairs(said) do
            if msg:find("Adrenaline Rush", 1, true) and msg:find("stays in hand", 1, true) then
                explained = true
            end
        end
        assert.is_true(explained, "the player must be told why nothing happened: " .. table.concat(said, " | "))
    end)
end)
