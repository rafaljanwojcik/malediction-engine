-- S218 (Mad Jonru stage 8): the two swifts in lua/effects/jonru_spells.lua (docs/dev/jonru_deck_plan.md, row 8;
-- rulings 18, 24).
--
--   Chimer Improvement (swift, basic, 3): "Choose one: During this activation, an ally gains Resistance 2. / During
--   this activation, an ally gains Berserk 2."
--   Body Harvest (swift, basic, 2): "Banish a unit that has been defeated this activation from your discard pile. If
--   you do, you may search your deck for a unit of its rank or that shares one of its abilities. If you do, you may
--   reveal it and add it to your hand, then shuffle your deck."
--
-- Rulings: 18. Chimer Improvement is a proactive swift (the caster's menu and the opponent's quiet points); "an ally"
-- includes a unit the caster controls. 24. Body Harvest: the caster's own unit cards defeated this activation; same
-- rank or a shared printed ability name; the search shuffles; the found card is revealed.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local CHIMER = "Chimer Improvement"
local HARVEST = "Body Harvest"
local RAIDER = "Boneclaw Raider" -- elite 6; Dash, Nimble; HP 12
local PROWLER = "Duskwood Prowler" -- elite 7; Ambush, Nimble (rank and Nimble)
local GARGOYLE = "Spellbound Gargoyle" -- basic 3; Flying, Nimble (Nimble only)
local ROGARTH = "Rogarth, the Breaker" -- unique 9; Cleave, Dash, Devastate (Dash only)
local ATROCITY = "Preserved Atrocity" -- elite 6; Drained (rank only)
local LEECH = "Corpseleech" -- basic 2; Mind Drain (neither)
local HEAL = "Healing Light" -- a spell
local CAULDRON = "Malwat Cauldron"

local said
local real_print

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
    Flow._door_skipped = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = { LEECH, LEECH }
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 10
    end
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bot._levels = {}
    Bot._cast_plan = nil
    Bot._skill_plan = nil
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bot._levels = {}
    Bot._cast_plan = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local function option_values()
    local out = {}
    for _, o in ipairs((State.pending_decision.context or {}).options or {}) do
        table.insert(out, type(o) == "table" and o.value or o)
    end
    table.sort(out)
    return out
end

