-- S236: owner rulings of 2026-12-10 / 2026-12-12 on legacies and triggers (docs/TODO.md, "Answered by the owner
-- on 2026-12-10"; docs/decisions.md, "Owner rulings built 2026-12-12 (legacies and triggers)").
--
--   K  Call the Fallen and Liastrum Transmuter fire after a SPELL kill: the casting seat is the killer's seat
--      (`killer_owner`); no unit is named the killer (`killer_id` stays nil), so mastery, Reaper's Edge and every
--      "this unit defeats" trigger are unchanged.
--   C  Cursed Resolve pays for a cancelled spell's card (its caster's own hand card); a played spell that resolves
--      is still not a discard; a card played from elsewhere (Runefold, Reclaim, Spell Plunder) does not pay.
--   V  Martyr's Vexillum absorbs as Protection does (FAQ p34): the UNREDUCED damage, and the bearer's own
--      Resistance reduces what it suffers. The agent view and the bot read the same numbers.
--   T  The trigger-order prompts never show the other side's hand-gated trigger (Soul Tethering ...): its label
--      is not listed and a side whose only triggers are hand-gated raises no side question.
--   D  The agent may read the enemy Seeker's STANDARD deck list; never an imported deck's.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider" -- hp 12, no Resistance
local CORPSE = "Stitched Corpse" -- hp 8, Resistance 1, a basic Fallen unit
local PRISTINE_EVENTS = Events.snapshot()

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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local function powner()
    return State.pending_decision and State.pending_decision.player_key or nil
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
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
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
    State.current_phase = "action"
    State.round = 2
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 20
    State.players.player2.echo = 20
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
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end

