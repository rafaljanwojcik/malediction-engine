-- S312: step-6 triage, the rules-engine items (triage6.md cluster R / L), spec-first.
--
--  R1a  Thunderous Devastation ("During this activation on an ally's next attack: - If it scores a graze, it becomes
--       a hit instead. - If it scores a hit, it becomes a critical hit instead. You may push ...") is used up by the
--       ally's next attack, a skill attack too (Wild Strike: "This unit performs a melee attack ..."). The skill-attack
--       pipeline fired no on_attack_result, so the buff skipped it and upgraded the next plain attack.
--  R3a  Guardian's Aegis ("Resistance 1 skill is active for this unit and all nearby allies") on an ally that already
--       has Resistance: game_rules.md section 13, "If a unit has the same ability twice ...: only the instance with
--       the highest modifier applies." The aura stacked on the ally's own Resistance.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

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
    Legacies.reset()
    Legacies._last_wail_active = false
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _tts_mock.restore()
end)

---A unit built from its REAL card (stats, skills), its base radius cached.
local function real_unit(id, owner, card, pos, hp)
    local cd = CARD_DB[card]
    assert(cd, "spec: no card " .. card)
    local stats = Bridge._map_card_stats(cd)
    local skills = {}
    for _, s in ipairs(cd.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level or 1 })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = hp or stats.hp,
        guid = "g_" .. id,
    })
    Bridge._base_radius_cache["g_" .. id] = 0.75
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

local function td_record(uid)
    for _, rec in ipairs(State.activation_spell_effects or {}) do
        if rec.kind == "thunderous_devastation" and rec.data and rec.data.target_id == uid then
            return rec
        end
    end
    return nil
end

-- ===========================================================================
describe("S312 R1a -- Thunderous Devastation is used up by a skill attack", function()
    local function board()
        -- Cabra Mauler: Wild Strike ("melee attack with -2 ACC"); a Boneclaw Raider (DEF 12) beside it.
        real_unit("U", "player1", "Cabra Mauler", { 0, 1, 0 })
        real_unit("E", "player2", "Boneclaw Raider", { 1.6, 1, 0 })
        activate("U")
        State.players.player2.hand = {}
        State.players.player1.hand = { "Thunderous Devastation" }
        State.players.player1.echo = 10
        Spells.play_spell("player1", "Thunderous Devastation", { "U" })
        assert.is_truthy(td_record("U"), "fixture: the buff is armed on U")
        State._decision_auto_resolver = function(d)
            if d.type == "knockback_decision" then
                return 0
            end
            return nil
        end
    end

    local function wild_strike(die)
        Combat._die_override = die
        local res = nil
        APSkills.use_skill("U", "Wild Strike", { "E" }, function(r)
            res = r
        end)
        return res
    end

    it("TD1. a Wild Strike graze becomes a hit, and the buff is spent", function()
        board()
        local acc = Combat.effective_stat("U", "acc", { attack_type = "melee" })
        local def = Combat.effective_stat("E", "def", { attack_type = "melee" })
        -- a graze without the buff: total under DEF, not a natural 1
        local die = def - (acc - 2) - 1
        assert.is_true(die > 1 and die < 20, "fixture: a graze die exists (" .. tostring(die) .. ")")
        local res = wild_strike(die)
        assert.is_truthy(res and res.valid, "the skill ran: " .. table.concat(said, " | "))
        local rec = td_record("U")
        assert.is_true(rec ~= nil and rec.data.used == true, "the skill attack used the buff up")
        local seen = false
        for _, s in ipairs(said) do
            if s:find("[Thunderous Devastation]", 1, true) and s:find("graze upgraded to hit", 1, true) then
                seen = true
            end
        end
        assert.is_true(seen, "the upgrade is announced: " .. table.concat(said, " | "))
    end)

    it("TD2. after the Wild Strike, a plain attack by the same ally is not upgraded", function()
        board()
        local acc = Combat.effective_stat("U", "acc", { attack_type = "melee" })
        local def = Combat.effective_stat("E", "def", { attack_type = "melee" })
        wild_strike(def - (acc - 2) - 1)
        -- a plain attack that grazes
        local function count()
            local n = 0
            for _, s in ipairs(said) do
                if s:find("[Thunderous Devastation]", 1, true) then
                    n = n + 1
                end
            end
            return n
        end
        local before = count()
        State.current_activation.ap = 2
        Combat._die_override = def - acc - 1
        Actions.perform_attack("U", "E", "melee", function() end)
        local upgraded = count() > before
        assert.is_false(upgraded, "the buff was spent by the skill attack: " .. table.concat(said, " | "))
    end)
end)

