-- S193 (online fix list 4.1, 5.2, 6.8): relic claims online.
--
--   5.2  debug lines left public chat: the no-valid-claims dump, "[Endgame]
--        +N mastery (was ...)", "[decision] relic_claim ...", the "no physical
--        card is bound" beacon and "[Combat] Returning relic ... (guid=...)" now
--        print only with Config.DEBUG_BEACONS. Where the table needs to know
--        something happened, a short player line stays (the claim and its
--        Mastery; the relic going back to the deck; a card to move by hand).
--   6.8  a seat whose unit stands near a husk but cannot claim is told why,
--        privately (Bridge.tell), with the gap in inches for "too far".
--   4.1  game_rules.md §12: "Unit is nearby a husk (within 1\" and in LoE)".
--        The LoE half was already enforced (S121, Movement.is_within_position);
--        can_claim_relic now SAYS which half failed (`no_loe`), keeping the
--        reason string the S121 spec pins. Both claim decisions carry the seat
--        that owns them in `player_key` for the online gates.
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
require("endgame")
require("phases")
require("terrain")
require("placement")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local RELIC = "S193 Reliquary"

local function relic_names(n)
    local names = {}
    for name, data in pairs(CARD_DB) do
        if data.card_type == "relic" then
            table.insert(names, name)
            if #names >= n then
                break
            end
        end
    end
    return names
end

