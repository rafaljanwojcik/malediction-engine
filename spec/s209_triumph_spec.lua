-- S209 (Nar'Tak stage 14): Triumph Over Weakness (Spell Channel, Unique, 3).
--
--   "Defeat an ally you own. You may deploy another unit that costs up to its cost plus 3 in its place without
--   spending echo. The deployed unit equips any attachments the defeated unit had."
--
-- Builder's rulings (docs/decisions.md, Nar'Tak stage 14):
--   (6)  the ally is one the caster OWNS (an Entrapped enemy is no such ally); the caster's Seeker may be chosen (S224
--        fix round, owner's ruling: a defeated Seeker returns to its Seeker zone and the opponent gains its cost --
--        the earlier "never the Seeker" rested on the false premise that it ends the game);
--   (7)  the defeat is a real defeat (Combat.process_defeat's async arm: on_unit_defeated fires, the opponent gains
--        mastery equal to its cost); a cancelled spell defeats nothing;
--   (8)  the replacement is a UNIT card from the caster's HAND, printed cost <= the defeated unit's printed cost + 3
--        (another copy of the same name is allowed); an optional slot ("none" = no deploy); re-checked at resolution;
--   (9)  deployed on the defeated unit's centre, else the nearest legal point within 1" (Convoke Fallen's rule), else
--        not deployed (the card stays in hand); it arrives as Spells._deploy_unit deploys it (refreshed);
--   (10) every attachment moves (a relic too); one the new unit cannot carry goes where a defeat sends it;
--   (11) the ACTIVE unit defeated: its activation ends and is handed off; the new unit does not inherit it.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local TRIUMPH = "Triumph Over Weakness"
local RAIDER = "Boneclaw Raider" -- elite, 6 echo
local MASHR = "Mashr" -- basic, 2 echo, Convoke Fallen
local SHAMAN = "Spirit Shaman" -- basic, 4 echo
local KNIGHT = "Knight of Astaris" -- basic, 5 echo
local CORPSE = "Stitched Corpse" -- basic, 2 echo, Clumsy
local HUNTER = "Striga Hunter" -- Spellbreaker 1
local VORENDAL = "Vorendal, the Dreadheart" -- a Seeker
local AMULET = "Amulet of Vigor" -- item, basic, Max Health 3
local AEGIS = "Guardian's Aegis" -- relic
local HEAL = "Healing Light"

