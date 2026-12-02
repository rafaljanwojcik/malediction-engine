-- S96: a seat whose table d20 is gone gets a fresh, unlocked clone of the
-- storage source at its spot, instead of the locked source (live S95: both
-- bots rolled the locked sources, read 20 forever, and a tied roll looped).
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.bridge")

describe("S96 Bridge.get_player_die heals a missing table die", function()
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
    end)

    after_each(function()
        for k, v in pairs(saved) do
            _G[k] = v
        end
        Bridge.reset_die_cache()
        Bridge._healed_dice = {}
    end)

    local function world(objs)
        _G.getAllObjects = function()
            return objs
        end
        _G.getObjectFromGUID = function(g)
            for _, o in ipairs(objs) do
                if o.getGUID() == g then
                    return o
                end
            end
            for _, o in ipairs(cloned) do
                if o.getGUID() == g then
                    return o
                end
            end
            return nil
        end
    end

    it("only the locked storage source left: clones it to the seat's spot, unlocked, and says so", function()
        local src = die("c3961f", RED, 145, true)
        world({ src })
        local got = Bridge.get_player_die("player1")
        assert.are.equal(1, #cloned)
        assert.are.equal(cloned[1], got)
        assert.is_false(got.locked)
        assert.are.equal(5, got.pos.x)
        assert.are.equal(-16.5, got.pos.z)
        assert.is_true(src.locked, "the source stays put and locked")
        assert.are.equal(145, src.pos.x)
        assert.are.equal(1, #said)
        assert.is_truthy(said[1]:find("d20", 1, true))
    end)

    it("Blue's spot is Blue's", function()
        world({ die("ad829c", BLUE, 145, true) })
        local got = Bridge.get_player_die("player2")
        assert.are.equal(-5, got.pos.x)
        assert.are.equal(16.5, got.pos.z)
    end)

    it("a table die present: no clone, the table die", function()
        local t = die("tbl", RED, 5, false)
        world({ die("c3961f", RED, 145, true), t })
        assert.are.equal(t, Bridge.get_player_die("player1"))
        assert.are.equal(0, #cloned)
    end)

    it("the healed clone is cached: a second call does not clone again", function()
        world({ die("c3961f", RED, 145, true) })
        local a = Bridge.get_player_die("player1")
        local b = Bridge.get_player_die("player1")
        assert.are.equal(a, b)
        assert.are.equal(1, #cloned)
    end)

    -- S96 F3: a failed clone never hands back (or caches) the locked source.
    it("the clone fails: nil, not the locked source, and nothing cached -- the next call heals", function()
        local src = die("c3961f", RED, 145, true)
        local real_clone = src.clone
        src.clone = function()
            error("clone refused")
        end
        world({ src })
        assert.is_nil(Bridge.get_player_die("player1"), "never the locked source")
        src.clone = real_clone
        local got = Bridge.get_player_die("player1")
        assert.are.equal(1, #cloned, "the heal was retried")
        assert.are.equal(cloned[1], got)
        assert.is_false(got.locked)
    end)

    -- S96 F2: PLAY AGAIN. Setup's teardown destroys its own dice clones but
    -- knows nothing of a heal, and start_standard clones a fresh die onto the
    -- same spot. The next game's first scan destroys the stale stand-in.
    describe("a healed die across a new game", function()
        local destroyed, saved_destroy
        before_each(function()
            saved_destroy = _G.destroyObject
            destroyed = {}
            _G.destroyObject = function(o)
                table.insert(destroyed, o)
            end
        end)
        after_each(function()
            _G.destroyObject = saved_destroy
        end)

        local function heal_then_new_game(with_fresh)
            local src = die("c3961f", RED, 145, true)
            world({ src })
            local healed = Bridge.get_player_die("player1")
            assert.are.equal(cloned[1], healed)
            -- The new game: the session caches go (the die cache with them) and,
            -- unless `with_fresh` is false, the start chain's clone is on the spot.
            Bridge.reset_session_caches()
            local fresh = die("fresh", RED, 5, false)
            world(with_fresh and { src, healed, fresh } or { src, healed })
            return healed, fresh
        end

        it("the start chain's die is on the spot: the stand-in is destroyed, the fresh die used", function()
            local healed, fresh = heal_then_new_game(true)
            assert.are.equal(fresh, Bridge.get_player_die("player1"))
            assert.are.same({ healed }, destroyed)
            assert.are.equal(1, #cloned, "no second heal")
        end)

        it("the healed die is the only one on the table: reused, not destroyed, no new clone", function()
            local healed = heal_then_new_game(false)
            assert.are.equal(healed, Bridge.get_player_die("player1"))
            assert.are.equal(0, #destroyed)
            assert.are.equal(1, #cloned)
        end)

        it("an ordinary second table die is never destroyed (only a healed one is)", function()
            local a, b = die("tblA", RED, 5, false), die("tblB", RED, 5.5, false)
            world({ a, b })
            assert.are.equal(a, Bridge.get_player_die("player1"))
            assert.are.equal(0, #destroyed)
        end)
    end)
end)
