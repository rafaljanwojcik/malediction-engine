-- S225 (Mad Jonru stage 13, the deck): Mad Jonru, Starving Maw is a seeker a
-- player can pick. The menu row (lua/setup.lua SEEKER_LIST), the generated
-- button handlers, the panel's height, the bot's auto-pick, the confirm
-- button's unpack of the mod's own box (GUID ec27f7), and the starting state
-- the REAL unpack (Setup.unpack_deck_box) leaves: the legacy Malwat Cauldron
-- recorded and registered, 20 echo, the Seeker card recorded, the other 30
-- cards all supported. The bag's CardIDs come from the harness fixture that
-- scripts/gen_seeker_decks.py writes from the mod JSON (the box's Deck in its
-- own order; the mod's ids 18000-18031 renumbered 92800-92831 by
-- scripts/fix_pack_card_ids.py). Modelled on spec/s210_nartak_deck_spec.lua;
-- every test sets up its own state (order-independent under --shuffle).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local JONRU_GUID = "ec27f7"

-- The box's contents by card (docs/dev/jonru_deck_plan.md "The deck"; the mod's bag).
local BAG_COUNTS = {
    ["Mad Jonru, Starving Maw"] = 1,
    ["Malwat Cauldron"] = 1,
    ["Abyssal Hybrid"] = 3,
    ["Chimer Fleshgrafter"] = 2,
    ["Experiment 2, Alekia"] = 1,
    ["Corpseleech"] = 3,
    ["Preserved Atrocity"] = 2,
    ["Epitaph Librarian"] = 1,
    ["Jonru's Collector"] = 3,
    ["Liastrum Mindcage"] = 2,
    ["Tormented Head"] = 1,
    ["Chimer Improvement"] = 3,
    ["Lobotomy"] = 2,
    ["Body Harvest"] = 3,
    ["Whispers from the Epitaph"] = 2,
    ["Expropriate"] = 1,
    ["Jonru's Mastercraft"] = 1,
}

local said = {}