local said, takes, docks, real

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._action_mode = nil
    Actions._saved_activation = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.set_bot_driving(false)
    State.players.player1.deck = { HEAL, HEAL, HEAL }
    State.players.player2.deck = { HEAL, HEAL, HEAL }
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said, takes, docks = {}, {}, {}
    real = {
        print = _G.printToAll,
        take = Bridge.take_card_to_deployed_area,
        slot = Bridge.move_card_to_attachment_slot,
        relic = Bridge.attach_relic_to_unit,
    }
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    Bridge.take_card_to_deployed_area = function(pk, name, source, cb)
        takes[#takes + 1] = { pk = pk, name = name, source = source }
        cb(true, "g_card_" .. #takes)
    end
    Bridge.move_card_to_attachment_slot = function(uid, guid, slot)
        docks[#docks + 1] = { kind = "item", uid = uid, guid = guid, slot = slot }
    end
    Bridge.attach_relic_to_unit = function(guid, uid)
        docks[#docks + 1] = { kind = "relic", uid = uid, guid = guid }
        if State.units[uid] then
            State.units[uid].relic_card_guid = guid
        end
    end
end)

after_each(function()
    _G.printToAll = real.print
    Bridge.take_card_to_deployed_area = real.take
    Bridge.move_card_to_attachment_slot = real.slot
    Bridge.attach_relic_to_unit = real.relic
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.set_bot_driving(false)
    Flow._record = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function card_unit(id, owner, pos, card_name, health, radius)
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
        base_radius = radius or 0.75,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function cast(pk, targets)
    local got = {}
    Spells.play_spell(pk, TRIUMPH, targets, function(r)
        got[#got + 1] = r
    end)
    return got
end

local function units_named(pk, name)
    local out = {}
    for uid, u in pairs(State.units) do
        if u.owner == pk and u.card_name == name then
            out[#out + 1] = uid
        end
    end
    table.sort(out)
    return out
end

local function def()
    return Spells.DEFINITIONS[TRIUMPH]
end

---The card_name slot's offer for ally `ally_id`: the walk's own enumeration filtered by the slot's card_filter.
local function offer(ally_id)
    local slot = def().target_slots[2]
    local out = {}
    local seen = {}
    for _, name in ipairs(State.players.player1.hand) do
        if not seen[name] and slot.card_filter(CARD_DB[name], name, { ally_id }, {}, "player1") then
            seen[name] = true
            out[#out + 1] = name
        end
    end
    table.sort(out)
    return out
end

---Red's active Raider "a" at the origin, Red's Mashr "m" at (10, 10), Blue's Raider "e" far away. Red holds Triumph,
---Spirit Shaman (4), Knight of Astaris (5), a Raider (6) and the Seeker card; 10 echo.
local function board(opts)
    opts = opts or {}
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("m", "player1", opts.m_pos or { 10, 1, 10 }, opts.m_card or MASHR, nil, opts.m_radius)
    card_unit("e", "player2", { 25, 1, 25 }, RAIDER)
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.players.player1.mastery = 0
    State.players.player2.mastery = 0
    State.players.player1.hand = opts.hand or { TRIUMPH, SHAMAN, KNIGHT, RAIDER, VORENDAL }
    State.players.player1.discard = {}
    for _, a in ipairs(opts.kit or {}) do
        assert(EffectRegistry.equip_attachment("m", a.name, a.guid, { reason = "play" }), "fixture: equip " .. a.name)
    end
    if not opts.no_activate then
        activate("a")
    end
end

-- =========================================================================
describe("S209 TW1 -- the definition and the target slots", function()
    it(
        "a channel, unique, 3 echo; slot 1 an owned ally (the Seeker too); slot 2 an optional card from the hand",
        function()
            local d = def()
            assert.is_table(d)
            assert.are.equal("channel", d.spell_type)
            assert.are.equal(3, d.echo_cost)
            assert.are.equal(CARD_DB[TRIUMPH].echo_cost, d.echo_cost)
            assert.are.equal("unique", CARD_DB[TRIUMPH].rank)
            assert.are.equal("triumph_over_weakness", d.effect)
            local s1, s2 = d.target_slots[1], d.target_slots[2]
            assert.are.equal("unit", s1.kind)
            assert.are.equal("owned_allies", s1.filter)
            assert.is_nil(s1.card_type_exclude, "S224 fix round: the Seeker may be chosen")
            assert.are.equal("card_name", s2.kind)
            assert.are.equal("hand", s2.source)
            assert.are.equal("caster", s2.source_owner)
            assert.is_true(s2.optional)
            assert.is_true(s2.decline_skips)
            assert.are.equal("", s2.skip_value)
            assert.is_true(Spells.ANCHOR_TARGET_EFFECTS.triumph_over_weakness)
            assert.is_nil(MysticReverberation.CLASS[TRIUMPH], "a UNIQUE spell: no Reverberation row")
        end
    )

    it(
        "the cap: a unit card costing up to the ally's cost + 3; another copy allowed; never a Seeker, never a spell",
        function()
            board()
            assert.are.same({ KNIGHT, SHAMAN }, offer("m"), "Mashr (2): up to 5")
            assert.are.same({ RAIDER, KNIGHT, SHAMAN }, offer("a"), "Raider (6): up to 9, a second Raider allowed")
            assert.are.same({}, offer(nil), "no ally: nothing")
        end
    )

    it("slot 1 lists owned allies only: not the enemy, not an Entrapped enemy; the Seeker is listed", function()
        board()
        card_unit("s", "player1", { -10, 1, -10 }, VORENDAL)
        card_unit("ent", "player1", { -12, 1, 12 }, MASHR)
        State.units.ent._entrapped_true_owner = "player2"
        local ids = {}
        for _, t in
            ipairs(Phases._get_valid_spell_targets("player1", {
                target_filter = def().target_slots[1].filter,
                card_type_exclude = def().target_slots[1].card_type_exclude,
            }))
        do
            ids[#ids + 1] = t.unit_id
        end
        table.sort(ids)
        assert.are.same({ "a", "m", "s" }, ids)
    end)
end)

-- =========================================================================
describe("S209 TW2 -- the resolution", function()
    it("defeats the ally (mastery to the opponent), deploys the hand card free on its centre, refreshed", function()
        board()
        local defeated = {}
        Events.on("on_unit_defeated", function(p)
            defeated[#defeated + 1] = p.unit_id
        end, { source_id = "spec:s209:defeated" })
        local got = cast("player1", { "m", SHAMAN })
        assert.are.equal(1, #got, chat())
        assert.is_nil(State.units.m)
        assert.are.same({ "m" }, defeated, "on_unit_defeated fired: a real defeat")
        assert.are.equal(2, State.players.player2.mastery, "the opponent gains Mashr's cost")
        local ids = units_named("player1", SHAMAN)
        assert.are.equal(1, #ids)
        local u = State.units[ids[1]]
        local x, _, z = Movement.xyz(u.position)
        assert.are.equal(10, x)
        assert.are.equal(10, z)
        assert.is_falsy(u.exhausted, "deployed as Spells._deploy_unit deploys (refreshed)")
        assert.are.equal(7, State.players.player1.echo, "3 for the spell, nothing for the deploy")
        assert.are.equal(0, count(State.players.player1.hand, SHAMAN), "the card left the hand")
        assert.are.equal(1, count(State.players.player1.discard, MASHR))
        assert.are.equal(1, count(State.players.player1.discard, TRIUMPH))
        -- the physical mirror: the card came from the HAND
        assert.are.equal(1, #takes)
        assert.are.equal(SHAMAN, takes[1].name)
        assert.are.equal("hand", takes[1].source)
        assert.is_truthy(chat():find("[Triumph Over Weakness] Mashr is replaced by Spirit Shaman", 1, true), chat())
    end)

    it("none chosen (''): the ally is defeated, nothing deployed, nothing taken", function()
        board()
        cast("player1", { "m", "" })
        assert.is_nil(State.units.m)
        assert.are.equal(0, #units_named("player1", SHAMAN))
        assert.are.equal(0, #takes)
        assert.are.equal(2, State.players.player2.mastery)
    end)

    it("re-checked at resolution: a card over the cap, a Seeker, a card not in hand -- defeat only", function()
        for _, bad in ipairs({ RAIDER, VORENDAL, CORPSE }) do
            reset_all()
            said, takes = {}, {}
            board()
            local before = #units_named("player1", bad)
            cast("player1", { "m", bad })
            assert.is_nil(State.units.m, bad)
            assert.are.equal(before, #units_named("player1", bad), bad)
            assert.are.equal(0, #takes, bad)
            assert.is_truthy(chat():find("is not deployed", 1, true), chat())
            if bad == CORPSE then
                assert.is_truthy(chat():find("it is not in your hand", 1, true), chat())
            end
        end
        -- control: a legal card is deployed
        reset_all()
        board()
        cast("player1", { "m", KNIGHT })
        assert.are.equal(1, #units_named("player1", KNIGHT))
    end)

    it("refused: an enemy, an Entrapped enemy -- nothing defeated, no mastery", function()
        board()
        card_unit("ent", "player1", { -12, 1, 12 }, MASHR)
        State.units.ent._entrapped_true_owner = "player2"
        for _, id in ipairs({ "e", "ent" }) do
            cast("player1", { id, SHAMAN })
            assert.is_table(State.units[id], id)
        end
        assert.are.equal(0, State.players.player2.mastery)
        assert.are.equal(0, #units_named("player1", SHAMAN))
    end)

    it(
        "the Seeker (S224 fix round): defeated, back to its Seeker zone, its cost as mastery; the unit takes its place",
        function()
            board()
            card_unit("s", "player1", { -10, 1, -10 }, VORENDAL)
            assert(EffectRegistry.equip_attachment("s", AMULET, "g_amulet", { reason = "play" }), "fixture: equip")
            State.players.player1.seeker_zone = {}
            local got = cast("player1", { "s", KNIGHT })
            assert.are.equal(1, #got, chat())
            assert.is_nil(State.units.s)
            assert.are.equal(1, count(State.players.player1.seeker_zone, VORENDAL), "to its Seeker zone")
            assert.are.equal(0, count(State.players.player1.discard, VORENDAL))
            assert.are.equal(Combat.defeat_mastery(VORENDAL), State.players.player2.mastery)
            local nid = units_named("player1", KNIGHT)[1]
            assert.is_not_nil(nid, chat())
            local x, _, z = Movement.xyz(State.units[nid].position)
            assert.are.equal(-10, x)
            assert.are.equal(-10, z)
            assert.are.same({ AMULET }, State.units[nid].attachments, "the Seeker's kit moves")
        end
    )

    it("the resolver re-checks the ally (the slot was answered earlier): Entrapped, being defeated", function()
        local resolve = Spells._resolvers["triumph_over_weakness"]
        local d = Spells.DEFINITIONS[TRIUMPH]
        for _, case in ipairs({ "entrapped", "defeating" }) do
            reset_all()
            said = {}
            board()
            local id = "m"
            if case == "entrapped" then
                State.units.m._entrapped_true_owner = "player2"
            else
                State.units.m._defeating = true
            end
            resolve(d, { id, SHAMAN }, "player1", function() end)
            assert.is_table(State.units[id], case)
            assert.are.equal(0, State.players.player2.mastery, case)
            assert.is_truthy(chat():find("nothing is defeated", 1, true), case .. ": " .. chat())
        end
        -- control: the same call on the owned Mashr defeats it
        reset_all()
        board()
        resolve(d, { "m", SHAMAN }, "player1", function() end)
        assert.is_nil(State.units.m)
    end)

    it("a deploy that fails puts the card back in the hand (the defeat stands)", function()
        board()
        local real_deploy = Spells._deploy_unit
        Spells._deploy_unit = function()
            return nil
        end
        local ok, err = pcall(cast, "player1", { "m", SHAMAN })
        Spells._deploy_unit = real_deploy
        assert(ok, err)
        assert.is_nil(State.units.m)
        assert.are.equal(1, count(State.players.player1.hand, SHAMAN), chat())
        assert.is_truthy(chat():find("is not deployed (deploy_failed)", 1, true), chat())
    end)

    it(
        "the kit moves, the relic too; the physical cards dock at the new unit (the bridge calls Convoke uses)",
        function()
            board({ kit = { { name = AMULET, guid = "g_amulet" }, { name = AEGIS, guid = "g_aegis" } } })
            cast("player1", { "m", SHAMAN })
            local nid = units_named("player1", SHAMAN)[1]
            local u = State.units[nid]
            assert.are.same({ AMULET, AEGIS }, u.attachments)
            assert.are.equal(Bridge._map_card_stats(CARD_DB[SHAMAN]).hp + 3, u.max_health)
            assert.are.same({
                { kind = "item", uid = nid, guid = "g_amulet", slot = 1 },
                { kind = "relic", uid = nid, guid = "g_aegis" },
            }, docks)
            assert.are.equal(0, count(State.players.player1.discard, AMULET), "the Amulet is not discarded")
            assert.are.equal(0, State.players.player1.mastery, "the relic moved: no relic-loss penalty")
        end
    )

    it("a kit the new unit cannot carry (a Clumsy Stitched Corpse) goes where a defeat sends it", function()
        board({
            hand = { TRIUMPH, CORPSE },
            kit = { { name = AMULET, guid = "g_amulet" } },
        })
        cast("player1", { "m", CORPSE })
        local nid = units_named("player1", CORPSE)[1]
        assert.is_not_nil(nid, chat())
        assert.are.same({}, State.units[nid].attachments)
        assert.are.equal(1, count(State.players.player1.discard, AMULET), "the Amulet went to the discard")
    end)

    it("a blocked centre: the nearest point within 1 inch; no room: not deployed, the card stays in hand", function()
        board()
        -- Blue's Raider almost on Mashr's centre: the Shaman cannot stand there
        card_unit("b", "player2", { 10, 1, 11.2 }, RAIDER)
        cast("player1", { "m", SHAMAN })
        local nid = units_named("player1", SHAMAN)[1]
        assert.is_not_nil(nid, chat())
        local x, _, z = Movement.xyz(State.units[nid].position)
        assert.is_true(math.abs(x - 10) + math.abs(z - 10) > 0, "moved off the centre")
        -- no room at all (Convoke's P8 corner): Mashr's 0.5" base at (14.4, 14.4), a Raider at (13.2, 13.2) -- any
        -- 0.75" base within 1" hangs off the edge or overlaps the Raider
        reset_all()
        said, takes = {}, {}
        board({ m_pos = { 14.4, 1, 14.4 }, m_radius = 0.5 })
        card_unit("b", "player2", { 13.2, 1, 13.2 }, RAIDER)
        cast("player1", { "m", SHAMAN })
        assert.is_nil(State.units.m)
        assert.are.equal(0, #units_named("player1", SHAMAN))
        assert.are.equal(1, count(State.players.player1.hand, SHAMAN), "the card stays in hand")
        assert.are.equal(0, #takes)
        assert.is_truthy(chat():find("there is no room for Spirit Shaman", 1, true), chat())
    end)

    it("the ACTIVE unit: its activation ends and is handed off; the new unit is not active", function()
        board()
        local handed = {}
        local real_h = Phases._handoff_if_activation_ended
        Phases._handoff_if_activation_ended = function(pk, o)
            if not State.current_activation then
                handed[#handed + 1] = pk
            end
            return real_h(pk, o)
        end
        local ok, err = pcall(Phases._action_spell, "player1", TRIUMPH, { "a", KNIGHT })
        Phases._handoff_if_activation_ended = real_h
        assert(ok, err)
        assert.is_nil(State.units.a)
        assert.is_nil(State.current_activation)
        assert.is_true(#handed >= 1, "handed off: " .. chat())
        local nid = units_named("player1", KNIGHT)[1]
        assert.is_not_nil(nid)
        assert.are.equal(6, State.players.player2.mastery)
    end)

    it(
        "a Mashr replaced by Triumph: its Convoke Fallen is not offered (the place is taken); control: none chosen",
        function()
            board()
            State.players.player1.deck = { "Dead-at-Arms" }
            cast("player1", { "m", SHAMAN })
            assert.is_nil(State.pending_decision, "no convoke_fallen offer")
            assert.are.equal(1, #units_named("player1", SHAMAN))
            assert.are.equal(0, #units_named("player1", "Dead-at-Arms"))
            assert.are.equal(1, count(State.players.player1.deck, "Dead-at-Arms"), "the deck was not searched")
            assert.is_truthy(chat():find("Convoke Fallen is not offered", 1, true), chat())
            -- control: no replacement chosen -- Convoke Fallen is offered as for any defeat
            reset_all()
            board()
            State.players.player1.deck = { "Dead-at-Arms" }
            cast("player1", { "m", "" })
            local d = State.pending_decision
            assert.are.equal("convoke_fallen", d and d.type, chat())
            State.resolve_decision({ card_name = "Dead-at-Arms" })
            assert.are.equal(1, #units_named("player1", "Dead-at-Arms"))
        end
    )
end)

-- =========================================================================
describe("S209 TW-F4 -- Convoke Fallen when Triumph's replacement cannot take the place (review fix F4)", function()
    local DEAD = "Dead-at-Arms" -- a Fallen basic: Mashr's Convoke Fallen may fetch it

    it("the replacement's card is gone by the defeat: Convoke Fallen is offered and deploys", function()
        board()
        State.players.player1.deck = { DEAD }
        -- an earlier defeat trigger takes the Shaman out of the hand (the resolver had seeded it)
        Events.on("on_unit_defeated", function(p)
            if p.unit_id == "m" then
                local hand = State.players.player1.hand
                for i = #hand, 1, -1 do
                    if hand[i] == SHAMAN then
                        table.remove(hand, i)
                    end
                end
            end
        end, { source_id = "spec:s209:take_shaman", priority = 1 })
        cast("player1", { "m", SHAMAN })
        local d = State.pending_decision
        assert.are.equal("convoke_fallen", d and d.type, chat())
        State.resolve_decision({ card_name = DEAD })
        assert.is_nil(State.units.m)
        assert.are.equal(0, #units_named("player1", SHAMAN))
        assert.are.equal(1, #units_named("player1", DEAD), chat())
        assert.is_truthy(chat():find("Spirit Shaman is not deployed (gone)", 1, true), chat())
        assert.is_truthy(chat():find("[Convoke Fallen] Mashr is replaced by Dead-at-Arms", 1, true), chat())
        assert.is_falsy(chat():find("Convoke Fallen is not offered", 1, true), chat())
    end)

    it("no room: Convoke Fallen is offered; nothing deploys and both say so", function()
        board({ m_pos = { 14.4, 1, 14.4 }, m_radius = 0.5 })
        card_unit("b", "player2", { 13.2, 1, 13.2 }, RAIDER)
        State.players.player1.deck = { DEAD, HEAL }
        cast("player1", { "m", SHAMAN })
        local d = State.pending_decision
        assert.are.equal("convoke_fallen", d and d.type, chat())
        State.resolve_decision({ card_name = DEAD })
        assert.is_nil(State.units.m)
        assert.are.equal(0, #units_named("player1", SHAMAN))
        assert.are.equal(0, #units_named("player1", DEAD))
        assert.are.equal(1, count(State.players.player1.hand, SHAMAN), "the Shaman stays in hand")
        assert.are.equal(1, count(State.players.player1.deck, DEAD), "Dead-at-Arms stays in the deck")
        assert.is_truthy(chat():find("there is no room for Spirit Shaman", 1, true), chat())
        assert.is_truthy(chat():find("[Convoke Fallen] there is no room for Dead-at-Arms", 1, true), chat())
    end)

    -- Review fix F7: the shared helper's "deploy_failed" (moved by the S209 refactor): the card goes back to the
    -- deck's bottom and the searched deck is shuffled (CF-e), nothing deploys.
    it("Convoke's deploy fails: the card goes back to the deck and the deck is shuffled", function()
        board()
        State.players.player1.deck = { DEAD, HEAL }
        cast("player1", { "m", "" })
        assert.are.equal("convoke_fallen", State.pending_decision and State.pending_decision.type, chat())
        local shuffled = {}
        local real_shuffle, real_deploy = Phases.shuffle_deck_if_synced, Spells._deploy_unit
        Phases.shuffle_deck_if_synced = function(pk, why)
            shuffled[#shuffled + 1] = pk .. ": " .. tostring(why)
        end
        Spells._deploy_unit = function()
            return nil
        end
        local ok, err = pcall(State.resolve_decision, { card_name = DEAD })
        Phases.shuffle_deck_if_synced, Spells._deploy_unit = real_shuffle, real_deploy
        assert(ok, err)
        assert.is_nil(State.units.m)
        assert.are.equal(0, #units_named("player1", DEAD))
        assert.are.equal(1, count(State.players.player1.deck, DEAD), "back in the deck")
        assert.are.equal(DEAD, State.players.player1.deck[#State.players.player1.deck], "on the bottom")
        assert.are.same({ "player1: [Convoke Fallen] the deck was searched" }, shuffled)
    end)

    it(
        "read again when the offer is raised: an earlier trigger made room -- Triumph takes the place, no offer",
        function()
            board({ m_pos = { 14.4, 1, 14.4 }, m_radius = 0.5 })
            card_unit("b", "player2", { 13.2, 1, 13.2 }, RAIDER)
            State.players.player1.deck = { DEAD, HEAL }
            -- a trigger drained before Convoke's offer moves the blocker away (as a push would)
            Events.on("on_unit_defeated", function(p)
                if p.unit_id == "m" and type(p.continuations) == "table" then
                    table.insert(p.continuations, 1, function(done)
                        State.units.b.position = { 0, 1, 20 }
                        done()
                    end)
                end
            end, { source_id = "spec:s209:make_room", priority = 1 })
            cast("player1", { "m", SHAMAN })
            assert.is_nil(State.pending_decision, "no convoke_fallen offer: " .. chat())
            assert.are.equal(1, #units_named("player1", SHAMAN), chat())
            assert.are.equal(1, count(State.players.player1.deck, DEAD), "the deck was not searched")
            assert.is_truthy(chat():find("Convoke Fallen is not offered", 1, true), chat())
        end
    )
end)

-- =========================================================================
describe("S209 TW-F0 -- what Triumph discards (review fix F0: In'Gor's 10 -> 9 echo seen live)", function()
    local SCENTHOUND = "Hunter's Scenthound" -- basic, 2 echo, Clumsy
    local PUMMELER = "Anga Pummeler" -- basic, 4 echo
    local BOAR = "Cursehost Boar" -- a unit card: Chaotic Impulse discards it from the deck top

    local function spy()
        local seen = {}
        Events.on("on_card_discarded", function(d)
            seen[#seen + 1] = tostring(d.card_name) .. "/" .. tostring(d.source)
        end, { source_id = "spec:s209:discards", priority = 1 })
        return seen
    end

    it("Triumph's own steps discard nothing: Cursed Resolve alone, 10 -> 7 (only the spell's pile entry)", function()
        board({ m_card = SCENTHOUND, hand = { TRIUMPH, PUMMELER } })
        State.players.player1.deck = { BOAR, HEAL }
        Legacies.register("player1", "Cursed Resolve")
        local seen = spy()
        cast("player1", { "m", PUMMELER })
        assert.are.equal(1, #units_named("player1", PUMMELER), chat())
        -- the played spell reaches the pile (source spell_played: not a discard); the defeated unit's card and the
        -- deployed hand card fire no discard at all
        assert.are.same({ TRIUMPH .. "/spell_played" }, seen)
        assert.are.equal(7, State.players.player1.echo)
    end)

    it(
        "the live 9: Effigy of Chaos -- Chaotic Impulse discards the revealed unit card, Cursed Resolve pays 2",
        function()
            board({ m_card = SCENTHOUND, hand = { TRIUMPH, PUMMELER } })
            State.players.player1.deck = { BOAR, HEAL }
            Legacies.register("player1", "Cursed Resolve")
            Legacies.register("player1", "Chaotic Impulse")
            local seen = spy()
            cast("player1", { "m", PUMMELER })
            assert.are.same({ BOAR .. "/chaotic_impulse", TRIUMPH .. "/spell_played" }, seen)
            assert.are.equal(9, State.players.player1.echo, "10 - 3 + 2: an effect-ordered discard (S160 W1)")
            assert.are.same({ HEAL }, State.players.player1.deck, "the Boar left the deck top")
        end
    )
end)

-- =========================================================================
describe("S209 TW-F2 -- the asynchronous resolver: a defeat trigger's prompt holds the cast", function()
    local INGOR = "In'Gor, the Spiritbound" -- Death's Whisper: a unit defeated within 6"

    it(
        "Death's Whisper pauses the defeat: the spell stays in flight until the defeat and the replacement finish",
        function()
            board()
            card_unit("ig", "player1", { 13, 1, 10 }, INGOR)
            Legacies.register("player1", "Death's Whisper")
            local order = {}
            Events.on("on_spell_resolved", function(p)
                if p.card_name == TRIUMPH then
                    order[#order + 1] = "resolved:" .. tostring(#units_named("player1", SHAMAN))
                end
            end, { source_id = "spec:s209:resolved" })
            local got = cast("player1", { "m", SHAMAN })
            local d = State.pending_decision
            assert.are.equal("deaths_whisper", d and d.type, chat())
            assert.are.equal(0, #got, "the cast has not finished")
            assert.are.same({}, order, "on_spell_resolved waits")
            assert.is_table(State.units.m, "the defeat is paused")
            assert.are.equal(0, #units_named("player1", SHAMAN), "the replacement waits for the defeat")
            assert.are.equal(0, count(State.players.player1.discard, TRIUMPH), "the card is still resolving")
            State.resolve_decision({ place = "top" })
            assert.are.equal(1, #got, chat())
            assert.is_nil(State.units.m)
            assert.are.same({ "resolved:1" }, order, "resolved once, after the replacement was deployed")
            assert.are.equal(1, count(State.players.player1.discard, TRIUMPH))
        end
    )
end)

-- =========================================================================
describe("S209 TW3 -- reactions, the ban, reload", function()
    it("Spellbreaker cancels it: nothing defeated, the card stays in hand (control: declined, the defeat)", function()
        local function run(answer)
            reset_all()
            board({ no_activate = true })
            card_unit("h", "player2", { 0, 1, 6 }, HUNTER)
            activate("a")
            Combat._die_override = 15
            Combat._die_override_persist = true
            State._decision_auto_resolver = function(d)
                if d.type == "ability_choice" and d.context and d.context.source == "Spellbreaker" then
                    if answer == "decline" then
                        return "decline"
                    end
                    return d.context.options[1].key
                end
                return nil
            end
            local got = cast("player1", { "m", SHAMAN })
            State._decision_auto_resolver = nil
            return got
        end
        local got = run("shoot")
        assert.is_true(got[1] and got[1].cancelled == true, chat())
        assert.is_table(State.units.m, "nothing defeated")
        assert.are.equal(0, State.players.player2.mastery)
        assert.are.equal(1, count(State.players.player1.hand, SHAMAN))
        run("decline")
        assert.is_nil(State.units.m)
    end)

    it("Speak no Evil's ban: not castable (control: castable before)", function()
        board()
        assert.is_true(Spells.can_play_spell("player1", TRIUMPH).valid)
        State.current_activation.speak_no_evil = { unit_id = "a", by = "player2" }
        assert.are.equal(Spells.SPEAK_NO_EVIL_REASON, Spells.can_play_spell("player1", TRIUMPH).reason)
    end)

    it(
        "a reload at a defeat trigger's prompt mid-defeat: defeated, the replacement stays in hand, and it says so",
        function()
            local store, n = {}, 0
            local function deep(v)
                if type(v) ~= "table" then
                    return v
                end
                local out = {}
                for k, x in pairs(v) do
                    out[k] = deep(x)
                end
                return out
            end
            _G.JSON.encode = function(v)
                n = n + 1
                store["S209TMJSON#" .. n] = deep(v)
                return "S209TMJSON#" .. n
            end
            _G.JSON.decode = function(s)
                return deep(store[s])
            end
            board()
            State.players.player1.color = "Red"
            card_unit("ig", "player1", { 13, 1, 10 }, "In'Gor, the Spiritbound")
            Legacies.register("player1", "Death's Whisper")
            cast("player1", { "m", SHAMAN })
            assert.are.equal("deaths_whisper", State.pending_decision and State.pending_decision.type, chat())
            local saved = onSave()
            Flow._record = nil
            Events.restore(PRISTINE_EVENTS)
            EffectRegistry.reset()
            State.init()
            said = {}
            onLoad(saved)
            assert.is_nil(State.units.m, "the defeat was finished by the reload")
            assert.are.equal(0, #units_named("player1", SHAMAN), "nothing deployed")
            assert.are.equal(1, count(State.players.player1.hand, SHAMAN), "the replacement stays in hand")
            assert.are.equal(1, count(State.players.player1.discard, TRIUMPH))
            assert.are.equal(7, State.players.player1.echo)
            assert.is_truthy(
                chat():find(
                    "Reloaded: Red's Triumph Over Weakness was caught mid-defeat by the reload: Mashr is defeated, but "
                        .. "Spirit Shaman is not deployed and stays in the hand; the spell does not finish",
                    1,
                    true
                ),
                chat()
            )
        end
    )

    it("a reload at the replacement prompt (the walk): nothing paid, nothing defeated, the hand intact", function()
        local store, n = {}, 0
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local out = {}
            for k, x in pairs(v) do
                out[k] = deep(x)
            end
            return out
        end
        _G.JSON.encode = function(v)
            n = n + 1
            store["S209TJSON#" .. n] = deep(v)
            return "S209TJSON#" .. n
        end
        _G.JSON.decode = function(s)
            return deep(store[s])
        end
        board()
        Phases._action_spell("player1", TRIUMPH, nil)
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        State.resolve_decision({ target_id = "m" })
        local d = State.pending_decision
        assert.are.equal("action_select_spell_slot_card_name", d and d.type)
        local offered = {}
        for _, o in ipairs(d.context.options or {}) do
            offered[#offered + 1] = type(o) == "table" and o.value or o
        end
        table.sort(offered)
        assert.are.same({ KNIGHT, SHAMAN }, offered, "the walk offers the cap's cards only")
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        assert.is_table(State.units.m, "nothing defeated")
        assert.are.equal(10, State.players.player1.echo, "nothing paid")
        assert.are.equal(1, count(State.players.player1.hand, TRIUMPH))
        assert.are.equal(1, count(State.players.player1.hand, SHAMAN))
        assert.are.equal(0, State.players.player2.mastery)
    end)
end)

-- =========================================================================
-- S224 second fix pass (F-A): the hand card Triumph plays is not shipped to the opponent in the counters' window.
describe("S209 TW-FA -- the hand card never rides the counters' window", function()
    it("the opponent's swift_reaction holds the units only; the hand card still reaches the resolution", function()
        board()
        State.players.player2.hand = { "Neutralizing Ward" }
        cast("player1", { "m", SHAMAN })
        local d = State.pending_decision
        assert.are.equal("swift_reaction", d and d.type, chat())
        assert.are.equal("player2", d.player_key)
        assert.is_nil(
            d.context.trigger_context.targets,
            "S289 (December 2026 FAQ pp27-29): no targets in the counter window"
        )
        State.resolve_decision("decline")
        assert.is_nil(State.units.m, chat())
        assert.are.equal(1, #units_named("player1", SHAMAN), chat())
    end)
end)
