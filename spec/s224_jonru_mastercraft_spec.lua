-- S224 (Mad Jonru stage 12): Jonru's Mastercraft in lua/effects/jonru_spells.lua -- docs/dev/jonru_deck_plan.md row 12;
-- docs/decisions.md, "Mad Jonru deck stages 11-12".
--
--   Jonru's Mastercraft (channel, unique, 3): "Choose an ally you own and any number of other allies you own within 3
--   inches of it. Defeat those allies and search your deck for a unit that costs up to the total cost of the allies
--   defeated this way. If you do, play it without spending echo and deploy it in the first chosen unit's place
--   equipped with any attachments that unit had. Shuffle your deck."
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local MC = "Jonru's Mastercraft"
local COLLECTOR = "Jonru's Collector" -- basic, 3, Undertaker, Echoing
local LEECH = "Corpseleech" -- basic, 2
local ATROCITY = "Preserved Atrocity" -- elite, 6, Drained
local GRAFTER = "Chimer Fleshgrafter" -- elite, 5
local RAIDER = "Boneclaw Raider" -- elite, 6
local JONRU = "Mad Jonru, Starving Maw" -- the Seeker
local AMULET = "Amulet of Vigor" -- item, Max Health 3
local NEUTRAL = "Neutralizing Ward"

local said, takes, docks, real, shuffles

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
    Legacies.reset()
    APSkills.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 10
        State.players[pk].mastery = 0
    end
    Bot._levels = {}
    Bot._cast_plan = nil
    State.set_bot_driving(false)
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said, takes, docks, shuffles = {}, {}, {}, 0
    real = {
        print = _G.printToAll,
        take = Bridge.take_card_to_deployed_area,
        slot = Bridge.move_card_to_attachment_slot,
        relic = Bridge.attach_relic_to_unit,
        shuffle = Phases._shuffle_deck,
        prompt = Phases._prompt_action,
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
    end
    Phases._shuffle_deck = function(pk)
        shuffles = shuffles + 1
        return real.shuffle(pk)
    end
end)

after_each(function()
    _G.printToAll = real.print
    Bridge.take_card_to_deployed_area = real.take
    Bridge.move_card_to_attachment_slot = real.slot
    Bridge.attach_relic_to_unit = real.relic
    Phases._shuffle_deck = real.shuffle
    Phases._prompt_action = real.prompt
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.bot_players = {}
    State.set_bot_driving(false)
    Actions._saved_activation = nil
    Flow._record = nil
    Bot._levels = {}
    Bot._cast_plan = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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
        base_radius = 0.75,
    })
    EffectRegistry.register_unit_skills(id)
    return id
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

local function ptype()
    local d = State.pending_decision
    return d and d.type, d and d.player_key
end

