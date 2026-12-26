-- S206 (Nar'Tak stage 9): the spell-played reaction seam.
--
-- One async function, Spells.spell_played_reactions(ctx, on_done), called by the three cast doors (the channel
-- door Spells.play_spell / _cast_after_payment, the proactive swift door and the reactive swift door in
-- spells_swift.lua) once the spell is played and paid -- after `on_spell_played`, the frame push and the cast's
-- tail record -- and BEFORE the `spell_play` counter window and the resolver. It asks an ordered list of providers
-- (Spells.SPELL_PLAYED_REACTIONS: Spellbreaker, then Bloodboil since S207); each calls back once; a cancel is kept
-- (S207: the cancellers after it are skipped, the others still asked), and the door then skips the counter window
-- and settles the spell as a cancelled one (the echo stays spent, the card goes to the discard: the engine's
-- existing cancel).
--
-- Covered here, with test providers in the list (the Spellbreaker provider is spec/s206_spellbreaker_spec.lua):
-- each door, the order (after payment and on_spell_played, before the counter window and the resolver), a cancel
-- at each door, exactly once (twice-calling provider, a throwing provider, the list stops on a cancel), a
-- synchronous caller (no continuation: nothing asked), Spell Recall (a door since the S206 fix round: a recalled
-- spell is played; a cancel there is not banished), and a nested cast (Runefold).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider"
local HEAL = "Healing Light" -- channel 2: an ally recovers 5
local DROWN = "Drown in Oblivion" -- swift 2, any time: the opponent discards a random card
local WARD = "Ward of Valcaris" -- swift 3, reaction (damage_about_to_be_dealt): prevent 5
local RFWARD = "Runefold Ward" -- swift 4, reaction (spell_play): counter any spell

local said
local real_print
local saved_list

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
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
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
    saved_list = {}
    for i, p in ipairs(Spells.SPELL_PLAYED_REACTIONS or {}) do
        saved_list[i] = p
    end
end)

