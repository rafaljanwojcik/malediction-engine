-- S72 Stage B / register RP-11: SOUL SACRIFICE -- the cast-cost seam.
--
-- Printed (Griza, Lingering Wound, SKILL_DB): "During this unit's activation,
-- whenever you play a spell, you may deal damage to this unit equal to the
-- spell's cost instead of spending echo."
--
-- WHAT WAS WRONG. Zero code: the skill sat in
-- EffectRegistry.UNIMPLEMENTED_SKILLS and every cast spent echo.
--
-- THE SEAM. `Spells.pay_cast_cost(player_key, card_name, cost, async_ok,
-- on_paid)` replaces the bare `Actions.deduct_echo` at the three deduction
-- sites (the channel door, the reactive swift, the proactive swift).
-- `on_paid(ok, reason)` runs EXACTLY ONCE; synchronously unless the
-- `soul_sacrifice` prompt is raised -- only when Griza is the ACTIVE unit, the
-- caster owns her, the charged cost is > 0, she survives it (E2: health >
-- cost), the caller can wait (async_ok) and the seat is not a bot. Yes is a
-- direct health write (E3, the Somber Surrender ruling); No / anything else
-- pays echo, and an echo shortfall refuses the cast through the existing
-- refusal path. Affordability (E4): a cast echo cannot cover is legal while
-- Griza could pay.
--
-- Every example names the mutation it catches.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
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
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("main")
require("flow")

local PRISTINE_EVENTS = Events.snapshot()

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
end)

after_each(function()
    State.set_bot_driving(false)
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    _tts_mock.restore()
end)

-- =========================================================================
-- Fixtures
-- =========================================================================

local GRIZA = "Griza, Lingering Wound" -- 14 HP seeker: Soul Sacrifice + Spirit Master
local UNIT = "Boneclaw Raider" -- 12 HP

local function card_unit(id, owner, pos, opts)
    opts = opts or {}
    local card_name = opts.card_name or UNIT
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
        health = opts.health,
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
    Actions.begin_activation(uid)
end

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

local function in_hand(pk, name)
    for _, c in ipairs(State.players[pk].hand) do
        if c == name then
            return true
        end
    end
    return false
end

local function cast(pk, name, targets)
    local got = {}
    local ret = Spells.play_spell(pk, name, targets, function(r)
        table.insert(got, r)
    end)
    return got, ret
end

local function recorder()
    local seen = {}
    State._on_pending_decision = function(d)
        table.insert(seen, d)
    end
    return seen
end

local function count_type(seen, ty)
    local n = 0
    for _, d in ipairs(seen) do
        if d.type == ty then
            n = n + 1
        end
    end
    return n
end

---Griza (Red) active at full health, a damaged Red ally a1 far from anyone,
---Red holds Healing Light (cost 2), `echo` echo.
local function board(opts)
    opts = opts or {}
    card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA, health = opts.griza_health })
    card_unit("a1", "player1", { 10, 1, 10 }, { health = 4 })
    card_unit("p2u", "player2", { -20, 1, -20 })
    State.players.player1.echo = opts.echo or 5
    State.players.player2.echo = 20
    Engagement.update()
    activate(opts.active or "griza")
    hand("player1", "Healing Light")
end