local function offered_ids()
    local out = {}
    for _, t in ipairs((State.pending_decision.context or {}).valid_targets or {}) do
        out[#out + 1] = type(t) == "table" and (t.unit_id or t.target_id) or t
    end
    table.sort(out)
    return out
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

---Red's Raider `a` (active), Red's Raider `b`, Blue's Raider `e` in melee with `a`, Blue's Raider `v` 1 health in
---melee with `a` too.
local function board()
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("b", "player1", { 6, 1, 0 }, RAIDER)
    card_unit("e", "player2", { 0, 1, 1.5 }, RAIDER)
end

local function cast(pk, name, targets)
    table.insert(State.players[pk].hand, name)
    local got = {}
    Spells.play_spell(pk, name, targets, function(r)
        got[#got + 1] = r
    end)
    assert.is_true(got[1] ~= nil and got[1].valid == true, "cast refused: " .. tostring(got[1] and got[1].reason))
    return got[1]
end

local function level(uid, skill)
    return EffectRegistry.has_skill(uid, skill) or 0
end

---Red's `a` attacks Blue's `v` (1 health) with a forced crit: a REAL defeat in Red's activation, Blue's card to Blue's
---discard pile.
local function kill_blue_unit(card_name)
    local before = count(State.players.player2.discard, card_name or RAIDER)
    card_unit("v", "player2", { -1.5, 1, 0 }, card_name or RAIDER, 1)
    Engagement.update()
    Combat._die_override = 20
    local res
    Actions.perform_attack("a", "v", "melee", function(r)
        res = r
    end)
    Combat._die_override = nil
    assert.is_nil(State.units.v, "the fixture's defeat landed: " .. chat())
    assert.are.equal(before + 1, count(State.players.player2.discard, card_name or RAIDER), "to Blue's discard")
    return res
end

-- =========================================================================
describe("S218 C0 -- the cards", function()
    it("C0a. both are supported basic swifts with their printed costs and a definition", function()
        for name, cost in pairs({ [CHIMER] = 3, [HARVEST] = 2 }) do
            local c = CARD_DB[name]
            assert.is_table(c, name)
            assert.are.equal("swift", c.card_type)
            assert.are.equal("basic", c.rank)
            assert.are.equal(cost, c.echo_cost)
            assert.is_nil(c.unsupported, name)
            assert.are.equal(cost, Spells.DEFINITIONS[name].echo_cost)
            assert.are.equal("swift", Spells.DEFINITIONS[name].spell_type)
        end
        assert.is_nil(Spells.DEFINITIONS[CHIMER].timing, "proactive, Ritual of the Bloodfruit's route")
        assert.are.equal("any_time", Spells.DEFINITIONS[HARVEST].timing.window)
    end)

    it("C0b. Mystic Reverberation: Chimer Improvement swaps its ally; Body Harvest affects no unit", function()
        assert.are.equal("swap", MysticReverberation.CLASS[CHIMER])
        assert.are.equal("no_unit", MysticReverberation.CLASS[HARVEST])
    end)
end)

-- =========================================================================
describe("S218 CI -- Chimer Improvement", function()
    it("CI1. the walk: an ally (never an enemy), then the two printed abilities; Resistance 2 cuts 2 damage", function()
        board()
        activate("a")
        State.players.player1.hand = { CHIMER }
        Phases._action_spell("player1", CHIMER, nil)
        assert.are.equal("action_select_spell_target", ptype(), chat())
        assert.are.same({ "a", "b" }, offered_ids())
        State.resolve_decision({ target_id = "b" })
        assert.are.equal("action_select_spell_slot_mode", ptype(), chat())
        assert.are.same({ "Berserk", "Resistance" }, option_values())
        assert.are.equal(5, Templates.reduced_for("b", 5), "no Resistance before")
        State.resolve_decision({ card_name = "Resistance" })
        assert.are.equal(2, level("b", "Resistance"))
        assert.are.equal(3, Templates.reduced_for("b", 5))
        assert.are.equal(7, State.players.player1.echo, "3 echo paid")
        assert.are.equal(1, count(State.players.player1.discard, CHIMER))
        assert.is_truthy(
            chat():find("[Chimer Improvement] Boneclaw Raider gains Resistance 2 during this activation", 1, true)
        )
    end)

    it("CI2. Berserk 2: +2 POW while at half HP or lower, nothing above it", function()
        board()
        activate("a")
        State.units.a.health = 7
        local base = Combat.effective_stat("a", "pow_mod") or 0
        cast("player1", CHIMER, { "a", "Berserk" })
        assert.are.equal(2, level("a", "Berserk"))
        assert.are.equal(base, Combat.effective_stat("a", "pow_mod") or 0, "7 of 12: above half")
        State.units.a.health = 6
        assert.are.equal(base + 2, Combat.effective_stat("a", "pow_mod") or 0, "6 of 12: half")
    end)

    it("CI3. it lasts this activation only: the grant goes at the activation's end", function()
        board()
        activate("a")
        cast("player1", CHIMER, { "b", "Resistance" })
        assert.are.equal(2, level("b", "Resistance"))
        State.pending_decision = nil
        Actions.end_activation()
        assert.are.equal(0, level("b", "Resistance"))
        assert.are.equal(5, Templates.reduced_for("b", 5))
    end)

    it("CI4. an enemy or a junk ability changes nothing at resolution (scripted answers); the cast is paid", function()
        board()
        activate("a")
        cast("player1", CHIMER, { "e", "Resistance" })
        assert.are.equal(0, level("e", "Resistance"))
        cast("player1", CHIMER, { "b", "Flying" })
        assert.are.equal(0, level("b", "Flying"))
        assert.are.equal(0, level("b", "Resistance"))
    end)

    it("CI5. an ally held already: the highest level applies once (Resistance 1 + 2 cuts 2, not 3)", function()
        board()
        activate("a")
        EffectRegistry.grant_skill("b", { skill_name = "Resistance", source_id = "s218:r1", level = 1 })
        assert.are.equal(4, Templates.reduced_for("b", 5))
        cast("player1", CHIMER, { "b", "Resistance" })
        assert.are.equal(3, Templates.reduced_for("b", 5))
        State.pending_decision = nil
        Actions.end_activation()
        assert.are.equal(4, Templates.reduced_for("b", 5), "its own Resistance 1 stays")
    end)

    it("CI6. ruling 18: a unit the caster controls is an ally (an Entrapped enemy)", function()
        board()
        activate("a")
        State.units.e.owner = "player1"
        State.units.e._entrapped_true_owner = "player2"
        State.players.player1.hand = { CHIMER }
        Phases._action_spell("player1", CHIMER, nil)
        assert.are.same({ "a", "b", "e" }, offered_ids())
        State.resolve_decision({ target_id = "e" })
        State.resolve_decision({ card_name = "Berserk" })
        assert.are.equal(2, level("e", "Berserk"))
    end)

    it("CI7. a swift: Blue casts it at Red's quiet point; it ends with Red's activation", function()
        board()
        activate("a")
        State.players.player2.hand = { CHIMER }
        assert.are.same({ CHIMER }, SpellsSwift.proactive_window_swifts("player2"))
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
        State.resolve_decision({ card_name = CHIMER })
        assert.are.equal("action_select_spell_target", ptype(), chat())
        assert.are.same({ "e" }, offered_ids(), "Blue's allies only")
        State.resolve_decision({ target_id = "e" })
        State.resolve_decision({ card_name = "Resistance" })
        assert.are.equal(2, level("e", "Resistance"))
        assert.are.equal(7, State.players.player2.echo)
        State.pending_decision = nil
        Actions.end_activation()
        assert.are.equal(0, level("e", "Resistance"))
    end)

    it("CI8. a reload keeps the grant for the activation, and its end still removes it", function()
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
            store["S218JSON#" .. n] = deep(v)
            return "S218JSON#" .. n
        end
        _G.JSON.decode = function(s)
            return deep(store[s])
        end
        board()
        activate("a")
        cast("player1", CHIMER, { "b", "Resistance" })
        State.pending_decision = nil
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        assert.are.equal(2, level("b", "Resistance"))
        assert.are.equal(3, Templates.reduced_for("b", 5))
        State.pending_decision = nil
        Actions.end_activation()
        assert.are.equal(0, level("b", "Resistance"))
    end)

    -- S219 (R6): the abandon hook (_effect_abandon) had no test.
    it("CI9. a save taken between activations with the record still listed: the load takes the grant back", function()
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
            store["S219JSON#" .. n] = deep(v)
            return "S219JSON#" .. n
        end
        _G.JSON.decode = function(s)
            return deep(store[s])
        end
        board()
        activate("a")
        cast("player1", CHIMER, { "b", "Resistance" })
        assert.are.equal(1, #State.activation_spell_effects, "fixture: the record is listed")
        State.pending_decision = nil
        State.current_activation = nil -- the gap between activations, the record not torn down
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        assert.are.equal(0, level("b", "Resistance"), "no activation: nothing is 'during this activation'")
        assert.are.equal(5, Templates.reduced_for("b", 5))
    end)

    it("CI10. the activation ends without its end event (the active unit is defeated): the grant goes", function()
        board()
        activate("a")
        cast("player1", CHIMER, { "b", "Resistance" })
        assert.are.equal(2, level("b", "Resistance"))
        State.pending_decision = nil
        State.end_activation_if_active("a")
        assert.is_nil(State.current_activation)
        assert.are.equal(0, level("b", "Resistance"))
    end)
end)

-- =========================================================================
describe("S218 BH -- Body Harvest", function()
    it("BH1. the search rule: a unit card of the same rank or sharing a printed ability; never a spell", function()
        assert.is_true(JonruSpells.harvest_match(RAIDER, PROWLER), "rank and Nimble")
        assert.is_true(JonruSpells.harvest_match(RAIDER, GARGOYLE), "Nimble only (basic)")
        assert.is_true(JonruSpells.harvest_match(RAIDER, ROGARTH), "Dash only (unique)")
        assert.is_true(JonruSpells.harvest_match(RAIDER, ATROCITY), "rank only")
        assert.is_false(JonruSpells.harvest_match(RAIDER, LEECH), "basic, no shared ability")
        assert.is_false(JonruSpells.harvest_match(RAIDER, HEAL), "a spell")
        assert.are.equal("elite", CARD_DB["Ritual of the Bloodfruit"].rank, "fixture: an elite spell")
        assert.is_false(JonruSpells.harvest_match(RAIDER, "Ritual of the Bloodfruit"), "an elite spell: not a unit")
        assert.is_false(JonruSpells.harvest_match(RAIDER, "Mad Jonru, Starving Maw"), "a Seeker card")
    end)

    it(
        "BH2. the walk at Blue's quiet point: its unit defeated now; the search; banish, reveal, hand, shuffle",
        function()
            board()
            activate("a")
            State.players.player2.discard = { ATROCITY } -- a unit card that was NOT defeated this activation
            State.players.player2.deck = { LEECH, PROWLER, HEAL, GARGOYLE, LEECH }
            kill_blue_unit(RAIDER)
            local shuffled = 0
            local real_shuffle = Phases._shuffle_deck
            Phases._shuffle_deck = function(pk)
                shuffled = shuffled + 1
                return real_shuffle(pk)
            end
            State.players.player2.hand = { HARVEST }
            State.pending_decision = nil
            Phases._prompt_action()
            assert.are.equal("proactive_swift_window", ptype(), chat())
            State.resolve_decision({ card_name = HARVEST })
            assert.are.equal("action_select_spell_slot_card_name", ptype(), chat())
            assert.are.same({ RAIDER }, option_values(), "only the unit defeated this activation")
            State.resolve_decision({ card_name = RAIDER })
            assert.are.equal("action_select_spell_slot_card_name", ptype(), chat())
            assert.are.same({ PROWLER, GARGOYLE }, option_values(), "the matches in the deck (sorted)")
            State.resolve_decision({ card_name = PROWLER })
            Phases._shuffle_deck = real_shuffle
            assert.are.equal(1, count(State.players.player2.banish, RAIDER), "banished")
            assert.are.equal(0, count(State.players.player2.discard, RAIDER))
            assert.are.equal(1, count(State.players.player2.discard, ATROCITY), "the other unit card stays")
            assert.are.equal(1, count(State.players.player2.hand, PROWLER), "found")
            assert.are.equal(0, count(State.players.player2.deck, PROWLER))
            assert.are.equal(4, #State.players.player2.deck)
            assert.are.equal(1, shuffled, "the deck is shuffled")
            assert.are.equal(8, State.players.player2.echo, "2 echo paid")
            assert.is_truthy(chat():find("reveals " .. PROWLER, 1, true), chat())
        end
    )

    it("BH3. declining the search: the banish alone; the deck is untouched", function()
        board()
        activate("a")
        State.players.player2.deck = { LEECH, PROWLER, GARGOYLE }
        kill_blue_unit(RAIDER)
        State.players.player2.hand = { HARVEST }
        State.pending_decision = nil
        Phases._prompt_action()
        State.resolve_decision({ card_name = HARVEST })
        State.resolve_decision({ card_name = RAIDER })
        assert.are.equal("action_select_spell_slot_card_name", ptype())
        State.resolve_decision("decline")
        assert.are.equal(1, count(State.players.player2.banish, RAIDER), "banished: " .. chat())
        assert.are.same({ LEECH, PROWLER, GARGOYLE }, State.players.player2.deck)
        assert.are.same({}, State.players.player2.hand)
        assert.is_truthy(chat():find("(no search)", 1, true))
    end)

    it("BH4. nothing of the caster's defeated this activation: not offered, and the resolver does nothing", function()
        board()
        activate("a")
        State.players.player2.discard = { RAIDER }
        State.players.player2.hand = { HARVEST }
        assert.are.same({}, SpellsSwift.proactive_window_swifts("player2"))
        -- Red's own unit card defeated this activation is never Blue's to banish.
        State.current_activation.defeated_allies = { { unit_id = "x", card_name = RAIDER, owner = "player1" } }
        assert.are.same({}, SpellsSwift.proactive_window_swifts("player2"))
        cast("player2", HARVEST, { RAIDER, PROWLER })
        assert.are.equal(1, count(State.players.player2.discard, RAIDER), "not banished")
        assert.are.same({}, State.players.player2.banish)
    end)

    it("BH5. a pick that does not answer the search is refused at resolution; the banish still happens", function()
        board()
        activate("a")
        State.players.player2.deck = { LEECH, PROWLER }
        kill_blue_unit(RAIDER)
        State.pending_decision = nil
        cast("player2", HARVEST, { RAIDER, LEECH })
        assert.are.equal(1, count(State.players.player2.banish, RAIDER))
        assert.are.same({ LEECH, PROWLER }, State.players.player2.deck)
        assert.are.equal(0, count(State.players.player2.hand, LEECH))
    end)

    it(
        "BH5b. playtest fix: the cast line comes before the card's own lines (Body Harvest, Chimer Improvement)",
        function()
            board()
            activate("a")
            State.players.player2.deck = { LEECH, PROWLER }
            kill_blue_unit(RAIDER)
            State.pending_decision = nil
            said = {}
            cast("player2", HARVEST, { RAIDER, PROWLER })
            local cast_at, effect_at = nil, nil
            for i, s in ipairs(said) do
                if not cast_at and s:find("casts " .. HARVEST, 1, true) then
                    cast_at = i
                end
                if not effect_at and s:find("[" .. HARVEST .. "]", 1, true) then
                    effect_at = i
                end
            end
            assert.is_true(cast_at ~= nil and effect_at ~= nil and cast_at < effect_at, chat())
            local casts = 0
            for _, s in ipairs(said) do
                if s:find("casts " .. HARVEST, 1, true) then
                    casts = casts + 1
                end
            end
            assert.are.equal(1, casts, "said once: " .. chat())
            said = {}
            State.players.player1.echo = 10
            cast("player1", CHIMER, { "b", "Resistance" })
            cast_at, effect_at = nil, nil
            for i, s in ipairs(said) do
                if not cast_at and s:find("casts " .. CHIMER, 1, true) then
                    cast_at = i
                end
                if not effect_at and s:find("[" .. CHIMER .. "]", 1, true) then
                    effect_at = i
                end
            end
            assert.is_true(cast_at ~= nil and effect_at ~= nil and cast_at < effect_at, chat())
        end
    )

    it("BH6. the banish goes through the seam: Salvage the Flesh heals an ally of the caster", function()
        board()
        activate("a")
        State.units.e.health = 5
        State.players.player2.legacy_card = CAULDRON
        EffectRegistry.register_legacy("player2", CAULDRON)
        State.players.player2.deck = { PROWLER }
        kill_blue_unit(RAIDER)
        State.pending_decision = nil
        local seen = {}
        Events.on("on_cards_banished", function(ev)
            seen[#seen + 1] = ev
        end, { source_id = "s218_watch" })
        cast("player2", HARVEST, { RAIDER, PROWLER })
        assert.are.equal(1, #seen)
        assert.are.equal("Body Harvest", seen[1].source)
        assert.are.equal("player2", seen[1].by)
        assert.are.equal("discard", seen[1].from)
        assert.are.equal(7, State.units.e.health, "Salvage the Flesh: +2")
    end)

    it(
        "BH7. one defeat, one harvest: a second copy in the discard from an earlier round is not a second fallen",
        function()
            dofile("lua/agent_view.lua")
            board()
            activate("a")
            State.players.player2.discard = { RAIDER } -- defeated in an earlier round
            State.players.player2.deck = { PROWLER, GARGOYLE }
            kill_blue_unit(RAIDER)
            assert.are.equal(2, count(State.players.player2.discard, RAIDER), "fixture: two copies in the discard")
            State.pending_decision = nil
            assert.is_true(JonruSpells.harvest_fallen("player2", RAIDER))
            cast("player2", HARVEST, { RAIDER, PROWLER })
            assert.are.equal(1, count(State.players.player2.banish, RAIDER))
            assert.is_false(JonruSpells.harvest_fallen("player2", RAIDER), "the one defeat is used up")
            -- the walk, the bot plan and the agent notes all read the tally
            State.players.player2.hand = { HARVEST }
            assert.are.same({}, SpellsSwift.proactive_window_swifts("player2"))
            assert.is_nil(Bot._PP.harvest_plan("player2"))
            assert.is_truthy(AgentView.jonru_notes("player2")[HARVEST]:find("nothing to banish", 1, true))
            -- a second cast with scripted answers does nothing -- and says so (V4), the echo stays spent
            said = {}
            local echo = State.players.player2.echo
            cast("player2", HARVEST, { RAIDER, GARGOYLE })
            assert.is_true(State.players.player2.echo < echo, "the echo is paid")
            local line = "[Body Harvest] Blue finds no unit defeated this activation left to banish"
            assert.is_truthy(chat():find(line, 1, true), chat())
            local logged = table.concat(GameLog.lines(), " | ")
            assert.is_truthy(logged:find(line, 1, true), logged)
            assert.are.equal(1, count(State.players.player2.banish, RAIDER), "not a second banish")
            assert.are.equal(1, count(State.players.player2.discard, RAIDER), "the earlier copy stays")
            assert.are.equal(0, count(State.players.player2.hand, GARGOYLE), "no second search")
        end
    )

    it("BH8. two copies defeated this activation: two harvests; the tally lives on the activation", function()
        board()
        activate("a")
        State.players.player2.deck = { PROWLER, GARGOYLE }
        kill_blue_unit(RAIDER)
        kill_blue_unit(RAIDER)
        State.pending_decision = nil
        cast("player2", HARVEST, { RAIDER, PROWLER })
        assert.is_true(JonruSpells.harvest_fallen("player2", RAIDER), "a second defeat: a second harvest")
        assert.is_table(State.current_activation.harvested, "the tally lives on the activation (saved with it)")
        cast("player2", HARVEST, { RAIDER, GARGOYLE })
        assert.are.equal(2, count(State.players.player2.banish, RAIDER))
        assert.is_false(JonruSpells.harvest_fallen("player2", RAIDER))
    end)
end)

-- =========================================================================
describe("S218 BOT -- the bot casts them on a plan", function()
    local function seat(pk, lvl)
        State.bot_players = { [pk] = true }
        State.set_bot_driving(true)
        Bot.set_level(pk, lvl)
    end

    it("B1. both are excluded from the generic casts and planned (plan_gaps, Normal and Hard)", function()
        for _, name in ipairs({ CHIMER, HARVEST }) do
            assert.is_string(Bot.SPELL_EXCLUDED[name], name)
            assert.are.equal("plan_gaps", Bot._M7.KEYED_CASTS[name], name)
            assert.is_true(Bot._M7.NORMAL_CASTS[name], name)
        end
    end)

    it("B2. own activation: Berserk 2 on the active unit at half HP that can attack now; none above half", function()
        board()
        seat("player1", "normal")
        activate("a")
        assert.is_nil(Bot._PP.chimer_plan("player1", "a"), "12 of 12")
        State.units.a.health = 6
        local plan = Bot._PP.chimer_plan("player1", "a")
        assert.is_table(plan)
        assert.are.equal("a", plan.picks[1])
        assert.are.equal("Berserk", plan.cards[2])
        -- the menu's castable list carries it with the plan (the M7 override: an excluded card cast on a plan)
        State.players.player1.hand = { CHIMER }
        Bot.eval_reset()
        local entry = nil
        for _, sp in ipairs(Bot.castable_spells("player1", "a")) do
            if sp.card_name == CHIMER then
                entry = sp
            end
        end
        assert.is_table(entry, "castable on the plan")
        assert.are.equal("Berserk", entry.seeker_plan and entry.seeker_plan.cards[2])
        State.units.a.health = 12
        Bot.eval_reset()
        for _, sp in ipairs(Bot.castable_spells("player1", "a")) do
            assert.are_not.equal(CHIMER, sp.card_name, "no plan, no cast")
        end
        State.units.a.health = 6
        State.units.e.position = { 0, 1, 20 }
        Engagement.update()
        assert.is_nil(Bot._PP.chimer_plan("player1", "a"), "no attack now")
    end)

    it("B3. Blue's quiet point: Resistance 2 on its unit the active enemy may defeat; Easy never", function()
        board()
        activate("a")
        State.units.e.health = 3
        State.players.player2.hand = { CHIMER }
        seat("player2", "normal")
        Bot._running = true
        local name, plan = Bot.proactive_swift_choice("player2", {
            active_pk = "player1",
            unit_id = "a",
            available_swifts = { CHIMER },
        })
        assert.are.equal(CHIMER, name)
        assert.are.equal("e", plan.seeker_plan.picks[1])
        assert.are.equal("Resistance", plan.seeker_plan.cards[2])
        State.units.e.health = 12
        Bot.eval_reset()
        assert.is_nil((Bot.proactive_swift_choice("player2", {
            active_pk = "player1",
            unit_id = "a",
            available_swifts = { CHIMER },
        })), "no defeat threatened")
        State.units.e.health = 3
        Bot.eval_reset()
        seat("player2", "easy")
        Bot._running = true
        assert.is_nil((Bot.proactive_swift_choice("player2", {
            active_pk = "player1",
            unit_id = "a",
            available_swifts = { CHIMER },
        })))
    end)

    it(
        "B3b. the Chimer quiet-point cast driven through the real window and walk: Resistance 2 on the threatened",
        function()
            board()
            activate("a")
            State.units.e.health = 3
            State.players.player2.hand = { CHIMER }
            seat("player2", "normal")
            Bot._running = true
            local saved = SpellsSwift.bot_proactive_chooser
            SpellsSwift.bot_proactive_chooser = Bot._proactive_hook
            local ok, err = pcall(function()
                Phases._prompt_action()
                for _ = 1, 6 do
                    local d = State.pending_decision
                    if not d or d.player_key ~= "player2" then
                        break
                    end
                    local pick = Bot.decision_answers(d)[1]
                    assert.is_table(pick, "the bot answers " .. d.type)
                    if type(pick.before) == "function" then
                        pick.before()
                    end
                    State.resolve_decision(pick.value ~= Bot.NIL and pick.value or nil)
                end
            end)
            SpellsSwift.bot_proactive_chooser = saved
            Bot._running = nil
            assert.is_true(ok, tostring(err))
            assert.are.equal(2, level("e", "Resistance"), chat())
            assert.are.equal(7, State.players.player2.echo)
            assert.are.equal("action_choose_action", ptype(), "Red's menu follows")
        end
    )

    it("B4. Body Harvest at the quiet point: the costliest find, driven through the real window and walk", function()
        board()
        activate("a")
        State.players.player2.deck = { GARGOYLE, LEECH, PROWLER }
        kill_blue_unit(RAIDER)
        State.players.player2.hand = { HARVEST }
        seat("player2", "normal")
        local plan = Bot._PP.harvest_plan("player2")
        assert.are.same({ [1] = RAIDER, [2] = PROWLER }, plan.cards)
        State.pending_decision = nil
        Bot._running = true
        local saved = SpellsSwift.bot_proactive_chooser
        SpellsSwift.bot_proactive_chooser = Bot._proactive_hook
        local ok, err = pcall(function()
            Phases._prompt_action()
            -- the bot loop's answers to the walk's slots (its `before` first, as the loop runs it)
            for _ = 1, 6 do
                local d = State.pending_decision
                if not d or d.player_key ~= "player2" then
                    break
                end
                local pick = Bot.decision_answers(d)[1]
                assert.is_table(pick, "the bot answers " .. d.type)
                if type(pick.before) == "function" then
                    pick.before()
                end
                State.resolve_decision(pick.value ~= Bot.NIL and pick.value or nil)
            end
        end)
        SpellsSwift.bot_proactive_chooser = saved
        Bot._running = nil
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, count(State.players.player2.banish, RAIDER), chat())
        assert.are.equal(1, count(State.players.player2.hand, PROWLER), chat())
        assert.are.equal("action_choose_action", ptype(), "Red's menu follows")
    end)

    it("B5. no find in the deck: no plan (the banish alone is not cast)", function()
        board()
        activate("a")
        State.players.player2.deck = { LEECH, HEAL }
        kill_blue_unit(RAIDER)
        assert.is_nil(Bot._PP.harvest_plan("player2"))
    end)
end)

-- =========================================================================
describe("S218 AV / USE -- the agent view and the harness counters", function()
    it("AV1. the cast step's notes name Body Harvest's fallen cards and Chimer's Berserk units", function()
        dofile("lua/agent_view.lua")
        local AB = AgentView
        board()
        activate("a")
        State.units.b.health = 5
        kill_blue_unit(RAIDER)
        State.players.player2.hand = { HARVEST, CHIMER }
        local notes = AB.jonru_notes("player2")
        assert.is_truthy(notes[HARVEST]:find(RAIDER, 1, true), notes[HARVEST])
        assert.is_truthy(notes[CHIMER]:find("none", 1, true), notes[CHIMER])
        State.players.player1.hand = { CHIMER }
        notes = AB.jonru_notes("player1")
        assert.is_falsy(notes[CHIMER]:find("none", 1, true), notes[CHIMER])
    end)

    it("U1. the counters: chimer:<ability> and harvest:find", function()
        local U = dofile("scripts/bot_match/usage.lua")
        U.res = { player1 = {}, player2 = {} }
        U.install()
        local ok, err = pcall(function()
            board()
            activate("a")
            State.players.player2.deck = { PROWLER }
            kill_blue_unit(RAIDER)
            State.pending_decision = nil
            cast("player1", CHIMER, { "b", "Resistance" })
            cast("player2", HARVEST, { RAIDER, PROWLER })
        end)
        U.uninstall()
        local c = U.res
        U.res = nil
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, c.player1["chimer:Resistance"])
        assert.are.equal(1, c.player2["harvest:find"])
        assert.is_nil(c.player2["chimer:Resistance"])
    end)
end)

-- =========================================================================
-- S224 second fix pass (F-A): no card name rides the counters' window. Body Harvest resolves through the channel
-- table (Spells._resolvers), so its cast takes the channel door; Death Undone (a SpellsSwift resolver) takes the
-- proactive swift door.
describe("S218 FA -- no card name rides the counters' window (channel and proactive swift doors)", function()
    it("the spell_play context reads the banished card and the find as hidden; the find still lands", function()
        board()
        activate("a")
        State.players.player2.deck = { LEECH, PROWLER, GARGOYLE }
        kill_blue_unit(RAIDER)
        local seen = {}
        local real = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(w, ctx, ...)
            if w == "spell_play" then
                seen[#seen + 1] = ctx
            end
            return real(w, ctx, ...)
        end
        local ok, err = pcall(cast, "player2", HARVEST, { RAIDER, PROWLER })
        SpellsSwift.check_timing_window = real
        assert(ok, err)
        assert.are.equal(1, #seen, chat())
        assert.are.equal(HARVEST, seen[1].card_name)
        assert.is_nil(seen[1].targets, "S289 (December 2026 FAQ pp27-29): no targets in the counter window")
        assert.are.equal(1, count(State.players.player2.hand, PROWLER), "the find still reaches the resolution")
    end)

    it("playtest fix: the proactive swift door says the cast line before the resolver runs, once", function()
        board()
        activate("a")
        kill_blue_unit(RAIDER)
        said = {}
        local before_resolver = nil
        local real = SpellsSwift.resolve_swift_effect
        SpellsSwift.resolve_swift_effect = function(...)
            before_resolver = chat()
            return real(...)
        end
        local ok, err = pcall(cast, "player2", "Death Undone", { RAIDER })
        SpellsSwift.resolve_swift_effect = real
        assert(ok, err)
        assert.is_string(before_resolver, "the resolver ran: " .. chat())
        assert.truthy(before_resolver:find("casts Death Undone", 1, true), before_resolver)
        local casts = 0
        for _, s in ipairs(said) do
            if s:find("casts Death Undone", 1, true) then
                casts = casts + 1
            end
        end
        assert.are.equal(1, casts, chat())
    end)

    it("the proactive swift door: Death Undone's card reads as hidden; the card still comes back", function()
        board()
        activate("a")
        kill_blue_unit(RAIDER)
        local seen = {}
        local real = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(w, ctx, ...)
            if w == "spell_play" then
                seen[#seen + 1] = ctx
            end
            return real(w, ctx, ...)
        end
        local ok, err = pcall(cast, "player2", "Death Undone", { RAIDER })
        SpellsSwift.check_timing_window = real
        assert(ok, err)
        assert.are.equal(1, #seen, chat())
        assert.are.equal("Death Undone", seen[1].card_name)
        assert.is_nil(seen[1].targets, "S289 (December 2026 FAQ pp27-29): no targets in the counter window")
        assert.are.equal(1, count(State.players.player2.hand, RAIDER), "the resolver still had its card: " .. chat())
    end)
end)