after_each(function()
    _G.printToAll = real_print
    if Spells.SPELL_PLAYED_REACTIONS then
        for i = #Spells.SPELL_PLAYED_REACTIONS, 1, -1 do
            Spells.SPELL_PLAYED_REACTIONS[i] = nil
        end
        for i, p in ipairs(saved_list) do
            Spells.SPELL_PLAYED_REACTIONS[i] = p
        end
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---Replace the provider list with `providers` (restored in after_each).
local function only(...)
    for i = #Spells.SPELL_PLAYED_REACTIONS, 1, -1 do
        Spells.SPELL_PLAYED_REACTIONS[i] = nil
    end
    for i, p in ipairs({ ... }) do
        Spells.SPELL_PLAYED_REACTIONS[i] = p
    end
end

---A provider that records each call's ctx and a snapshot, then answers `answer` (nil = no reaction).
local function spy_provider(name, answer, snap)
    local calls = {}
    local p = {
        name = name,
        offer = function(ctx, done)
            calls[#calls + 1] = { ctx = ctx, snap = snap and snap() or nil }
            done(answer)
        end,
    }
    return p, calls
end

---Blue's Raider `a` (active), Blue's damaged Raider `b`, Red's Raider `r` far off. Blue has 10 echo.
local function board()
    card_unit("a", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("b", "player2", { 3, 1, 0 }, RAIDER, 4)
    card_unit("r", "player1", { 0, 1, 20 }, RAIDER)
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    activate("a")
end

local function cast(pk, name, targets)
    local got = {}
    local ret = Spells.play_spell(pk, name, targets, function(r)
        got[#got + 1] = r
    end)
    return got, ret
end

local function spy_windows()
    local log = {}
    local real = SpellsSwift.check_timing_window
    SpellsSwift.check_timing_window = function(w, ctx, cb)
        log[#log + 1] = { window = w, card = type(ctx) == "table" and ctx.card_name or nil }
        return real(w, ctx, cb)
    end
    return log, function()
        SpellsSwift.check_timing_window = real
    end
end

local function windows_named(log, w)
    local n = 0
    for _, e in ipairs(log) do
        if e.window == w then
            n = n + 1
        end
    end
    return n
end

-- =========================================================================
describe("S206 seam: the shape", function()
    it("SM0. an ordered provider list whose first entry is Spellbreaker, and the async seam", function()
        assert.is_table(Spells.SPELL_PLAYED_REACTIONS)
        assert.are.equal("Spellbreaker", Spells.SPELL_PLAYED_REACTIONS[1] and Spells.SPELL_PLAYED_REACTIONS[1].name)
        assert.is_function(Spells.SPELL_PLAYED_REACTIONS[1].offer)
        assert.is_function(Spells.spell_played_reactions)
    end)

    it("SM0b. S207: Bloodboil is the second provider; Spellbreaker is flagged a canceller, Bloodboil is not", function()
        local list = Spells.SPELL_PLAYED_REACTIONS
        assert.are.equal("Bloodboil", list[2] and list[2].name)
        assert.is_function(list[2].offer)
        assert.is_true(list[1].cancels)
        assert.is_nil(list[2].cancels)
    end)

    it("SM1. S207: after a cancel the cancellers are skipped, the others still asked; delivered once", function()
        local seen_cancelled = {}
        local function noting(p, name)
            local inner = p.offer
            p.offer = function(ctx, done)
                seen_cancelled[name] = ctx.cancelled == true
                return inner(ctx, done)
            end
            return p
        end
        local p1, c1 = spy_provider("one", nil)
        local p2, c2 = spy_provider("two", { cancelled = true, by = "two" })
        local p3, c3 = spy_provider("three", { cancelled = true, by = "three" })
        p3.cancels = true
        local p4, c4 = spy_provider("four", { cancelled = true, by = "four" })
        only(noting(p1, "one"), p2, p3, noting(p4, "four"))
        local got = {}
        Spells.spell_played_reactions({ player_key = "player2", card_name = HEAL, async = true }, function(r)
            got[#got + 1] = r
        end)
        assert.are.equal(1, #c1)
        assert.is_false(seen_cancelled.one, "not cancelled yet when the first is asked")
        assert.are.equal(1, #c2)
        assert.are.equal(0, #c3, "a canceller is skipped once the spell is cancelled")
        assert.are.equal(1, #c4, "a non-canceller is still asked")
        assert.is_true(seen_cancelled.four, "and told the spell is cancelled")
        assert.are.equal(1, #got)
        assert.is_true(got[1].cancelled)
        assert.are.equal("two", got[1].by, "the first cancel is kept")
    end)

    it("SM1b. control: with no cancel the canceller after it is asked", function()
        local p1, c1 = spy_provider("one", nil)
        local p3, c3 = spy_provider("three", nil)
        p3.cancels = true
        only(p1, p3)
        local got = {}
        Spells.spell_played_reactions({ player_key = "player2", card_name = HEAL, async = true }, function(r)
            got[#got + 1] = r
        end)
        assert.are.equal(1, #c1)
        assert.are.equal(1, #c3)
        assert.is_false(got[1].cancelled)
    end)

    it("SM2. a provider calling back twice advances once; a throwing provider advances once (beacon)", function()
        local twice = {
            name = "twice",
            offer = function(_, done)
                done(nil)
                done({ cancelled = true })
            end,
        }
        local thrower = {
            name = "thrower",
            offer = function()
                error("boom")
            end,
        }
        local p3, c3 = spy_provider("after", nil)
        only(twice, thrower, p3)
        local got = {}
        Spells.spell_played_reactions({ player_key = "player2", card_name = HEAL, async = true }, function(r)
            got[#got + 1] = r
        end)
        assert.are.equal(1, #c3, "the provider after both was asked once")
        assert.are.equal(1, #got, "delivered once")
        assert.is_false(got[1].cancelled)
        assert.is_truthy(chat():find("boom", 1, true), "the throw is said: " .. chat())
    end)

    it("SM3. a synchronous caller (no continuation): nothing is asked, the result is returned at once", function()
        local p1, c1 = spy_provider("one", { cancelled = true })
        only(p1)
        local ret = Spells.spell_played_reactions({ player_key = "player2", card_name = HEAL, async = false })
        assert.are.equal(0, #c1)
        assert.is_table(ret)
        assert.is_false(ret.cancelled)
    end)
end)

-- =========================================================================
describe("S206 seam: the channel door", function()
    it("SC1. asked once, after payment and on_spell_played, before the counter window and the resolver", function()
        board()
        table.insert(State.players.player2.hand, HEAL)
        local played = 0
        Events.on("on_spell_played", function()
            played = played + 1
        end, { source_id = "s206_spy_played" })
        local log, undo = spy_windows()
        local p1, c1 = spy_provider("spy", nil, function()
            return {
                echo = State.players.player2.echo,
                played = played,
                b_health = State.units.b.health,
                counter_windows = windows_named(log, "spell_play"),
            }
        end)
        only(p1)
        local got = cast("player2", HEAL, { "b" })
        undo()
        assert.are.equal(1, #c1, chat())
        local s = c1[1].snap
        assert.are.equal(8, s.echo, "paid first")
        assert.are.equal(1, s.played, "on_spell_played first")
        assert.are.equal(4, s.b_health, "before the resolver")
        assert.are.equal(0, s.counter_windows, "before the counter window")
        assert.are.equal("channel", c1[1].ctx.door)
        assert.are.equal("player2", c1[1].ctx.player_key)
        assert.are.equal(HEAL, c1[1].ctx.card_name)
        assert.are.equal(2, c1[1].ctx.cost)
        assert.are.equal(1, windows_named(log, "spell_play"), "the counter window still opens")
        assert.are.equal(9, State.units.b.health, "the heal resolved")
        assert.are.equal(1, #got)
        assert.is_false(got[1].cancelled)
    end)

    it("SC2. a cancel: no counter window, no resolution; echo spent, card discarded, reported cancelled", function()
        board()
        table.insert(State.players.player2.hand, HEAL)
        local resolved = {}
        Events.on("on_spell_resolved", function(p)
            resolved[#resolved + 1] = p
        end, { source_id = "s206_spy_resolved" })
        local log, undo = spy_windows()
        local p1 = spy_provider("canceller", { cancelled = true })
        only(p1)
        local got = cast("player2", HEAL, { "b" })
        undo()
        assert.are.equal(0, windows_named(log, "spell_play"), "the counter window is skipped")
        assert.are.equal(4, State.units.b.health, "the heal never resolved")
        assert.are.equal(8, State.players.player2.echo, "the echo stays spent")
        assert.are.equal(1, count(State.players.player2.discard, HEAL), "the card is discarded")
        assert.are.equal(0, count(State.players.player2.hand, HEAL))
        assert.are.equal(1, #got)
        assert.is_true(got[1].valid)
        assert.is_true(got[1].cancelled)
        assert.are.equal(1, #resolved)
        assert.is_true(resolved[1].cancelled)
        assert.are.equal(0, ResolutionStack.depth(), "the frame popped")
    end)
end)

-- =========================================================================
describe("S206 seam: the swift doors", function()
    it("SP1. the proactive swift door: asked once before its counter window; a cancel stops the resolver", function()
        board()
        table.insert(State.players.player2.hand, DROWN)
        State.players.player1.hand = { RAIDER, RAIDER }
        local log, undo = spy_windows()
        local p1, c1 = spy_provider("canceller", { cancelled = true })
        only(p1)
        local got = cast("player2", DROWN, {})
        undo()
        assert.are.equal(1, #c1, chat())
        assert.are.equal("proactive", c1[1].ctx.door)
        assert.are.equal(0, windows_named(log, "spell_play"))
        assert.are.equal(2, #State.players.player1.hand, "Drown in Oblivion never resolved")
        assert.are.equal(1, count(State.players.player2.discard, DROWN))
        assert.are.equal(8, State.players.player2.echo)
        assert.is_true(got[1].cancelled)
    end)

    it("SP2. control: the proactive door with no reaction resolves and opens its counter window", function()
        board()
        table.insert(State.players.player2.hand, DROWN)
        State.players.player1.hand = { RAIDER, RAIDER }
        local log, undo = spy_windows()
        local p1, c1 = spy_provider("none", nil)
        only(p1)
        local got = cast("player2", DROWN, {})
        undo()
        assert.are.equal(1, #c1)
        assert.are.equal(1, windows_named(log, "spell_play"))
        assert.are.equal(1, #State.players.player1.hand, "resolved: one card discarded")
        assert.is_false(got[1].cancelled)
    end)

    it("SR1. the reactive door: a ward played in a damage window is asked about; a cancel prevents nothing", function()
        board()
        table.insert(State.players.player2.hand, WARD)
        local p1, c1 = spy_provider("canceller", { cancelled = true })
        only(p1)
        local res = {}
        local ctx = { target_id = "a", attacker_id = "r", damage = 6 }
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", ctx, function(r)
            res[#res + 1] = r
        end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type, chat())
        State.resolve_decision({ card_name = WARD })
        assert.are.equal(1, #c1, chat())
        assert.are.equal("reactive", c1[1].ctx.door)
        assert.are.equal("player2", c1[1].ctx.player_key)
        assert.are.equal(WARD, c1[1].ctx.card_name)
        assert.are.equal(7, State.players.player2.echo, "paid")
        assert.are.equal(1, count(State.players.player2.discard, WARD), "discarded")
        -- nothing was armed: 6 damage lands whole
        Combat.apply_damage("a", 6, { source = "attack", source_unit_id = "r" }, function() end)
        assert.are.equal(12 - 6, State.units.a.health, "the cancelled ward prevented nothing")
        assert.are.equal(1, #res, "the window delivered once")
    end)

    it("SR2. control: the same ward with no reaction prevents 5", function()
        board()
        table.insert(State.players.player2.hand, WARD)
        local p1, c1 = spy_provider("none", nil)
        only(p1)
        local ctx = { target_id = "a", attacker_id = "r", damage = 6 }
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", ctx, function() end)
        State.resolve_decision({ card_name = WARD })
        assert.are.equal(1, #c1)
        Combat.apply_damage("a", 6, { source = "attack", source_unit_id = "r" }, function() end)
        assert.are.equal(12 - 1, State.units.a.health, "the ward prevented 5")
    end)

    it("SR1b. a cancel at the reactive door opens no nested counter window, though the opponent holds one", function()
        board()
        table.insert(State.players.player2.hand, WARD)
        State.players.player1.hand = { RFWARD }
        local p1, c1 = spy_provider("canceller", { cancelled = true })
        only(p1)
        local seen = {}
        State._on_pending_decision = function(d)
            seen[#seen + 1] = d.type
        end
        local log, undo = spy_windows()
        local res = {}
        SpellsSwift.check_timing_window(
            "damage_about_to_be_dealt",
            { target_id = "a", attacker_id = "r", damage = 6 },
            function(r)
                res[#res + 1] = r
            end
        )
        State.resolve_decision({ card_name = WARD })
        undo()
        assert.are.equal(1, #c1, chat())
        local swift_prompts = 0
        for _, t in ipairs(seen) do
            if t == "swift_reaction" then
                swift_prompts = swift_prompts + 1
            end
        end
        assert.are.equal(1, swift_prompts, "only the damage window's own prompt: " .. chat())
        assert.are.equal(0, windows_named(log, "spell_play"), "no nested counter window")
        assert.are.equal(1, count(State.players.player1.hand, RFWARD), "Red's counter never offered")
        assert.is_nil(State.pending_decision)
        assert.are.equal(1, #res)
    end)

    it("SR1c. control: the same ward with no reaction opens the nested window and Red is asked", function()
        board()
        table.insert(State.players.player2.hand, WARD)
        State.players.player1.hand = { RFWARD }
        local p1 = spy_provider("none", nil)
        only(p1)
        local log, undo = spy_windows()
        SpellsSwift.check_timing_window(
            "damage_about_to_be_dealt",
            { target_id = "a", attacker_id = "r", damage = 6 },
            function() end
        )
        State.resolve_decision({ card_name = WARD })
        undo()
        assert.are.equal(1, windows_named(log, "spell_play"), chat())
        local d = State.pending_decision
        assert.are.equal("swift_reaction", d and d.type)
        assert.are.equal("player1", d.player_key)
    end)

    it("SR3. a counter swift answering a spell goes through the seam too (nested spell_play window)", function()
        board()
        table.insert(State.players.player2.hand, HEAL)
        table.insert(State.players.player1.hand, RFWARD)
        local p1, c1 = spy_provider("spy", nil)
        only(p1)
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type, chat())
        State.resolve_decision({ card_name = RFWARD })
        assert.are.equal(2, #c1, "the heal, then Red's counter: " .. chat())
        assert.are.equal(HEAL, c1[1].ctx.card_name)
        assert.are.equal(RFWARD, c1[2].ctx.card_name)
        assert.are.equal("reactive", c1[2].ctx.door)
        assert.is_true(got[1].cancelled, "Red's counter cancelled the heal")
    end)
end)

-- =========================================================================
describe("S206 seam: the doors that are not doors", function()
    ---Blue's active Raider `a` granted Spell Recall (Ring of Time's skill; the item is not the subject here), Blue's
    ---damaged Raider `b`, Healing Light in `pile`'s discard (default Blue's own). Red's Raider far off.
    local function recall_board(pile)
        local stats = Bridge._map_card_stats(CARD_DB[RAIDER])
        State.add_test_unit({
            unit_id = "a",
            owner = "player2",
            card_name = RAIDER,
            position = { 0, 1, 0 },
            stats = stats,
            skills = { { name = "Spell Recall", level = 1 } },
            max_health = stats.hp,
            health = stats.hp,
        })
        EffectRegistry.register_unit_skills("a")
        card_unit("b", "player2", { 3, 1, 0 }, RAIDER, 4)
        card_unit("r", "player1", { 0, 1, 20 }, RAIDER)
        State.players[pile or "player2"].discard = { HEAL }
        activate("a")
    end

    ---Recall Healing Light from `pile` onto `b`; the snapshot each provider takes, and the run's facts.
    local function recall(pile, providers_answer)
        local played, resolved, from_discard = 0, {}, 0
        Events.on("on_spell_played", function()
            played = played + 1
        end, { source_id = "s206_spy_played" })
        Events.on("on_spell_resolved", function(p)
            resolved[#resolved + 1] = p
        end, { source_id = "s206_spy_resolved" })
        Events.on("on_spell_played_from_discard", function()
            from_discard = from_discard + 1
        end, { source_id = "s206_spy_from_discard" })
        local log, undo = spy_windows()
        local p1, c1 = spy_provider("spy", providers_answer, function()
            return {
                ap = State.current_activation and State.current_activation.ap,
                in_discard = count(State.players[pile].discard, HEAL),
                played = played,
                b_health = State.units.b.health,
                depth = ResolutionStack.depth(),
            }
        end)
        only(p1)
        local ap0 = State.current_activation.ap
        local got = {}
        APSkills.use_skill("a", "Spell Recall", { HEAL, pile, { "b" } }, function(r)
            got[#got + 1] = r
        end)
        undo()
        return {
            calls = c1,
            got = got,
            ap0 = ap0,
            resolved = resolved,
            from_discard = from_discard,
            counter_windows = windows_named(log, "spell_play"),
        }
    end

    it(
        "SN1. Spell Recall IS a door (builder's ruling, S206 F3): asked once, after the AP and the card leave, "
            .. "before the spell resolves; then the counter window (S312)",
        function()
            recall_board()
            local r = recall("player2", nil)
            assert.are.equal(1, #r.calls, "the recalled spell is PLAYED: " .. chat())
            local c = r.calls[1]
            assert.are.equal("recall", c.ctx.door)
            assert.are.equal("player2", c.ctx.player_key, "the recall's user plays it")
            assert.are.equal(HEAL, c.ctx.card_name)
            assert.are.equal(0, c.ctx.cost, "without spending echo")
            assert.are.equal(r.ap0 - 2, c.snap.ap, "the 2 AP are spent first")
            assert.are.equal(0, c.snap.in_discard, "the card has left the discard")
            assert.are.equal(1, c.snap.played, "on_spell_played first")
            assert.are.equal(1, c.snap.depth, "the recall's frame is pushed")
            assert.are.equal(4, c.snap.b_health, "before the resolver")
            -- no cancel: the recall resolves and banishes exactly as before
            assert.are.equal(9, State.units.b.health)
            assert.are.equal(1, count(State.players.player2.banish, HEAL))
            assert.are.equal(0, count(State.players.player2.discard, HEAL))
            -- S312 (triage6 R12, by card text): a recalled spell is played, so the counter window opens
            assert.are.equal(1, r.counter_windows, "Spell Recall opens the counter window")
            assert.are.equal(1, #r.got)
            assert.is_true(r.got[1].valid)
            assert.is_falsy(r.got[1].cancelled)
            assert.is_false(r.resolved[1].cancelled)
            assert.are.equal(1, r.from_discard, "Molech's Augury trigger: played from the caster's own pile")
        end
    )

    it(
        "SN1b. a cancel at the recall door: no resolution, the AP stays spent, the card is NOT banished (it "
            .. "resolved nothing) and rests in the discard it came from; reported cancelled once",
        function()
            recall_board("player1")
            local r = recall("player1", { cancelled = true })
            assert.are.equal(1, #r.calls)
            assert.are.equal(4, State.units.b.health, "the heal never resolved")
            assert.are.equal(r.ap0 - 2, State.current_activation.ap, "the AP stays spent (no refund)")
            assert.are.equal(1, count(State.players.player1.discard, HEAL), "back in its owner's discard")
            assert.are.equal(0, count(State.players.player1.banish, HEAL), "not banished")
            assert.are.equal(0, count(State.players.player2.discard, HEAL))
            assert.are.equal(0, r.counter_windows)
            assert.are.equal(1, #r.got)
            assert.is_true(r.got[1].valid)
            assert.is_true(r.got[1].cancelled)
            assert.are.equal(1, #r.resolved)
            assert.is_true(r.resolved[1].cancelled)
            assert.are.equal(0, r.from_discard, "nothing resolved from a discard")
            assert.are.equal(0, ResolutionStack.depth(), "the frame popped")
            assert.are.equal(0, #(Spells._open_tails or {}), "the tail record closed")
        end
    )

    it("SN1c. control: no provider at all -- the recall is exactly what it was before the door", function()
        recall_board()
        only()
        local got = {}
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "b" } }, function(r)
            got[#got + 1] = r
        end)
        assert.are.equal(9, State.units.b.health)
        assert.are.equal(1, count(State.players.player2.banish, HEAL))
        assert.are.equal(1, #got)
        assert.is_true(got[1].valid)
        assert.is_falsy(got[1].cancelled)
    end)

    it("SN2. a nested cast (Runefold Acquisition from the discard) goes through the channel door once", function()
        board()
        State.players.player2.discard = { HEAL }
        State.current_activation._runefold_available = true
        local p1, c1 = spy_provider("canceller", { cancelled = true })
        only(p1)
        local got = {}
        Legacies.play_runefold_spell("player2", HEAL, { "b" }, function(r)
            got[#got + 1] = r
        end)
        assert.are.equal(1, #c1, chat())
        assert.are.equal("channel", c1[1].ctx.door)
        assert.are.equal(4, State.units.b.health, "cancelled: no heal")
        assert.is_true(got[1] and got[1].cancelled, "reported cancelled")
        -- a cancelled Runefold spell is not banished (it did not resolve): the counter precedent
        assert.are.equal(1, count(State.players.player2.discard, HEAL))
        assert.are.equal(0, count(State.players.player2.banish, HEAL))
    end)
end)
