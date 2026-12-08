-- S92 (Stage 3 M5, RP-10) FIX ROUND: one behavioural example per attention
-- site whose class or gate a wrong-value mutation could flip with the suite
-- still green, plus the review's new behaviour:
--
--  * the scan exclusions -- two same-name copies on one dock BOTH go (discard
--    and hand), two same-name hand discards in one tick hit two cards, and a
--    hand-discard retry never takes a copy drawn AFTER it began;
--  * a display claim counts only a REAL dock (a refill that stacked the card);
--  * the per-reason give-up text, "clobbered" kept off the HUD;
--  * the swap rollback telling "still on" from "on no unit";
--  * the UTF-8 safe character cut;
--  * State.init repainting a live hint away, and no hint without a UI.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
require("effects.necrophage")
require("terrain")
require("hud_compat")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local KNIGHT = "Knight of Astaris" -- a real unit row

---@return string[]
local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

---@param lines string[]
---@param needle string
---@return integer
local function count_lines(lines, needle)
    local n = 0
    for _, l in ipairs(lines) do
        if l:find(needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

---Every attention raised by `source`, in order.
---@param source string
---@return table[]
local function raised(source)
    local out = {}
    for _, a in ipairs(State._attention_log or {}) do
        if a.source == source then
            table.insert(out, a)
        end
    end
    return out
end

---A loose card whose position never changes (a smooth move does not move it
---in the frame it is issued); records where it was sent.
local function card(world, guid, name, x, z, opts)
    opts = opts or {}
    local o = { tag = "Card", sent = 0 }
    o.getPosition = function()
        return { x = x, y = 1, z = z }
    end
    o.getGUID = function()
        if opts.no_guid then
            error("dead wrapper")
        end
        return guid
    end
    o.getName = function()
        return name
    end
    o.getData = function()
        return {}
    end
    o.setLock = function() end
    o.setRotation = function() end
    o.setPosition = function() end
    o.setPositionSmooth = function(p)
        o.sent = o.sent + 1
        o.sent_to = p
    end
    world.objects[#world.objects + 1] = o
    world.by_guid[guid] = o
    return o
end

local function new_world()
    local world = { objects = {}, by_guid = {} }
    _G.getAllObjects = function()
        return world.objects
    end
    _G.getObjectFromGUID = function(g)
        return world.by_guid[g]
    end
    return world
end

describe("S92 fix round", function()
    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end
    end)

    -- =================================================================
    -- Classes and gates, one example each
    -- =================================================================
    describe("one example per attention site", function()
        it("Necrophage: a miss is retried, then raises retry_failed once with the by-hand line", function()
            local lines = capture_prints()
            State.players.player2.discard = { KNIGHT }
            local calls = 0
            Bridge.move_card_from_discard_to_banish = function()
                calls = calls + 1
                return false
            end
            assert.is_true(Necrophage._banish_from_discard("player2", KNIGHT))
            assert.are.equal(1 + #Bridge.RETRY_DELAYS, calls)
            local a = raised("Necrophage")
            assert.are.equal(1, #a)
            assert.are.equal("retry_failed", a[1].class)
            assert.are.equal(KNIGHT, a[1].card)
            assert.are.equal(1, count_lines(lines, "move it to the banish pile by hand"))
        end)

        it("Necrophage: a THROW is handled like Consume Carcass -- retried, the fault rides the line", function()
            local lines = capture_prints()
            State.players.player2.discard = { KNIGHT }
            local calls = 0
            Bridge.move_card_from_discard_to_banish = function()
                calls = calls + 1
                error("table card gone")
            end
            Necrophage._banish_from_discard("player2", KNIGHT)
            assert.are.equal(1 + #Bridge.RETRY_DELAYS, calls)
            local a = raised("Necrophage")
            assert.are.equal(1, #a)
            assert.are.equal("retry_failed", a[1].class)
            assert.are.equal(1, count_lines(lines, "failed: "))
            assert.are.equal(1, count_lines(lines, "table card gone"))
        end)

        it("Necrophage: a hit on the 2nd try raises nothing", function()
            State.players.player2.discard = { KNIGHT }
            local calls = 0
            Bridge.move_card_from_discard_to_banish = function()
                calls = calls + 1
                return calls >= 2
            end
            Necrophage._banish_from_discard("player2", KNIGHT)
            assert.are.equal(2, calls)
            assert.are.equal(0, #raised("Necrophage"))
        end)

        it("Consume Carcass: spent retries raise retry_failed naming the card and the pile owner", function()
            capture_prints()
            State.add_test_unit({ unit_id = "s92_ally", owner = "player1", health = 10, max_health = 20 })
            State.players.player2.discard = { KNIGHT }
            Bridge.move_card_from_discard_to_banish = function()
                return false
            end
            Spells._resolvers.consume_carcass(nil, { "player2", KNIGHT, "s92_ally" }, "player1")
            assert.are.same({ KNIGHT }, State.players.player2.banish, "PRECONDITION: the logical banish ran")
            local a = raised("Consume Carcass")
            assert.are.equal(1, #a)
            assert.are.equal("retry_failed", a[1].class)
            assert.are.equal("player2", a[1].seat)
        end)

        it("Salvage: `nil` (no pile, headless) is NOT retried and raises nothing", function()
            State.players.player1.discard = { "S92 Item" }
            local calls = 0
            PackSpellsB._move_discard_card_to_hand = function()
                calls = calls + 1
                return nil
            end
            assert.is_true(PackSpellsB._salvage_return("player1", "S92 Item"))
            assert.are.equal(1, calls)
            assert.are.equal(0, #raised("Salvage"))
        end)

        it("Salvage: `false` is retried and then raises retry_failed", function()
            capture_prints()
            State.players.player1.discard = { "S92 Item" }
            local calls = 0
            PackSpellsB._move_discard_card_to_hand = function()
                calls = calls + 1
                return false
            end
            PackSpellsB._salvage_return("player1", "S92 Item")
            assert.are.equal(1 + #Bridge.RETRY_DELAYS, calls)
            local a = raised("Salvage")
            assert.are.equal(1, #a)
            assert.are.equal("retry_failed", a[1].class)
        end)

        describe("the summon residue", function()
            local calls

            before_each(function()
                calls = 0
                Bridge.take_deck_card_to_hand = function(_pk, _name, cb)
                    cb(true)
                end
                Bridge.shuffle_deck = function() end
            end)

            it("a card still in the hand after the retries raises Summon retry_failed", function()
                local lines = capture_prints()
                Bridge.discard_hand_card_by_name = function()
                    calls = calls + 1
                    return false, "not_found"
                end
                Phases._mirror_deck_card_to_battlefield("player1", KNIGHT, function() end)
                assert.are.equal(1 + #Bridge.RETRY_DELAYS, calls)
                local a = raised("Summon")
                assert.are.equal(1, #a)
                assert.are.equal("retry_failed", a[1].class)
                assert.are.equal(1, count_lines(lines, "is still sitting in their hand zone"))
            end)

            it("headless (no readable hand zone) is SILENT: no Summon attention, one try", function()
                Bridge.discard_hand_card_by_name = function()
                    calls = calls + 1
                    return false, "no_table"
                end
                Phases._mirror_deck_card_to_battlefield("player1", KNIGHT, function() end)
                assert.are.equal(1, calls)
                assert.are.equal(0, #raised("Summon"))
            end)

            it("the retries are epoch-gated (Bridge.retry_physical)", function()
                _tts_mock.wait_time_defer(true)
                Bridge.discard_hand_card_by_name = function()
                    calls = calls + 1
                    return false, "not_found"
                end
                Phases._mirror_deck_card_to_battlefield("player1", KNIGHT, function() end)
                State._game_epoch = (State._game_epoch or 0) + 1
                _tts_mock.wait_time_step()
                _tts_mock.wait_time_step()
                assert.are.equal(1, calls)
                assert.are.equal(0, #raised("Summon"))
            end)
        end)

        it("Barter: a bearer that will not take its own item back raises desync naming it", function()
            local lines = capture_prints()
            _G.CARD_DB["S92 Old"] = { card_type = "attachment", name = "S92 Old", rank = "basic", echo_cost = 1 }
            _G.CARD_DB["S92 New"] = { card_type = "attachment", name = "S92 New", rank = "basic", echo_cost = 1 }
            EffectRegistry.attachment_implementation = function()
                return { dead = false }
            end
            Phases.shuffle_deck_if_synced = function() end
            Phases.mirror_deck_unequip = function()
                return false -- the returned item's card never left the dock
            end
            local uid = State.add_test_unit({ unit_id = "s92_bearer", owner = "player1", card_name = KNIGHT })
            assert.is_true(EffectRegistry.equip_attachment(uid, "S92 Old"), "PRECONDITION")
            local real_equip = EffectRegistry.equip_attachment
            EffectRegistry.equip_attachment = function(u, n, g, opts)
                if type(opts) == "table" and opts.reason == "rollback" then
                    return false, "spec: refused"
                end
                return real_equip(u, n, g, opts)
            end
            State.players.player1.deck = { "S92 New" }
            -- S130: the return is named by the caster (Barter card text "You may
            -- return an item you own in play"), at targets[2]; the ally third.
            Spells._resolvers.barter(nil, { "S92 New", uid .. "|S92 Old", uid }, "player1")
            EffectRegistry.equip_attachment = real_equip
            _G.CARD_DB["S92 Old"], _G.CARD_DB["S92 New"] = nil, nil

            assert.are.equal(
                1,
                count_lines(lines, "Move the card into the deck box by hand"),
                table.concat(lines, " | ")
            )
            local a = raised("Barter")
            assert.are.equal(1, #a)
            assert.are.equal("desync", a[1].class)
            assert.are.equal("S92 Old", a[1].card)
            assert.are.equal("player1", a[1].seat)
        end)

        it("Relic dock: a unit with no card to dock under raises desync and answers false", function()
            capture_prints()
            local world = new_world()
            card(world, "s92_relic", "S92 Relic", 0, 0)
            State.add_test_unit({ unit_id = "s92_u", owner = "player2" })
            assert.is_false(Bridge.attach_relic_to_unit("s92_relic", "s92_u"))
            local a = raised("Relic dock")
            assert.are.equal(1, #a)
            assert.are.equal("desync", a[1].class)
            assert.are.equal("player2", a[1].seat)
        end)

        it("attach_relic_to_unit answers true only for a real dock", function()
            local world = new_world()
            card(world, "s92_relic", "S92 Relic", 0, 0)
            card(world, "s92_ucard", KNIGHT, 5, -19.5)
            State.add_test_unit({ unit_id = "s92_u", owner = "player1" })
            State.units.s92_u.card_guid = "s92_ucard"
            assert.is_true(Bridge.attach_relic_to_unit("s92_relic", "s92_u"))
            assert.is_false(Bridge.attach_relic_to_unit("s92_dead", "s92_u"), "a dead (stacked) card is not docked")
            assert.is_false(Bridge.attach_relic_to_unit("s92_relic", "nobody"))
        end)

        it("guarded_bridge_call: a failed mirror WITH attention info raises desync; without, nothing", function()
            capture_prints()
            local ok = Legacies._guarded_bridge_call("[S92] mirror failed", function()
                error("stale")
            end, { source = "S92 Legacy", card = "C", seat = "player1" })
            assert.is_false(ok)
            local a = raised("S92 Legacy")
            assert.are.equal(1, #a)
            assert.are.equal("desync", a[1].class)
            Legacies._guarded_bridge_call("[S92] overlay", function()
                error("cosmetic")
            end)
            assert.are.equal(1, State._attention_count, "an overlay restore raises nothing")
            Legacies._guarded_bridge_call("[S92] ok", function() end, { source = "S92 Legacy" })
            assert.are.equal(1, State._attention_count, "a mirror that worked raises nothing")
        end)

        it("Deck reconcile: an extra physical copy after a take raises Deck desync", function()
            capture_prints()
            State.players.player1.deck = {}
            Bridge.shuffle_deck = function(pk)
                table.insert(State.players[pk].deck, KNIGHT) -- the physical box still held it
            end
            Phases.shuffle_deck_after_take("player1", KNIGHT, "[S92]")
            local a = raised("Deck")
            assert.are.equal(1, #a)
            assert.are.equal("desync", a[1].class)
            assert.are.equal(KNIGHT, a[1].card)
            assert.are.same({}, State.players.player1.deck, "the logical deck stays honest")
        end)

        it("Deck reconcile: no extra copy raises nothing", function()
            State.players.player1.deck = {}
            Bridge.shuffle_deck = function() end
            Phases.shuffle_deck_after_take("player1", KNIGHT, "[S92]")
            assert.are.equal(0, #raised("Deck"))
        end)

        describe("the defeat sweep", function()
            local saved_bridge

            before_each(function()
                saved_bridge = _G.Bridge
            end)

            after_each(function()
                _G.Bridge = saved_bridge
            end)

            local function dead_unit(atts)
                State.add_test_unit({
                    unit_id = "u1",
                    owner = "player1",
                    health = 0,
                    position = { 4, 1, 6 },
                    attachments = atts,
                })
            end

            it("a HEALTHY defeat (every card docked away) raises no Defeat attention", function()
                capture_prints()
                _G.Bridge = {
                    move_attachment_card_to_discard = function()
                        return true
                    end,
                }
                dead_unit({ "Great Shield", "Feral Gauntlets" })
                Combat.process_defeat("u1", "killer")
                assert.are.equal(0, #raised("Defeat"))
            end)

            it("a card not found raises Defeat desync, once per item", function()
                capture_prints()
                _G.Bridge = {
                    move_attachment_card_to_discard = function()
                        return false
                    end,
                }
                dead_unit({ "Great Shield" })
                Combat.process_defeat("u1", "killer")
                local a = raised("Defeat")
                assert.are.equal(1, #a)
                assert.are.equal("desync", a[1].class)
                assert.are.equal("Great Shield", a[1].card)
            end)

            it(
                "🔴 two UNBOUND same-name items on one dock: BOTH cards go (the sweep excludes what it moved)",
                function()
                    capture_prints()
                    local world = new_world()
                    local c1 = card(world, "s92_gs1", "Great Shield", 4, 8.5)
                    local c2 = card(world, "s92_gs2", "Great Shield", 4, 9.5)
                    dead_unit({ "Great Shield", "Great Shield" })
                    State.units.u1.skills = { { name = "Man-at-Arms", level = 1 } }
                    Combat.process_defeat("u1", "killer")
                    assert.are.equal(1, c1.sent, "the first copy went once")
                    assert.are.equal(1, c2.sent, "and the second copy went too -- not the first one twice")
                    assert.are.equal(0, #raised("Defeat"))
                end
            )
        end)

        it("_replacement_kit_guids excludes the replacement's relic card as well", function()
            State.add_test_unit({ unit_id = "s92_r", owner = "player1", attachments = { "A" } })
            State.units.s92_r.relic_card_guid = "r_relic"
            State.units.s92_r.attachment_guids = { "" }
            local set = Spells._replacement_kit_guids("s92_r", nil)
            assert.is_true(set.r_relic)
        end)

        it(
            "Everlasting Heart / Caldera's Fist helper: a miss is retried, a LATE hit runs on_late, a spent one raises",
            function()
                local lines = capture_prints()
                local calls, late = 0, 0
                Bridge.move_attachment_card_to_discard = function()
                    calls = calls + 1
                    return calls >= 2, "k" .. calls
                end
                local now = Legacies._discard_attachment_with_retry(
                    "player1",
                    "S92 Sword",
                    nil,
                    nil,
                    "Caldera's Fist",
                    nil,
                    function()
                        late = late + 1
                    end
                )
                assert.is_false(now, "the first try missed")
                assert.are.equal(2, calls)
                assert.are.equal(1, late, "the late success reflows")
                assert.are.equal(0, State._attention_count)

                Bridge.move_attachment_card_to_discard = function()
                    return false
                end
                Legacies._discard_attachment_with_retry("player1", "S92 Sword", nil, nil, "Everlasting Heart", {})
                local a = raised("Everlasting Heart")
                assert.are.equal(1, #a)
                assert.are.equal("retry_failed", a[1].class)
                assert.are.equal(1, count_lines(lines, "[Everlasting Heart] S92 Sword was destroyed"))
            end
        )

        it("the helper threads its moved set into the scan exclusion", function()
            local seen = {}
            Bridge.move_attachment_card_to_discard = function(_o, _n, _a, _g, exclude)
                local copy = {}
                for k, v in pairs(exclude or {}) do
                    copy[k] = v and true or nil
                end
                table.insert(seen, copy)
                return true, "k" .. #seen
            end
            local set = {}
            Legacies._discard_attachment_with_retry("player1", "X", nil, nil, "Everlasting Heart", set)
            Legacies._discard_attachment_with_retry("player1", "X", nil, nil, "Everlasting Heart", set)
            assert.are.same({}, seen[1])
            assert.are.same({ k1 = true }, seen[2])
        end)
    end)

    -- =================================================================
    -- The scan exclusions
    -- =================================================================
    describe("scan exclusions", function()
        local ANCHOR = { x = 5, y = 1, z = -19.5 }

        it("move_attachment_card_to_discard skips an excluded GUID and an excluded OBJECT", function()
            local world = new_world()
            local a = card(world, "a", "S92 Charm", 5, -17)
            local b = card(world, "b", "S92 Charm", 5, -16)
            assert.are.equal(0, b.sent, "PRECONDITION")
            local ok, key = Bridge.move_attachment_card_to_discard("player1", "S92 Charm", ANCHOR, nil, { a = true })
            assert.is_true(ok)
            assert.are.equal("b", key)
            assert.are.equal(0, a.sent)
            local ok2, key2 =
                Bridge.move_attachment_card_to_discard("player1", "S92 Charm", ANCHOR, nil, { [a] = true, b = true })
            assert.is_false(ok2)
            assert.is_nil(key2)
        end)

        it("a card whose GUID cannot be read is keyed by its OBJECT, so a second scan cannot retake it", function()
            local world = new_world()
            local a = card(world, "a", "S92 Charm", 5, -17, { no_guid = true })
            local b = card(world, "b", "S92 Charm", 5, -16)
            local _, k1 = Bridge.move_attachment_card_to_discard("player1", "S92 Charm", ANCHOR, nil, {})
            assert.are.equal(a, k1)
            local _, k2 = Bridge.move_attachment_card_to_discard("player1", "S92 Charm", ANCHOR, nil, { [k1] = true })
            assert.are.equal("b", k2)
            assert.are.equal(1, a.sent)
            assert.are.equal(1, b.sent)
        end)

        it("move_attachment_card_to_hand keys an unreadable-GUID card by its object too", function()
            local world = new_world()
            world.by_guid.hz1 = {
                getPosition = function()
                    return { x = 0, y = 1, z = -30 }
                end,
            }
            Bridge._hand_zone_guids = { player1 = "hz1" }
            local a = card(world, "a", "S92 Charm", 5, -17, { no_guid = true })
            local b = card(world, "b", "S92 Charm", 5, -16)
            local _, k1 = Bridge.move_attachment_card_to_hand("player1", "S92 Charm", ANCHOR, nil, {})
            assert.are.equal(a, k1)
            local _, k2 = Bridge.move_attachment_card_to_hand("player1", "S92 Charm", ANCHOR, nil, { [k1] = true })
            assert.are.equal("b", k2)
            assert.are.equal(1, b.sent)
        end)

        describe("the hand discard", function()
            local hand

            before_each(function()
                hand = {}
                _G.Player = setmetatable({}, {
                    __index = function()
                        return {
                            getHandObjects = function()
                                return hand
                            end,
                        }
                    end,
                })
                Bridge.move_card_to_discard = function() end
            end)

            it("🔴 two same-name discards in one tick hit TWO cards", function()
                _tts_mock.wait_time_defer(true) -- the hold must last past this tick
                local world = new_world()
                hand[1] = card(world, "h1", "Twin Flames", 0, -30)
                hand[2] = card(world, "h2", "Twin Flames", 1, -30)
                assert.is_true(Bridge.discard_hand_card_by_name("player1", "Twin Flames"))
                assert.is_true(Bridge.discard_hand_card_by_name("player1", "Twin Flames"))
                -- The hand zone still lists both (no physics tick yet).
                local moved, why = Bridge.discard_hand_card_by_name("player1", "Twin Flames")
                assert.is_false(moved, "both copies are already on their way")
                assert.are.equal("not_found", why)
                assert.is_true(Bridge._hand_discards_in_flight.h1)
                assert.is_true(Bridge._hand_discards_in_flight.h2)
                _tts_mock.wait_time_step()
                assert.is_nil(Bridge._hand_discards_in_flight.h1, "the hold expires")
            end)

            it("🔴 a retry never takes a same-name copy DRAWN after the discard began", function()
                _tts_mock.wait_time_defer(true)
                local world = new_world()
                world.by_guid.hz1 = {
                    getPosition = function()
                        return { x = 0, y = 1, z = -30 }
                    end,
                }
                Bridge._hand_zone_guids = { player1 = "hz1" }
                capture_prints()
                -- The discarded copy is not in the hand (a real desync).
                Bridge.discard_hand_card_with_retry("player1", "Twin Flames", "Chaotic Bargain")
                -- ... and the arm's draw lands a fresh copy in the hand.
                local drawn = card(world, "fresh", "Twin Flames", 0, -30)
                assert.is_true(Bridge._place_card_obj_in_hand("player1", drawn, "fresh"))
                hand[1] = drawn
                _tts_mock.wait_time_step()
                _tts_mock.wait_time_step()
                assert.is_nil(Bridge._hand_discards_in_flight.fresh, "the fresh draw was never lifted")
                local a = raised("Chaotic Bargain")
                assert.are.equal(1, #a, "the real desync is still reported")
                assert.are.equal("retry_failed", a[1].class)
            end)

            it("a copy already in flight to the hand BEFORE the discard began is still taken", function()
                _tts_mock.wait_time_defer(true)
                local world = new_world()
                world.by_guid.hz1 = {
                    getPosition = function()
                        return { x = 0, y = 1, z = -30 }
                    end,
                }
                Bridge._hand_zone_guids = { player1 = "hz1" }
                local landing = card(world, "landing", "Twin Flames", 0, -30)
                assert.is_true(Bridge._place_card_obj_in_hand("player1", landing, "landing"))
                Bridge.discard_hand_card_with_retry("player1", "Twin Flames", "Spelleater")
                hand[1] = landing -- the zone re-reads on its physics tick
                _tts_mock.wait_time_step()
                assert.is_true(Bridge._hand_discards_in_flight.landing)
                assert.are.equal(0, State._attention_count)
            end)

            -- S147 (driven live 2026-11-17, Chaotic Bargain with two copies): a
            -- bot's cast arms Bridge.capture_spell_drop while its card is still
            -- in the hand zone. The spell's own compelled discard of a second
            -- copy then matched the CAST card first, the cast's terminal moved
            -- that same card again, and the other copy stayed in the hand.
            it("🔴 a by-name discard skips the cast card armed by capture_spell_drop", function()
                _tts_mock.wait_time_defer(true)
                local world = new_world()
                hand[1] = card(world, "cast", "Chaotic Bargain", 0, -30)
                hand[2] = card(world, "other", "Chaotic Bargain", 1, -30)
                Bridge.capture_spell_drop("cast", "player1", "Chaotic Bargain")
                assert.is_true(Bridge.discard_hand_card_by_name("player1", "Chaotic Bargain"))
                assert.is_true(Bridge._hand_discards_in_flight.other, "the second copy is the one discarded")
                assert.is_nil(Bridge._hand_discards_in_flight.cast, "the cast card is left for its own terminal")
                Bridge._pending_spell_drop = nil
            end)

            it("with no other copy the armed card is still taken (a stale capture cannot block a discard)", function()
                _tts_mock.wait_time_defer(true)
                local world = new_world()
                hand[1] = card(world, "cast", "Chaotic Bargain", 0, -30)
                Bridge.capture_spell_drop("cast", "player1", "Chaotic Bargain")
                assert.is_true(Bridge.discard_hand_card_by_name("player1", "Chaotic Bargain"))
                assert.is_true(Bridge._hand_discards_in_flight.cast)
                Bridge._pending_spell_drop = nil
            end)

            it("a capture armed for the OTHER seat does not make this seat skip its card", function()
                _tts_mock.wait_time_defer(true)
                local world = new_world()
                hand[1] = card(world, "cast", "Chaotic Bargain", 0, -30)
                hand[2] = card(world, "other", "Chaotic Bargain", 1, -30)
                Bridge.capture_spell_drop("cast", "player2", "Chaotic Bargain")
                assert.is_true(Bridge.discard_hand_card_by_name("player1", "Chaotic Bargain"))
                assert.is_true(Bridge._hand_discards_in_flight.cast, "first match, as before")
                Bridge._pending_spell_drop = nil
            end)
        end)
    end)

    -- =================================================================
    -- The display claim reads only a REAL dock
    -- =================================================================
    describe("the display claim", function()
        before_each(function()
            State.add_test_unit({ unit_id = "s92_claimer", owner = "player1", position = { 0, 1, 0 } })
            State.relic_display = { "S92 Relic" }
            State.relic_display_guids = {}
            State.relic_deck = {}
            _G.CARD_DB["S92 Relic"] = { card_type = "relic", name = "S92 Relic", skills = {} }
            Endgame.can_claim_relic = function()
                return { valid = true }
            end
        end)

        after_each(function()
            _G.CARD_DB["S92 Relic"] = nil
        end)

        it("a GUID that appears for a card the refill STACKED (dead handle) is not a success", function()
            capture_prints()
            _tts_mock.wait_time_defer(true)
            Endgame.claim_relic("s92_claimer", "h1", { type = "display", relic_name = "S92 Relic" })
            State.relic_display_guids["S92 Relic"] = "s92_stacked" -- getObjectFromGUID -> nil
            _tts_mock.wait_time_step()
            _tts_mock.wait_time_step()
            local a = raised("Relic claim")
            assert.are.equal(1, #a, "the claim still says the card stayed in the display")
            assert.are.equal("retry_failed", a[1].class)
        end)
    end)

    -- =================================================================
    -- Texts
    -- =================================================================
    describe("texts", function()
        it("each give-up reason has its own sentence, without repeating the type", function()
            for _, reason in ipairs({ "auto_resolve_depth", "unrecognised_answer_streak", "callback_threw" }) do
                State.note_decision_gave_up("mulligan", reason)
                local a = State._attention_last
                assert.are.equal("mulligan", a.card)
                assert.is_nil(a.believed:find("mulligan", 1, true), a.believed)
                assert.is_truthy(a.believed:find("no prompt is up", 1, true), a.believed)
            end
        end)

        it("'clobbered' says a prompt IS up and stays OFF the HUD", function()
            local writes = 0
            _G.UI.setAttribute = function(id)
                if id == "engineHintText" then
                    writes = writes + 1
                end
            end
            State.note_decision_gave_up("mulligan", "clobbered")
            assert.are.equal("gave_up", State._attention_last.class)
            assert.is_nil(State._attention_last.believed:find("no prompt is up", 1, true))
            assert.are.equal(0, writes, "the live prompt's hint is not covered")
            assert.is_nil(State._attention_hint)
        end)

        it("the swap rollback tells 'still on' from 'on no unit', and `card` is a card name", function()
            capture_prints()
            _G.CARD_DB["S92Unit"] = { card_type = "unit", echo_cost = 1, rank = "basic", name = "S92Unit" }
            _G.CARD_DB["S92ItemA"] = { card_type = "attachment", echo_cost = 1, name = "S92ItemA" }
            _G.CARD_DB["S92ItemB"] = { card_type = "attachment", echo_cost = 1, name = "S92ItemB" }
            local saved_bridge = _G.Bridge
            _G.Bridge = setmetatable({
                get_base_radius = function()
                    return 0
                end,
                within_rim = function(x, y, r)
                    local ua, ub = State.units[x], State.units[y]
                    return Movement.to_inches(Movement.distance(ua.position, ub.position)) <= r + 0.001
                end,
            }, {
                __index = function()
                    return function() end
                end,
            })
            State.current_phase = "deploy"
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
                swapped = { player1 = {}, player2 = {} },
            }
            local a = State.add_test_unit({
                unit_id = "s92_a",
                owner = "player1",
                card_name = "S92Unit",
                position = { 0, 1, 0 },
                attachments = { "S92ItemA" },
            })
            local b = State.add_test_unit({
                unit_id = "s92_b",
                owner = "player1",
                card_name = "S92Unit",
                position = { 0.5, 1, 0 },
                attachments = { "S92ItemB" },
            })
            local real_equip, real_unequip, real_at =
                EffectRegistry.equip_attachment, EffectRegistry.unequip_attachment, EffectRegistry.unequip_attachment_at
            local calls = 0
            EffectRegistry.equip_attachment = function(uid, name, ...)
                calls = calls + 1
                if calls >= 2 then
                    return false, "slot full"
                end
                return real_equip(uid, name, ...)
            end
            local rolling_back = false
            EffectRegistry.unequip_attachment_at = function()
                rolling_back = true
                return false
            end
            EffectRegistry.unequip_attachment = function(uid, name, g, opts)
                if rolling_back and type(opts) == "table" and opts.reason == "rollback" then
                    return false
                end
                return real_unequip(uid, name, g, opts)
            end

            Phases._deploy_swap_execute("player1", a, b)
            EffectRegistry.equip_attachment = real_equip
            EffectRegistry.unequip_attachment = real_unequip
            EffectRegistry.unequip_attachment_at = real_at
            _G.Bridge = saved_bridge
            _G.CARD_DB["S92Unit"], _G.CARD_DB["S92ItemA"], _G.CARD_DB["S92ItemB"] = nil, nil, nil

            local hit = raised("Swap rollback")[1]
            assert.is_table(hit)
            assert.is_truthy(hit.card == "S92ItemA" or hit.card == "S92ItemB", tostring(hit.card))
            assert.is_nil(hit.card:find(";", 1, true))
            assert.is_truthy(hit.believed:find(" still on s92_", 1, true), hit.believed)
            assert.is_truthy(hit.believed:find(" on no unit (was s92_", 1, true), hit.believed)
        end)

        it("the character cut is UTF-8 safe: an em dash is never split", function()
            local s = "ab—cd"
            assert.are.same({ "a", "b", "—", "c", "d" }, UI_Engine._glyphs(s))
            assert.are.equal("ab—...", UI_Engine._fit("ab—cdefgh", 6))
            -- A lone Latin-1 code (MoonSharp's string.byte answers one char per
            -- index) is never merged with its neighbour.
            assert.are.same({ "\233", "x" }, UI_Engine._glyphs("\233x"))
        end)

        it("the card is trimmed first and `believed` is kept", function()
            local text = UI_Engine.attention_hint_text({
                card = string.rep("Long Card Name ", 5),
                believed = "in player1's discard pile",
            })
            assert.is_true(#UI_Engine._glyphs(text) <= UI_Engine.ATTENTION_HINT_MAX)
            assert.is_truthy(text:find(" — in player1's discard pile", 1, true), text)
        end)
    end)

    -- =================================================================
    -- HUD hygiene
    -- =================================================================
    describe("HUD hygiene", function()
        it("State.init repaints a live attention hint away", function()
            _tts_mock.wait_time_defer(true)
            local last = nil
            _G.UI.setAttribute = function(id, _attr, v)
                if id == "engineHintText" then
                    last = v
                end
            end
            State.note_attention({ source = "S", card = "C" })
            assert.is_truthy(last:find("Table check", 1, true))
            State.init()
            assert.is_nil(last:find("Table check", 1, true), "init repainted the phase hint: " .. tostring(last))
        end)

        it("no UI, or no Wait to clear it with -> no _attention_hint is left behind", function()
            local saved_ui = _G.UI
            _G.UI = nil
            State.note_attention({ source = "S" })
            _G.UI = saved_ui
            assert.is_nil(State._attention_hint)
            local saved_wait = _G.Wait
            _G.Wait = nil
            State.note_attention({ source = "S" })
            _G.Wait = saved_wait
            assert.is_nil(State._attention_hint)
            assert.are.equal(2, State._attention_count, "the signal itself still counts")
        end)
    end)
end)
