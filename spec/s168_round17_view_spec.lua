-- S168 (agent bridge round 17, the Lua side of reviews 14a-14d in scripts/cache/bridge_games/): the seat's view
-- facts (lua/agent_view.lua) and the console's cast hold (scripts/play_console/helpers.lua). docs/dev/agent_bridge.md
-- "Round 17 -- the Lua side".
--
--   J1        the hit window's damage is the hit's (trigger_context.result.damage): lethal seen; no raw table
--   J4        Spell Immunity of the unit a swift affects without targeting it, on the swift row
--   M1 K7     nothing of a cast reaches the other seat before it is played (console lines, refusals, journal)
--   L1        the deck clock fact on the optional-draw prompt's draw row and INFO
--   J2 J3 K8  RACE: a side ahead lists no "worth 1+" defeats; a carrier's net; one own defeat ends the game
--   M2        ENEMY RANGED REACH: a move, then the attack (one move fewer than its moves)
--   M3 M4 J6  the summed exposure of an own unit (now and next activation), on landings, end rows and threats
--   M7 L4     a move ending in Hazardous; a move taking the last denier out of deny reach
--   M5        Trample Through's FULL rows get the passes-over facts; "NO legal point passes over"
--   J13 K13   Ark's Vision's reveal, Jinx's discard and Warding Insight's placement as public words

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"
local ARTILLERIST = "Conclave Artillerist"
local FLESHRIPPER = "Fleshripper"
local LONDRIEL = "Londriel, Spellwarden"
local CROSSBOW = "Citadel Crossbowman"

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

