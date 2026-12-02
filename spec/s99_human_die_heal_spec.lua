-- S99 backlog item 4 (the missing die). S96's heal reached bot seats only:
-- `Bridge.get_player_die` (which puts a fresh unlocked d20 on the seat's spot
-- when none of its tint is on the table) had one engine caller,
-- `Bot.roll_physical`. A HUMAN whose die had vanished was asked to roll and had
-- nothing on the table to roll: the prompt could not be answered.
--
-- Every physical roll, for every seat, waits in `Combat.await_player_roll`. It
-- now asks for the seat's die when it registers the waiter, so the heal runs
-- before the player looks for the die.
require("config")
require("cards")
require("state")
require("events")
require("bridge")
require("combat")

describe("S99 -- a seat asked to roll gets a missing table die back", function()
    local saved = {}
    local cloned, said

    local function die(guid, tint, x, locked)
        local d = { guid = guid, name = "Die_20", locked = locked, pos = { x = x, y = 1.5, z = 0 } }
        d.getGUID = function()
            return d.guid
        end
        d.getColorTint = function()
            return tint
        end
        d.getPosition = function()
            return d.pos
        end
        d.setLock = function(v)
            d.locked = v
        end
        d.clone = function(params)
            local c = die(guid .. "_clone", tint, params.position[1], d.locked)
            c.pos = { x = params.position[1], y = params.position[2], z = params.position[3] }
            table.insert(cloned, c)
            return c
        end
        return d
    end

    local RED = { r = 0.87, g = 0, b = 0 }
    local BLUE = { r = 0.14, g = 0.2, b = 0.99 }

    local function world(objs)
        _G.getAllObjects = function()
            return objs
        end
        _G.getObjectFromGUID = function(g)
            for _, list in ipairs({ objs, cloned }) do
                for _, o in ipairs(list) do
                    if o.getGUID() == g then
                        return o
                    end
                end
            end
            return nil
        end
    end

    before_each(function()
        for _, k in ipairs({ "getAllObjects", "getObjectFromGUID", "printToAll" }) do
            saved[k] = _G[k]
        end
        cloned, said = {}, {}
        _G.printToAll = function(m)
            table.insert(said, tostring(m))
        end
        Bridge.reset_die_cache()
        Bridge._healed_dice = {}
        Combat._roll_waiters = {}
        Combat._die_override = nil
    end)

    after_each(function()
        for k, v in pairs(saved) do
            _G[k] = v
        end
        Bridge.reset_die_cache()
        Bridge._healed_dice = {}
        Combat._roll_waiters = {}
    end)

    it("no die of the seat's tint on the table: one is placed on its spot, and the waiter still waits", function()
        world({ die("c3961f", RED, 145, true), die("blue_tbl", BLUE, -5, false) })
        local got = nil

        Combat.await_player_roll("player1", function(v)
            got = v
        end)

        assert.are.equal(1, #cloned, "Red's die was put back")
        assert.is_false(cloned[1].locked)
        assert.are.equal(5, cloned[1].pos.x)
        assert.is_truthy(said[1] and said[1]:find("Red's d20 was missing", 1, true))
        assert.is_nil(got, "nothing answered the roll")
        assert.is_function(Combat._roll_waiters.player1)
    end)

    it("the seat's die is on the table: nothing is cloned and nothing is said", function()
        world({ die("c3961f", RED, 145, true), die("red_tbl", RED, 5, false) })

        Combat.await_player_roll("player1", function() end)

        assert.are.equal(0, #cloned)
        assert.are.equal(0, #said)
    end)

    it("heals the seat that is asked, not the other one", function()
        world({ die("c3961f", RED, 145, true), die("ad829c", BLUE, -145, true) })

        Combat.await_player_roll("player2", function() end)

        assert.are.equal(1, #cloned)
        assert.are.equal(-5, cloned[1].pos.x, "Blue's spot")
    end)

    it("a forced test roll (Combat._die_override) touches no die", function()
        world({ die("c3961f", RED, 145, true) })
        Combat._die_override = 7
        local got = nil

        Combat.await_player_roll("player1", function(v)
            got = v
        end)

        assert.are.equal(7, got)
        assert.are.equal(0, #cloned)
    end)

    it("a die lookup that throws does not lose the roll", function()
        _G.getAllObjects = function()
            error("boom")
        end
        _G.getObjectFromGUID = function()
            return nil
        end

        assert.has_no.errors(function()
            Combat.await_player_roll("player1", function() end)
        end)
        assert.is_function(Combat._roll_waiters.player1)
    end)
end)
