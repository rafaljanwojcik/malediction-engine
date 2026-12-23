-- S209 (Nar'Tak stage 13): For Hate's Sake (Spell Channel, Unique, 3).
--
--   "An ally performs an attack. If an opponent played a channel this activation, this spell gains Quicken and an
--   ally may perform an attack or charge against the active enemy instead. (This spell may be played at any time you
--   could play a swift.)"
--
-- Builder's rulings (docs/decisions.md, Nar'Tak stage 13):
--   (1) the base mode is Valorous Command's granted attack (a free attack: no AP, no exhaustion, an exhausted ally may
--       attack, a Decline is offered);
--   (2) the Quicken condition: an opponent of the caster played a channel during the CURRENT activation -- counted
--       once played (a cancelled channel counts, a recalled one counts), a swift does not count; recorded per seat on
--       the activation record (`channels_played_by`), so it rides a reload;
--   (3) quickened, the spell is offered where Consume Carcass and Ravenous Swarm are (the non-active seat's quiet
--       point), does not count against the channel limit, and -- when an active ENEMY exists -- the grant is one action
--       out of both modes: an attack on any enemy (the base mode) or an attack or charge against the active enemy (the
--       second mode). A charge is offered only against the active enemy; no move, no skill, no shift;
--   (4) For Hate's Sake is itself a spell played: Spellbreaker may cancel it;
--   (5) Speak no Evil's ban blocks it; a granted attack that defeats the active enemy hands the activation off.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local FHS = "For Hate's Sake"
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12, SPD 6, RNG 0
local MASHR = "Mashr" -- HP 6
local HUNTER = "Striga Hunter" -- Spellbreaker 1, RNG 8
local HEAL = "Healing Light" -- channel 2
local DROWN = "Drown in Oblivion" -- swift 2, any time
local WARD = "Runefold Ward" -- swift 4, counters any spell

local said, real_print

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
    Phases._reactive_chargers = {}
    Phases.reset_reprompt_bounds()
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
    Combat._die_override = 15
    Combat._die_override_persist = true
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.set_bot_driving(false)
    Phases._reactive_chargers = {}
    Phases._action_mode = nil
    Actions._saved_activation = nil
    Flow._record = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function card_unit(id, owner, pos, card_name, health, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, { name = s, level = 1 })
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

local function cast(pk, name, targets)
    local got = {}
    Spells.play_spell(pk, name, targets, function(r)
        got[#got + 1] = r
    end)
    -- S289 (December 2026 FAQ p25): an enemy channel now offers For Hate's Sake before it resolves (the
    -- `enemy_channel` step); these examples are about the quiet point, so the offer is passed.
    local d = State.pending_decision
    if d and d.type == "proactive_swift_window" and d.context and d.context.step == "enemy_channel" then
        State.resolve_decision({})
    end
    return got
end

local function pending()
    return State.pending_decision
end

local function def()
    return Spells.DEFINITIONS[FHS]
end

local function in_list(list, name)
    for _, n in ipairs(list or {}) do
        if n == name then
            return true
        end
    end
    return false
end

local function target_ids(pk)
    local out = {}
    for _, t in ipairs(Phases._get_valid_spell_targets(pk, def())) do
        out[#out + 1] = t.unit_id
    end
    table.sort(out)
    return out
end

---Red's active Raider "a" at the origin; Red's Mashr "r2" far away, engaged with Blue's Raider "y"; Blue's Raider
---"x" 8" up the z axis (no attack, a charge on "a" in reach); Red's Mashr "r3" beside "x"'s charge lane but out of
---melee (a second chargeable enemy). Red holds Healing Light and Drown in Oblivion; Blue holds For Hate's Sake.
local function board(opts)
    opts = opts or {}
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER, opts.a_health)
    card_unit("r2", "player1", { 30, 1, 30 }, MASHR, 3)
    card_unit("y", "player2", { 30, 1, 31.6 }, RAIDER)
    card_unit("x", "player2", { 0, 1, 8 }, RAIDER)
    if opts.r3 then
        card_unit("r3", "player1", { 6, 1, 9 }, MASHR)
    end
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    State.players.player1.hand = opts.red_hand or { HEAL, DROWN }
    State.players.player2.hand = opts.blue_hand or { FHS }
    if not opts.no_activate then
        activate(opts.active or "a")
    end
