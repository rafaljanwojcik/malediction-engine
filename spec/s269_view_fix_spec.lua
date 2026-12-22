-- S269: the fix round after the independent review of S265 / S267 (lua/agent_view.lua, lua/agent_snapshot.lua).
-- The connector's halves are in scripts/agent_bridge/tests/test_s269_*.py.
--
--   W  a Spirit defeated while still standing (Pact of Demise, Gift of Flesh: S266's second Last Wail door) is no
--      claimer, contester or attacker while its Last Wail waits; the prompt says the health it acts at; the race
--      counts what the engine will pay (Gift of Flesh: half); the snapshot rules `_last_wail_offered`.
--   Q  the quiet-window damage record is read without being changed (the connector keeps what it reported).
--   P  pile counts by the card's TRUE owner (Entrap the Mind) and a unit waiting on Last Wail counts on the table.
--   S  Spirit Master versus the unit's own attack; Fang of the Damned's free attack (0 AP; the plain profile).
--   D  "(these can come back)" only when a reuse effect of that seat could reach the pile; the hit record's game
--      epoch; the attack record keeps no result tables.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S269_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human
local GREED = "Tragedy of Greed" -- a Spirit, cost 3, hp 8
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12
local GRIZA = "Griza, Lingering Wound" -- Spirit Master 1, a Spirit
local CUSTODIAN = "Brighthold Custodian"
local LANTERN = "Umberland Lantern"
local FANG = "Fang of the Damned"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health)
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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert(ok, "fixture: equip " .. item .. ": " .. tostring(why))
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
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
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
    Combat._die_override = nil
    Combat._die_override_persist = false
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