local function offered()
    local ctx = (State.pending_decision or {}).context or {}
    local out = {}
    for _, t in ipairs(ctx.valid_targets or {}) do
        out[#out + 1] = type(t) == "table" and (t.unit_id or t.target_id) or t
    end
    for _, o in ipairs(ctx.options or {}) do
        out[#out + 1] = type(o) == "table" and (o.value or o.key) or o
    end
    table.sort(out)
    return out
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

---Red's active Raider "a" far off; Red's Collectors "c1" and "c2" 2" apart; Red's Corpseleech "far" 15" away; Red's
---Seeker "j" beside c1 (opts.seeker); Blue's Raider "e" far off. Red's deck: Atrocity (6), Grafter (5), Leech (2).
local function board(opts)
    opts = opts or {}
    card_unit("a", "player1", { -12, 1, -12 }, RAIDER)
    card_unit("c1", "player1", { 0, 1, 0 }, COLLECTOR)
    card_unit("c2", "player1", { 2.5, 1, 0 }, COLLECTOR)
    card_unit("far", "player1", { 15, 1, 0 }, LEECH)
    if opts.seeker then
        card_unit("j", "player1", { 0, 1, 2.5 }, JONRU)
    end
    card_unit("e", "player2", { 25, 1, 25 }, RAIDER)
    State.players.player1.hand = { MC }
    State.players.player1.deck = opts.deck or { ATROCITY, GRAFTER, LEECH }
    for _, a in ipairs(opts.kit or {}) do
        assert(EffectRegistry.equip_attachment("c1", a.name, a.guid, { reason = "play" }), "fixture: equip " .. a.name)
    end
    activate(opts.active or "a")
end

---Cast through the seat's door: first ally, "more"/"alone", the others, the deck pick.
local function cast(first, others, pick)
    Phases._action_spell("player1", MC, nil)
    assert.are.equal("action_select_spell_target", ptype(), chat())
    State.resolve_decision({ target_id = first })
    if ptype() == "action_select_spell_slot_mode" then
        State.resolve_decision({ card_name = (others and #others > 0) and "more" or "alone" })
    end
    if others and #others > 0 then
        assert.are.equal("action_select_spell_target", ptype(), chat())
        State.resolve_decision({ targets = others })
    end
    if ptype() == "action_select_spell_slot_card_name" then
        if pick then
            State.resolve_decision({ card_name = pick })
        else
            State.resolve_decision("decline")
        end
    end
    if ptype() == "swift_reaction" then
        State.resolve_decision("decline")
    end
end

-- =========================================================================
describe("S224 M0 -- the card", function()
    it("M0a. a supported unique channel of 3; four slots; an anchor", function()
        local c = CARD_DB[MC]
        assert.is_table(c)
        assert.are.equal("channel", c.card_type)
        assert.are.equal("unique", c.rank)
        assert.are.equal(3, c.echo_cost)
        local d = Spells.DEFINITIONS[MC]
        assert.are.equal("channel", d.spell_type)
        assert.are.equal(3, d.echo_cost)
        assert.are.equal(4, #d.target_slots)
        assert.is_nil(d.target_slots[1].card_type_exclude, "S224 fix round: the Seeker may be the first ally")
        assert.are.equal("deck", d.target_slots[4].source)
        assert.is_true(Spells.ANCHOR_TARGET_EFFECTS.jonru_mastercraft)
        assert.is_table(CARD_SPAWN_DB[MC])
    end)
end)

-- =========================================================================
describe("S224 M1 -- choose, defeat, search, deploy", function()
    it(
        "M1a. two Collectors (3 + 3) for an Atrocity: real defeats, mastery, Echoing, the deploy, the shuffle",
        function()
            board()
            Phases._action_spell("player1", MC, nil)
            assert.are.same({ "a", "c1", "c2", "far" }, offered(), "owned allies, not the enemy")
            State.resolve_decision({ target_id = "c1" })
            assert.are.equal("action_select_spell_slot_mode", ptype(), chat())
            State.resolve_decision({ card_name = "more" })
            assert.are.equal("action_select_spell_target", ptype(), chat())
            assert.are.same({ "c2" }, offered(), 'only allies within 3" of the first')
            State.resolve_decision({ targets = { "c2" } })
            assert.are.equal("action_select_spell_slot_card_name", ptype(), chat())
            assert.are.same({ GRAFTER, LEECH, ATROCITY }, offered(), "units costing up to 6")
            State.resolve_decision({ card_name = ATROCITY })
            if ptype() == "swift_reaction" then
                State.resolve_decision("decline")
            end
            assert.is_nil(State.units.c1, "defeated")
            assert.is_nil(State.units.c2, "defeated")
            assert.are.equal(6, State.players.player2.mastery, "the opponent gains 3 + 3")
            local atro = units_named("player1", ATROCITY)
            assert.are.equal(1, #atro, chat())
            local u = State.units[atro[1]]
            assert.are.equal(0, u.position[1])
            assert.is_true(u.exhausted == true, "Drained: the Atrocity arrives exhausted")
            assert.are.equal(0, count(State.players.player1.deck, ATROCITY))
            assert.are.equal(2, #State.players.player1.deck)
            assert.is_true(shuffles >= 1, "the deck is shuffled")
            assert.are.equal(7 + 2 + 2, State.players.player1.echo, "3 paid; Echoing +2 per Collector defeated")
            assert.are.equal(1, count(State.players.player1.discard, MC))
            assert.is_truthy(chat():find("is replaced by " .. ATROCITY, 1, true), chat())
            local log = table.concat(GameLog.lines(), " | ")
            assert.is_truthy(log:find("defeats " .. COLLECTOR, 1, true), log)
        end
    )

    it("M1b. one ally alone: the cap is its cost (3); a costlier unit is not offered", function()
        board()
        cast("c1", nil, LEECH)
        assert.is_nil(State.units.c1)
        assert.is_table(State.units.c2, "only the first ally")
        assert.are.equal(3, State.players.player2.mastery)
        assert.are.equal(1, #units_named("player1", LEECH) - 1, "a new Corpseleech beside 'far'")
    end)

    it("M1c. no other ally within 3 inches: the 'more' question is skipped", function()
        board()
        Phases._action_spell("player1", MC, nil)
        State.resolve_decision({ target_id = "far" })
        assert.are.equal("action_select_spell_slot_card_name", ptype(), chat())
        assert.are.same({ LEECH }, offered(), "cost 2: Corpseleech only")
    end)

    it("M1d. the search finds nothing (declined): the allies are still defeated and the deck is shuffled", function()
        board()
        cast("c1", { "c2" }, nil)
        assert.is_nil(State.units.c1)
        assert.is_nil(State.units.c2)
        assert.are.equal(6, State.players.player2.mastery)
        assert.are.equal(0, #units_named("player1", ATROCITY))
        assert.are.equal(3, #State.players.player1.deck)
        assert.is_true(shuffles >= 1, "always shuffled")
    end)

    it("M1e. the Seeker may be the first ally and one of the others (the printed text; S224 fix round)", function()
        board({ seeker = true })
        Phases._action_spell("player1", MC, nil)
        local first = offered()
        assert.are.equal(1, count(first, "j"), "the first ally may be the Seeker")
        State.resolve_decision({ target_id = "c1" })
        State.resolve_decision({ card_name = "more" })
        assert.are.same({ "c2", "j" }, offered())
    end)

    it("M1f. the first ally's item moves to the new unit", function()
        board({ kit = { { name = AMULET, guid = "g_amulet" } } })
        cast("c1", { "c2" }, GRAFTER)
        local g = units_named("player1", GRAFTER)
        assert.are.equal(1, #g, chat())
        local atts = State.units[g[1]].attachments or {}
        assert.are.equal(1, count(atts, AMULET), "equipped with the first ally's attachment")
        assert.is_falsy(State.units[g[1]].exhausted, "not Drained: refreshed")
    end)

    it("M1g. no room in the first ally's place: nothing deployed, the card stays in the deck, shuffled", function()
        board()
        -- Blue's Raider squats on c1's centre neighbourhood so no point within 1" is free.
        local real_pp = ConvokeFallen.place_point
        ConvokeFallen.place_point = function()
            return nil
        end
        cast("c1", { "c2" }, ATROCITY)
        ConvokeFallen.place_point = real_pp
        assert.is_nil(State.units.c1)
        assert.are.equal(0, #units_named("player1", ATROCITY))
        assert.are.equal(1, count(State.players.player1.deck, ATROCITY))
        assert.is_true(shuffles >= 1)
    end)
end)

-- =========================================================================
describe("S224 M1r -- the 3 inches", function()
    it("M1h. rim to rim: an ally 2.5 inches from c1's rim is in, one 4 inches away is not", function()
        board()
        card_unit("mid", "player1", { -5.5, 1, 0 }, LEECH) -- rim to rim 4.0 from c1
        card_unit("near", "player1", { -4, 1, 0 }, LEECH) -- rim to rim 2.5
        assert.are.same({ "c2", "near" }, JonruSpells.mastercraft_others("c1", "player1"))
    end)
end)

-- =========================================================================
describe("S224 M2 -- resolution re-checks", function()
    it("M2a. a cancelled Mastercraft defeats nothing", function()
        board()
        State.players.player2.hand = { NEUTRAL }
        Phases._action_spell("player1", MC, nil)
        State.resolve_decision({ target_id = "c1" })
        State.resolve_decision({ card_name = "more" })
        State.resolve_decision({ targets = { "c2" } })
        State.resolve_decision({ card_name = ATROCITY })
        assert.are.equal("swift_reaction", ptype(), chat())
        State.resolve_decision({ card_name = NEUTRAL })
        assert.is_table(State.units.c1)
        assert.is_table(State.units.c2)
        assert.are.equal(0, State.players.player2.mastery)
        assert.are.equal(1, count(State.players.player1.deck, ATROCITY))
    end)

    it(
        "M2b. the resolver re-reads range and cap: c2 moved away -> only c1 defeated, Atrocity (6) not deployed",
        function()
            board()
            State.units.c2.position = { 12, 1, 0 }
            local done = 0
            Spells._resolvers["jonru_mastercraft"](
                Spells.DEFINITIONS[MC],
                { "c1", "more", "c2", ATROCITY },
                "player1",
                function()
                    done = done + 1
                end
            )
            assert.are.equal(1, done)
            assert.is_nil(State.units.c1)
            assert.is_table(State.units.c2, "out of range at resolution")
            assert.are.equal(0, #units_named("player1", ATROCITY))
            assert.are.equal(1, count(State.players.player1.deck, ATROCITY))
            assert.is_truthy(chat():find("cost 3 in total", 1, true), chat())
        end
    )
end)

-- =========================================================================
describe("S224 M3 -- the active unit, and reload", function()
    it("M3a. the active unit as the first ally: its activation ends; the new unit does not inherit it", function()
        board({ active = "c1" })
        cast("c1", { "c2" }, ATROCITY)
        local atro = units_named("player1", ATROCITY)
        assert.are.equal(1, #atro)
        assert.is_true(State.current_activation == nil or State.current_activation.unit_id ~= atro[1])
    end)

    it("M3d. a reload at a defeat trigger's prompt mid-defeat: defeated, nothing deployed, and it says so", function()
        local store, n = {}, 0
        _G.JSON = _G.JSON or {}
        local real_enc, real_dec = _G.JSON.encode, _G.JSON.decode
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local o = {}
            for k, x in pairs(v) do
                o[k] = deep(x)
            end
            return o
        end
        _G.JSON.encode = function(v)
            n = n + 1
            store["k" .. n] = deep(v)
            return "k" .. n
        end
        _G.JSON.decode = function(x)
            return deep(store[x])
        end
        board()
        State.players.player1.color = "Red"
        card_unit("ig", "player1", { -3, 1, 3 }, "In'Gor, the Spiritbound")
        Legacies.register("player1", "Death's Whisper")
        cast("c1", nil, LEECH)
        -- a defeat trigger's prompt (Death's Whisper, ordered with the Collector's own defeat abilities)
        assert.is_truthy(ptype(), chat())
        assert.is_truthy(State.units.c1 and State.units.c1._defeating, "mid-defeat")
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        said = {}
        onLoad(saved)
        _G.JSON.encode, _G.JSON.decode = real_enc, real_dec
        assert.is_nil(State.units.c1, "the defeat was finished by the reload")
        assert.are.equal(1, #units_named("player1", LEECH), "nothing deployed (only 'far')")
        assert.are.equal(1, count(State.players.player1.deck, LEECH))
        assert.is_truthy(chat():find("Mastercraft was caught mid-defeat", 1, true), chat())
        assert.is_truthy(chat():find("the unit found is not deployed and stays in the deck", 1, true), chat())
        assert.is_nil(chat():find(LEECH, 1, true), "the deck pick is never named (F3): " .. chat())
    end)

    it("M3b. the reload notice names the seat and the ally, never the unit found in the deck (F3)", function()
        local u = { card_name = COLLECTOR, _mastercraft_in_flight = { by = "player1", replacement = ATROCITY } }
        JonruSpells.reload_settle_notice(u)
        local want = "Reloaded: " .. GameLog.seat("player1") .. "'s Jonru's Mastercraft was caught mid-defeat"
        assert.is_truthy(chat():find(want, 1, true), chat())
        assert.is_truthy(chat():find(COLLECTOR .. " is defeated, but the unit found is not deployed", 1, true), chat())
        assert.is_nil(chat():find(ATROCITY, 1, true), chat())
        said = {}
        JonruSpells.reload_settle_notice({ card_name = COLLECTOR, _mastercraft_in_flight = { by = "player2" } })
        assert.is_truthy(chat():find("Reloaded: " .. GameLog.seat("player2") .. "'s", 1, true), chat())
    end)
    it("M3c. a reload at the deck pick: nothing defeated, nothing paid, the card back in the hand", function()
        local store, n = {}, 0
        _G.JSON = _G.JSON or {}
        local real_enc, real_dec = _G.JSON.encode, _G.JSON.decode
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local o = {}
            for k, x in pairs(v) do
                o[k] = deep(x)
            end
            return o
        end
        _G.JSON.encode = function(t)
            n = n + 1
            store["k" .. n] = deep(t)
            return "k" .. n
        end
        _G.JSON.decode = function(x)
            return deep(store[x])
        end
        board()
        Phases._action_spell("player1", MC, nil)
        State.resolve_decision({ target_id = "c1" })
        State.resolve_decision({ card_name = "more" })
        State.resolve_decision({ targets = { "c2" } })
        assert.are.equal("action_select_spell_slot_card_name", ptype(), chat())
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        _G.JSON.encode, _G.JSON.decode = real_enc, real_dec
        assert.is_table(State.units.c1)
        assert.is_table(State.units.c2)
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(1, count(State.players.player1.hand, MC))
        assert.are.equal(0, State.players.player2.mastery)
    end)
end)

-- =========================================================================
describe("S224 M4 -- the bot", function()
    local function seat(pk, level)
        State.bot_players = { [pk] = true }
        State.set_bot_driving(true)
        Bot.set_level(pk, level)
    end

    local function castable(pk, uid, name)
        for _, s in ipairs(Bot.castable_spells(pk, uid)) do
            if s.card_name == name then
                return s
            end
        end
        return nil
    end

    it("M4a. excluded but planned: plan_gaps, Normal and Hard", function()
        local M7 = Bot._M7
        assert.is_string(Bot.SPELL_EXCLUDED[MC])
        assert.are.equal("plan_gaps", M7.KEYED_CASTS[MC])
        assert.is_true(M7.NORMAL_CASTS[MC])
        assert.is_function(M7.CAST_PLANS[MC])
    end)

    it("M4b. two damaged Collectors -> the Atrocity (6); Easy never; healthy allies never", function()
        board()
        State.units.c1.health = 1
        State.units.c2.health = 1
        seat("player1", "normal")
        local s = castable("player1", "a", MC)
        assert.is_table(s)
        assert.are.equal("c1", s.seeker_plan.picks[1])
        assert.are.equal("c2", s.seeker_plan.picks[3])
        assert.are.equal("more", s.seeker_plan.cards[2])
        assert.are.equal(ATROCITY, s.seeker_plan.cards[4])
        seat("player1", "hard")
        assert.is_table(castable("player1", "a", MC))
        seat("player1", "easy")
        assert.is_nil(castable("player1", "a", MC))
        seat("player1", "normal")
        State.units.c1.health = State.units.c1.max_health
        State.units.c2.health = State.units.c2.max_health
        assert.is_nil(castable("player1", "a", MC), "healthy Collectors (3) are not traded")
    end)

    it("M4c. never the Seeker as another ally; never a replacement cheaper than the total minus 1", function()
        board({ seeker = true, deck = { LEECH } })
        State.units.c1.health = 1
        State.units.c2.health = 1
        State.units.j.health = 1
        seat("player1", "normal")
        assert.is_nil(castable("player1", "a", MC), "a Corpseleech (2) for a Collector (3): wasted")
        State.players.player1.deck = { GRAFTER }
        local p = Bot.mastercraft_plan("player1")
        assert.is_table(p)
        assert.are_not.equal("j", p.picks[3], "never the Seeker")
        assert.are.equal(GRAFTER, p.cards[4])
    end)

    it("M4e. little waste: a replacement costing less than the total minus 1 is not worth the trade", function()
        board({ deck = { "Abyssal Hybrid" } }) -- 4 for two Collectors (6)
        State.units.c1.health = 1
        State.units.c2.health = 1
        seat("player1", "normal")
        local p = Bot.mastercraft_plan("player1")
        assert.is_true(p == nil or p.picks[3] == nil, "never 6 for a 4")
        State.players.player1.deck = { GRAFTER } -- 5 for 6: kept
        p = Bot.mastercraft_plan("player1")
        assert.are.equal("c2", p and p.picks[3])
    end)

    it("M4d. end to end: a Normal Red casts it through its own policy", function()
        board()
        State.units.c1.health = 1
        State.units.c2.health = 1
        seat("player1", "normal")
        local s = castable("player1", "a", MC)
        assert.is_table(s)
        Bot.recipe("spell_before", "player1", {
            card_name = MC,
            seeker_plan = s.seeker_plan,
        })()
        State._decision_auto_resolver = function(dd)
            if dd.player_key ~= "player1" then
                return "decline"
            end
            local a = Bot.decision_answers(dd)[1]
            if not a then
                return nil
            end
            if a.before then
                a.before()
            end
            return a.value
        end
        Phases._action_spell("player1", MC, nil)
        assert.is_nil(State.units.c1, chat())
        assert.is_nil(State.units.c2, chat())
        assert.are.equal(1, #units_named("player1", ATROCITY), chat())
    end)
end)

-- =========================================================================
describe("S224 M5 -- the agent view", function()
    it("M5a. the hand note: per first ally, the allies within 3 inches and the cap; the mastery warning", function()
        dofile("lua/agent_view.lua")
        local AB = AgentView
        board({ seeker = true })
        local n = AB.jonru_notes("player1")[MC]
        assert.is_truthy(n:find("mastery", 1, true), n)
        assert.is_truthy(n:find(AB.code("c1") .. " (" .. COLLECTOR .. ", cost 3) with allies", 1, true), n)
        assert.is_truthy(n:find("(all: up to " .. (3 + 3 + 10) .. ")", 1, true), n)
        assert.is_truthy(n:find(AB.code("j") .. " (" .. JONRU, 1, true), "the Seeker may be the first ally: " .. n)
        local sm = Combat.defeat_mastery(JONRU)
        assert.is_truthy(
            n:find("your Seeker returns to your Seeker zone and the opponent gains its cost (" .. sm .. ")", 1, true),
            n
        )
        -- F3: the deck pick is the caster's private information; the mode is said aloud
        local cls = AB.choice_class("action_select_spell_slot_card_name", { card_name = MC })
        assert.is_function(cls)
        assert.are.equal("searches its deck", cls({ card_name = MC }, { card_name = ATROCITY }))
        assert.are.equal("searches its deck", cls({ card_name = MC }, { card_name = "" }))
        assert.is_truthy(cls({ card_name = MC }, { card_name = "more" }):find("other allies", 1, true))
    end)
end)

-- =========================================================================
-- S224 fix round (independent review of stages 11-12): the Seeker ruling (S1), the deck pick kept secret (F3), the
-- agent seat's rows (F2) and the review's test gaps (m04, m06, m07, m15-m21, m27).
describe("S224 FX -- the fix round", function()
    local function seat(pk, level)
        State.bot_players = { [pk] = true }
        State.set_bot_driving(true)
        Bot.set_level(pk, level)
    end

    local function castable(pk, uid, name)
        for _, s in ipairs(Bot.castable_spells(pk, uid)) do
            if s.card_name == name then
                return s
            end
        end
        return nil
    end

    it("FX1. the Seeker as the first ally: back to the Seeker zone, its cost as mastery, its kit moves (S1)", function()
        board({ seeker = true, deck = { ATROCITY, GRAFTER, LEECH } })
        assert(EffectRegistry.equip_attachment("j", AMULET, "g_amulet", { reason = "play" }), "fixture: equip")
        State.players.player1.seeker_zone = {}
        Phases._action_spell("player1", MC, nil)
        State.resolve_decision({ target_id = "j" })
        if ptype() == "action_select_spell_slot_mode" then
            State.resolve_decision({ card_name = "alone" })
        end
        assert.are.equal("action_select_spell_slot_card_name", ptype(), chat())
        State.resolve_decision({ card_name = ATROCITY })
        if ptype() == "swift_reaction" then
            State.resolve_decision("decline")
        end
        assert.is_nil(State.units.j, chat())
        assert.are.equal(1, count(State.players.player1.seeker_zone, JONRU), "the Seeker card to its Seeker zone")
        assert.are.equal(0, count(State.players.player1.discard, JONRU))
        assert.are.equal(Combat.defeat_mastery(JONRU), State.players.player2.mastery, "the opponent gains its cost")
        local atro = units_named("player1", ATROCITY)
        assert.are.equal(1, #atro, chat())
        assert.are.equal(1, count(State.units[atro[1]].attachments or {}, AMULET), "the Seeker's kit moves")
    end)

    it("FX2. F3: the deck pick is named only when the unit is deployed", function()
        board()
        cast("c1", { "c2" }, ATROCITY)
        local first = chat():match("%[Jonru's Mastercraft%][^\n]*defeats[^\n]*")
        assert.is_truthy(first, chat())
        assert.is_truthy(first:find("defeats " .. COLLECTOR .. ", " .. COLLECTOR .. " and searches the deck.", 1, true))
        assert.is_nil(first:find(ATROCITY, 1, true), "not named before it is deployed: " .. first)
        assert.is_truthy(chat():find("is replaced by " .. ATROCITY, 1, true), "named once deployed")
        local log = table.concat(GameLog.lines(), " | ")
        assert.is_truthy(log:find("and searches the deck.", 1, true), log)
        assert.is_nil(log:find("searches the deck for", 1, true), log)
    end)

    it("FX3. F3: a pick that is not deployed (no room) is never named", function()
        board()
        local real_pp = ConvokeFallen.place_point
        ConvokeFallen.place_point = function()
            return nil
        end
        cast("c1", { "c2" }, ATROCITY)
        ConvokeFallen.place_point = real_pp
        assert.are.equal(1, count(State.players.player1.deck, ATROCITY))
        assert.is_nil(chat():find(ATROCITY, 1, true), chat())
        assert.is_truthy(chat():find("the unit found is not deployed and stays in the deck", 1, true), chat())
    end)

    it("FX4. m18: the first ally gone before its defeat: nothing deployed, the deck still shuffled", function()
        board()
        Events.on("on_unit_defeated", function(p)
            if p.unit_id == "c2" then
                State.units.c1 = nil
            end
        end, { source_id = "spec:s224:take_c1" })
        cast("c1", { "c2" }, ATROCITY)
        assert.is_truthy(chat():find(COLLECTOR .. " is gone -- nothing takes its place", 1, true), chat())
        assert.are.equal(0, #units_named("player1", ATROCITY))
        assert.are.equal(1, shuffles, "shuffled once")
    end)

    it("FX5. m19: the pick left the deck before the deploy: nothing deployed, the deck still shuffled", function()
        board()
        Events.on("on_unit_defeated", function(p)
            if p.unit_id == "c1" then
                local deck = State.players.player1.deck
                for i = #deck, 1, -1 do
                    if deck[i] == ATROCITY then
                        table.remove(deck, i)
                    end
                end
            end
        end, { source_id = "spec:s224:take_pick" })
        cast("c1", { "c2" }, ATROCITY)
        assert.is_truthy(chat():find("the unit found is no longer in the deck -- nothing is deployed", 1, true), chat())
        assert.are.equal(0, #units_named("player1", ATROCITY))
        assert.are.equal(1, shuffles, "shuffled once")
    end)

    it("FX6. m20: an other ally that survives its defeat does not count toward the cap", function()
        board()
        local real_pd = Combat.process_defeat
        Combat.process_defeat = function(uid, killer, done, opts)
            if uid == "c2" then
                -- the seam stubbed: c2 survives (as a defeat replaced by another effect would leave it)
                if done then
                    done()
                end
                return
            end
            return real_pd(uid, killer, done, opts)
        end
        local ok, err = pcall(cast, "c1", { "c2" }, ATROCITY)
        Combat.process_defeat = real_pd
        assert(ok, err)
        assert.is_table(State.units.c2)
        assert.are.equal(0, #units_named("player1", ATROCITY), "6 does not fit the 3 actually defeated")
        assert.is_truthy(chat():find("cost 3 in total", 1, true), chat())
    end)

    it("FX7. m21: a reload mid-defeat of an OTHER ally says so; the first ally is left standing", function()
        local store, n = {}, 0
        _G.JSON = _G.JSON or {}
        local real_enc, real_dec = _G.JSON.encode, _G.JSON.decode
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local o = {}
            for k, x in pairs(v) do
                o[k] = deep(x)
            end
            return o
        end
        _G.JSON.encode = function(v)
            n = n + 1
            store["k" .. n] = deep(v)
            return "k" .. n
        end
        _G.JSON.decode = function(x)
            return deep(store[x])
        end
        board()
        State.players.player1.color = "Red"
        card_unit("ig", "player1", { 4, 1, 3 }, "In'Gor, the Spiritbound")
        Legacies.register("player1", "Death's Whisper")
        cast("c1", { "c2" }, ATROCITY)
        assert.is_truthy(ptype(), chat())
        assert.is_truthy(State.units.c2 and State.units.c2._defeating, "c2 mid-defeat: " .. chat())
        assert.is_table(State.units.c1)
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        said = {}
        onLoad(saved)
        _G.JSON.encode, _G.JSON.decode = real_enc, real_dec
        assert.is_nil(State.units.c2)
        assert.is_table(State.units.c1, "the first ally was never reached")
        assert.is_truthy(
            chat():find("Jonru's Mastercraft was caught mid-defeat by the reload: " .. COLLECTOR, 1, true),
            chat()
        )
    end)

    it(
        "FX8. m15 / m16 / m17: an ally mid-defeat, a controlled-not-owned ally, no line of effect: not another",
        function()
            board()
            card_unit("ent", "player1", { 0, 1, 2.5 }, LEECH)
            State.units.ent._entrapped_true_owner = "player2"
            assert.are.same(
                { "c2" },
                JonruSpells.mastercraft_others("c1", "player1"),
                "the borrowed Corpseleech is out"
            )
            State.units.c2._defeating = true
            assert.are.same({}, JonruSpells.mastercraft_others("c1", "player1"), "mid-defeat")
            State.units.c2._defeating = nil
            local real_loe = Movement.units_in_loe
            Movement.units_in_loe = function()
                return false
            end
            local others = JonruSpells.mastercraft_others("c1", "player1")
            Movement.units_in_loe = real_loe
            assert.are.same({}, others, "within 3 inches but no line of effect")
            assert.are.same({ "c2" }, JonruSpells.mastercraft_others("c1", "player1"), "control")
        end
    )

    it("FX9. bots never trade their own Seeker, first or other (a fixture where only that fence stops it)", function()
        -- The Seeker's real cost (10) already fails the waste rule, which shadows the fence. The cost read is stubbed
        -- to 2 for the Seeker only, so a damaged Seeker is CHEAP and c1 (3) + it (2) = 5 fits the Grafter (5): only
        -- the explicit fence keeps it out. Control: a damaged Corpseleech (2) in the same spot is taken.
        board({ seeker = true, deck = { GRAFTER } })
        State.units.c1.health = 1
        State.units.j.health = 1
        State.units.c2.position = { 40, 1, 40 }
        local real_cost = Config.printed_echo_cost
        Config.printed_echo_cost = function(x)
            local nm = type(x) == "table" and x.name or x
            if nm == JONRU then
                return 2
            end
            return real_cost(x)
        end
        local ok, err = pcall(function()
            for _, level in ipairs({ "normal", "hard" }) do
                seat("player1", level)
                local plan = Bot.mastercraft_plan("player1")
                assert.is_true(plan == nil or (plan.picks[1] ~= "j" and plan.picks[3] ~= "j"), level)
            end
            assert.is_nil(JonruSpells.mastercraft_first_refusal("j", "player1"), "the engine allows it (S1)")
        end)
        Config.printed_echo_cost = real_cost
        assert(ok, err)
        -- control: the same spot held by a damaged Corpseleech (2): the plan takes it
        State.units.j = nil
        card_unit("l2", "player1", { 0, 1, 2.5 }, LEECH, 1)
        seat("player1", "normal")
        local plan = Bot.mastercraft_plan("player1")
        assert.is_table(plan)
        assert.is_true(plan.picks[1] == "l2" or plan.picks[3] == "l2")
    end)

    it("FX10. m06: never when the defeats' mastery would win the game for the opponent (control: one less)", function()
        board()
        State.units.c1.health = 1
        State.units.c2.health = 1
        seat("player1", "normal")
        State.players.player2.mastery = Config.MASTERY_TO_WIN - 6
        assert.is_nil(Bot.mastercraft_plan("player1"), "3 + 3 would reach the winning total")
        State.players.player2.mastery = Config.MASTERY_TO_WIN - 7
        assert.is_table(Bot.mastercraft_plan("player1"))
    end)

    it("FX11. m07: never the active unit while it has AP left (control: spent)", function()
        board({ active = "c1" })
        State.units.c1.health = 1
        State.units.c2.health = 1
        seat("player1", "normal")
        State.current_activation.ap = 2
        local p = Bot.mastercraft_plan("player1")
        assert.is_true(p == nil or (p.picks[1] ~= "c1" and p.picks[3] ~= "c1"), "c1 has AP left")
        State.current_activation.ap = 0
        p = Bot.mastercraft_plan("player1")
        assert.is_table(p)
    end)

    it("FX12. F2: the bot's own Mastercraft row is valid for the agent seat (mode words, the why)", function()
        dofile("lua/agent_view.lua")
        dofile("lua/agent_snapshot.lua")
        board()
        State.units.c1.health = 1
        State.units.c2.health = 1
        seat("player1", "normal")
        local s = castable("player1", "a", MC)
        assert.is_table(s)
        local fn = Bot.recipe("spell_before", "player1", { card_name = MC, seeker_plan = s.seeker_plan })
        local r = Bot.recipe_of(fn)
        local tag = setmetatable({ name = r.name, args = r.args }, AgentSnapshot.RECIPE_MT)
        local item = { pk = "player1", decision = { type = "action_choose_action", player_key = "player1" } }
        local ok, err = pcall(AgentView.row_from_data, item, {
            o = { label = "cast " .. MC, i = 1 },
            a = { label = "cast " .. MC, value = { action = "spell", card_name = MC }, before = tag },
        }, "player1")
        assert.is_true(ok, tostring(err))
        -- a mode word in a slot that is not a mode is refused; free text in the why is refused
        local bad = Bot.recipe_args_fit("spell_before", {
            n = 2,
            "player1",
            { card_name = MC, seeker_plan = { picks = { [1] = "c1" }, cards = { [4] = "a free text" } } },
        }, "player1")
        assert.is_false(bad)
        bad = Bot.recipe_args_fit("spell_before", {
            n = 2,
            "player1",
            { card_name = MC, seeker_plan = { picks = { [1] = "c1" }, why = "mastercraft: anything at all" } },
        }, "player1")
        assert.is_false(bad)
    end)

    it(
        "FX14. F5: the view marks the real mode prompt for core.py (mastercraft_mode); the deck pick is not marked",
        function()
            board()
            Phases._action_spell("player1", MC, nil)
            State.resolve_decision({ target_id = "c1" })
            assert.are.equal("action_select_spell_slot_mode", ptype(), chat())
            dofile("lua/agent_view.lua")
            AgentView.C.me = "player1"
            local item = { pk = "player1", kind = "decision", decision = State.pending_decision }
            AgentView.options(item)
            assert.is_true(AgentView._l.describe(item).mastercraft_mode)
            State.resolve_decision({ card_name = "more" })
            State.resolve_decision({ targets = { "c2" } })
            assert.are.equal("action_select_spell_slot_card_name", ptype(), chat())
            item = { pk = "player1", kind = "decision", decision = State.pending_decision }
            AgentView.options(item)
            assert.is_nil(AgentView._l.describe(item).mastercraft_mode)
            State.pending_decision = nil
            State._decision_queue = {}
        end
    )

    it("FX13. F2: the other deck plans' shapes (Chimer Improvement, Whispers, Body Harvest) fit too", function()
        -- The why formats as the planners write them (PP.chimer_plan, PP.chimer_quiet_plan, PP.whispers_plan,
        -- PP.harvest_plan), with real ids and cards; free text is refused.
        board()
        local function fits(name, plan)
            return (
                Bot.recipe_args_fit(
                    "spell_before",
                    { n = 2, "player1", { card_name = name, seeker_plan = plan } },
                    "player1"
                )
            )
        end
        assert.is_true(fits("Chimer Improvement", {
            picks = { [1] = "c1" },
            cards = { [2] = "Berserk" },
            why = "chimer: berserk 2 before attacking",
        }))
        assert.is_true(fits("Chimer Improvement", {
            picks = { [1] = "c1" },
            cards = { [2] = "Resistance" },
            why = "chimer: resistance 2 on c1 (p_kill 0.40)",
        }))
        assert.is_true(
            fits("Whispers from the Epitaph", { cards = { [1] = "look" }, why = "whispers: look at the top 4" })
        )
        assert.is_true(fits("Whispers from the Epitaph", {
            cards = { [1] = "reveal" },
            why = "whispers: the opponent reveals 3 of 5",
        }))
        assert.is_true(fits("Body Harvest", {
            cards = { [1] = COLLECTOR, [2] = ATROCITY },
            why = "body harvest: " .. COLLECTOR .. " for " .. ATROCITY,
        }))
        assert.is_true(
            fits(
                "Triumph Over Weakness",
                { picks = { "c1" }, cards = { [2] = GRAFTER }, why = "triumph: c1 -> " .. GRAFTER }
            )
        )
        assert.is_false(
            fits("Chimer Improvement", { picks = { [1] = "c1" }, why = "chimer: resistance 2 on nobody (p_kill 0.40)" })
        )
        assert.is_false(fits("Body Harvest", { why = "body harvest: anything for " .. ATROCITY }))
        assert.is_false(fits("Whispers from the Epitaph", { why = "whispers: look at the top lots" }))
        assert.is_false(fits("Chimer Improvement", { cards = { [2] = "Frenzy" } }), "not a mode word")
    end)
end)

-- =========================================================================
-- S224 second fix pass (the independent verifier's findings): F-A, the deck pick in the counters' window.
describe("S224 FA -- no hidden card rides the counters' window", function()
    local function occurrences(text, name)
        local n = 0
        for _ in text:gmatch((name:gsub("%p", "%%%0"))) do
            n = n + 1
        end
        return n
    end

    it("FA0. Spells.public_targets: units, positions, numbers and mode words stay; a card name does not", function()
        board()
        local pos = { x = 1, y = 1, z = 2 }
        local out = Spells.public_targets({ "c1", "more", "c2", ATROCITY, pos, 3 })
        assert.are.same({ "c1", "more", "c2", Spells.HIDDEN_CARD, pos, 3 }, out)
        assert.are.same({}, Spells.public_targets(nil))
        local list = { "c1", LEECH }
        Spells.public_targets(list)
        assert.are.same({ "c1", LEECH }, list, "a copy: the cast's own list is untouched")
    end)

    it("FA1. Mastercraft's deck pick: not in the opponent's counter decision, its capture or the frame", function()
        dofile("lua/agent_view.lua")
        dofile("lua/agent_snapshot.lua")
        board()
        State.players.player2.hand = { NEUTRAL }
        Phases._action_spell("player1", MC, nil)
        State.resolve_decision({ target_id = "c1" })
        State.resolve_decision({ card_name = "more" })
        State.resolve_decision({ targets = { "c2" } })
        State.resolve_decision({ card_name = ATROCITY })
        local t, seat = ptype()
        assert.are.equal("swift_reaction", t, chat())
        assert.are.equal("player2", seat)
        local tc = State.pending_decision.context.trigger_context
        assert.are.same({ "c1", "more", "c2", Spells.HIDDEN_CARD }, tc.targets, "the units stay, the pick does not")
        local with = occurrences(AgentSnapshot.capture({ seat = "player2" }), ATROCITY)
        local saved = State.pending_decision
        State.pending_decision = nil
        local without = occurrences(AgentSnapshot.capture({ seat = "player2" }), ATROCITY)
        State.pending_decision = saved
        assert.are.equal(without, with, "the opponent's capture names the pick no more often than with no decision")
        -- the hidden entry still reaches the spell's own resolution
        State.resolve_decision("decline")
        assert.are.equal(1, #units_named("player1", ATROCITY), chat())
    end)

    it("FA2. the reactive door: a reply to Mastercraft carries the redacted list in its frame's trigger", function()
        board()
        State.players.player2.hand = { NEUTRAL }
        local seen = nil
        local real_push = ResolutionStack.push
        ResolutionStack.push = function(frame)
            if frame and frame.source_id == NEUTRAL then
                seen = frame.context and frame.context.trigger
            end
            return real_push(frame)
        end
        local ok, err = pcall(function()
            Phases._action_spell("player1", MC, nil)
            State.resolve_decision({ target_id = "c1" })
            State.resolve_decision({ card_name = "alone" })
            State.resolve_decision({ card_name = LEECH })
            assert.are.equal("swift_reaction", ptype(), chat())
            State.resolve_decision({ card_name = NEUTRAL })
        end)
        ResolutionStack.push = real_push
        assert(ok, err)
        assert.is_table(seen, chat())
        assert.are.same({ "c1", "alone", Spells.HIDDEN_CARD }, seen.targets)
    end)
end)

-- =========================================================================
-- S224 second fix pass: F-B, the Seeker note follows the engine's ownership rule.
describe("S224 FB -- the Seeker note and an Entrapped Seeker", function()
    local INGOR = "In'Gor, the Spiritbound"

    it("FB1. an enemy Seeker the seat controls through Entrap gives no note (the engine refuses it)", function()
        dofile("lua/agent_view.lua")
        board()
        card_unit("ej", "player1", { 1, 1, 2 }, INGOR)
        State.units.ej._entrapped_true_owner = "player2"
        assert.are.equal("is not an ally you own", JonruSpells.mastercraft_first_refusal("ej", "player1"))
        assert.are.equal("", AgentView.seeker_defeat_words("player1"))
    end)

    it("FB2. both Seekers on the board: the cost is the seat's own Seeker's", function()
        dofile("lua/agent_view.lua")
        board()
        -- "aa_ej" sorts before "j": the borrowed Seeker is met first
        card_unit("aa_ej", "player1", { 1, 1, 2 }, INGOR)
        State.units.aa_ej._entrapped_true_owner = "player2"
        card_unit("j", "player1", { 0, 1, 2.5 }, JONRU)
        -- every Seeker costs 10: the read is stubbed so the two differ and the card the cost came from shows
        local real_dm = Combat.defeat_mastery
        Combat.defeat_mastery = function(name)
            return name == INGOR and 7 or real_dm(name)
        end
        local ok, w = pcall(AgentView.seeker_defeat_words, "player1")
        Combat.defeat_mastery = real_dm
        assert(ok, w)
        assert.is_truthy(w:find("gains its cost (" .. real_dm(JONRU) .. ")", 1, true), w)
    end)
end)

-- =========================================================================
-- S224 second fix pass (F-C census): every `why` the bot writes on a Nar'Tak or Mad Jonru cast plan rides the agent
-- seat's spell_before row and is accepted by AgentView.row_from_data. Real planners where the board makes them plan
-- (M7.CAST_PLANS, Bot._M7); the rest in the planners' exact formats with real ids and cards.
describe("S224 FC -- the why census through row_from_data", function()
    local STRIGA, WARANA, RITUAL = "Break the Striga", "Warana", "Ritual of the Bloodfruit"

    local function row(name, plan)
        dofile("lua/agent_view.lua")
        dofile("lua/agent_snapshot.lua")
        local fn = Bot.recipe("spell_before", "player1", { card_name = name, seeker_plan = plan })
        local r = Bot.recipe_of(fn)
        local tag = setmetatable({ name = r.name, args = r.args }, AgentSnapshot.RECIPE_MT)
        local item = { pk = "player1", decision = { type = "action_choose_action", player_key = "player1" } }
        return pcall(AgentView.row_from_data, item, {
            o = { label = "cast " .. name, i = 1 },
            a = { label = "cast " .. name, value = { action = "spell", card_name = name }, before = tag },
        }, "player1")
    end

    local function planned(name, uid)
        State.bot_players = { player1 = true }
        State.set_bot_driving(true)
        Bot.set_level("player1", "normal")
        local plan = Bot._M7.CAST_PLANS[name]("player1", uid)
        assert.is_table(plan, name .. ": the planner plans on this board")
        assert.is_string(plan.why, name)
        return plan
    end

    it("FC-N. Nar'Tak: Warana, Break the Striga, Ritual of the Bloodfruit (both whys)", function()
        board()
        card_unit("k", "player2", { -12, 1, -10.4 }, RAIDER)
        State.players.player2.discard = { "Healing Light", "Twin Flames" }
        for _, name in ipairs({ WARANA, STRIGA, RITUAL }) do
            local plan = planned(name, "a")
            local ok, err = row(name, plan)
            assert.is_true(ok, name .. " (" .. plan.why .. "): " .. tostring(err))
        end
        -- Ritual's second why: nothing in reach now, an enemy within the move-and-attack reach
        State.units.k.position = { -12, 1, -4 }
        Engagement.update()
        local plan = planned(RITUAL, "a")
        assert.is_truthy(plan.why:find("^ritual: move"), plan.why)
        local ok, err = row(RITUAL, plan)
        assert.is_true(ok, plan.why .. ": " .. tostring(err))
        -- each part checked: free text in any of them is refused
        for _, bad in ipairs({
            "warana before attacking hello",
            "ritual before attacking hello",
            "ritual: move (SPD +2) and attack hello",
            "ritual: move (SPD +9) and attack k",
            "striga X=lots on k",
            "striga X=2 on hello",
        }) do
            assert.is_false(Bot.deck_plan_why(bad), bad)
        end
        assert.is_true(Bot.deck_plan_why("striga X=2 on k"), "control")
    end)

    it("FC-J. Mad Jonru: Chimer, Body Harvest, Whispers (both), Triumph, Mastercraft (alone and pair)", function()
        board()
        card_unit("k", "player2", { -12, 1, -10.4 }, RAIDER)
        State.units.a.health = 3
        State.players.player1.discard = { LEECH, COLLECTOR, LEECH, COLLECTOR, LEECH }
        local cases = {
            { "Chimer Improvement", planned("Chimer Improvement", "a") },
            { "Whispers from the Epitaph", { cards = { [1] = "look" }, why = "whispers: look at the top 5" } },
            {
                "Whispers from the Epitaph",
                { cards = { [1] = "reveal" }, why = "whispers: the opponent reveals 3 of 5" },
            },
            {
                "Body Harvest",
                {
                    cards = { [1] = COLLECTOR, [2] = GRAFTER },
                    value = 5,
                    why = "body harvest: " .. COLLECTOR .. " for " .. GRAFTER,
                },
            },
            {
                "Triumph Over Weakness",
                { picks = { [1] = "c1" }, cards = { [2] = GRAFTER }, why = "triumph: c1 -> " .. GRAFTER },
            },
            {
                MC,
                {
                    picks = { [1] = "c1" },
                    cards = { [2] = "alone", [4] = LEECH },
                    value = 1,
                    why = "mastercraft: c1 -> " .. LEECH,
                },
            },
            {
                MC,
                {
                    picks = { [1] = "c1", [3] = "c2" },
                    cards = { [2] = "more", [4] = ATROCITY },
                    value = 1,
                    why = "mastercraft: c1 + c2 -> " .. ATROCITY,
                },
            },
        }
        -- Whispers' planner, both modes: the opponent holds cards (reveal); then it holds none (look)
        State.players.player2.hand = { LEECH, LEECH }
        cases[#cases + 1] = { "Whispers from the Epitaph", planned("Whispers from the Epitaph") }
        State.players.player2.hand = {}
        cases[#cases + 1] = { "Whispers from the Epitaph", planned("Whispers from the Epitaph") }
        for _, c in ipairs(cases) do
            local ok, err = row(c[1], c[2])
            assert.is_true(ok, c[1] .. " (" .. tostring(c[2].why) .. "): " .. tostring(err))
        end
    end)
end)

-- =========================================================================
-- S224 second fix pass: the verifier's cover gaps (M11, M12, M24, M26, M40).
describe("S224 CG -- cover gaps", function()
    it("M11. Triumph's why: free text in either part is refused (control: real parts)", function()
        board()
        assert.is_true(Bot.deck_plan_why("triumph: c1 -> " .. GRAFTER), "control")
        assert.is_false(Bot.deck_plan_why("triumph: hello -> world"))
        assert.is_false(Bot.deck_plan_why("triumph: hello -> " .. GRAFTER))
        assert.is_false(Bot.deck_plan_why("triumph: c1 -> world"))
    end)

    it("M12. Mastercraft's pair why: each of the three parts is checked", function()
        board()
        assert.is_true(Bot.deck_plan_why("mastercraft: c1 + c2 -> " .. LEECH), "control")
        assert.is_false(Bot.deck_plan_why("mastercraft: c1 + hello -> " .. LEECH))
        assert.is_false(Bot.deck_plan_why("mastercraft: hello + c1 -> " .. LEECH))
        assert.is_false(Bot.deck_plan_why("mastercraft: c1 + c2 -> world"))
    end)

    it("M24. over the cap at the deploy: the line names the cap, never the pick", function()
        board()
        local real_pd = Combat.process_defeat
        Combat.process_defeat = function(uid, killer, done, opts)
            if uid == "c2" then
                if done then
                    done()
                end
                return
            end
            return real_pd(uid, killer, done, opts)
        end
        local ok, err = pcall(cast, "c1", { "c2" }, ATROCITY)
        Combat.process_defeat = real_pd
        assert(ok, err)
        assert.is_truthy(chat():find("costs more than the allies defeated, which cost 3 in total", 1, true), chat())
        assert.is_nil(chat():find(ATROCITY, 1, true), chat())
        assert.are.equal(1, count(State.players.player1.deck, ATROCITY))
    end)

    it("M26. the deploy fails for another reason: the line names the reason, never the pick", function()
        board()
        local real_dip = ConvokeFallen.deploy_in_place
        ConvokeFallen.deploy_in_place = function()
            return nil, "no_card"
        end
        local ok, err = pcall(cast, "c1", { "c2" }, ATROCITY)
        ConvokeFallen.deploy_in_place = real_dip
        assert(ok, err)
        assert.is_truthy(chat():find("the unit found is not deployed (no_card).", 1, true), chat())
        assert.is_nil(chat():find(ATROCITY, 1, true), chat())
    end)

    it("M40. the Seeker note says the Seeker may be chosen", function()
        dofile("lua/agent_view.lua")
        board({ seeker = true })
        local w = AgentView.seeker_defeat_words("player1")
        assert.is_truthy(w:find("(your Seeker may be chosen too: ", 1, true), w)
    end)
end)
