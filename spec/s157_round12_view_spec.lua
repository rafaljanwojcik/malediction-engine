-- S157 (agent bridge fix round 12b, the Lua side; review9 in scripts/cache/bridge_games/review9.md): the seat's view
-- (lua/agent_view.lua), the console's answer reply (scripts/agent_bridge/bridge.lua) and the engine's hand-browse
-- observer (lua/phases.lua). docs/dev/agent_bridge.md "Round 12b -- the Lua side".
--
--   S1  the Frenzied / Single Minded menu lists only what the engine's gate accepts, and says what it refuses
--   S2  the opponent's Liastrum Transmuter window is hand-gated (no line, no journal line)
--   B1  a raw-value answer and the bot's "generic" envelope are told by their public part; every spell cast is named
--   B2  a pick the card text reveals (Rippling Potential, Chaotic Impulse) is named
--   B3  the kill plan's cards-in-hand line between activations (the engine's check with the seat as caster)
--   E1  Mind Harvest: the caster alone is told the whole hand, once
--   B6  the deck clock: no clock after the game; round 1 has no Refresh; a deck-taking choice says what it does
--   B5  the seat's own deck as a sorted multiset; Duplicate with no copy left says so
--   B4  the equip bearers are the engine's; the equip picker's options are equips
--   B7  no false "moved to" for a spell's point, a move waiting on a prompt; the engine's reason in a re-prompt
--   B9  the Transmuter prompt's source and list; B11 Chaotic Impulse costs echo; B15 pending mastery

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local CLUMSY = "Fleshripper"
local BOOK = "Sacred Prayerbook"

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
end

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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function hidden(cards, what)
    return setmetatable({}, {
        __len = function()
            return #cards
        end,
        __index = function()
            error("the opponent's " .. what .. " was read", 2)
        end,
        __pairs = function()
            error("the opponent's " .. what .. " was walked", 2)
        end,
    })
end

local saved_resolve = nil