-- ===========================================================================
describe("S312 R3a -- Guardian's Aegis does not stack on an ally's own Resistance", function()
    it("AE1. an ally with printed Resistance 1 beside the Aegis bearer takes 1 less, not 2", function()
        real_unit("G", "player1", "Boneclaw Raider", { 0, 1, 0 })
        -- Akhenzan Shieldmage prints Resistance 1 (and Protection 1)
        real_unit("S", "player1", "Akhenzan Shieldmage", { 2.4, 1, 0 }) -- rim 0.9
        assert.is_true((EffectRegistry.equip_attachment("G", "Guardian's Aegis")))
        assert.is_true(Movement.is_within("G", "S", 1), "fixture: within the aura")
        local hp = State.units.S.health
        Combat.apply_damage("S", 4, { source = "test" })
        assert.are.equal(hp - 3, State.units.S.health, "4 - Resistance 1 (the highest instance, once)")
    end)

    it("AE2. an ally without Resistance still gets the aura's 1", function()
        real_unit("G", "player1", "Boneclaw Raider", { 0, 1, 0 })
        real_unit("N", "player1", "Boneclaw Raider", { 2.4, 1, 0 })
        assert.is_true((EffectRegistry.equip_attachment("G", "Guardian's Aegis")))
        local hp = State.units.N.health
        Combat.apply_damage("N", 4, { source = "test" })
        assert.are.equal(hp - 3, State.units.N.health)
    end)

    it("AE3. two Aegis bearers beside one ally: Resistance 1 once", function()
        real_unit("G", "player1", "Boneclaw Raider", { 0, 1, 0 })
        real_unit("H", "player1", "Boneclaw Raider", { 4.8, 1, 0 })
        real_unit("N", "player1", "Boneclaw Raider", { 2.4, 1, 0 })
        assert.is_true((EffectRegistry.equip_attachment("G", "Guardian's Aegis")))
        assert.is_true((EffectRegistry.equip_attachment("H", "Guardian's Aegis")))
        assert.is_true(Movement.is_within("H", "N", 1), "fixture: both auras reach N")
        local hp = State.units.N.health
        Combat.apply_damage("N", 4, { source = "test" })
        assert.are.equal(hp - 3, State.units.N.health)
    end)

    it("AE4. an ally whose own Resistance is conditional and off (Helm of Wrath above half) gets the aura", function()
        real_unit("G", "player1", "Boneclaw Raider", { 0, 1, 0 })
        real_unit("N", "player1", "Boneclaw Raider", { 2.4, 1, 0 })
        assert.is_true((EffectRegistry.equip_attachment("G", "Guardian's Aegis")))
        assert.is_true((EffectRegistry.equip_attachment("N", "Helm of Wrath")))
        local hp = State.units.N.health -- full: Helm's Resistance 2 is off
        Combat.apply_damage("N", 4, { source = "test" })
        assert.are.equal(hp - 3, State.units.N.health, "the aura's 1 applies")
        State.units.N.health = 6 -- <= half of 12: Helm's Resistance 2 on, the aura adds nothing
        Combat.apply_damage("N", 5, { source = "test" })
        assert.are.equal(3, State.units.N.health, "5 - 2, not 5 - 3")
    end)
end)

