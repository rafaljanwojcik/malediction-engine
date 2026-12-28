-- S210 (Nar'Tak stage 15, the deck): Nar'Tak Bluebane is a seeker a player can
-- pick. The menu row (lua/setup.lua SEEKER_LIST), the generated button
-- handlers, the panel's visible buttons, the bot's auto-pick, the confirm
-- button's unpack of the mod's own box (GUID c6c7e7), and the starting state the
-- REAL unpack (Setup.unpack_deck_box) leaves: the legacy Guise of the Videre
-- recorded and registered, 20 echo, the Seeker card recorded, the other 30
-- cards all supported. The bag's CardIDs come from the harness fixture that
-- scripts/gen_seeker_decks.py writes from the mod JSON (the box's Deck in its
-- own order).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local NARTAK_GUID = "c6c7e7"

-- The box's contents by card (docs/dev/new_seeker_decks_scope.md; the mod's bag).
local BAG_COUNTS = {
    ["Intemerate Charm"] = 1,
    ["Anga-Kith Fangs"] = 2,
    ["Hunter's Scenthound"] = 3,
    ["Striga Hunter"] = 2,
    ["Helena, Bane of the Striga"] = 1,
    ["Break the Striga"] = 3,
    ["Speak no Evil"] = 2,
    ["For Hate's Sake"] = 1,
    ["Nar'Tak Bluebane"] = 1,
    ["Guise of the Videre"] = 1,
    ["Anga Pummeler"] = 3,
    ["Anga Ravager"] = 2,
    ["Ka'Raa, Eyes of Avakra"] = 1,
    ["Warana"] = 3,
    ["Ritual of the Bloodfruit"] = 2,
    ["Triumph Over Weakness"] = 1,
    ["Knight of the Takras"] = 3,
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

describe("S210 Nar'Tak deck: the seeker menu", function()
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

    it("D1. the panel has a Nar'Tak Bluebane portrait for Red and for Blue, after Ingor", function()
        local xml = Setup.init_ui()
        assert.is_truthy(xml:find('id="seekerRed_nartak" onClick="onSeekerRed_nartak"', 1, true))
        assert.is_truthy(xml:find('id="seekerBlue_nartak" onClick="onSeekerBlue_nartak"', 1, true))
        assert.is_truthy(xml:find('image="engineSeekerPortrait_nartak"', 1, true))
        -- menu order within a seat's row (S231: one row of portraits per seat)
        local prev = xml:find('id="seekerRed_ingor"', 1, true)
        local this = xml:find('id="seekerRed_nartak"', 1, true)
        local nxt = xml:find('id="seekerRed_vorendal"', 1, true)
        assert.is_true(prev < this and this < nxt)
    end)

    -- Mad Jonru stage 13 (2026-12-09): a twelfth seeker; D2 and D4 count it (spec/s225_jonru_deck_spec.lua D2, D4)
    -- AMENDED 2026-12-27 (S351, the Decks screen): the custom-deck tile left the seeker panel (a custom deck is
    -- imported in the Decks screen), so a row holds the 12 seekers only.
    it("D2. the panel is big enough for its tiles (12 seekers, two seats)", function()
        local xml = Setup.init_ui()
        local h = tonumber(xml:match('<Panel id="seekerPanel"%s+height="(%d+)"'))
        local w = tonumber(xml:match('<Panel id="seekerPanel"%s+height="%d+" width="(%d+)"'))
        local tiles = 0
        for _ in xml:gmatch('<Button id="seekerRed_') do
            tiles = tiles + 1
        end
        assert.are.equal(12, tiles) -- 12 seekers
        local size = tonumber(xml:match('<Panel id="seekerRedTile_sigrith" preferredWidth="(%d+)"'))
        -- a row: the tiles and a gap of 6 between them, inside a padding of 16 + 16
        assert.is_true(w >= tiles * size + (tiles - 1) * 6 + 32, "panel width " .. tostring(w))
        -- title 34, two seats (name line 40 + tiles), spacer 4, START GAME 40, six gaps of 6, padding 32
        assert.is_true(h >= 34 + 2 * (40 + size) + 4 + 40 + 36 + 32, "panel height " .. tostring(h))
    end)

    it("D3. the generated handlers select nartak for either seat", function()
        assert.is_function(rawget(_G, "onSeekerRed_nartak"))
        assert.is_function(rawget(_G, "onSeekerBlue_nartak"))
        rawget(_G, "onSeekerRed_nartak")()
        assert.are.equal("nartak", Setup.get_seeker_selection().red)
        rawget(_G, "onSeekerBlue_nartak")()
        assert.are.equal("nartak", Setup.get_seeker_selection().blue)
    end)

    it("D4. the bot's auto-pick draws from all twelve seekers but the other seat's, nartak included", function()
        State.bot_players = { player2 = true }
        Setup.select_seeker("red", "sigrith")
        local real_random = math.random
        local sizes = {}
        math.random = function(a, b) -- luacheck: ignore 122
            if a == 1 and b then
                sizes[#sizes + 1] = b
                return 4 -- the pool order is SEEKER_LIST's less sigrith: auric, thundersteps, ingor, nartak
            end
            return real_random(a, b)
        end
        Setup.clear_seeker("blue")
        local ok, picked = pcall(Setup._auto_pick_bot_seekers)
        math.random = real_random -- luacheck: ignore 122
        assert.is_true(ok, tostring(picked))
        assert.are.same({ 11 }, sizes)
        assert.are.equal("nartak", picked.blue)
        assert.are.equal("nartak", Setup.get_seeker_selection().blue)
        assert.are.equal(1, lines_with("plays Nar'Tak Bluebane."))
    end)

    it("D5. confirming a nartak seat unpacks the mod's own box, c6c7e7", function()
        local unpacked = {}
        Setup.unpack_deck_box = function(guid, color)
            unpacked[color] = guid
        end
        Setup.select_seeker("red", "nartak")
        Setup.select_seeker("blue", "ingor")
        onConfirmSeekers()
        assert.are.equal(NARTAK_GUID, unpacked.Red)
        assert.are.equal("7fc030", unpacked.Blue)
    end)
end)

describe("S210 Nar'Tak deck: the box", function()
    before_each(function()
        _tts_mock.snapshot()
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    it("B1. the harness fixture holds the box's 32 cards, by card as the bag ships them", function()
        local box = Game.DECKS.nartak
        assert.is_table(box, "scripts/bot_match/seeker_decks.lua has no nartak deck")
        assert.are.equal(NARTAK_GUID, box.box_guid)
        assert.are.equal("primal", box.faction)
        assert.are.equal(32, #box.card_ids)
        local counts = {}
        for _, cid in ipairs(box.card_ids) do
            assert.is_true(cid >= 18100 and cid <= 19700, tostring(cid))
            local name = CARD_ID_MAP[cid]
            assert.is_string(name, tostring(cid))
            counts[name] = (counts[name] or 0) + 1
        end
        assert.are.same(BAG_COUNTS, counts)
    end)

    it("B2. every card resolves to a supported CARD_DB row: 30 deck cards, the Seeker, the Legacy", function()
        local d = Game.resolve_deck("nartak")
        assert.are.same({}, d.unmapped)
        assert.are.equal("Nar'Tak Bluebane", d.seeker)
        assert.are.equal("Guise of the Videre", d.legacy)
        assert.are.equal(30, #d.deck)
        for _, name in ipairs(d.deck) do
            local cd = CARD_DB[name]
            assert.is_table(cd, name)
            assert.is_nil(cd.unsupported, name)
            assert.is_true(cd.card_type ~= "seeker" and cd.card_type ~= "legacy", name)
        end
        assert.are.equal(20, CARD_DB["Guise of the Videre"].echo_cost)
    end)

    it("B3. the box's 16 models are each unit card's copies plus the Seeker, each with a base size", function()
        local models = Game.models_of("nartak")
        assert.are.equal(16, #models)
        for _, name in ipairs(models) do
            assert.is_truthy(Game.base_radius_of(name), name)
        end
    end)

    it("B4. the harness terrain for nartak is the box's five Astarian Pathways pieces", function()
        local list = Game.terrain_of("nartak")
        assert.is_table(list)
        assert.are.equal(5, #list)
        local scales = {}
        for i, rec in ipairs(list) do
            assert.are.equal("terrain_" .. i, rec.key)
            assert.are.equal("Astarian Pathways", rec.card_name)
            scales[#scales + 1] = string.format("%.3f", rec.scale[1])
        end
        table.sort(scales)
        -- the scales of the five tokens in the mod's Nar'Tak Terrain bag (the same five pieces as Auric's)
        assert.are.same({ "0.999", "1.000", "1.101", "1.703", "2.118" }, scales)
    end)
end)

describe("S210 Nar'Tak deck: the harness's use counters (scripts/bot_match/usage.lua)", function()
    -- read once, as the file loads: the world installs the counters. A later test in this file (and other
    -- specs in the same process) uninstalls them, so a shuffled order must not decide this.
    local installed_by_the_world = Game.Usage.installed()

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

    it("G1. counts a spell, a skill and a discard answer by seat while a game runs, nothing between games", function()
        assert.is_true(installed_by_the_world)
        assert.is_true(Game.Usage.installed())
        local res = { player1 = {}, player2 = {} }
        Game.Usage.res = res
        State.units.k1 = { owner = "player2", card_name = "Knight of the Takras" }
        Events.fire("on_spell_played", { player_key = "player1", card_name = "Warana" })
        Events.fire("on_skill_used", { unit_id = "k1", skill_name = "Rushdown" })
        State.set_pending_decision({
            type = "optional_discard",
            player_key = "player2",
            context = { source = "Harvest", candidates = { "Warana" } },
            callback = function() end,
        })
        State.resolve_decision({ card_name = "Warana" })
        assert.are.same({ ["spell:Warana"] = 1 }, res.player1)
        assert.are.equal(1, res.player2["skill:Rushdown"])
        assert.are.equal(1, res.player2["answer:optional_discard:Harvest:discard"])
        Game.Usage.res = nil
        Events.fire("on_spell_played", { player_key = "player1", card_name = "Warana" })
        assert.are.equal(1, res.player1["spell:Warana"])
    end)

    ---Raise a prompt and answer it (the real State.resolve_decision, wrapped).
    local function answer(dtype, pk, context, choice)
        State.set_pending_decision({ type = dtype, player_key = pk, context = context, callback = function() end })
        State.resolve_decision(choice)
    end

    it("G1b. books each prompt's answer by its word: a unit pick, a decline, an auto, a discard", function()
        local res = { player1 = {}, player2 = {} }
        Game.Usage.res = res
        State.units.h1 = { owner = "player2", card_name = "Striga Hunter" }
        -- Spellbreaker (templates.lua): one option per Hunter, keyed by its unit id, then the decline
        local spellbreaker = {
            source = "Spellbreaker",
            options = {
                { key = "h1", label = "Striga Hunter" },
                { key = "decline", label = "Decline", decline = true },
            },
        }
        answer("ability_choice", "player2", spellbreaker, { key = "h1" })
        answer("ability_choice", "player2", spellbreaker, { key = "decline" })
        answer("ability_choice", "player2", spellbreaker, { auto = true })
        -- Stance: plain option keys stay themselves
        local stance =
            { source = "Stance", options = { { key = "acc", label = "ACC" }, { key = "spd", label = "SPD" } } }
        answer("ability_choice", "player1", stance, { key = "spd" })
        -- Harvest's optional discard: a pick, a decline, the engine's fallback
        local harvest = { source = "Harvest", candidates = { "Warana" } }
        answer("optional_discard", "player1", harvest, { card_name = "Warana" })
        answer("optional_discard", "player1", harvest, "decline")
        answer("optional_discard", "player2", harvest, { auto = true })
        answer("cleave_attack", "player1", { source = "Rushdown" }, { target_id = "h1" })
        answer("cleave_attack", "player1", { source = "Rushdown" }, "decline")
        answer("cleave_attack", "player1", { source = "Rushdown" }, { auto = true })
        assert.are.same({
            ["answer:ability_choice:Spellbreaker:pick"] = 1,
            ["answer:ability_choice:Spellbreaker:decline"] = 1,
            ["answer:ability_choice:Spellbreaker:auto"] = 1,
            ["answer:optional_discard:Harvest:auto"] = 1,
        }, res.player2)
        assert.are.same({
            ["answer:ability_choice:Stance:spd"] = 1,
            ["answer:optional_discard:Harvest:discard"] = 1,
            ["answer:optional_discard:Harvest:decline"] = 1,
            ["answer:cleave_attack:Rushdown:attack"] = 1,
            ["answer:cleave_attack:Rushdown:decline"] = 1,
            ["answer:cleave_attack:Rushdown:auto"] = 1,
        }, res.player1)
    end)

    it("G1c. a cancel, a free attack, Stone's Dominance's echo and a deploy in place go to the right seat", function()
        local res = { player1 = {}, player2 = {} }
        Game.Usage.res = res
        State.units.h1 = { owner = "player2", card_name = "Striga Hunter" }
        State.units.n1 = { owner = "player1", card_name = "Nar'Tak Bluebane" }
        State.players.player1.echo = 3
        State.players.player2.echo = 3
        local saved_deploy = ConvokeFallen.deploy_in_place
        -- the inner functions, stubbed under the counters (install() wraps what is there)
        Actions._resolve_free_attack = function(_, _, _, _, cb)
            cb({ valid = true })
            return "free-ret"
        end
        Spells.spell_played_reactions = function(ctx, on_done)
            local r = { cancelled = ctx.card_name == "Warana", by = "h1" }
            on_done(r)
            return r
        end
        Legacies.stones_dominance_check = function(pk, data)
            if data.dealt >= 3 then
                State.players[pk].echo = State.players[pk].echo + 1
            end
        end
        ConvokeFallen.deploy_in_place = function(spec)
            if spec.card_name == "Anga Ravager" then
                return "u_new", nil, {}, {}
            end
            return nil, "no_room", {}, {}
        end
        local ok, err = pcall(function()
            Game.Usage.install()
            -- Spellbreaker's Hunter (player2's) cancels player1's Warana; a spell nobody cancels books nothing
            Spells.spell_played_reactions(
                { player_key = "player1", card_name = "Warana", async = true },
                function() end
            )
            Spells.spell_played_reactions({ player_key = "player1", card_name = "Speak no Evil" }, function() end)
            -- free attacks by the attacker's owner, labelled by the die's reason, else the grant, else the source
            Actions._resolve_free_attack("h1", "n1", "ranged", { roll = { reason = "spellbreaker" } }, function() end)
            Actions._resolve_free_attack("n1", "h1", "melee", { grant_source = "For Hate's Sake" }, function() end)
            Actions._resolve_free_attack("n1", "h1", "melee", { source = "cleave_retaliation" }, function() end)
            Actions._resolve_free_attack("n1", "h1", "melee", nil, function() end)
            -- Stone's Dominance: only a check that paid the echo counts
            Legacies.stones_dominance_check("player1", { dealt = 2 })
            Legacies.stones_dominance_check("player1", { dealt = 4 })
            -- a deploy in place: a success, and a try that deployed nothing
            ConvokeFallen.deploy_in_place({ pk = "player1", card_name = "Anga Ravager", source = "hand" })
            ConvokeFallen.deploy_in_place({ pk = "player1", card_name = "Warana", source = "deck" })
        end)
        Game.Usage.uninstall()
        ConvokeFallen.deploy_in_place = saved_deploy
        assert(ok, err)
        assert.are.same({
            ["cancel:Striga Hunter"] = 1,
            ["free_attack:spellbreaker"] = 1,
        }, res.player2)
        assert.are.same({
            ["free_attack:granted:For Hate's Sake"] = 1,
            ["free_attack:cleave_retaliation"] = 1,
            ["free_attack:other"] = 1,
            ["stones_dominance:echo"] = 1,
            ["deploy_in_place:hand"] = 1,
            ["deploy_in_place_failed:deck"] = 1,
        }, res.player1)
    end)

    it("G2. a wrapped function's arguments and results pass through unchanged, counting or not", function()
        local saved_deploy = ConvokeFallen.deploy_in_place
        local calls = {}
        local function inner(tag)
            return function(...)
                calls[#calls + 1] = { tag, select("#", ...), ... }
                return tag .. "-1", nil, tag .. "-3"
            end
        end
        Events.fire = inner("fire")
        State.resolve_decision = inner("resolve")
        Actions._resolve_free_attack = inner("free")
        Spells.spell_played_reactions = inner("reactions")
        Legacies.stones_dominance_check = inner("stones")
        ConvokeFallen.deploy_in_place = inner("deploy")
        local got = {}
        local ok, err = pcall(function()
            Game.Usage.install()
            assert.is_true(Game.Usage.installed())
            for _, on in ipairs({ true, false }) do
                Game.Usage.res = on and { player1 = {}, player2 = {} } or nil
                local function call(tag, f, ...)
                    got[#got + 1] = { tag, table.pack(f(...)) }
                end
                call("fire", Events.fire, "on_spell_played", { player_key = "player1", card_name = "Warana" }, 7)
                call("resolve", State.resolve_decision, "decline", 8)
                call("free", Actions._resolve_free_attack, "u1", "u2", "melee", {}, nil, 9)
                call("reactions", Spells.spell_played_reactions, { player_key = "player1" }, nil, 10)
                call("stones", Legacies.stones_dominance_check, "player1", {}, 11)
                call("deploy", ConvokeFallen.deploy_in_place, { pk = "player1", source = "hand" }, 12)
            end
        end)
        Game.Usage.uninstall()
        ConvokeFallen.deploy_in_place = saved_deploy
        assert(ok, err)
        -- each inner ran exactly once per call, with every argument (the trailing extra included)
        assert.are.equal(12, #calls)
        assert.are.equal(12, #got)
        for _, g in ipairs(got) do
            local tag, out = g[1], g[2]
            assert.are.equal(3, out.n, tag)
            assert.are.equal(tag .. "-1", out[1], tag)
            assert.is_nil(out[2], tag)
            assert.are.equal(tag .. "-3", out[3], tag)
        end
        assert.are.same({ "fire", 3, "on_spell_played" }, { calls[1][1], calls[1][2], calls[1][3] })
        assert.are.equal(7, calls[1][5])
        assert.are.equal(9, calls[3][8])
        assert.are.equal(12, calls[6][4])
    end)

    it(
        "G3. each entry point is wrapped once, however often usage.lua is loaded; a re-loaded module is wrapped again",
        function()
            local res = { player1 = {}, player2 = {} }
            -- a second load of the file (game.lua is loaded by many specs in one process) installs over the first
            local U2 = dofile("scripts/bot_match/usage.lua")
            local ok, err = pcall(function()
                U2.install()
                Game.Usage.install()
                U2.install()
                assert.is_true(Game.Usage.installed())
                -- both loads counting into one table: a second layer of wrappers would count twice
                U2.res = res
                Game.Usage.res = res
                Events.fire("on_spell_played", { player_key = "player1", card_name = "Warana" })
                assert.are.same({ ["spell:Warana"] = 1 }, res.player1)
                -- a fresh, unwrapped function (a spec re-loaded the module): the next install() wraps it
                Events.fire = function() end
                assert.is_false(U2.installed())
                U2.install()
                Events.fire("on_spell_played", { player_key = "player1", card_name = "Warana" })
                assert.are.same({ ["spell:Warana"] = 2 }, res.player1)
            end)
            U2.res = nil
            Game.Usage.install()
            assert(ok, err)
        end
    )
end)

-- One seeded game (Nar'Tak against Polinore, 3 rounds) played with the counters, without them, and with them again.
describe("S210 Nar'Tak deck: the use counters only watch a real game", function()
    local O = {
        seed = 11,
        p1 = { seeker = "nartak", level = "normal" },
        p2 = { seeker = "polinore", level = "normal" },
        max_rounds = 3,
    }
    local runs = {}

    local function fingerprint(r)
        return table.concat({
            tostring(r.outcome),
            tostring(r.ticks),
            tostring(r.round),
            tostring(r.winner),
            Game.json(r.mastery),
            Game.json(r.answer_counts),
        }, " | ")
    end

    setup(function()
        Game.set_deterministic(true)
        runs.on = Game.play_one(O)
        local usage = Game.Usage
        usage.uninstall()
        Game.Usage = nil
        local ok, r = pcall(Game.play_one, O)
        Game.Usage = usage
        runs.off = ok and r or { outcome = "error", reason = tostring(r) }
        -- play_one installs the counters again by itself
        runs.again = Game.play_one(O)
        Game.set_deterministic(false)
    end)

    it("G4. play_one counts what the seats did: Nar'Tak's spell, grant and free attack, Polinore's spells", function()
        local u = runs.on.usage
        assert.is_table(u)
        assert.are.equal(1, u.player1["spell:For Hate's Sake"])
        -- S246 (a charge may sidestep obstacles inside its traced line): this game's course depends on which spec
        -- file ran before it in the same process (measured on main too: 224 ticks alone, 221 after s75_p1_spec), and
        -- with the dodge the grantee takes its granted action as a charge in one course and as the free attack in
        -- the other. Either way the spell grants exactly once, and a granted attack is counted as a free attack;
        -- the free-attack counter itself is pinned by the synthetic events above ("free_attack:granted:...")
        local as_action = u.player1["grant:For Hate's Sake:ap_action"] or 0
        local as_attack = u.player1["grant:For Hate's Sake:attack"] or 0
        assert.are.equal(1, as_action + as_attack)
        assert.are.equal(as_attack, u.player1["free_attack:granted:For Hate's Sake"] or 0)
        assert.is_true((u.player2["spell:Twin Flames"] or 0) > 0)
        assert.are.same(runs.on.usage, runs.again.usage)
        assert.is_nil(Game.Usage.res, "counting stops with the game")
    end)

    it("G5. the same game with the counters off: the same outcome, ticks, rounds and answers", function()
        assert.are_not.equal("error", runs.off.outcome, tostring(runs.off.reason))
        assert.are.equal(fingerprint(runs.on), fingerprint(runs.off))
        assert.are.equal(fingerprint(runs.on), fingerprint(runs.again))
        assert.are.same({ player1 = {}, player2 = {} }, runs.off.usage)
    end)

    it("G6. a seat that counted nothing is written {} in the result's JSON", function()
        assert.are.equal('{"player1":{},"player2":{}}', Game.json(runs.off.usage))
        assert.are.equal("[]", Game.json({}))
    end)
end)

describe("S210 Nar'Tak deck: the real unpack", function()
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

    it("U1. a seat that picks nartak gets Guise of the Videre, 20 echo and Nar'Tak Bluebane", function()
        local box, taken = fake_box(Game.DECKS.nartak.card_ids)
        local asked = nil
        _G.getObjectFromGUID = function(guid)
            asked = guid
            return box
        end
        local done = false
        Setup.unpack_deck_box(NARTAK_GUID, "Blue", function()
            done = true
        end)
        assert.is_true(done)
        assert.are.equal(NARTAK_GUID, asked)
        local p = State.players.player2
        assert.are.equal("Guise of the Videre", p.legacy_card)
        assert.are.equal(20, p.echo)
        assert.are.equal("Nar'Tak Bluebane", p.seeker_card)
        assert.are.same({ "Guise of the Videre" }, State._legacy_effects.player2)
        assert.is_true(Legacies.seat_has_legacy_skill("player2", "Stone's Dominance"))
        assert.is_true(Legacies.seat_has_legacy_skill("player2", "Bloodboil"))
        -- Stone's Dominance's handler is live for this session (no reload needed)
        assert.is_table(Events._handlers_by_source["legacy:stones_dominance:player2"])
        -- exactly the Seeker and the Legacy came out of the deck; the other 30 stay in it
        assert.are.equal(2, #taken)
        assert.are.same({}, State._legacy_effects.player1 or {})
    end)
end)