describe("S157 agent bridge round 12b (Lua)", function()
    before_each(function()
        _tts_mock.snapshot()
        saved_resolve = UI_Decision and UI_Decision.resolve
    end)
    after_each(function()
        if Events and Events.off then
            Events.off("agent_view_journal")
        end
        if UI_Decision and saved_resolve then
            UI_Decision.resolve = saved_resolve
        end
        if Bot then
            Bot.remote_options = nil
        end
        if State then
            State.bot_players = {}
            State.pending_decision = nil
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    -- -------------------------------------------------------------------------------------------------------------
    -- a small board: State.init and two units
    -- -------------------------------------------------------------------------------------------------------------

    local function small(me)
        State.init()
        State.round = 3
        State.current_phase = "action"
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 6, 1, 0 }, RAIDER)
        local AV = fresh_av()
        AV.C.me = me or "player1"
        return AV
    end

    it("S2. the opponent's Liastrum Transmuter answer makes no line and no journal line; a seat's own none", function()
        local AV = small("player1")
        AV.C.log = {
            "[OPP] liastrum_transmuter -> decline (act=nil)",
            "[OPP] liastrum_transmuter -> me {card_name=Unmake} (act=nil)",
            "[OPP] swift_reaction -> me decline (act=nil)",
            "[OPP] retaliation_offer -> do not retaliate (act=nil)",
        }
        AV.C.log_seat = { "player2", "player2", "player1", "player2" }
        -- catches: "[OPP] liastrum_transmuter -> decline": the window opens only with a castable spell in hand
        assert.is_nil(AV.seat_line(1))
        assert.is_nil(AV.seat_line(2))
        -- the seat's own decline is not news to it (its own answers are never its events)
        assert.is_nil(AV.seat_line(3))
        -- a public window stays told
        assert.truthy(tostring(AV.seat_line(4)):find("retaliation_offer", 1, true))
        -- the mod's journal: no line for the hand-gated prompt
        AV.install("player2")
        State.set_pending_decision({
            type = "liastrum_transmuter",
            player_key = "player1",
            context = {},
            callback = function() end,
        })
        UI_Decision.resolve("decline")
        assert.are.same({}, AV.journal_events("player2"))
    end)

    it("B1/B2/B13. a raw-value answer is told by its public part; a hidden card stays hidden", function()
        local AV = small("player2")
        local function line(ty, ctx, label, value, plain, hand)
            local d = { type = ty, context = ctx }
            local w = AV.opp_answer_text(d, label, value, plain or (label .. " {x}"), function(t)
                for _, c in ipairs(hand or {}) do
                    if t:find(c, 1, true) then
                        return true
                    end
                end
                return false
            end)
            AV.C.log = { "[OPP] " .. ty .. " -> " .. w .. " (act=nil)" }
            AV.C.log_seat = { "player1" }
            return AV.seat_line(1)
        end
        -- the menu's cast by a raw value: the spell is named (its cast is public)
        local s = line(
            "action_choose_action",
            {},
            "me",
            { action = "spell", card_name = "Writhing Pain" },
            nil,
            { "Writhing Pain" }
        )
        assert.are.equal("[OPP] action_choose_action -> cast Writhing Pain", s)
        -- its target prompt: S314 (triage6 L1, amended on purpose): a CHANNEL's target is chosen before its counter
        -- window, which shows no targets (S289 ruling); the other seat is told it at the resolve
        -- (AB.spell_resolved_line), never by this answer line
        s = line("action_select_spell_target", { card_name = "Writhing Pain" }, "me", { target_id = "T" })
        assert.is_nil(s)
        -- a point: its coordinates (S164, amended for review12d D1: a spell's prompts make a line only after the
        -- seat's menu step named the cast in the open; each spell below is cast from the menu first)
        line("action_choose_action", {}, "me", { action = "spell", card_name = "Telekinesis" })
        s = line(
            "action_select_spell_slot_position",
            { card_name = "Telekinesis" },
            "me",
            { destination = { 1, 1, 2 } }
        )
        assert.are.equal("[OPP] action_select_spell_slot_position -> to (1.0,2.0) (for Telekinesis)", s)
        -- a yes / no envelope: a decline says so (it read "-> generic", taken for a reduced hit)
        s = line("distract", {}, "generic", { distract = false })
        assert.are.equal("[OPP] distract -> decline distract", s)
        -- a card picked from the hand outside a public play stays hidden
        line("action_choose_action", {}, "me", { action = "spell", card_name = "Mind Harvest" })
        s = line(
            "action_select_spell_slot_card_name",
            { card_name = "Mind Harvest" },
            "me",
            { card_name = "Unmake" },
            "me {card_name=Unmake}"
        )
        assert.are.equal("[OPP] action_select_spell_slot_card_name -> (a hidden choice)", s)
        -- a card the answer names, of a type whose pick is not public (and not in the hand: a deck pick), stays a
        -- mark the reader redacts
        AV.C.log = {
            "[OPP] some_deck_pick -> " .. AV.opp_answer_text(
                { type = "some_deck_pick", context = {} },
                "me",
                { card_name = "Unmake" },
                "me {card_name=Unmake}"
            ) .. " (act=nil)",
        }
        AV.C.log_seat = { "player1" }
        assert.are.equal("[OPP] some_deck_pick -> (a hidden choice)", AV.seat_line(1))
        -- a pick the card's text reveals (Rippling Potential: "search your deck ... and reveal them") is named
        line("action_choose_action", {}, "me", { action = "spell", card_name = "Rippling Potential" })
        s = line(
            "action_select_spell_slot_card_name",
            { card_name = "Rippling Potential" },
            "me",
            { card_name = "Trample Through" }
        )
        assert.truthy(s:find("Trample Through (for Rippling Potential)", 1, true), s)
        -- Chaotic Impulse's revealed card is public ("reveal the top card of your deck")
        s = line("chaotic_impulse", { card = "Adrenaline Rush" }, "generic", { play = true })
        assert.truthy(s:find("play (revealed: Adrenaline Rush)", 1, true), s)
        -- a bare "generic" left at the end of a line (an untold envelope) reads "answered"
        AV.C.log = { "[OPP] distract -> generic {weird=1} (act=nil)" }
        AV.C.log_seat = { "player1" }
        assert.are.equal("[OPP] distract -> answered", AV.seat_line(1))
    end)

    it("B1. every spell cast is a public line by name and target (a channel too, not only a swift)", function()
        local AV = small("player2")
        AV.C.log = {}
        AV.install_claim_log()
        Events.fire("on_spell_played", {
            player_key = "player1",
            card_name = "Writhing Pain",
            card_type = "channel",
            targets = { "T" },
        })
        local got = nil
        for i = 1, #AV.C.log do
            local s = AV.seat_line(i)
            if s and s:find("Writhing Pain", 1, true) then
                got = s
            end
        end
        assert.truthy(got, table.concat(AV.C.log, " | "))
        -- S314 (triage6 L1, amended on purpose): a channel's cast line names no target (its counter window shows
        -- none); the resolve names it
        assert.truthy(got:find("casts Writhing Pain (channel)", 1, true), got)
        assert.is_nil(got:find(" on ", 1, true), got)
        Events.fire("on_spell_resolved", {
            player_key = "player1",
            card_name = "Writhing Pain",
            card_type = "channel",
            targets = { "T" },
            cancelled = false,
        })
        local res = AV.seat_line(#AV.C.log)
        assert.truthy(res:find("Writhing Pain targets " .. AV.code("T"), 1, true), res)
    end)

    it("E1. Mind Harvest: the caster alone is told the whole enemy hand, once; the other seat never", function()
        local AV = small("player1")
        AV.install("player1")
        local act = State.units.R
        assert(act, "precondition")
        Actions.begin_activation("R")
        State.players.player1.hand = { "Mind Harvest" }
        State.players.player1.echo = 10
        State.players.player2.hand = { RAIDER, "Unmake", "Writhing Pain" }
        -- the engine's own cast door and walk (Phases._action_spell -> the reveal_hidden slot's browse)
        Phases._action_spell("player1", "Mind Harvest", nil)
        local d = State.pending_decision
        assert(d and d.type == "action_select_spell_slot_card_name", "precondition: the browse is up")
        -- the picker paints the unit cards only (the engine's filter); the caster's line has the whole hand
        local red = AV.journal_events("player1")
        local hit = nil
        for _, s in ipairs(red) do
            if s:find("[private", 1, true) then
                hit = s
            end
        end
        assert.truthy(hit, table.concat(red, " | "))
        assert.truthy(hit:find(RAIDER .. ", Unmake, Writhing Pain", 1, true), hit)
        assert.truthy(hit:find("MIND HARVEST", 1, true), hit)
        -- told once: the next read has no such line (never shown again as the hand's current contents)
        for _, s in ipairs(AV.journal_events("player1")) do
            assert.falsy(s:find("[private", 1, true), s)
        end
        -- the other seat: no private line, and none of the hand's cards named by it
        AV.C.me = "player2"
        for _, s in ipairs(AV.journal_events("player2")) do
            assert.falsy(s:find("[private", 1, true), s)
            assert.falsy(s:find("Unmake", 1, true), s)
        end
        -- the console's events read the same private record: the caster's seat only
        AV.note_reveal("player1", "player2", { "Unmake" }, "Mind Harvest")
        AV.C.log = {}
        AV.C.me = "player2"
        assert.are.same({}, AV.events())
        AV.C.me = "player1"
        local ev = AV.events()
        assert.are.equal(1, #ev)
        assert.truthy(ev[1]:find("Unmake", 1, true))
        -- the offer probe (a menu build reads the same pile) tells nothing: only the walk's announce calls it
        local seen = 0
        Phases.hand_browse_observer = function()
            seen = seen + 1
        end
        Phases._slot_has_candidates(
            "player1",
            Spells.DEFINITIONS["Mind Harvest"],
            Spells.DEFINITIONS["Mind Harvest"].target_slots[1],
            nil
        )
        assert.are.equal(0, seen)
    end)

    it("B6. no clock once the game is over; a deck-taking choice says what it does to the clock", function()
        local AV = small("player1")
        local p1 = State.players.player1
        p1.deck = {}
        for i = 1, 23 do
            p1.deck[i] = (i % 2 == 0) and RAIDER or "Unmake"
        end
        State.players.player2.deck = {}
        for i = 1, 23 do
            State.players.player2.deck[i] = RAIDER
        end
        assert.is_table(AV.view(nil).clock)
        State.game_result = { winner = "player2", reason = "deck" }
        -- catches: "short at the R14 Refresh" read after the game ended at R13
        assert.is_nil(AV.view(nil).clock)
        State.game_result = nil
        -- round 1 has no Refresh: 23 cards in setup come up short at R13, as at deploy.
        -- Amended in round 13 (review10a B16 (10)): the fixture's 23 cards stand for a deck whose opening hand is
        -- drawn, so the seat holds that hand (a setup hand of 0 still draws 7 from its deck: the clock counts it)
        State.round, State.current_phase = 1, "setup"
        local saved_hand = p1.hand
        p1.hand = { RAIDER, RAIDER, RAIDER, RAIDER, RAIDER, RAIDER, RAIDER }
        assert.are.equal(13, AV.clock("player1").me.short_round)
        p1.hand = saved_hand
        State.current_phase = "deploy"
        assert.are.equal(13, AV.clock("player1").me.short_round)
        -- R3, action: 23 cards are short at R15; taking 2 (Rippling Potential) makes it R14
        State.round, State.current_phase = 3, "action"
        -- S320 (fix brief): the deck end 12 rounds away: only the cards taken, no Refresh rounds
        local f = AV.deck_take_fact("player1", 2, true)
        assert.are.equal("DECK: this takes up to 2 cards off your deck (23 -> 21)", f)
        -- (the near case, with the Refresh rounds: spec/s320_triage8_view_spec.lua "deck_take_fact")
        -- Chaotic Impulse's discard of a revealed non-spell is a public line with the deck it left
        AV.install("player2")
        table.remove(p1.deck, 1)
        Events.fire("on_card_discarded", { player_key = "player1", card_name = RAIDER, source = "chaotic_impulse" })
        local ev = AV.journal_events("player2")
        assert.truthy(
            table.concat(ev, "|"):find(
                "reveals " .. RAIDER .. " from the top of its deck and discards it (not a spell; deck now 22)",
                1,
                true
            ),
            table.concat(ev, "|")
        )
        -- the clock lists the known deck-takers (Chaotic Impulse on the seat's Legacy)
        p1.legacy_card = "Effigy of Chaos"
        local ck = AV.clock("player1")
        assert.truthy(table.concat(ck.me.deck_takers or {}, "|"):find("Chaotic Impulse (Legacy)", 1, true))
    end)

    it("B5. the seat's own deck as a sorted multiset; the other seat's deck is never read", function()
        local AV = small("player1")
        State.players.player1.deck = { "Unmake", RAIDER, "Unmake", "Writhing Pain" }
        State.players.player2.deck = hidden({ "a", "b" }, "deck")
        local r = AV.query({ op = "deck" })
        assert.are.same({
            { card = RAIDER, n = 1 },
            { card = "Unmake", n = 2 },
            { card = "Writhing Pain", n = 1 },
        }, r.deck)
        assert.truthy(r.text:find("YOUR DECK (4 cards", 1, true), r.text)
        -- Duplicate: no copy of the ally's card left in the deck: the engine's search (by name) finds nothing
        local miss = AV.search_miss_target("player1", "Duplicate", "R")
        assert.is_nil(miss, "precondition: a Raider copy is in the deck")
        State.players.player1.deck = { "Unmake" }
        miss = AV.search_miss_target("player1", "Duplicate", "R")
        assert.truthy(tostring(miss):find("no copy of " .. RAIDER .. " in your deck", 1, true), tostring(miss))
        State.players.player1.hand = { "Duplicate" }
        Actions.begin_activation("R")
        assert.truthy(tostring(AV.search_miss("player1", "Duplicate")):find("no copy of " .. RAIDER, 1, true))
        State.players.player1.deck = { RAIDER }
        assert.is_nil(AV.search_miss("player1", "Duplicate"))
    end)

    it(
        "B4. the equip select lists only the bearers the engine accepts (no Clumsy unit); the picker's are equips",
        function()
            local AV = small("player1")
            State.current_phase = "deploy"
            card_unit("C", "player1", { 8, 1, 4 }, CLUMSY)
            State.players.player1.hand = { BOOK }
            State.players.player1.echo = 10
            local item = {
                pk = "player1",
                kind = "decision",
                decision = { type = "deploy_equip_select", player_key = "player1", context = {} },
            }
            local opts = AV.options(item)
            local on = {}
            for _, o in ipairs(opts) do
                if o.kind == "equip" then
                    on[#on + 1] = o.target
                end
            end
            -- catches: "equip Sacred Prayerbook on M2 (Fleshripper)" listed, then "Target no longer valid"
            assert.are.same({ AV.code("R") }, on)
            -- the picker after the drop: each bearer option is the equip it is, by the item prompt's label form
            local t = {
                pk = "player1",
                kind = "decision",
                decision = {
                    type = "deploy_equip_target",
                    player_key = "player1",
                    context = { item_name = BOOK, valid_targets = { { unit_id = "R" } } },
                },
            }
            local o2 = AV.options(t)
            local hit = nil
            for _, o in ipairs(o2) do
                if o.target == AV.code("R") then
                    hit = o
                end
            end
            assert.truthy(hit)
            assert.are.equal("equip", hit.kind)
            assert.are.equal("equip " .. BOOK .. " on " .. AV.code("R") .. " (" .. RAIDER .. ")", hit.label)
        end
    )

    it(
        "B9/B11. the Transmuter prompt names its source and list; Chaotic Impulse costs echo and keeps a spell on top",
        function()
            local AV = small("player1")
            State.players.player1.legacy_card = "Liena, Who Dreams"
            State.players.player1.echo = 4
            local s = AV.legacy_prompt_info("player1", "liastrum_transmuter", { playable = { "Unmake" }, discount = 2 })
            assert.truthy(s:find("LIASTRUM TRANSMUTER (your Legacy Liena, Who Dreams)", 1, true), s)
            assert.truthy(s:find("the spells it lets you play now, each 2 echo less: Unmake (5 -> 3 echo)", 1, true), s)
            assert.truthy(s:find("you have 4 echo", 1, true), s)
            State.players.player1.legacy_card = "Effigy of Chaos"
            State.players.player1.deck = { "Unmake", RAIDER, RAIDER }
            s = AV.legacy_prompt_info("player1", "chaotic_impulse", { card = "Unmake" })
            -- catches: "play it now, or it is discarded" (the engine charges the echo and keeps a spell on top)
            assert.truthy(
                s:find("play it now paying its echo (5; you have 4), or it stays on top of your deck", 1, true),
                s
            )
            assert.falsy(s:find("discarded", 1, true), s)
            assert.truthy(s:find("DECK: playing it takes 1 card off your deck (3 -> 2)", 1, true), s)
        end
    )

    it("shapes core.py reads: the private line's seat, the deck query's cards, the shooters' reach", function()
        local AV = small("player1")
        AV.note_reveal("player1", "player2", { "Unmake" }, "Mind Harvest")
        AV.C.log = {}
        local ev = AV.events()
        assert.truthy(ev[1]:find("^%[private player1%] MIND HARVEST"), ev[1])
        State.players.player1.deck = { "Unmake", "Unmake" }
        assert.are.same({ { card = "Unmake", n = 2, type = "channel", cost = 5 } }, AV.query({ op = "deck" }).cards)
        -- a shooter: RNG now and RNG plus its moves' inches, by the engine's stats
        State.units.T.stats.rng = 8
        local th = AV.threats()
        local row = nil
        for _, x in ipairs(th.ranged_reach or {}) do
            if x.id == AV.code("T") then
                row = x
            end
        end
        assert.truthy(row, AV.json(th.ranged_reach))
        local moves, spd = AV.moves_left("T")
        assert.are.equal(8, row.rng)
        -- round 17 (review14d M2): moves THEN an attack: the attack spends one of the moves' AP
        assert.are.equal(8 + (moves - 1) * spd, row.move_reach)
    end)

    it("B16 (7)/(14)/(18). a stack refusal names the base; combos with no unit; Phasing", function()
        local AV = small("player1")
        local s = AV.explain_reason("Invalid move: would stack on another unit", "R", { 0.2, 1, 0 })
        assert.truthy(s:find("would overlap " .. AV.code("T") .. " (" .. RAIDER .. ")", 1, true), s)
        -- Phasing is a trait (a unit's own, or an item's grant)
        card_unit("shade_1", "player1", { -8, 1, -8 }, "Umberland Shade")
        local tr = table.concat(AV.traits("shade_1"), "|")
        assert.truthy(tr:find("Phasing", 1, true), tr)
        -- combos with no unit and no activation of the seat: its first unit not yet activated
        local cr = AV.query({ op = "combos" })
        assert.truthy(tostring(cr.text):find("(no unit named: " .. AV.code("R"), 1, true), AV.json(cr))
        -- amended round 12c (review9b N5): delegated ruling 21 (scripts/cache/bridge_games/RULINGS_LOG.md) makes a paid
        -- Andravon's Protection public (the discarded card and the damage prevented); it was "(a hidden choice)"
        local w = AV.opp_answer_text(
            { type = "andravons_protection", context = { target_id = "R", damage = 6, prevent = 3 } },
            "me",
            { card_name = "Unmake" },
            "me {card_name=Unmake}"
        )
        AV.C.log = { "[OPP] andravons_protection -> " .. w .. " (act=nil)" }
        AV.C.log_seat = { "player2" }
        assert.truthy(AV.seat_line(1):find("discards Unmake: prevents 3 of 6 damage", 1, true), AV.seat_line(1))
    end)

    it("B15. a defeat still resolving shows the mastery the engine will pay", function()
        local AV = small("player2")
        State.units.R._defeating = true
        local m = Combat.defeat_mastery(RAIDER)
        local s = AV.mastery_pending("player2")
        assert.truthy(
            tostring(s):find(AV.code("R") .. " (" .. RAIDER .. "): +" .. m .. " for you", 1, true),
            tostring(s)
        )
        assert.truthy(AV.mastery_pending("player1"):find("+" .. m .. " for the enemy", 1, true))
        State.units.R._defeating = nil
        assert.is_nil(AV.mastery_pending("player2"))
    end)

    it(
        "B16 (3)/(4). a position prompt lists the points the prompt's own check accepts round the unit it moves",
        function()
            local AV = small("player1")
            local ux, uz = 6, 0
            local d = {
                type = "action_select_spell_slot_position",
                player_key = "player1",
                context = {
                    card_name = "Telekinesis",
                    unit_id = "R",
                    -- Telekinesis' landing: within 5" of the unit (a stand-in for Phases.spell_position_check)
                    check = function(p)
                        local dd = Movement.to_inches(math.sqrt((p[1] - ux) ^ 2 + (p[3] - uz) ^ 2))
                        return dd <= 5 and dd >= 4.5
                    end,
                },
            }
            local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
            local pts = 0
            for _, o in ipairs(opts) do
                if o.kind == "point" then
                    pts = pts + 1
                    local dd = Movement.to_inches(math.sqrt((o.x - ux) ^ 2 + (o.z - uz) ^ 2))
                    assert.is_true(dd <= 5.1 and dd >= 4.4, o.label)
                end
            end
            -- catches: only points next to units (none of them in the 2.5..5" ring here)
            assert.is_true(pts >= 4, tostring(pts))
        end
    )

    -- -------------------------------------------------------------------------------------------------------------
    -- a real game (seed 7) stopped at player1's action menu in round 2
    -- -------------------------------------------------------------------------------------------------------------

    describe("on a real game", function()
        local AB
        -- S187 (amended): this seed-7 game is played with the S187 play keys off. With them on, player1's first
        -- round-2 menu is the Armored Revenant's (not the Valcarist Priest's), engaged, and the bot's generic
        -- "first target" rows -- which the real C.offered drops (AB.is_dead_answer) and this spec's identity
        -- C.offered keeps -- fail the gate checks below. Measured: the same rows with the S187 keys off at that
        -- menu, so it is the board, not an S187 menu fault.
        local S187_OFF = {}
        for _, k in ipairs(Bot.S187_KEYS or {}) do
            S187_OFF[k] = true
        end
        before_each(function()
            Game.play_one({
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard", off = S187_OFF },
                p2 = { seeker = "thundersteps", level = "hard", off = S187_OFF },
                max_rounds = 3,
                freeze = function()
                    local x = State.pending_decision
                    return x ~= nil
                        and x.type == "action_choose_action"
                        and x.player_key == "player1"
                        and (State.round or 1) >= 2
                end,
            })
            assert(State.pending_decision, "the game reached player1's action menu")
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player1",
                log = {},
                offered = function(_, list)
                    return list
                end,
            })
            AB = dofile("scripts/agent_bridge/bridge.lua")
            AB._rc = {}
        end)
        after_each(function()
            if AB then
                AB._rc = nil
            end
        end)

        local function enemy()
            local ids = {}
            for uid, u in pairs(State.units) do
                if u.owner == "player2" and u.position and (u.health or 1) > 0 then
                    ids[#ids + 1] = uid
                end
            end
            table.sort(ids)
            return ids[1]
        end

        it("S1. under the Frenzied duty the menu holds only what the engine's gate accepts, and says so", function()
            local d = State.pending_decision
            local item = { pk = "player1", kind = "decision", decision = d }
            local act = State.current_activation
            -- precondition: the same menu without the duty lists the end (the filter is the cause below)
            local before = AB.options(item)
            local had_end = false
            for _, o in ipairs(before) do
                had_end = had_end or o.kind == "end"
            end
            assert.is_true(had_end, "precondition: an end option")
            act.frenzied_must_charge = true
            act.charged_this_activation = nil
            act.ap = 2
            local real = Movement.can_charge_any
            Movement.can_charge_any = function()
                return true
            end
            local ok, err = pcall(function()
                assert.is_true(Actions.frenzied_charge_required(act.unit_id), "precondition: the duty holds")
                local res = AB._l.describe({ pk = "player1", kind = "decision", decision = d })
                for _, o in ipairs(res.options) do
                    -- every listed option passes the engine's own gate
                    assert.is_nil(Phases.action_gate_refusal(act.unit_id, o.kind), o.label)
                    -- catches: "2=end activation" offered while Actions.end_activation refuses it
                    assert.are_not.equal("end", o.kind, o.label)
                    assert.are_not.equal("move", o.kind, o.label)
                    assert.are_not.equal("skill", o.kind, o.label)
                end
                assert.truthy(res.info:find("refuses its end, move, shift, attack and skills", 1, true), res.info)
                assert.truthy(res.info:find("Channels before charging? A: Yes.", 1, true), res.info)
                -- catches: "must charge an enemy before it may do anything else" (a channel is allowed first)
                assert.falsy(res.info:find("before it may do anything else", 1, true), res.info)
                assert.truthy(res.info:find("NOT OFFERED (the engine refuses them now): ", 1, true), res.info)
                assert.truthy(res.info:find("end activation (Frenzied: must charge an enemy)", 1, true), res.info)
            end)
            Movement.can_charge_any = real
            act.frenzied_must_charge = nil
            assert(ok, tostring(err))
        end)

        it("S1. a Single Minded unit locked into attacks is offered no move, with the engine's reason", function()
            local d = State.pending_decision
            local act = State.current_activation
            act.single_minded = true
            act.sm_choice = "attack"
            AB.cur.full_item = nil
            local res = AB._l.describe({ pk = "player1", kind = "decision", decision = d })
            for _, o in ipairs(res.options) do
                assert.are_not.equal("move", o.kind, o.label)
                assert.are_not.equal("shift", o.kind, o.label)
                assert.is_nil(Phases.action_gate_refusal(act.unit_id, o.kind), o.label)
            end
            assert.truthy(
                tostring(res.info):find("Single Minded: locked into attack this activation", 1, true),
                tostring(res.info)
            )
            act.single_minded, act.sm_choice = nil, nil
        end)

        it(
            "B3. between activations the kill plan's cards line judges the seat's own hand as at its next activation",
            function()
                local t = enemy()
                local p1 = State.players.player1
                local hand0, echo0 = p1.hand, p1.echo
                p1.hand = { "Unmake" }
                p1.echo = 20
                local act0 = State.current_activation
                local au = State.units[act0.unit_id]
                local exh0 = au.exhausted
                au.exhausted = false
                -- between activations: no activation runs (the engine's check alone refuses every card for that)
                State.current_activation = nil
                assert.is_false(Spells.can_play_spell("player1", "Unmake").valid, "precondition")
                local ok, res = pcall(AB.kill_plan, t)
                local act_after, probe = State.current_activation, AB._act_probe
                State.current_activation = act0
                au.exhausted = exh0
                p1.hand, p1.echo = hand0, echo0
                assert(ok, tostring(res))
                -- catches: the line never printed between activations (0 hits in four trails)
                assert.truthy(
                    res.text:find(
                        "cards in hand (not in the chance above, castable as at your next activation",
                        1,
                        true
                    ),
                    res.text
                )
                assert.truthy(res.text:find("Unmake (5): takes", 1, true), res.text)
                -- the check put everything back
                assert.is_nil(act_after)
                assert.is_nil(probe)
            end
        )

        it(
            "B7. a spell's point moves nothing of the unit; a move held by a prompt is not 'moved to' its start",
            function()
                local d = State.pending_decision
                local act = State.current_activation
                local uid = act.unit_id
                local u = State.units[uid]
                local x0, z0 = u.position[1], u.position[3]
                local sent = {}
                local c = rawget(_G, "C")
                c.shapes = {
                    refused = function()
                        return false
                    end,
                }
                c.pending = { pk = "player1", kind = "decision", decision = d }
                AB.cur.id = AB.cur.id or 0
                local opp_item = {
                    pk = "player2",
                    kind = "decision",
                    decision = { type = "retaliation_offer", player_key = "player2" },
                }
                -- a blast centre (a spell slot position) at another point: the caster does not move
                c.pending.decision =
                    { type = "action_select_spell_slot_position", player_key = "player1", context = { unit_id = uid } }
                rawset(_G, "send", function(v)
                    sent[#sent + 1] = v
                    -- (the opponent decides next: a move of this unit held by it would be "waiting")
                    c.pending = opp_item
                end)
                local r = Game.Intent.json_decode(
                    AB.call(Game.json({ op = "answer", value = { destination = { x0 + 3, 1.1, z0 } } }))
                )
                assert.is_nil(r.moved_to, Game.json(r))
                assert.is_nil(r.move_waiting, Game.json(r))
                -- the same point by its listed option (kind "point")
                local spt = {
                    pk = "player1",
                    kind = "decision",
                    decision = {
                        type = "action_select_spell_slot_position",
                        player_key = "player1",
                        context = { unit_id = uid },
                    },
                }
                c.pending = spt
                AB.cur.full_item = spt
                AB.cur.full = {
                    { code = "1", kind = "point", label = "point", send = { destination = { x0 + 3, 1.1, z0 } } },
                }
                r = Game.Intent.json_decode(AB.call(Game.json({ op = "answer", code = "1" })))
                assert.is_nil(r.moved_to, Game.json(r))
                assert.is_nil(r.move_waiting, Game.json(r))
                -- a move step the engine holds on the enemy's free hit: the unit is still at its start
                c.pending = { pk = "player1", kind = "decision", decision = d }
                rawset(_G, "send", function(v)
                    sent[#sent + 1] = v
                    c.pending = opp_item
                end)
                r = Game.Intent.json_decode(
                    AB.call(
                        Game.json({ op = "answer", value = { action = "move", destination = { x0 + 1, 1.1, z0 } } })
                    )
                )
                -- catches: "M13 moved to (5.4,8.6)" for a move that had not happened
                assert.is_nil(r.moved_to, Game.json(r))
                assert.is_table(r.move_waiting, Game.json(r))
                assert.truthy(r.move_waiting.text:find("has not moved yet", 1, true))
                -- a move that lands: its end point
                c.pending = { pk = "player1", kind = "decision", decision = d }
                rawset(_G, "send", function(v)
                    u.position = { v.destination[1], 1.1, v.destination[3] }
                    c.pending = { pk = "player1", kind = "decision", decision = d }
                end)
                r = Game.Intent.json_decode(
                    AB.call(
                        Game.json({ op = "answer", value = { action = "move", destination = { x0 + 1, 1.1, z0 } } })
                    )
                )
                u.position = { x0, u.position[2], z0 }
                assert.is_table(r.moved_to, Game.json(r))
                -- a re-prompted point: the engine's own reason line, not the dump of the answer
                c.shapes.refused = function()
                    return true
                end
                c.pending = {
                    pk = "player1",
                    kind = "decision",
                    decision = { type = "action_select_spell_slot_position", player_key = "player1", context = {} },
                }
                rawset(_G, "send", function()
                    c.log[#c.log + 1] = "Telekinesis: that point is blocked by terrain"
                    c.log[#c.log + 1] = "(table {destination=<table>}) -- re-prompting"
                end)
                r = Game.Intent.json_decode(
                    AB.call(Game.json({ op = "answer", value = { destination = { 0, 1.1, 0 } } }))
                )
                rawset(_G, "send", nil)
                assert.truthy(tostring(r.reason):find("that point is blocked by terrain", 1, true), tostring(r.reason))
                assert.falsy(tostring(r.reason):find("table {", 1, true), tostring(r.reason))
            end
        )
    end)
end)
