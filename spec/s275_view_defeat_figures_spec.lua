-- S275: the full swing of an own carrier's defeat, the husk included (Griza run 4: "a dying relic carrier's Last
-- Wail move or charge moves where its husk drops, and a carrier's defeat anywhere leaves a husk the enemy can claim
-- in the same End Phase"; docs/dev/seeker_guides_framework.md "Griza, run 4"; docs/dev/agent_bridge.md "Defeat
-- figures").
--   A1  EXPOSURE's "its defeat" names who of the enemy can claim the husk it leaves, with the whole swing (the swing
--       adds up from the printed terms: a floored loss is said; the husk's +N is Config's)
--   A2  a claim one unit of the carrier's side can deny is named with that unit by AB.husk_left, and EXPOSURE says
--       nothing of it; a kill chance under 10% says nothing; one between 10% and 90% does
--   A3  the husk is read with the carrier gone: its killer, engaged with it alone, is free to claim
--   A4  a Last Wail action of a relic carrier: each move / charge option and the give-up say where the husk drops
--   A5  the Last Wail offer: the decline says where it drops, the use says a move or charge moves it
--   A6  a real state (l4p_s21 R4, the Custodian at 4 hp next to Polinore; the husk was claimed unopposed)
--   A7  a claim is stopped only when the carrier's side can stop EVERY claimer, each by its own unit
--   A8  the kill figure's attackers spend their AP on it: they claim only from where their attacks leave them
--   A9  everything is put back, an abort's leftovers included (AB.probe_recover)
--   A10 the rest of the readings: a paused activation, a claimer in its own Last Wail, the Last Wail's own condition
--   A11 a claimer that walks instead of attacking: the kill chance then is said, and no swing at the higher one
--   A12 the cover search: backtracking, no cover, the "or" alternatives, its bound (a prune, a cap)
-- Every fixture unit is a REAL CARD_DB row; the relics are real relic cards.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S275_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, HP 6
local GREED = "Tragedy of Greed" -- basic Spirit, cost 3, hp 8
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12
local CUSTODIAN = "Brighthold Custodian"
local RELIC = "Guardian's Aegis"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health, relic)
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
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    if relic then
        assert((CARD_DB[relic] or {}).card_type == "relic", "fixture drift: not a relic: " .. relic)
        State.units[id].attachments = { relic }
    end
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    Legacies._last_wail_active = false
    Actions._saved_activation = nil
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 20
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    Legacies._last_wail_active = false
    Actions._saved_activation = nil
    ResolutionStack.reset()
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function husk_count()
    local n = 0
    for _ in pairs(State.husks or {}) do
        n = n + 1
    end
    return n
end

