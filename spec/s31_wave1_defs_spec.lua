-- S31 Stage B, WAVE 1: the seven channels whose target shape needs no new
-- slot kind -- only `unit`, `mode` and `item`, which `Phases._walk_target_slots`
-- has implemented since S29/S31 Stage A.
--
-- WHAT IS UNDER TEST. Not the walk -- Stage A's own spec
-- (`spec/s31_card_name_slot_spec.lua`) owns the mechanism, and does it by
-- installing invented slot lists on a probe def. This file is the opposite:
-- it installs NOTHING. Every test casts the REAL card through the REAL door
-- and asserts what the SHIPPED def in `lua/effects/spells.lua` offers. A test
-- that authored its own `target_slots` here would pass against a def that has
-- none, which is exactly the seven-card gap Stage B exists to close.
--
-- HOW EVERY TEST DRIVES IT. `Phases._action_spell(pk, name, nil)` -- the door a
-- seat comes through -- then one answer per slot, the way a click would.
--
-- 🔴 WHY THE CANDIDATE LIST IS ASSERTED AND NOT MERELY THE PROMPT. Six of these
-- seven cards carry a constraint the four-string filter vocabulary cannot say
-- ("within 10 inches of the unit you just named", "engaged with it", "of the
-- same rank or lower", "equipped with a non-relic item"). A `candidate_filter`
-- that silently does nothing STILL OPENS A PICKER, and the wrong unit is then
-- clickable and reaches the resolver looking legal -- where every one of these
-- resolvers re-checks the constraint and returns silently, spending the echo
-- and doing nothing. So each slot asserts its EXACT candidate set, extras
-- included: a wrong-but-non-empty list is red.
--
-- 🔴 AND WHY THE FLATTENED ARRAY IS ASSERTED SEPARATELY. Every resolver here
-- reads its answers POSITIONALLY (`targets[1]`, `targets[2]`, `targets[3]`),
-- and for four of the seven the two positions are not interchangeable:
-- Ravenous Swarm deals 4 to `targets[1]` and 2 to `targets[2]`, so a def that
-- declares ally-then-enemy hits your own unit for 4 at full echo and never
-- errors. Health and echo assertions cannot see an inverted order -- only the
-- array the walk composes can -- so `capture_casts` is armed wherever order
-- matters.
--
-- WHAT IS DELIBERATELY *NOT* HERE. The resolvers themselves. They shipped
-- long ago and have their own coverage; what has never existed is any way for
-- a seat to hand them their targets.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("actions")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
-- S78 F1: the pack modules, so the DEFINITIONS-wide fences (the mode-led sugar
-- fence) see Triumvirate Liturgy and Crackling Trap, both mode-led.
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.soul_mimicry")
require("effects.skills")
require("effects.legacies")
require("effects.active_relics")
require("phases")
require("terrain")
require("endgame")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S31 Stage B Wave 1 target slots", function()
    ---The seven cards this wave migrates, in the order the brief lists them.
    local WAVE_1 = {
        "Amblis Transposition",
        "Pact of Demise",
        "Ravenous Swarm",
        "Trial of Stone",
        "Rebounding Throw",
        "Call to Arms",
        "Dilemma of Fate",
    }

    ---Every printToAll message, in order.
    local said
    ---Every Spells.play_spell dispatch, in order, once `capture_casts` is armed.
    local casts

    ---@param needle string
    ---@return boolean
    local function said_anything_about(needle)
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    ---Build a unit whose stats.hp agrees with max_health -- a fixture where the
    ---two disagree looks harmless until a stat recompute resets health from
    ---stats.hp, and then a health assertion measures the recompute.
    ---
    ---`card_name` defaults to a REAL CARD_DB key rather than the uid, because
    ---three of these seven defs are filtered on card data the uid cannot carry:
    ---Pact of Demise reads `card_type` (its seeker exclusion) and `rank`, and
    ---Rebounding Throw reads an attachment's `card_type` to tell a relic from an
    ---item. A fixture whose card_name has no CARD_DB row makes every one of
    ---those read nil and the filter then passes everything -- green against a
    ---filter that does nothing.
    ---@param uid string
    ---@param owner string
    ---@param opts? table
    ---@return string uid
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_name = opts.card_name or "Arcane Sentinel",
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.health or 20,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = opts.attachments or {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = {
                acc = 3,
                pow = "3/1",
                rng = 10,
                spd = 4,
                def = 3,
                hp = opts.max_health or 20,
            },
            skills = opts.skills or {},
        }
        return uid
    end

    ---Answer the decision currently on screen, the way a seat click would.
    ---State.resolve_decision does not gate on the seat, so this answers an
    ---opponent-routed prompt (Dilemma of Fate's mode) exactly as it answers a
    ---caster-owned one -- which is the point: `player_key` is asserted
    ---separately, as the thing that decides WHO may click.
    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---Assert what is on screen. The is_not_nil half matters: with no
    ---`target_slots` on the def the cast falls straight through to
    ---Spells.play_spell, so a bare `.type` read would report a nil index in
    ---this harness instead of naming the picker that never opened.
    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---Cast a spell the way a seat does: the card is in hand, and the cast goes
    ---through Phases._action_spell with NO targets.
    ---@param pk string
    ---@param card_name string
    local function cast(pk, card_name)
        State.players[pk].hand = { card_name }
        Phases._action_spell(pk, card_name, nil)
    end

    ---Record every cast instead of resolving it. `Spells` is snapshot/restored
    ---by _tts_mock, so this cannot leak between tests.
    ---
    ---⚠️ FOR ORDER TESTS ONLY. The stub spends no echo and touches no hand, so
    ---any assertion about either is inert underneath it -- see `spy_casts`.
    local function capture_casts()
        Spells.play_spell = function(pk, name, targets, _done)
            local copy = {}
            for i, v in ipairs(targets or {}) do
                copy[i] = v
            end
            table.insert(casts, { pk = pk, card_name = name, targets = copy })
            return { valid = true }
        end
    end

    ---Record every cast and FORWARD it to the real `Spells.play_spell`.
    ---
    ---🔴 THE ABORT TESTS USE THIS, NOT `capture_casts`, AND THE DIFFERENCE IS
    ---THE WHOLE POINT. `assert_aborted_clean` claims three things: nothing was
    ---cast, no echo was charged, the card is still in hand. Under the recording
    ---STUB only the first is a claim about the world -- the stub cannot charge
    ---echo or empty a hand, so the other two hold whether the walk aborted or
    ---cast, and the day a change made the walk charge up front (the very
    ---contract those lines exist to defend) the tests would still pass.
    ---Forwarding restores them: a walk that failed to abort now runs the REAL
    ---play_spell, which deducts the echo and moves the card hand -> discard.
    local function spy_casts()
        local real = Spells.play_spell
        Spells.play_spell = function(pk, name, targets, done)
            local copy = {}
            for i, v in ipairs(targets or {}) do
                copy[i] = v
            end
            table.insert(casts, { pk = pk, card_name = name, targets = copy })
            return real(pk, name, targets, done)
        end
    end

    ---Assert the EXACT set of unit ids the painted picker offers -- missing
    ---entries AND extras. Read off `context.valid_targets`, which is
    ---`_prompt_spell_target`'s own recompute rather than the walk's internal
    ---copy: a predicate that narrowed only the walk's copy would narrow the
    ---empty-list CHECK and leave the picker wide open, which is strictly worse
    ---than not filtering at all.
    ---@param expected string[]
    ---@param msg? string
    local function assert_candidates(expected, msg)
        local prefix = (msg or "candidate list") .. " -- "
        assert.is_not_nil(State.pending_decision, prefix .. "no decision is pending")
        assert.are.equal(
            "action_select_spell_target",
            State.pending_decision.type,
            prefix .. "the pending decision is not a unit picker"
        )
        local offered = {}
        local total = 0
        for _, entry in ipairs((State.pending_decision.context or {}).valid_targets or {}) do
            offered[entry.unit_id] = true
            total = total + 1
        end
        local want = {}
        for _, uid in ipairs(expected) do
            want[uid] = true
            assert.is_true(offered[uid] == true, prefix .. "missing candidate: " .. uid)
        end
        for got in pairs(offered) do
            assert.is_true(want[got] == true, prefix .. "unexpected candidate offered: " .. tostring(got))
        end
        assert.are.equal(#expected, total, prefix .. "wrong number of candidate entries")
    end

    ---Assert the EXACT set of option VALUES on a card-pick style slot (mode /
    ---item), extras included.
    ---@param expected string[]
    ---@param msg? string
    local function assert_options(expected, msg)
        local prefix = (msg or "option list") .. " -- "
        assert.is_not_nil(State.pending_decision, prefix .. "no decision is pending")
        local counts = {}
        local total = 0
        for _, opt in ipairs((State.pending_decision.context or {}).options or {}) do
            local v = type(opt) == "table" and opt.value or opt
            counts[v] = (counts[v] or 0) + 1
            total = total + 1
        end
        local want = {}
        for _, name in ipairs(expected) do
            want[name] = true
            assert.is_not_nil(counts[name], prefix .. "missing option: " .. name)
        end
        for got in pairs(counts) do
            assert.is_true(want[got] == true, prefix .. "unexpected option offered: " .. tostring(got))
        end
        assert.are.equal(#expected, total, prefix .. "wrong number of option entries")
    end

    ---Every place a card name can be, as a list of location strings.
    ---
    ---🔴 USED WHEREVER "DESTROYED" IS A POSSIBLE OUTCOME, and that is why it
    ---returns a LIST rather than a boolean: a card that is in no pile and on no
    ---unit asserts as nothing at all, so the only way to catch it is to count
    ---the places it could be and require the count to be right. The failure
    ---message then says GONE FROM THE GAME instead of "expected true, got
    ---false".
    ---@param name string
    ---@return string[] locations
    local function where_is(name)
        local out = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            for _, pile in ipairs({ "hand", "deck", "discard", "banish" }) do
                for _, c in ipairs(State.players[pk][pile] or {}) do
                    if c == name then
                        table.insert(out, pk .. "." .. pile)
                    end
                end
            end
        end
        for uid, unit in pairs(State.units) do
            for _, c in ipairs(unit.attachments or {}) do
                if c == name then
                    table.insert(out, "equipped:" .. uid)
                end
            end
        end
        return out
    end

    ---Render `where_is` for a failure message.
    ---@param name string
    ---@return string
    local function located(name)
        local at = where_is(name)
        if #at == 0 then
            return name .. " is GONE FROM THE GAME"
        end
        return name .. " is at " .. table.concat(at, ", ")
    end

    ---Assert the FLATTENED positional array the walk composed, in order.
    ---Requires `capture_casts()`.
    ---@param expected any[]
    ---@param msg? string
    local function assert_targets(expected, msg)
        local prefix = (msg or "flattened targets") .. " -- "
        assert.are.equal(1, #casts, prefix .. "the walk must cast exactly once")
        local got = casts[1].targets
        assert.are.equal(#expected, #got, prefix .. "wrong number of answers reached the resolver")
        for i, v in ipairs(expected) do
            assert.are.equal(v, got[i], prefix .. "answer " .. i .. " is not what the resolver reads there")
        end
    end

    ---Assert the walk unwound without touching anything. Requires
    ---`spy_casts()` -- the FORWARDING recorder, so that `#casts` is a claim
    ---about the world AND the echo/hand lines can fail -- and `echo = 10`.
    ---
    ---🔴 NOT `capture_casts`. It used to say that, and under the swallowing stub
    ---the echo and hand assertions were documentation rather than fences: the
    ---stub never charges echo and never touches a hand, so both held on every
    ---path. The three assertions now fail independently -- `#casts` on a walk
    ---that cast at all, echo and hand on one that cast and let the real
    ---play_spell run.
    ---@param card_name string
    ---@param msg? string
    local function assert_aborted_clean(card_name, msg)
        assert_pending("action_choose_action", msg or "the seat must be handed back, not stranded")
        assert.are.equal(10, State.players.player1.echo, "an aborted walk must charge nothing")
        assert.are.equal(card_name, State.players.player1.hand[1], "and must leave the card in hand")
        assert.are.equal(0, #casts, "and must not cast")
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Terrain.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        said = {}
        casts = {}
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Units here are logical-only (no TTS objects), so the button painters
        -- would silently drop every entry. What is under test is the answer
        -- composition, not the button layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---Seed the caster and begin its activation. Every card here is a channel
    ---cast from an activation.
    ---@param opts? table forwarded to make_unit
    ---@return string uid
    local function seed_caster(opts)
        local caster = make_unit("u1", "player1", opts)
        Actions.begin_activation(caster)
        return caster
    end

    -- ============================================================
    -- 0. The shape itself. Cheap, and the one test that names all seven
    --    cards at once -- so a run that is red for the RIGHT reason
    --    reports "no target_slots" here and "no picker opened" everywhere
    --    else, rather than a nil index inside the harness.
    -- ============================================================

    describe("the seven Wave 1 defs", function()
        it("each declare an ordered target_slots list", function()
            for _, name in ipairs(WAVE_1) do
                local def = Spells.DEFINITIONS[name]
                assert.is_not_nil(def, "no such spell definition: " .. name)
                assert.are.equal(
                    "table",
                    type(def.target_slots),
                    name .. " has no target_slots, so no seat can hand its resolver any targets"
                )
                assert.is_true(#def.target_slots >= 1, name .. " declares an EMPTY target_slots list")
            end
        end)

        it("no MODE-led def carries the one-slot target_filter sugar", function()
            -- 🔴 A SET RELATIONSHIP OVER EVERY DEF, not a spot check on the one
            -- that was wrong. `target_filter` is sugar for "this card takes a
            -- single unit pick"; a def whose FIRST answer is a mode STRING
            -- cannot be described by it, and any reader that consults the sugar
            -- alone hands a unit id into the mode slot -- the S29 defect that
            -- made Rites of Healing paint a correct-looking ally list, match
            -- neither mode literal, fall off the end and heal nobody for 4 echo.
            --
            -- Inert today only because every cast door tests `target_slots`
            -- BEFORE `target_filter`. That is an ordering, not a guarantee, and
            -- the invariant is what the wave's own def comments assert
            -- ("NO def-level target_filter: slot 1 is a MODE slot"). Scanning
            -- all of DEFINITIONS rather than the three known ones is the point:
            -- the next mode-led card inherits the fence for free.
            local offenders = {}
            for name, def in pairs(Spells.DEFINITIONS) do
                local slots = def.target_slots
                if slots and slots[1] and slots[1].kind == "mode" and def.target_filter ~= nil then
                    table.insert(offenders, name .. " (target_filter = " .. tostring(def.target_filter) .. ")")
                end
            end
            table.sort(offenders)
            assert.are.equal(0, #offenders, "mode-led defs carrying def-level sugar: " .. table.concat(offenders, ", "))
        end)

        it("spells the owned-ally slot filter the same way on both cards that have one", function()
            -- ⚠️ VOCABULARY, AND SAID SO PLAINLY: `phases.lua`'s target scan
            -- resolves "allies" and "owned_allies" to the identical predicate
            -- (`unit.owner == pk`), so nothing about the game changes if this
            -- goes red. What it pins is that Call to Arms' ally slot and
            -- Barter's ally slot -- the same job, and both def comments claim
            -- their string is "the ONLY ownership enforcement on this card" --
            -- do not drift into two spellings that a reader will assume mean
            -- two different things.
            local cta = Spells.DEFINITIONS["Call to Arms"].target_slots[2]
            -- S130: Barter's ally slot is slot 3 and filtered per answer, by the
            -- card text "If you do [return an item], ... equip it to any ally you
            -- own" (asked only after a return; see s130 BT).
            local barter = Spells.DEFINITIONS["Barter"].target_slots[3]
            -- S261 (amended): Call to Arms' slot 2 is never asked by the walk any more (the card reveals first and
            -- its resolver asks after); its filter is nil whatever the answers. The bearer picker the resolver
            -- raises spells the job `owned_allies`, as Barter does.
            assert.are.equal("function", type(cta.filter), "Call to Arms slot 2 still declares its filter")
            assert.is_nil(cta.filter({ "play" }), "the walk never asks it")
            assert.is_nil(cta.filter({ "hand" }), "under no answer")
            assert.are.equal("owned_allies", Spells.call_to_arms_bearer_def("Scout's Boots").target_filter)
            assert.are.equal(
                "owned_allies",
                barter.filter({ "X", "u1|Y" }),
                "Barter's ally slot spells the same job the same way"
            )
            assert.is_nil(barter.filter({ "X", "none" }), "and after 'none' it contributes nothing")
        end)
    end)

    -- ============================================================
    -- 1. Amblis Transposition -- "Swap the positions of two units that are
    --    within 10 inches from each other."
    --
    --    Resolver (effects/spells.lua, `amblis_transposition`): targets[1]
    --    and targets[2] are unit ids and it re-checks
    --    `Movement.is_within(a, b, 10)`, returning silently when that fails.
    --    It does NOT check that the two are different units, so a picker that
    --    re-offers the unit slot 1 named lets a seat spend 4 echo swapping a
    --    unit with itself.
    --
    --    Distances: rim-to-rim, and with logical-only fixtures each base is
    --    the 0.75" fallback -- so rim = centre - 1.5. Centre 8 -> rim 6.5
    --    (inside 10); centre 20 -> rim 18.5 (outside).
    -- ============================================================

    describe("Amblis Transposition", function()
        ---@return nil
        local function seed_board()
            seed_caster({ position = { 0, 1, 0 } })
            make_unit("a1", "player1", { position = { 8, 1, 0 } })
            make_unit("e1", "player2", { position = { 2, 1, 0 } })
            make_unit("e_far", "player2", { position = { 20, 1, 0 } })
            Engagement.update()
        end

        it("offers EVERY unit on the board at slot 1", function()
            -- "two units", not "two of your units" -- an enemy pair is a legal
            -- swap and is most of what the card is for. `any_unit`, not
            -- `allies`.
            seed_board()

            cast("player1", "Amblis Transposition")

            assert_candidates({ "u1", "a1", "e1", "e_far" }, "Amblis slot 1")
        end)

        it("drops the unit slot 1 named, and everything outside 10 inches of it", function()
            -- Both halves in one set. e_far is a perfectly ordinary unit that a
            -- filter-free slot would offer, and u1 is the self-swap the
            -- resolver cannot refuse.
            seed_board()

            cast("player1", "Amblis Transposition")
            assert_candidates({ "u1", "a1", "e1", "e_far" }, "Amblis slot 1")
            answer({ target_id = "u1" })

            assert_candidates({ "a1", "e1" }, "Amblis slot 2, anchored on u1")
        end)

        it("measures the 10 inches RIM to rim, on both sides of the line", function()
            -- 🔴 A BOUNDARY PAIR, for the same reason Rebounding Throw needs
            -- one: the shipped board straddles no threshold between rim 6.5"
            -- and rim 18.5", so MEASURED, rewriting this predicate's 10 as a 7
            -- left the whole suite green. u_in and u_out sit one inch of RIM
            -- distance apart across the line (9.5 and 10.5 from u1; since S62
            -- on different axes), so the constant can no longer drift in
            -- either direction.
            --
            -- ⚠️ RIM, not centre: 11 units of centre distance is 9.5 inches of
            -- rim (two 0.75" bases) and 12 is 10.5, so a raw centre-distance
            -- substitution puts BOTH outside and this test says so. That half of
            -- the def's comment ("Rim-to-rim, matching it exactly") was
            -- unfalsifiable until now.
            seed_board()
            make_unit("u_in", "player2", { position = { 0, 1, 11 } }) -- rim 9.5" -> inside
            -- S62 (CA-17): u_out used to stand at (0, 12), one inch from u_in
            -- -- two bases overlapping, a board no table can hold -- and slot 2
            -- now also asks whether u1 FITS at u_in's spot (it did not: u_out
            -- was under it). Same 12 of centre distance from u1, on the other
            -- axis.
            make_unit("u_out", "player2", { position = { 12, 1, 0 } }) -- rim 10.5" -> outside
            Engagement.update()

            cast("player1", "Amblis Transposition")
            assert_pending("action_select_spell_target", "Amblis Transposition -- slot 1 never opened")
            answer({ target_id = "u1" })

            assert_candidates({ "a1", "e1", "u_in" }, "Amblis slot 2 across the 10 inch rim boundary")
        end)

        it("anchors the 10 inch test on slot 1's answer, not on the caster", function()
            -- The distinguishing case: e_far is within 10" of nothing, so a
            -- predicate that measured from the CASTER instead of from
            -- answers[1] would offer u1/a1/e1 here and be green on the test
            -- above. A mandatory slot with an empty candidate list aborts.
            seed_board()
            State.players.player1.echo = 10
            spy_casts()

            cast("player1", "Amblis Transposition")
            assert_pending("action_select_spell_target", "Amblis Transposition -- slot 1 never opened")
            answer({ target_id = "e_far" })

            assert_aborted_clean("Amblis Transposition", "nothing is within 10 inches of e_far")
        end)

        it("hands the resolver [1] and [2] in the order it swaps them", function()
            seed_board()
            capture_casts()

            cast("player1", "Amblis Transposition")
            assert_pending("action_select_spell_target", "Amblis Transposition -- slot 1 never opened")
            answer({ target_id = "u1" })
            assert_candidates({ "a1", "e1" }, "Amblis slot 2")
            answer({ target_id = "e1" })

            assert_targets({ "u1", "e1" }, "Amblis")
        end)

        it("charges nothing when the walk is cancelled at slot 2", function()
            seed_board()
            State.players.player1.echo = 10
            spy_casts()

            cast("player1", "Amblis Transposition")
            assert_pending("action_select_spell_target", "Amblis Transposition -- slot 1 never opened")
            answer({ target_id = "u1" })
            assert_pending("action_select_spell_target")
            answer("cancel")

            assert_aborted_clean("Amblis Transposition")
        end)
    end)

    -- ============================================================
    -- 2. Pact of Demise -- "Defeat a non-Seeker ally you own and an enemy of
    --    the same rank or lower that are engaged with each other."
    --
    --    Resolver (`pact_of_demise`): targets[1] is the ally (defeated first),
    --    targets[2] the enemy. It re-checks three things and returns silently
    --    on any of them -- ally card_type ~= "seeker", the two engaged, and
    --    `rank_order[enemy] <= rank_order[ally]` over
    --    `{ basic = 1, elite = 2, champion = 3, seeker = 4 }`.
    --
    --    ⚠️ THE SLOT'S RANK COMPARISON MUST USE THAT SAME MAP. A slot that
    --    ranked by any other order would paint a target the resolver then
    --    refuses -- 2 echo for nothing, nothing printed.
    --
    --    🔴 AND THAT MAP HAS A HOLE THIS FILE DOES NOT CLOSE. Seekers carry
    --    `rank = "legendary"` in CARD_DB, not `"seeker"` -- MEASURED on the
    --    Auric Evenhand row -- so `rank_order["legendary"]` is nil and the
    --    resolver's `or 1` tail ranks an enemy SEEKER as a BASIC. An enemy
    --    Seeker engaged with any chump ally is therefore already a legal Pact
    --    kill, and a slot that faithfully mirrors the map will faithfully
    --    PAINT it. Left uncovered deliberately: closing it is a change to the
    --    resolver's rank table, which is a rules decision, not a targeting one.
    --    Flagged so whoever migrates this def makes it on purpose.
    --
    --    Board: two enemies (one basic, one elite) both engaged with two
    --    allies (one basic, one elite), so the SAME pair of enemies produces
    --    two different answers depending on which ally slot 1 named. That is
    --    what separates "rank <= the ally's" from "same rank".
    -- ============================================================

    describe("Pact of Demise", function()
        local function seed_board()
            -- Engagement is rim-to-rim within 1", i.e. centres within 2.5".
            make_unit("e1", "player2", { position = { 0, 1, 0 }, card_name = "Arcane Sentinel" }) -- basic
            make_unit("e2", "player2", { position = { 0, 1, 2 }, card_name = "Akhenzan Shieldmage" }) -- elite
            make_unit("a1", "player1", { position = { 1, 1, 1 }, card_name = "Arcane Sentinel" }) -- basic
            make_unit("a_elite", "player1", { position = { -1, 1, 1 }, card_name = "Akhenzan Shieldmage" })
            -- Off on their own: engaged with nothing.
            make_unit("a_alone", "player1", { position = { 20, 1, 0 }, card_name = "Arcane Sentinel" })
            make_unit("s1", "player1", { position = { 22, 1, 0 }, card_name = "Auric Evenhand" }) -- seeker
            make_unit("e_alone", "player2", { position = { 40, 1, 0 }, card_name = "Arcane Sentinel" })
            seed_caster({ position = { 24, 1, 0 }, card_name = "Arcane Sentinel" })
            Engagement.update()
        end

        it("excludes the Seeker from the ally slot", function()
            -- ⚠️ THE CASTER IS IN THIS SET, DELIBERATELY. The card says "a
            -- non-Seeker ally you own" and the casting unit is one; nothing in
            -- the resolver excludes it either. Pinned so that if a later
            -- session decides a unit may not pact away itself, that is a
            -- decision made here rather than a filter quietly tightened.
            --
            -- s1 is the only unit dropped, and it is dropped on CARD DATA
            -- (card_type = "seeker" on the Auric Evenhand row) -- which is why
            -- every fixture in this file carries a real CARD_DB name.
            -- S266 (triage #16): slot 1 now also requires a legal partner --
            -- an engaged enemy of the same rank or lower -- so the caster u1
            -- and a_alone (both engaged with nobody) drop out as well.
            seed_board()

            cast("player1", "Pact of Demise")

            assert_candidates({ "a1", "a_elite" }, "Pact slot 1")
        end)

        it("offers only enemies ENGAGED with the ally and of no higher rank", function()
            -- e2 is engaged with a1 and fails on rank alone; e_alone is the
            -- right rank and fails on engagement alone. One of each, so a slot
            -- that implements only half the rule is red.
            seed_board()

            cast("player1", "Pact of Demise")
            assert_pending("action_select_spell_target", "Pact of Demise -- slot 1 never opened")
            answer({ target_id = "a1" })

            assert_candidates({ "e1" }, "Pact slot 2 behind a BASIC ally")
        end)

        it("widens to the higher-rank enemy when the ally outranks it", function()
            -- Same two enemies, different ally. A predicate reading "same rank"
            -- instead of "same rank or lower" offers only e2 here and is green
            -- on the test above.
            seed_board()

            cast("player1", "Pact of Demise")
            assert_pending("action_select_spell_target", "Pact of Demise -- slot 1 never opened")
            answer({ target_id = "a_elite" })

            assert_candidates({ "e1", "e2" }, "Pact slot 2 behind an ELITE ally")
        end)

        it("aborts when no ally is engaged with a legal partner, and says so as a rules outcome", function()
            -- S266 (triage #16): an ally engaged with nobody is no longer
            -- offered at slot 1, so a board with no legal pair at all aborts
            -- there, before anything is spent.
            seed_board()
            State.units.a1 = nil
            State.units.a_elite = nil
            Engagement.update()
            State.players.player1.echo = 10
            spy_casts()

            cast("player1", "Pact of Demise")

            -- The two aborts are one line apart in the walk and mean opposite
            -- things: "a real filter matched nothing" vs "this slot declares no
            -- filter at all". Only the first is a legal cast that fizzled.
            assert.is_true(
                said_anything_about("No valid targets"),
                "expected the empty-candidates refusal; saw: " .. table.concat(said, " | ")
            )
            assert.is_false(
                said_anything_about("has no target filter"),
                "slot 2 must declare a real filter -- this message means it declared none"
            )
            assert_aborted_clean("Pact of Demise")
        end)

        it("hands the resolver the ally at [1] and the enemy at [2]", function()
            -- Inverted, the resolver reads an ENEMY as the ally: its seeker and
            -- rank checks then run against the wrong card and it defeats the
            -- pair in the wrong order (ally first is what the resolver
            -- serialises on).
            seed_board()
            capture_casts()

            cast("player1", "Pact of Demise")
            assert_pending("action_select_spell_target", "Pact of Demise -- slot 1 never opened")
            answer({ target_id = "a1" })
            answer({ target_id = "e1" })

            assert_targets({ "a1", "e1" }, "Pact of Demise")
        end)

        it("charges nothing when the walk is cancelled at slot 2", function()
            seed_board()
            State.players.player1.echo = 10
            spy_casts()

            cast("player1", "Pact of Demise")
            assert_pending("action_select_spell_target", "Pact of Demise -- slot 1 never opened")
            answer({ target_id = "a1" })
            assert_pending("action_select_spell_target")
            answer("cancel")

            assert_aborted_clean("Pact of Demise")
        end)
    end)

    -- ============================================================
    -- 3. Ravenous Swarm -- "Deal 4 damage to an enemy and 2 damage to an
    --    ally."
    --
    --    Resolver (`ravenous_swarm`): targets[1] takes 4, targets[2] takes 2.
    --    No unexpressible constraint at all -- this is the clean control for
    --    the wave, and the card where ORDER is the whole risk: swap the two
    --    slots and the spell deals 4 to your own unit and 2 to theirs, with
    --    every unit alive, no message, and full echo spent.
    -- ============================================================

    describe("Ravenous Swarm", function()
        local function seed_board()
            seed_caster({ position = { 0, 1, 0 } })
            make_unit("a1", "player1", { position = { 10, 1, 0 } })
            make_unit("e1", "player2", { position = { 20, 1, 0 } })
            make_unit("e2", "player2", { position = { 30, 1, 0 } })
            Engagement.update()
        end

        it("asks for the ENEMY first", function()
            seed_board()

            cast("player1", "Ravenous Swarm")

            assert_candidates({ "e1", "e2" }, "Ravenous Swarm slot 1")
        end)

        it("asks for the ALLY second", function()
            seed_board()

            cast("player1", "Ravenous Swarm")
            assert_pending("action_select_spell_target", "Ravenous Swarm -- slot 1 never opened")
            answer({ target_id = "e1" })

            assert_candidates({ "u1", "a1" }, "Ravenous Swarm slot 2")
        end)

        it("hands the resolver [1] = the 4-damage enemy, [2] = the 2-damage ally", function()
            seed_board()
            capture_casts()

            cast("player1", "Ravenous Swarm")
            assert_pending("action_select_spell_target", "Ravenous Swarm -- slot 1 never opened")
            answer({ target_id = "e1" })
            answer({ target_id = "a1" })

            assert_targets({ "e1", "a1" }, "Ravenous Swarm")
        end)

        it("charges nothing when the walk is cancelled at slot 2", function()
            seed_board()
            State.players.player1.echo = 10
            spy_casts()

            cast("player1", "Ravenous Swarm")
            assert_pending("action_select_spell_target", "Ravenous Swarm -- slot 1 never opened")
            answer({ target_id = "e1" })
            assert_pending("action_select_spell_target")
            answer("cancel")

            assert_aborted_clean("Ravenous Swarm")
        end)
    end)

    -- ============================================================
    -- 4. Trial of Stone -- "An ally performs a melee attack. Then the
    --    defender performs a melee attack against that ally."
    --
    --    Resolver (`trial_of_stone`): targets[1] is the attacking ally,
    --    targets[2] the defender, and it drives `Combat.resolve_attack` with
    --    no validation of its own -- so an out-of-reach defender is not
    --    refused here, it is ATTACKED, at whatever range, and the "melee
    --    attack" the card describes happens across the board.
    --
    --    That makes slot 2's `candidate_filter` the only enforcement of the
    --    word "melee" on this card. `Combat.validate_melee_attack` is the
    --    predicate, so the picker inherits Reach, Ranged Only and line of
    --    effect for free rather than re-deriving a distance.
    -- ============================================================

    describe("Trial of Stone", function()
        local function seed_board()
            make_unit("a1", "player1", { position = { 0, 1, 0 } })
            make_unit("e1", "player2", { position = { 2, 1, 0 } }) -- rim 0.5" -> melee legal
            make_unit("e2", "player2", { position = { 8, 1, 0 } }) -- rim 6.5" -> melee illegal
            seed_caster({ position = { 30, 1, 0 } }) -- reaches neither
            Engagement.update()
        end

        it("offers every ally at slot 1", function()
            seed_board()

            cast("player1", "Trial of Stone")

            assert_candidates({ "u1", "a1" }, "Trial of Stone slot 1")
        end)

        it("offers only defenders the chosen ally could actually melee", function()
            seed_board()

            cast("player1", "Trial of Stone")
            assert_pending("action_select_spell_target", "Trial of Stone -- slot 1 never opened")
            answer({ target_id = "a1" })

            assert_candidates({ "e1" }, "Trial of Stone slot 2")
        end)

        it("aborts when the chosen ally can melee nobody", function()
            -- The caster is 30" from both enemies. A slot 2 that measured from
            -- anything other than answers[1] would still offer e1 here.
            seed_board()
            State.players.player1.echo = 10
            spy_casts()

            cast("player1", "Trial of Stone")
            assert_pending("action_select_spell_target", "Trial of Stone -- slot 1 never opened")
            answer({ target_id = "u1" })

            assert.is_true(
                said_anything_about("No valid targets"),
                "expected the empty-candidates refusal; saw: " .. table.concat(said, " | ")
            )
            assert.is_false(
                said_anything_about("has no target filter"),
                "slot 2 must declare a real filter -- this message means it declared none"
            )
            assert_aborted_clean("Trial of Stone")
        end)

        it("hands the resolver [1] = the attacking ally, [2] = the defender", function()
            seed_board()
            capture_casts()

            cast("player1", "Trial of Stone")
            assert_pending("action_select_spell_target", "Trial of Stone -- slot 1 never opened")
            answer({ target_id = "a1" })
            answer({ target_id = "e1" })

            assert_targets({ "a1", "e1" }, "Trial of Stone")
        end)

        it("charges nothing when the walk is cancelled at slot 2", function()
            seed_board()
            State.players.player1.echo = 10
            spy_casts()

            cast("player1", "Trial of Stone")
            assert_pending("action_select_spell_target", "Trial of Stone -- slot 1 never opened")
            answer({ target_id = "a1" })
            assert_pending("action_select_spell_target")
            answer("cancel")

            assert_aborted_clean("Trial of Stone")
        end)
    end)

    -- ============================================================
    -- 5. Rebounding Throw -- "An ally equipped with an item performs a ranged
    --    attack with +2 POW against an enemy within 6 inches. After resolving
    --    the attack, return the equipped item to its owner's hand."
    --
    --    Resolver (`rebounding_throw`): [1] ally, [2] enemy, [3] the
    --    attachment NAME it unequips and pushes into hand.
    --
    --    ⚠️ THE RESOLVER RE-CHECKS NOTHING -- not the 6 inches, not the item.
    --    It rolls and calls `Combat.resolve_attack(ally, enemy, "ranged", die)`
    --    at whatever distance it is handed. So slot 2's predicate is not a UX
    --    narrowing here, it is the ONLY enforcement of "within 6 inches" on
    --    this card. (Contrast Amblis and Pact, whose resolvers re-check and
    --    fizzle silently: there a wrong picker costs echo, here it fires an
    --    attack the card does not allow. Trial of Stone is the same class.)
    --
    --    🔴 SLOT 3 MUST DECLARE `on_slot = 1`. The item branch defaults its
    --    source to `i - 1`, which here is slot 2 -- the ENEMY, whose
    --    attachments are not the ones being thrown. On this board that
    --    default aborts the whole cast ("No items to choose"); on a board
    --    where the enemy happens to be carrying something it would silently
    --    offer THEIR kit and unequip it from the ally that never had it.
    --
    --    🔴 AND SLOT 1 MUST REQUIRE A NON-RELIC ITEM. Slot 3 is mandatory and
    --    excludes relics, so an ally holding only a relic answers slots 1 and
    --    2 and then strands the walk at slot 3 -- two clicks spent, nothing
    --    cast, and no way to tell that from a bug.
    -- ============================================================

    describe("Rebounding Throw", function()
        local function seed_board()
            make_unit("a1", "player1", {
                position = { 0, 1, 0 },
                attachments = { "Scout's Boots", "Boots of Celerity" },
            })
            -- Relic only: cannot satisfy slot 3, so must not reach slot 1.
            make_unit("a_relic", "player1", {
                position = { 32, 1, 0 },
                attachments = { "Boots of Celerity" },
            })
            make_unit("e1", "player2", { position = { 6, 1, 0 } }) -- rim 4.5" -> inside 6"
            make_unit("e2", "player2", { position = { 20, 1, 0 } }) -- rim 18.5" -> outside
            seed_caster({ position = { 30, 1, 0 } }) -- carries nothing at all
            Engagement.update()
        end

        it("offers only allies carrying a non-relic item at slot 1", function()
            -- Three allies, one legal. u1 fails on "no attachments at all",
            -- a_relic on "nothing slot 3 could return" -- two different halves
            -- of the same predicate.
            seed_board()

            cast("player1", "Rebounding Throw")

            assert_candidates({ "a1" }, "Rebounding Throw slot 1")
        end)

        it("offers only enemies within 6 inches of the throwing ally", function()
            seed_board()

            cast("player1", "Rebounding Throw")
            assert_pending("action_select_spell_target", "Rebounding Throw -- slot 1 never opened")
            answer({ target_id = "a1" })

            assert_candidates({ "e1" }, "Rebounding Throw slot 2")
        end)

        it("lists the THROWING ALLY's items at slot 3, relics excluded", function()
            -- Two assertions in one list: the source is slot 1 (not the
            -- default i-1, which is the enemy) and the relic is dropped.
            seed_board()

            cast("player1", "Rebounding Throw")
            assert_pending("action_select_spell_target", "Rebounding Throw -- slot 1 never opened")
            answer({ target_id = "a1" })
            answer({ target_id = "e1" })

            assert_pending("action_select_spell_slot_item", "slot 3 must be an item slot")
            assert_options({ "Scout's Boots" }, "Rebounding Throw slot 3")
        end)

        it("hands the resolver [1] ally, [2] enemy, [3] item NAME", function()
            seed_board()
            capture_casts()

            cast("player1", "Rebounding Throw")
            assert_pending("action_select_spell_target", "Rebounding Throw -- slot 1 never opened")
            answer({ target_id = "a1" })
            answer({ target_id = "e1" })
            answer({ card_name = "Scout's Boots" })

            assert_targets({ "a1", "e1", "Scout's Boots" }, "Rebounding Throw")
        end)

        it("charges nothing when the walk is cancelled at slot 2", function()
            seed_board()
            State.players.player1.echo = 10
            spy_casts()

            cast("player1", "Rebounding Throw")
            assert_pending("action_select_spell_target", "Rebounding Throw -- slot 1 never opened")
            answer({ target_id = "a1" })
            assert_pending("action_select_spell_target")
            answer("cancel")

            assert_aborted_clean("Rebounding Throw")
        end)

        it("measures the 6 inches RIM to rim, and does not let the validator swallow the clause", function()
            -- 🔴 A BOUNDARY PAIR, because the constant is otherwise free to
            -- drift by twelve inches with the whole suite green: MEASURED, the
            -- old board straddled no threshold between 4.5" and 18.5", so
            -- `Movement.is_within(ally, enemy, 6)` could be rewritten as 16 with
            -- nothing red. e_in and e_out sit 1 inch apart across the line.
            --
            -- 🔴 AND THE PAIR IS WHAT KEEPS THE PRINTED CLAUSE ALIVE NOW THAT
            -- `Combat.validate_ranged_attack` is the second conjunct. The
            -- validator runs its OWN range test at effective RNG, which is 10 on
            -- this fixture -- so it admits both boundary units, and only the
            -- printed 6 separates them. Delete the `is_within(..., 6)` conjunct
            -- and a seat throws its boots at an enemy 6.5 inches away.
            --
            -- ⚠️ RIM, not centre: 7 units of centre distance is 5.5 inches of
            -- rim (two 0.75" bases), 8 is 6.5. A raw centre-distance
            -- substitution puts BOTH outside and this test says so.
            seed_board()
            make_unit("e_in", "player2", { position = { 0, 1, 7 } }) -- rim 5.5" -> inside
            make_unit("e_out", "player2", { position = { -8, 1, 0 } }) -- rim 6.5" -> outside
            Engagement.update()

            cast("player1", "Rebounding Throw")
            assert_pending("action_select_spell_target", "Rebounding Throw -- slot 1 never opened")
            answer({ target_id = "a1" })

            assert_candidates({ "e1", "e_in" }, "Rebounding Throw slot 2, across the 6 inch rim boundary")
        end)

        -- AMENDED 2026-12-06 by the owner's ruling (docs/decisions.md, "Rebounding Throw"): "it should allow it even
        -- for melee only units". The card's printed 6 inches is the throw's range for every thrower (RNG 0 or any
        -- RNG); line of sight is still needed. Before, slot 2 ran `Combat.validate_ranged_attack` (S31 fix round F17)
        -- and an RNG 0 thrower -- most units -- was offered nothing.
        --
        -- ⚠️ WHAT THIS FIXTURE CANNOT SEE: the line-of-sight half. `Movement.has_los` goes through `Physics.cast`,
        -- which the spec mock answers with an empty hit list, so LoS is unconditionally clear here.
        it("offers an RNG 0 (melee-only) thrower the enemies within the card's 6 inches", function()
            seed_board()
            make_unit("a_norng", "player1", { position = { 0, 1, 2 }, attachments = { "Scout's Boots" } })
            State.units["a_norng"].stats.rng = 0
            Engagement.update()

            cast("player1", "Rebounding Throw")
            assert_candidates({ "a1", "a_norng" }, "slot 1 screens the ITEM")
            answer({ target_id = "a_norng" })

            assert_candidates({ "e1" }, "an RNG 0 thrower: the card's 6 inches, rim to rim")
        end)

        it("gives a thrower with a short RNG the card's 6 inches too, never more", function()
            seed_board()
            State.units["a1"].stats.rng = 3 -- e1 is 4.5" away rim to rim: past its RNG, inside the card's 6
            make_unit("e_out", "player2", { position = { -8, 1, 0 } }) -- rim 6.5" -> outside
            Engagement.update()

            cast("player1", "Rebounding Throw")
            answer({ target_id = "a1" })

            assert_candidates({ "e1" }, "the card's 6 inches, whatever the thrower's RNG")
        end)

        it("offers no enemy to a thrower whose RNG is printed '-' (it can never make a ranged attack)", function()
            -- RB: RNG "-" -> cannot make ranged attacks ever (docs/reference/game_rules.md); the ruling names
            -- melee-only units (RNG 0). Paxos Gorehorn prints ACC and POW but no RNG.
            seed_board()
            State.players.player1.echo = 10
            spy_casts()
            make_unit("a_null", "player1", {
                card_name = "Paxos Gorehorn",
                position = { 0, 1, 2 },
                attachments = { "Scout's Boots" },
            })
            Engagement.update()

            cast("player1", "Rebounding Throw")
            answer({ target_id = "a_null" })

            assert.is_true(
                said_anything_about("No valid targets for Rebounding Throw"),
                "an empty mandatory slot must say so: " .. table.concat(said, " | ")
            )
            assert.is_true(
                said_anything_about("printed '-'"),
                "the refusal must give the reason: " .. table.concat(said, " | ")
            )
            assert_aborted_clean("Rebounding Throw", "a thrower that can never shoot must abort before the echo")
        end)
    end)

    -- ============================================================
    -- 6. Call to Arms -- "Reveal one card at a time from the top of your deck
    --    until you reveal an item. You may play it without spending echo or
    --    add it to your hand."
    --
    --    Resolver (`call_to_arms`): targets[1] is "play" or "hand"; targets[2]
    --    is the ally to equip onto, and is read ONLY on the "play" branch.
    --    Its only guard on that id is `State.units[ally_id]` -- it never checks
    --    ownership -- so slot 2's `allies` filter is what stops the item being
    --    equipped onto an ENEMY unit.
    --
    --    🔴 THIS CARD IS THE MECHANISM'S ONLY SHIPPED USER OF THE NIL-FILTER
    --    SKIP. A slot `filter` that resolves to nil yields an empty candidate
    --    list, which on an `optional` slot is how the slot skips itself --
    --    and `target_filter` is deliberately the one synth field with no
    --    `or def.X` fallback so that stays true. Both branches are tested:
    --    one where the slot opens, one where it must contribute NOTHING.
    --
    --    ⚠️ And "nothing" is literal. An empty optional slot inserts no
    --    placeholder, so under "hand" the resolver must receive an array of
    --    length ONE. A padded nil would not merely be untidy: `#targets`
    --    is what several resolvers in this file bound their loops with.
    -- ============================================================

    describe("Call to Arms", function()
        local function seed_board()
            seed_caster({ position = { 0, 1, 0 } })
            make_unit("a1", "player1", { position = { 10, 1, 0 } })
            make_unit("e1", "player2", { position = { 20, 1, 0 } })
            Engagement.update()
        end

        -- S261 (amended, owner rule fault 2026-12-17): the card REVEALS FIRST and asks after. The walk asks
        -- nothing (both slots skip; slot 1 contributes "reveal"), the resolver reveals, then raises the same
        -- two prompts -- naming the item -- from its own continuation. These tests pin that order now; the
        -- full set is spec/s261_call_to_arms_order_spec.lua.
        it("reveals first, then asks play-or-hand, and offers exactly those two", function()
            seed_board()
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Unmake" }

            cast("player1", "Call to Arms")

            assert_pending("action_select_spell_slot_mode", "slot 1 must be a mode slot")
            assert_options({ "play", "hand" }, "Call to Arms slot 1")
            assert.are.equal(
                "player1",
                State.pending_decision.player_key,
                "the CASTER chooses -- this card gives the opponent no say"
            )
        end)

        it("opens an ally slot under 'play'", function()
            seed_board()
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Unmake" }

            cast("player1", "Call to Arms")
            assert_pending("action_select_spell_slot_mode", "Call to Arms -- slot 1 never opened")
            answer({ card_name = "play" })

            assert_candidates({ "u1", "a1" }, "Call to Arms slot 2 under 'play'")
        end)

        it("the walk asks nothing and hands the resolver { 'reveal' }", function()
            seed_board()
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Unmake" }
            capture_casts()

            cast("player1", "Call to Arms")

            assert.is_nil(State.pending_decision, "no question before the reveal")
            assert_targets({ "reveal" }, "Call to Arms, the walk's answers")
        end)

        it("under 'play' the item goes onto the picked ally", function()
            seed_board()
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Unmake" }

            cast("player1", "Call to Arms")
            assert_pending("action_select_spell_slot_mode", "Call to Arms -- the mode prompt never opened")
            answer({ card_name = "play" })
            answer({ target_id = "a1" })

            assert.are.same({ "equipped:a1" }, where_is("Scout's Boots"), located("Scout's Boots"))
        end)

        it("SKIPS the ally slot entirely under 'hand'", function()
            -- The whole nil-filter mechanism in one test. A slot 2 that stayed
            -- "allies" under "hand" would raise a picker here -- a question the
            -- printed card never asks -- and the answer would land in
            -- targets[2], which the resolver ignores.
            seed_board()
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Unmake" }

            cast("player1", "Call to Arms")
            assert_pending("action_select_spell_slot_mode", "Call to Arms -- slot 1 never opened")
            answer({ card_name = "hand" })

            assert.is_true(
                State.pending_decision == nil or State.pending_decision.type == "action_choose_action",
                "no second prompt may be raised under 'hand'"
            )
            assert.are.same({ "player1.hand" }, where_is("Scout's Boots"), located("Scout's Boots"))
        end)

        -- S261 (amended): the questions come AFTER the reveal, i.e. after the cast is paid and resolving -- a
        -- declined bearer picker cannot un-cast it. It is compelled (asked again, bounded); past the bound the
        -- item takes the card's other branch, the hand.
        it("a cancelled ally prompt cannot undo the cast: past the re-ask bound the item goes to the hand", function()
            seed_board()
            State.players.player1.echo = 10
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Unmake" }

            cast("player1", "Call to Arms")
            assert_pending("action_select_spell_slot_mode", "Call to Arms -- slot 1 never opened")
            answer({ card_name = "play" })
            assert_pending("action_select_spell_target")
            for _ = 1, 20 do
                if not State.pending_decision or State.pending_decision.type ~= "action_select_spell_target" then
                    break
                end
                answer("cancel")
            end

            assert.are.same({ "player1.hand" }, where_is("Scout's Boots"), located("Scout's Boots"))
            assert.are.equal(8, State.players.player1.echo, "the cast was paid before the question")
        end)

        it("never paints a bearer the equip is about to refuse", function()
            -- 🔴 THE PICKER HALF OF THE BLOCKER, AND AN EXACT SET BECAUSE BOTH
            -- FAILURE DIRECTIONS ARE LIVE. `EffectRegistry.equip_attachment`
            -- refuses on exactly two bearer-side grounds for a plain item --
            -- the Clumsy skill, and `item_count >= max_items` (1, or 2 with
            -- Man-at-Arms) -- and the reveal loop only ever stops on a
            -- `card_type == "attachment"` card, so both are knowable before the
            -- pick. One ally of each kind is on this board, so a predicate that
            -- checks only capacity leaves a_clumsy in, one that checks only
            -- Clumsy leaves a_full in, and one that does nothing leaves both.
            -- The caster carries nothing and must stay in.
            seed_board()
            make_unit("a_full", "player1", { position = { 12, 1, 0 }, attachments = { "Great Shield" } })
            make_unit("a_clumsy", "player1", { position = { 14, 1, 0 }, skills = { "Clumsy" } })
            State.players.player1.deck = { "Scout's Boots" }

            cast("player1", "Call to Arms")
            assert_pending("action_select_spell_slot_mode", "Call to Arms -- slot 1 never opened")
            answer({ card_name = "play" })

            assert_candidates({ "u1", "a1" }, "Call to Arms slot 2, bearers that can actually take an item")
        end)

        it("skips the ally slot -- and keeps the item -- when NO ally can equip", function()
            -- The empty-candidate case, and it must NOT abort: the slot is
            -- `optional`, so an empty list skips it, the answers array stays at
            -- length one, and the resolver takes its degrade-to-hand path --
            -- which is exactly what the printed "or add it to your hand"
            -- allows. An abort here would make the card uncastable on a board
            -- where every ally happens to be carrying something.
            seed_board()
            State.units["u1"].attachments = { "Great Shield" }
            State.units["a1"].attachments = { "Great Shield" }
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Unmake" }

            cast("player1", "Call to Arms")
            -- S261 (amended): with no ally able to take it, nothing is asked at all -- not even play-or-hand
            -- ("play" would be a choice with no effect); the item goes to the hand

            assert_pending("action_choose_action", "no prompt may be raised when no ally can take the item")
            assert.are.same(
                { "player1.hand" },
                where_is("Scout's Boots"),
                "the revealed item must reach the hand: " .. located("Scout's Boots")
            )
            assert.are.equal(28, State.players.player1.echo, "and the cast still happened -- 2 echo")
        end)

        it("degrades the item to HAND when the equip is refused, instead of destroying it", function()
            -- 🔴 THE BLOCKER, AT THE RESOLVER, WHICH IS WHERE THE RULE LIVES.
            -- The filter above keeps a seat from painting a dead pick; it is not
            -- a rule, and the SCRIPTED door -- a targets array handed straight to
            -- Spells.play_spell, which is what Spell Recall and Stage 3's bot
            -- are -- never walks a slot at all.
            --
            -- The card has already been POPPED OFF THE DECK by the time the
            -- equip is attempted, so a discarded refusal return left it in no
            -- deck, no hand, no discard, no banish and on no unit: destroyed,
            -- silently, at full echo. `where_is` is the instrument because that
            -- outcome asserts as nothing.
            seed_board()
            State.units["a1"].attachments = { "Great Shield" } -- item cap is 1
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Unmake" }
            State.players.player1.hand = { "Call to Arms" }

            Spells.play_spell("player1", "Call to Arms", { "play", "a1" })

            assert.are.same(
                { "player1.hand" },
                where_is("Scout's Boots"),
                "a refused equip must leave the card SOMEWHERE: " .. located("Scout's Boots")
            )
            assert.are.same({ "Great Shield" }, State.units["a1"].attachments, "and the bearer is unchanged")
            assert.is_true(
                said_anything_about("cannot equip Scout's Boots"),
                "and it must say why: " .. table.concat(said, " | ")
            )
        end)

        it("still equips when the bearer CAN take it -- the control", function()
            -- Keeps the test above honest: a resolver that never equipped
            -- anything would satisfy it just as well.
            seed_board()
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Unmake" }
            State.players.player1.hand = { "Call to Arms" }

            Spells.play_spell("player1", "Call to Arms", { "play", "a1" })

            assert.are.same(
                { "equipped:a1" },
                where_is("Scout's Boots"),
                "the ordinary path must still work: " .. located("Scout's Boots")
            )
            assert.is_false(said_anything_about("cannot equip"), table.concat(said, " | "))
        end)

        it("degrades to HAND when the scripted door names an ENEMY bearer", function()
            -- 🔴 THE SAME HOLE BARTER HAD, ON THE ONE SIBLING WHOSE DEF COMMENT
            -- ALREADY NAMED IT (S31 fix round). "Equip it to an ally" means an
            -- ally YOU own; slot 2's `owned_allies` filter enforced that for a
            -- seat and NOTHING enforced it for the scripted door, which reached
            -- the resolver with `State.units[ally_id]` as the whole test.
            -- MEASURED pre-fix: the caster's own deck item docked onto the
            -- OPPONENT's unit, for 2 echo, in silence.
            --
            -- ⚠️ A DEGRADE, NOT AN ABORT, AND THAT DISTINCTION IS THE CARD'S
            -- OWN. Call to Arms prints "or add it to your hand", so a refused
            -- bearer loses the equip and not the card -- exactly what a Clumsy
            -- or full bearer already gets. Contrast Barter, which has no
            -- printed alternative and refuses outright. `where_is` is the
            -- instrument because "destroyed" asserts as nothing: the card has
            -- already been popped off the deck by the time the bearer is
            -- judged.
            seed_board()
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Unmake" }
            State.players.player1.hand = { "Call to Arms" }

            Spells.play_spell("player1", "Call to Arms", { "play", "e1" })

            assert.are.same(
                { "player1.hand" },
                where_is("Scout's Boots"),
                "the item must reach the CASTER's hand, not an enemy: " .. located("Scout's Boots")
            )
            assert.are.equal(0, #State.units["e1"].attachments, "and the enemy takes nothing")
            assert.is_true(
                said_anything_about("is not your ally -- the item goes to your hand instead"),
                "and the caller with no HUD is told why: " .. table.concat(said, " | ")
            )
        end)
    end)

    -- ============================================================
    -- 7. Dilemma of Fate -- "An OPPONENT chooses an effect for you to
    --    resolve: choose an ally, it recovers 8 health / choose up to two
    --    enemies, deal 4 damage to each."
    --
    --    Resolver (`dilemma_of_fate`): targets[1] is "heal" or "damage";
    --    under "heal" it heals targets[2]; under "damage" it damages
    --    targets[2] and targets[3] (`for i = 2, math.min(3, #targets)`).
    --
    --    Two things no other card in this wave needs, and both are asserted
    --    as the SEAT rather than as an outcome:
    --      * slot 1 carries `answered_by = "opponent"`, so its `player_key`
    --        is the other seat -- which is what every ownership gate in
    --        ui.lua reads. A slot that dropped the field would raise the
    --        prompt at the caster's seat: the authored rule inverted, with
    --        nothing printed, and the caster picking their own dilemma.
    --      * slot 2's `filter` AND `max_targets` are both functions of
    --        answers[1] -- allies/1 under "heal", enemies/2 under "damage".
    -- ============================================================

    describe("Dilemma of Fate", function()
        local function seed_board()
            seed_caster({ position = { 0, 1, 0 } })
            make_unit("a1", "player1", { position = { 10, 1, 0 } })
            make_unit("e1", "player2", { position = { 20, 1, 0 } })
            make_unit("e2", "player2", { position = { 30, 1, 0 } })
            Engagement.update()
        end

        it("routes the mode prompt to the OPPONENT", function()
            seed_board()

            cast("player1", "Dilemma of Fate")

            assert_pending("action_select_spell_slot_mode", "slot 1 must be a mode slot")
            assert_options({ "heal", "damage" }, "Dilemma of Fate slot 1")
            assert.are.equal(
                "player2",
                State.pending_decision.player_key,
                "player_key is the seat that must answer -- the card says an OPPONENT chooses"
            )
        end)

        it("asks the CASTER for the target, having asked the opponent for the mode", function()
            -- The handoff back. `answered_by` is per-slot; a def that set it on
            -- both slots would let the opponent choose which of your allies
            -- gets healed, and a walk that leaked slot 1's key into slot 2
            -- would also invert which units count as "allies".
            seed_board()

            cast("player1", "Dilemma of Fate")
            assert_pending("action_select_spell_slot_mode", "Dilemma of Fate -- slot 1 never opened")
            answer({ card_name = "heal" })

            assert_candidates({ "u1", "a1" }, "Dilemma slot 2 under 'heal'")
            assert.are.equal("player1", State.pending_decision.player_key, "the CASTER chooses which ally is healed")
            assert.are.equal(1, State.pending_decision.context.max_targets, "'heal' names ONE ally")
        end)

        it("swaps slot 2 to enemies, two of them, under 'damage'", function()
            seed_board()

            cast("player1", "Dilemma of Fate")
            assert_pending("action_select_spell_slot_mode", "Dilemma of Fate -- slot 1 never opened")
            answer({ card_name = "damage" })

            assert_candidates({ "e1", "e2" }, "Dilemma slot 2 under 'damage'")
            assert.are.equal(
                2,
                State.pending_decision.context.max_targets,
                "'damage' names UP TO TWO enemies -- an arity of 1 makes the card half a card"
            )
        end)

        ---S273 fix round (F1, developer's ruling under delegation): a paid
        ---Dilemma whose opponent never answered (a give-up, a refused render)
        ---is not ended with nothing -- the opponent's choice is taken by default,
        ---the FIRST printed option ("heal"), said in plain words, and the caster's
        ---own target is asked next (compelled). Answered, the heal resolves.
        local function assert_defaulted_to_heal(msg)
            assert.is_true(
                said_anything_about("so the first option was taken by default"),
                msg .. " -- said in plain words: " .. table.concat(said, " | ")
            )
            assert_pending("action_select_spell_target", msg)
            assert.are.equal("player1", State.pending_decision.player_key, msg .. " -- the caster's own slot")
            assert.is_true(State.pending_decision.context.mandatory == true, msg .. " -- compelled")
            assert.are.equal(7, State.players.player1.echo, msg .. " -- paid before the opponent was asked")
            assert.is_nil(State.players.player1.hand[1], msg .. " -- the card is not back in hand")
            State.units["a1"].health = 5
            answer({ target_id = "a1" })
            assert.are.equal(13, State.units["a1"].health, msg .. " -- the heal resolved (5 + 8)")
            assert.are.equal("Dilemma of Fate", State.players.player1.discard[1], msg .. " -- it is discarded")
            assert.are.equal(20, State.units["e1"].health, msg .. " -- the damage mode did not run")
        end

        ---S273: the cast is dispatched with the answers given BEFORE the payment
        ---(none: slot 1 commits the cast) and the paid cast appends the rest in
        ---place, so the targets table is recorded by reference and read after.
        local function spy_casts_by_ref()
            local real = Spells.play_spell
            Spells.play_spell = function(pk, name, targets, done)
                table.insert(casts, { pk = pk, card_name = name, targets = targets })
                return real(pk, name, targets, done)
            end
        end

        it("hands the resolver [1] = 'heal', [2] = the ally", function()
            seed_board()
            spy_casts_by_ref()

            cast("player1", "Dilemma of Fate")
            assert_pending("action_select_spell_slot_mode", "Dilemma of Fate -- slot 1 never opened")
            answer({ card_name = "heal" })
            answer({ target_id = "a1" })

            assert_targets({ "heal", "a1" }, "Dilemma of Fate, heal branch")
        end)

        it("hands the resolver [1] = 'damage', then both enemies at [2] and [3]", function()
            -- The resolver's damage loop starts at 2 and stops at 3, so a
            -- multi-select whose answers landed anywhere else damages nobody.
            seed_board()
            spy_casts_by_ref()

            cast("player1", "Dilemma of Fate")
            assert_pending("action_select_spell_slot_mode", "Dilemma of Fate -- slot 1 never opened")
            answer({ card_name = "damage" })
            answer({ targets = { "e1", "e2" } })

            assert_targets({ "damage", "e1", "e2" }, "Dilemma of Fate, damage branch")
        end)

        it("S273: slot 2 cannot be cancelled -- the cast is paid before the opponent chooses", function()
            -- Rules 7.3: "1. Declare spell and spend echo." Until S273 the
            -- caster saw the opponent's choice and could cancel here for free
            -- (this test used to assert exactly that). The cost is now paid
            -- before slot 1 is asked, so slot 2 is compelled by the committed
            -- walk (Phases.resume_deferred_walk), not by the def: a cancel is
            -- asked again.
            seed_board()
            State.players.player1.echo = 10
            spy_casts()

            cast("player1", "Dilemma of Fate")
            assert_pending("action_select_spell_slot_mode", "Dilemma of Fate -- slot 1 never opened")
            assert.are.equal(7, State.players.player1.echo, "paid before the opponent is asked")
            answer({ card_name = "heal" })
            assert_pending("action_select_spell_target")
            assert.is_true(State.pending_decision.context.mandatory == true, "no Cancel painted")
            answer("cancel")

            assert_pending("action_select_spell_target", "a cancel is asked again")
            assert.are.equal(7, State.players.player1.echo, "and nothing is refunded")
        end)

        -- ========================================================
        -- RULING 2 -- THE OPPONENT MAY NOT DECLINE.
        --
        -- 🔴 THE SESSION OWNER, S31: "No decline -- must choose." The printed
        -- card is "an OPPONENT CHOOSES an effect for you to resolve", not "an
        -- opponent may choose. Before the ruling every prompt this walk raised
        -- carried a live Decline, so the non-caster's best button was always
        -- the one that annulled the caster's cast -- strictly better for them
        -- than either printed option.
        --
        -- ⚠️ WHAT THE DECLINE ACTUALLY COST, MEASURED, because the obvious
        -- guess is wrong in the caster's favour and a later reader must not go
        -- hunting for a refund path that never existed: it spent NO echo and
        -- discarded NOTHING. The walk does no engine work until the last slot
        -- resolves, so the abort ran long before Spells.play_spell and the
        -- dragged card went back to the caster's hand. The defect was the RULE
        -- (a compelled choice that could be refused) plus the SILENCE (the
        -- abort printed nothing at all), not the price.
        --
        -- ⚠️ THE SEAT-EMPTY HALF OF THE RULING NEEDS NOTHING FROM THE DEF and
        -- is therefore not tested here: ui.lua's `_prompt_owner_ok` already
        -- falls open to every colour when nobody is seated at the owner's, so
        -- whoever IS there answers -- and since `mandatory` paints no decline
        -- for anyone, that person must pick one of the two effects.
        -- ========================================================

        it("declares the OPPONENT's mode slot mandatory -- and only that slot", function()
            -- The cheap shape test. Asserted on the def rather than through a
            -- prompt so a run that is red for the right reason names the field
            -- here, not as "the walk aborted" three tests down.
            local slots = Spells.DEFINITIONS["Dilemma of Fate"].target_slots
            assert.is_true(slots[1].mandatory == true, "the compelled choice is the OPPONENT's mode pick")
            -- ⚠️ THE FAILURE MESSAGE HERE USED TO CITE A MECHANISM ("a unit
            -- slot cannot be made mandatory -- the walk aborts the cast by name
            -- if one is") THAT NO LONGER EXISTS. Since the S31 fix round the
            -- walk honours `mandatory` on all four slot kinds -- Barter's ally
            -- slot is the shipped user -- so a Dilemma slot 2 carrying it would
            -- quietly compel the CASTER's own target pick, which is a rules
            -- change and not a crash. This assertion is now the only thing
            -- stopping it.
            -- S273: slot 2 is still not mandatory ON THE DEF -- the caster's
            -- pick is compelled by the committed walk once the cast is paid
            -- (Phases.resume_deferred_walk), which is what every door shares.
            assert.is_not_true(slots[2].mandatory, "slot 2's compulsion comes from the paid cast, not the def")
        end)

        it("RE-RAISES the mode slot when the opponent declines, instead of aborting the cast", function()
            -- 🔴 THE RULING ITSELF. Pre-ruling this decline unwound the whole
            -- walk and handed the caster back their card.
            --
            -- The re-raise is asserted as a SECOND RAISE of the same prompt at
            -- the same seat, counted at State._on_pending_decision, not merely
            -- as "something is still pending": an abort also leaves something
            -- pending (action_choose_action), and a walk that re-raised a
            -- DIFFERENT slot would satisfy a bare type check on the first.
            seed_board()
            State.players.player1.echo = 10
            spy_casts()
            local raises = 0
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_mode" then
                    raises = raises + 1
                end
            end

            cast("player1", "Dilemma of Fate")
            assert.are.equal(1, raises, "fixture: the mode slot must have opened once")
            answer("decline")

            assert.are.equal(2, raises, "a declined compelled slot is asked AGAIN")
            assert_pending("action_select_spell_slot_mode", "and it is the SAME slot, not the next one")
            assert.are.equal(
                "player2",
                State.pending_decision.player_key,
                "and still at the opponent's seat -- a re-raise must not quietly hand it to the caster"
            )
            assert.is_true(
                State.pending_decision.context.mandatory == true,
                "and still compelled, so the HUD paints no decline on the retry either"
            )
            -- S273: the cast was paid BEFORE slot 1 was first asked (rules 7.3),
            -- so the echo is spent once and the card is held; the re-raise
            -- neither refunds nor charges again.
            assert.are.equal(7, State.players.player1.echo, "paid once, before the first ask")
            assert.is_nil(State.players.player1.hand[1], "the card is held by the paid cast")
            assert.are.equal(1, #casts, "one cast, waiting on the opponent")
        end)

        it("still resolves normally once the opponent does answer", function()
            -- 🔴 THE HALF THAT STOPS THE RE-RAISE FROM BEING A TRAP. A slot that
            -- re-raised on EVERY answer would satisfy the test above and make
            -- the card unplayable; this is the only assertion that separates
            -- "declines are refused" from "answers are refused".
            seed_board()
            State.players.player1.echo = 10

            cast("player1", "Dilemma of Fate")
            answer("decline")
            assert_pending("action_select_spell_slot_mode", "fixture: the decline must have re-raised")
            answer({ card_name = "damage" })

            assert_candidates({ "e1", "e2" }, "a real answer advances the walk exactly as before")
            answer({ targets = { "e1", "e2" } })

            assert.are.equal(7, State.players.player1.echo, "Dilemma of Fate costs 3")
            assert.are.equal(16, State.units["e1"].health, "and both enemies take their 4")
            assert.are.equal(16, State.units["e2"].health)
        end)

        it("BOUNDS the re-raise -- a seat that only ever declines falls out to the first option", function()
            -- 🔴 WITHOUT THIS THE RULING IS A FREEZE, NOT A RULE. The re-raise
            -- runs inside the decision callback, and with an auto-resolver
            -- installed (the harness, and whatever Stage 3's bot ends up being)
            -- State.set_pending_decision resolves INLINE -- so each re-raise is
            -- a nested frame rather than a fresh event, and an unbounded one is
            -- a stack overflow swallowed into State._last_decision_drain_error.
            --
            -- The bound is the SAME cap and the same per-type consecutive
            -- counter phases.lua's unrecognised-answer path uses
            -- (MAX_UNRECOGNISED_REPROMPTS = 3), and the give-up falls through to
            -- the walk's ORDINARY on_cancel -- so the escape hatch and a plain
            -- decline land on exactly one teardown.
            --
            -- ⚠️ FOUR DECLINES, NOT THREE: the counter increments before the
            -- comparison, so declines 1..3 re-prompt and the FOURTH gives up.
            seed_board()
            State.players.player1.echo = 10
            spy_casts()
            local raises = 0
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_mode" then
                    raises = raises + 1
                end
            end

            cast("player1", "Dilemma of Fate")
            for _ = 1, 4 do
                answer("decline")
            end

            assert.are.equal(4, raises, "three re-prompts and no more -- the fourth decline is the last")
            assert.is_true(
                said_anything_about("still declined after 3 re-prompts"),
                "the give-up must say why it stopped asking: " .. table.concat(said, " | ")
            )
            -- S273: the cast was paid before slot 1 was asked, so the bounded
            -- escape may not end it with nothing. S273 fix round (F1): the
            -- opponent's choice is taken by default -- the first printed option.
            assert_defaulted_to_heal("the bounded escape takes the first option for the opponent")
        end)

        it("does NOT re-raise a refused render -- that unwinds", function()
            -- 🔴 A DECLINE AND A REFUSED RENDER ARRIVE ON DIFFERENT CHANNELS,
            -- and only the first may re-raise. A decline is an ANSWER: the
            -- decision was cleared and the callback ran, so re-raising is a
            -- fresh prompt over an empty slot. A refused render never reaches
            -- that callback -- UI_Decision.show returns false, main.lua clears
            -- the decision and fires on_refused -- and re-raising THAT would
            -- re-enter the render that just failed.
            --
            -- The instrument is the RAISE COUNT. "The cast unwound" is also what
            -- a slot that never opened looks like, so a test asserting only the
            -- teardown would keep passing if the mandatory flag stopped being
            -- read at all.
            seed_board()
            State.players.player1.echo = 10
            spy_casts()
            local attempts = 0
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_mode" then
                    attempts = attempts + 1
                    error("simulated HUD render failure")
                end
            end

            cast("player1", "Dilemma of Fate")
            State._on_pending_decision = nil

            assert.are.equal(1, attempts, "a refused render is attempted ONCE -- it is not a decline")
            -- S273: no refund (the cast is paid); S273 fix round (F1): the
            -- unanswered choice is taken by default rather than ending the cast.
            assert_defaulted_to_heal("and the walk goes on with the default rather than spinning on the failed render")
        end)
    end)
end)