describe("S193 relic claims online", function()
    local said -- public lines
    local told -- Bridge.tell calls { who, msg }

    local function unit(uid, owner, x, opts)
        opts = opts or {}
        State.add_test_unit({
            unit_id = uid,
            owner = owner,
            card_name = opts.card_name or ("Card " .. uid),
            position = { x, 1, opts.z or 0 },
            attachments = opts.attachments,
        })
        State.units[uid].base_radius = 0.5
        return uid
    end

    local function told_to(who)
        local out = {}
        for _, t in ipairs(told) do
            if t.who == who then
                table.insert(out, t.msg)
            end
        end
        return out
    end

    local function said_matching(needle)
        for _, line in ipairs(said) do
            if line:find(needle, 1, true) then
                return line
            end
        end
        return nil
    end

    before_each(function()
        State.init()
        State.current_phase = "end"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Terrain.reset()
        Config.DEBUG_BEACONS = false
        said = {}
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end
        told = {}
        _G.Bridge = {
            tell = function(who, msg)
                table.insert(told, { who = who, msg = tostring(msg) })
                return true
            end,
        }
        _G.CARD_DB[RELIC] = { card_type = "relic", name = RELIC, skills = {} }
    end)

    after_each(function()
        _G.CARD_DB[RELIC] = nil
    end)

    -- =========================================================
    -- 5.2 + 6.8: the no-valid-claims dump
    -- =========================================================
    describe("no valid claims", function()
        it("prints no dump to the table, and tells the seat its near miss with the gap", function()
            -- centre 2.0, unit 0.5, husk 0.4 -> 1.10" rim against 1"
            unit("knight", "player1", 0)
            State.add_test_husk({ husk_id = "h1", position = { 2.0, 1, 0 } })
            local check = Endgame.can_claim_relic("knight", "h1")
            assert.is_false(check.valid, "PRECONDITION: out of range")
            assert.are.equal("unit too far from husk", check.reason)

            Endgame.process_end_phase(function() end)

            assert.is_nil(said_matching("per-pair"), "the dump header is debug output")
            assert.is_nil(said_matching("thresh="), "the dump rows are debug output")
            local lines = told_to("player1")
            assert.are.equal(1, #lines, "one private line for the one near miss: " .. table.concat(lines, " | "))
            assert.is_truthy(lines[1]:find("Card knight", 1, true), lines[1])
            assert.is_truthy(lines[1]:find("too far", 1, true), lines[1])
            assert.is_truthy(lines[1]:find("1.10", 1, true), "the gap in inches: " .. lines[1])
            assert.are.equal(0, #told_to("player2"), "the other seat hears nothing")
        end)

        it("keeps the dump under Config.DEBUG_BEACONS", function()
            Config.DEBUG_BEACONS = true
            unit("knight", "player1", 0)
            State.add_test_husk({ husk_id = "h1", position = { 2.0, 1, 0 } })
            Endgame.process_end_phase(function() end)
            assert.is_not_nil(said_matching("per-pair"))
            assert.is_not_nil(said_matching("thresh="))
        end)

        it('says nothing about a unit more than 2" from every husk', function()
            unit("far", "player1", 0)
            State.add_test_husk({ husk_id = "h1", position = { 3.0, 1, 0 } }) -- rim 2.10"
            Endgame.process_end_phase(function() end)
            assert.are.equal(0, #told)
        end)

        it("names the reason: already carrying a relic", function()
            unit("sigrith", "player1", 0, { attachments = { RELIC } })
            State.add_test_husk({ husk_id = "h1", position = { 1.2, 1, 0 } })
            assert.are.equal("unit already has a relic", Endgame.can_claim_relic("sigrith", "h1").reason)
            Endgame.process_end_phase(function() end)
            local lines = told_to("player1")
            assert.are.equal(1, #lines)
            assert.is_truthy(lines[1]:find("already carries a relic", 1, true), lines[1])
        end)

        it("names the reason: an enemy near the husk, to each seat about its own unit", function()
            unit("a", "player1", 0)
            unit("b", "player2", 2.4)
            State.add_test_husk({ husk_id = "h1", position = { 1.2, 1, 0 } })
            Endgame.process_end_phase(function() end)
            local p1 = told_to("player1")
            local p2 = told_to("player2")
            assert.are.equal(1, #p1)
            assert.are.equal(1, #p2)
            assert.is_truthy(p1[1]:find("Card a", 1, true) and p1[1]:find("enemy", 1, true), p1[1])
            assert.is_truthy(p2[1]:find("Card b", 1, true) and p2[1]:find("enemy", 1, true), p2[1])
        end)

        it("does not tell a bot seat", function()
            State.bot_players = { player1 = true }
            unit("knight", "player1", 0)
            State.add_test_husk({ husk_id = "h1", position = { 2.0, 1, 0 } })
            Endgame.process_end_phase(function() end)
            assert.are.equal(0, #told)
        end)

        it("works without Bridge.tell", function()
            _G.Bridge = {}
            unit("knight", "player1", 0)
            State.add_test_husk({ husk_id = "h1", position = { 2.0, 1, 0 } })
            assert.has_no.errors(function()
                Endgame.process_end_phase(function() end)
            end)
        end)
    end)

    -- =========================================================
    -- 6.8 also when the OTHER seat has a claim
    -- =========================================================
    it("tells a near miss even when the other seat can claim", function()
        local names = relic_names(1)
        State.relic_display = { names[1] }
        unit("claimer", "player2", 10)
        State.add_test_husk({ husk_id = "h2", position = { 11.2, 1, 0 } })
        unit("knight", "player1", 0)
        State.add_test_husk({ husk_id = "h1", position = { 2.0, 1, 0 } })
        State._decision_auto_resolver = function(d)
            if d.type == "relic_claim" then
                return { unit_id = "claimer", husk_id = "h2", source = { type = "display", relic_name = names[1] } }
            end
            return nil
        end
        Endgame.process_end_phase(function() end)
        assert.is_nil(State.husks.h2, "PRECONDITION: player2 claimed")
        local lines = told_to("player1")
        assert.are.equal(1, #lines, table.concat(lines, " | "))
        assert.is_truthy(lines[1]:find("too far", 1, true), lines[1])
        assert.are.equal(0, #told_to("player2"), "a unit that CAN claim is not told it cannot")
    end)

    it("does not tell a unit that can claim one husk about a near miss on another", function()
        local names = relic_names(1)
        State.relic_display = { names[1] }
        unit("u", "player1", 0)
        State.add_test_husk({ husk_id = "near", position = { 1.2, 1, 0 } })
        State.add_test_husk({ husk_id = "miss", position = { -2.0, 1, 0 } })
        assert.is_true(Endgame.can_claim_relic("u", "near").valid, "PRECONDITION")
        assert.is_false(Endgame.can_claim_relic("u", "miss").valid, "PRECONDITION")
        Endgame.tell_failed_claims()
        assert.are.equal(0, #told)
    end)

    -- =========================================================
    -- 4.1: line of effect
    -- =========================================================
    describe('line of effect (game_rules.md §12: within 1" and in LoE)', function()
        local function wall()
            local poly = { { -0.1, -3 }, { 0.1, -3 }, { 0.1, 3 }, { -0.1, 3 } }
            Terrain.register_terrain({
                guid = "s193_wall",
                card_name = "S193 Wall",
                position = { 0, 0, 0 },
                footprint = Geometry.make_footprint({ poly }, { 0, 0 }, 0),
                regions = { { kind = "tall", polygon = poly } },
                skills = {},
            })
        end

        it("refuses a claim across tall terrain, says it is LoE, and tells the seat so", function()
            unit("u", "player1", -0.75)
            State.add_test_husk({ husk_id = "h1", position = { 0.75, 1, 0 } })
            Engagement.update()
            assert.is_true(Endgame.can_claim_relic("u", "h1").valid, "PRECONDITION: claimable without the wall")
            wall()
            local check = Endgame.can_claim_relic("u", "h1")
            assert.is_false(check.valid)
            assert.is_true(check.no_loe, "the refusal says the distance was fine and LoE was not")

            Endgame.process_end_phase(function() end)
            local lines = told_to("player1")
            assert.are.equal(1, #lines)
            assert.is_truthy(lines[1]:find("line of effect", 1, true), lines[1])
            assert.is_nil(lines[1]:find("too far", 1, true), "not a distance problem: " .. lines[1])
        end)

        it("a plain distance refusal is not marked no_loe", function()
            unit("u", "player1", 0)
            State.add_test_husk({ husk_id = "h1", position = { 2.0, 1, 0 } })
            assert.is_nil(Endgame.can_claim_relic("u", "h1").no_loe)
        end)
    end)

    -- =========================================================
    -- 4.1: the decisions name their seat
    -- =========================================================
    describe("decision ownership", function()
        it("the claim order belongs to the initiative seat, the claim to the claimer", function()
            local names = relic_names(1)
            State.relic_display = { names[1] }
            State.initiative = "player2"
            unit("p1u", "player1", 0)
            State.add_test_husk({ husk_id = "h1", position = { 1.2, 1, 0 } })
            local seen = {}
            State._decision_auto_resolver = function(d)
                table.insert(seen, { type = d.type, pk = d.player_key })
                if d.type == "end_phase_claim_order" then
                    return "player1"
                end
                return nil
            end
            Endgame.process_end_phase(function() end)
            assert.are.equal("end_phase_claim_order", seen[1].type)
            assert.are.equal("player2", seen[1].pk, "the initiative holder chooses the order")
            assert.are.equal("relic_claim", seen[2].type)
            assert.are.equal("player1", seen[2].pk, "the claimer owns the claim")
        end)
    end)

    -- =========================================================
    -- 5.2: claim lines
    -- =========================================================
    describe("claim_relic chat", function()
        local function claimable()
            unit("u", "player1", 0)
            State.add_test_husk({ husk_id = "h1", position = { 1.2, 1, 0 } })
            return "u", "h1"
        end

        it("says who claimed what and the Mastery, without the debug line", function()
            local names = relic_names(1)
            State.relic_display = { names[1] }
            State.players.player1.color = "Red"
            State.players.player1.mastery = 15
            local uid, hid = claimable()
            assert.is_true(Endgame.claim_relic(uid, hid, { type = "display", relic_name = names[1] }))
            assert.is_nil(said_matching("mastery (was"), "the before/after trace is debug output")
            local line = said_matching(" claims ")
            assert.is_not_nil(line, "a public claim line: " .. table.concat(said, " | "))
            assert.is_truthy(line:find("Red", 1, true), line)
            assert.is_truthy(line:find("Card u", 1, true), line)
            assert.is_truthy(line:find("+10", 1, true), line)
            assert.is_truthy(line:find("25", 1, true), "the new total: " .. line)
        end)

        it("keeps the mastery trace under Config.DEBUG_BEACONS", function()
            Config.DEBUG_BEACONS = true
            State.relic_deck = { RELIC }
            local uid, hid = claimable()
            assert.is_true(Endgame.claim_relic(uid, hid, { type = "deck" }), "PRECONDITION: the claim lands")
            assert.is_not_nil(said_matching("mastery (was"))
        end)

        it("an unbound display card: a short move-it-by-hand line, no State dump", function()
            local names = relic_names(1)
            State.relic_display = { names[1] }
            State.relic_display_guids = {}
            local uid, hid = claimable()
            Endgame.claim_relic(uid, hid, { type = "display", relic_name = names[1] })
            assert.is_nil(said_matching("no physical card is bound"), "debug output")
            local line = said_matching("Move it under the unit by hand")
            assert.is_not_nil(line, "the table still learns a card needs moving: " .. table.concat(said, " | "))
            assert.is_truthy(line:find(names[1], 1, true), line)
            assert.is_nil(line:find("relic_display_guids", 1, true), line)
        end)
    end)

    -- =========================================================
    -- 5.2: the relic_claim refusal lines
    -- =========================================================
    it("off the online table the [decision] re-prompt stays (play_console / agent_bridge read it)", function()
        local names = relic_names(1)
        State.relic_display = { names[1] }
        unit("u", "player1", 0)
        State.add_test_husk({ husk_id = "h1", position = { 1.2, 1, 0 } })
        local answers = 0
        State._decision_auto_resolver = function(d)
            if d.type == "end_phase_claim_order" then
                return "player1"
            end
            answers = answers + 1
            if answers == 1 then
                return { pass = true }
            end
            return { unit_id = "u", husk_id = "h1", source = { type = "display", relic_name = names[1] } }
        end
        Endgame.process_end_phase(function() end)
        assert.is_not_nil(said_matching("[decision] relic_claim"))
        assert.are.equal(0, #told_to("player1"), "no second, private copy in hot seat")
    end)

    it("a refused claim answer is told to the claimer only, not printed as [decision]", function()
        State.hot_seat = false -- online: the private line replaces the public re-prompt
        local names = relic_names(1)
        State.relic_display = { names[1] }
        unit("u", "player1", 0)
        State.add_test_husk({ husk_id = "h1", position = { 1.2, 1, 0 } })
        local answers = 0
        State._decision_auto_resolver = function(d)
            if d.type == "end_phase_claim_order" then
                return "player1"
            end
            answers = answers + 1
            if answers == 1 then
                return { pass = true }
            end
            return { unit_id = "u", husk_id = "h1", source = { type = "display", relic_name = names[1] } }
        end
        Endgame.process_end_phase(function() end)
        assert.is_nil(said_matching("[decision] relic_claim"))
        local lines = told_to("player1")
        assert.is_truthy(#lines >= 1, "the claimer is told why")
        assert.is_truthy(lines[1]:find("must claim", 1, true), lines[1])
    end)

    -- =========================================================
    -- 5.2: Combat's relic return line
    -- =========================================================
    describe("a carrier's relic going back to the deck", function()
        local returns
        before_each(function()
            returns = {}
            _G.Bridge.return_relic_to_deck = function(guid)
                table.insert(returns, guid)
                return true
            end
            _G.getObjectFromGUID = function()
                return nil
            end
            _G.getAllObjects = function()
                return {}
            end
        end)

        local function dead_carrier()
            State.add_test_unit({
                unit_id = "c1",
                owner = "player1",
                card_name = "Arcane Sentinel",
                health = 0,
                position = { 4, 1, 6 },
                attachments = { RELIC },
            })
            State.units.c1.attachment_guids = { "s193_relic_guid" }
            return State.units.c1
        end

        it("says the relic returns to the deck, without the GUID", function()
            Combat.lose_relic_on_defeat("c1", dead_carrier())
            assert.are.same({ "s193_relic_guid" }, returns)
            assert.is_nil(said_matching("Returning relic"), "the [Combat] trace is debug output")
            local line = said_matching("to deck on carrier defeat")
            assert.is_not_nil(line, table.concat(said, " | "))
            assert.is_truthy(line:find(RELIC, 1, true), line)
            assert.is_nil(line:find("guid", 1, true), line)
            assert.is_nil(line:find("s193_relic_guid", 1, true), line)
        end)

        it("keeps the trace under Config.DEBUG_BEACONS", function()
            Config.DEBUG_BEACONS = true
            Combat.lose_relic_on_defeat("c1", dead_carrier())
            assert.is_not_nil(said_matching("Returning relic"))
        end)
    end)
end)
