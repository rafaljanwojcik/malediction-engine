-- S288: December 2026 FAQ, batch 1 -- the entries whose answer is unambiguous.
--
-- Each describe block quotes its FAQ entry (docs/reference/faq_december2026.md). Every fixture unit and card is a
-- REAL CARD_DB row. Authority: card text > FAQ > owner rulings (docs/decisions.md, "December 2026 FAQ, batch 1").

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite: ACC 2, POW 4/2, HP 12, SPD 6, RNG 0
local MASHR = "Mashr"
local SCHOLAR = "Conclave Scholar" -- Empower Spell 1; ACC 1, POW 3/1, HP 8, RNG 6
local SHAMAN = "Woe-Caster Shaman" -- Witchcraft; ACC 3, POW 4/2, HP 14, RNG 4
local FILLER = "Healing Light"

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

local said

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    State.current_phase = "action"
    State.round = 2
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
        State.players[pk].deck = { FILLER, FILLER, FILLER }
    end
    UI_Decision.hide()
    said = {}
    stub(Phases, "_prompt_action", function() end)
    stub(_G, "printToAll", function(m)
        said[#said + 1] = tostring(m)
    end)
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
    Combat._die_override = 15
    Combat._die_override_persist = true
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function said_line(needle)
    for _, m in ipairs(said) do
        if m:find(needle, 1, true) then
            return true
        end
    end
    return false
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local res = Actions.begin_activation(uid)
    assert.is_true(res and res.valid or false, "fixture: activation opens: " .. tostring(res and res.reason))
end

local function attack(a, t, kind)
    local res
    Actions.perform_attack(a, t, kind or "melee", function(r)
        res = r
    end)
    return res
end

-- =====================================================================================================================
-- 1. ANDRAVON (p19)
-- =====================================================================================================================
describe("S288 item 1 -- ANDRAVON: Frailty and Andravon's Protection", function()
    -- FAQ p19: "Q: If an ally you own with the Frailty 2 ability would suffer 3 damage (before applying Frailty),
    -- would using Andravon's Protection trigger Divine Retribution? A: Yes. Follow-up Question: If the damage is
    -- fully prevented, does the unit still suffer the extra damage from Frailty? A: No."
    local function board(dr)
        Legacies.register("player2", "Andravon's Protection")
        Legacies.register("player2", "Divine Retribution")
        card_unit("att", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("al", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("att")
        -- Writhing Pain (real card), cast by Red on Blue's unit: Frailty 2 this activation.
        State.players.player1.hand = { "Writhing Pain" }
        State.players.player2.hand = { RAIDER }
        State._decision_auto_resolver = function(d)
            if d.type == "andravons_protection" then
                return { card_name = RAIDER }
            end
            if d.type == "divine_retribution" then
                dr.n = dr.n + 1
                return { attack = false }
            end
            return nil
        end
        local cast_ok = nil
        Spells.play_spell("player1", "Writhing Pain", { "al" }, function(r)
            cast_ok = r
        end)
        assert.is_truthy(cast_ok, "fixture: Writhing Pain resolved: " .. chat())
    end

    it(
        "A1. 3 damage with Frailty 2: Andravon prevents all of it, no Frailty damage, Divine Retribution triggers",
        function()
            local dr = { n = 0 }
            board(dr)
            local done = false
            Combat.apply_damage("al", 3, { source = "attack", source_unit_id = "att" }, function()
                done = true
            end)
            assert.is_true(done, chat())
            assert.are.equal(0, #State.players.player2.hand, "fixture: the card was discarded: " .. chat())
            assert.are.equal(12, State.units.al.health, "fully prevented: no Frailty damage. chat:\n" .. chat())
            assert.are.equal(1, dr.n, "Divine Retribution triggers")
            assert.is_true(said_line("Andravon's Protection prevented 3 of 3"), chat())
        end
    )

    it("A2. 5 damage with Frailty 2: Andravon prevents 3 of the 5, the 2 left take Frailty's 2 (4 dealt)", function()
        local dr = { n = 0 }
        board(dr)
        Combat.apply_damage("al", 5, { source = "attack", source_unit_id = "att" }, function() end)
        assert.are.equal(12 - 4, State.units.al.health, chat())
        assert.are.equal(0, dr.n, "damage was dealt: no Divine Retribution")
        assert.is_true(said_line("Andravon's Protection prevented 3 of 5"), chat())
    end)

    it("A3. the prompt's figures are the damage before Frailty and what the discard removes", function()
        local dr = { n = 0 }
        board(dr)
        local seen = nil
        local real = State._decision_auto_resolver
        State._decision_auto_resolver = function(d)
            if d.type == "andravons_protection" then
                seen = { damage = d.context.damage, prevent = d.context.prevent }
            end
            return real(d)
        end
        Combat.apply_damage("al", 3, { source = "attack", source_unit_id = "att" }, function() end)
        assert.is_table(seen, chat())
        assert.are.equal(5, seen.damage, "the damage that would be dealt now (3 + Frailty 2)")
        assert.are.equal(5, seen.prevent, "a full prevention removes the Frailty extra too")
    end)

    it("A4. (S290) the prompt's text states the outcome line's figures: 3 of 3, Frailty adds nothing", function()
        local dr = { n = 0 }
        board(dr)
        local painted = {}
        stub(UI, "setAttribute", function(_, _, val)
            painted[#painted + 1] = tostring(val)
        end)
        local real = State._decision_auto_resolver
        State._decision_auto_resolver = function(d)
            if d.type == "andravons_protection" then
                UI_Decision._show_andravons_protection(d)
            end
            return real(d)
        end
        Combat.apply_damage("al", 3, { source = "attack", source_unit_id = "att" }, function() end)
        local text = table.concat(painted, "\n")
        assert.is_truthy(text:find("prevent 3 of 3 dmg", 1, true), text)
        assert.is_truthy(text:find("fully prevented: Frailty adds no damage", 1, true), text)
        assert.is_true(said_line("Andravon's Protection prevented 3 of 3"), chat())
    end)

    it("A5. (S290) a partial prevention: the prompt says 3 of 5 and what Frailty adds", function()
        local dr = { n = 0 }
        board(dr)
        local painted = {}
        stub(UI, "setAttribute", function(_, _, val)
            painted[#painted + 1] = tostring(val)
        end)
        local real = State._decision_auto_resolver
        State._decision_auto_resolver = function(d)
            if d.type == "andravons_protection" then
                UI_Decision._show_andravons_protection(d)
            end
            return real(d)
        end
        Combat.apply_damage("al", 5, { source = "attack", source_unit_id = "att" }, function() end)
        local text = table.concat(painted, "\n")
        assert.is_truthy(text:find("prevent 3 of 5 dmg", 1, true), text)
        assert.is_truthy(text:find("(Frailty adds 2)", 1, true), text)
    end)
end)

-- =====================================================================================================================
-- 2. TRAMPLE THROUGH (p32)
-- =====================================================================================================================
describe("S288 item 2 -- TRAMPLE THROUGH: the whole base of the shifting unit", function()
    -- FAQ p32: "Q: When determining which units are passed over during the shift granted by Trample Through, do I
    -- consider the entire base of the shifting unit rather than only the traced LoS? A: Yes."
    it("T1. a unit whose base the swept base crosses is passed over; one whose base it misses is not", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("on", "player2", { 3, 1, 0.3 }, RAIDER) -- centre near the line
        card_unit("edge", "player2", { 4.5, 1, 1.0 }, RAIDER) -- centre 1.0" off: the 0.75" bases overlap
        card_unit("clear", "player2", { 2, 1, -1.6 }, RAIDER) -- centre 1.6" off: the bases never meet
        local victims = Spells.trample_victims("a", { 0, 1, 0 }, { 6, 1, 0 })
        assert.are.same({ "on", "edge" }, victims, "nearest along the path first")
    end)

    it("T2. the cast damages the unit the base crosses, not the one it misses", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("edge", "player2", { 3, 1, 1.0 }, RAIDER)
        card_unit("clear", "player2", { 3, 1, -1.6 }, RAIDER)
        activate("a")
        State.players.player1.hand = { "Trample Through" }
        local res = Spells.play_spell("player1", "Trample Through", { "a", { 6, 1, 0 } })
        assert.is_true(res and res.valid ~= false, chat())
        assert.are.equal(12 - 3, State.units.edge.health, "passed over (base crossed): " .. chat())
        assert.are.equal(12, State.units.clear.health, "not passed over")
        assert.are.same({ 6, 1, 0 }, State.units.a.position)
    end)
end)

-- =====================================================================================================================
-- 3. EMPOWER SPELL (p36) / WITCHCRAFT (p42)
-- =====================================================================================================================
describe("S288 item 3 -- EMPOWER SPELL / WITCHCRAFT: no bonus on attacks a spell makes a unit perform", function()
    -- FAQ p36 (EMPOWER SPELL) and p42 (WITCHCRAFT): "Q: Does this ability increase the damage dealt by spells that
    -- make a unit perform an attack (such as Valorous Command)? A: No."
    it("E1. Trial of Stone cast by an Empower Spell bearer: neither swing is raised", function()
        card_unit("a", "player1", { 0, 1, 0 }, SCHOLAR)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("a")
        State.players.player1.hand = { "Trial of Stone" }
        local res = Spells.play_spell("player1", "Trial of Stone", { "a", "d" })
        assert.is_true(res and res.valid ~= false, chat())
        assert.are.equal(12 - 3, State.units.d.health, "the Scholar's swing: POW 3, no Empower: " .. chat())
        assert.are.equal(8 - 4, State.units.a.health, "the Raider's swing back: POW 4, no Empower")
    end)

    it("E2. Rebounding Throw by an Empower Spell bearer: the throw is not raised", function()
        card_unit("a", "player1", { 0, 1, 0 }, SCHOLAR)
        assert.is_true(EffectRegistry.equip_attachment("a", "Scout's Boots") ~= false, "fixture: an item")
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER)
        activate("a")
        State.players.player1.hand = { "Rebounding Throw" }
        Spells.play_spell("player1", "Rebounding Throw", { "a", "d", "Scout's Boots" })
        -- POW 3 hit + the throw's +2 POW = 5; Empower would make it 6.
        assert.are.equal(12 - 5, State.units.d.health, chat())
    end)

    it("E3. Trial of Stone cast by a Witchcraft bearer at half health: no +2", function()
        card_unit("a", "player1", { 0, 1, 0 }, SHAMAN, 7)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("a")
        State.players.player1.hand = { "Trial of Stone" }
        Spells.play_spell("player1", "Trial of Stone", { "a", "d" })
        assert.are.equal(12 - 4, State.units.d.health, "the Shaman's swing: POW 4, no Witchcraft: " .. chat())
    end)

    it("E4. control: Empower Spell still raises a damage spell the bearer's side plays", function()
        card_unit("a", "player1", { 0, 1, 0 }, SCHOLAR)
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER)
        activate("a")
        State.players.player1.hand = { "Liastrum Discharge" }
        Spells.play_spell("player1", "Liastrum Discharge", { "d" })
        assert.are.equal(12 - 3, State.units.d.health, "2 + Empower 1: " .. chat())
    end)
end)

-- =====================================================================================================================
-- 4. ARK OF LAMENTATION + RUSH OF SALVATION (p52)
-- =====================================================================================================================
describe("S288 item 4 -- ARK OF LAMENTATION + RUSH OF SALVATION: Warding Insight does not trigger", function()
    -- FAQ p52: "Q: Does Warding Insight trigger when I play Rush of Salvation to have another unit absorb damage
    -- from an attack? A: No."
    local function resolved(card_name)
        Legacies.register("player1", "Warding Insight")
        State.players.player1.deck = { MASHR, RAIDER }
        local seen = {}
        State._decision_auto_resolver = function(d)
            table.insert(seen, d.type)
            return nil
        end
        local conts = {}
        Events.fire("on_spell_resolved", {
            player_key = "player1",
            card_name = card_name,
            card_type = "swift",
            cancelled = false,
            continuations = conts,
        })
        Events.drain_continuations(conts, nil, "test")
        if State.pending_decision then
            table.insert(seen, State.pending_decision.type)
        end
        return table.concat(seen, ",")
    end

    it("W1. a resolved Rush of Salvation raises no Warding Insight", function()
        local s = resolved("Rush of Salvation")
        assert.is_nil(s:find("warding_insight", 1, true), s)
    end)

    it("W2. control: a resolved Ward of Valcaris still raises it", function()
        local s = resolved("Ward of Valcaris")
        assert.truthy(s:find("warding_insight", 1, true), s)
    end)
end)

-- =====================================================================================================================
-- 5. ENTRAP THE MIND + RING OF TIME (p44)
-- =====================================================================================================================
describe("S288 item 5 -- ENTRAP THE MIND + RING OF TIME: Spell Recall during Entrap's 2 AP", function()
    -- FAQ p44: "Q: While controlling an enemy through Entrap the Mind, can I use Spell Recall from a Ring of Time
    -- equipped to that enemy? A: Yes."
    local function board()
        card_unit("rc", "player1", { -10, 1, 0 }, MASHR, 1)
        card_unit("en", "player2", { 0, 1, 0 }, MASHR)
        assert.is_true(EffectRegistry.equip_attachment("en", "Ring of Time") ~= false, "fixture: relic equips")
        assert.is_truthy(EffectRegistry.has_skill("en", "Spell Recall"), "fixture: the enemy has Spell Recall")
        State.players.player1.discard = { "Healing Light" }
        activate("rc")
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "en"))
        for _, ga in ipairs(State.current_activation.granted_actions or {}) do
            if ga.unit_id == "en" then
                return ga
            end
        end
        error("fixture: no Entrap grant")
    end

    it("R1. the controlled enemy is offered Spell Recall inside the grant", function()
        local entry = board()
        local names = {}
        for _, s in ipairs(APSkills.get_grantable_skills("en", entry.ap_budget, entry)) do
            names[s.skill_name] = true
        end
        assert.is_true(names["Spell Recall"] == true)
        assert.is_nil(APSkills.grant_refusal(APSkills.DEFINITIONS["Spell Recall"], 2, entry))
    end)

    it(
        "R2. Red recalls Healing Light through the controlled enemy: it resolves as Red's, the 2 AP are spent",
        function()
            local entry = board()
            local ap_before = State.current_activation.ap
            local asked = {}
            local chosen = 0
            State._decision_auto_resolver = function(d)
                table.insert(asked, d.type)
                if d.type == "action_granted_ap_choose" then
                    chosen = chosen + 1
                    if chosen == 1 then
                        return { action = "skill", skill_name = "Spell Recall" }
                    end
                    return "end_granted"
                end
                if d.type == "action_select_skill_discard_spell" then
                    return { choice = "Healing Light", from_player = "player1" }
                end
                if d.type == "action_select_spell_target" then
                    return { targets = { "rc" } }
                end
                return nil
            end
            local closed = false
            Phases._run_granted_ap_action(entry, function()
                closed = true
            end)
            local s = table.concat(asked, ",")
            assert.is_true(closed, "the grant ended: " .. s .. "\n" .. chat())
            assert.are.equal(6, State.units.rc.health, "Red's ally recovered 5 (capped at 6): " .. s .. "\n" .. chat())
            assert.are.equal(0, #State.players.player1.discard, "the recalled card left the discard")
            assert.are.equal(0, entry.ap_budget or 0, "Spell Recall spent the grant's 2 AP")
            assert.are.equal(ap_before, State.current_activation.ap, "the active unit's own AP are untouched")
        end
    )

    it("R4. (S290) a cancelled Spell Recall pick re-raises the grant's prompt with its 2 AP unspent", function()
        local entry = board()
        local asked = {}
        local chosen = 0
        local budget_at_reraise = nil
        State._decision_auto_resolver = function(d)
            table.insert(asked, d.type)
            if d.type == "action_granted_ap_choose" then
                chosen = chosen + 1
                if chosen == 1 then
                    return { action = "skill", skill_name = "Spell Recall" }
                end
                budget_at_reraise = entry.ap_budget
                return "end_granted"
            end
            if d.type == "action_select_skill_discard_spell" then
                return { choice = "cancel" }
            end
            return nil
        end
        local closed = false
        Phases._run_granted_ap_action(entry, function()
            closed = true
        end)
        local s = table.concat(asked, ",")
        assert.are.equal(2, chosen, "the grant's prompt came back after the cancel: " .. s)
        assert.are.equal(2, budget_at_reraise, "no AP spent by the cancel: " .. s)
        assert.is_nil(Phases._action_mode, "the picker's mode is cleared")
        assert.is_true(closed, s)
        assert.are.same({ "Healing Light" }, State.players.player1.discard, "the card stays in the discard")
    end)

    it("R3. scope: a grant that is not Entrap the Mind still refuses Spell Recall (needs a picker)", function()
        local why = APSkills.grant_refusal(
            APSkills.DEFINITIONS["Spell Recall"],
            2,
            { unit_id = "x", action = "ap_action", ap_budget = 2 }
        )
        assert.truthy(why and why:find("picker", 1, true), tostring(why))
        local wail = APSkills.grant_refusal(
            APSkills.DEFINITIONS["Spell Recall"],
            2,
            { unit_id = "x", action = "ap_action", ap_budget = 2, last_wail = true }
        )
        assert.truthy(wail and wail:find("picker", 1, true), tostring(wail))
    end)
end)

-- =====================================================================================================================
-- 6. KNOCKBACK + SWARM (p51)
-- =====================================================================================================================
describe("S288 item 6 -- KNOCKBACK + SWARM: pushed out of engagement before damage, no Swarm POW", function()
    -- FAQ p51: "Q: If a unit with Knockback and Swarm pushes the defender out of engagement with all other allies
    -- before dealing damage, does the attacker still gain the [POW] bonus from Swarm? A: No."
    local function board(push)
        card_unit("a", "player1", { 0, 1, 0 }, "Dead-at-Arms")
        assert.is_true(EffectRegistry.equip_attachment("a", "Horned Helmet") ~= false)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("m", "player1", { 1.6, 1, 1.6 }, MASHR)
        activate("a")
        assert.is_true(Engagement.is_engaged_with("d", "m"), "fixture: d engaged with another ally")
        State._decision_auto_resolver = function(d)
            if d.type == "knockback_decision" then
                return { distance = push }
            end
            return {}
        end
        local res = attack("a", "d", "melee")
        assert.is_true(res and res.valid, tostring(res and res.reason))
        Engagement.update()
    end

    it("K1. a 4in push out of engagement: 3 + Power 1, no Swarm (4 dealt)", function()
        board(4)
        assert.is_false(Engagement.is_engaged_with("d", "m"), "the push took d out of engagement")
        assert.are.equal(12 - 4, State.units.d.health, chat())
    end)

    it("K2. control: no push, still engaged with the ally: Swarm counts (5 dealt)", function()
        board(0)
        assert.are.equal(12 - 5, State.units.d.health, chat())
    end)

    -- S290 (review of batch 1): the same on a SKILL attack. Cabra Mauler (Knockback 4, Wild Strike) beside Irynia
    -- and Aratan (Aura of Swarm 1: Swarm 1 for the other allies within 6in), the defender engaged with Irynia.
    local function wild_strike(push)
        card_unit("a", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("ia", "player1", { 1.6, 1, 1.6 }, "Irynia and Aratan")
        activate("a")
        assert.is_true(Engagement.is_engaged_with("d", "ia"), "fixture: d engaged with another ally")
        State._decision_auto_resolver = function(d)
            if d.type == "knockback_decision" then
                return { distance = push }
            end
            return {}
        end
        local res = nil
        APSkills.use_skill("a", "Wild Strike", { "d" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason) .. "\n" .. chat())
        Engagement.update()
    end

    it("K3. Wild Strike, a 4in push out of engagement: 3 + Wild Strike 2, no Swarm (5 dealt)", function()
        wild_strike(4)
        assert.is_false(Engagement.is_engaged_with("d", "ia"), "the push took d out of engagement")
        assert.are.equal(12 - 5, State.units.d.health, chat())
    end)

    it("K4. control: Wild Strike, no push: 3 + Swarm 1 + Wild Strike 2 (6 dealt)", function()
        wild_strike(0)
        assert.are.equal(12 - 6, State.units.d.health, chat())
    end)
end)

-- =====================================================================================================================
-- 7. MYSTIC REVERBERATION + CRACKLING TRAP (p49)
-- =====================================================================================================================
describe("S288 item 7 -- MYSTIC REVERBERATION + CRACKLING TRAP: no repeat", function()
    -- FAQ p49: "Q: If I play this spell while a unit with the Mystic Reverberation ability (such as Kar-Mamok) is
    -- exhausted, can I deal damage to another unit within 6"? A: No."
    it("M1. a Kar-Mamok struck by Crackling Trap is offered no Mystic Reverberation", function()
        card_unit("rc", "player1", { -20, 1, 20 }, RAIDER)
        State.add_test_husk({ husk_id = "husk_1", position = { 20, 1, 0 } })
        card_unit("k", "player1", { 17, 1, 0 }, "Kar-Mamok")
        card_unit("foe", "player2", { 20, 1, -2 }, RAIDER)
        card_unit("sub", "player2", { 13, 1, 0 }, RAIDER) -- out of the trap's 3in, within 6in of Kar-Mamok
        activate("rc")
        State.units.k.exhausted = true
        local seen = {}
        State._decision_auto_resolver = function(d)
            table.insert(seen, d.type)
            return nil
        end
        State.players.player1.hand = { "Crackling Trap" }
        Spells.play_spell("player1", "Crackling Trap", { "husk_1", "k", "foe" })
        local s = table.concat(seen, ",")
        if State.pending_decision then
            s = s .. "|" .. State.pending_decision.type
        end
        assert.is_nil(s:find("mystic_reverberation", 1, true), s)
        assert.are.equal(12, State.units.sub.health, "nothing repeated on the substitute")
        assert.is_true(said_line("[Mystic Reverberation] Crackling Trap cannot be reverberated"), chat())
    end)

    it("M2. scope: the other area spells keep their class (not part of this FAQ entry)", function()
        assert.are.equal("refused", MysticReverberation.CLASS["Crackling Trap"])
        assert.are.equal("aoe", MysticReverberation.CLASS["Corpse Explosion"])
        assert.are.equal("aoe", MysticReverberation.CLASS["Heartstab Blast"])
        assert.are.equal("aoe", MysticReverberation.CLASS["Nature's Wrath"])
    end)
end)

-- =====================================================================================================================
-- 8. TEMPEST SCEPTER + RECOIL (p50)
-- =====================================================================================================================
describe("S288 item 8 -- TEMPEST SCEPTER + RECOIL: each extra attack triggers Recoil", function()
    -- FAQ p50: "Q: Does each individual ranged attack performed through Tempest Scepter trigger Recoil? A: Yes."
    local function shoot(path_units)
        card_unit("at", "player1", { 0, 1, 0 }, "Athan, Prime Decimator")
        for i, x in ipairs(path_units) do
            card_unit("p" .. i, "player2", { x, 1, 0 }, RAIDER)
        end
        card_unit("en", "player2", { 10, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("at", "Tempest Scepter") ~= false)
        activate("at")
        State._decision_auto_resolver = function()
            return {}
        end
        local h0 = State.units.at.health
        local res = attack("at", "en", "ranged")
        assert.is_true(res and res.valid, tostring(res and res.reason) .. "\n" .. chat())
        for i = 1, #path_units do
            assert.is_true(State.units["p" .. i].health < 12, "fixture: path attack " .. i .. " landed: " .. chat())
        end
        return h0
    end

    it("TR1. one path unit: Recoil twice (the declared attack and the path attack)", function()
        local h0 = shoot({ 4 })
        assert.are.equal(h0 - 2, State.units.at.health, chat())
    end)

    it("TR2. two path units: Recoil three times", function()
        local h0 = shoot({ 3, 6 })
        assert.are.equal(h0 - 3, State.units.at.health, chat())
    end)
end)

-- =====================================================================================================================
-- 9. PULL + COUNTERATTACK (p52)
-- =====================================================================================================================
describe("S288 item 9 -- PULL + COUNTERATTACK: pulled into engagement by the hit, it may retaliate", function()
    -- FAQ p52: "Q: If an enemy with Counterattack is pulled into engagement with the attacker by the attack that
    -- scored a hit against it, can that enemy retaliate through Counterattack? A: Yes."
    local function shoot(start_x, pull)
        card_unit("w", "player1", { 0, 1, 0 }, "Momentum Weaver")
        card_unit("r", "player2", { start_x, 1, 0 }, "Armored Revenant")
        activate("w")
        local retaliations = 0
        Events.on("on_retaliation_resolved", function()
            retaliations = retaliations + 1
        end, { source_id = "spec:s288:pull" })
        State._decision_auto_resolver = function(d)
            if d.type == "knockback_decision" then
                return { distance = 0 }
            end
            if d.type == "pull_decision" then
                return { distance = pull }
            end
            if d.type == "retaliation_offer" then
                return { retaliate = true }
            end
            return {}
        end
        local res = attack("w", "r", "ranged")
        assert.is_true(res and res.valid, tostring(res and res.reason))
        Engagement.update()
        return function()
            return retaliations
        end
    end

    it("P1. pulled into engagement by the hit: the Revenant counterattacks once", function()
        local n = shoot(6, 5)
        assert.is_truthy(State.units.r, "the Revenant survived")
        assert.is_true(Engagement.is_engaged_with("w", "r"), "pulled into engagement")
        assert.are.equal(1, n(), chat())
    end)

    it("P2. pulled, but not into its reach: no retaliation", function()
        local n = shoot(6, 1)
        assert.is_false(Engagement.is_engaged_with("w", "r"))
        assert.are.equal(0, n(), chat())
    end)

    for _, pull in ipairs({ 0, 1 }) do
        it("P4. (S290) a pull of " .. pull .. "in says nothing about a retaliation the unit never had", function()
            local n = shoot(6, pull)
            assert.are.equal(0, n(), chat())
            for _, m in ipairs(said) do
                assert.is_nil(m:find("cannot retaliate", 1, true), chat())
            end
        end)
    end

    it(
        "P3. control: in reach at the hit, no pull: its free hit (shooting while engaged), then its Counterattack",
        function()
            local n = shoot(1.6, 0)
            assert.are.equal(2, n(), chat())
            local counters = 0
            for _, m in ipairs(said) do
                if m:find("Armored Revenant retaliates vs", 1, true) then
                    counters = counters + 1
                end
            end
            assert.are.equal(1, counters, chat())
        end
    )
end)

-- =====================================================================================================================
-- 10. ERRATA card texts (pp4-8)
-- =====================================================================================================================
describe("S288 item 10 -- December errata texts", function()
    it("C1. the stored texts read as the errata cards", function()
        assert.are.equal(
            "As an ally would suffer lethal damage, choose another ally within 6 inches to be defeated. If the chosen "
                .. "ally is defeated, prevent the damage that would be dealt to the original target and it recovers 5 "
                .. "health.",
            CARD_DB["Price of Devotion"].ability_text
        )
        assert.are.equal(
            "As a hit is scored against an ally, that hit becomes a graze. If it does, at the end of this activation "
                .. "that ally may perform a move without provoking retaliation.",
            CARD_DB["Disembody"].ability_text
        )
        assert.are.equal(
            "Choose a non-Seeker enemy to control. You may have that unit use up to 2AP to perform actions or use "
                .. "its abilities as if it were its own activation and it is an ally while using its actions and "
                .. "abilities. Then, return that unit to its owner's control.",
            CARD_DB["Entrap the Mind"].ability_text
        )
        assert.are.equal(
            "An opponent that has more cards in hand than you must discard one card at a time until they have the "
                .. "same number of cards in hand as you.",
            CARD_DB["Enforce Balance"].ability_text
        )
        assert.are.equal(
            "Choose an ally. Deal 3 damage to all other units nearby that ally. Push damaged units 2 inches away "
                .. "from it.",
            CARD_DB["Heartstab Blast"].ability_text
        )
    end)
end)

-- =====================================================================================================================
-- 11. Missing pins (no code change): FORCED MOVEMENT (p14), DEPLOY (p14), ACTIVATION (p11)
-- =====================================================================================================================
describe("S288 item 11 -- pins for December rulebook answers the engine already gives", function()
    it("F1. FORCED MOVEMENT: a push out of engagement provokes no retaliation", function()
        -- FAQ p14: "Q: Does pushing or pulling a unit provoke retaliation from enemies engaged with that unit? A: No."
        card_unit("att", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("m", "player1", { 1.6, 1, 1.6 }, RAIDER)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("d", "m"), "fixture")
        local rets = 0
        stub(Combat, "resolve_retaliation", function(_r, _t, cb)
            rets = rets + 1
            if cb then
                cb()
            end
        end)
        local raised = {}
        State._decision_auto_resolver = function(dd)
            table.insert(raised, dd.type)
            return nil
        end
        Movement.force_push("d", State.units.att.position, 4, { by = "player1" })
        Engagement.update()
        assert.is_false(Engagement.is_engaged_with("d", "m"), "the push took d out of engagement")
        assert.are.equal(0, rets, "no retaliation: " .. table.concat(raised, ","))
    end)

    it("F2. FORCED MOVEMENT: a pull out of engagement provokes no retaliation", function()
        card_unit("puller", "player1", { -6, 1, 0 }, RAIDER)
        card_unit("d2", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("e", "player1", { 3.2, 1, 0 }, RAIDER)
        local rets = 0
        stub(Combat, "resolve_retaliation", function(_r, _t, cb)
            rets = rets + 1
            if cb then
                cb()
            end
        end)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("d2", "e"), "fixture: d2 engaged with an enemy")
        Movement.force_pull("d2", State.units.puller.position, 4, 0, { puller_id = "puller", by = "player1" })
        Engagement.update()
        assert.is_false(Engagement.is_engaged_with("d2", "e"), "the pull took d2 out of engagement")
        assert.are.equal(0, rets)
    end)

    it("F3. FORCED MOVEMENT: Flying does not let a pushed unit pass over a tall obstacle", function()
        -- FAQ p14 / FLYING p36: "Q: Can a unit with Flying pass over obstacles while being pushed or pulled? A: No."
        card_unit("fly", "player2", { 0, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("fly", "Winged Sandals") ~= false, "fixture: an item")
        assert.is_truthy(EffectRegistry.has_skill("fly", "Flying"), "fixture: Flying")
        local poly = { { 2, -10 }, { 3, -10 }, { 3, 10 }, { 2, 10 } }
        Terrain.register_terrain({
            guid = "wall",
            card_name = "Test Wall",
            position = { 2.5, 0, 0 },
            footprint = Geometry.make_footprint({ poly }, { 2.5, 0 }, 0),
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
        local stop = Movement.forced_move_stop("fly", 1, 0, 6)
        assert.are.equal("terrain", stop.blocker_kind)
        assert.is_true(stop.distance_inches < 1.3, "stopped at the wall: " .. tostring(stop.distance_inches))
    end)

    it("D1. DEPLOY: in the action phase an item in hand cannot be played (no effect allows it)", function()
        -- FAQ p14: "Q: Can I play and equip an item to a unit being deployed during the action phase? A: No, unless
        -- an effect allows you to do so."
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        activate("a")
        State.players.player1.hand = { "Scout's Boots" }
        local r = Spells.can_play_spell("player1", "Scout's Boots")
        assert.is_false(r.valid)
        assert.are.equal("card is not a spell", r.reason)
    end)

    it("D2. DEPLOY: the action menu offers no attachment swap, and a swap answer moves nothing", function()
        -- FAQ p14: "Q: Can I swap attachments between units during the action phase? A: No, unless an effect allows
        -- you to do so."
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 1.6, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("a", "Scout's Boots") ~= false)
        activate("a")
        local raised = {}
        stub(State, "set_pending_decision", function(dd)
            table.insert(raised, dd.type)
        end)
        local ok = pcall(Phases._action_execute, { swap = true })
        assert.is_true(ok)
        for _, t in ipairs(raised) do
            assert.is_nil(t:find("swap", 1, true), t)
        end
        assert.are.same({ "Scout's Boots" }, State.units.a.attachments)
        assert.is_true(#(State.units.b.attachments or {}) == 0)
    end)

    it("X1. ACTIVATION: exhausting a unit through an ability (Distract) is not activating it", function()
        -- FAQ p11: "Q: Does exhausting a unit through an ability or effect count as activating that unit? A: No."
        card_unit("att", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("cu", "player2", { 1.6, 1, 0 }, "Brighthold Custodian")
        activate("att")
        local starts = {}
        Events.on("on_activation_start", function(p)
            table.insert(starts, tostring(p and p.unit_id))
        end, { source_id = "spec:s288:act" })
        State._decision_auto_resolver = function(dd)
            if dd.type == "distract" then
                return { distract = true }
            end
            return nil
        end
        attack("att", "cu", "melee")
        assert.is_true(State.units.cu.exhausted, "Distract exhausted the Custodian: " .. chat())
        assert.are.equal(0, #starts, "no activation began: " .. table.concat(starts, ","))
        assert.are.equal("att", State.current_activation and State.current_activation.unit_id)
    end)

    it("X2. ACTIVATION: an exhausted unit can perform the extra attack a spell grants", function()
        -- FAQ p11: "Q: Can an exhausted unit perform an extra action granted by a spell or ability? A: Yes."
        card_unit("act", "player1", { -10, 1, 0 }, RAIDER)
        card_unit("ex", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("act")
        State.units.ex.exhausted = true
        Engagement.update()
        State.players.player1.hand = { "Valorous Command" }
        Spells.play_spell("player1", "Valorous Command", { "ex" })
        local res = nil
        Actions.execute_granted_attack("ex", "d", "melee", function(r)
            res = r
        end)
        assert.is_true(res and res.valid or false, tostring(res and res.reason) .. "\n" .. chat())
        assert.are.equal(12 - 4, State.units.d.health, chat())
    end)
end)

-- =====================================================================================================================
-- 12. The stale comment (lua/effects/spells.lua, Spells._deploy_unit)
-- =====================================================================================================================
describe("S288 item 12 -- a spell-deployed unit enters refreshed (the comment says so too)", function()
    it("Z1. the source no longer says a spell summon enters exhausted by default", function()
        local f = assert(io.open("lua/effects/spells.lua", "r"))
        local src = f:read("*a")
        f:close()
        assert.is_nil(src:find("enters play exhausted by default", 1, true))
    end)
end)
