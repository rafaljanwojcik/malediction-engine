-- S193 stage S1D: the bridge's online helpers.
--
-- Online = State.hot_seat == false (Bridge.detect_hot_seat: a human seated at
-- BOTH player colours). Every helper here must leave hot seat, bot games and
-- nil-colour (scripted) calls exactly as they behave today, and must fall open
-- for an owner with no colour or an unseated colour (a bot or a disconnect).
--
--   Bridge.seat_ok            -- the one shared seat predicate
--   Bridge.tell               -- a private line to one seat online
--   Bridge.hide_card_from_opponent / Bridge.reveal_card -- online concealment
--   Bridge.label_standee      -- 6.4: the standee tooltip stops reading RSS_Model
--   Bridge.show/hide_husk_tray_cue -- 6.7: the husk tray is marked in the husk stage
--   Bridge.any_bot_seat       -- 6.9: the UI stage hides the bot toggle online

require("config")
require("cards")
require("state")
require("events")
require("bridge")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

---Install a Player table where exactly `seated` colours are occupied.
---@param seated string[]
local function seat(seated)
    local set = {}
    for _, c in ipairs(seated) do
        set[c] = true
    end
    local players = {}
    for _, c in ipairs({ "Red", "Blue", "White", "Green", "Grey" }) do
        players[c] = { color = c, seated = set[c] == true }
    end
    _G.Player = players
end

local function online()
    seat({ "Red", "Blue" })
    State.hot_seat = false
end

describe("S193 Bridge.seat_ok", function()
    before_each(function()
        State.init()
    end)

    it("is true for every colour in hot seat", function()
        seat({ "Red" })
        State.hot_seat = true
        assert.is_true(Bridge.seat_ok("Blue", "player1"))
        assert.is_true(Bridge.seat_ok("Red", "player2"))
        State.hot_seat = nil
        assert.is_true(Bridge.seat_ok("Blue", "player1"), "nil hot_seat reads as hot seat, like ~= false")
    end)

    it("online, is true only for the owner's seated colour", function()
        online()
        assert.is_true(Bridge.seat_ok("Red", "player1"))
        local ok, owner = Bridge.seat_ok("Blue", "player1")
        assert.is_false(ok)
        assert.are.equal("Red", owner, "the refusal names the seat owed the answer")
        assert.is_true(Bridge.seat_ok("Blue", "player2"))
        assert.is_false((Bridge.seat_ok("Red", "player2")))
        assert.is_false((Bridge.seat_ok("Grey", "player2")), "a spectator colour is not the owner")
    end)

    it("accepts the owner as a colour as well as a player_key", function()
        online()
        assert.is_true(Bridge.seat_ok("Blue", "Blue"))
        local ok, owner = Bridge.seat_ok("Red", "Blue")
        assert.is_false(ok)
        assert.are.equal("Blue", owner)
    end)

    it("is true for a nil colour (a scripted action), online too", function()
        online()
        assert.is_true(Bridge.seat_ok(nil, "player1"))
        assert.is_true(Bridge.seat_ok(nil, "Blue"))
    end)

    it("falls open for an owner with no colour", function()
        online()
        assert.is_true(Bridge.seat_ok("Blue", nil))
        State.players.player1.color = nil
        assert.is_true(Bridge.seat_ok("Blue", "player1"))
    end)

    it("falls open for an owner whose colour is unseated", function()
        online()
        seat({ "Red" }) -- Blue disconnected; hot_seat not yet recomputed
        assert.is_true(Bridge.seat_ok("Red", "player2"))
        assert.is_true(Bridge.seat_ok("Red", "Blue"))
    end)

    it("falls open when the seat map cannot be read", function()
        State.hot_seat = false
        _G.Player = setmetatable({}, {
            __index = function()
                error("Player read threw")
            end,
        })
        assert.is_true(Bridge.seat_ok("Red", "player2"))
    end)
end)

