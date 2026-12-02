-- S103: two fidelity artefacts of the headless match harness (scripts/bot_match/).
--
-- H1. Headless there was no standee object at deploy time, so the engine's
-- placement door (Bridge.validate_placement -> _placed_standee_radius(nil))
-- and the bot (Bridge.claim_standee_for_card finding nothing) tested a 0.75"
-- base while the unit then really had its box standee's (0.886" / 1.182"):
-- measured, 15 of 100 Hard-vs-Hard games deployed two of a side's own units
-- with OVERLAPPING bases, which then blocked each other all game. Live TTS
-- claims a real model from the tray and reads its real base. The world now
-- parks each box's models in the trays (World place_models), so the harness
-- does what live does -- no lua/ change.
--
-- 2. A relic carrier's husk landed at (0, 0, 0): Combat.lose_relic_on_defeat
-- prefers the standee's position, and a model-less unit's stub answered the
-- mock's constant origin. A model now stands where its unit stands, and so
-- does the stub of a unit that has none.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

---Every pair of units whose bases overlap, as readable lines.
local function overlapping_pairs()
    local ids = {}
    for uid in pairs(State.units) do
        table.insert(ids, uid)
    end
    table.sort(ids)
    local out = {}
    for i = 1, #ids do
        for j = i + 1, #ids do
            local a, b = State.units[ids[i]], State.units[ids[j]]
            if a.position and b.position then
                local d = Movement.distance(a.position, b.position)
                local ra = Bridge.get_base_radius(a.guid)
                local rb = Bridge.get_base_radius(b.guid)
                if d < ra + rb - 1e-3 then
                    table.insert(out, string.format("%s / %s d=%.3f < %.3f", ids[i], ids[j], d, ra + rb))
                end
            end
        end
    end
    return out
end

---Play a real game up to the end of the round-1 deploy, then freeze it.
---@return table snap { overlaps, units = { {uid, card, guid, radius} }, result }
local function after_round1_deploy(seed, s1, s2)
    local snap = nil
    local was_deploy = false
    local r = Game.play_one({
        seed = seed,
        p1 = { seeker = s1, level = "hard" },
        p2 = { seeker = s2, level = "hard" },
        freeze = function()
            if snap then
                return true
            end
            local ph = State.current_phase
            if was_deploy and ph ~= "deploy" then
                snap = { overlaps = overlapping_pairs(), units = {} }
                for uid, u in pairs(State.units) do
                    table.insert(snap.units, {
                        uid = uid,
                        card = u.card_name,
                        guid = u.guid,
                        radius = Bridge.get_base_radius(u.guid),
                    })
                end
                return true
            end
            was_deploy = was_deploy or ph == "deploy"
            return false
        end,
    })
    assert.is_table(
        snap,
        "the game never left its round-1 deploy: " .. tostring(r.outcome) .. " " .. tostring(r.reason)
    )
    snap.result = r
    return snap
end