local function count_in(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---Red's active a1 casts Unmake (10 damage) on `target`.
local function unmake(target)
    local res = nil
    Spells.play_spell("player1", "Unmake", { target }, function(r)
        res = r
    end)
    return res
end

-- =========================================================================
-- K. A spell kill names its caster's seat
-- =========================================================================

describe("S236 K -- a spell kill: the casting seat defeated the enemy", function()
    before_each(function()
        fresh()
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b1", "player2", { 10, 1, 10 }, RAIDER, 5)
        activate("a1")
    end)
    after_each(teardown)

    it("K1. Call the Fallen fires after Red's Unmake kills a Blue unit", function()
        Legacies.register("player1", "Call the Fallen")
        State.players.player1.hand = { "Unmake" }
        State.players.player1.deck = { CORPSE }
        unmake("b1")
        -- (b1 stays in State.units, `_defeating`, until the defeat's drain -- this prompt -- is answered)
        assert.is_true(State.units.b1 == nil or State.units.b1._defeating == true, "the spell killed b1")
        -- catches: spell damage defeated with no killer, so killer_owner was nil and the trigger never fired
        assert.are.equal("call_the_fallen", ptype())
        assert.are.equal("player1", powner())
    end)

    it("K2. Liastrum Transmuter fires after a spell kill in the caster's activation", function()
        Legacies.register("player1", "Liastrum Transmuter")
        State.players.player1.hand = { "Unmake", "Unmake" }
        unmake("b1")
        assert.is_true(State.units.b1 == nil or State.units.b1._defeating == true)
        assert.are.equal("liastrum_transmuter", ptype())
        assert.are.equal("player1", powner())
    end)

    it("K3. the defeat payload: killer_owner is the caster, killer_id stays nil; mastery unchanged", function()
        local seen = nil
        Events.on("on_unit_defeated", function(d)
            seen = { killer_id = d.killer_id, killer_owner = d.killer_owner }
        end, { source_id = "s236_spy", priority = 1 })
        State.players.player1.hand = { "Unmake" }
        local m0 = State.players.player1.mastery
        unmake("b1")
        assert.is_table(seen)
        assert.is_nil(seen.killer_id, "no unit is named the killer")
        assert.are.equal("player1", seen.killer_owner)
        assert.are.equal(m0 + Combat.defeat_mastery(RAIDER), State.players.player1.mastery)
        assert.are.equal(1, count_in(State.players.player2.discard, RAIDER), "to the discard, not banished")
    end)

    it("K4. a spell killing the caster's OWN unit is not defeating an enemy", function()
        Legacies.register("player1", "Call the Fallen")
        card_unit("a2", "player1", { -10, 1, -10 }, RAIDER, 5)
        State.players.player1.hand = { "Unmake" }
        State.players.player1.deck = { CORPSE }
        unmake("a2")
        assert.is_nil(State.units.a2)
        assert.are_not.equal("call_the_fallen", ptype())
    end)

    it("K5. the OTHER seat's Call the Fallen does not fire on a kill by Red's spell", function()
        Legacies.register("player2", "Call the Fallen")
        State.players.player1.hand = { "Unmake" }
        State.players.player2.deck = { CORPSE }
        unmake("b1")
        assert.is_nil(State.units.b1)
        assert.are_not.equal("call_the_fallen", ptype())
    end)

    it("K6. a Reaper's Edge on the active unit does not banish a spell kill (no killer unit)", function()
        State.units.a1.attachments = { "Reaper's Edge" }
        State.players.player1.hand = { "Unmake" }
        unmake("b1")
        assert.are.equal(1, count_in(State.players.player2.discard, RAIDER))
        assert.are.equal(0, count_in(State.players.player2.banish, RAIDER))
    end)

    it("K7. an attack kill is unchanged: the attacker is the killer", function()
        local seen = nil
        Events.on("on_unit_defeated", function(d)
            seen = { killer_id = d.killer_id, killer_owner = d.killer_owner }
        end, { source_id = "s236_spy", priority = 1 })
        Combat.apply_damage("b1", 10, { source = "attack", source_unit_id = "a1" }, function()
            if State.units.b1 and Combat.check_defeat("b1") then
                Combat.process_defeat("b1", "a1", function() end)
            end
        end)
        assert.are.same({ killer_id = "a1", killer_owner = "player1" }, seen)
    end)
end)

-- =========================================================================
-- C. Cursed Resolve: a cancelled spell's card is a discard
-- =========================================================================

describe("S236 C -- Cursed Resolve pays for a cancelled spell's card", function()
    before_each(function()
        fresh()
        Legacies.register("player1", "Cursed Resolve")
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b1", "player2", { 10, 1, 10 }, RAIDER)
        activate("a1")
    end)
    after_each(teardown)

    ---Every spell_play counter window answers "cancelled".
    local function counter_everything()
        local real = SpellsSwift.check_timing_window
        stub(SpellsSwift, "check_timing_window", function(window, ctx, cb)
            if window == "spell_play" then
                if cb then
                    cb({ responded = true, cancelled = true })
                    return nil
                end
                return { responded = true, cancelled = true }
            end
            return real(window, ctx, cb)
        end)
    end

    it("C1. a countered channel: its card reaches the discard and Cursed Resolve gains 2", function()
        counter_everything()
        State.players.player1.hand = { "Unmake" }
        State.players.player1.echo = 10
        local cost = Spells.get_echo_cost("player1", "Unmake")
        local res = unmake("b1")
        assert.is_table(res)
        assert.is_true(res.cancelled)
        assert.are.equal(1, count_in(State.players.player1.discard, "Unmake"))
        -- catches: the played-spell sources refused outright, cancelled or not (the reversed delegated ruling)
        assert.are.equal(10 - cost + 2, State.players.player1.echo)
    end)

    it("C2. a countered proactive swift pays too", function()
        counter_everything()
        State.players.player1.hand = { "Endless Rage" }
        State.players.player1.echo = 10
        local cost = Spells.get_echo_cost("player1", "Endless Rage")
        local res = nil
        Spells.play_spell("player1", "Endless Rage", { "a1" }, function(r)
            res = r
        end)
        assert.is_table(res)
        assert.is_true(res.cancelled)
        assert.are.equal(10 - cost + 2, State.players.player1.echo)
    end)

    it("C3. a spell played and resolved is not a discard: nothing gained", function()
        State.players.player1.hand = { "Unmake" }
        State.players.player1.echo = 10
        local cost = Spells.get_echo_cost("player1", "Unmake")
        local res = unmake("b1")
        assert.is_table(res)
        assert.is_false(res.cancelled)
        assert.are.equal(10 - cost, State.players.player1.echo)
    end)

    it("C4. the event: a cancelled played spell pays once; the opponent's does not pay Red", function()
        State.players.player1.echo = 0
        Events.fire("on_card_discarded", {
            player_key = "player1",
            card_name = "Unmake",
            source = "spell_played",
            cancelled = true,
        })
        Events.fire("on_card_discarded", {
            player_key = "player1",
            card_name = "Unmake",
            source = "reactive_swift",
            cancelled = true,
        })
        Events.fire("on_card_discarded", {
            player_key = "player2",
            card_name = "Unmake",
            source = "spell_played",
            cancelled = true,
        })
        assert.are.equal(4, State.players.player1.echo)
    end)

    it("C5. a cancelled card played from elsewhere (an open nested cast names it) does not pay", function()
        State.players.player1.echo = 0
        local rec = Spells.open_nested_cast(
            State.current_activation,
            "player1",
            {},
            { card_name = "Unmake", banish = true },
            {}
        )
        Events.fire("on_card_discarded", {
            player_key = "player1",
            card_name = "Unmake",
            source = "spell_played",
            cancelled = true,
        })
        Spells.close_cast_tail(rec)
        assert.are.equal(0, State.players.player1.echo)
    end)
end)

-- =========================================================================
-- V. Martyr's Vexillum absorbs as Protection does (FAQ p34)
-- =========================================================================

describe("S236 V -- Martyr's Vexillum: unreduced damage, the bearer's Resistance counts", function()
    before_each(function()
        fresh()
        Legacies.register("player1", "Martyr's Vexillum")
    end)
    after_each(teardown)

    ---`target` takes `amount` spell damage; the Vexillum prompt is answered `absorb`.
    local function hit(target, amount)
        local done = 0
        Combat.apply_damage(target, amount, { source = "spell" }, function()
            if State.units[target] and Combat.check_defeat(target) then
                Combat.process_defeat(target, nil, function()
                    done = done + 1
                end)
            else
                done = done + 1
            end
        end)
        assert.are.equal("damage_absorb", ptype())
        local ctx = State.pending_decision.context
        State.resolve_decision({ absorb = true })
        return done, ctx
    end

    local function board(bearer_card, bearer_hp, target_card, target_hp)
        card_unit("VX", "player1", { -1.5, 1, 0 }, bearer_card, bearer_hp)
        State.units.VX.attachments = { "Martyr's Vexillum" }
        card_unit("T", "player1", { 1.5, 1, 0 }, target_card, target_hp)
        card_unit("EN", "player2", { 20, 1, 20 }, RAIDER)
        assert.is_true(Movement.is_within("VX", "T", 3), "PRECONDITION: within 3 inches")
    end

    it("V1. the target's Resistance does not shrink what the bearer absorbs (5, not 4)", function()
        board(RAIDER, 12, CORPSE, 8)
        local done, ctx = hit("T", 5)
        assert.are.equal(1, done)
        assert.are.equal(1, ctx.reduced_by, "the prompt carries the target's own reductions")
        assert.are.equal(12 - 5, State.units.VX.health)
        assert.are.equal(8, State.units.T.health)
    end)

    it("V2. the bearer's own Resistance reduces what it suffers (4 of 5)", function()
        board(CORPSE, 8, RAIDER, 12)
        hit("T", 5)
        assert.are.equal(8 - 4, State.units.VX.health)
        assert.are.equal(12, State.units.T.health)
    end)

    it("V3. overflow: absorb is capped at the bearer's health, measured on the unreduced damage", function()
        -- 8 to T (Resistance 1: 7 lands unabsorbed). Unreduced 8, absorb min(8, 3) = 3, the bearer suffers 3 - 1 = 2;
        -- the rest, 8 - 3 = 5, keeps T's Resistance: 4.
        board(CORPSE, 3, CORPSE, 8)
        hit("T", 8)
        assert.are.equal(1, State.units.VX.health)
        assert.are.equal(4, State.units.T.health)
    end)

    it("V4. the agent view computes the Vexillum absorb as the engine does", function()
        board(CORPSE, 8, RAIDER, 12)
        dofile("lua/agent_view.lua")
        local AV = AgentView
        local r = AV.absorb_result("VX", 5, 0, "Martyr's Vexillum")
        assert.are.same({ suffered = 4, overflow = 0 }, r)
        r = AV.absorb_result("VX", 4, 1, "Martyr's Vexillum")
        assert.are.equal(4, r.suffered, "unreduced 5, less the bearer's Resistance 1")
    end)

    it("V5. the bot reads the absorb as the engine does: no absorb it would not survive", function()
        -- T (Stitched Corpse, Resistance 1) at 4 health takes 5: 4 lands, lethal. The bearer (Raider, no
        -- Resistance) at 5 would suffer the UNREDUCED 5 and die: no absorb. At 6 it survives: absorb.
        board(RAIDER, 5, CORPSE, 4)
        -- the legality half only (the "self_harm" worth test is the tuning half, not under test)
        stub(Bot, "tuned", function()
            return false
        end)
        local d = {
            type = "damage_absorb",
            player_key = "player1",
            context = {
                source_label = "Martyr's Vexillum",
                bearer_id = "VX",
                target_id = "T",
                damage = 4,
                reduced_by = 1,
            },
        }
        assert.are.same({}, Bot._M5.damage_absorb(d))
        State.units.VX.health = 6
        local opts = Bot._M5.damage_absorb(d)
        assert.is_true(#opts >= 1)
    end)
end)

-- =========================================================================
-- T. The trigger-order prompts never show a hand-gated trigger of the other side
-- =========================================================================

describe("S236 T -- trigger order: the other side's hand-gated trigger is not shown", function()
    before_each(function()
        fresh()
        State.initiative = "player1"
    end)
    after_each(teardown)

    local function trig(key, owner, desc)
        local sid = "legacy:" .. desc:lower():gsub("%s+", "_") .. ":" .. owner
        return {
            key = key,
            owner = owner,
            source_id = sid,
            label = desc,
            description = desc,
            items = { key },
        }
    end

    it("T1. the other side's ONLY trigger is Soul Tethering: no side question, the default order", function()
        local got = nil
        Events._choose_concurrent_order("on_activation_start", {
            trig("k1", "player1", "Regeneration"),
            trig("k2", "player2", "Soul Tethering"),
        }, function(items)
            got = items
        end)
        -- catches: a side prompt naming "Soul Tethering" on Red's seat (the hidden hand card told)
        assert.are_not.equal("concurrent_trigger_side", ptype())
        assert.are.same({ "k1", "k2" }, got)
    end)

    it("T2. the initiative side's ONLY trigger is hand-gated: no side question either", function()
        local got = nil
        Events._choose_concurrent_order("on_unit_defeated", {
            trig("k1", "player1", "Call the Fallen"),
            trig("k2", "player2", "Death's Whisper"),
        }, function(items)
            got = items
        end)
        assert.are_not.equal("concurrent_trigger_side", ptype())
        assert.are.same({ "k1", "k2" }, got)
    end)

    it("T3. both sides have a public trigger: the side question lists the other side's public ones only", function()
        Events._choose_concurrent_order("on_activation_start", {
            trig("k1", "player1", "Regeneration"),
            trig("k2", "player2", "Decaying"),
            trig("k3", "player2", "Soul Tethering"),
        }, function() end)
        assert.are.equal("concurrent_trigger_side", ptype())
        local sides = State.pending_decision.context.sides
        local theirs = nil
        for _, s in ipairs(sides) do
            if s.player_key == "player2" then
                theirs = s.labels
            end
        end
        assert.are.same({ "Decaying" }, theirs)
    end)

    it("T4. the side prompt's chat line names no hand-gated trigger of either side", function()
        local lines = {}
        stub(_G, "printToAll", function(msg)
            table.insert(lines, tostring(msg))
        end)
        Events._choose_concurrent_order("on_activation_start", {
            trig("k1", "player1", "Regeneration"),
            trig("k2", "player1", "Liastrum Transmuter"),
            trig("k3", "player2", "Decaying"),
        }, function() end)
        assert.are.equal("concurrent_trigger_side", ptype())
        UI_Decision._show_concurrent_trigger_side(State.pending_decision)
        local all = table.concat(lines, "\n")
        assert.truthy(all:find("Regeneration", 1, true), all)
        assert.is_nil(all:find("Liastrum Transmuter", 1, true), all)
    end)

    it("T5. the hand-gated set is the triggers whose queue reads a hidden card", function()
        for _, n in ipairs({ "Soul Tethering", "Liastrum Transmuter", "Call the Fallen", "Convoke Fallen" }) do
            assert.is_true(Events.trigger_hidden({ description = n }), n)
        end
        for _, n in ipairs({ "Regeneration", "Death's Whisper", "Decaying" }) do
            assert.is_false(Events.trigger_hidden({ description = n }), n)
        end
    end)
end)

-- =========================================================================
-- D. The enemy's standard deck list
-- =========================================================================

describe("S236 D -- the agent may read the enemy's STANDARD deck list, never an imported one", function()
    before_each(fresh)
    after_each(teardown)

    it("D1. the start records a standard seat's list (a Seeker box) and nothing for an imported deck", function()
        State.players.player1.deck = { "Unmake", RAIDER, "Unmake" }
        State.players.player2.deck = { CORPSE }
        Setup.record_standard_lists({ red = "sigrith", blue = "none" })
        assert.are.same({ "Unmake", RAIDER, "Unmake" }, State.players.player1.standard_list)
        assert.is_nil(State.players.player2.standard_list)
        -- a copy: drawing does not change the list
        table.remove(State.players.player1.deck, 1)
        assert.are.equal(3, #State.players.player1.standard_list)
    end)

    it("D2. the mod's agent view serves the enemy's standard list, and refuses an imported one", function()
        State.players.player2.standard_list = { "Unmake", RAIDER, "Unmake" }
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        local r = AV.query({ op = "deck", side = "enemy" })
        assert.is_true(r.standard, AV.json(r))
        assert.truthy(r.text:find("2x Unmake", 1, true), r.text)
        State.players.player2.standard_list = nil
        r = AV.query({ op = "deck", side = "enemy" })
        -- S265: an imported deck's list is unknown (its public piles are still answered)
        assert.is_false(r.standard, AV.json(r))
        assert.truthy(r.text:find("its deck list is unknown", 1, true), r.text)
        -- never the own seat's list through the enemy query
        State.players.player1.standard_list = { CORPSE }
        r = AV.query({ op = "deck", side = "enemy" })
        assert.is_false(r.standard, AV.json(r))
        assert.are.same({}, r.cards)
    end)
end)