-- =========================================================================
describe("S275 A: the husk a carrier's defeat leaves", function()
    before_each(fresh)
    after_each(teardown)

    it("A1. EXPOSURE's defeat names the enemy that can claim the husk, and the whole swing", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("far", "player1", { -14, 1, -14 }, MASHR)
        activate("far")
        local AV = view("player1")
        local before = husk_count()
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: m is exposed")
        assert.is_table(x.now, "PRECONDITION: an attack this round")
        local e = AV.code("e")
        -- worth of a Mashr, the -10 (mastery 20: not floored), the husk's +10
        local swing = Combat.defeat_mastery(MASHR) + 10 + 10
        local want = "and the husk it leaves: " .. e .. " can claim it this End Phase (+10): swing " .. swing
        assert.truthy(x.text:find(want, 1, true), x.text)
        assert.is_nil(x.text:find("lose only", 1, true), x.text)
        assert.are.same({ e }, x.husk.open)
        assert.are.equal(swing, x.husk.swing)
        -- everything put back: no stand-in husk left, the carrier where it stood, still engaged
        assert.are.equal(before, husk_count())
        assert.are.same({ 0, 1, 0 }, State.units.m.position)
        assert.is_true(Engagement.is_engaged_with("m", "e"))
    end)

    it("A1 floor. the owner's loss is floored at its mastery in the swing, and the words say so", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.mastery = 3
        local AV = view("player1")
        local x = AV.exposure("m")
        local swing = Combat.defeat_mastery(MASHR) + 3 + 10
        assert.are.equal(swing, x.husk.swing, x.text)
        -- "the enemy +2, you -10, ...: swing 15 (you lose only 3 at your mastery)": 2 + 3 + 10
        assert.truthy(x.text:find(": swing " .. swing .. " (you lose only 3 at your mastery)", 1, true), x.text)
    end)

    it("A1 bonus. the husk's worth is Config.RELIC_CLAIM_MASTERY_BONUS, in the words and the swing", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        stub(Config, "RELIC_CLAIM_MASTERY_BONUS", 7)
        local AV = view("player1")
        local x = AV.exposure("m")
        local swing = Combat.defeat_mastery(MASHR) + 10 + 7
        assert.truthy(x.text:find("can claim it this End Phase (+7): swing " .. swing, 1, true), x.text)
    end)

    it("A1 opens. the claims its defeat opens (AB.sole_denier's gain) are in the swing", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local AV = view("player1")
        stub(AV, "sole_denier", function()
            return { gain = 10, husks = {}, text = "stub" }
        end)
        local x = AV.exposure("m")
        assert.truthy(x.text:find("opens claims +10", 1, true), "PRECONDITION: the cost names it: " .. x.text)
        local swing = Combat.defeat_mastery(MASHR) + 10 + 10 + 10
        assert.are.equal(swing, x.husk.swing, x.text)
        assert.truthy(x.text:find(": swing " .. swing, 1, true), x.text)
    end)

    it("A1 control. a unit with no relic: no husk words", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local AV = view("player1")
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: m is exposed")
        assert.is_nil(x.text:find("husk", 1, true), x.text)
        assert.is_nil(x.husk)
    end)

    it("A1 row. the row's exposure carries the text only", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local AV = view("player1")
        local found = nil
        local v = AV.view()
        for _, row in ipairs(type(v) == "table" and v.units or {}) do
            if row.id == AV.code("m") then
                found = row
            end
        end
        assert.is_table(found and found.exposure, "PRECONDITION: m's row has its exposure")
        assert.truthy(found.exposure.text:find("husk it leaves", 1, true), found.exposure.text)
        assert.are.same(
            { "text" },
            (function()
                local ks = {}
                for k in pairs(found.exposure) do
                    ks[#ks + 1] = k
                end
                return ks
            end)()
        )
    end)

    it('A2. an own unit within 1" of the spot and engaged with the claimer: named as the one that denies it', function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("o", "player1", { 0, 1, -1.6 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("o", "e"), "PRECONDITION: o holds e")
        local AV = view("player1")
        local e, o = AV.code("e"), AV.code("o")
        local hl = AV.husk_left("m")
        assert.are.same({}, hl.open)
        assert.are.same({ e }, hl.held)
        assert.are.same({ o }, hl.deniers)
        assert.are.equal(e .. " can claim it this End Phase (+10) unless " .. o .. " denies it", AV.husk_left_words(hl))
        -- EXPOSURE says only an open claim (a claim the seat can still deny was on most carrier activations: noise)
        local x = AV.exposure("m")
        assert.is_table(x and x.now, "PRECONDITION: m is exposed this round")
        assert.is_nil(x.text:find("husk", 1, true), x.text)
        assert.is_nil(x.husk)
    end)

    -- S276 (run 5, B): the claim "held" only by an own unit that itself can fall this round (a real game: M3, at
    -- 100%, was the only denier; the pilot was told nothing and the enemy claimed the husk and won)
    it("A2 fragile. the only denier can itself fall this round: the held words are said, with its kill", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("o", "player1", { 0, 1, -1.6 }, RAIDER, 1)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local e, o = AV.code("e"), AV.code("o")
        local hl = AV.husk_left("m")
        assert.are.same({}, hl.open, "PRECONDITION: no open claim")
        assert.are.same({ o }, hl.deniers, "PRECONDITION: o alone denies it")
        local xo = AV.exposure("o")
        local ko = xo and xo.now and xo.now.pkill or 0
        assert.is_true(ko >= AV.EXPOSURE_STOP_KILL, "PRECONDITION: o can fall this round: " .. tostring(ko))
        local x = AV.exposure("m")
        local want = "and the husk it leaves: "
            .. e
            .. " can claim it this End Phase (+10) unless "
            .. o
            .. " denies it ("
            .. o
            .. " is itself at kill "
            .. AV.pct_n(ko)
            .. "% this round)"
        assert.truthy(x.text:find(want, 1, true), x.text)
        -- a claim that may not happen comes with no swing
        assert.is_nil(x.text:find(": swing ", 1, true), x.text)
        assert.is_nil(x.husk.swing)
    end)

    -- (the denier's own figure read through AV.exposure: a stand-in for one denier, the carrier's own read real)
    local function with_denier_figures(AV, figs)
        local real = AV.exposure
        stub(AV, "exposure", function(uid, ...)
            local f = figs[uid]
            if f and select("#", ...) == 0 then
                return {
                    unit = AV.code(uid),
                    hp = 1,
                    text = "stub",
                    now = { pkill = f[1] },
                    ["next"] = { pkill = f[2] },
                }
            end
            return real(uid, ...)
        end)
        return real
    end

    it("A2 fragile bar. a denier under 10% this round (its next part high) keeps the claim unsaid", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("o", "player1", { 0, 1, -1.6 }, RAIDER, 1)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local real = with_denier_figures(AV, { o = { 0.05, 0.99 } })
        local x = real("m")
        assert.is_table(x and x.now, "PRECONDITION: m is exposed this round")
        assert.is_nil(x.text:find("husk", 1, true), x.text)
    end)

    it("A2 fragile or. two alternative deniers, one safe: the claim stays unsaid; both at risk: said", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("o1", "player1", { 0, 1, -1.6 }, RAIDER)
        card_unit("o2", "player1", { 0, 1, 1.6 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local hl = AV.husk_left("m")
        assert.are.same({}, hl.open, "PRECONDITION: no open claim")
        assert.are.equal(2, #hl.deniers, "PRECONDITION: two deniers: " .. AV.json(hl))
        assert.is_falsy(hl.jointly, "PRECONDITION: either alone denies it")
        local real = with_denier_figures(AV, { o1 = { 0.99, 0.99 }, o2 = { 0.02, 0.5 } })
        local x = real("m")
        assert.is_nil(x.text:find("husk", 1, true), x.text)
        AV._exp_cache = nil
        with_denier_figures(AV, { o1 = { 0.99, 0.99 }, o2 = { 0.5, 0.5 } })
        local x2 = real("m")
        assert.truthy(x2.text:find(AV.code("o2") .. " is itself at kill 50% this round", 1, true), x2.text)
    end)

    it("A2 fragile bar edge. a denier at exactly 10% this round counts", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("o", "player1", { 0, 1, -1.6 }, RAIDER, 1)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local real = with_denier_figures(AV, { o = { AV.EXPOSURE_STOP_KILL, AV.EXPOSURE_STOP_KILL } })
        local x = real("m")
        assert.truthy(x.text:find(AV.code("o") .. " is itself at kill 10% this round", 1, true), x.text)
    end)

    it("A2 fragile joint. deniers needed together: one at risk is enough; none at risk, nothing", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("o1", "player1", { -14, 1, -14 }, MASHR)
        card_unit("o2", "player1", { -14, 1, 14 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local o1, o2 = AV.code("o1"), AV.code("o2")
        -- AB.husk_left's reading of a joint denial (its shape as A7b's real one: "unless M3 and M4 deny them")
        local held = {
            open = {},
            held = { AV.code("e") },
            deniers = { o1, o2 },
            jointly = true,
            short = {},
            with = {},
            paused = {},
            instead = {},
            instead_kill = {},
        }
        stub(AV, "husk_left", function()
            return held
        end)
        local real = with_denier_figures(AV, { o1 = { 0.02, 0.02 }, o2 = { 0.5, 0.5 } })
        local x = real("m")
        assert.truthy(
            x.text:find(
                "unless " .. o1 .. " and " .. o2 .. " deny them (" .. o2 .. " is itself at kill 50% this round)",
                1,
                true
            ),
            x.text
        )
        AV._exp_cache = nil
        with_denier_figures(AV, { o1 = { 0.02, 0.02 }, o2 = { 0.05, 0.05 } })
        local x2 = real("m")
        assert.is_nil(x2.text:find("husk", 1, true), x2.text)
    end)

    it("A2 fragile error. an error reading a denier is raised again: the read gives no figure", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("o", "player1", { 0, 1, -1.6 }, RAIDER, 1)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local hl = AV.husk_left("m")
        assert.are.same({ AV.code("o") }, hl.deniers, "PRECONDITION: o denies it")
        local o = AV.code("o")
        local real_uid = AV.uid_of
        stub(AV, "uid_of", function(c)
            if c == o then
                error("boom")
            end
            return real_uid(c)
        end)
        assert.is_nil(AV.exposure("m"))
    end)

    -- m1 and m2, two carriers, each the only denier of the other's husk (each engaged with e beside it)
    local function mutual_board()
        card_unit("m1", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("m2", "player1", { 0, 1, -1.6 }, MASHR, 3, "Everlasting Heart")
        card_unit("e", "player2", { 1.6, 1, -0.8 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local hl1, hl2 = AV.husk_left("m1"), AV.husk_left("m2")
        assert.are.same({ AV.code("m2") }, hl1.deniers, "PRECONDITION: m2 denies m1's husk: " .. AV.json(hl1))
        assert.are.same({ AV.code("m1") }, hl2.deniers, "PRECONDITION: m1 denies m2's husk: " .. AV.json(hl2))
        return AV
    end

    it("A2 mutual. two carriers denying each other's husk: the same text whichever is read first", function()
        local AV = mutual_board()
        local calls = 0
        local real = AV.exposure
        stub(AV, "exposure", function(...)
            calls = calls + 1
            return real(...)
        end)
        local a1 = AV.exposure("m1").text
        local a2 = AV.exposure("m2").text
        assert.is_true(calls <= 6, "bounded: " .. calls .. " reads")
        AV._exp_cache = nil
        local b2 = AV.exposure("m2").text
        local b1 = AV.exposure("m1").text
        assert.are.equal(a1, b1)
        assert.are.equal(a2, b2)
        assert.truthy(
            a1:find("unless " .. AV.code("m2") .. " denies it (" .. AV.code("m2") .. " is itself", 1, true),
            a1
        )
        assert.truthy(
            a2:find("unless " .. AV.code("m1") .. " denies it (" .. AV.code("m1") .. " is itself", 1, true),
            a2
        )
    end)

    it("A2 mutual error. a Lua error in the denier read clears the reads in progress", function()
        local AV = mutual_board()
        -- the error in m2's read of its denier m1, inside m1's read of its denier m2 (both marked as being built)
        local real_uid, real_x = AV.uid_of, AV.exposure
        local m1, depth = AV.code("m1"), 0
        stub(AV, "exposure", function(...)
            depth = depth + 1
            local r = real_x(...)
            depth = depth - 1
            return r
        end)
        stub(AV, "uid_of", function(c)
            if c == m1 and depth >= 2 then
                error("boom")
            end
            return real_uid(c)
        end)
        AV.exposure("m1")
        AV.uid_of, AV.exposure = real_uid, real_x
        -- (each read with no cache: a unit left marked as being built takes its partner as standing)
        AV._exp_cache = nil
        local t1 = AV.exposure("m1").text
        AV._exp_cache = nil
        local t2 = AV.exposure("m2").text
        assert.truthy(t1:find(AV.code("m2") .. " is itself at kill", 1, true), t1)
        assert.truthy(t2:find(AV.code("m1") .. " is itself at kill", 1, true), t2)
    end)

    it("A2 mutual abort. an unwind past every pcall (a CLR exception): AB.probe_recover clears the reads", function()
        local AV = mutual_board()
        -- the error in m2's read of its denier m1, inside m1's read of its denier m2 (both marked as being built)
        local real_uid, real_x = AV.uid_of, AV.exposure
        local m1, depth = AV.code("m1"), 0
        stub(AV, "exposure", function(...)
            depth = depth + 1
            local r = real_x(...)
            depth = depth - 1
            return r
        end)
        stub(AV, "uid_of", function(c)
            if c == m1 and depth >= 2 then
                error("CLR")
            end
            return real_uid(c)
        end)
        -- only the "CLR" error passes every pcall (the others are caught as usual)
        local real_pcall = pcall
        rawset(_G, "pcall", function(f, ...)
            local r = table.pack(real_pcall(f, ...))
            if not r[1] and tostring(r[2]):find("CLR", 1, true) then
                error(r[2], 0)
            end
            return table.unpack(r, 1, r.n)
        end)
        local ok, err = real_pcall(AV.exposure, "m1")
        rawset(_G, "pcall", real_pcall)
        assert.is_false(ok, "PRECONDITION: the read was cut short")
        assert.truthy(tostring(err):find("CLR", 1, true), "PRECONDITION: by the CLR stand-in: " .. tostring(err))
        AV.uid_of, AV.exposure = real_uid, real_x
        AV.probe_recover()
        -- (each read with no cache: a unit left marked as being built takes its partner as standing)
        AV._exp_cache = nil
        local t1 = AV.exposure("m1").text
        AV._exp_cache = nil
        local t2 = AV.exposure("m2").text
        assert.truthy(t1:find(AV.code("m2") .. " is itself at kill", 1, true), t1)
        assert.truthy(t2:find(AV.code("m1") .. " is itself at kill", 1, true), t2)
    end)

    it("A2 odds. a kill chance under 10% this round: no husk words", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 12, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR)
        local AV = view("player1")
        local x = AV.exposure("m")
        assert.is_table(x and x.now, "PRECONDITION: m is exposed this round")
        assert.is_true(x.now.pkill < AV.EXPOSURE_STOP_KILL, "PRECONDITION: under 10%: " .. tostring(x.now.pkill))
        assert.is_table(AV.husk_left("m").open[1] and AV.husk_left("m"), "PRECONDITION: an open claim there")
        assert.is_nil(x.text:find("husk", 1, true), x.text)
    end)

    it("A2 mid. a kill chance between 10% and 90% this round: the husk words", function()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 8, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local AV = view("player1")
        local x = AV.exposure("m")
        local pk = x and x.now and x.now.pkill or 0
        assert.is_true(pk >= 0.2 and pk <= 0.8, "PRECONDITION: a middling kill chance: " .. tostring(pk))
        assert.truthy(x.text:find("and the husk it leaves: " .. AV.code("e") .. " can claim it", 1, true), x.text)
    end)

    -- S341 (step 12 R8, g007p1: the stop at a charge's landing said "worth taking", the husk it would leave there
    -- named only after the charge): a planned point's exposure names the husk it would leave there too.
    -- Step 12 fix round (REVIEW12 L3, its cost): at a planned point the clause is pending until a reply shows it
    -- (AV.exposure_husk: a raised exposure stop); the bare reading leaves it out
    it("A2 planned. a planned point's exposure names the husk it would leave there", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local AV = view("player1")
        local px = AV.exposure("m", 0.3, 0)
        assert.is_true((px and px.now and px.now.pkill or 0) >= AV.EXPOSURE_STOP_KILL, "PRECONDITION: a kill there")
        assert.is_nil(px.text:find("husk it leaves", 1, true), px.text)
        assert.is_table(px._husk_lazy)
        AV.exposure_husk(px)
        assert.is_nil(px._husk_lazy)
        assert.truthy(px.text:find("and the husk it leaves: " .. AV.code("e") .. " can claim it", 1, true), px.text)
        assert.truthy(px.cost:find("and the husk it leaves: ", 1, true), px.cost)
        assert.are.same({ 0, 1, 0 }, State.units.m.position, "put back")
        assert.truthy(
            AV.exposure("m").text:find("husk it leaves", 1, true),
            "PRECONDITION: where it stands, it is said"
        )
    end)

    it("A3. read with the carrier gone: its killer, engaged with it alone, is free to claim", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        State.units.e.exhausted = true -- no move left: only a claim from where it stands
        local AV = view("player1")
        local hl = AV.husk_left("m")
        assert.are.same({ AV.code("e") }, hl.open)
        -- a point 10" away: nobody reaches it, and nothing is said outside a Last Wail option
        local far = AV.husk_left("m", 0, -10)
        assert.are.same({}, far.open)
        assert.are.same({}, far.held)
        assert.is_nil(AV.husk_left_words(far))
        assert.are.equal("no enemy reaches its claim range this round by its moves now", AV.husk_left_words(far, true))
        -- the first three claimers named, the rest counted
        assert.are.equal(
            "E1 or E2 or E3 (+2 more) can claim it this End Phase (+10)",
            AV.husk_left_words({ open = { "E1", "E2", "E3", "E4", "E5" }, held = {}, deniers = {}, with = {} })
        )
    end)
end)

-- =========================================================================
describe("S275 A: a relic carrier's Last Wail", function()
    before_each(fresh)
    after_each(teardown)

    -- w, a Spirit carrier at 1 health in its Last Wail action; e an exhausted Raider 5" away (it moves no more)
    local function wail_board()
        Legacies.register("player1", "Last Wail")
        card_unit("w", "player1", { 0, 1, 0 }, GREED, 1, RELIC)
        card_unit("e", "player2", { 5, 1, 0 }, RAIDER)
        State.units.e.exhausted = true
        activate("w")
        Legacies._last_wail_active = true
        State.current_activation.granted_actions = { { last_wail = true, unit_id = "w" } }
        State.current_activation.ap_remaining = 2
    end

    local function grant_decision(AV, with_charge)
        local ctx = { unit_id = "w", ap_budget = 2, targets = {}, available_skills = {} }
        if with_charge then
            local dest = AV.reach_ctx("w").chg.e
            assert.is_table(dest, "PRECONDITION: the charge door lands w by e")
            ctx.charge_targets = { { target_id = "e", dest = dest } }
        end
        return { type = "action_granted_ap_choose", player_key = "player1", unit_id = "w", context = ctx }
    end

    it(
        "A4. the charge option says the husk drops by the enemy it charges; the give-up says nobody reaches it",
        function()
            wail_board()
            local AV = view("player1")
            local d = grant_decision(AV, true)
            local opts = AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
            local e = AV.code("e")
            local charge, give = nil, nil
            for _, o in ipairs(opts) do
                if o.kind == "charge" then
                    charge = o
                elseif o.kind == "end_granted" then
                    give = o
                end
            end
            assert.is_table(charge, AV.json(opts))
            assert.truthy(
                tostring(charge.text):find(
                    "its husk drops there: " .. e .. " can claim it this End Phase (+10)",
                    1,
                    true
                ),
                tostring(charge.text)
            )
            assert.truthy(
                tostring(give.text):find(
                    "its husk drops where it stands: no enemy reaches its claim range this round by its moves now",
                    1,
                    true
                ),
                tostring(give.text)
            )
            -- every move option carries a reading of its own point
            for _, o in ipairs(opts) do
                if o.kind == "move" then
                    assert.truthy(tostring(o.text):find("its husk drops there: ", 1, true), AV.json(o))
                end
            end
            -- the prompt's INFO line says the husk drops where the action leaves it
            local info = tostring(AV.prompt_info({ pk = "player1" }, d, d.context, opts))
            assert.truthy(info:find("a RELIC carrier: its husk drops where this action leaves it", 1, true), info)
        end
    )

    -- S276 (run 5, G): the same long reading on every option of the menu is said once, in the INFO line
    it("A4 same. one reading at every point: said once in the INFO line, not on each option", function()
        wail_board()
        State.units.e.position = { 14, 1, 14 }
        local AV = view("player1")
        local d = grant_decision(AV, false)
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
        local moves = 0
        for _, o in ipairs(opts) do
            if o.kind == "move" then
                moves = moves + 1
            end
            assert.is_nil(tostring(o.text):find("husk drops", 1, true), AV.json(o))
        end
        assert.is_true(moves >= 2, "PRECONDITION: two move options or more: " .. AV.json(opts))
        local info = tostring(AV.prompt_info({ pk = "player1" }, d, d.context, opts))
        local want = "every move and charge point and where it stands alike: no enemy reaches its claim range this "
            .. "round by its moves now"
        assert.truthy(info:find(want, 1, true), info)
        assert.is_nil(info:find("each move and charge option says who can claim it there", 1, true), info)
    end)

    -- (a menu's rows as granted_options builds them: kind and point; the readings are AB.husk_left's, real)
    local function rows_info(AV, d, opts)
        AV.wail_husk_texts("w", opts)
        return tostring(AV.prompt_info({ pk = "player1" }, d, d.context, opts))
    end

    it("A4 same edges. one point is no merge; a give-up that reads apart keeps its own text", function()
        wail_board()
        State.units.e.position = { 14, 1, 14 }
        local AV = view("player1")
        local d = grant_decision(AV, false)
        -- one point only: kept on it
        local one = { { kind = "move", x = -10, z = -10 }, { kind = "end_granted" } }
        local info1 = rows_info(AV, d, one)
        assert.truthy(tostring(one[1].text):find("its husk drops there: ", 1, true), AV.json(one))
        assert.is_nil(info1:find(" alike: ", 1, true), info1)
        -- two points alike, the give-up apart (e beside w): the points merged, the give-up's own text kept
        State.units.e.position = { 1.6, 1, 0 }
        Engagement.update()
        AV._rc = {}
        local two =
            { { kind = "move", x = -10, z = -10 }, { kind = "move", x = -10, z = -12 }, { kind = "end_granted" } }
        local info2 = rows_info(AV, d, two)
        assert.is_nil(two[1].text, AV.json(two))
        assert.truthy(
            tostring(two[3].text):find("its husk drops where it stands: " .. AV.code("e"), 1, true),
            AV.json(two)
        )
        assert.truthy(info2:find("at every move and charge point alike: no enemy reaches", 1, true), info2)
        -- another list (not the one read): no merged words
        local other = tostring(AV.prompt_info({ pk = "player1" }, d, d.context, {}))
        assert.is_nil(other:find(" alike: ", 1, true), other)
        -- the same list read again with readings that differ: the merged note is gone
        for i = #two, 1, -1 do
            two[i] = nil
        end
        two[1] = { kind = "move", x = -10, z = -10 }
        two[2] = { kind = "move", x = 3.2, z = 0 }
        local info3 = rows_info(AV, d, two)
        assert.truthy(tostring(two[1].text):find("its husk drops there: ", 1, true), AV.json(two))
        assert.is_nil(info3:find(" alike: ", 1, true), info3)
    end)

    it("A4 control. the same grant on a unit with no relic: no husk words", function()
        wail_board()
        State.units.w.attachments = {}
        local AV = view("player1")
        local d = grant_decision(AV, false)
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
        for _, o in ipairs(opts) do
            assert.is_nil(tostring(o.text):find("husk", 1, true), AV.json(o))
        end
        local info = tostring(AV.prompt_info({ pk = "player1" }, d, d.context, opts))
        assert.is_nil(info:find("husk", 1, true), info)
    end)

    it("A5. the Last Wail offer: the use says a move or charge moves the husk, the decline where it drops", function()
        Legacies.register("player1", "Last Wail")
        card_unit("w", "player1", { 0, 1, 0 }, GREED, 0, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local d = { type = "last_wail", unit_id = "w", player_key = "player1", context = { unit_id = "w", ap = 2 } }
        State.pending_decision = d
        local AV = view("player1")
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
        assert.truthy(tostring(opts[1].text):find("moves where its husk drops", 1, true), AV.json(opts))
        -- S276 (G): no promise of a reading on each option (the action's menu may say it once for all its points)
        assert.truthy(tostring(opts[1].text):find("the action's menu says who can claim it", 1, true), AV.json(opts))
        assert.truthy(
            tostring(opts[2].text):find("its husk drops where it stands: " .. AV.code("e") .. " can claim it", 1, true),
            AV.json(opts)
        )
    end)

    it("A5 engine. a Spirit of a seat with Last Wail opens it on its defeat; a Human does not", function()
        Legacies.register("player1", "Last Wail")
        card_unit("w", "player1", { 0, 1, 0 }, GREED, 3, RELIC)
        card_unit("m", "player1", { -14, 1, -14 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local AV = view("player1")
        assert.is_true(AV.wail_on_defeat("w"))
        assert.is_false(AV.wail_on_defeat("m"))
        local x = AV.exposure("w")
        assert.truthy(x.text:find("where it stands (its Last Wail may move it first)", 1, true), x.text)
        -- the engine's other two conditions: an offer already made for this defeat, another Last Wail live
        State.units.w._last_wail_offered = true
        assert.is_false(AV.wail_on_defeat("w"))
        State.units.w._last_wail_offered = nil
        Legacies._last_wail_active = true
        assert.is_false(AV.wail_on_defeat("w"))
    end)
end)

-- =========================================================================
-- l4p_s21, view 236 (R4): Red's Brighthold Custodian M5 (Everlasting Heart) at 4 hp at (2.8,11.1), engaged with the
-- Conclave Scholar E3; its defeat left husk_5 there and Polinore claimed it at the End Phase (the pilot: "its husk was
-- dropped next to Polinore. Polinore claimed it, unopposed, for 44"). Every unit of the recorded view, at its point,
-- health and relic (terrain left out; Red's other units stand some 16" away).
local function l4p_s21(with_polinore, with_tragedy)
    card_unit("m5", "player1", { 2.8, 1, 11.1 }, CUSTODIAN, 4, "Everlasting Heart")
    card_unit("m6", "player1", { 8.6, 1, -6.6 }, "Epher, the Setting Sun", 16, "Martyr's Vexillum")
    card_unit("m3", "player1", { 6.6, 1, -4.2 }, "Griza, Lingering Wound", 9)
    if with_tragedy then
        card_unit("m4", "player1", { 9.4, 1, -4.8 }, GREED, 1)
    end
    card_unit("e3", "player2", { 3.3, 1, 13.2 }, "Conclave Scholar", 2, "Tempest Scepter")
    card_unit("e2", "player2", { 13.6, 1, 9.9 }, "Momentum Weaver", 9, "Boots of Celerity")
    if with_polinore then
        card_unit("e1", "player2", { 6.3, 1, 14.1 }, "Polinore, Prime Archivist", 14)
    end
    card_unit("e5", "player2", { 3, 1, 7.5 }, "Spellbound Bahig'udjin", 4)
    card_unit("e6", "player2", { 13.6, 1, 8.2 }, "Spellbound Devourer", 16)
    State.round = 4
    State.players.player1.mastery = 23
    State.players.player2.mastery = 26
end

describe("S275 A6: a real state (l4p_s21 R4)", function()
    before_each(fresh)
    after_each(teardown)

    it("A6. the Custodian's defeat: Polinore can claim its husk this End Phase, nobody of Red's can stop it", function()
        l4p_s21(true, true)
        local AV = view("player1")
        local hl = AV.husk_left("m5")
        -- Polinore (E1 in the record) claims with nobody of Red's able to stop it; the Bahig'udjin and the Devourer
        -- could claim too, but Griza and the Tragedy (16" away) each have a charge on either ("one of these" entries,
        -- AB.deny_options): together they can deny both
        local pol = AV.code("e1")
        assert.are.same({ pol }, hl.open, AV.json(hl))
        assert.are.same({ AV.code("e5"), AV.code("e6") }, hl.held, AV.json(hl))
        assert.are.same({ AV.code("m3"), AV.code("m4") }, hl.deniers)
        local x = AV.exposure("m5")
        assert.is_table(x and x.now, "PRECONDITION: the enemy can attack it this round")
        assert.is_true(x.now.pkill >= AV.EXPOSURE_STOP_KILL, "PRECONDITION: 10% or more this round")
        -- in the kill figure Polinore shoots and the Devourer charges: Polinore can claim only by walking there
        -- instead of attacking (the others' attacks alone still kill it at 4 hp: 100%), the Devourer from where its
        -- charge lands; the Devourer's claim goes with the printed kill %, so the swing is said (fix round 2)
        local swing = Combat.defeat_mastery(CUSTODIAN) + 10 + 10
        local want = "and the husk it leaves: "
            .. pol
            .. " (instead of attacking: the kill is then 100%) or "
            .. AV.code("e6")
            .. " can claim it this End Phase (+10): swing "
            .. swing
        assert.truthy(x.text:find(want, 1, true), x.text)
    end)
end)

-- =========================================================================
describe("S275 A7: a claim is stopped only when every claimer can be, each by its own unit", function()
    before_each(fresh)
    after_each(teardown)

    it("A7 one denier. Griza alone has a charge on each of two claimers: either claims, and it is said", function()
        l4p_s21(false, false)
        local AV = view("player1")
        local hl = AV.husk_left("m5")
        local e5, e6, griza = AV.code("e5"), AV.code("e6"), AV.code("m3")
        assert.are.same({ e5, e6 }, hl.open, AV.json(hl))
        assert.are.same({}, hl.held)
        assert.are.same({ griza }, hl.short)
        local words = e5 .. " or " .. e6 .. " can claim it this End Phase (+10) (" .. griza .. " cannot deny them all)"
        assert.are.equal(words, AV.husk_left_words(hl))
        -- a Last Wail option's words read the same
        assert.are.equal(words, AV.husk_left_words(hl, true))
        -- and EXPOSURE has a husk clause
        local x = AV.exposure("m5")
        assert.is_table(x and x.husk, x and x.text)
    end)

    it("A7 two deniers. Griza and the Tragedy, one charge each: both claims denied, together", function()
        l4p_s21(false, true)
        local AV = view("player1")
        local hl = AV.husk_left("m5")
        local e5, e6 = AV.code("e5"), AV.code("e6")
        local griza, tragedy = AV.code("m3"), AV.code("m4")
        assert.are.same({}, hl.open, AV.json(hl))
        assert.are.same({ e5, e6 }, hl.held)
        assert.are.same({ griza, tragedy }, hl.deniers)
        assert.is_true(hl.jointly)
        assert.are.equal(
            e5
                .. " or "
                .. e6
                .. " can claim it this End Phase (+10) unless "
                .. griza
                .. " and "
                .. tragedy
                .. " deny them",
            AV.husk_left_words(hl)
        )
    end)

    it("A7 matching. one unit's one entry covering every claimer: held by it alone", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e1", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("e2", "player2", { -1.6, 1, 0 }, RAIDER)
        card_unit("o", "player1", { 0, 1, -6 }, RAIDER)
        State.units.e1.exhausted = true
        State.units.e2.exhausted = true
        local AV = view("player1")
        local hl = AV.husk_left("m")
        -- o gets within 1" of the husk with its moves: that stops every claim there
        assert.are.same({}, hl.open, AV.json(hl))
        assert.are.same({ AV.code("o") }, hl.deniers)
        assert.is_nil(hl.jointly)
    end)
end)

-- =========================================================================
describe("S275 A8: the kill figure's attackers spend their AP on it", function()
    before_each(fresh)
    after_each(teardown)

    it('A8. a Farsight Ambusher that needs both shots from 10" away cannot also walk to the husk', function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 6, RELIC)
        card_unit("e", "player2", { 10, 1, 0 }, "Farsight Ambusher")
        card_unit("far", "player1", { -14, 1, -14 }, MASHR)
        local AV = view("player1")
        local x = AV.exposure("m")
        assert.is_true((x and x.now and x.now.pkill or 0) >= AV.EXPOSURE_STOP_KILL, "PRECONDITION: it can kill m")
        assert.truthy(x.text:find(AV.code("e") .. " ranged x2", 1, true), "PRECONDITION: by both shots: " .. x.text)
        assert.is_nil(x.text:find("husk", 1, true), x.text)
        -- with no attack to make it walks there: the husk alone, read with its moves
        assert.are.same({ AV.code("e") }, AV.husk_left("m").open)
    end)
end)

-- =========================================================================
describe("S275 A9: everything put back", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("m", "e"), "PRECONDITION: m and e engaged")
    end

    it("A9 abort. an unwind past husk_left's pcall (a CLR exception in TTS): AB.probe_recover settles it", function()
        board()
        local AV = view("player1")
        local before = husk_count()
        local rc, memo = {}, {}
        AV._rc, AV._ap_memo = rc, memo
        stub(AV, "husk_reach", function()
            error("CLR")
        end)
        -- the unwind: pcall lets the error through, so husk_left's restore after its pcall never runs
        local real_pcall = pcall
        rawset(_G, "pcall", function(f, ...)
            return true, f(...)
        end)
        local ok = real_pcall(AV.husk_left, "m")
        rawset(_G, "pcall", real_pcall)
        assert.is_false(ok)
        assert.is_nil(State.units.m.position, "PRECONDITION: the abort left the carrier off the board")
        assert.is_table(State.husks.husk_av_probe, "PRECONDITION: and the stand-in husk in State.husks")
        assert.is_true(AV.probe_recover() >= 1)
        assert.are.same({ 0, 1, 0 }, State.units.m.position)
        assert.is_nil(State.husks.husk_av_probe)
        assert.are.equal(before, husk_count())
        assert.are.equal(rc, AV._rc)
        assert.are.equal(memo, AV._ap_memo)
        assert.is_nil(AV._husk_probe)
        assert.is_true(Engagement.is_engaged_with("m", "e"))
    end)

    it("A9 settled. after a normal read nothing is left to recover (a later removal is not undone)", function()
        board()
        local AV = view("player1")
        AV.husk_left("m")
        assert.is_nil(AV._husk_probe)
        State.units.m.position = nil -- the engine takes it off later
        AV.probe_recover()
        assert.is_nil(State.units.m.position)
    end)

    it("A9 memos and engagement. a direct read puts back the memos it replaced and the engagement", function()
        board()
        local AV = view("player1")
        local rc, memo = {}, {}
        AV._rc, AV._ap_memo = rc, memo
        AV.husk_left("m")
        assert.are.equal(rc, AV._rc)
        assert.are.equal(memo, AV._ap_memo)
        assert.is_true(Engagement.is_engaged_with("m", "e"))
    end)

    it("A9 error. a Lua error inside the read: everything put back, and the error raised again", function()
        board()
        local AV = view("player1")
        local before = husk_count()
        stub(AV, "husk_reach", function()
            error("boom")
        end)
        local ok, err = pcall(AV.husk_left, "m")
        assert.is_false(ok)
        assert.truthy(tostring(err):find("boom", 1, true), tostring(err))
        assert.are.same({ 0, 1, 0 }, State.units.m.position)
        assert.are.equal(before, husk_count())
        assert.is_nil(AV._husk_probe)
        assert.is_true(Engagement.is_engaged_with("m", "e"))
    end)
end)

-- =========================================================================
describe("S275 A10: the other readings", function()
    before_each(fresh)
    after_each(teardown)

    it("A10 paused. an enemy whose activation a Last Wail paused counts by its AP left, by straight line", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 7, 1, 0 }, RAIDER) -- SPD 6: 1 AP covers it
        State.units.e.exhausted = true
        Actions._saved_activation = { unit_id = "e", ap_remaining = 1 }
        local AV = view("player1")
        local hl = AV.husk_left("m")
        local e = AV.code("e")
        assert.are.same({ e }, hl.open, AV.json(hl))
        assert.are.equal(
            e .. " (by straight-line distance, with its paused activation's AP left) can claim it this End Phase (+10)",
            AV.husk_left_words(hl)
        )
        -- 10" away: 1 AP at SPD 6 does not cover it
        State.units.e.position = { 10, 1, 0 }
        assert.are.same({}, AV.husk_left("m").open)
    end)

    it("A10 wail claimer. an enemy in its own Last Wail is removed after its action: it claims nothing", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        State.units.e.exhausted = true
        local AV = view("player1")
        assert.are.same({ AV.code("e") }, AV.husk_left("m").open, "PRECONDITION: a claimer otherwise")
        State.pending_decision =
            { type = "last_wail", unit_id = "e", player_key = "player2", context = { unit_id = "e" } }
        local hl = AV.husk_left("m")
        assert.are.same({}, hl.open)
        assert.are.same({}, hl.held)
    end)
end)

-- =========================================================================
-- fix round 2: the review's verifier boards (figures_verify2)

-- a deny_options answer: { { "M2", { { "e1" }, { "e2" } } }, { "M3", { "all" } } } -> per unit its entries
local function opts_of(rows)
    local o = { units = {}, by = {} }
    for _, row in ipairs(rows) do
        o.units[#o.units + 1] = row[1]
        o.by[row[1]] = {}
        for _, ent in ipairs(row[2]) do
            if ent == "all" then
                table.insert(o.by[row[1]], { all = true })
            else
                local s = {}
                for _, c in ipairs(ent) do
                    s[c] = true
                end
                table.insert(o.by[row[1]], { set = s })
            end
        end
    end
    return o
end

-- a Mashr carrier at 3 hp with three exhausted Raiders in claim range of where it stands
local function three_claimers()
    card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
    card_unit("e1", "player2", { 1.6, 1, 0 }, RAIDER)
    card_unit("e2", "player2", { -1.6, 1, 0 }, RAIDER)
    card_unit("e3", "player2", { 0, 1, 1.6 }, RAIDER)
    for _, k in ipairs({ "e1", "e2", "e3" }) do
        State.units[k].exhausted = true
    end
end

describe("S275 A11: a claimer that walks instead of attacking", function()
    before_each(fresh)
    after_each(teardown)

    -- a Boneclaw Raider carrier with two Farsight Ambushers 8" either side: neither claims from where it shoots
    local function ambushers(hp, with_a2)
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, hp, RELIC)
        card_unit("a1", "player2", { 8, 1, 0 }, "Farsight Ambusher")
        if with_a2 then
            card_unit("a2", "player2", { -8, 1, 0 }, "Farsight Ambusher")
        end
        card_unit("far", "player1", { -14, 1, -14 }, MASHR)
    end

    it("A11. the kill without its shots is said, and no swing is folded in at the kill % of both", function()
        -- one Ambusher alone (the kill if the other walks instead of shooting: the board is symmetric)
        ambushers(8, false)
        local alone = view("player1").exposure("m")
        local n = AgentView.pct_n(alone.now.pkill)
        assert.are.equal(36, n, "PRECONDITION: one Ambusher alone kills at 36% (figures_verify2 finding 1)")
        teardown()
        fresh()
        ambushers(8, true)
        local AV = view("player1")
        local x = AV.exposure("m")
        assert.is_true(x.now.pkill >= 0.9, "PRECONDITION: both together kill at 99%: " .. x.text)
        local e1, e2 = AV.code("a1"), AV.code("a2")
        local want = "and the husk it leaves: "
            .. e1
            .. " (instead of attacking: the kill is then 36%) or "
            .. e2
            .. " (instead of attacking: the kill is then 36%) can claim it this End Phase (+10)"
        assert.truthy(x.text:find(want, 1, true), x.text)
        -- the husk's +10 comes only with the lower kill: no swing beside the 99%
        assert.is_nil(x.text:find(": swing", 1, true), x.text)
        assert.is_table(x.husk, x.text)
        assert.is_nil(x.husk.swing)
    end)

    it("A11 bar. under 10% without its shots it does not count: no husk words", function()
        ambushers(9, false)
        local alone = view("player1").exposure("m")
        assert.is_true(alone.now.pkill < AgentView.EXPOSURE_STOP_KILL, "PRECONDITION: one alone under 10%")
        teardown()
        fresh()
        ambushers(9, true)
        local AV = view("player1")
        local x = AV.exposure("m")
        assert.is_true(x.now.pkill >= AV.EXPOSURE_STOP_KILL, "PRECONDITION: both together 10% or more: " .. x.text)
        assert.is_nil(x.text:find("husk", 1, true), x.text)
    end)

    it("A11 sure. the swing comes only with a claim that holds without the claimers walking instead", function()
        three_claimers()
        local AV = view("player1")
        stub(AV, "deny_options", function()
            return opts_of({ { "M2", { { "e2" } } }, { "M3", { { "e3" } } } })
        end)
        local e1 = AV.code("e1")
        -- e1's kill-figure plan takes it 20" off: it claims only by walking there instead (the kill then 36%);
        -- e2 and e3 claim from where they stand, and M2 and M3 can deny both
        local spent = { e1 = { plan = { via = "move", x = 20, z = 0 }, spare = true, kill = 0.36 } }
        local hl = AV.husk_left("m", nil, nil, spent)
        assert.are.same({ e1 }, hl.open, AV.json(hl))
        assert.are.same({ e1 }, hl.instead)
        assert.is_nil(hl.sure)
        assert.are.equal(
            e1 .. " (instead of attacking: the kill is then 36%) can claim it this End Phase (+10)",
            AV.husk_left_words(hl)
        )
        -- e1 shooting from where it stands: a claim at the printed kill %
        local hl2 = AV.husk_left("m", nil, nil, { e1 = { plan = { via = "now" } } })
        assert.are.same({ e1 }, hl2.open, AV.json(hl2))
        assert.is_true(hl2.sure)
        -- and with nobody walking instead, an open claim is sure
        local hl3 = AV.husk_left("m")
        assert.are.same({ e1 }, hl3.open, AV.json(hl3))
        assert.is_true(hl3.sure)
    end)
end)

describe("S275 A7b: a unit's present engagement and one more charge", function()
    before_each(fresh)
    after_each(teardown)

    -- four exhausted Raiders packed round a point (0, 0) (no free spot within 1" of a husk there); the carrier
    -- elsewhere, its husk read at that point (a Last Wail option's reading). m3 engaged with e1 now, m4 with e3 and e4.
    local function packed()
        card_unit("m", "player1", { 12, 1, 12 }, MASHR, 3, RELIC)
        card_unit("e1", "player2", { 1.4, 1, 0 }, RAIDER)
        card_unit("e2", "player2", { 0, 1, 1.4 }, RAIDER)
        card_unit("e3", "player2", { -1.4, 1, 0 }, RAIDER)
        card_unit("e4", "player2", { 0, 1, -1.4 }, RAIDER)
        for _, k in ipairs({ "e1", "e2", "e3", "e4" }) do
            State.units[k].exhausted = true
        end
        card_unit("m3", "player1", { 2.9, 1, 0.4 }, MASHR)
        card_unit("m4", "player1", { -1.7, 1, -1.7 }, MASHR)
        Engagement.update()
    end

    it("A7b. engaged with e1 and able to charge e2 still engaged with e1: both held by that one unit", function()
        -- (figures_verify2 finding 2: before, "(M1 and M2 cannot deny them all)", false)
        packed()
        assert.is_true(Engagement.is_engaged_with("m3", "e1"), "PRECONDITION: m3 holds e1 now")
        assert.is_false(Engagement.is_engaged_with("m3", "e2"), "PRECONDITION: not e2")
        assert.is_true(Engagement.is_engaged_with("m4", "e3") and Engagement.is_engaged_with("m4", "e4"))
        local AV = view("player1")
        local got = nil
        local real = AV.deny_options
        AV.deny_options = function(dn)
            got = real(dn)
            return got
        end
        local hl = AV.husk_left("m", 0, 0)
        AV.deny_options = real
        local m3, m4 = AV.code("m3"), AV.code("m4")
        assert.are.same({}, hl.open, AV.json(hl))
        assert.are.equal(4, #hl.held)
        assert.are.same({ m3, m4 }, hl.deniers)
        assert.is_true(hl.jointly)
        assert.truthy(AV.husk_left_words(hl):find(" unless " .. m3 .. " and " .. m4 .. " deny them", 1, true))
        -- m3's entries: e1 now; e1 with e2 or with e4 (a charge on e2, a move and engage on e4: each keeps e1 where it
        -- lands); its move and engage on e3 (the far side) leaves e1, so e3 alone
        local sets = {}
        for _, o in ipairs(got.by[m3]) do
            local ks = {}
            for k in pairs(o.set or {}) do
                ks[#ks + 1] = k
            end
            table.sort(ks)
            sets[#sets + 1] = table.concat(ks, "+")
        end
        table.sort(sets)
        assert.are.same({ "e1", "e1+e2", "e1+e4", "e3" }, sets, AV.json(got))
    end)
end)

describe("S275 A12: the cover search", function()
    before_each(fresh)
    after_each(teardown)

    it("A12 backtrack. the first unit tried for E1 is the one E2 needs: the search takes it back", function()
        three_claimers()
        local AV = view("player1")
        stub(AV, "deny_options", function()
            return opts_of({ { "M2", { { "e1" }, { "e2" } } }, { "M3", { { "e1" } } }, { "M4", { { "e3" } } } })
        end)
        local hl = AV.husk_left("m")
        assert.are.same({}, hl.open, AV.json(hl))
        assert.are.equal(3, #hl.held)
        assert.are.same({ "M3", "M2", "M4" }, hl.deniers)
        assert.is_true(hl.jointly)
    end)

    it("A12 forget. a branch that fails forgets what it covered: no cover, every claimer open", function()
        three_claimers()
        local AV = view("player1")
        stub(AV, "deny_options", function()
            return opts_of({ { "M2", { { "e1", "e2" }, { "e3" } } }, { "M3", { { "e1" } } } })
        end)
        local hl = AV.husk_left("m")
        assert.are.equal(3, #hl.open, AV.json(hl))
        assert.are.same({}, hl.held)
        assert.are.same({ "M2", "M3" }, hl.short)
        assert.truthy(AV.husk_left_words(hl):find("(M2 and M3 cannot deny them all)", 1, true))
    end)

    it("A12 or. a unit is named as an alternative only when its entry stops every claimer", function()
        three_claimers()
        local AV = view("player1")
        -- M3 stops e1 and e3 (e3 the last claimer read) but not e2
        stub(AV, "deny_options", function()
            return opts_of({ { "M2", { "all" } }, { "M3", { { "e1", "e3" } } }, { "M4", { "all" } } })
        end)
        local hl = AV.husk_left("m")
        assert.are.same({}, hl.open, AV.json(hl))
        assert.are.same({ "M2", "M4" }, hl.deniers)
        assert.is_nil(hl.jointly)
        assert.truthy(AV.husk_left_words(hl):find(" unless M2 or M4 denies it", 1, true), AV.husk_left_words(hl))
    end)

    it("A12 prune. more claimers than the units can stop: proved at once, never cut short", function()
        three_claimers()
        local AV = view("player1")
        -- two units, each able to stop any one of the three: no cover (a count proves it)
        stub(AV, "deny_options", function()
            return opts_of({ { "M2", { { "e1" }, { "e2" }, { "e3" } } }, { "M3", { { "e1" }, { "e2" }, { "e3" } } } })
        end)
        stub(AV, "HUSK_COVER_CAP", 1)
        local hl = AV.husk_left("m")
        assert.are.equal(3, #hl.open, AV.json(hl))
        assert.is_nil(hl.unsure)
        assert.truthy(AV.husk_left_words(hl):find("(M2 and M3 cannot deny them all)", 1, true))
    end)

    it("A12 cap. a search past its cap says it may not, never that they cannot", function()
        three_claimers()
        local AV = view("player1")
        stub(AV, "deny_options", function()
            return opts_of({ { "M2", { { "e1" }, { "e2" } } }, { "M3", { { "e1" } } }, { "M4", { { "e3" } } } })
        end)
        assert.is_true(AV.HUSK_COVER_CAP >= 1000, "PRECONDITION: a cap no real board reaches")
        stub(AV, "HUSK_COVER_CAP", 2)
        local hl = AV.husk_left("m")
        assert.are.equal(3, #hl.open, AV.json(hl))
        assert.is_true(hl.unsure)
        assert.is_nil(hl.sure)
        assert.are.equal(
            table.concat(hl.open, " or ")
                .. " can claim it this End Phase (+10) (M2 and M3 and M4 may not deny them all)",
            AV.husk_left_words(hl)
        )
    end)

    it("A12 cost. nine claimers, eight units each able to stop any one: answered at once", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        local ents = {}
        for i = 1, 9 do
            local a = (i - 1) * 2 * math.pi / 9
            card_unit("e" .. i, "player2", { 1.5 * math.cos(a), 1, 1.5 * math.sin(a) }, MASHR)
            State.units["e" .. i].exhausted = true
            ents[#ents + 1] = { "e" .. i }
        end
        local AV = view("player1")
        local rows = {}
        for k = 1, 8 do
            rows[#rows + 1] = { "M" .. (k + 1), ents }
        end
        stub(AV, "deny_options", function()
            return opts_of(rows)
        end)
        local t0 = os.clock()
        local hl = AV.husk_left("m")
        assert.are.equal(9, #hl.open, AV.json(hl))
        assert.is_nil(hl.unsure)
        assert.is_true(os.clock() - t0 < 0.2, "took " .. tostring(os.clock() - t0))
    end)
end)

describe("S275 A9b: put back, more", function()
    before_each(fresh)
    after_each(teardown)

    it("A9b landings. the kill figure's attackers put at their landings are back where they stood", function()
        l4p_s21(true, true)
        local AV = view("player1")
        local before = {}
        for id, u in pairs(State.units) do
            before[id] = { u.position[1], u.position[2], u.position[3] }
        end
        local x = AV.exposure("m5")
        assert.truthy(
            x.text:find(AV.code("e6") .. " can claim it", 1, true),
            "PRECONDITION: E6 claims where its charge lands: " .. x.text
        )
        for id, u in pairs(State.units) do
            assert.are.same(before[id], { u.position[1], u.position[2], u.position[3] }, id)
        end
    end)

    it("A9b moved. a carrier the engine moved after an abort, before the recover, is not moved back", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3, RELIC)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local AV = view("player1")
        stub(AV, "husk_reach", function()
            error("CLR")
        end)
        local real_pcall = pcall
        rawset(_G, "pcall", function(f, ...)
            return true, f(...)
        end)
        local ok = real_pcall(AV.husk_left, "m")
        rawset(_G, "pcall", real_pcall)
        assert.is_false(ok)
        assert.is_nil(State.units.m.position, "PRECONDITION: the abort left the carrier off the board")
        State.units.m.position = { 5, 1, 5 }
        AV.probe_recover()
        assert.are.same({ 5, 1, 5 }, State.units.m.position)
        assert.is_nil(State.husks.husk_av_probe)
    end)
end)