end

-- Hooks that do what Phases._prompt_action's quiet point does with them.
local function window_hooks(rec)
    return {
        on_pass = function()
            rec.pass = (rec.pass or 0) + 1
        end,
        on_cast = function()
            rec.cast = (rec.cast or 0) + 1
            Phases._drain_granted_actions(function()
                rec.menu = (rec.menu or 0) + 1
            end)
        end,
    }
end

---Blue casts For Hate's Sake on `ally` through the quiet-point window of Red's activation of "a".
local function quick_cast(ally, rec)
    rec = rec or {}
    local raised = SpellsSwift.offer_proactive_window("player1", "a", window_hooks(rec))
    assert.is_true(raised, "the window is raised: " .. chat())
    assert.are.equal("proactive_swift_window", pending().type)
    State.resolve_decision({ card_name = FHS })
    assert.are.equal("action_select_spell_target", pending().type, chat())
    State.resolve_decision({ target_id = ally })
    return rec
end

local function grant_of(uid)
    for _, ga in ipairs(State.current_activation and State.current_activation.granted_actions or {}) do
        if ga.unit_id == uid then
            return ga
        end
    end
end

-- =========================================================================
describe("S209 FH1 -- the definition", function()
    it("a channel, unique, 3 echo, Quicken on an opponent's channel, an ally; supported in CARD_DB", function()
        local d = def()
        assert.is_table(d)
        assert.is_table(CARD_DB[FHS])
        assert.are.equal("channel", d.spell_type)
        assert.are.equal("channel", CARD_DB[FHS].card_type)
        assert.are.equal("unique", CARD_DB[FHS].rank)
        assert.are.equal(3, d.echo_cost)
        assert.are.equal(CARD_DB[FHS].echo_cost, d.echo_cost)
        assert.are.same({ condition = "opponent_channel_played" }, d.quicken)
        assert.are.equal("allies", d.target_filter)
        assert.are.equal("for_hates_sake", d.effect)
        assert.is_function(Spells._resolvers["for_hates_sake"])
        -- a UNIQUE spell: Mystic Reverberation copies basic / elite spells only (no row)
        assert.is_nil(MysticReverberation.CLASS[FHS])
    end)
end)