describe("S168 agent bridge round 17 (Lua view facts)", function()
    local saved = {}
    before_each(function()
        _tts_mock.snapshot()
        saved = { hazard = Bot.hazard_cost, act = Bot._act, resolve = Bot._resolve }
    end)
    after_each(function()
        Bot.hazard_cost = saved.hazard
        Bot._act = saved.act
        Bot._resolve = saved.resolve
        if State then
            State.bot_players = {}
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
            State.terrain_pieces = {}
            State.husks = {}
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    local function base()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        State.terrain_pieces = {}
    end

    local function av(me)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        AV._exp_cache = nil
        return AV
    end

    it("fixtures: the cards these examples rest on", function()
        assert.are.equal("graze_and_move", Spells.DEFINITIONS["Disembody"].effect)
        assert.are.equal("swift", Spells.DEFINITIONS["Disembody"].spell_type)
        local function has(card, sk)
            for _, s in ipairs(CARD_DB[card].skills or {}) do
                if s.name == sk then
                    return true
                end
            end
            return false
        end
        assert.is_true(has(LONDRIEL, "Spell Immunity"))
        assert.is_false(has(ARTILLERIST, "Spell Immunity"))
        assert.is_false(has(FLESHRIPPER, "Resistance"))
        assert.are.equal(10, CARD_DB[ARTILLERIST].stats.range)
    end)

    -- the real hit_scored context of v31 n=272 (decisions.jsonl): the damage is in trigger_context.result
    local function hit_window(att, tgt, dmg)
        return {
            type = "swift_reaction",
            player_key = "player2",
            context = {
                available_swifts = { "Disembody" },
                window_type = "hit_scored",
                trigger_context = {
                    attack_type = "ranged",
                    attacker_id = att,
                    target_id = tgt,
                    result = {
                        acc = 2,
                        bonus_damage = 0,
                        damage = dmg,
                        def = 12,
                        die_value = 14,
                        is_critical = false,
                        result_type = "hit",
                        total = 16,
                    },
                },
            },
        }
    end

    it("J1. a hit window reads the hit's damage: a lethal hit is lethal; the line has no table address", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, ARTILLERIST)
        card_unit("T", "player2", { 0, 1, 8 }, FLESHRIPPER, 2)
        local AV = av("player2")
        State.current_activation = { unit_id = "A", ap_remaining = 1 }
        local st = AV.prompt_stakes(hit_window("A", "T", 3))
        assert.are.equal(3, st.damage)
        assert.is_true(st.lethal)
        assert.is_nil(tostring(st.attacks_note):find("table:", 1, true), st.attacks_note)
        assert.truthy(st.attacks_note:find("the hit: 3", 1, true), st.attacks_note)
        assert.truthy(st.attacks_note:find("hit for 3", 1, true), st.attacks_note)
        -- the graze Disembody would make it: POW 3/1 graze 1, not lethal on hp 2
        assert.are.equal(1, st.graze_damage)
        assert.truthy(st.attacks_note:find("as a graze it would deal 1 (not lethal)", 1, true), st.attacks_note)
        -- a hit that does not kill: not lethal
        State.units.T.health = 9
        st = AV.prompt_stakes(hit_window("A", "T", 3))
        assert.is_false(st.lethal)
        assert.are.equal(3, st.damage)
    end)

    it("J1. the declared and roll windows say the damage is not known yet, never a raw table", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, ARTILLERIST)
        card_unit("T", "player2", { 0, 1, 8 }, FLESHRIPPER, 2)
        local AV = av("player2")
        State.current_activation = { unit_id = "A", ap_remaining = 1 }
        local d = hit_window("A", "T", 3)
        d.context.window_type = "attack_declared"
        d.context.trigger_context.result = nil
        local st = AV.prompt_stakes(d)
        assert.truthy(st.attacks_note:find("declared (not rolled yet", 1, true), st.attacks_note)
        assert.is_nil(st.damage)
        d.context.window_type = "after_attack_roll"
        d.context.trigger_context.die_value = 17
        st = AV.prompt_stakes(d)
        assert.truthy(st.attacks_note:find("rolled 17 (not scored yet)", 1, true), st.attacks_note)
    end)

    it("J4. a swift that would affect an immune attacker says so on its row before the seat pays", function()
        base()
        card_unit("L", "player1", { 0, 1, 0 }, LONDRIEL)
        card_unit("A", "player1", { 4, 1, 0 }, ARTILLERIST)
        card_unit("T", "player2", { 0, 1, 7 }, MAULER)
        local AV = av("player2")
        local rows = AV.full_options({ pk = "player2", decision = hit_window("L", "T", 5) })
        local cast = rows[1]
        assert.are.equal("cast Disembody (2)", cast.label)
        assert.are.equal(AV.code("L"), cast.immune)
        assert.truthy(
            cast.text:find("SPELL IMMUNITY: " .. AV.code("L") .. " (the attacker) may ignore Disembody", 1, true)
        )
        assert.truthy(cast.text:find("the hit stays a hit", 1, true), cast.text)
        -- a non-immune attacker: no line
        rows = AV.full_options({ pk = "player2", decision = hit_window("A", "T", 3) })
        assert.is_nil(rows[1].immune)
        assert.is_nil(rows[1].text:find("SPELL IMMUNITY", 1, true), rows[1].text)
    end)

    it("J8. the immunity prompt for Disembody names the attack, not 'let it resolve on it'", function()
        base()
        card_unit("L", "player1", { 0, 1, 0 }, LONDRIEL)
        local AV = av("player1")
        local s = AV.CHOICE_INFO.spell_immunity({ pk = "player1" }, {}, { target_id = "L", spell_name = "Disembody" })
        assert.truthy(s:find("keeps " .. AV.code("L") .. "'s attack as it is (the hit stays a hit)", 1, true), s)
    end)

    it("L1. the optional draw's row and INFO carry the deck clock; one seat short alone is said", function()
        base()
        State.round = 1
        State.players.player1.deck = {}
        State.players.player2.deck = {}
        -- S320 (fix brief): the Refresh rounds are said only within 2 rounds of the deck end: 4 cards each, short at
        -- the R4 Refresh (22 cards: R13, far)
        for i = 1, 4 do
            State.players.player1.deck[i] = MAULER
        end
        for i = 1, 4 do
            State.players.player2.deck[i] = MAULER
        end
        local AV = av("player1")
        local c = AV.clock("player1")
        assert.are.equal(c.me.short_round, c.opp.short_round, "fixture: both decks short at the same Refresh")
        local d = { type = "hammerhafts_heritage_draw", player_key = "player1", context = {} }
        local rows = AV.full_options({ pk = "player1", decision = d })
        assert.are.equal("draw", rows[1].label)
        assert.are.same({ draw = true }, rows[1].send)
        assert.truthy(rows[1].text:find("DECK: this takes 1 card off your deck (4 -> 3)", 1, true), rows[1].text)
        assert.truthy(rows[1].text:find("moves from R" .. c.me.short_round, 1, true), rows[1].text)
        assert.truthy(rows[1].text:find("short alone", 1, true), rows[1].text)
        assert.are.equal("do not draw", rows[2].label)
        assert.are.same({ draw = false }, rows[2].send)
        local info = AV.legacy_prompt_info("player1", "hammerhafts_heritage_draw", {})
        assert.truthy(info:find("DECK: drawing takes 1 card off your deck (4 -> 3)", 1, true), info)
    end)

    it(
        "J2 J3 K8. RACE at a shared short Refresh: the side ahead lists no 'worth 1+'; a carrier's net; one defeat",
        function()
            base()
            State.players.player1.deck = {}
            State.players.player2.deck = {}
            for i = 1, 6 do
                State.players.player1.deck[i] = MAULER
                State.players.player2.deck[i] = MAULER
            end
            State.players.player1.mastery = 36
            State.players.player2.mastery = 24
            card_unit("M", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E", "player2", { 2.5, 1, 0 }, MAULER)
            card_unit("C", "player2", { -2.5, 1, 0 }, MAULER)
            State.units.C.attachments = { "Umbral Cloak" }
            -- a worth-2 unit: below the 4 the seat needs to reach 40 (listed before round 17 as "worth 1+ ... enough
            -- only to be ahead at the shared short Refresh")
            card_unit("W", "player2", { 2.5, 1, 2 }, "Stitched Corpse")
            local AV = av("player1")
            local ids = { "C", "E", "M", "W" }
            local race = AV.race("player1", ids, {})
            assert.truthy(race.me.decided_at, "fixture: a shared short Refresh")
            assert.is_true(race.me.ahead)
            assert.truthy(#race.me.defeats >= 1, AV.json(race.me))
            for _, df in ipairs(race.me.defeats) do
                assert.are_not.equal(AV.code("W"), df.target, AV.json(df))
            end
            -- the seat needs 4 to reach 40: a worth-4 Mauler reaches it: listed, marked reaching the win
            for _, df in ipairs(race.me.defeats) do
                assert.is_nil(df.at_refresh, AV.json(df))
                assert.is_true(df.reaches_win, AV.json(df))
            end
            -- the enemy needs 13 net at the Refresh: the carrier's net (worth + 10) counts toward it
            local carrier_row = nil
            for _, df in ipairs(race.opp.defeats or {}) do
                carrier_row = carrier_row or df
            end
            assert.is_nil(carrier_row, "the enemy's units are no defeats for the enemy side")
            State.players.player1.mastery = 24
            State.players.player2.mastery = 30
            AV._rc = {}
            race = AV.race("player1", ids, {})
            local net = nil
            for _, df in ipairs(race.me.defeats or {}) do
                if df.target == AV.code("C") then
                    net = df.net
                end
            end
            assert.are.equal(4 + 10, net, AV.json(race.me.defeats))
            -- K8: the enemy at 36 needs 4: one own defeat (M, worth 4) ends it
            State.players.player2.mastery = 36
            AV._rc = {}
            race = AV.race("player1", ids, {})
            assert.truthy(
                -- S189 (item 4e): reworded (reaching 40 ends nothing until the End Phase, and needs strictly ahead)
                race.me.one_defeat
                    and race.me.one_defeat.text:find("ONE DEFEAT TAKES THE ENEMY TO 40: the enemy needs 4", 1, true)
            )
            assert.truthy(race.me.one_defeat.text:find(AV.code("M") .. " 4", 1, true), race.me.one_defeat.text)
        end
    )

    it("M2. ENEMY RANGED REACH after one move is RNG + one SPD (the attack takes the second AP)", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("X", "player2", { 0, 1, 12 }, CROSSBOW)
        local AV = av("player1")
        local th = AV.threats()
        local row = nil
        for _, r in ipairs(th.ranged_reach) do
            if r.id == AV.code("X") then
                row = r
            end
        end
        local spd = CARD_DB[CROSSBOW].stats.speed
        assert.are.equal(8 + spd, row.move_reach)
        State.units.X.exhausted = true
        th = AV.threats()
        assert.are.equal(8, th.ranged_reach[1].move_reach)
    end)

    it("M3 M4 J6. the summed exposure of an own unit: two shooters together, now and next activation", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER, 6)
        card_unit("X", "player2", { -3, 1, 9 }, CROSSBOW)
        card_unit("Y", "player2", { 3, 1, 9 }, ARTILLERIST)
        local AV = av("player1")
        local xp = AV.exposure("M")
        assert.truthy(xp and xp.now and xp.next, AV.json(xp))
        -- each can shoot from where it stands: Reload caps the Crossbowman at 1, the Artillerist 2
        assert.are.equal(3, xp.now.attacks, AV.json(xp))
        assert.truthy(xp.now.kill > 0, AV.json(xp))
        assert.truthy(xp.text:find("together kill", 1, true), xp.text)
        assert.truthy(xp.text:find("its defeat: the enemy +4", 1, true), xp.text)
        -- an exhausted shooter: none this round, still at its next activation
        State.units.Y.exhausted = true
        AV._exp_cache = nil
        xp = AV.exposure("M")
        assert.are.equal(1, xp.now.attacks, AV.json(xp))
        assert.are.equal(3, xp.next.attacks, AV.json(xp))
        -- the view's own unit rows carry it; threats prints it summed
        local th = AV.threats("M")
        assert.truthy(th.text:find("SUMMED rest of this round", 1, true), th.text)
    end)

    it("M3. a move landing names the summed exposure for any unit (not only the Seeker or a carrier)", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("Y", "player2", { 0, 1, 14 }, ARTILLERIST)
        local AV = av("player1")
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("M")
        AV._rc = {}
        local res = AV.query({ op = "check_move", unit = AV.code("M"), target = { 0, 4 } })
        assert.truthy(res and res.valid, AV.json(res))
        assert.truthy(
            res.exposure and res.exposure.text:find("EXPOSURE " .. AV.code("M") .. " at (0,4)", 1, true),
            AV.json(res)
        )
    end)

    it("M7. a move ending inside Hazardous terrain says its damage again at the next activation", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        local AV = av("player1")
        Bot.hazard_cost = function()
            return 3, 3
        end
        local s = AV.hazard_end_note("M", { 0, 1.1, 4 })
        assert.are.equal(
            "ends inside Hazardous 3: 3 now and 3 more when its next activation starts (hp 12 -> 9 -> 6)",
            s
        )
        Bot.hazard_cost = function()
            return 3, 0
        end
        assert.is_nil(AV.hazard_end_note("M", { 0, 1.1, 4 }))
    end)

    it("L4. a move that takes the last denier out of deny reach stops ('!' moves anyway)", function()
        base()
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("E", "player2", { 1.3, 1, 0 }, MAULER)
        card_unit("M", "player1", { -4, 1, 0 }, MAULER)
        local AV = av("player1")
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("M")
        AV._rc = {}
        local st = AV.denier_move_stop("player1", "M", { -12, 1.1, 0 })
        assert.truthy(st and st.husk == "husk_1", AV.json(st))
        assert.truthy(st.text:find("can no longer deny husk_1", 1, true), st.text)
        -- a move that keeps it in reach: none
        AV._rc = {}
        assert.is_nil(AV.denier_move_stop("player1", "M", { -2, 1.1, 0 }))
    end)

    it("J13 K13. Ark's Vision's reveal, Jinx's discard and Warding Insight's placement are public words", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        local AV = av("player1")
        local function line(d, label, value)
            local w = AV.opp_answer_text(d, label, value, tostring(label) .. " {card_name=x}", function()
                return true
            end)
            AV.C.log = { "[OPP] " .. tostring(d.type) .. " -> " .. w .. " (act=nil)" }
            AV.C.log_seat = { d.player_key }
            return AV.seat_line(1)
        end
        local s = line(
            { type = "arks_vision", player_key = "player2", context = { cards = { "Twin Flames" } } },
            "me",
            {
                card_name = "1",
            }
        )
        assert.truthy(s:find("reveals Twin Flames", 1, true), s)
        s = line({ type = "jinx_discard", player_key = "player2", context = {} }, "me", { card_name = "Twin Flames" })
        assert.truthy(s:find("discards Twin Flames", 1, true), s)
        s = line({ type = "warding_insight", player_key = "player2", context = { card = "Twin Flames" } }, "put it", {
            place = "bottom",
        })
        assert.truthy(s:find("puts the card it looked at on the bottom of its deck", 1, true), s)
        assert.is_nil(s:find("Twin Flames", 1, true), s)
    end)

    it("M1. the journal holds a menu cast's slot answers until the cast is played; a cancel drops them", function()
        base()
        card_unit("A", "player2", { 0, 1, 0 }, MAULER)
        card_unit("B", "player1", { 3, 1, 0 }, MAULER)
        local AV = av("player1")
        AV.journal_reset()
        local menu = { type = "action_choose_action", player_key = "player2", context = {} }
        local slot =
            { type = "action_select_spell_target", player_key = "player2", context = { card_name = "Twin Flames" } }
        -- round 18 (ruling 40): the hold is keyed on the engine's state after each answer (the resolve wrapper's
        -- journal_walk_before / on_decision / journal_walk_after), so the example drives that door with the prompt
        -- the engine raises next; the reader's lines are counted (a held line is hidden, not absent)
        local function answer(d, choice, nxt)
            AV.journal_walk_before(d)
            AV.on_decision(d, choice)
            State.pending_decision = nxt
            AV.journal_walk_after(d, choice)
        end
        answer(menu, { action = "spell", card_name = "Twin Flames" }, slot)
        answer(slot, { target_id = "B" }, nil)
        assert.are.equal(0, #AV.journal_events("player1"), "nothing before the cast is played")
        AV.journal_walk_played("player2", "Twin Flames")
        AV.journal_flush_cast("player2")
        assert.are.equal(1, #AV.journal_events("player1"))
        -- a cancel: nothing at all, then or later
        AV.journal_reset()
        answer(menu, { action = "spell", card_name = "Twin Flames" }, slot)
        answer(slot, { target_id = "B" }, slot)
        answer(slot, "cancel", { type = "action_choose_action", player_key = "player2", context = {} })
        AV.journal_flush_cast("player2")
        assert.are.equal(0, #AV.journal_events("player1"))
    end)

    it(
        "M1 K7. the console holds a cast walk: no line, refusals private, shown once played, dropped on a cancel",
        function()
            base()
            card_unit("A", "player2", { 0, 1, 0 }, MAULER)
            card_unit("B", "player1", { 3, 1, 0 }, MAULER)
            local AV = av("player1")
            rawset(_G, "AgentView", AV)
            local C0 = {
                out = function() end,
                auto = {},
                log = {},
                log_seen = 0,
                log_seat = {},
                log_private = {},
                me = "player1",
                piloted_seats = { player1 = true, player2 = true },
                ser = function(v)
                    return type(v) == "table" and "{..}" or tostring(v)
                end,
            }
            rawset(_G, "C", C0)
            -- the engine as the helpers see it: each answer prints its lines and raises the next prompt
            local script = {}
            Bot._act = function(item, ans)
                local f = table.remove(script, 1)
                if f then
                    f(item, ans)
                end
            end
            Bot._resolve = function() end
            assert(loadfile("scripts/play_console/helpers.lua"))("scripts/play_console")
            local function slot(ty)
                return { type = ty, player_key = "player2", context = { card_name = "Telekinesis" } }
            end
            local function send(d, ans)
                Bot._act({ pk = d.player_key, decision = d }, ans)
            end
            local function visible()
                local out = {}
                for i = 1, #C0.log do
                    local priv = C0.log_private[i]
                    local by = C0.log_seat[i]
                    if priv == nil and by ~= "player1" then
                        out[#out + 1] = C0.log[i]
                    end
                end
                return table.concat(out, "\n")
            end
            -- cast, target, a refused point, a cancel
            script = {
                function()
                    State.pending_decision = slot("action_select_spell_target")
                end,
                function()
                    State.pending_decision = slot("action_select_spell_slot_position")
                end,
                function()
                    C0.log[#C0.log + 1] = "Telekinesis: destination overlaps obstacle Starcast Halls"
                    State.pending_decision = slot("action_select_spell_slot_position")
                end,
                function()
                    C0.log[#C0.log + 1] = "[Spell] Telekinesis cancelled"
                    State.pending_decision = { type = "action_choose_action", player_key = "player2", context = {} }
                end,
            }
            send({ type = "action_choose_action", player_key = "player2", context = {} }, {
                label = "cast Telekinesis",
                value = { action = "spell", card_name = "Telekinesis" },
            })
            send(slot("action_select_spell_target"), { label = "me", value = { target_id = "B" } })
            send(slot("action_select_spell_slot_position"), { label = "me", value = { destination = { 1, 1.1, 1 } } })
            send(slot("action_select_spell_slot_position"), { label = "cancel", value = "cancel" })
            local v = visible()
            assert.is_nil(v:find("Telekinesis", 1, true), v)
            assert.is_nil(v:find("overlaps", 1, true), v)
            -- round 18: the hold is the generic walk (helpers.lua C.walks), ruling 40
            assert.is_nil(C0.walks.player2)
            -- the same walk played: the last answers are shown once it leaves the caster's prompts
            C0.log, C0.log_seat, C0.log_private = {}, {}, {}
            script = {
                function()
                    State.pending_decision = slot("action_select_spell_target")
                end,
                function()
                    State.pending_decision = slot("action_select_spell_slot_position")
                end,
                function()
                    C0.log[#C0.log + 1] = "Telekinesis: destination overlaps obstacle Starcast Halls"
                    State.pending_decision = slot("action_select_spell_slot_position")
                end,
                function()
                    -- round 18 (ruling 40, generic hold): the engine's played event marks the walk (AB.spell_cast_line
                    -- calls C.walk_played); a walk that ends without it is dropped
                    C0.log[#C0.log + 1] = "[spell] player2 casts Telekinesis"
                        .. C0.walk_played("player2", "Telekinesis")
                    State.pending_decision = { type = "swift_reaction", player_key = "player1", context = {} }
                end,
            }
            send({ type = "action_choose_action", player_key = "player2", context = {} }, {
                label = "cast Telekinesis",
                value = { action = "spell", card_name = "Telekinesis" },
            })
            send(slot("action_select_spell_target"), { label = "me", value = { target_id = "B" } })
            send(slot("action_select_spell_slot_position"), { label = "me", value = { destination = { 1, 1.1, 1 } } })
            assert.is_nil(visible():find("Telekinesis", 1, true), visible())
            send(slot("action_select_spell_slot_position"), { label = "me", value = { destination = { 2, 1.1, 2 } } })
            v = visible()
            assert.truthy(v:find("casts Telekinesis", 1, true), v)
            assert.truthy(v:find("cast Telekinesis", 1, true), v)
            assert.is_nil(v:find("overlaps", 1, true), v)
            -- one position line: the refused point's line was replaced by the played one
            local n = 0
            for _ in v:gmatch("action_select_spell_slot_position") do
                n = n + 1
            end
            assert.are.equal(1, n, v)
            -- a cancel at the point goes back to the target prompt; the cast is then played: no cancel line is shown
            C0.log, C0.log_seat, C0.log_private = {}, {}, {}
            script = {
                function()
                    State.pending_decision = slot("action_select_spell_target")
                end,
                function()
                    State.pending_decision = slot("action_select_spell_slot_position")
                end,
                function()
                    State.pending_decision = slot("action_select_spell_target")
                end,
                function()
                    State.pending_decision = slot("action_select_spell_slot_position")
                end,
                function()
                    -- round 18: the cast is played (the engine's played event, as AB.spell_cast_line reports it)
                    C0.log[#C0.log + 1] = "[spell] player2 casts Telekinesis"
                        .. C0.walk_played("player2", "Telekinesis")
                    State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
                end,
            }
            send({ type = "action_choose_action", player_key = "player2", context = {} }, {
                label = "cast Telekinesis",
                value = { action = "spell", card_name = "Telekinesis" },
            })
            send(slot("action_select_spell_target"), { label = "me", value = { target_id = "B" } })
            send(slot("action_select_spell_slot_position"), { label = "cancel", value = "cancel" })
            send(slot("action_select_spell_target"), { label = "me", value = { target_id = "B" } })
            send(slot("action_select_spell_slot_position"), { label = "me", value = { destination = { 2, 1.1, 2 } } })
            v = visible()
            assert.truthy(v:find("cast Telekinesis", 1, true), v)
            assert.is_nil(v:find("cancel", 1, true), v)
            -- K7: a swift's slot walk (no menu step): its refused point's engine lines stay the caster's
            C0.log, C0.log_seat, C0.log_private = {}, {}, {}
            local rush = function(ty)
                return { type = ty, player_key = "player2", context = { card_name = "Rush of Salvation" } }
            end
            script = {
                function()
                    C0.log[#C0.log + 1] = "Rush of Salvation: that is not a legal move (destination overlaps E5)"
                    State.pending_decision = rush("action_select_spell_slot_position")
                end,
                function()
                    -- round 18: the played event marks the walk (AB.swift_cast_line calls C.walk_played)
                    C0.log[#C0.log + 1] = "[swift] player2 casts Rush of Salvation"
                        .. C0.walk_played("player2", "Rush of Salvation")
                    State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
                end,
            }
            send(rush("action_select_spell_slot_position"), { label = "me", value = { destination = { 1, 1.1, 1 } } })
            send(rush("action_select_spell_slot_position"), { label = "me", value = { destination = { 2, 1.1, 2 } } })
            v = visible()
            assert.is_nil(v:find("not a legal move", 1, true), v)
            assert.truthy(v:find("casts Rush of Salvation", 1, true), v)
            rawset(_G, "AgentView", nil)
        end
    )

    it(
        "L2. an absorb's figure is the engine's: the damage before the target's reductions, then the absorber's",
        function()
            base()
            card_unit("T", "player1", { 0, 1, 0 }, MAULER)
            card_unit("B", "player1", { 1.6, 1, 0 }, MAULER, 10)
            card_unit("A", "player2", { 0, 1, 1.6 }, MAULER)
            local AV = av("player1")
            local d = {
                type = "damage_absorb",
                player_key = "player1",
                context = {
                    bearer_id = "B",
                    target_id = "T",
                    damage = 3,
                    reduced_by = 1,
                    source_label = "Protection Lv 1",
                },
            }
            local st = AV.prompt_stakes(d)
            assert.are.equal(4, st.absorbed)
            assert.are.equal(6, st.absorber_hp_after)
            assert.truthy(st.attacks_note:find("hp 10 -> 6", 1, true), st.attacks_note)
            local w = AV.opp_answer_text(d, "absorb", { absorb = true }, "absorb {x}", function()
                return false
            end)
            assert.truthy(w:find("absorbs 4 damage", 1, true), w)
        end
    )

    it("L5. STATS skills print the level in effect (Great Shield's +1 on a printed Shield Wall)", function()
        base()
        card_unit("K", "player1", { 0, 1, 0 }, "Knight of Astaris")
        local AV = av("player1")
        assert.truthy(AV.skills_line("K"):find("Shield Wall 1", 1, true), AV.skills_line("K"))
        local real = EffectRegistry.get_effects
        EffectRegistry.get_effects = function(uid)
            local out = real(uid)
            out[#out + 1] = { skill_name = "Shield Wall", level = 2 }
            return out
        end
        local ok, line = pcall(AV.skills_line, "K")
        EffectRegistry.get_effects = real
        assert.is_true(ok, tostring(line))
        assert.truthy(line:find("Shield Wall 2", 1, true), line)
        assert.is_nil(line:find("Shield Wall 1", 1, true), line)
    end)

    it("L6 K4. odds: a multi-attack skill not legal from here has no kill figure; a Last Wail unit's odds", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, "Twinblades Skirmisher")
        card_unit("T", "player2", { 0, 1, 11 }, MAULER)
        local AV = av("player1")
        local r = AV.odds("A", "T", "Onslaught")
        assert.truthy(r.text:find("with Onslaught (3 attacks", 1, true), r.text)
        assert.truthy(r.text:find("not legal from where", 1, true), r.text)
        assert.is_nil(r.text:find("all 3 in turn", 1, true), r.text)
        -- next to it: the figure
        State.units.T.position = { 0, 1, 1.7 }
        Engagement.update()
        AV._rc = {}
        r = AV.odds("A", "T", "Onslaught")
        assert.truthy(r.text:find("all 3 in turn", 1, true), r.text)
        -- K4: at 0 hp with its Last Wail prompt pending
        State.units.A.health = 0
        State.pending_decision = { type = "last_wail", player_key = "player1", unit_id = "A", context = {} }
        r = AV.odds("A", "T")
        assert.truthy(r.text and r.text:find("its Last Wail action", 1, true), AV.json(r))
        assert.are.equal(0, State.units.A.health)
    end)

    it("K5 M3. push rows with one landing are one row; engaged or not; what the moved enemy reaches", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("T", "player2", { 0, 1, 1.7 }, MAULER)
        card_unit("S", "player1", { 0, 1, 6 }, CROSSBOW, 4)
        local AV = av("player1")
        local real = Movement.forced_move_stop
        Movement.forced_move_stop = function(_tid, _dx, _dz, want)
            local got = math.min(want, 2)
            return { distance_inches = got, stop_pos = { 0, 1, 1.7 + got } }
        end
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { target_id = "T", attacker_id = "A", max_inches = 4 },
        }
        local ok, rows = pcall(AV.full_options, { pk = "player1", decision = d })
        Movement.forced_move_stop = real
        assert.is_true(ok, tostring(rows))
        -- push 1 is its own landing; 2-4 all stop after 1" at the same point: one row
        assert.are.equal(3, #rows, AV.json(rows))
        assert.truthy(rows[2].label:find('push 2-4"', 1, true), rows[2].label)
        assert.are.same({ distance = 2 }, rows[2].send)
        assert.truthy(rows[1].text:find("ends engaged with " .. AV.code("A") .. ": ", 1, true), rows[1].text)
        assert.truthy(rows[1].text:find("can attack without moving at its next activation", 1, true), rows[1].text)
        assert.are.equal("no push", rows[3].label)
    end)

    it("M6. two copies of one swift are one row with the count", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, ARTILLERIST)
        card_unit("T", "player2", { 0, 1, 8 }, MAULER)
        local AV = av("player2")
        local d = hit_window("A", "T", 3)
        d.context.available_swifts = { "Disembody", "Disembody" }
        local rows = AV.full_options({ pk = "player2", decision = d })
        assert.are.equal(2, #rows)
        assert.are.equal(2, rows[1].copies)
        assert.truthy(rows[1].text:find("2 copies in hand", 1, true), rows[1].text)
    end)

    it("K3. an initiative bid carries the first-strike facts of the board", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("X", "player2", { 0, 1, 8 }, CROSSBOW)
        local AV = av("player1")
        local s = AV.first_strike_facts("player1")
        assert.truthy(s:find(AV.code("X") .. " -> " .. AV.code("M") .. " (ranged x1 no move", 1, true), s)
        assert.truthy(s:find("| yours can attack: ", 1, true), s)
    end)

    it("K3b. the first-strike facts leave the reach memo as they found it", function()
        -- (found by the first Linux run of the connector tests) the builder left AgentView._rc switched on: in the
        -- mirror's long-lived VM the next decisions' builds then read reach contexts of an older board
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("X", "player2", { 0, 1, 8 }, CROSSBOW)
        local AV = av("player1")
        AV._rc = nil
        AV.first_strike_facts("player1")
        assert.is_nil(AV._rc)
        local mine = { kept = true }
        AV._rc = mine
        AV.first_strike_facts("player1")
        assert.are.equal(mine, AV._rc)
        assert.are.same({ kept = true }, mine)
        AV._rc = nil
    end)

    it("K1. a Dash route whose free leg the move check refuses is not offered", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        local AV = av("player1")
        local real = Movement.validate_move
        Movement.validate_move = function()
            return { valid = false, reason = "Invalid move: path blocked by M4" }
        end
        local ok, why = pcall(AV.dash_route_refusal, "M", { x = 1, z = 1 }, { x = 2, z = 2 })
        Movement.validate_move = function(_u, p)
            return { valid = p[1] < 1.5 }
        end
        local ok2, why2 = pcall(AV.dash_route_refusal, "M", { x = 1, z = 1 }, { x = 2, z = 2 })
        local ok3, why3 = pcall(AV.dash_route_refusal, "M", { x = 1, z = 1 }, { x = 1.2, z = 2 })
        Movement.validate_move = real
        assert.is_true(ok and ok2 and ok3)
        assert.truthy(why and why:find("free move (Dash) leg to (1,1) is refused", 1, true), tostring(why))
        assert.truthy(why2 and why2:find("the move to (2,2) is refused", 1, true), tostring(why2))
        assert.is_nil(why3)
        assert.are.same({ 0, 1, 0 }, State.units.M.position)
    end)

    it("L3. a unit with both attacks gets the ranged landing when the melee one is engaged", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("T", "player2", { 0, 1, 9 }, MAULER)
        local AV = av("player1")
        local rp0 = Bot._PP.reach
        Bot._PP.reach = function()
            return { can_melee = true, melee = 1, can_shoot = true, rng = 6 }
        end
        AV.attack_spot = function(_u, _e, kind)
            if kind == "ranged" then
                return { x = 0, z = 2, q = { 0, 0, 2 }, hazard = 0 }
            end
            return { x = 0, z = 7.3, q = { 0, 0, 7.3 }, hazard = 0 }
        end
        AV.free_hitters_at = function(_u, p)
            return (p[3] > 5) and { AV.code("T") } or {}
        end
        local rp = { x = 0, z = 7.3, attack_type = "melee", move = 7.3 }
        local ok, err = pcall(AV.reach_point_kind, "M", "T", rp, nil)
        local rp2 = { x = 0, z = 7.3, attack_type = "melee", move = 7.3 }
        local ok2 = pcall(AV.reach_point_kind, "M", "T", rp2, "melee")
        Bot._PP.reach = rp0
        assert.is_true(ok, tostring(err))
        assert.are.equal("ranged", rp.kind)
        assert.are.equal(2, rp.z)
        assert.is_nil(rp.engaged)
        assert.are.same({ AV.code("T") }, rp.melee.engaged)
        assert.is_true(ok2)
        assert.are.equal("melee", rp2.kind)
        assert.are.same({ AV.code("T") }, rp2.engaged)
        assert.are.equal(2, rp2.ranged.z)
    end)

    it("K2. a place reply names the units it closes in, the placed unit itself too", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        local AV = av("player1")
        local res = {}
        AV.attach_closes_in(res, "player1", MAULER, { 5, 1.1, 5 }, 0.75)
        assert.is_nil(res.closes_text, AV.json(res))
        AV.can_leave = function(uid)
            return uid ~= "__ab_deploy_probe"
        end
        res = {}
        AV.attach_closes_in(res, "player1", MAULER, { 5, 1.1, 5 }, 0.75)
        assert.is_true(res.closes_self)
        assert.truthy(res.closes_text:find("the placed unit itself would have no legal move", 1, true))
        assert.is_nil(State.units.__ab_deploy_probe)
        AV.can_leave = function(uid)
            return uid ~= "M" or State.units.__ab_deploy_probe == nil
        end
        AV._leave_cache = nil
        res = {}
        AV.attach_closes_in(res, "player1", MAULER, { 1.6, 1.1, 0 }, 0.75)
        assert.are.same({ AV.code("M") }, res.closes_in)
    end)

    it("M5. Trample Through's FULL rows (a live prompt carries its check) get the passes-over facts", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("S", "player2", { 3, 1, 0.3 }, MAULER, 3)
        local AV = av("player1")
        local d = {
            type = "action_select_spell_slot_position",
            player_key = "player1",
            context = {
                card_name = "Trample Through",
                unit_id = "A",
                check = function(p)
                    return math.sqrt(p[1] ^ 2 + p[3] ^ 2) <= 6
                end,
            },
        }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local over = nil
        for _, o in ipairs(opts) do
            if o.passes_over and o.passes_over[1] and o.passes_over[1].unit == AV.code("S") then
                over = o
            end
        end
        assert.truthy(over, AV.json(opts))
        assert.truthy(over.text:find("passes over: " .. AV.code("S") .. " 3", 1, true), AV.json(over))
        -- no legal point past it: said. AMENDED S288 (December 2026 FAQ p32, TRAMPLE THROUGH: the whole base of the
        -- shifting unit counts): a point more than 2in off the line still sweeps S's base (radii 0.75 + 0.75), so
        -- the legal points are now kept more than 4in off it (was 2in, under the old 0.5in centre-line test).
        d.context.check = function(p)
            return math.abs(p[3]) > 4
        end
        opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        assert.truthy(opts[1].text and opts[1].text:find("NO legal point within its SPD", 1, true), AV.json(opts[1]))
    end)

    it("L1. Choice of Malady's owner reads the caster's deck clock; Triumvirate's draw modes carry it", function()
        base()
        State.players.player1.deck = { MAULER, MAULER, MAULER, MAULER }
        State.players.player2.deck = { MAULER, MAULER, MAULER, MAULER, MAULER, MAULER }
        local AV = av("player1")
        local s = AV.CHOICE_INFO.choice_of_malady({ pk = "player1" }, { player_key = "player1" }, {})
        assert.truthy(s:find("the enemy draws 3 (deck 6 -> 3)", 1, true), s)
        local d = {
            type = "action_select_spell_slot_mode",
            player_key = "player1",
            context = {
                card_name = "Triumvirate Liturgy",
                options = {
                    { value = "draw", label = "Opponent draws 2 cards (you refresh an ally, gain 5 echo)" },
                    { value = "refresh", label = "Opponent refreshes an ally (you draw 2 cards, gain 5 echo)" },
                },
            },
        }
        local rows = AV.full_options({ pk = "player1", decision = d })
        assert.is_nil(rows[1].text)
        assert.truthy(rows[2].text:find("DECK: your 2-card draw takes 2 cards off your deck (4 -> 2)", 1, true))
    end)

    it("H13. the other seat's lines: a relic claim names its husk; an enemy move names where it went", function()
        base()
        card_unit("A", "player2", { 0, 1, 0 }, MAULER)
        local AV = av("player1")
        local w = AV.opp_answer_text(
            { type = "relic_claim", player_key = "player2", context = {} },
            "claim Guardian's Aegis for A",
            { husk_id = "husk_4", unit_id = "A", source = { relic_name = "Guardian's Aegis", type = "display" } },
            "claim Guardian's Aegis for A",
            function()
                return false
            end
        )
        assert.truthy(w:find("at husk_4", 1, true), w)
        w = AV.opp_answer_text(
            { type = "action_choose_action", player_key = "player2", context = {} },
            "move",
            { action = "move", destination = { -7.84, 1.1, -13.66 } },
            "move {x}",
            function()
                return false
            end
        )
        assert.are.equal("move to (-7.8,-13.7)", w)
    end)

    it("M15 M16. a Seeker off the board is in its Seeker zone; a carrier denier's line has its own swing", function()
        base()
        State.players.player2.seeker_card = LONDRIEL
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 6, 1, 0 }, MAULER)
        local AV = av("player1")
        local race = AV.race("player1", { "E", "M" }, {})
        assert.truthy(race.opp.seeker_zone and race.opp.seeker_zone.text:find("is in its Seeker zone", 1, true))
        card_unit("L", "player2", { 9, 1, 9 }, LONDRIEL)
        AV._rc = {}
        race = AV.race("player1", { "E", "L", "M" }, {})
        assert.is_nil(race.opp.seeker_zone)
    end)

    it("J5. DECK END kill figures only in the action phase", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.7, 1, 0 }, MAULER, 1)
        local AV = av("player1")
        local list = { { target = AV.code("E"), worth = 4, net = 4, by = { AV.code("M") } } }
        local kp = AV.deck_end_kills("player1", { "E", "M" }, list)
        assert.truthy(kp.kills and kp.kills[1].kill > 0, AV.json(kp))
        State.current_phase = "deployment"
        AV._rc = {}
        kp = AV.deck_end_kills("player1", { "E", "M" }, list)
        assert.is_nil(kp.kills, AV.json(kp))
    end)

    it("J3. DECK END names a carrier's net against the need; M11 a hazard-only route is no closed-in unit", function()
        base()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.7, 1, 0 }, MAULER, 1)
        local AV = av("player1")
        local list =
            { { target = AV.code("E"), worth = 4, net = 14, need = 13, carrier = true, by = { AV.code("M") } } }
        local kp = AV.deck_end_kills("player1", { "E", "M" }, list)
        assert.truthy(kp.kills[1].text:find("carrier (net +14 of the +13 needed)", 1, true), kp.kills[1].text)
        AV.route_out = function(uid)
            return (uid == "M") and "route out: only through Hazardous 3 (every legal one ...)" or nil
        end
        local v = AV.view(nil, false)
        assert.are.equal("hazard", v.me.closed_in[1].kind, AV.json(v.me.closed_in))
    end)
end)