describe("S103 harness fidelity", function()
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

    describe("H1: deploy claims a real tray model and reads its real base", function()
        it(
            "each box's models are parked in its seat's tray, origin in GMNotes, as Setup.place_models leaves them",
            function()
                local r = Game.play_one({
                    seed = 3,
                    p1 = { seeker = "sigrith" },
                    p2 = { seeker = "auric" },
                    max_ticks = 0,
                })
                assert.are.equal(#Game.models_of("sigrith"), r.models.player1)
                assert.are.equal(#Game.models_of("auric"), r.models.player2)
                local w = Game.World._current
                local seen = 0
                for _, o in ipairs(w.models) do
                    local p = o.getPosition()
                    local ox, _, oz = o.getGMNotes():match("origin:(%-?[%d%.]+),(%-?[%d%.]+),(%-?[%d%.]+)")
                    assert.is_near(p.x, tonumber(ox), 1e-3)
                    assert.is_near(p.z, tonumber(oz), 1e-3)
                    assert.is_true(Bridge.is_standee_object(o), o.getName())
                    assert.is_near(Game.base_radius_of(o.getName()), Bridge.get_base_radius(o.guid), 1e-6)
                    if o.guid:sub(1, 2) == "mr" then
                        assert.is_true(p.x > 15, "Red's tray is at +x") -- STANDEE_POOL_X_SIGN
                    else
                        assert.is_true(p.x < -15, "Blue's tray is at -x")
                    end
                    seen = seen + 1
                end
                assert.are.equal(r.models.player1 + r.models.player2, seen)
            end
        )

        it(
            "the model counts are the shipped Models bags' (Disciple of Anush-Vah's model is 'Anush-Vah Disciple')",
            function()
                local function counts(key)
                    local c = {}
                    for _, n in ipairs(Game.models_of(key)) do
                        c[n] = (c[n] or 0) + 1
                    end
                    return c
                end
                -- Mods/Workshop/3408533548.json, the boxes' "Models" bags, 2026-11-15.
                assert.are.same({
                    ["Anush-Vah Disciple"] = 3,
                    ["Dead-at-Arms"] = 3,
                    ["Deadeye Archer"] = 3,
                    ["Duskwood Prowler"] = 2,
                    ["Sestinar, the Silent"] = 1,
                    ["Stitched Corpse"] = 3,
                    ["Vorendal, the Dreadheart"] = 1,
                }, counts("vorendal"))
                assert.are.same({
                    ["Arcane Sentinel"] = 3,
                    ["Kar-Mamok"] = 1,
                    ["Nariev, Master of the Grotesque"] = 1,
                    ["Paxos Gorehorn"] = 3,
                    ["Reckless Researcher"] = 2,
                    ["Sek'Takar, Scarred Arsonist"] = 1,
                    ["Uncaged Experiment"] = 3,
                    ["Woe-Caster Shaman"] = 2,
                }, counts("liena"))
            end
        )

        for _, case in ipairs({
            { 11, "thundersteps", "sigrith" },
            { 1, "thundersteps", "sigrith" },
            { 5, "auric", "morrida" },
            { 2, "liena", "auric" },
        }) do
            local seed, s1, s2 = case[1], case[2], case[3]
            it(
                string.format("%s v %s (Hard, seed %d): after the round-1 deploy no two bases overlap", s1, s2, seed),
                function()
                    local snap = after_round1_deploy(seed, s1, s2)
                    assert.is_true(#snap.units >= 4, "both seats deployed: " .. #snap.units)
                    assert.are.same({}, snap.overlaps)
                    for _, u in ipairs(snap.units) do
                        -- Bound to a world model (not the "guid_<uid>" stub)
                        -- whose base is the card's box standee.
                        assert.is_truthy(tostring(u.guid):find("^m[rb]%d+$"), u.uid .. " guid " .. tostring(u.guid))
                        assert.is_near(Game.base_radius_of(Game.MODEL_ALIASES[u.card] or u.card), u.radius, 1e-6)
                    end
                    assert.are.equal(0, snap.result.counters.base_fallback)
                end
            )
        end
    end)

    describe("2: a defeated carrier's husk stands where the carrier fell", function()
        local function carrier(uid, guid, pos)
            State.add_test_unit({
                unit_id = uid,
                owner = "player1",
                card_name = "Armored Revenant",
                position = pos,
                stats = { hp = 10 },
                health = 10,
                max_health = 10,
            })
            local u = State.units[uid]
            if guid then
                u.guid = guid
            end
            u.attachments = { "Tempest Scepter" }
            return u
        end

        local function new_husk(before)
            for id, h in pairs(State.husks) do
                if not before[id] then
                    return h
                end
            end
            return nil
        end

        local function husk_ids()
            local t = {}
            for id in pairs(State.husks) do
                t[id] = true
            end
            return t
        end

        it("a unit bound to a model: the husk is at the model (= the unit)", function()
            Game.play_one({ seed = 3, p1 = { seeker = "sigrith" }, p2 = { seeker = "auric" }, max_ticks = 0 })
            assert.is_true(next(State.husk_tray) ~= nil, "the world's husks are in the tray")
            local model = Game.World._current.models[1]
            model.setPosition({ 4.5, 1.1, -3.25 })
            local u = carrier("c1", model.guid, { 4.5, 1.1, -3.25 })
            local before = husk_ids()
            Combat.lose_relic_on_defeat("c1", u)
            local h = new_husk(before)
            assert.is_table(h, "a husk spawned")
            assert.is_near(4.5, h.position[1], 1e-6)
            assert.is_near(-3.25, h.position[3], 1e-6)
            local obj = getObjectFromGUID(h.guid)
            assert.is_near(4.5, obj.getPosition().x, 1e-6)
            assert.is_near(-3.25, obj.getPosition().z, 1e-6)
        end)

        it("a unit with no model (its 'guid_<uid>' stub): the husk is at the unit, not (0, 0, 0)", function()
            Game.play_one({ seed = 3, p1 = { seeker = "sigrith" }, p2 = { seeker = "auric" }, max_ticks = 0 })
            local u = carrier("c2", nil, { -6, 1.1, 7.5 })
            assert.are.equal("guid_c2", u.guid)
            local p = getObjectFromGUID("guid_c2").getPosition()
            assert.are.same({ -6, 7.5 }, { p.x, p.z })
            local before = husk_ids()
            Combat.lose_relic_on_defeat("c2", u)
            local h = new_husk(before)
            assert.is_table(h, "a husk spawned")
            assert.is_near(-6, h.position[1], 1e-6)
            assert.is_near(7.5, h.position[3], 1e-6)
        end)

        it("the stub of a unit that is gone gives no reading (a reader keeps its own fallback)", function()
            Game.play_one({ seed = 3, p1 = { seeker = "sigrith" }, p2 = { seeker = "auric" }, max_ticks = 0 })
            carrier("c3", nil, { 2, 1.1, 2 })
            local stub = getObjectFromGUID("guid_c3")
            State.units.c3 = nil
            local p = stub.getPosition()
            assert.is_nil(p.x)
            assert.is_nil(p[1])
        end)
    end)
end)