-- =========================================================================
describe("S209 FH2 -- the Quicken condition: an opponent played a channel this activation", function()
    it("control: nothing played -- no Quicken, not castable in Red's activation, not offered", function()
        board()
        assert.is_false(Spells.quicken_holds("player2", def()))
        assert.is_false(in_list(SpellsSwift.proactive_window_swifts("player2"), FHS))
        local r = Spells.can_play_spell("player2", FHS)
        assert.is_false(r.valid)
        assert.are.equal("not your unit's activation", r.reason)
    end)

    it("Red's channel: recorded for Red; Quicken holds for Blue, not for Red; offered at Blue's quiet point", function()
        board()
        cast("player1", HEAL, { "r2" })
        assert.are.same({ player1 = true }, State.current_activation.channels_played_by)
        assert.is_true(Spells.quicken_holds("player2", def()))
        assert.is_false(Spells.quicken_holds("player1", def()), "its own channel never quickens the caster's card")
        assert.is_true(Spells.can_play_spell("player2", FHS).valid)
        assert.is_true(in_list(SpellsSwift.proactive_window_swifts("player2"), FHS))
    end)

    it("a swift does not count (Drown in Oblivion), nor does Blue's own channel for Blue", function()
        board()
        local got = cast("player1", DROWN, {})
        assert.is_false(in_list(State.players.player1.hand, DROWN), "the swift was played: " .. chat())
        assert.is_true(got[1] == nil or got[1].valid ~= false, "the swift was played: " .. chat())
        assert.is_nil((State.current_activation.channels_played_by or {}).player1)
        assert.is_false(Spells.quicken_holds("player2", def()))
    end)

    it("a channel cancelled by a counter still counts (it was played)", function()
        board({ blue_hand = { FHS, WARD } })
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" and d.player_key == "player2" then
                return { card_name = WARD }
            end
            return nil
        end
        local got = cast("player1", HEAL, { "r2" })
        State._decision_auto_resolver = nil
        assert.is_true(got[1] and got[1].cancelled == true, "fixture: the Ward countered Healing Light: " .. chat())
        assert.are.equal(3, State.units.r2.health, "the heal did not resolve")
        assert.is_true(State.current_activation.channels_played_by.player1)
        assert.is_true(Spells.quicken_holds("player2", def()))
    end)

    it("a channel played through Spell Recall counts", function()
        board()
        table.insert(State.units.a.skills, { name = "Spell Recall", level = 1 })
        EffectRegistry.register_unit_skills("a")
        State.players.player2.discard = { HEAL }
        assert.is_false(Spells.quicken_holds("player2", def()), "control: before the recall")
        local done
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "r2" } }, function(r)
            done = r
        end)
        assert.is_true(done and done.valid ~= false, chat())
        assert.is_true(State.current_activation.channels_played_by.player1)
        assert.is_true(Spells.quicken_holds("player2", def()))
    end)

    it("a SWIFT played through Spell Recall does not count (control: the recall resolved)", function()
        board()
        table.insert(State.units.a.skills, { name = "Spell Recall", level = 1 })
        EffectRegistry.register_unit_skills("a")
        State.players.player2.discard = { DROWN }
        local done
        APSkills.use_skill("a", "Spell Recall", { DROWN, "player2", {} }, function(r)
            done = r
        end)
        assert.is_true(done and done.valid ~= false, chat())
        assert.is_false(in_list(State.players.player2.discard, DROWN), "the swift was recalled: " .. chat())
        assert.is_nil((State.current_activation.channels_played_by or {}).player1)
        assert.is_false(Spells.quicken_holds("player2", def()))
    end)

    -- Review fix F1: no channel reaches the proactive swift door today (s79 QK4'), so the door's channel branch is
    -- reached here by giving Healing Light a swift resolver for the test only. A channel played there counts.
    it("a channel through the proactive swift door counts (the door's channel branch marks it)", function()
        board()
        local eff = Spells.DEFINITIONS[HEAL].effect
        assert.is_nil(SpellsSwift._swift_resolvers[eff], "fixture: no channel has a swift resolver")
        local reached = 0
        SpellsSwift._swift_resolvers[eff] = function()
            reached = reached + 1
        end
        local ok, err = pcall(cast, "player1", HEAL, { "r2" })
        SpellsSwift._swift_resolvers[eff] = nil
        assert(ok, err)
        assert.are.equal(1, reached, "the proactive swift door resolved it: " .. chat())
        assert.is_true((State.current_activation.channels_played_by or {}).player1 == true)
        assert.is_true(Spells.quicken_holds("player2", def()))
    end)

    -- Review fix F3: a channel the NON-active seat plays counts for that seat too.
    it("Blue's quickened channel in Red's activation counts: Red holds Quicken for its own For Hate's Sake", function()
        board({ red_hand = { HEAL, FHS } })
        cast("player1", HEAL, { "r2" })
        assert.is_false(Spells.quicken_holds("player1", def()), "control: before Blue's channel")
        assert.are.equal(
            "already played a channel this activation",
            Spells.can_play_spell("player1", FHS).reason,
            "control: Red's limit is spent"
        )
        quick_cast("x")
        State.resolve_decision("end_granted")
        assert.is_true(State.current_activation.channels_played_by.player2)
        assert.is_true(Spells.quicken_holds("player1", def()))
        -- Red may now play its own For Hate's Sake as an extra channel (quickened), in the base mode
        assert.is_true(Spells.can_play_spell("player1", FHS).valid)
        assert.is_nil(NartakSpells.hates_sake_enemy("player1"), "Red's own unit is active: no active enemy")
    end)

    it("the record is the activation's: the next activation starts without it", function()
        board()
        cast("player1", HEAL, { "r2" })
        State.end_activation_if_active("a", State.units.a)
        card_unit("b", "player1", { -20, 1, -20 }, RAIDER)
        activate("b")
        assert.is_nil(State.current_activation.channels_played_by)
        assert.is_false(Spells.quicken_holds("player2", def()))
    end)

    it("a reload keeps the record (it is on the serialized activation)", function()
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
            store["S209FJSON#" .. n] = deep(v)
            return "S209FJSON#" .. n
        end
        _G.JSON.decode = function(s)
            return deep(store[s])
        end
        board()
        cast("player1", HEAL, { "r2" })
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        assert.is_true(State.current_activation.channels_played_by.player1)
        assert.is_true(Spells.quicken_holds("player2", def()))
    end)
end)

