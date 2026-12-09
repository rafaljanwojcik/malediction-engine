-- S87 (Stage 3 milestone 4, stage 1b): the headless bot-vs-bot match harness.
--
-- scripts/bot_match.py measures win rates by playing whole games through
-- scripts/bot_match/game.lua under this mock. This file is its smoke test:
-- one real game (with the live-captured terrain) reaches an end; every give-up
-- rule ends a game instead of hanging it; seats are seeded the way the deck
-- box unpack leaves them; the level contract and the level-effect canary are
-- honoured; units read their box standee's base size; and the generated deck
-- and terrain fixtures are whole.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local function has_line(lines, needle)
    for _, s in ipairs(lines or {}) do
        if tostring(s):find(needle, 1, true) then
            return true
        end
    end
    return false
end

local function quick(extra)
    local o = { seed = 3, p1 = { seeker = "sigrith" }, p2 = { seeker = "auric" } }
    for k, v in pairs(extra or {}) do
        o[k] = v
    end
    return Game.play_one(o)
end

describe("S87 bot match harness", function()
    before_each(function()
        _tts_mock.snapshot()
    end)

    after_each(function()
        if State then
            State.bot_players = {}
            State.pending_decision = nil
        end
        _tts_mock.restore()
    end)

    describe("the fixtures", function()
        it("every SEEKER_LIST seeker has 30 cards + its Seeker + its Legacy, all mapped", function()
            local n = 0
            for key, box in pairs(Game.DECKS) do
                n = n + 1
                assert.are.equal(32, #box.card_ids, key)
                local d = Game.resolve_deck(key)
                assert.are.same({}, d.unmapped, key .. " has unmapped CardIDs")
                assert.are.equal(30, #d.deck, key)
                assert.are.equal("seeker", CARD_DB[d.seeker].card_type)
                assert.are.equal("legacy", CARD_DB[d.legacy].card_type)
                -- Every unit in the deck, and the seeker, has a standee base size.
                assert.is_truthy(Game.base_radius_of(d.seeker), key .. " seeker base")
                for _, name in ipairs(d.deck) do
                    if CARD_DB[name].card_type == "unit" then
                        assert.is_truthy(Game.base_radius_of(name), name .. " base")
                    end
                end
            end
            -- Nar'Tak stage 15 (2026-12-08): the eleventh deck, nartak; Mad Jonru stage 13 (2026-12-09): the twelfth
            assert.are.equal(12, n)
        end)

        it("every seeker has its five live-captured terrain pieces, each resolving CARD_DB", function()
            for key in pairs(Game.DECKS) do
                local list = Game.terrain_of(key)
                assert.is_table(list, key)
                assert.are.equal(5, #list, key)
                for i, rec in ipairs(list) do
                    assert.are.equal("terrain_" .. i, rec.key)
                    assert.is_true(#rec.polygons > 0, key .. " " .. rec.key)
                    local cn = Placement.NICKNAME_ALIASES[rec.name] or rec.name
                    assert.are.equal("terrain", CARD_DB[cn].card_type, cn)
                end
            end
        end)

        it("only jonru borrows terrain today (Vorendal's); every other deck has its own live capture", function()
            -- Nar'Tak stage 15 fix round: nartak was captured live (2026-12-08); its stand-in row is gone.
            -- Mad Jonru stage 13 (2026-12-09): jonru borrows Vorendal's five Deathshroud Mire pieces (the same tokens
            -- in the mod) until its live capture; then remove the row and this exception.
            assert.are.same({ jonru = "vorendal" }, Game.TERRAIN_STAND_INS)
            for key in pairs(Game.DECKS) do
                if key == "jonru" then
                    assert.is_nil(Game.TERRAIN[key])
                    assert.are.equal(Game.TERRAIN.vorendal, Game.terrain_of(key))
                else
                    assert.is_table(Game.TERRAIN[key], key .. " has no live capture")
                    assert.are.equal(Game.TERRAIN[key], Game.terrain_of(key))
                end
            end
            assert.is_nil(Game.terrain_of("no_such_seeker"))
        end)

        it("a stand-in is used only for a seeker the capture lacks; a live capture wins over a stand-in", function()
            local saved_terrain, saved_ins = Game.TERRAIN, Game.TERRAIN_STAND_INS
            local live, borrowed = { "live" }, { "borrowed" }
            Game.TERRAIN = { captured = live, lender = borrowed }
            Game.TERRAIN_STAND_INS = { captured = "lender", uncaptured = "lender", orphan = "nobody" }
            local got = {
                captured = Game.terrain_of("captured"),
                uncaptured = Game.terrain_of("uncaptured"),
                orphan = Game.terrain_of("orphan"),
                lender = Game.terrain_of("lender"),
            }
            Game.TERRAIN, Game.TERRAIN_STAND_INS = saved_terrain, saved_ins
            assert.are.equal(live, got.captured)
            assert.are.equal(borrowed, got.uncaptured)
            assert.is_nil(got.orphan)
            assert.are.equal(borrowed, got.lender)
        end)
    end)

    describe("a real game", function()
        it("a fixed-seed Normal-vs-Normal game with terrain ends with no driver error", function()
            local r = Game.play_one({
                seed = 7,
                p1 = { seeker = "vorendal", level = "normal" },
                p2 = { seeker = "thundersteps", level = "normal" },
                max_rounds = 3,
            })
            assert.is_true(
                r.outcome == "win" or r.outcome == "capped",
                tostring(r.outcome) .. " " .. tostring(r.reason)
            )
            assert.is_true(r.ticks > 50, "the bots actually played")
            assert.is_true(r.relics > 0, "the relic deck was seeded")
            assert.are.same({ player1 = 5, player2 = 5 }, r.tray_pieces)
            assert.is_true(r.terrain.placed >= 6, "the bots placed their terrain: " .. tostring(r.terrain.placed))
            assert.is_true(r.terrain.with_regions >= 1, "placed pieces carry CARD_DB regions")
            assert.is_true(r.counters.los_calls > 0, "LoS ran against the terrain")
            assert.is_true(r.counters.base_real > 0 and r.counters.base_fallback == 0, "real base sizes")
            assert.are.equal(0, r.tick_errors)
            -- S92 (RP-10): the attention count is in the row.
            assert.is_number(r.attention)
            assert.is_table(r.attention_log)
            assert.is_false(has_line(r.red_lines, "[Bot] stuck"))
            assert.are.equal(0, r.wait_after_drain)
        end)

        it("--no-terrain plays on an open board", function()
            local r = quick({ terrain = false, max_ticks = 40 })
            assert.is_false(r.terrain_on)
            assert.are.equal(0, r.terrain.placed)
            assert.are.same({ player1 = 0, player2 = 0 }, r.tray_pieces)
        end)
    end)

    describe("the world", function()
        it("a fixture piece's probe is its captured polygons at its current pose", function()
            quick({ max_ticks = 0 })
            local entry = State.terrain_trays.player1.terrain_1
            local obj = getObjectFromGUID(entry.guid)
            obj.setPosition({ 3, 1, 4 })
            obj.setRotation({ 0, 90, 0 })
            local fp = Geometry.probe_footprint(entry.guid, { resolution = 0.25 })
            local rec = Game.TERRAIN.sigrith[1]
            local v = rec.polygons[1][1]
            -- TTS yaw +90: (dx, dz) -> (dz, -dx). The capture pose was yaw
            -- 359.985 (recorded as probe_rotation_y), so the re-pose turns by
            -- 90.015 deg: ~0.001" off a pure quarter turn.
            assert.is_near(3 + v[2], fp.polygons[1][1][1], 0.01)
            assert.is_near(4 - v[1], fp.polygons[1][1][2], 0.01)
            assert.is_near(90, fp.rotation_y, 1e-9)
            assert.are.same({ 3, 4 }, fp.origin)
        end)

        it("a deployed unit reads its box standee's base radius, not the 0.75 fallback", function()
            quick({ max_ticks = 0 })
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                card_name = "Armored Revenant",
                position = { 0, 1, 0 },
                stats = { hp = 10 },
                health = 10,
                max_health = 10,
            })
            Bridge._base_radius_cache = {}
            assert.is_near(1.8 * Game.BASE_PER_SCALE, Bridge.get_base_radius("guid_u1"), 1e-6)
        end)
    end)

    describe("seat seeding", function()
        it("each seat gets its 30-card deck, Seeker, Legacy (registered) and the Legacy's echo", function()
            quick({ max_ticks = 0 })
            for pk, key in pairs({ player1 = "sigrith", player2 = "auric" }) do
                local d = Game.resolve_deck(key)
                local p = State.players[pk]
                assert.are.equal(d.seeker, p.seeker_card)
                assert.are.equal(d.legacy, p.legacy_card)
                assert.is_true(EffectRegistry._legacy_registered[pk .. ":" .. d.legacy] == true, pk)
                assert.are.equal(CARD_DB[d.legacy].echo_cost, p.echo)
                assert.is_true(#p.deck + #(p.hand or {}) == 30, pk)
            end
        end)
    end)

    describe("give-up rules end a game instead of hanging it", function()
        it("a frozen bot (it answers nothing) reports stuck within a few ticks", function()
            local r = quick({
                freeze = function(tick)
                    return tick > 20
                end,
            })
            assert.are.equal("stuck", r.outcome)
            assert.is_truthy(r.reason:find("idle", 1, true), r.reason)
            assert.is_true(r.ticks <= 20 + Game.DEFAULTS.idle_ticks, tostring(r.ticks))
            assert.is_table(r.stuck_info)
            assert.is_truthy(r.stuck_info.phase)
        end)

        it("three consecutive 'stuck' words end it as stuck", function()
            Bot.tick = function()
                return "stuck"
            end
            local r = quick({})
            assert.are.equal("stuck", r.outcome)
            assert.are.equal(Game.DEFAULTS.stuck_ticks, r.ticks)
        end)

        it("a tick that ends the game is booked a win, not stuck", function()
            -- The third "stuck" would book the game stuck; that same tick
            -- ended it, so it is a win.
            local n = 0
            Bot.tick = function()
                n = n + 1
                if n == Game.DEFAULTS.stuck_ticks then
                    State.game_result = { winner = "player2", reason = "mastery" }
                end
                return "stuck"
            end
            local r = quick({})
            assert.are.equal("win", r.outcome)
            assert.are.equal("player2", r.winner)
        end)

        it("a bot that waits forever without acting ends it as stuck", function()
            Bot.tick = function()
                return "waiting"
            end
            local r = quick({})
            assert.are.equal("stuck", r.outcome)
            assert.are.equal(Game.DEFAULTS.no_act_ticks, r.ticks)
        end)

        it("repeated tick errors end it as error", function()
            Bot.tick = function()
                error("boom")
            end
            local r = quick({})
            assert.are.equal("error", r.outcome)
            assert.are.equal(Game.DEFAULTS.max_errors, r.ticks)
            assert.is_truthy(has_line(r.red_lines, "boom"))
        end)

        it("a fault in the loop body (a freeze hook) never escapes play_one", function()
            local r = quick({
                freeze = function()
                    error("hook fault")
                end,
            })
            assert.are.equal("error", r.outcome)
            assert.is_truthy(has_line(r.red_lines, "hook fault"))
        end)

        it("a runaway tick is cut off by the CPU deadline, and a prior hook is put back", function()
            local mine = function() end
            debug.sethook(mine, "", 1000000)
            Bot.tick = function()
                local x = 0
                while true do
                    x = x + 1
                end
            end
            local r = quick({ deadline_s = 0.2 })
            local h = debug.gethook()
            debug.sethook()
            assert.are.equal("timeout", r.outcome)
            assert.are.equal(mine, h)
        end)

        it("a Wait the game left parked is drained, so it can never fire into the next game", function()
            Bot.tick = function()
                Wait.condition(function() end, function()
                    return false
                end)
                return "acted"
            end
            local r = quick({ max_ticks = 3 })
            assert.are.equal(3, r.wait_leftover)
            assert.are.equal(0, r.wait_after_drain)
            assert.are.equal(0, _tts_mock.wait_pending())
        end)

        it("the tick cap ends it as capped", function()
            local r = quick({ max_ticks = 5 })
            assert.are.equal("capped", r.outcome)
            assert.are.equal(5, r.ticks)
        end)
    end)

    describe("levels", function()
        it("sets each seat's level with the real API before Bot.start, and it holds to the end", function()
            local at_start = nil
            local start = Bot.start
            Bot.start = function()
                at_start = { player1 = Bot.level("player1"), player2 = Bot.level("player2") }
                return start()
            end
            local r = quick({
                p1 = { seeker = "sigrith", level = "hard" },
                p2 = { seeker = "auric", level = "easy" },
                max_ticks = 30,
            })
            assert.are.same({ player1 = "hard", player2 = "easy" }, at_start)
            assert.is_true(r.levels_applied)
            assert.are.same({ player1 = "hard", player2 = "easy" }, r.levels_end)
        end)

        it("a level that does not survive to game end is not applied", function()
            local tick = Bot.tick
            Bot.tick = function()
                Bot.set_level("player1", "normal")
                return tick()
            end
            local r = quick({ p1 = { seeker = "sigrith", level = "hard" }, max_ticks = 5 })
            assert.is_false(r.levels_applied)
        end)

        it("records levels_applied = false when Bot.set_level is absent", function()
            Bot.set_level = nil
            Bot.level = nil
            local r = quick({ max_ticks = 3 })
            assert.is_false(r.levels_applied)
        end)

        it("reports the level canary per seat, cleared at game start", function()
            Bot._level_hits = { player1 = { stale = 99 } }
            local tick = Bot.tick
            Bot.tick = function()
                local h = Bot._level_hits
                if Bot.level("player2") ~= "normal" then
                    h.player2 = h.player2 or {}
                    h.player2.spell_pick = (h.player2.spell_pick or 0) + 1
                end
                return tick()
            end
            local r = quick({ p2 = { seeker = "auric", level = "hard" }, max_ticks = 4 })
            assert.is_true(r.level_canary)
            assert.is_nil(r.level_hits.player1, "the stale bump was cleared")
            assert.are.equal(4, r.level_hits.player2.total)
            assert.are.equal(4, r.level_hits.player2.tags.spell_pick)
        end)

        it("no canary table means level_canary = false", function()
            Bot._level_hits = nil
            local r = quick({ max_ticks = 2 })
            assert.is_false(r.level_canary)
        end)
    end)

    describe("the JSON encoder", function()
        it("encodes an empty table as an empty array", function()
            assert.are.equal('{"a":[],"b":[1,2]}', Game.json({ a = {}, b = { 1, 2 } }))
        end)
    end)
end)