local function ids_sorted()
    local ids = {}
    for uid in pairs(State.units) do
        ids[#ids + 1] = uid
    end
    table.sort(ids)
    return ids
end

local function has(list, x)
    for _, y in ipairs(list or {}) do
        if y == x then
            return true
        end
    end
    return false
end

---Every attacker named in a race side's `defeats` rows, and every target.
local function race_names(side)
    local by, targets = {}, {}
    for _, k in ipairs(side.defeats or {}) do
        targets[#targets + 1] = k.target
        for _, b in ipairs(k.by or {}) do
            by[#by + 1] = tostring(b):match("^(%S+)")
        end
    end
    return by, targets
end

-- =========================================================================
describe("S269 W: a Spirit defeated standing, while its Last Wail waits", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's caster `rc` far away; Red's Spirit `sp` (full health) beside Blue's Mashr `en` (1 hp); both sides one
    ---defeat from 40. Red casts `card` on `sp` (Pact of Demise also takes `en`... so `en2` stands beside it too).
    ---`at(AV, d)` runs at the last_wail prompt, the prompt set as the pending decision.
    local function standing(card, at)
        Legacies.register("player1", "Last Wail")
        State._legacy_effects.player1 = { "Ihreniv" }
        State.players.player1.legacy_card = "Ihreniv"
        card_unit("rc", "player1", { -14, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 0, 1, 0 }, GREED)
        card_unit("en", "player2", { 1.6, 1, 0 }, MASHR, 1)
        card_unit("e2", "player2", { -1.6, 1, 0 }, MASHR)
        State.players.player1.mastery = 39
        State.players.player2.mastery = 37
        activate("rc")
        local seen = {}
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                seen.last_wail = true
                State.pending_decision = d
                local AV = view("player1")
                at(AV, d)
                State.pending_decision = nil
                return { last_wail = false }
            end
            return nil
        end
        table.insert(State.players.player1.hand, card)
        State.players.player1.echo = 20
        local targets = (card == "Pact of Demise") and { "sp", "e2" } or { "sp" }
        Phases._action_spell("player1", card, targets)
        assert.is_true(seen.last_wail, "PRECONDITION: the Last Wail question")
        return seen
    end

    for _, card in ipairs({ "Gift of Flesh", "Pact of Demise" }) do
        it("W1 " .. card .. ". the standing Spirit is listed (wail) but no claimer, target or attacker", function()
            local row, by_me, tg_opp = nil, nil, nil
            standing(card, function(AV)
                assert.is_true((tonumber(State.units.sp.health) or 0) > 0, "PRECONDITION: defeated standing")
                local v = AV.view(nil, true)
                for _, u in ipairs(v.units) do
                    if u.id == AV.code("sp") then
                        row = u
                    end
                end
                local rc = v.race
                assert(rc and rc.me and rc.opp, "PRECONDITION: the view's race")
                by_me = { race_names(rc.me) }
                tg_opp = { race_names(rc.opp) }
                by_me.code = AV.code("sp")
            end)
            assert.is_table(row, "the Spirit is listed")
            assert.is_true(row.wail)
            assert.is_false(has(by_me[1], by_me.code), "not an attacker of its side")
            assert.is_false(has(tg_opp[2], by_me.code), "not a target the enemy must still defeat")
        end)
    end

    it("W2. the prompt says the health it acts at: its current health after an effect's defeat", function()
        local info = nil
        standing("Gift of Flesh", function(AV, d)
            info = AV.CHOICE_INFO.last_wail({ pk = "player1" }, d, d.context)
        end)
        assert.falsy(info:find("hp 0", 1, true), info)
        assert.falsy(info:find("gives it 1 health", 1, true), info)
        assert.truthy(info:find("at its current health 8", 1, true), info)
    end)

    it("W2 control. a damage kill: it acts at 1 health", function()
        Legacies.register("player1", "Last Wail")
        State._legacy_effects.player1 = { "Ihreniv" }
        card_unit("s", "player1", { 1.6, 1, 0 }, GREED, 1)
        card_unit("e", "player2", { 0, 1, 0 }, RAIDER)
        activate("e")
        local info = nil
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                local AV = view("player1")
                info = AV.CHOICE_INFO.last_wail({ pk = "player1" }, d, d.context)
                return { last_wail = false }
            end
            return nil
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        Actions.perform_attack("e", "s", "melee", function() end)
        assert.is_string(info, "PRECONDITION: the question")
        assert.truthy(info:find("defeated by damage", 1, true), info)
        assert.truthy(info:find("acts at 1 health", 1, true), info)
    end)

    it("W3. the race counts what the engine pays: half for Gift of Flesh, all for Pact of Demise", function()
        local got = {}
        for _, card in ipairs({ "Gift of Flesh", "Pact of Demise" }) do
            fresh()
            standing(card, function(AV)
                local rc = AV.race("player1", ids_sorted(), {})
                got[card] = rc.opp.mastery
            end)
            teardown()
        end
        fresh()
        local full = Combat.defeat_mastery(GREED)
        assert.are.equal(37 + math.floor(full / 2), got["Gift of Flesh"])
        assert.are.equal(37 + full, got["Pact of Demise"])
    end)

    it("W4. a capture during the offer rules `_last_wail_offered` (both doors)", function()
        for _, door in ipairs({ "standing", "lethal" }) do
            fresh()
            dofile("lua/agent_snapshot.lua")
            local unruled = nil
            local function check()
                AgentSnapshot.unruled = {}
                AgentSnapshot.capture({ seat = "player2" })
                unruled = AgentSnapshot.unruled
            end
            if door == "standing" then
                standing("Gift of Flesh", function()
                    assert.is_true(State.units.sp._last_wail_offered == true, "PRECONDITION: the mark is set")
                    check()
                end)
            else
                Legacies.register("player1", "Last Wail")
                card_unit("s", "player1", { 1.6, 1, 0 }, GREED, 1)
                card_unit("e", "player2", { 0, 1, 0 }, RAIDER)
                activate("e")
                State._decision_auto_resolver = function(d)
                    if d.type == "last_wail" then
                        assert.is_true(State.units.s._last_wail_offered == true, "PRECONDITION: the mark is set")
                        State.pending_decision = d
                        check()
                        State.pending_decision = nil
                        return { last_wail = false }
                    end
                    return nil
                end
                Combat._die_override = 15
                Combat._die_override_persist = true
                Actions.perform_attack("e", "s", "melee", function() end)
            end
            assert.is_table(unruled, "PRECONDITION: captured (" .. door .. ")")
            assert.are.same({}, unruled, door)
            teardown()
        end
        fresh()
    end)
end)

-- =========================================================================
describe("S269 Q: the quiet-window damage record is read, never moved", function()
    before_each(fresh)
    after_each(teardown)

    it("Q1. the same rows on every read; Fang's own 3 named as the bearer's own Fang attack's cost", function()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER)
        equip("k", FANG)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("k")
        local AV = view("player1")
        AV.attack_watch_ensure()
        Combat._die_override = 15
        Combat._die_override_persist = true
        local res = nil
        Actions.use_fang("k", "e", "melee", function(r)
            res = r
        end)
        assert.is_table(res, "PRECONDITION: Fang resolved")
        local rows = AV.quiet_carriers_hit("player1")
        assert.is_true(#rows >= 1, AV.json(rows))
        assert.are.equal(AV.code("k"), rows[1].unit)
        assert.are.equal(3, rows[1].amount)
        assert.are.same(rows, AV.quiet_carriers_hit("player1"), "a pure read")
        assert.is_table(AV._hits)
        assert.is_nil(AV._hits.seen, "no read mark in the shipped record")
    end)

    it("Q2. a hit of the last game is not this game's", function()
        card_unit("k", "player1", { 0, 1, 0 }, CUSTODIAN)
        equip("k", FANG)
        local AV = view("player1")
        AV.attack_watch_ensure()
        Combat.apply_damage("k", 2, { source = "spell" })
        assert.are.equal(1, #AV.quiet_carriers_hit("player1"))
        State._game_epoch = (State._game_epoch or 0) + 1
        assert.are.same({}, AV.quiet_carriers_hit("player1"))
    end)
end)

-- =========================================================================
describe("S269 P: pile counts by the card's true owner", function()
    before_each(fresh)
    after_each(teardown)

    local function griza_list()
        local f = assert(io.open("data/card_effect_tags.json", "r"))
        local text = f:read("a")
        f:close()
        local deck = Game.Intent.json_decode(text).decks.griza
        local names = {}
        for name in pairs(deck) do
            names[#names + 1] = name
        end
        table.sort(names)
        local out = {}
        for _, name in ipairs(names) do
            local cd = CARD_DB[name]
            if cd and cd.card_type ~= "seeker" and cd.card_type ~= "legacy" then
                for _ = 1, deck[name] do
                    out[#out + 1] = name
                end
            end
        end
        return out
    end

    local function listed(list, name)
        local n = 0
        for _, c in ipairs(list) do
            n = n + ((c == name) and 1 or 0)
        end
        return n
    end

    it("P1. an entrapped unit is its true owner's printed copy: no 'beyond the list' for its controller", function()
        State.players.player1.standard_list = griza_list()
        State.players.player2.standard_list = { RAIDER, RAIDER, MASHR }
        local n = listed(State.players.player1.standard_list, GREED)
        assert.is_true(n >= 1, "PRECONDITION: Griza's list holds Tragedy of Greed")
        card_unit("g", "player1", { 0, 1, 0 }, GREED)
        -- Entrap the Mind's shape (effects/legacies.lua): control to the caster, the true owner kept
        State.units.g.owner = "player2"
        State.units.g._entrapped_true_owner = "player1"
        local AV = view("player2")
        assert.are.equal(n - 1, AV.copies_left("player1", GREED), "the true owner's copies still to come")
        local p = AV.enemy_piles("player2")
        for _, c in ipairs(p.cards) do
            if c.card == GREED then
                assert.are.equal(n - 1, c.left)
            end
        end
        local q = AV.enemy_piles("player1")
        for _, o in ipairs(q.over) do
            assert.are_not.equal(GREED, o.card, "not seen beyond the controller's printed list")
        end
    end)

    it("P2. a unit waiting on its Last Wail is still on the table", function()
        State.players.player1.standard_list = griza_list()
        local n = listed(State.players.player1.standard_list, GREED)
        card_unit("g", "player1", { 0, 1, 0 }, GREED, 0)
        State.pending_decision = {
            type = "last_wail",
            player_key = "player1",
            context = { unit_id = "g", card_name = GREED, ap = 2 },
        }
        local AV = view("player2")
        assert.are.equal(n - 1, AV.copies_left("player1", GREED))
    end)
end)

-- =========================================================================
describe("S269 S: Spirit Master against the unit's own attack; Fang of the Damned", function()
    before_each(fresh)
    after_each(teardown)

    local function griza(gpos, cpos, epos)
        card_unit("g", "player1", gpos, GRIZA)
        card_unit("c", "player1", cpos, CUSTODIAN)
        equip("c", LANTERN)
        card_unit("e", "player2", epos, RAIDER)
        activate("g")
        State.current_activation.ap_remaining = 2
    end

    it("S1. her own attack is as good (2 attacks now either way): her own plan, no 'through' tag", function()
        griza({ 0, 1, 0 }, { 3.2, 1, 0 }, { 1.6, 1, 0 })
        assert.is_true(APSkills.spirit_master_pair_check("g", "c", "e").valid, "PRECONDITION: a legal pair")
        local AV = view("player1")
        local own = AV._own_attack_plan("g", "e")
        assert.are.equal("now", own.via, "PRECONDITION: she attacks now")
        local p = AV._attack_plan("g", "e")
        assert.is_nil(p.skill)
        assert.is_nil(p.through)
        assert.are.equal("", AV.plan_short(p))
    end)

    it("S2. her own attack needs a move or a charge: Spirit Master's two attacks now win", function()
        griza({ 0, 1, 0 }, { 4, 1, 0 }, { 5.6, 1, 0 })
        assert.is_true(APSkills.spirit_master_pair_check("g", "c", "e").valid, "PRECONDITION: a legal pair")
        local AV = view("player1")
        local own = AV._own_attack_plan("g", "e")
        assert.is_table(own, "PRECONDITION: an own plan exists")
        assert.are_not.equal("now", own.via)
        local p = AV._attack_plan("g", "e")
        assert.are.equal("Spirit Master", p.skill)
        assert.are.equal(AV.code("c"), p.through)
        assert.are.equal(2, p.n)
        assert.is_nil(p.fang)
    end)

    it("S3. Fang at 0 AP: its free attack is still a plan (one attack, from where it stands)", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", FANG)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("a")
        State.current_activation.ap_remaining = 0
        local AV = view("player1")
        local p = AV._attack_plan("a", "e")
        assert.is_table(p, "Fang's free attack needs no AP")
        assert.are.equal(1, p.n)
        assert.is_true(p.fang)
        assert.are.equal("now", p.via)
        -- used: none
        State.current_activation.fang_used = true
        AV._rc = {}
        assert.is_nil(AV._attack_plan("a", "e"))
    end)

    it("S4. Fang's swing is the plain attack profile at the plan's spot, not the charge's", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", FANG)
        card_unit("e", "player2", { 5, 1, 0 }, RAIDER)
        -- Brutal Charge (a Legacy skill: +POW on a charge's attack, Bot.attack_profile's charging read)
        State._legacy_effects.player1 = { "Brutal Charge" }
        activate("a")
        -- S278 (faults7 #4): the Raider's Dash spent (an open free move now takes a move and two attacks over the
        -- charge this test reads)
        State.current_activation.dash_used = true
        local AV = view("player1")
        local p = AV._attack_plan("a", "e")
        assert.are.equal("charge", p.via, "PRECONDITION: the plan is a charge")
        assert.is_true(p.fang)
        Bot.eval_reset()
        local chg = AV.profile_at("a", "e", p)
        Bot.eval_reset()
        local plain = AV.profile_at("a", "e", { via = "move", kind = "melee", x = p.x, z = p.z })
        Bot.eval_reset()
        assert.are_not.same({ chg.p, chg.dmg }, { plain.p, plain.dmg }, "PRECONDITION: the two profiles differ")
        local sw = AV.plan_swings("a", "e", p)
        assert.are.equal(p.n, #sw)
        assert.are.same({ plain.p, plain.dmg }, { sw[#sw].p, sw[#sw].dmg }, "the Fang swing")
        assert.are.same({ chg.p, chg.dmg }, { sw[1].p, sw[1].dmg }, "the charge's swing")
    end)
end)

-- =========================================================================
describe("S269 D: discard claims and the shipped records", function()
    before_each(fresh)
    after_each(teardown)

    it("D1. 'can come back' only with a reuse effect of that seat that reads its own discard", function()
        State.players.player2.standard_list = { RAIDER, RAIDER, MASHR, "Twin Flames" }
        State.players.player2.discard = { "Twin Flames" }
        local AV = view("player1")
        local t0 = AV.enemy_deck_list().text
        assert.truthy(t0:find("IN ITS DISCARD 1: 1x Twin Flames", 1, true), t0)
        assert.falsy(t0:find("can come back", 1, true), t0)
        -- Polinore's Legacy (Runefold Gauntlet: Runefold Acquisition, a spell from its own discard)
        State.players.player2.legacy_card = "Runefold Gauntlet"
        local t1 = AV.enemy_deck_list().text
        assert.truthy(
            t1:find("IN ITS DISCARD 1 (these can come back by Runefold Acquisition): 1x Twin Flames", 1, true),
            t1
        )
    end)

    it("D1b. a reuse effect that reads only YOUR discard makes no claim about its own pile", function()
        State.players.player2.standard_list = { RAIDER, MASHR, "Twin Flames", "Spell Plunder" }
        State.players.player2.discard = { "Twin Flames" }
        State.players.player1.discard = { "Twin Flames" }
        local AV = view("player1")
        local t0 = AV.enemy_deck_list().text
        assert.truthy(t0:find("DISCARD REUSE: Spell Plunder", 1, true), "PRECONDITION: " .. t0)
        assert.truthy(t0:find("IN ITS DISCARD 1: 1x Twin Flames", 1, true), t0)
        assert.falsy(t0:find("can come back", 1, true), t0)
    end)

    it(
        "D3. a row's Last Wail state: false while the offer waits, true while it acts, nil for any other unit",
        function()
            card_unit("u", "player1", { 0, 1, 0 }, GREED)
            local AV = view("player1")
            assert.is_nil(AV.wail_acting("u"))
            State.pending_decision = { type = "last_wail", player_key = "player1", context = { unit_id = "u" } }
            assert.is_false(AV.wail_acting("u"))
            local row = nil
            for _, r in ipairs(AV.view(nil, true).units) do
                if r.id == AV.code("u") then
                    row = r
                end
            end
            assert.is_false(row.wail_acting, "sent as false, not left out")
            assert.truthy(AV.json(row):find('"wail_acting":false', 1, true), AV.json(row))
            State.pending_decision = nil
        end
    )

    it("D2. the attack record ships no result tables; one attack still counts once", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("c")
        local AV = view("player1")
        AV.attack_watch_ensure()
        Combat._die_override = 15
        Combat._die_override_persist = true
        Actions.perform_attack("c", "e", "melee", function() end)
        local rec = AV.attack_record()
        assert.are.equal(1, rec.n.player1)
        for k, v in pairs(rec) do
            if type(v) == "table" then
                for kk in pairs(v) do
                    assert.are_not.equal("table", type(kk), "a table key in J.atk." .. tostring(k))
                end
            end
        end
    end)
end)

-- =========================================================================
describe("S269 L: a unit waiting on its Last Wail is no later threat; its row shows its true health", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's Spirit `sp` (full health, 8) beside Blue's `en` and `e2`, defeated standing by Red's own Gift of Flesh;
    ---`at(d)` at the Last Wail question (the pending decision), `acting(d)` at its granted action's prompt when
    ---`accept`.
    local function gift(accept, at, acting)
        Legacies.register("player1", "Last Wail")
        State._legacy_effects.player1 = { "Ihreniv" }
        State.players.player1.legacy_card = "Ihreniv"
        card_unit("rc", "player1", { -14, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 0, 1, 0 }, GREED)
        card_unit("en", "player2", { 1.6, 1, 0 }, MASHR)
        card_unit("e2", "player2", { -1.6, 1, 0 }, MASHR)
        card_unit("r2", "player1", { 0, 1, 2.6 }, MASHR)
        activate("rc")
        local seen = {}
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                seen.wail = true
                State.pending_decision = d
                if at then
                    at(d)
                end
                State.pending_decision = nil
                return { last_wail = accept }
            end
            if d.player_key == "player1" and d.type:find("granted") then
                seen.granted = true
                if acting then
                    acting(d)
                end
                return "end_granted"
            end
            return nil
        end
        State.players.player1.hand = { "Gift of Flesh" }
        Phases._action_spell("player1", "Gift of Flesh", { "sp" })
        assert.is_true(seen.wail, "PRECONDITION: the question")
        return seen
    end

    it("L1. acting through it after a standing defeat: the row shows its health (8), marked defeated", function()
        local row = nil
        local seen = gift(true, nil, function()
            local AV = view("player1")
            for _, u in ipairs(AV.view(nil, true).units) do
                if u.id == AV.code("sp") then
                    row = u
                end
            end
        end)
        assert.is_true(seen.granted, "PRECONDITION: it acts")
        assert.is_table(row)
        assert.is_true(row.wail)
        assert.is_true(row.wail_acting)
        assert.are.equal(8, row.hp)
    end)

    it(
        "L2. for the enemy it is a threat for ONE action (Last Wail), never a later attacker, engager or target",
        function()
            local t, ex, fh, reach, kp, code, later = nil, nil, nil, nil, nil, nil, nil
            gift(false, function()
                local AV = view("player2")
                code = AV.code("sp")
                t = tostring((AV.threats() or {}).text)
                local okx, x = pcall(AV.exposure, "en")
                ex = okx and type(x) == "table" and tostring(x.text) or ""
                -- a landing engaged with both `sp` and Red's `r2`: only r2 gives a later free hit
                fh = AV.free_hitters_at("en", { 0, 1.1, 1.3 })
                assert(has(fh, AV.code("r2")), "PRECONDITION: the landing is engaged: " .. table.concat(fh, ","))
                reach = AV.reach("en", true)
                kp = AV._kill_plan("sp")
                later = AV.later_ids_sorted()
            end)
            -- the threats: named as an attacker of its one action, and only so
            assert.truthy(t:find(code .. " melee", 1, true), t)
            for line in t:gmatch("[^\n]+") do
                if line:find(code, 1, true) then
                    assert.truthy(line:find("may act once (Last Wail", 1, true), line)
                end
            end
            assert.falsy(ex:find(code, 1, true), ex)
            assert.is_false(has(fh, code), table.concat(fh, ","))
            for _, x in ipairs(reach) do
                assert.are_not.equal(code, x.id)
            end
            assert.is_string(kp.error, "no kill plan for a unit already defeated")
            assert.is_false(has(later, "sp"), "no later turn")
            assert.is_true(has(later, "r2"))
        end
    )

    it("L4. its own seat, while it acts: its one attack is in the kill plan and the best shots", function()
        local kp, shots, code = nil, nil, nil
        gift(true, nil, function()
            local AV = view("player1")
            code = AV.code("sp")
            kp = AV._kill_plan("en")
            AV._rc = {}
            local pl = AV._attack_plan("sp", "en")
            assert(pl and pl.n == 1, "Last Wail is ONE action: one attack, got " .. tostring(pl and pl.n))
            local v = AV.view(nil, true)
            shots = AV.json(v.me.best_shots or {})
        end)
        assert.is_table(kp)
        local txt = tostring(kp.text)
        assert.truthy(txt:find(code, 1, true), txt)
        assert.truthy(shots:find(code, 1, true), shots)
    end)

    it(
        "L3. Gift of Flesh on a relic carrier: the engine's carrier penalty stated where a damage defeat's is",
        function()
            card_unit("rc", "player1", { -14, 1, 0 }, MASHR)
            card_unit("k", "player1", { 0, 1, 0 }, CUSTODIAN)
            equip("k", FANG)
            card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
            State.players.player1.mastery = 15
            activate("rc")
            State.players.player1.hand = { "Gift of Flesh" }
            local AV = view("player1")
            local w = (AV.area_warnings("player1") or {})["Gift of Flesh"] or {}
            local txt = tostring(w[AV.code("k")])
            assert.truthy(txt:find("RELIC CARRIER", 1, true), txt)
            assert.truthy(txt:find("costs you 10 mastery (15 -> 5)", 1, true), txt)
            assert.truthy(txt:find("leaves a husk", 1, true), txt)
            assert.is_nil(w[AV.code("rc")], "a unit with no relic: nothing to warn of")
            -- the engine agrees: cast it
            State._decision_auto_resolver = nil
            Phases._action_spell("player1", "Gift of Flesh", { "k" })
            assert.are.equal(5, State.players.player1.mastery, "PRECONDITION: the engine's penalty")
        end
    )
end)