-- =========================================================================
describe("S209 FH3 -- the base mode: an ally performs an attack (Valorous Command's grant)", function()
    ---Blue's activation of "x"; Blue's "y" is engaged with Red's "r2".
    local function blue_turn()
        board({ active = "x" })
    end

    it("the target list: an ally that can attack; not one that cannot (control: Healing Light lists both)", function()
        blue_turn()
        assert.are.same({ "y" }, target_ids("player2"))
    end)

    it("the cast records a granted attack for the ally; the drain asks for its target; the attack is free", function()
        blue_turn()
        State.units.y.exhausted = true
        local got = cast("player2", FHS, { "y" })
        assert.are.equal(1, #got, chat())
        local g = grant_of("y")
        assert.is_table(g)
        assert.are.equal("attack", g.action)
        assert.are.equal(FHS, g.label)
        assert.are.equal(17, State.players.player2.echo)
        local ap = State.current_activation.ap
        Phases._drain_granted_actions(function() end)
        assert.are.equal("action_granted_attack_target", pending().type)
        assert.are.equal(FHS, pending().context.title)
        State.resolve_decision({ target_id = "r2", attack_type = "melee" })
        assert.is_nil(State.units.r2, "the exhausted ally attacked and defeated the Mashr")
        assert.are.equal(ap, State.current_activation.ap, "no AP")
        assert.is_true(State.units.y.exhausted, "unchanged: it was already exhausted")
        assert.is_true(g.consumed)
    end)

    -- Review fix F7: the resolver re-checks that the ally is the caster's (the slot was answered earlier).
    it("the resolver grants nothing to a unit the caster does not own (control: its own ally)", function()
        blue_turn()
        local resolve = Spells._resolvers["for_hates_sake"]
        resolve(def(), { "r2" }, "player2", nil)
        assert.is_nil(grant_of("r2"), "Red's Mashr: no grant for Blue's cast")
        resolve(def(), { "y" }, "player2", nil)
        assert.is_table(grant_of("y"), "control")
    end)

    it("an unquickened cast counts against the channel limit (a second channel is refused)", function()
        blue_turn()
        State.players.player2.hand = { FHS, HEAL }
        cast("player2", FHS, { "y" })
        assert.is_true(State.current_activation.channel_played)
        assert.are.equal("already played a channel this activation", Spells.can_play_spell("player2", HEAL).reason)
    end)

    it("Decline: the grant is skipped, nothing attacks (the card is spent)", function()
        blue_turn()
        cast("player2", FHS, { "y" })
        Phases._drain_granted_actions(function() end)
        State.resolve_decision("decline")
        assert.are.equal(3, State.units.r2.health)
        assert.is_true(grant_of("y").skipped)
        assert.are.equal(1, count(State.players.player2.discard, FHS))
    end)

    it("quickened in Blue's OWN activation (Red played a channel in it): no active enemy, the base mode", function()
        blue_turn()
        State.current_activation.channels_played_by = { player1 = true }
        assert.is_true(Spells.quicken_holds("player2", def()))
        State.players.player2.hand = { FHS, HEAL }
        cast("player2", FHS, { "y" })
        assert.are.equal("attack", grant_of("y").action, "no active enemy: the second mode is unavailable")
        assert.is_falsy(State.current_activation.channel_played, "quickened: not counted against the limit")
        assert.is_true(Spells.can_play_spell("player2", HEAL).valid)
    end)
end)

-- =========================================================================
describe("S209 FH4 -- quickened in Red's activation: attack, or charge the active enemy", function()
    it(
        "the target list widens to an ally that can only charge the active enemy (control: before Red's channel)",
        function()
            board()
            assert.are.same({ "y" }, target_ids("player2"), "control: base mode only")
            cast("player1", HEAL, { "r2" })
            assert.are.same({ "x", "y" }, target_ids("player2"))
        end
    )

    -- Review fix F7: NartakSpells.can_charge's gates (Actions.granted_move_action_refusal's).
    it("a Single Minded ally, an ally with no SPD, an SPD 0 ally: not a charge candidate (control: x is)", function()
        for _, case in ipairs({ "control", "single_minded", "no_spd", "spd_0" }) do
            reset_all()
            board()
            cast("player1", HEAL, { "r2" })
            if case == "single_minded" then
                table.insert(State.units.x.skills, { name = "Single Minded", level = 1 })
                EffectRegistry.register_unit_skills("x")
            elseif case == "no_spd" then
                State.units.x.stats.spd = nil
            elseif case == "spd_0" then
                State.units.x.stats.spd = 0
            end
            if case == "control" then
                assert.is_true(NartakSpells.can_charge("x", "a"), case)
                assert.are.same({ "x", "y" }, target_ids("player2"), case)
            else
                assert.is_false(NartakSpells.can_charge("x", "a"), case)
                assert.are.same({ "y" }, target_ids("player2"), case)
            end
        end
    end)

    it("cast from the quiet point: one action, the charge on the active enemy, no move, no skill", function()
        board({ r3 = true })
        cast("player1", HEAL, { "r2" })
        -- x's grantable skills, as a plain grant would list them: a skill the budget affords
        local real_grantable = APSkills.get_grantable_skills
        local asked = 0
        APSkills.get_grantable_skills = function()
            asked = asked + 1
            return { { name = "Dash", ap_cost = 1 } }
        end
        local ok, err = pcall(quick_cast, "x")
        APSkills.get_grantable_skills = real_grantable
        assert(ok, err)
        assert.is_true(asked > 0, "the skill list was asked for (and then dropped)")
        local d = pending()
        assert.are.equal("action_granted_ap_choose", d.type, chat())
        assert.are.equal("player2", d.player_key)
        local ctx = d.context
        assert.is_true(ctx.attack_or_charge)
        assert.are.equal(FHS, ctx.source)
        assert.are.equal(1, #ctx.charge_targets, "only the active enemy")
        assert.are.equal("a", ctx.charge_targets[1].target_id)
        assert.are.same({}, ctx.available_skills)
        assert.is_falsy(ctx.can_shift)
        assert.are.equal(17, State.players.player2.echo)
        -- control: the same ally under a plain Unstoppable Rush grant lists r3 too
        local plain = { unit_id = "x", action = "ap_action", ap_budget = 2, allow_charge = true }
        local ct = Phases._granted_charge_shift_offer("x", plain)
        assert.are.equal(2, #ct)
    end)

    it("the charge: x charges a and attacks it; x is not exhausted; Red's activation goes on", function()
        board()
        cast("player1", HEAL, { "r2" })
        local rec = quick_cast("x")
        State.resolve_decision({ action = "charge", target_id = "a" })
        assert.is_true(State.units.a.health < 12, "the charge attack hit: " .. chat())
        assert.is_falsy(State.units.x.exhausted)
        assert.are.equal("a", State.current_activation.unit_id)
        assert.are.equal(1, rec.cast, "the window's cast hook ran once")
        assert.are.equal(1, count(State.players.player2.discard, FHS))
        assert.is_falsy(State.current_activation.charged_this_activation, "not Red's charge")
    end)

    it("the base mode inside the same grant: y attacks r2 (any enemy)", function()
        board()
        cast("player1", HEAL, { "r2" })
        quick_cast("y")
        local d = pending()
        assert.are.equal("action_granted_ap_choose", d.type)
        assert.are.equal(0, #d.context.charge_targets, "y is engaged: no charge")
        State.resolve_decision({ target_id = "r2", attack_type = "melee" })
        -- Healing Light restored r2 to 6; the hit (POW 4) leaves 2
        assert.are.equal(2, State.units.r2.health, "y attacked r2: " .. chat())
        assert.is_true(grant_of("y").consumed)
    end)

    it("a charge on another enemy and a move are refused; the grant stays open (the door too)", function()
        board({ r3 = true })
        cast("player1", HEAL, { "r2" })
        quick_cast("x")
        local g = grant_of("x")
        local r1
        Actions.execute_granted_ap_action("x", "charge", { target_id = "r3" }, function(r)
            r1 = r
        end)
        assert.is_false(r1.valid)
        local r2
        Actions.execute_granted_ap_action("x", "move", { destination = { 0, 1, 6 } }, function(r)
            r2 = r
        end)
        assert.is_false(r2.valid)
        assert.is_falsy(g.consumed)
        State.resolve_decision({ destination = { 0, 1, 6 } })
        assert.are.equal("action_granted_ap_choose", pending().type, "re-raised: " .. chat())
        local x, _, z = Movement.xyz(State.units.x.position)
        assert.are.equal(0, x)
        assert.are.equal(8, z, "x did not move")
        assert.is_truthy(chat():find("-- no move", 1, true), "the prompt refused it (not only the door): " .. chat())
        State.resolve_decision({ action = "skill", skill_name = "Dash" })
        assert.are.equal("action_granted_ap_choose", pending().type)
        assert.is_truthy(chat():find("-- no skill", 1, true), "the prompt refused it (not only the door): " .. chat())
        -- control: the charge on the active enemy is still there
        State.resolve_decision({ action = "charge", target_id = "a" })
        assert.is_true(g.consumed)
    end)

    it("not counted against the channel limit of either seat", function()
        board()
        cast("player1", HEAL, { "r2" })
        local before = State.current_activation.channel_played
        quick_cast("x")
        State.resolve_decision("end_granted")
        assert.are.equal(before, State.current_activation.channel_played)
        State.players.player2.hand = { FHS }
        assert.is_true(Spells.can_play_spell("player2", FHS).valid, "a second copy is still castable")
    end)

    it("End: nothing happens (the second mode is a 'may'); the card is spent", function()
        board()
        cast("player1", HEAL, { "r2" })
        quick_cast("x")
        State.resolve_decision("end_granted")
        assert.are.equal(12, State.units.a.health)
        assert.are.equal(1, count(State.players.player2.discard, FHS))
    end)

    it("the granted charge defeats the active enemy: the activation ends and the seat is handed off", function()
        board({ a_health = 1 })
        cast("player1", HEAL, { "r2" })
        local handed = {}
        local real = Phases._handoff_if_activation_ended
        Phases._handoff_if_activation_ended = function(pk, o)
            handed[#handed + 1] = pk
            return real(pk, o)
        end
        local ok, err = pcall(function()
            quick_cast("x")
            State.resolve_decision({ action = "charge", target_id = "a" })
        end)
        Phases._handoff_if_activation_ended = real
        assert(ok, err)
        assert.is_nil(State.units.a, "defeated")
        assert.is_nil(State.current_activation)
        assert.is_true(#handed >= 1, "the hand-off ran")
        assert.are.equal("player1", handed[1])
    end)

    it("an undriven bot seat: no window, nothing cast", function()
        board()
        cast("player1", HEAL, { "r2" })
        State.bot_players = { player2 = true }
        State.set_bot_driving(false)
        local raised = SpellsSwift.offer_proactive_window("player1", "a", window_hooks({}))
        assert.is_false(raised)
        assert.are.equal(1, count(State.players.player2.hand, FHS))
    end)

    it("the HUD line: attack and charge, never move", function()
        board()
        cast("player1", HEAL, { "r2" })
        quick_cast("x")
        local last = {}
        local real_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, k, v)
            last[id .. "." .. k] = v
            return real_set(id, k, v)
        end
        local ok, err = pcall(UI_Decision._show_action_granted_ap_choose, pending())
        _G.UI.setAttribute = real_set
        assert(ok, err)
        local text = last["enginePromptText.text"]
        assert.is_truthy(text:find("charge the active enemy", 1, true), text)
        assert.is_truthy(text:find(FHS, 1, true), text)
        assert.is_nil(text:find("move", 1, true), text)
        assert.are.equal("true", last["enginePromptModeCharge.active"])
    end)
end)

-- =========================================================================
describe("S209 FH5 -- reactions, the ban, reload", function()
    it("Spellbreaker cancels it in Blue's own activation: no grant (control: declined, the grant is made)", function()
        local function run(answer)
            reset_all()
            board({ active = "x" })
            card_unit("h", "player1", { 0, 1, 12 }, HUNTER)
            State._decision_auto_resolver = function(d)
                if d.type == "ability_choice" and d.context and d.context.source == "Spellbreaker" then
                    if answer == "decline" then
                        return "decline"
                    end
                    return d.context.options[1].key
                end
                return nil
            end
            local got = cast("player2", FHS, { "y" })
            State._decision_auto_resolver = nil
            return got
        end
        local got = run("shoot")
        assert.is_true(got[1] and got[1].cancelled == true, chat())
        assert.is_nil(grant_of("y"))
        assert.are.equal(1, count(State.players.player2.discard, FHS))
        got = run("decline")
        assert.is_falsy(got[1] and got[1].cancelled)
        assert.is_table(grant_of("y"))
    end)

    it("Speak no Evil's ban: not castable, not offered (control: castable before the ban)", function()
        board()
        cast("player1", HEAL, { "r2" })
        assert.is_true(Spells.can_play_spell("player2", FHS).valid, "control")
        State.current_activation.speak_no_evil = { unit_id = "a", by = "player2" }
        assert.are.equal(Spells.SPEAK_NO_EVIL_REASON, Spells.can_play_spell("player2", FHS).reason)
        assert.is_false(in_list(SpellsSwift.proactive_window_swifts("player2"), FHS))
    end)

    describe("reload", function()
        local store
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
        before_each(function()
            store = {}
            local n = 0
            _G.JSON.encode = function(v)
                n = n + 1
                store["S209FRJSON#" .. n] = deep(v)
                return "S209FRJSON#" .. n
            end
            _G.JSON.decode = function(s)
                return deep(store[s])
            end
        end)
        local function reload()
            local saved = onSave()
            Flow._record = nil
            Events.restore(PRISTINE_EVENTS)
            EffectRegistry.reset()
            State.init()
            onLoad(saved)
        end

        it("at the quickened grant's prompt: the card stays spent, the grant is not re-raised, Red goes on", function()
            board()
            cast("player1", HEAL, { "r2" })
            quick_cast("x")
            assert.are.equal("action_granted_ap_choose", pending().type)
            reload()
            local d = pending()
            assert.is_falsy(d and d.type == "action_granted_ap_choose" and d.player_key == "player2")
            assert.are.equal(1, count(State.players.player2.discard, FHS))
            assert.are.equal(17, State.players.player2.echo)
            assert.are.equal(12, State.units.a.health)
            local g = grant_of("x")
            assert.is_true(g == nil or g.skipped == true or g.consumed == true)
        end)

        it("the base mode's open grant in Blue's own activation is drained again after a reload", function()
            board({ active = "x" })
            cast("player2", FHS, { "y" })
            reload()
            local g = grant_of("y")
            assert.is_table(g, "the grant rides the activation")
            assert.is_falsy(g.consumed or g.skipped)
            assert.are.equal("attack", g.action)
            assert.are.equal(FHS, g.label)
        end)
    end)
end)