local function lines_with(needle)
    local n = 0
    for _, l in ipairs(said) do
        if tostring(l):find(needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

describe("S225 Mad Jonru deck: the seeker menu", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        said = {}
        _G.printToAll = function(s)
            said[#said + 1] = tostring(s)
        end
    end)

    after_each(function()
        State.bot_players = {}
        _tts_mock.restore()
    end)

    it("D1. the panel has a Mad Jonru row with a Red and a Blue button, in the Conclave group", function()
        local xml = Setup.init_ui()
        assert.is_truthy(xml:find('text="  Mad Jonru, Starving Maw"', 1, true), "the row's label")
        assert.is_truthy(xml:find('id="seekerRed_jonru" onClick="onSeekerRed_jonru"', 1, true))
        assert.is_truthy(xml:find('id="seekerBlue_jonru" onClick="onSeekerBlue_jonru"', 1, true))
        -- after Londriel's row and before the Neutral heading (one Conclave heading only)
        local londriel = xml:find('id="seekerRed_londriel"', 1, true)
        local jonru = xml:find('id="seekerRed_jonru"', 1, true)
        local neutral = xml:find('text="Neutral"', 1, true)
        assert.is_true(londriel < jonru and jonru < neutral)
        local _, headings = xml:gsub('text="Conclave of the Spheres"', "")
        assert.are.equal(1, headings)
    end)

    it("D2. the panel is tall enough for its rows (12 seekers, five factions)", function()
        local xml = Setup.init_ui()
        local h = tonumber(xml:match('<Panel id="seekerPanel"%s+height="(%d+)"'))
        -- the VerticalLayout's children: title 30, header 24, a heading of 20 per faction, a row of 28 per
        -- seeker, the skip row 28, a spacer 6 and START GAME 36, spacing 3 between them, padding 10 + 10
        local rows, headings = 0, 0
        for _ in xml:gmatch('<Button id="seekerRed_') do
            rows = rows + 1
        end
        for _ in xml:gmatch('fontSize="13" fontStyle="Bold" alignment="MiddleLeft" preferredHeight="20"') do
            headings = headings + 1
        end
        assert.are.equal(13, rows) -- 12 seekers + Skip
        assert.are.equal(5, headings)
        local children = 2 + headings + rows + 2
        local need = 30 + 24 + 20 * headings + 28 * rows + 6 + 36 + 3 * (children - 1) + 20
        assert.are.equal(643, need)
        assert.is_true(h >= need, "panel height " .. tostring(h) .. " < " .. need)
    end)

    it("D3. the generated handlers select jonru for either seat", function()
        assert.is_function(rawget(_G, "onSeekerRed_jonru"))
        assert.is_function(rawget(_G, "onSeekerBlue_jonru"))
        rawget(_G, "onSeekerRed_jonru")()
        assert.are.equal("jonru", Setup.get_seeker_selection().red)
        rawget(_G, "onSeekerBlue_jonru")()
        assert.are.equal("jonru", Setup.get_seeker_selection().blue)
    end)

    it("D4. the bot's auto-pick draws from all twelve seekers but the other seat's, jonru included", function()
        State.bot_players = { player2 = true }
        Setup.select_seeker("red", "sigrith")
        local real_random = math.random
        local sizes = {}
        math.random = function(a, b) -- luacheck: ignore 122
            if a == 1 and b then
                sizes[#sizes + 1] = b
                -- the pool order is SEEKER_LIST's less sigrith: auric, thundersteps, ingor, nartak, vorendal,
                -- morrida, polinore, londriel, jonru
                return 9
            end
            return real_random(a, b)
        end
        Setup.select_seeker("blue", "none")
        local ok, picked = pcall(Setup._auto_pick_bot_seekers)
        math.random = real_random -- luacheck: ignore 122
        assert.is_true(ok, tostring(picked))
        assert.are.same({ 11 }, sizes)
        assert.are.equal("jonru", picked.blue)
        assert.are.equal("jonru", Setup.get_seeker_selection().blue)
        assert.are.equal(1, lines_with("plays Mad Jonru, Starving Maw."))
    end)

    it("D5. confirming a jonru seat unpacks the mod's own box, ec27f7", function()
        local unpacked = {}
        Setup.unpack_deck_box = function(guid, color)
            unpacked[color] = guid
        end
        Setup.select_seeker("red", "vorendal")
        Setup.select_seeker("blue", "jonru")
        onConfirmSeekers()
        assert.are.equal("fe4475", unpacked.Red)
        assert.are.equal(JONRU_GUID, unpacked.Blue)
    end)
end)

describe("S225 Mad Jonru deck: the box", function()
    before_each(function()
        _tts_mock.snapshot()
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    it("B1. the harness fixture holds the box's 32 cards, by card as the bag ships them", function()
        local box = Game.DECKS.jonru
        assert.is_table(box, "scripts/bot_match/seeker_decks.lua has no jonru deck")
        assert.are.equal(JONRU_GUID, box.box_guid)
        assert.are.equal("spheres", box.faction)
        assert.are.equal("Mad Jonru, Starving Maw", box.name)
        assert.are.equal(32, #box.card_ids)
        local counts = {}
        for _, cid in ipairs(box.card_ids) do
            -- the renumbered ids (scripts/fix_pack_card_ids.py), never the shipped 18000-18031
            assert.is_true(cid >= 92800 and cid <= 92831, tostring(cid))
            local name = CARD_ID_MAP[cid]
            assert.is_string(name, tostring(cid))
            counts[name] = (counts[name] or 0) + 1
        end
        assert.are.same(BAG_COUNTS, counts)
    end)

    it("B2. every card resolves to a supported CARD_DB row: 30 deck cards, the Seeker, the Legacy", function()
        local d = Game.resolve_deck("jonru")
        assert.are.same({}, d.unmapped)
        assert.are.equal("Mad Jonru, Starving Maw", d.seeker)
        assert.are.equal("Malwat Cauldron", d.legacy)
        assert.are.equal(30, #d.deck)
        for _, name in ipairs(d.deck) do
            local cd = CARD_DB[name]
            assert.is_table(cd, name)
            assert.is_nil(cd.unsupported, name)
            assert.is_true(cd.card_type ~= "seeker" and cd.card_type ~= "legacy", name)
        end
        assert.are.equal("seeker", CARD_DB["Mad Jonru, Starving Maw"].card_type)
        assert.are.equal("legacy", CARD_DB["Malwat Cauldron"].card_type)
        assert.are.equal(20, CARD_DB["Malwat Cauldron"].echo_cost)
    end)

    it("B3. the box's 16 models are each unit card's copies plus the Seeker, each with a base size", function()
        local models = Game.models_of("jonru")
        assert.are.equal(16, #models)
        local counts = {}
        for _, name in ipairs(models) do
            assert.is_truthy(Game.base_radius_of(name), name)
            counts[name] = (counts[name] or 0) + 1
        end
        assert.are.same({
            ["Mad Jonru, Starving Maw"] = 1,
            ["Abyssal Hybrid"] = 3,
            ["Chimer Fleshgrafter"] = 2,
            ["Experiment 2, Alekia"] = 1,
            ["Corpseleech"] = 3,
            ["Preserved Atrocity"] = 2,
            ["Epitaph Librarian"] = 1,
            ["Jonru's Collector"] = 3,
        }, counts)
        -- the mod's Models bag: scaleX 2.4 for the Seeker and the Librarian, 1.8 for the Atrocity, 1.2 else
        -- all eight, and no other entry (review: Abyssal Hybrid 1.2 -> 2.4 must go red)
        assert.are.same({
            ["Abyssal Hybrid"] = 1.2,
            ["Chimer Fleshgrafter"] = 1.2,
            ["Corpseleech"] = 1.2,
            ["Epitaph Librarian"] = 2.4,
            ["Experiment 2, Alekia"] = 1.2,
            ["Jonru's Collector"] = 1.2,
            ["Mad Jonru, Starving Maw"] = 2.4,
            ["Preserved Atrocity"] = 1.8,
        }, Game.DECKS.jonru.base_scales)
    end)

    it("B4. the harness terrain for jonru is the box's five Deathshroud Mire pieces (its own live capture)", function()
        local list = Game.terrain_of("jonru")
        assert.is_table(list)
        assert.are.equal(5, #list)
        local scales = {}
        for i, rec in ipairs(list) do
            assert.are.equal("terrain_" .. i, rec.key)
            assert.are.equal("Deathshroud Mire", rec.card_name)
            scales[#scales + 1] = string.format("%.3f", rec.scale[1])
        end
        table.sort(scales)
        -- the scales of the five tokens in the mod's Mad Jonru Terrain bag (the same five pieces as Vorendal's)
        assert.are.same({ "0.999", "1.000", "1.050", "1.703", "2.178" }, scales)
        -- its own live capture since 2026-12-09 (docs/dev/adding_cards.md, "Adding a Seeker deck" step 8)
        assert.are.equal(Game.TERRAIN.jonru, list)
        assert.is_nil(Game.TERRAIN_STAND_INS.jonru)
    end)
end)

describe("S225 Mad Jonru deck: the use counters count deploys and equips", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        if not Game.Usage.installed() then
            Game.Usage.install()
        end
    end)

    after_each(function()
        Game.Usage.res = nil
        _tts_mock.restore()
    end)

    it("G7. a unit deployed and an item equipped are booked by card for the seat that owns them", function()
        local res = { player1 = {}, player2 = {} }
        Game.Usage.res = res
        Events.fire("on_unit_deployed", { unit_id = "u1", card_name = "Preserved Atrocity", owner = "player2" })
        Events.fire("on_unit_deployed", { unit_id = "u2", card_name = "Corpseleech", owner = "player1" })
        Events.fire("on_unit_deployed", { unit_id = "u3", card_name = "Corpseleech", owner = "player1" })
        Events.fire("on_item_equipped", { unit_id = "u2", item_name = "Tormented Head", owner = "player1" })
        assert.are.same({ ["deploy:Corpseleech"] = 2, ["equip:Tormented Head"] = 1 }, res.player1)
        assert.are.same({ ["deploy:Preserved Atrocity"] = 1 }, res.player2)
        Game.Usage.res = nil
        Events.fire("on_unit_deployed", { unit_id = "u4", card_name = "Corpseleech", owner = "player1" })
        assert.are.equal(2, res.player1["deploy:Corpseleech"])
    end)

    it(
        "G8. an equip whose event names no owner (the engine sends unit.owner or '') is booked by the bearer's owner",
        function()
            local res = { player1 = {}, player2 = {} }
            Game.Usage.res = res
            State.units = State.units or {}
            State.units.u9 = { id = "u9", owner = "player2", card_name = "Corpseleech" }
            Events.fire("on_item_equipped", { unit_id = "u9", item_name = "Tormented Head", owner = "" })
            Events.fire("on_item_equipped", { unit_id = "u9", item_name = "Liastrum Mindcage" })
            Events.fire("on_unit_deployed", { unit_id = "u9", card_name = "Corpseleech", owner = "" })
            assert.are.same({
                ["equip:Tormented Head"] = 1,
                ["equip:Liastrum Mindcage"] = 1,
                ["deploy:Corpseleech"] = 1,
            }, res.player2)
            assert.are.same({}, res.player1)
        end
    )
end)

-- Found by the stage 13 headless matches (Normal, Jonru against Vorendal): "[Bot] stuck on ability_choice (Blue
-- (Bot)): every answer it knows was refused". Whispers from the Epitaph's reveal asks the opponent one prompt per card,
-- back to back, and a reveal changes no hand, deck or pile count, so the bot's watchdog read each next prompt as the
-- engine refusing its last answer (the same key, straight off its own answer): it sent answer #2 to the second
-- prompt, #3 to the third, and ran out of answers. The bot then sits stuck, in TTS too.
describe("S225 Mad Jonru deck: a bot seat answers Whispers' reveals one by one", function()
    local saved_print

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.current_phase = "action"
        State.active_player = "player1"
        State.bot_players = { player2 = true }
        State._bot_driving = true
        State._decision_queue = {}
        Bot.stop()
        Bot._levels = {}
        Bot.TUNE_OFF = {}
        Bot._watch = nil
        Bot.PACE_TICKS = 0
        Bot._PP.reset_game_state()
        Bot._H.reset()
        saved_print = _G.printToAll
        _G.printToAll = function() end
    end)

    after_each(function()
        Bot.stop()
        Bot._watch = nil
        Bot._levels = {}
        State.pending_decision = nil
        State._decision_queue = {}
        State.bot_players = {}
        State._bot_driving = nil
        _G.printToAll = saved_print
        _tts_mock.restore()
    end)

    ---Raise Whispers' reveal (player1 casts with X = `x`) against the bot's `hand`, then tick the bot until the
    ---prompts at its seat are gone. Returns the tick words, the answers the watchdog moved past, and stuck.
    local function reveal_against_bot(lv, hand, x)
        Bot.set_level("player2", lv)
        -- a bot that drives its seat is asked (an undriven bot seat reveals with no prompt)
        State._bot_driving = true
        assert.is_false(State.bot_undriven("player2"))
        State.players.player2.hand = hand
        local out = { words = {}, refused = 0, stuck = false, finished = false, asked = 0 }
        JonruSpells.whispers_reveal("player1", x, function()
            out.finished = true
        end)
        for _ = 1, 40 do
            local d = State.pending_decision
            if d == nil or d.player_key ~= "player2" then
                break
            end
            local w0 = Bot._watch
            local w = Bot.tick()
            out.words[#out.words + 1] = w
            if w == "acted" then
                out.asked = out.asked + 1
            end
            local nw = Bot._watch
            if w0 and nw and nw ~= w0 and nw.key == w0.key and nw.idx > w0.idx then
                out.refused = out.refused + 1
            end
            if w == "stuck" then
                out.stuck = true
                break
            end
        end
        out.said = table.concat(out.words, ",")
        return out
    end

    for _, lv in ipairs({ "normal", "hard" }) do
        it("W1. " .. lv .. ": four reveals from six different cards, each answered from the top of its list", function()
            local r = reveal_against_bot(lv, {
                "Corpseleech",
                "Preserved Atrocity",
                "Lobotomy",
                "Expropriate",
                "Body Harvest",
                "Jonru's Mastercraft",
            }, 4)
            assert.is_false(r.stuck, r.said)
            assert.are.equal(4, r.asked, r.said)
            assert.are.equal(0, r.refused, r.said)
            -- the reveals are done: the caster's own discard prompt (player1) is up
            assert.are.equal("player1", State.pending_decision and State.pending_decision.player_key)
        end)

        it("W2. " .. lv .. ": three reveals from four different cards never leave the bot stuck", function()
            local r = reveal_against_bot(lv, { "Corpseleech", "Preserved Atrocity", "Lobotomy", "Expropriate" }, 3)
            assert.is_false(r.stuck, r.said)
            assert.are.equal(0, r.refused, r.said)
            assert.are.equal("player1", State.pending_decision and State.pending_decision.player_key)
        end)
    end

    -- S225 fix round (review): the watchdog key names the prompt's source and step, so two different cards' choices
    -- back to back at one seat, with nothing else changing, are two questions; the same prompt raised again is still
    -- the engine refusing the answer (the same key: the watchdog steps to the next answer).
    local OPTS = {
        { key = "a1", label = "First" },
        { key = "a2", label = "Second" },
        { key = "a3", label = "Third" },
    }

    ---Raise `prompts[1]` at the bot's seat; each answer raises the next one (or, past the list, nothing). Ticks the
    ---bot until its seat has no prompt. Returns the answers in order and the watchdog's refusal steps.
    local function chain_against_bot(prompts)
        Bot.set_level("player2", "normal")
        local out = { answers = {}, refused = 0, stuck = false }
        local i = 0
        local function raise_next()
            i = i + 1
            local p = prompts[i]
            if not p then
                return
            end
            Templates.ability_choice({
                player_key = "player2",
                source = p.source,
                card_name = p.card_name,
                options = OPTS,
                data = p.data,
                on_choice = function(key)
                    out.answers[#out.answers + 1] = key
                    raise_next()
                end,
            })
        end
        raise_next()
        for _ = 1, 40 do
            local d = State.pending_decision
            if d == nil or d.player_key ~= "player2" then
                break
            end
            local w0 = Bot._watch
            local w = Bot.tick()
            local nw = Bot._watch
            if w0 and nw and nw ~= w0 and nw.key == w0.key and nw.idx > w0.idx then
                out.refused = out.refused + 1
            end
            if w == "stuck" then
                out.stuck = true
                break
            end
        end
        return out
    end

    it("W3. two different cards' choices back to back are two questions, each answered from the top", function()
        local r = chain_against_bot({
            { source = "Test Card A", card_name = "Test Card A" },
            { source = "Test Card B", card_name = "Test Card B" },
        })
        assert.is_false(r.stuck)
        assert.are.same({ "a1", "a1" }, r.answers)
        assert.are.equal(0, r.refused)
    end)

    it("W4. one card's two steps back to back are two questions", function()
        local r = chain_against_bot({
            { source = "Test Card A", data = { step = "keep" } },
            { source = "Test Card A", data = { step = "discard" } },
        })
        assert.is_false(r.stuck)
        assert.are.same({ "a1", "a1" }, r.answers)
        assert.are.equal(0, r.refused)
    end)

    it("W5. the same prompt raised again is read as a refusal: the watchdog steps to the next answer", function()
        local same = { source = "Test Card A", card_name = "Test Card A", data = { step = "keep" } }
        local r = chain_against_bot({ same, same, same })
        assert.is_false(r.stuck)
        assert.are.same({ "a1", "a2", "a3" }, r.answers)
        assert.are.equal(2, r.refused)
    end)
end)

describe("S225 Mad Jonru deck: the real unpack", function()
    local saved_get

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        saved_get = _G.getObjectFromGUID
    end)

    after_each(function()
        _G.getObjectFromGUID = saved_get
        _tts_mock.restore()
    end)

    ---A cloned box whose Deck holds the shipped CardIDs (GUIDs c1..c32).
    local function fake_box(card_ids)
        local contained = {}
        for i, cid in ipairs(card_ids) do
            contained[i] = { CardID = cid, GUID = "c" .. i }
        end
        local taken = {}
        local deck_obj = {
            getData = function()
                return { ContainedObjects = contained }
            end,
            takeObject = function(opts)
                taken[#taken + 1] = opts.guid
                local card_obj = {
                    getGUID = function()
                        return "out_" .. tostring(opts.guid)
                    end,
                }
                if opts.callback_function then
                    opts.callback_function(card_obj)
                end
                return card_obj
            end,
            shuffle = function() end,
        }
        local bag = {
            getObjects = function()
                return { { name = "Deck", guid = "deckguid" } }
            end,
            takeObject = function(opts)
                if opts.callback_function then
                    opts.callback_function(deck_obj)
                end
                return deck_obj
            end,
            destruct = function() end,
        }
        return {
            clone = function()
                return bag
            end,
        }, taken
    end

    it("U1. a seat that picks jonru gets Malwat Cauldron, 20 echo and Mad Jonru", function()
        local box, taken = fake_box(Game.DECKS.jonru.card_ids)
        local asked = nil
        _G.getObjectFromGUID = function(guid)
            asked = guid
            return box
        end
        local done = false
        Setup.unpack_deck_box(JONRU_GUID, "Red", function()
            done = true
        end)
        assert.is_true(done)
        assert.are.equal(JONRU_GUID, asked)
        local p = State.players.player1
        assert.are.equal("Malwat Cauldron", p.legacy_card)
        assert.are.equal(20, p.echo)
        assert.are.equal("Mad Jonru, Starving Maw", p.seeker_card)
        assert.are.same({ "Malwat Cauldron" }, State._legacy_effects.player1)
        assert.is_true(Legacies.seat_has_legacy_skill("player1", "Feverish Study"))
        assert.is_true(Legacies.seat_has_legacy_skill("player1", "Salvage the Flesh"))
        -- exactly the Seeker and the Legacy came out of the deck; the other 30 stay in it
        assert.are.equal(2, #taken)
        assert.are.same({}, State._legacy_effects.player2 or {})
    end)
end)
