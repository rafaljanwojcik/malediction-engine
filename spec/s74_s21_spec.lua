-- S74 / register S-21: two cost-side defects (S72 review lens C).
--
-- 1. SPELL FOCUS (SKILL_DB): "The next spell you play this activation costs 1
--    fewer echo." The resolver raises `State.current_activation.
--    spell_focus_active`; `Spells.get_echo_cost` read it with no owner check,
--    so the NON-Focus seat's reactive swift in the same window was discounted
--    too. "You" is the owner of the activating unit.
--
-- 2. DIMENSION BREACH's unit picker ("Play a unit and deploy it anywhere on the
--    battlefield"): the filter is echo affordability -- echo minus the spell's
--    own cost must cover the unit, because the resolver deducts the unit's echo
--    AFTER play_spell took the spell's. Contract G38 (E4) made a cast echo
--    cannot cover legal while the active Soul Sacrifice bearer could pay it
--    with health; when she does, the echo stays whole for the unit. The filter
--    did not know, so it hid a unit the cast could deploy.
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
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
end)

after_each(function()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    _tts_mock.restore()
end)

-- =========================================================================
-- Fixtures: real CARD_DB rows
-- =========================================================================

local GRIZA = "Griza, Lingering Wound" -- 14 HP seeker: Soul Sacrifice
local FOCUS = "Liastrum Accumulator" -- unit, echo 3: Spell Focus 1 (+ Catalyst)
local OTHER = "Boneclaw Raider" -- unit, echo 6: no cost skill
local CHEAP = "Liastrum Accumulator" -- the unit Dimension Breach deploys (echo 3)
local SWIFT = "Retribution" -- swift, echo 3

local function card_unit(id, owner, pos, opts)
    opts = opts or {}
    local card_name = opts.card_name or OTHER
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    -- An attachment's printed skills (e.g. Seal of the Nexi), read off its row.
    if opts.attachment then
        for _, s in ipairs(CARD_DB[opts.attachment].skills or {}) do
            table.insert(skills, { name = s.name, level = s.level })
        end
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

local function db_filter(pk, name)
    local slot = Spells.DEFINITIONS["Dimension Breach"].target_slots[1]
    return slot.card_filter(CARD_DB[name], name, {}, {}, pk)
end

-- =========================================================================
-- 1. Spell Focus is the Focus seat's discount only
-- =========================================================================

describe("S74 S-21 (1): Spell Focus discounts only the Focus seat's spells", function()
    local function focus_board(owner)
        card_unit("foc", owner, { 0, 1, 0 }, { card_name = FOCUS })
        card_unit("p1o", "player1", { 20, 1, 20 })
        card_unit("p2o", "player2", { -20, 1, -20 })
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        Engagement.update()
        activate("foc")
        -- The real skill door, not a hand-set flag.
        APSkills.use_skill("foc", "Spell Focus", {}, function() end)
        assert.is_true(State.current_activation.spell_focus_active == true, "fixture: Spell Focus did not fire")
    end

    it("fixture: the cards carry what the examples assume", function()
        local has_focus = false
        for _, s in ipairs(CARD_DB[FOCUS].skills or {}) do
            if s.name == "Spell Focus" then
                has_focus = true
            end
        end
        assert.is_true(has_focus)
        assert.are.equal("swift", CARD_DB[SWIFT].card_type)
        assert.are.equal(3, Spells.DEFINITIONS[SWIFT].echo_cost)
    end)

    it("F1. Red used Spell Focus: Blue's reactive swift in the same window pays FULL price", function()
        focus_board("player1")
        -- catches: the owner check dropped (any seat discounted) -- the S-21 defect
        assert.are.equal(3, Spells.get_echo_cost("player2", SWIFT))
    end)

    it("F2. Red used Spell Focus: Red's own spell is still discounted", function()
        focus_board("player1")
        -- catches: the WRONG owner (the discount moved to the opponent) or removed
        assert.are.equal(2, Spells.get_echo_cost("player1", SWIFT))
        assert.are.equal(3, Spells.get_echo_cost("player1", "Dimension Breach"))
    end)

    it("F3. Blue's Focus unit: the mirror -- Blue discounted, Red full price", function()
        focus_board("player2")
        -- catches: an owner test hard-wired to player1 / the initiative seat
        assert.are.equal(2, Spells.get_echo_cost("player2", SWIFT))
        assert.are.equal(3, Spells.get_echo_cost("player1", SWIFT))
    end)

    it("F4. Blue's swift is offered/priced at full: 2 echo cannot buy it", function()
        focus_board("player1")
        State.players.player2.echo = 2
        -- The price feeds every affordability gate; a discounted Blue would
        -- read 2 >= 2 here.
        local cost = Spells.get_echo_cost("player2", SWIFT)
        assert.is_true(State.players.player2.echo < cost)
    end)

    it("F5. end to end: Blue casts an any-time swift through the real door and is CHARGED full price", function()
        focus_board("player1")
        table.insert(State.players.player2.hand, "Drown in Oblivion")
        local r = Spells.play_spell("player2", "Drown in Oblivion", {})
        assert.is_true(r and r.valid, "fixture: Blue's swift must be castable here: " .. tostring(r and r.reason))
        -- catches: the owner check dropped (Blue charged 1, not 2)
        assert.are.equal(8, State.players.player2.echo, "Blue paid the printed 2")
        -- The swift door (SpellsSwift's play_spell wrapper) spends the Focus
        -- only for the seat it discounts (Spells.consume_spell_focus), so
        -- Red's discount is still there after Blue's cast.
        assert.are.equal(2, Spells.get_echo_cost("player1", SWIFT), "Red's discount survives")
    end)
end)

-- =========================================================================
-- 2. Dimension Breach's unit filter knows Soul Sacrifice can pay the spell
-- =========================================================================

describe("S74 S-21 (2): Dimension Breach's unit filter consults Soul Sacrifice (G38 E4)", function()
    ---Griza (Red) active unless `opts.active` names another unit; Red has
    ---`echo` echo; a non-Griza Red unit `r2` stands far off.
    local function griza_board(opts)
        opts = opts or {}
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA, health = opts.griza_health })
        card_unit("r2", "player1", { 20, 1, 20 })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = opts.echo or 5
        State.players.player2.echo = 20
        Engagement.update()
        activate(opts.active or "griza")
    end

    it("fixture: the cards carry what the examples assume", function()
        local has_sac = false
        for _, s in ipairs(CARD_DB[GRIZA].skills or {}) do
            if s.name == "Soul Sacrifice" then
                has_sac = true
            end
        end
        assert.is_true(has_sac)
        assert.are.equal(14, Bridge._map_card_stats(CARD_DB[GRIZA]).hp)
        assert.are.equal(4, Spells.DEFINITIONS["Dimension Breach"].echo_cost)
        assert.are.equal(3, CARD_DB[CHEAP].echo_cost)
    end)

    it("D1. Griza active, echo 5: the 3-echo unit is offered (she pays the 4 with health)", function()
        griza_board({ echo = 5 })
        -- 5 - 4 = 1 < 3 in echo alone; with the sacrifice the 5 stays whole.
        -- catches: the Soul Sacrifice term dropped (the S-21 defect)
        assert.is_true(db_filter("player1", CHEAP))
    end)

    it("D2. Griza active, echo 2: still not offered -- the unit's own echo is never sacrificed", function()
        griza_board({ echo = 2 })
        -- catches: the widening reading 'Griza can pay' as 'affordable' outright
        assert.is_false(db_filter("player1", CHEAP))
    end)

    it("D3. Griza on the board but NOT active: the echo-only reading stands", function()
        griza_board({ echo = 5, active = "r2" })
        assert.is_false(db_filter("player1", CHEAP))
    end)

    it("D4. Griza active at health 4 (<= the cost, E2): not offered", function()
        griza_board({ echo = 5, griza_health = 4 })
        assert.is_false(db_filter("player1", CHEAP))
    end)

    it("D5. the other gates stand: a channel is never offered, an echo-affordable unit still is", function()
        griza_board({ echo = 5 })
        assert.is_false(db_filter("player1", "Dimension Breach"))
        State.players.player1.echo = 20
        assert.is_true(db_filter("player1", OTHER))
    end)

    it("D6. a BOT seat at echo 5 sacrifices (the seam prices the unit's reserve), so the unit IS offered", function()
        griza_board({ echo = 5 })
        State.bot_players = { player1 = true }
        -- S74 revS MINOR-1 (owner ruling): the bot pays echo only when echo
        -- still covers the unit afterwards (5 - 4 = 1 < 3), else sacrifices --
        -- so it is offered what a human seat is offered. (This example read
        -- the reverse before that ruling.)
        assert.is_true(db_filter("player1", CHEAP))
    end)

    it("D7. a BOT seat with echo 3 (< the spell's 4) sacrifices, so the unit IS offered", function()
        griza_board({ echo = 3 })
        State.bot_players = { player1 = true }
        assert.is_true(db_filter("player1", CHEAP))
    end)

    it("D8. end to end: the offered unit really deploys when Griza pays with health", function()
        griza_board({ echo = 5 })
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, CHEAP)
        local got = {}
        Spells.play_spell("player1", "Dimension Breach", { CHEAP, { 5, 1, 5 } }, function(r)
            table.insert(got, r)
        end)
        local d = State.pending_decision
        assert.is_table(d, "the soul_sacrifice prompt was not raised")
        assert.are.equal("soul_sacrifice", d.type)
        State.resolve_decision({ sacrifice = true })
        assert.are.equal(10, State.units.griza.health, "Griza paid the spell's 4")
        assert.are.equal(2, State.players.player1.echo, "5 echo - the unit's 3")
        local deployed = false
        for _, u in pairs(State.units) do
            if u.card_name == CHEAP and u.owner == "player1" then
                deployed = true
            end
        end
        assert.is_true(deployed, "the unit the picker offered was deployed")
    end)
end)

-- =========================================================================
-- Follow-up 1: exactly ONE spell consumes the Focus -- channel or swift
-- =========================================================================
--
-- The channel door (_cast_after_payment) cleared the flag; both swift doors
-- (SpellsSwift's play_spell wrapper -> _proactive_swift_after_payment, and the
-- reactive _play_reactive_swift) did not, so a Focus seat's swift took the
-- discount and left it standing for the next spell.

describe("S74 S-21 follow-up 1: the swift doors consume Spell Focus", function()
    local function focus_board()
        card_unit("foc", "player1", { 0, 1, 0 }, { card_name = FOCUS })
        card_unit("p2o", "player2", { -20, 1, -20 })
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        Engagement.update()
        activate("foc")
        APSkills.use_skill("foc", "Spell Focus", {}, function() end)
        assert.is_true(State.current_activation.spell_focus_active == true, "fixture: Spell Focus did not fire")
    end

    it("C1. Red's proactive swift (Drown in Oblivion) takes the discount AND spends it", function()
        focus_board()
        table.insert(State.players.player1.hand, "Drown in Oblivion")
        local r = Spells.play_spell("player1", "Drown in Oblivion", {})
        assert.is_true(r and r.valid, tostring(r and r.reason))
        assert.are.equal(9, State.players.player1.echo, "the swift was discounted 2 -> 1")
        -- catches: the proactive swift door not consuming (the probe)
        assert.is_false(State.current_activation.spell_focus_active == true)
        assert.are.equal(4, Spells.get_echo_cost("player1", "Dimension Breach"), "the next spell pays full")
    end)

    it("C2. Red's REACTIVE swift during the Focus activation (Price of Devotion) spends it", function()
        focus_board()
        card_unit("v", "player1", { 10, 1, -10 }, { health = 4 })
        card_unit("friend", "player1", { 10, 1, -7 }, { health = 5 })
        table.insert(State.players.player1.hand, "Price of Devotion")
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
        assert.are.equal(9, State.players.player1.echo, "Price of Devotion was discounted 2 -> 1")
        assert.is_nil(State.units.friend, "fixture: the swift resolved")
        -- catches: the reactive swift door not consuming
        assert.is_false(State.current_activation.spell_focus_active == true)
    end)

    it("C3. Blue's swift during Red's Focus activation neither pays less nor spends Red's Focus", function()
        focus_board()
        table.insert(State.players.player2.hand, "Drown in Oblivion")
        local r = Spells.play_spell("player2", "Drown in Oblivion", {})
        assert.is_true(r and r.valid, tostring(r and r.reason))
        assert.are.equal(8, State.players.player2.echo)
        -- catches: the swift consumer left on the bare flag (any seat spends it)
        assert.is_true(State.current_activation.spell_focus_active == true)
    end)

    it("C4. a cast refused at payment (too little echo) leaves the Focus standing", function()
        focus_board()
        State.players.player1.echo = 0
        table.insert(State.players.player1.hand, "Drown in Oblivion")
        local r = Spells.play_spell("player1", "Drown in Oblivion", {})
        assert.is_false(r and r.valid == true, "fixture: 0 echo cannot pay 1")
        -- catches: the flag cleared BEFORE the payment settled
        assert.is_true(State.current_activation.spell_focus_active == true)
    end)

    it("C5. the channel door still spends it once: a channel, then a swift at full price", function()
        focus_board()
        State.players.player1.echo = 20
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, CHEAP)
        local r = Spells.play_spell("player1", "Dimension Breach", { CHEAP, { 5, 1, 5 } })
        assert.is_true(r and r.valid, tostring(r and r.reason))
        assert.are.equal(20 - 3 - 3, State.players.player1.echo, "DB discounted 4 -> 3, the unit 3")
        assert.are.equal(3, Spells.get_echo_cost("player1", SWIFT))
    end)
end)

-- =========================================================================
-- Follow-up 2: the soul_sacrifice No is "Cancel cast" when echo cannot cover
-- the spell AND what its own resolution then spends (Dimension Breach's unit)
-- =========================================================================

describe("S74 S-21 follow-up 2: Dimension Breach at the soul_sacrifice prompt", function()
    local texts
    local function spy()
        texts = {}
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            end
        end
    end

    local function griza_db(echo)
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = echo
        State.players.player2.echo = 20
        Engagement.update()
        activate("griza")
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, CHEAP)
    end

    local function in_hand(name)
        for _, c in ipairs(State.players.player1.hand) do
            if c == name then
                return true
            end
        end
        return false
    end

    local function deployed()
        for _, u in pairs(State.units) do
            if u.card_name == CHEAP and u.owner == "player1" then
                return true
            end
        end
        return false
    end

    local function cast_db()
        local got = {}
        Spells.play_spell("player1", "Dimension Breach", { CHEAP, { 5, 1, 5 } }, function(r)
            table.insert(got, r)
        end)
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        return got
    end

    it("R1. echo 5 (4 + 3 = 7 needed): the second button reads Cancel cast", function()
        griza_db(5)
        cast_db()
        spy()
        assert.is_true(UI_Decision.show(State.pending_decision))
        -- catches: the reserve not reaching the prompt (it read "Pay echo")
        assert.are.equal("Cancel cast", texts.enginePromptBtn2)
    end)

    it("R2. Yes deploys: Griza pays 4 health, the unit 3 echo", function()
        griza_db(5)
        local got = cast_db()
        State.resolve_decision({ sacrifice = true })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(10, State.units.griza.health)
        assert.are.equal(2, State.players.player1.echo)
        assert.is_true(deployed())
    end)

    it("R3. No cancels: nothing spent, both cards in hand, nothing deployed", function()
        griza_db(5)
        local got = cast_db()
        State.resolve_decision({ sacrifice = false })
        -- catches: the No paying 4 echo and the resolver then silently refusing the unit
        assert.is_false(got[1] and got[1].valid == true, "the cast is refused")
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(14, State.units.griza.health)
        assert.is_true(in_hand("Dimension Breach"))
        assert.is_true(in_hand(CHEAP))
        assert.is_false(deployed())
    end)

    it("R4. a junk answer cancels the same way", function()
        griza_db(5)
        local got = cast_db()
        State.resolve_decision("banana")
        assert.is_false(got[1] and got[1].valid == true)
        assert.are.equal(5, State.players.player1.echo)
        assert.is_true(in_hand("Dimension Breach"))
    end)

    it("R5. a refused / displaced prompt (on_refused) cancels the same way", function()
        griza_db(5)
        local got = cast_db()
        local d = State.pending_decision
        State.pending_decision = nil
        d.on_refused()
        assert.is_false(got[1] and got[1].valid == true)
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(14, State.units.griza.health)
        assert.is_true(in_hand("Dimension Breach"))
    end)

    it("R6. echo 7 covers both: the button reads Pay echo and No pays echo and deploys", function()
        griza_db(7)
        local got = cast_db()
        spy()
        assert.is_true(UI_Decision.show(State.pending_decision))
        -- catches: the reserve over-applied (an off-by-one would cancel here)
        assert.are.equal("Pay echo", texts.enginePromptBtn2)
        State.resolve_decision({ sacrifice = false })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(0, State.players.player1.echo)
        assert.are.equal(14, State.units.griza.health)
        assert.is_true(deployed())
    end)

    it("R7. a spell with no resolution echo need keeps the old No (Healing Light at echo 2 pays)", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA })
        card_unit("a1", "player1", { 10, 1, 10 }, { health = 4 })
        State.players.player1.echo = 2
        Engagement.update()
        activate("griza")
        table.insert(State.players.player1.hand, "Healing Light")
        local got = {}
        Spells.play_spell("player1", "Healing Light", { "a1" }, function(r)
            table.insert(got, r)
        end)
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        assert.are.equal(2, State.pending_decision.context.echo, "context.echo unchanged with no reserve")
        State.resolve_decision({ sacrifice = false })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(0, State.players.player1.echo)
    end)
end)

-- =========================================================================
-- Follow-up 2b: Answer the Call has the SAME shape (its resolver deducts the
-- unit's echo after the payment) -- the briefing named Dimension Breach only
-- =========================================================================

describe("S74 S-21 follow-up 2b: Answer the Call shares the filter and the reserve", function()
    local function griza_atc(echo)
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA })
        card_unit("p2u", "player2", { 1.5, 1, 0 })
        State.players.player1.echo = echo
        State.players.player2.echo = 20
        Engagement.update()
        activate("griza")
        table.insert(State.players.player1.hand, "Answer the Call")
        table.insert(State.players.player1.hand, CHEAP)
    end

    local function atc_filter(pk, name)
        local slot = Spells.DEFINITIONS["Answer the Call"].target_slots[1]
        return slot.card_filter(CARD_DB[name], name, {}, {}, pk)
    end

    it("A1. Griza active, echo 4 (2 + 3 = 5 needed): the 3-echo unit is offered", function()
        griza_atc(4)
        assert.are.equal(2, Spells.DEFINITIONS["Answer the Call"].echo_cost)
        -- catches: Answer the Call's filter left on the echo-only reading
        assert.is_true(atc_filter("player1", CHEAP))
    end)

    it("A2. echo 4: No at the soul_sacrifice prompt cancels, nothing spent", function()
        griza_atc(4)
        local got = {}
        Spells.play_spell("player1", "Answer the Call", { CHEAP, "griza", { 0, 1, 2 } }, function(r)
            table.insert(got, r)
        end)
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ sacrifice = false })
        -- catches: Answer the Call carrying no echo_reserve (No paid 2 echo)
        assert.is_false(got[1] and got[1].valid == true)
        assert.are.equal(4, State.players.player1.echo)
        assert.are.equal(14, State.units.griza.health)
    end)
end)

-- =========================================================================
-- Follow-up 1b: a cast refused AT PAYMENT (after validation passed) leaves the
-- Focus standing -- Griza carrying Seal of the Nexi (attachment: Empower Spell
-- + Spell Focus), so the soul_sacrifice prompt sits between validation and
-- payment
-- =========================================================================

describe("S74 S-21 follow-up 1b: a refusal at payment does not spend the Focus", function()
    local function griza_focus(echo)
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA, attachment = "Seal of the Nexi" })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = echo
        State.players.player2.echo = 20
        Engagement.update()
        activate("griza")
        APSkills.use_skill("griza", "Spell Focus", {}, function() end)
        assert.is_true(State.current_activation.spell_focus_active == true, "fixture: Spell Focus did not fire")
    end

    it("P1. proactive swift at echo 0: validation passes (she could pay), No refuses -- the Focus stands", function()
        griza_focus(0)
        table.insert(State.players.player1.hand, "Drown in Oblivion")
        local got = {}
        Spells.play_spell("player1", "Drown in Oblivion", {}, function(r)
            table.insert(got, r)
        end)
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        assert.are.equal(1, State.pending_decision.context.cost, "priced with the Focus")
        State.resolve_decision({ sacrifice = false })
        assert.is_false(got[1] and got[1].valid == true, "fixture: 0 echo, No -> refused")
        -- catches: the swift door clearing the flag BEFORE the payment settled
        assert.is_true(State.current_activation.spell_focus_active == true)
    end)

    it("P2. Yes on the same swift: paid with health, and NOW the Focus is spent", function()
        griza_focus(0)
        table.insert(State.players.player1.hand, "Drown in Oblivion")
        local got = {}
        Spells.play_spell("player1", "Drown in Oblivion", {}, function(r)
            table.insert(got, r)
        end)
        State.resolve_decision({ sacrifice = true })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(13, State.units.griza.health)
        assert.is_false(State.current_activation.spell_focus_active == true)
    end)

    it("P3. Dimension Breach Cancel cast (echo 5 < 3 + 3) leaves the Focus standing", function()
        griza_focus(5)
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, CHEAP)
        local got = {}
        Spells.play_spell("player1", "Dimension Breach", { CHEAP, { 5, 1, 5 } }, function(r)
            table.insert(got, r)
        end)
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        assert.are.equal(3, State.pending_decision.context.cost, "4 less the Focus")
        State.resolve_decision({ sacrifice = false })
        assert.is_false(got[1] and got[1].valid == true, "5 - 3 = 2 cannot cover the 3-echo unit: cancelled")
        assert.are.equal(5, State.players.player1.echo)
        assert.is_true(State.current_activation.spell_focus_active == true)
    end)
end)
