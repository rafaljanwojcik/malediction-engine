-- S220 -- Everlasting Heart: the carrier's defeat is a defeat for every
-- "is defeated" / "defeats" ability.
--
-- The printed relic: "When this unit is defeated, if it's not a Seeker, return
-- it to its owner's hand." July 2026 FAQ p20 EVERLASTING HEART: "When a unit with
-- this relic is defeated, does my opponent gain mastery? A: Yes." -- the carrier
-- IS defeated. Until S220 the Heart's on_lethal_damage handler removed the unit
-- itself and never fired `on_unit_defeated`, so every defeat listener missed
-- the defeat (found in a live game: a Body Harvest tally, Echoing, Essence
-- Binder, Reap ...).
--
-- THE SHAPE NOW: no handler of its own. `Combat.process_defeat` (and Gift of
-- Flesh's own defeat) run the ordinary defeat and send a non-Seeker Heart
-- carrier's card to its owner's HAND instead of the discard pile, with one
-- "[Everlasting Heart] ... was defeated" chat line. Mastery, the -10 relic
-- penalty and the husk are the ordinary defeat's, once each. Effects that need
-- the card in the discard pile (Body Harvest, Death Undone) find nothing there
-- and touch neither the hand nor another copy in the pile.
--
-- Every unit is a real CARD_DB row with its printed skills.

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
require("effects.jonru_spells")
require("effects.legacies")
require("effects.active_relics")
require("phases")
require("terrain")
require("endgame")
require("bridge")
require("ui")
require("game_log")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S220 Everlasting Heart: the carrier's defeat fires every defeat ability, once", function()
    local HEART = "Everlasting Heart" -- real relic row
    local COLLECTOR = "Jonru's Collector" -- real unit: cost 3, Undertaker 2, Echoing 2
    local FLESHGRAFTER = "Chimer Fleshgrafter" -- real unit: Graft, Essence Binder 2
    local BLADE = "Oskarite Blade" -- real attachment: Power, Reap 2
    local SEEKER = "Auric Evenhand" -- real seeker

    local said, defeats, to_hand_moves, to_discard_moves

    local function lines_with(needle)
        local out = {}
        for _, entry in ipairs(said) do
            if type(entry) == "string" and entry:find(needle, 1, true) then
                out[#out + 1] = entry
            end
        end
        return out
    end

    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---A unit from its real CARD_DB row, skills registered as in a game.
    local function card_unit(id, owner, pos, card_name, health)
        local card = CARD_DB[card_name]
        assert(card, "fixture drift: no CARD_DB row for " .. card_name)
        local stats = Bridge._map_card_stats(card)
        local skills = {}
        for _, s in ipairs(card.skills or {}) do
            table.insert(skills, { name = s.name, level = s.level })
        end
        State.add_test_unit({
            unit_id = id,
            owner = owner,
            card_name = card_name,
            position = pos,
            stats = stats,
            skills = skills,
            max_health = stats.hp,
            health = health or stats.hp,
        })
        State.units[id].guid = "g_" .. id
        State.units[id].card_guid = "card_" .. id
        State.units[id].attachment_guids = {}
        EffectRegistry.register_unit_skills(id)
        return id
    end

    ---player1's Heart carrier (the relic equipped as a claim does).
    local function carrier(card_name, id)
        local uid = card_unit(id or "carrier", "player1", { 0, 1, 0 }, card_name or COLLECTOR)
        assert.is_true(
            EffectRegistry.equip_attachment(uid, HEART, "heart_card", { reason = "play" }),
            "PRECONDITION: the carrier wears Everlasting Heart"
        )
        State.units[uid].relic_card_guid = "heart_card"
        return uid
    end

    ---The killer, player2's Chimer Fleshgrafter beside the carrier.
    local function killer()
        return card_unit("killer", "player2", { 2, 1, 0 }, FLESHGRAFTER)
    end

    ---Activate `uid` the way a turn does.
    local function activate(uid)
        local owner = State.units[uid].owner
        State.active_player = owner
        State.activation_order = {
            last_player = (owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(uid)
        assert.are.equal(uid, State.current_activation and State.current_activation.unit_id, "PRECONDITION")
    end

    ---A lethal hit through a production damage caller (apply_damage, then the
    ---defeat check and Combat.process_defeat).
    local function kill(uid, killer_id)
        local completed = 0
        Combat.apply_damage_seq({ uid }, 50, { source = "attack", source_unit_id = killer_id }, killer_id, function()
            completed = completed + 1
        end)
        assert.are.equal(1, completed, "PRECONDITION: the damage reached its terminal")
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
        APSkills.reset()
        Legacies.reset()
        GameLog.reset()
        GameLog.register()
        State._decision_auto_resolver = function(entry)
            if entry.type == "die_roll" then
                return 10
            end
            return {}
        end
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.round = 2
        State.initiative = "player1"
        State.active_player = "player2"
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].echo = 0
            State.players[pk].mastery = 0
            State.players[pk].hand = {}
            State.players[pk].discard = {}
        end
        State.relic_deck = {}

        assert.are.equal(3, CARD_DB[COLLECTOR].echo_cost, "PRECONDITION: the Collector costs 3")
        assert.are.equal("relic", CARD_DB[HEART].card_type, "PRECONDITION: the Heart is a relic")

        said, defeats, to_hand_moves, to_discard_moves = {}, {}, {}, {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end
        Bridge.move_attachment_card_to_discard = function()
            return true
        end
        Bridge.move_card_to_hand = function(owner, guid)
            table.insert(to_hand_moves, { owner = owner, guid = guid })
        end
        Bridge.move_card_to_discard = function(owner, guid)
            table.insert(to_discard_moves, { owner = owner, guid = guid })
        end
        Bridge.return_standee_to_origin = function() end
        Bridge.return_relic_to_deck = function() end
        Bridge.spawn_husk = function() end
        Bridge.move_card_from_discard_to_banish = function()
            return true
        end
        EffectRegistry.reflow_attachment_cards = function()
            return 0
        end
        Events.on("on_unit_defeated", function(data)
            table.insert(defeats, data)
        end, { source_id = "s220_defeat_probe", priority = 9 })
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    it("fires on_unit_defeated exactly once, marked as a return to hand", function()
        local uid = carrier()
        local kid = killer()

        kill(uid, kid)

        assert.is_nil(State.units[uid], "the carrier left the table")
        assert.are.equal(1, #defeats, "one defeat event for one defeat")
        assert.are.equal(uid, defeats[1].unit_id)
        assert.are.equal("player1", defeats[1].owner)
        assert.are.equal(kid, defeats[1].killer_id)
        assert.is_true(defeats[1].returns_to_hand, "listeners can tell the card is not going to the discard")
    end)

    it("sends the card to its owner's hand, not the discard, physically too", function()
        local uid = carrier()
        kill(uid, killer())

        assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR), "the card is in its owner's hand")
        assert.are.equal(0, count_in(State.players.player1.discard, COLLECTOR), "and not in the discard pile")
        assert.are.equal(0, count_in(State.players.player2.hand, COLLECTOR), "never the opponent's hand")
        assert.are.same({ { owner = "player1", guid = "card_carrier" } }, to_hand_moves, "one physical move to hand")
        assert.are.same({}, to_discard_moves, "no physical move to the discard")
    end)

    it("pays the opponent once, charges the relic penalty once, spawns one husk", function()
        State.players.player1.mastery = 15
        local uid = carrier()
        kill(uid, killer())

        assert.are.equal(3, State.players.player2.mastery, "the Collector's cost, once")
        assert.are.equal(5, State.players.player1.mastery, "15 - 10 for losing the relic, once")
        assert.are.equal(1, count_in(State.relic_deck, HEART), "the Heart is at the bottom of the relic deck once")
        local husks = 0
        for _ in pairs(State.husks or {}) do
            husks = husks + 1
        end
        assert.are.equal(1, husks, "one husk at the death spot")
    end)

    it("says it in one chat line and one game-log line", function()
        local uid = carrier()
        kill(uid, killer())

        -- Every line that mentions the Heart, not only the tagged one (the
        -- relic's own "returns to deck on carrier defeat." line is dropped).
        local heart = lines_with(HEART)
        assert.are.equal(1, #heart, "one Heart line: " .. table.concat(heart, " || "))
        assert.are.equal(
            "[Everlasting Heart] Red "
                .. COLLECTOR
                .. " was defeated — Blue gains 3 mastery; the card returns to hand.",
            heart[1]
        )
        local logged = {}
        for _, l in ipairs(GameLog.lines()) do
            if l:find(COLLECTOR, 1, true) and l:find("is defeated", 1, true) then
                logged[#logged + 1] = l
            end
        end
        assert.are.equal(1, #logged, "one game-log line: " .. table.concat(logged, " | "))
        assert.is_truthy(
            logged[1]:find("Everlasting Heart: " .. COLLECTOR .. " (Red) is defeated by", 1, true),
            logged[1]
        )
        assert.is_truthy(logged[1]:find("and returns to Red's hand", 1, true), logged[1])
    end)

    it("Echoing (the carrier's own defeat ability) pays its owner once", function()
        local uid = carrier()
        kill(uid, killer())

        assert.are.equal(2, State.players.player1.echo, "Echoing 2, in the action phase")
    end)

    it("Essence Binder (the active killer) pays its owner once", function()
        local uid = carrier()
        local kid = killer()
        activate(kid)

        kill(uid, kid)

        assert.are.equal(2, State.players.player2.echo, "Essence Binder 2")
    end)

    it("Reap (the killer's item) pays its owner once, on top of the defeat's mastery", function()
        local uid = carrier()
        local kid = killer()
        assert.is_true(EffectRegistry.equip_attachment(kid, BLADE, "blade_card", { reason = "play" }), "PRECONDITION")

        kill(uid, kid)

        assert.are.equal(3 + 2, State.players.player2.mastery, "the cost 3 + Reap 2")
    end)

    it("logs the defeat for the activation, as a card that went to hand", function()
        local uid = carrier()
        local kid = killer()
        activate(kid)

        kill(uid, kid)

        local act = State.current_activation
        assert.are.equal(1, #act.defeated_allies, "the defeat is in the activation's log")
        assert.are.equal(COLLECTOR, act.defeated_allies[1].card_name)
        assert.is_true(act.defeated_allies[1].to_hand, "marked: the card went to its owner's hand")
        assert.is_true(
            Spells.quicken_holds("player1", { quicken = { condition = "ally_defeated" } }),
            "an ally WAS defeated (Ravenous Swarm)"
        )
        assert.is_false(
            Spells.quicken_holds("player1", { quicken = { condition = "unit_entered_discard" } }),
            "but no unit card entered a discard pile (Consume Carcass)"
        )
    end)

    it("Body Harvest finds nothing to banish, says so, and leaves an older copy alone", function()
        State.players.player1.discard = { COLLECTOR } -- a copy defeated in an earlier activation
        local uid = carrier()
        local kid = killer()
        activate(kid)
        kill(uid, kid)

        assert.is_false(JonruSpells.harvest_fallen("player1", COLLECTOR), "the defeated card is not in the discard")
        said = {}
        Spells._resolvers["body_harvest"]({}, { COLLECTOR, JonruSpells.HARVEST_NONE }, "player1")

        assert.are.equal(1, #lines_with("finds no unit defeated this activation"), table.concat(said, " | "))
        assert.are.same({ COLLECTOR }, State.players.player1.discard, "the older copy stays in the discard")
        assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR), "the returned card stays in hand")
    end)

    it("Death Undone offers nothing and takes nothing", function()
        State.players.player1.discard = { COLLECTOR }
        local uid = carrier()
        local kid = killer()
        activate(kid)
        kill(uid, kid)

        local slot = Spells.DEFINITIONS["Death Undone"].target_slots[1]
        assert.is_false(slot.card_filter(nil, COLLECTOR, {}, {}, "player1"), "the picker does not offer it")
        SpellsSwift._swift_resolvers["return_defeated"]({}, { COLLECTOR }, "player1")

        assert.are.same({ COLLECTOR }, State.players.player1.discard, "the older copy stays in the discard")
        assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR), "one copy in hand, not two")
    end)

    it("a carrier that is the active unit ends its activation and hands the turn on", function()
        local uid = carrier()
        activate(uid)

        kill(uid, nil)

        assert.is_nil(State.current_activation, "the activation of a defeated unit is torn down")
        assert.are.equal("player1", State.activation_order.last_player, "recorded for the hand-off")
        assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR))
        assert.are.equal(1, #defeats)
    end)

    it("a direct defeat (no lethal damage) of a carrier also returns the card to hand", function()
        local uid = carrier()
        State.units[uid].health = 0

        Combat.process_defeat(uid, nil, function() end)

        assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR))
        assert.are.equal(0, count_in(State.players.player1.discard, COLLECTOR))
        assert.are.equal(1, #defeats)
    end)

    it("a Reaper's Edge kill does not banish a Heart carrier: the card returns to hand", function()
        local uid = carrier()
        local kid = killer()
        assert.is_true(EffectRegistry.equip_attachment(kid, "Reaper's Edge", "edge_card", { reason = "play" }))

        kill(uid, kid)

        assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR))
        assert.is_falsy(defeats[1].banished)
    end)

    it("a Seeker carrier goes to its Seeker zone, not the hand", function()
        local uid = carrier(SEEKER, "seeker")
        kill(uid, killer())

        assert.are.equal(0, count_in(State.players.player1.hand, SEEKER))
        assert.are.equal(1, count_in(State.players.player1.seeker_zone, SEEKER))
        assert.are.equal(0, #lines_with("[Everlasting Heart]"))
    end)

    it("reload: a defeat caught mid-way still sends the card to hand, after the relic left the carrier", function()
        local uid = carrier()
        -- A trigger that holds the defeat open (a prompt nobody answered before the save).
        Events.on("on_unit_defeated", function(data)
            if data.unit_id == uid then
                table.insert(data.continuations, function() end)
            end
        end, { source_id = "s220_hold", priority = 8 })
        local kid = killer()
        Combat.apply_damage_seq({ uid }, 50, { source = "attack", source_unit_id = kid }, kid, function() end)
        assert.is_not_nil(State.units[uid], "PRECONDITION: the defeat is suspended")
        assert.is_true(State.units[uid]._defeating, "PRECONDITION: mid-defeat")
        -- The relic leaves the carrier before the save (Back for More takes it).
        EffectRegistry.unequip_attachment(uid, HEART, nil, { reason = "transfer" })

        local saved = State.serialize()
        State.init()
        Events.off("s220_hold")
        State.deserialize(saved)
        local u = State.units[uid]
        assert.is_not_nil(u, "PRECONDITION: the unit came back with the save")
        -- What flow.lua's reload sweep does for a flagged unit.
        u._defeating = nil
        Combat.process_defeat(uid, nil, function() end, { reload_settle = true })

        assert.is_nil(State.units[uid])
        assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR), "the card is in its owner's hand")
        assert.are.equal(0, count_in(State.players.player1.discard, COLLECTOR))
    end)

    it("finds the Heart in any attachment slot (an item equipped before the relic was claimed)", function()
        local uid = card_unit("carrier", "player1", { 0, 1, 0 }, COLLECTOR)
        assert.is_true(EffectRegistry.equip_attachment(uid, BLADE, "blade_card", { reason = "play" }), "PRECONDITION")
        assert.is_true(EffectRegistry.equip_attachment(uid, HEART, "heart_card", { reason = "play" }), "PRECONDITION")
        assert.are.equal(HEART, State.units[uid].attachments[2], "PRECONDITION: the Heart is in slot 2")

        kill(uid, killer())

        assert.is_true(defeats[1].returns_to_hand)
        assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR))
        assert.are.equal(0, count_in(State.players.player1.discard, COLLECTOR))
    end)

    it(
        "decided when the defeat starts: a successor that takes the relic mid-defeat leaves the card going to hand",
        function()
            local uid = carrier()
            local took = 0
            -- What Back for More / Convoke Fallen / Triumph Over Weakness do: a
            -- successor run in the defeat's window that moves the relic off the unit.
            Events.on("on_unit_defeated", function(data)
                if data.unit_id == uid and type(data.in_place) == "table" then
                    table.insert(data.in_place, {
                        source = "s220 successor",
                        run = function(id)
                            EffectRegistry.unequip_attachment(id, HEART, nil, { reason = "transfer" })
                            took = took + 1
                            return nil
                        end,
                    })
                end
            end, { source_id = "s220_successor", priority = 8 })

            kill(uid, killer())

            assert.are.equal(1, took, "PRECONDITION: the successor ran on the live path")
            assert.is_nil(State.units[uid])
            assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR), "the card still goes to hand")
            assert.are.equal(0, count_in(State.players.player1.discard, COLLECTOR))
        end
    )

    it("an Entrapped carrier sacrificed by Price of Devotion goes to its TRUE owner's hand", function()
        -- player2's carrier, controlled by player1 through Entrap the Mind (the
        -- flip: owner = controller, the marker keeps the true owner). The
        -- sacrifice is a defeat without damage, so Entrap's restore (on
        -- on_lethal_damage) never ran.
        local uid = card_unit("ctrl", "player2", { 0, 1, 0 }, COLLECTOR)
        assert.is_true(EffectRegistry.equip_attachment(uid, HEART, "heart_card", { reason = "play" }), "PRECONDITION")
        State.units[uid].owner = "player1"
        State.units[uid]._entrapped_true_owner = "player2"
        local saved = card_unit("saved", "player1", { 2, 1, 0 }, FLESHGRAFTER, 5)

        local done = 0
        SpellsSwift._swift_resolvers["price_of_devotion"]({}, { saved, uid, 5 }, "player1", {}, function()
            done = done + 1
        end)

        assert.are.equal(1, done, "PRECONDITION: the resolver ran to its end")
        assert.is_nil(State.units[uid], "the sacrifice was defeated")
        assert.are.equal(0, count_in(State.players.player1.hand, COLLECTOR), "never the controller's hand")
        assert.are.equal(1, count_in(State.players.player2.hand, COLLECTOR), "its true owner's hand")
        assert.are.same({ { owner = "player2", guid = "card_ctrl" } }, to_hand_moves, "the physical card too")
        local logged = {}
        for _, l in ipairs(GameLog.lines()) do
            if l:find("Everlasting Heart:", 1, true) then
                logged[#logged + 1] = l
            end
        end
        assert.are.equal(1, #logged)
        assert.is_truthy(logged[1]:find("returns to Blue's hand", 1, true), logged[1])
    end)

    it("the chat line has no mastery clause for an award of 0", function()
        Combat.say_heart_return("player1", COLLECTOR, 0)
        assert.are.same({ "[Everlasting Heart] Red " .. COLLECTOR .. " was defeated; the card returns to hand." }, said)
    end)

    describe("Chaotic Impulse ('whenever a defeated unit enters your discard pile')", function()
        local peeks
        before_each(function()
            Legacies._register_chaotic_impulse("player1")
            State.players.player1.deck = { "Fireball", "Fireball" }
            peeks = 0
            local orig = Phases._peek_top
            Phases._peek_top = function(pk, n)
                if pk == "player1" then
                    peeks = peeks + 1
                end
                return orig(pk, n)
            end
        end)

        it("does not trigger for a Heart carrier's defeat: its card goes to hand", function()
            local uid = carrier()
            kill(uid, killer())

            assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR), "PRECONDITION")
            assert.are.equal(0, peeks, "no card revealed")
        end)

        it("does not trigger for a carrier eaten by Gift of Flesh either", function()
            local uid = carrier()
            activate(card_unit("caster", "player1", { 0, 1, 4 }, FLESHGRAFTER))

            Spells._resolvers["gift_of_flesh"]({}, { uid }, "player1", function() end)

            assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR), "PRECONDITION")
            assert.are.equal(0, peeks, "no card revealed")
        end)

        it("control: it still triggers for an ordinary defeat", function()
            local uid = card_unit("plain", "player1", { 0, 1, 0 }, COLLECTOR)
            kill(uid, killer())

            assert.are.equal(1, count_in(State.players.player1.discard, COLLECTOR), "PRECONDITION")
            assert.is_true(peeks > 0, "the top card is revealed")
        end)
    end)

    describe("Gift of Flesh on a carrier ('It is defeated')", function()
        it("fires the defeat once and returns the card to hand", function()
            local uid = carrier()
            activate(uid)

            Spells._resolvers["gift_of_flesh"]({}, { uid }, "player1", function() end)

            assert.is_nil(State.units[uid])
            assert.are.equal(1, #defeats)
            assert.is_true(defeats[1].returns_to_hand)
            assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR))
            assert.are.equal(0, count_in(State.players.player1.discard, COLLECTOR))
            assert.are.same({ { owner = "player1", guid = "card_carrier" } }, to_hand_moves)
            local heart = lines_with(HEART)
            assert.are.same(
                { "[Everlasting Heart] Red " .. COLLECTOR .. " was defeated; the card returns to hand." },
                heart,
                "one Heart line, naming the carrier's own seat, no mastery clause"
            )
        end)

        it("logs the defeat as a card that went to hand: no quicken, no Body Harvest, no Death Undone", function()
            State.players.player1.discard = { COLLECTOR } -- a copy defeated in an earlier activation
            local uid = carrier()
            activate(card_unit("caster", "player1", { 0, 1, 4 }, FLESHGRAFTER))

            Spells._resolvers["gift_of_flesh"]({}, { uid }, "player1", function() end)

            local act = State.current_activation
            assert.are.equal(1, #act.defeated_allies, "PRECONDITION: the defeat is in the activation's log")
            assert.is_true(act.defeated_allies[1].to_hand, "marked: the card went to its owner's hand")
            assert.is_true(Spells.quicken_holds("player1", { quicken = { condition = "ally_defeated" } }))
            assert.is_false(
                Spells.quicken_holds("player1", { quicken = { condition = "unit_entered_discard" } }),
                "no unit card entered a discard pile"
            )
            assert.is_false(JonruSpells.harvest_fallen("player1", COLLECTOR), "Body Harvest finds nothing")
            local slot = Spells.DEFINITIONS["Death Undone"].target_slots[1]
            assert.is_false(slot.card_filter(nil, COLLECTOR, {}, {}, "player1"), "Death Undone offers nothing")
            SpellsSwift._swift_resolvers["return_defeated"]({}, { COLLECTOR }, "player1")
            assert.are.same({ COLLECTOR }, State.players.player1.discard, "the older copy stays in the discard")
            assert.are.equal(1, count_in(State.players.player1.hand, COLLECTOR), "one copy in hand, not two")
        end)
    end)

    -- S224 second fix pass (F-D, the owner's live report: a Heart carrier killed, the relic in neither deck, the card
    -- loose on the table). The live seeding took the relic out of the relic deck by hand and claimed no husk, so all
    -- four husks stayed on the board: the defeat finds no free husk, Endgame.spawn_husk refuses, and NEITHER deck
    -- moves (the S45 abort arm, by design) -- for a Heart carrier and for any other relic carrier alike. A real claim
    -- (Endgame.claim_relic) frees a husk first, and then both return the relic to the deck.
    describe("F-D: the relic's return with and without a free husk, Heart and not", function()
        local AEGIS = "Guardian's Aegis" -- real relic row
        local returned

        before_each(function()
            -- the husk tray's owner (Placement.spawn_husk_at), which Endgame.spawn_husk asks for a free husk; loaded
            -- afresh each time (the mock's restore drops a global made after its snapshot)
            package.loaded["placement"] = nil
            require("placement")
            assert.is_function(Placement and Placement.spawn_husk_at, "PRECONDITION: the tray's owner is loaded")
        end)

        ---Four husks in the tray; `on_board` of them on the board (in use).
        local function husks(on_board)
            State.husk_tray = { h1 = true, h2 = true, h3 = true, h4 = true }
            State.husks = {}
            for i = 1, on_board do
                State.husks["husk_" .. i] = { guid = "h" .. i, position = { 10 * i, 1, 10 }, active = true }
            end
        end

        local function relic_carrier(relic)
            local uid = card_unit("carrier", "player1", { 0, 1, 0 }, COLLECTOR)
            assert.is_true(EffectRegistry.equip_attachment(uid, relic, "relic_card", { reason = "play" }), relic)
            State.units[uid].relic_card_guid = "relic_card"
            return uid
        end

        local function defeat_with(relic, on_board)
            husks(on_board)
            returned = {}
            Bridge.return_relic_to_deck = function(guid)
                returned[#returned + 1] = guid
            end
            local uid = relic_carrier(relic)
            kill(uid, killer())
            assert.is_nil(State.units[uid], "the carrier was defeated")
        end

        for _, relic in ipairs({ HEART, AEGIS }) do
            it(relic .. ": no free husk (the live seeding): neither deck moves, said once", function()
                defeat_with(relic, 4)
                assert.are.equal(
                    0,
                    count_in(State.relic_deck, relic),
                    "not in the logical relic deck: " .. table.concat(said, " // ")
                )
                assert.are.same({}, returned, "the physical card is not moved either")
                assert.are.equal(1, #lines_with("Husk spawn aborted — relic " .. relic), table.concat(said, "\n"))
                assert.are.equal(0, #lines_with(relic .. " returns to deck"), "no return line")
            end)

            it(relic .. ": a free husk (a real claim freed one): both decks get the relic back", function()
                defeat_with(relic, 3)
                assert.are.equal(1, count_in(State.relic_deck, relic), "in the logical relic deck")
                assert.are.same({ "relic_card" }, returned, "the physical card flies back")
                assert.are.equal(0, #lines_with("Husk spawn aborted"), table.concat(said, "\n"))
                -- the Heart's own line replaces the "returns to deck" line (quiet_return); any other relic says it
                assert.are.equal(relic == HEART and 0 or 1, #lines_with(relic .. " returns to deck"))
            end)
        end
    end)
end)