-- ===========================================================================
-- R9: Spirit Master ("Another Spirit ally within 6 inches performs a melee attack using this unit's ACC, POW, and
-- abilities instead of its own") lends for ONE attack. Last Wail ("... you may have it perform an action that costs up
-- to 2 AP") is a separate action: the Spirit, defeated inside the lent attack (a Retribution reflect), acts with its
-- OWN abilities and stats, not the master's.
describe("S312 R9 -- a Spirit Master loan ends before the Spirit's Last Wail action", function()
    it("LW1. the Spirit defeated while the loan is open acts through Last Wail with its own abilities", function()
        assert.is_true(Legacies.register("player1", "Last Wail"))
        real_unit("M", "player1", "Griza, Lingering Wound", { 0, 1, 3 })
        real_unit("P", "player1", "Tragedy of Greed", { 0, 1, 0 }, 1)
        real_unit("E", "player2", "Boneclaw Raider", { 1.6, 1, 0 })
        activate("E")
        local closed = 0
        local restore = EffectRegistry.lend_spirit_master_abilities("M", "P", function()
            closed = closed + 1
        end)
        assert.is_truthy(EffectRegistry.has_skill("P", "Soul Sacrifice"), "fixture: the loan is open")
        local at_wail = nil
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                return { last_wail = true }
            elseif d.type == "action_granted_ap_choose" then
                if not at_wail then
                    at_wail = {
                        soul = EffectRegistry.has_skill("P", "Soul Sacrifice"),
                        closed = closed,
                    }
                end
                return "end_granted"
            end
            return nil
        end
        Combat._die_override = 19
        Actions.perform_attack("E", "P", "melee", function() end)
        restore()
        assert.is_table(at_wail, "the Last Wail action was offered: " .. table.concat(said, " | "))
        assert.are.equal(1, at_wail.closed, "the loan (and its stat forwarders) closed before the action")
        assert.is_falsy(at_wail.soul, "the master's Soul Sacrifice is no longer lent")
        assert.are.equal(1, closed, "restore is idempotent")
    end)
end)

-- ===========================================================================
-- R12 (owner's direction for this round, checked against the card texts): Spell Recall (Ring of Time) "Play a basic or
-- elite spell from any discard pile without spending echo. After resolving its effects, banish that spell." A recalled
-- spell is PLAYED, and the counters trigger "As a spell is played" (Reversion, Runefold Ward, Expropriate) / "As a
-- channel is played" (Neutralizing Ward). So the recall opens the enemy's spell_play counter window like a cast.
describe("S312 R12 -- a recalled spell opens the counter window", function()
    local HEAL = "Healing Light" -- channel, basic, 2: an ally recovers 5

    local function recall_board(pile)
        real_unit("a", "player1", "Boneclaw Raider", { 0, 1, 0 })
        table.insert(State.units.a.skills, { name = "Spell Recall", level = 1 })
        EffectRegistry.register_unit_skills("a")
        real_unit("b", "player1", "Boneclaw Raider", { 3, 1, 0 }, 4)
        real_unit("r", "player2", "Boneclaw Raider", { 0, 1, 20 })
        State.players[pile].discard = { HEAL }
        activate("a")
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

    local function recall(pile)
        local got = nil
        APSkills.use_skill("a", "Spell Recall", { HEAL, pile, { "b" } }, function(r)
            got = r
        end)
        return got
    end

    it("SR1. the enemy is offered its counter; Runefold Ward cancels the recall (not banished, no heal)", function()
        recall_board("player1")
        State.players.player2.hand = { "Runefold Ward" }
        State.players.player2.echo = 10
        local windows = {}
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                windows[#windows + 1] = d.context and d.context.window_type
                if d.player_key == "player2" then
                    return { card_name = "Runefold Ward" }
                end
            end
            return nil
        end
        local got = recall("player1")
        assert.are.same({ "spell_play" }, windows, "the counter window opened: " .. table.concat(said, " | "))
        assert.is_truthy(got and got.cancelled, "the recall was cancelled")
        assert.are.equal(4, State.units.b.health, "the heal did not resolve")
        assert.are.equal(1, count(State.players.player1.discard, HEAL), "it rests in the discard it came from")
        assert.are.equal(0, count(State.players.player1.banish, HEAL), "not banished: it resolved nothing")
        assert.are.equal(1, count(State.players.player2.discard, "Runefold Ward"), "Runefold Ward was played")
    end)

    it("SR2. declined: the recall resolves and banishes as before", function()
        recall_board("player1")
        State.players.player2.hand = { "Runefold Ward" }
        State.players.player2.echo = 10
        local windows = 0
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                windows = windows + 1
                return { decline = true }
            end
            return nil
        end
        local got = recall("player1")
        assert.are.equal(1, windows, "offered once")
        assert.is_truthy(got and got.valid and not got.cancelled)
        assert.are.equal(9, State.units.b.health)
        assert.are.equal(1, count(State.players.player1.banish, HEAL))
    end)

    it("SR3. Reversion on a spell recalled from the ENEMY's discard returns it to its owner's hand", function()
        recall_board("player2")
        State.players.player2.hand = { "Reversion" }
        State.players.player2.echo = 10
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" and d.player_key == "player2" then
                return { card_name = "Reversion" }
            end
            return nil
        end
        local got = recall("player2")
        assert.is_truthy(got and got.cancelled, "cancelled: " .. table.concat(said, " | "))
        assert.are.equal(4, State.units.b.health)
        Actions.end_activation()
        assert.are.equal(1, count(State.players.player2.hand, HEAL), "back in its OWNER's hand")
        assert.are.equal(0, count(State.players.player2.discard, HEAL))
        assert.are.equal(0, count(State.players.player1.hand, HEAL))
    end)

    it("SR4. Expropriate cancels the recall; its replay offer comes once the card is home", function()
        recall_board("player1")
        State.players.player2.hand = { "Expropriate" }
        State.players.player2.discard = { "Corpseleech" } -- basic, as Healing Light
        State.players.player2.echo = 10
        local offered = 0
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" and d.player_key == "player2" then
                return { card_name = "Expropriate" }
            elseif d.type == "action_select_spell_slot_card_name" then
                return { card_name = "Corpseleech" }
            elseif d.type == "ability_choice" and d.context and d.context.source == "Expropriate" then
                offered = offered + 1
                assert.are.equal(1, count(State.players.player1.discard, HEAL), "home before the offer")
                return "decline"
            end
            return nil
        end
        local got = recall("player1")
        assert.is_truthy(got and got.cancelled, "cancelled: " .. table.concat(said, " | "))
        assert.are.equal(4, State.units.b.health)
        assert.are.equal(1, count(State.players.player2.banish, "Corpseleech"), "the fodder is banished")
        assert.are.equal(1, offered, "the replay was offered")
        assert.are.equal(1, count(State.players.player1.discard, HEAL))
        assert.are.equal(0, count(State.players.player1.banish, HEAL))
    end)
end)

-- ===========================================================================
-- R2: the Knockback prompt's pending damage (the hit that lands after the push: read by the bots and the agent view)
-- leaves out the attack's riders. Devastate: "This unit deals N extra damage on critical hits" -- part of the attack's
-- damage (December 2026 FAQ, ATTACK p12), added at the damage site, after the push.
describe("S312 R2 -- the Knockback prompt's pending damage includes Devastate", function()
    it("KB1. a critical hit with Devastate 2: pending = the crit + 2", function()
        real_unit("A", "player1", "Boneclaw Raider", { 0, 1, 0 })
        table.insert(State.units.A.skills, { name = "Knockback", level = 2 })
        table.insert(State.units.A.skills, { name = "Devastate", level = 2 })
        EffectRegistry.register_unit_skills("A")
        real_unit("D", "player2", "Boneclaw Raider", { 1.6, 1, 0 })
        activate("A")
        local ctx = nil
        State._decision_auto_resolver = function(d)
            if d.type == "knockback_decision" then
                ctx = d.context
                return 0
            end
            return nil
        end
        local hp = State.units.D.health
        Combat._die_override = 20 -- a natural 20: a critical hit
        Actions.perform_attack("A", "D", "melee", function() end)
        assert.is_table(ctx, "the push was offered: " .. table.concat(said, " | "))
        assert.are.equal("crit_hit", ctx.pending_result)
        local lost = hp - State.units.D.health
        assert.are.equal(lost, ctx.pending_damage, "the prompt's figure is the damage that landed (riders in)")
    end)
end)

-- ===========================================================================
-- Event lines (cluster L): effects that changed public state silently.
--  L2b Resonant Guard: "... You gain echo equal to that amount." -- the gain had no line.
--  L17 Death Undone: "Return an ally that has been defeated this activation from a discard pile to its owner's
--      hand." -- the card left the face-up discard pile with no line.
--  L14 Energy Drain: its heal's game-log line named no cause.
describe("S312 L -- silent public changes get their line", function()
    local function said_has(needle)
        for _, s in ipairs(said) do
            if s:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    it("L2b. Resonant Guard's echo gain is said (Blue gains N echo)", function()
        real_unit("a", "player2", "Boneclaw Raider", { 0, 1, 0 })
        State.players.player2.discard = { "Healing Light", "Twin Flames" }
        local e0 = State.players.player2.echo
        SpellsSwift._swift_resolvers["resonant_guard"](Spells.DEFINITIONS["Resonant Guard"], { "a" }, "player2")
        assert.are.equal(e0 + 2, State.players.player2.echo, "fixture: X = 2")
        local seat = State.players.player2.color or "player2"
        assert.is_true(said_has(seat .. " gains 2 echo"), table.concat(said, " | "))
    end)

    it("L17. Death Undone names the card it returns to the hand", function()
        real_unit("a", "player1", "Boneclaw Raider", { 0, 1, 0 })
        activate("a")
        State.current_activation.defeated_allies = { { card_name = "Corpseleech", owner = "player1" } }
        State.players.player1.discard = { "Corpseleech" }
        SpellsSwift._swift_resolvers["return_defeated"](
            Spells.DEFINITIONS["Death Undone"],
            { "Corpseleech" },
            "player1"
        )
        assert.are.same({ "Corpseleech" }, State.players.player1.hand)
        assert.is_true(said_has("[Death Undone]") and said_has("Corpseleech"), table.concat(said, " | "))
    end)

    it("L14. Energy Drain's heal names its cause in the game log", function()
        real_unit("a", "player1", "Thrice Murdered", { 0, 1, 0 }, 5) -- Energy Drain 3
        real_unit("d", "player2", "Boneclaw Raider", { 1.6, 1, 0 })
        activate("a")
        Combat._die_override = 19
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.is_true(State.units.a.health > 5, "fixture: it healed")
        local found = false
        for _, l in ipairs(GameLog.lines()) do
            local s = type(l) == "table" and (l.text or "") or tostring(l)
            if s:find("recovers", 1, true) and s:find("Energy Drain", 1, true) then
                found = true
            end
        end
        assert.is_true(found, table.concat(said, " | "))
    end)
end)

-- L13: "Cleave triggered by the kill, but no other enemy ..." named neither unit; after a Last Wail attack the reader
-- took the enemy's Cleave for its own. The line names the Cleave's bearer.
describe("S312 L13 -- the no-target Cleave line names its unit", function()
    it("CL1. the active unit's Cleave", function()
        real_unit("R", "player1", "Armored Revenant", { 0, 1, 0 })
        activate("R")
        State.current_activation.free_melee_attack = true
        Phases._drain_cleave_attacks("R", function() end)
        local line = nil
        for _, s in ipairs(said) do
            if s:find("Cleave triggered by the kill", 1, true) then
                line = s
            end
        end
        assert.is_string(line, table.concat(said, " | "))
        assert.is_truthy(line:find("Armored Revenant", 1, true), line)
    end)

    it("CL2. a retaliation kill's Cleave", function()
        real_unit("R", "player2", "Armored Revenant", { 0, 1, 0 })
        Phases._drain_retaliation_cleave("R", function() end)
        local line = nil
        for _, s in ipairs(said) do
            if s:find("Cleave (retaliation) triggered by the kill", 1, true) then
                line = s
            end
        end
        assert.is_string(line, table.concat(said, " | "))
        assert.is_truthy(line:find("Armored Revenant", 1, true), line)
    end)
end)