describe("S193 Bridge.tell", function()
    local to_color, to_all

    before_each(function()
        State.init()
        to_color, to_all = {}, {}
        _G.printToColor = function(msg, color, rgb)
            table.insert(to_color, { msg = msg, color = color, rgb = rgb })
        end
        _G.printToAll = function(msg, rgb)
            table.insert(to_all, { msg = msg, rgb = rgb })
        end
    end)

    it("is public in hot seat, whoever it is addressed to", function()
        seat({ "Red" })
        State.hot_seat = true
        local tint = { 1, 0.7, 0.3 }
        assert.is_true(Bridge.tell("Blue", "hello", tint))
        assert.is_true(Bridge.tell("player1", "again"))
        assert.are.equal(2, #to_all)
        assert.are.equal("hello", to_all[1].msg)
        assert.are.equal(tint, to_all[1].rgb)
        assert.are.equal(0, #to_color)
    end)

    it("online, is private to the seated colour", function()
        online()
        local tint = { r = 1, g = 0.7, b = 0.4 }
        assert.is_true(Bridge.tell("Blue", "only blue", tint))
        assert.are.equal(1, #to_color)
        assert.are.equal("Blue", to_color[1].color)
        assert.are.equal("only blue", to_color[1].msg)
        assert.are.equal(tint, to_color[1].rgb)
        assert.are.equal(0, #to_all)
    end)

    it("online, resolves a player_key to its colour", function()
        online()
        assert.is_true(Bridge.tell("player1", "only red"))
        assert.are.equal("Red", to_color[1].color)
        assert.are.equal(0, #to_all)
    end)

    it("online, drops a line for an unseated colour", function()
        seat({ "Red", "Blue" })
        State.hot_seat = false
        _G.Player.Blue.seated = false
        assert.is_false(Bridge.tell("player2", "nobody there"))
        assert.are.equal(0, #to_color)
        assert.are.equal(0, #to_all, "online, the opponent must never read it")
    end)

    it("a nil target is public in both modes, as the printToAll lines are today", function()
        online()
        assert.is_true(Bridge.tell(nil, "to the table"))
        State.hot_seat = true
        assert.is_true(Bridge.tell(nil, "to the table"))
        assert.are.equal(2, #to_all)
        assert.are.equal(0, #to_color)
    end)

    it("never throws: a printToColor that throws online reports false", function()
        online()
        _G.printToColor = function()
            error("Player Blue does not exist")
        end
        local ok, res = pcall(Bridge.tell, "Blue", "x")
        assert.is_true(ok)
        assert.is_false(res)
        assert.are.equal(0, #to_all)
    end)

    it("ignores a non-string message", function()
        online()
        assert.is_false(Bridge.tell("Blue", nil))
        assert.are.equal(0, #to_color)
    end)
end)

describe("S193 card concealment online", function()
    local calls, card

    before_each(function()
        State.init()
        Bridge._hidden_card_guids = {}
        calls = {}
        card = _tts_mock.make_object({
            guid = "card01",
            setHiddenFrom = function(list)
                table.insert(calls, list)
            end,
        })
        _G.getObjectFromGUID = function(g)
            if g == "card01" then
                return card
            end
            return nil
        end
    end)

    it("is a no-op in hot seat", function()
        seat({ "Red" })
        State.hot_seat = true
        assert.is_false(Bridge.hide_card_from_opponent(card, "player1"))
        assert.is_false(Bridge.reveal_card(card))
        assert.are.equal(0, #calls)
    end)

    -- S193 review R-H4: from every colour but the owner's (spectators too), not just the opponent's.
    it("online, hides the card from every colour but its owner's", function()
        online()
        assert.is_true(Bridge.hide_card_from_opponent(card, "player1"))
        assert.are.same({ Bridge._colours_except("Red") }, calls)
        calls = {}
        assert.is_true(Bridge.hide_card_from_opponent(card, "player2"))
        assert.are.same({ Bridge._colours_except("Blue") }, calls)
    end)

    it("accepts the owner as a colour", function()
        online()
        assert.is_true(Bridge.hide_card_from_opponent(card, "Blue"))
        assert.are.same({ Bridge._colours_except("Blue") }, calls)
    end)

    it("refuses a nil card or an unknown owner", function()
        online()
        assert.is_false(Bridge.hide_card_from_opponent(nil, "player1"))
        assert.is_false(Bridge.hide_card_from_opponent(card, nil))
        assert.is_false(Bridge.hide_card_from_opponent(card, "Green"))
        assert.are.equal(0, #calls)
    end)

    it("online, reveal clears the hidden list", function()
        online()
        Bridge.hide_card_from_opponent(card, "player1")
        calls = {}
        assert.is_true(Bridge.reveal_card(card))
        assert.are.same({ {} }, calls)
        assert.is_nil(Bridge._hidden_card_guids.card01)
    end)

    it("reveal still clears a card it hid before the table fell back to hot seat", function()
        online()
        Bridge.hide_card_from_opponent(card, "player1")
        State.hot_seat = true
        calls = {}
        assert.is_true(Bridge.reveal_card(card))
        assert.are.same({ {} }, calls)
    end)

    -- S193 review R-H4: an UNLOCKED fall back to hot seat lifts the hides but keeps
    -- tracking them (going online re-hides); a locked table never falls back
    -- (spec/s193_sticky_online_spec.lua).
    it("refresh_hot_seat lifts every hidden card when an unlocked table falls back to hot seat", function()
        online()
        Bridge.hide_card_from_opponent(card, "player1")
        calls = {}
        seat({ "Red" }) -- Blue left
        Bridge.refresh_hot_seat()
        assert.is_true(State.hot_seat)
        assert.are.same({ {} }, calls)
        assert.is_not_nil(Bridge._hidden_card_guids.card01, "still tracked, for the re-hide")
    end)

    it("never throws when setHiddenFrom throws", function()
        online()
        card.setHiddenFrom = function()
            error("stale handle")
        end
        local ok, res = pcall(Bridge.hide_card_from_opponent, card, "player1")
        assert.is_true(ok)
        assert.is_false(res)
    end)
end)

describe("S193 6.4 standee tooltip", function()
    local name, desc, set_names

    local function standee(initial_name)
        name, desc, set_names = initial_name, "RSS_Model", {}
        return _tts_mock.make_object({
            guid = "std01",
            getName = function()
                return name
            end,
            setName = function(n)
                name = n
                table.insert(set_names, n)
            end,
            getDescription = function()
                return desc
            end,
            setDescription = function(d)
                desc = d
            end,
        })
    end

    before_each(function()
        State.init()
    end)

    it("writes a stat line over RSS_Model and keeps the standee's own name", function()
        local obj = standee("Citadel Crossbowman 1")
        assert.is_true(Bridge.label_standee(obj, "Citadel Crossbowman", "player1"))
        assert.are.equal(0, #set_names, "the name is what the deploy matchers read; it must not change")
        assert.are_not.equal("RSS_Model", desc)
        assert.truthy(desc:find("HP", 1, true))
        assert.truthy(desc:find("Red", 1, true))
    end)

    it("names an unnamed standee after its card", function()
        local obj = standee("")
        Bridge.label_standee(obj, "Citadel Crossbowman", "player2")
        assert.are.same({ "Citadel Crossbowman" }, set_names)
        assert.truthy(desc:find("Blue", 1, true))
    end)

    it("place_unit labels the bound standee", function()
        local obj = standee("Citadel Crossbowman 1")
        State.deploy_state = { staged = { player1 = { { card_name = "Citadel Crossbowman" } }, player2 = {} } }
        local orig = Bridge.validate_placement
        Bridge.validate_placement = function()
            return true
        end
        local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, obj)
        Bridge.validate_placement = orig
        assert.is_true(r.valid)
        assert.are.equal("std01", State.units[r.unit_id].guid)
        assert.are_not.equal("RSS_Model", desc)
    end)

    it("unlabel_standee restores RSS_Model for the author's scripts", function()
        local obj = standee("Citadel Crossbowman 1")
        Bridge.label_standee(obj, "Citadel Crossbowman", "player1")
        Bridge.unlabel_standee(obj)
        assert.are.equal("RSS_Model", desc)
    end)

    it("label_all_standees re-labels every live unit's standee (after a reload)", function()
        local obj = standee("Citadel Crossbowman 1")
        _G.getObjectFromGUID = function(g)
            return g == "std01" and obj or nil
        end
        State.units = {
            u1 = { guid = "std01", card_name = "Citadel Crossbowman", owner = "player1" },
            u2 = { guid = "gone", card_name = "Citadel Crossbowman", owner = "player2" },
        }
        assert.are.equal(1, Bridge.label_all_standees())
        assert.are_not.equal("RSS_Model", desc)
        assert.are.equal(1, Bridge.unlabel_all_standees())
        assert.are.equal("RSS_Model", desc)
    end)

    it("never throws on a nil or broken object", function()
        assert.is_false(Bridge.label_standee(nil, "Citadel Crossbowman", "player1"))
        local bad = _tts_mock.make_object({
            setDescription = function()
                error("stale")
            end,
        })
        local ok, res = pcall(Bridge.label_standee, bad, "Citadel Crossbowman", "player1")
        assert.is_true(ok)
        assert.is_false(res)
    end)
end)

describe("S193 6.7 husk tray cue", function()
    local spawned, destroyed

    before_each(function()
        State.init()
        Bridge._husk_cue_guid = nil
        spawned, destroyed = {}, {}
        _G.spawnObject = function(params)
            local guid = "cue" .. tostring(#spawned + 1)
            local obj = _tts_mock.make_object({
                guid = guid,
                destruct = function()
                    destroyed[guid] = true
                end,
            })
            local rec = { params = params, obj = obj }
            obj.createButton = function(b)
                rec.button = b
            end
            table.insert(spawned, rec)
            if params.callback_function then
                params.callback_function(obj)
            end
            return obj
        end
        _G.getObjectFromGUID = function(g)
            for _, s in ipairs(spawned) do
                if s.obj.getGUID() == g and not destroyed[g] then
                    return s.obj
                end
            end
            return nil
        end
        State.husk_tray = {
            h1 = { position = { x = -20, y = 1, z = -3 } },
            h2 = { position = { x = -20, y = 1, z = 3 } },
        }
    end)

    it("spawns one label beside the tray, idempotently", function()
        assert.is_true(Bridge.show_husk_tray_cue())
        assert.are.equal(1, #spawned)
        local p = spawned[1].params.position
        local px = p.x or p[1]
        local pz = p.z or p[3]
        assert.is_true(math.abs(px - -20) < 6, "the label sits by the tray")
        assert.is_true(math.abs(pz) < 6)
        Bridge.show_husk_tray_cue()
        assert.are.equal(1, #spawned, "a second call reuses the live label")
    end)

    it("the text is clear of the block and keeps its shape (the thin yellow line of 2026-12-16)", function()
        Bridge.show_husk_tray_cue()
        local sc = spawned[1].params.scale
        local b = spawned[1].button
        assert.is_table(b, "the label has its text")
        -- Above the block's top face: a button inside the block is hidden by it.
        assert.is_true((b.position.y or b.position[2]) > 0.5)
        -- The block's stretch is undone: the same world size along and across.
        local wx = (sc.x or sc[1]) * (b.scale.x or b.scale[1])
        local wz = (sc.z or sc[3]) * (b.scale.z or b.scale[3])
        assert.is_true(math.abs(wx - wz) < 1e-6, "letters not stretched")
        assert.is_true(math.abs(wx - Bridge.HUSK_CUE_TEXT) < 1e-6)
    end)

    it("lies past the tray's last husk on Red's side, turned to read from there", function()
        Bridge.show_husk_tray_cue()
        local p = spawned[1].params.position
        assert.is_true((p.z or p[3]) < -3, "below the last husk (z -3)")
        assert.are.equal(180, spawned[1].params.rotation[2])
    end)

    it("spawns nothing without a captured tray", function()
        State.husk_tray = {}
        assert.is_false(Bridge.show_husk_tray_cue())
        assert.are.equal(0, #spawned)
    end)

    it("hide destroys the label", function()
        Bridge.show_husk_tray_cue()
        Bridge.hide_husk_tray_cue()
        assert.is_true(destroyed.cue1)
        assert.is_nil(Bridge._husk_cue_guid)
    end)

    it("follows the placement stage: on in the husk stage, off after it", function()
        Bridge.register_event_handlers()
        Events.fire("on_placement_stage_change", { stage = "terrain_2" })
        assert.are.equal(0, #spawned)
        Events.fire("on_placement_stage_change", { stage = "husks" })
        assert.are.equal(1, #spawned)
        Events.fire("on_placement_stage_change", { stage = "done" })
        assert.is_true(destroyed.cue1)
    end)

    it("goes when placement completes", function()
        Bridge.register_event_handlers()
        Events.fire("on_placement_stage_change", { stage = "husks" })
        Events.fire("on_placement_complete", {})
        assert.is_true(destroyed.cue1)
    end)
end)

describe("S193 6.9 Bridge.any_bot_seat", function()
    before_each(function()
        State.init()
    end)

    it("is false with no bot seat", function()
        assert.is_false(Bridge.any_bot_seat())
    end)

    it("names the bot seat when there is one", function()
        State.bot_players.player2 = true
        local yes, pk = Bridge.any_bot_seat()
        assert.is_true(yes)
        assert.are.equal("player2", pk)
    end)
end)