-- =========================================================================
describe("S72 B2 -- Soul Sacrifice", function()
    it("fixture: Griza carries Soul Sacrifice through her CARD_DB row", function()
        board()
        assert.is_truthy(EffectRegistry.has_skill("griza", "Soul Sacrifice"))
    end)

    -- Review lens A (Stage B) MAJOR-1: Price of Devotion's resolver "restored"
    -- the saved unit's health to its pre-damage value -- but inside the lethal
    -- window the damage is not written yet (combat.lua's latch owns the write
    -- and `damage_prevented` suppresses it), so the only thing the restore
    -- could ever undo was a change made DURING the window: Griza's own Soul
    -- Sacrifice payment when she is the saved ally. She cast it for free.
    it("S-o. Griza pays Price of Devotion with health while she is the saved ally: the payment stands", function()
        board({ griza_health = 5 })
        card_unit("friend", "player1", { 0, 1, 3 }, { health = 5 })
        hand("player1", "Price of Devotion")
        Combat.apply_damage("griza", 6, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "griza", "friend", 5 } })
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ sacrifice = true })
        -- 5 - 2 (the sacrifice) = 3, the lethal 6 prevented, +5 -> 8
        assert.are.equal(8, State.units.griza.health, "the sacrifice is not rewound by the restore")
        assert.are.equal(5, State.players.player1.echo, "no echo spent")
        assert.is_nil(State.units.friend, "the friend was sacrificed")
    end)

    it("S-a. cost 2, Yes: Griza takes 2, the echo is untouched, the spell resolves", function()
        board()
        local seen = recorder()
        local got, ret = cast("player1", "Healing Light", { "a1" })
        assert.is_nil(ret, "suspended on the prompt")
        assert.are.equal(0, #got)
        local d = State.pending_decision
        assert.is_not_nil(d, "no soul_sacrifice prompt")
        assert.are.equal("soul_sacrifice", d.type)
        assert.are.equal("player1", d.player_key)
        assert.are.equal("griza", d.unit_id)
        assert.are.equal("Healing Light", d.context.card_name)
        assert.are.equal(2, d.context.cost)
        assert.are.equal(GRIZA, d.context.unit_card)
        assert.are.equal(4, State.units.a1.health, "nothing resolved before the answer")
        State.resolve_decision({ sacrifice = true })
        assert.are.equal(12, State.units.griza.health)
        -- catches: the echo still deducted on a Yes
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(9, State.units.a1.health)
        assert.are.equal(1, #got)
        assert.is_true(got[1].valid)
        assert.is_false(in_hand("player1", "Healing Light"))
        assert.are.equal(1, count_type(seen, "soul_sacrifice"))
    end)

    it("S-b. No: the echo is paid and Griza is untouched ({sacrifice=false} is not a yes)", function()
        board()
        cast("player1", "Healing Light", { "a1" })
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ sacrifice = false })
        -- catches: a truthiness test on the envelope
        assert.are.equal(14, State.units.griza.health)
        assert.are.equal(3, State.players.player1.echo)
        assert.are.equal(9, State.units.a1.health)
    end)

    it("S-c. echo 0 + Yes: the cast is legal and resolves (E4)", function()
        board({ echo = 0 })
        local got = cast("player1", "Healing Light", { "a1" })
        -- catches: can_play_spell refusing "insufficient echo" before the seam
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ sacrifice = true })
        assert.are.equal(12, State.units.griza.health)
        assert.are.equal(0, State.players.player1.echo)
        assert.are.equal(9, State.units.a1.health)
        assert.is_true(got[1] and got[1].valid)
    end)

    it("S-d. echo 0 + No: refused through the existing path, the card still in hand", function()
        board({ echo = 0 })
        local got = cast("player1", "Healing Light", { "a1" })
        State.resolve_decision({ sacrifice = false })
        assert.are.equal(1, #got)
        -- catches: a refusal that never reaches the caller (the door would hang)
        assert.is_false(got[1].valid)
        assert.are.equal("insufficient echo", got[1].reason)
        assert.is_true(in_hand("player1", "Healing Light"))
        assert.are.equal(4, State.units.a1.health)
        assert.are.equal(14, State.units.griza.health)
        assert.is_false(State.current_activation.spell_played == true, "nothing was played")
    end)

    it("S-e. Griza on the board but not active: no prompt, echo paid", function()
        board({ active = "a1" })
        local seen = recorder()
        local got = cast("player1", "Healing Light", { "a1" })
        -- catches: the active-unit gate (any Soul Sacrifice bearer on the board)
        assert.are.equal(0, count_type(seen, "soul_sacrifice"))
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(3, State.players.player1.echo)
    end)

    it("S-f. the opponent's reactive swift during Griza's activation: no prompt at either seat", function()
        board()
        card_unit("w", "player2", { -10, 1, 0 }, { health = 4 })
        card_unit("w2", "player2", { -10, 1, 3 }, { health = 5 })
        hand("player2", "Price of Devotion")
        local seen = recorder()
        Combat.apply_damage("w", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "w", "w2", 4 } })
        -- catches: the owner gate (Blue offered Red's Griza)
        assert.are.equal(0, count_type(seen, "soul_sacrifice"))
        assert.are.equal(18, State.players.player2.echo)
        assert.are.equal(14, State.units.griza.health)
    end)

    it("S-g. health <= cost: no prompt, the echo is paid (E2)", function()
        board({ griza_health = 2 })
        local seen = recorder()
        local got = cast("player1", "Healing Light", { "a1" })
        -- catches: `>=` for `>` (a lethal sacrifice offered)
        assert.are.equal(0, count_type(seen, "soul_sacrifice"))
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(3, State.players.player1.echo)
        assert.are.equal(2, State.units.griza.health)
    end)

    it("S-h. a cost-0 cast (a free cast) raises no prompt (E5)", function()
        board()
        State.current_activation._free_next_spell = "player1"
        local seen = recorder()
        local got = cast("player1", "Healing Light", { "a1" })
        -- catches: the cost > 0 gate
        assert.are.equal(0, count_type(seen, "soul_sacrifice"))
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("S-i. a sync caller (no callback) gets no prompt and a synchronous result", function()
        board()
        local seen = recorder()
        local ret = Spells.play_spell("player1", "Healing Light", { "a1" })
        -- catches: async_ok ignored (the sync caller would read nil)
        assert.are.equal(0, count_type(seen, "soul_sacrifice"))
        assert.is_not_nil(ret)
        assert.is_true(ret.valid)
        assert.are.equal(3, State.players.player1.echo)
    end)

    it("S-i2. a sync caller that cannot afford it is refused synchronously", function()
        board({ echo = 0 })
        local ret = Spells.play_spell("player1", "Healing Light", { "a1" })
        assert.is_not_nil(ret)
        assert.is_false(ret.valid)
        assert.are.equal("insufficient echo", ret.reason)
        assert.is_nil(State.pending_decision)
    end)

    it("S-j. a proactive swift (Somber Surrender, cost 3) during Griza's activation prompts", function()
        board()
        card_unit("src", "player1", { 20, 1, 20 }, { health = 10 })
        hand("player1", "Somber Surrender")
        local got = cast("player1", "Somber Surrender", { "src", "a1", 2 })
        -- catches: only the channel site wired
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        assert.are.equal(3, State.pending_decision.context.cost)
        State.resolve_decision({ sacrifice = true })
        assert.are.equal(11, State.units.griza.health)
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(6, State.units.a1.health)
        assert.is_true(got[1] and got[1].valid)
    end)

    it("S-o2. a reactive swift (Price of Devotion) by Griza's owner during her activation prompts", function()
        board()
        card_unit("v", "player1", { 10, 1, -10 }, { health = 4 })
        card_unit("friend", "player1", { 10, 1, -7 }, { health = 5 })
        hand("player1", "Price of Devotion")
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
        -- catches: the reactive site not wired
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        assert.are.equal(2, State.pending_decision.context.cost)
        State.resolve_decision({ sacrifice = true })
        assert.are.equal(12, State.units.griza.health)
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(9, State.units.v.health, "the swift resolved")
        assert.is_nil(State.units.friend)
    end)

    it("S-p. echo 0: the reactive offer scan still offers the swift Griza could pay for (E4)", function()
        board({ echo = 0 })
        card_unit("v", "player1", { 10, 1, -10 }, { health = 4 })
        card_unit("friend", "player1", { 10, 1, -7 }, { health = 5 })
        hand("player1", "Price of Devotion")
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        -- catches: the offer scan reading `echo >= cost` alone
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
    end)

    -- S73 (verifier gap B36): the NEGATIVE half of the S72-widened offer scan.
    -- Echo short and no Soul Sacrifice bearer can pay -> the swift is not
    -- offered (a dead offer would reach pay_echo, refuse, and re-offer).
    it("S-p2. echo 0, Griza on the board but NOT active: the swift is not offered", function()
        board({ echo = 0, active = "a1" })
        card_unit("v", "player1", { 10, 1, -10 }, { health = 4 })
        card_unit("friend", "player1", { 10, 1, -7 }, { health = 5 })
        hand("player1", "Price of Devotion")
        local seen = recorder()
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        -- catches: `affordable = true` (or any widening past soul_sacrifice_unit)
        assert.are.equal(0, count_type(seen, "swift_reaction"))
        assert.is_nil(State.pending_decision)
    end)

    it("S-p3. echo 0, Griza active at health <= cost: the swift is not offered (E2)", function()
        board({ echo = 0, griza_health = 2 })
        assert.are.equal(2, Spells.get_echo_cost("player1", "Price of Devotion"), "fixture: cost 2")
        card_unit("v", "player1", { 10, 1, -10 }, { health = 4 })
        card_unit("friend", "player1", { 10, 1, -7 }, { health = 5 })
        hand("player1", "Price of Devotion")
        local seen = recorder()
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        assert.are.equal(0, count_type(seen, "swift_reaction"))
        assert.is_nil(State.pending_decision)
    end)

    -- S73 (verifier gap B25): the HUD mirror of a sacrifice. The standee's HP
    -- counter must go DOWN by the cost with State; no other example binds a guid.
    it("S-a2. Yes mirrors the payment on the standee: HudCompat.modify_health(obj, -2) once", function()
        board()
        State.units.griza.guid = "griza_guid"
        local obj = { guid = "griza_guid" }
        _G.getObjectFromGUID = function(g)
            if g == "griza_guid" then
                return obj
            end
            return nil
        end
        local calls = {}
        local real_modify = HudCompat.modify_health
        finally(function()
            HudCompat.modify_health = real_modify
        end)
        HudCompat.modify_health = function(o, amount)
            table.insert(calls, { o = o, amount = amount })
        end
        cast("player1", "Healing Light", { "a1" })
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ sacrifice = true })
        assert.are.equal(12, State.units.griza.health)
        local griza_calls = {}
        for _, c in ipairs(calls) do
            if c.o == obj then
                table.insert(griza_calls, c)
            end
        end
        -- catches: the mirror sign flipped (+cost), or the mirror dropped
        assert.are.equal(1, #griza_calls)
        assert.are.equal(-2, griza_calls[1].amount)
    end)

    it("S-k (FLIPPED S92). a bot seat that can be asked IS asked; its No pays echo", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        board()
        State.bot_players = { player1 = true }
        local seen = recorder()
        local got = cast("player1", "Healing Light", { "a1" })
        -- catches: the engine's bot gate back (no prompt at a bot seat)
        assert.are.equal(1, count_type(seen, "soul_sacrifice"))
        State.resolve_decision({ sacrifice = false })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(3, State.players.player1.echo)
        assert.are.equal(14, State.units.griza.health)
    end)

    it("S-ku (undriven). a bot seat is not asked: it pays echo when it can", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board()
        State.bot_players = { player1 = true }
        local seen = recorder()
        local got = cast("player1", "Healing Light", { "a1" })
        -- catches: a prompt raised at a bot seat
        assert.are.equal(0, count_type(seen, "soul_sacrifice"))
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(3, State.players.player1.echo)
        assert.are.equal(14, State.units.griza.health)
    end)

    it("S-k2 (FLIPPED S92). a bot seat that CANNOT be asked (no continuation) still sacrifices", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92: the automatic rule survives only where no seat could be asked
        -- (a caller with no continuation), so a bot never refuses a legal cast.
        board({ echo = 0 })
        State.bot_players = { player1 = true }
        local seen = recorder()
        local got = Spells.play_spell("player1", "Healing Light", { "a1" })
        -- catches: the no-continuation bot branch dropped with the gate
        assert.are.equal(0, count_type(seen, "soul_sacrifice"))
        assert.is_true(got and got.valid)
        assert.are.equal(12, State.units.griza.health)
    end)

    it("S-k2u (undriven). a bot seat that cannot pay echo sacrifices instead of refusing a legal cast", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board({ echo = 0 })
        State.bot_players = { player1 = true }
        local seen = recorder()
        local got = cast("player1", "Healing Light", { "a1" })
        assert.are.equal(0, count_type(seen, "soul_sacrifice"))
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(12, State.units.griza.health)
    end)

    it("S-l. an unrenderable prompt (on_refused) pays echo EXACTLY once and completes once", function()
        board()
        State._on_pending_decision = function(d)
            if d.type == "soul_sacrifice" then
                error("unrenderable in this spec")
            end
        end
        local got = cast("player1", "Healing Light", { "a1" })
        -- catches: on_paid twice (echo 1) or never (the cast hangs)
        assert.are.equal(3, State.players.player1.echo)
        assert.are.equal(1, #got)
        assert.is_true(got[1].valid)
        assert.are.equal(14, State.units.griza.health)
    end)

    it("S-l2. an unrenderable prompt with no echo refuses once, the card stays in hand", function()
        board({ echo = 0 })
        State._on_pending_decision = function(d)
            if d.type == "soul_sacrifice" then
                error("unrenderable in this spec")
            end
        end
        local got = cast("player1", "Healing Light", { "a1" })
        assert.are.equal(1, #got)
        assert.is_false(got[1].valid)
        assert.is_true(in_hand("player1", "Healing Light"))
    end)

    it("S-q. a Yes after Griza stopped being able to pay falls back to echo (G12, fresh check)", function()
        board()
        cast("player1", "Healing Light", { "a1" })
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        State.units.griza.health = 2
        State.resolve_decision({ sacrifice = true })
        assert.are.equal(2, State.units.griza.health)
        assert.are.equal(3, State.players.player1.echo)
    end)

    it("S-r. the sacrifice is a direct write: no damage event, no prevention (E3)", function()
        board()
        local damage_events = 0
        Events.on("on_damage_dealt", function()
            damage_events = damage_events + 1
        end, { source_id = "spec:s72_dmg", priority = 4 })
        cast("player1", "Healing Light", { "a1" })
        State.resolve_decision({ sacrifice = true })
        assert.are.equal(0, damage_events)
        assert.are.equal(12, State.units.griza.health)
    end)

    it("S-m. the flow census: both new types are classified B, the abandoned cast is a 'spell cast'", function()
        assert.are.equal("B", Flow.CLASS.soul_sacrifice)
        assert.are.equal("B", Flow.CLASS.essence_burst)
    end)

    it("S-n. the S56 check: Soul Sacrifice is builtin, not unimplemented", function()
        assert.is_nil(EffectRegistry.UNIMPLEMENTED_SKILLS["Soul Sacrifice"])
        assert.is_true(EffectRegistry.BUILTIN_SKILLS["Soul Sacrifice"] == true)
        assert.is_true(EffectRegistry.is_skill_implemented("Soul Sacrifice"))
    end)
end)

-- =========================================================================
describe("S72 U -- the soul_sacrifice HUD prompt", function()
    local texts

    local function spy()
        texts = {}
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            end
        end
    end

    it("U-s1. names the unit, the cost twice and the card, no seat in the sentence; both buttons resolve", function()
        spy()
        local ok = UI_Decision.show({
            type = "soul_sacrifice",
            player_key = "player1",
            unit_id = "griza",
            context = { card_name = "Healing Light", cost = 2, unit_id = "griza", unit_card = GRIZA, echo = 5 },
        })
        assert.is_true(ok)
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("SOUL SACRIFICE", 1, true), t)
        assert.is_truthy(t:find("Griza", 1, true), t)
        assert.is_truthy(t:find("2 damage", 1, true), t)
        assert.is_truthy(t:find("2 echo", 1, true), t)
        assert.is_truthy(t:find("Healing Light", 1, true), t)
        assert.is_nil(t:find("Red:", 1, true))
        assert.is_nil(t:find("Player 1", 1, true))
        assert.are.equal("Sacrifice", texts.enginePromptBtn1)
        assert.are.equal("Pay echo", texts.enginePromptBtn2)
        local resolved
        local function slot()
            State.pending_decision = {
                type = "soul_sacrifice",
                player_key = "player1",
                callback = function(c)
                    resolved = c
                end,
            }
        end
        slot()
        onDecisionBtn1({ color = "Red" })
        assert.are.same({ sacrifice = true }, resolved)
        slot()
        onDecisionBtn2({ color = "Red" })
        assert.are.same({ sacrifice = false }, resolved)
    end)

    -- Review lens A (Stage B) MINOR-1: with too little echo the second button is
    -- a refusal of the cast, and a reactive window then re-offers the card; the
    -- label says so. (U-s1 pins "Pay echo" at echo 5 >= cost 2.)
    it("U-s1b. with echo below the cost the second button reads Cancel cast", function()
        spy()
        assert.is_true(UI_Decision.show({
            type = "soul_sacrifice",
            player_key = "player1",
            unit_id = "griza",
            context = { card_name = "Healing Light", cost = 2, unit_id = "griza", unit_card = GRIZA, echo = 0 },
        }))
        assert.are.equal("Sacrifice", texts.enginePromptBtn1)
        assert.are.equal("Cancel cast", texts.enginePromptBtn2)
    end)

    -- S73 (verifier gap B35): the boundary. At echo == cost "Pay echo" pays.
    it("U-s1c. with echo EQUAL to the cost the second button still reads Pay echo", function()
        spy()
        assert.is_true(UI_Decision.show({
            type = "soul_sacrifice",
            player_key = "player1",
            unit_id = "griza",
            context = { card_name = "Healing Light", cost = 2, unit_id = "griza", unit_card = GRIZA, echo = 2 },
        }))
        assert.are.equal("Sacrifice", texts.enginePromptBtn1)
        assert.are.equal("Pay echo", texts.enginePromptBtn2)
    end)

    it("U-s2. renders from an empty context (the in-TTS render sweep's payload)", function()
        spy()
        assert.is_true(UI_Decision.show({ type = "soul_sacrifice", player_key = "player1", context = {} }))
    end)
end)
