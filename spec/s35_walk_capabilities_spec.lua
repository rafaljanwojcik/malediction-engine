-- S35 Stage B: the four shared walk capabilities (A1-A4) that the remaining
-- base-set channel defs ride. NO new slot kinds -- everything here is a new
-- FIELD or SOURCE on the kinds the walk already implements, so
-- SpellsSwift.BUILT_SLOT_KINDS, DECISION_BTN_CHOICES, CARD_PICK_TYPES and the
-- UI_Decision.show chain are untouched (spec/s33_mutation_fixes_spec.lua's
-- source scan is the fence on that).
--
-- WHAT IS UNDER TEST, per capability:
--   * A1 -- `pk` threaded as the 4th argument into every function-valued slot
--     field, in the walk's `resolve_field` AND the liveness mirror
--     `_slot_has_candidates`'s `field`. The doctrine is pk-not-active-player:
--     quickened and reaction walks run at a NON-active pk, so a field function
--     reading State.active_player answers for the wrong seat.
--   * A2 -- the peek source: `{kind="card_name", source="peek", peek_count=N}`
--     enumerates the deduped TOP N of the caster's own deck, purely (the deck
--     is byte-identical afterwards), through the shared dedupe / card_filter /
--     empty-options machinery. Opponent-deck peeks and opponent-answered peeks
--     are refused.
--   * A3 -- the optional-slot toolkit: `slot.skip` (a resolve_field function;
--     truthy skips the slot without a prompt), `slot.skip_value` (the
--     placeholder a skipped slot contributes, for answer-arity stability --
--     the anti-Rippling-shift measure), `slot.decline_skips` (a decline on a
--     card_name slot SKIPS instead of aborting the walk -- the "you MAY"
--     channel), and function-valued `mandatory` via resolve_field.
--   * A4 -- `reveal_hidden`: the hidden-pile refusal gains a HAND-only,
--     caster-answered-only exemption, with a public announcement line
--     (Mind Harvest: "look at your opponent's hand"). Decks stay refused
--     unconditionally.
--
-- HOW EVERY CAST-DOOR TEST DRIVES IT. Through `Phases._action_spell` -- the
-- real door a seat comes through -- then by answering each pending decision the
-- way a click would (State.resolve_decision), exactly as
-- spec/s31_card_name_slot_spec.lua established. The probe def is "Shatter"
-- with its `target_slots` temporarily replaced (saved and restored), because an
-- invented card has no CARD_DB row and CARD_DB is what card_filter is handed.
-- The two direct `_walk_target_slots` / `_slot_has_candidates` calls exist to
-- pin the pk DOCTRINE (the walk runs at the pk it was HANDED, which in a
-- reaction is the responder), which no caster-side cast can distinguish from
-- State.active_player.
--
-- WHY OPTION LISTS ARE ASSERTED EXACTLY, extras included: a pile enumerated
-- from the wrong window (the whole deck instead of the top N), an un-run
-- filter and a dedupe that never happened all produce perfectly plausible
-- non-empty pickers. `assert_options` is red on both a missing entry AND an
-- extra one.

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
require("phases")
require("bridge")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S35 walk capabilities (A1-A4)", function()
    ---Every printToAll message, in order.
    local said
    ---Every Spells.play_spell dispatch, in order, once `capture_casts` is armed.
    local casts
    ---Defs whose `target_slots` this test replaced: def table -> original value.
    ---Restored in after_each rather than inline: an assertion failure raises and
    ---would skip an inline restore, and `_tts_mock.restore` cannot reach here
    ---(it copies Spells.DEFINITIONS one level deep, key -> def REFERENCE, so a
    ---field written on the def table itself survives it).
    local slot_backups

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

    ---How many printed lines contain the needle. The reveal_hidden announcement
    ---must print EXACTLY once -- "at least once" would stay green if the walk
    ---announced on every re-raise or on both the paint and the answer.
    ---@param needle string
    ---@return number
    local function count_said(needle)
        local n = 0
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end

    ---Build a unit whose stats.hp agrees with max_health.
    ---@param uid string
    ---@param owner string
    ---@param opts? table
    ---@return string uid
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_name = opts.card_name or uid,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.health or 20,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = {
                acc = 3,
                pow = "3/1",
                rng = 0,
                spd = 4,
                def = 3,
                hp = opts.max_health or 20,
            },
            skills = opts.skills or {},
        }
        return uid
    end

    ---Swap a def's `target_slots` for the duration of one test.
    ---@param spell string a real Spells.DEFINITIONS key
    ---@param slots table[]|nil
    local function with_slots(spell, slots)
        local def = Spells.DEFINITIONS[spell]
        assert.is_not_nil(def, "no such spell definition: " .. tostring(spell))
        if slot_backups[def] == nil then
            -- `false` marks "there was no target_slots", which nil cannot.
            slot_backups[def] = def.target_slots or false
        end
        def.target_slots = slots
    end

    ---Answer the decision currently on screen, the way a seat click would.
    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---Cast a spell the way a seat does: card in hand, through Phases._action_spell.
    ---@param pk string
    ---@param card_name string
    ---@param also_in_hand? string[]
    local function cast(pk, card_name, also_in_hand)
        local hand = { card_name }
        for _, name in ipairs(also_in_hand or {}) do
            table.insert(hand, name)
        end
        State.players[pk].hand = hand
        Phases._action_spell(pk, card_name, nil)
    end

    ---Record every cast instead of resolving it. `Spells` is snapshot/restored
    ---by _tts_mock, so this cannot leak.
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

    ---S273: record every cast and FORWARD it to the real play_spell, keeping the
    ---targets table BY REFERENCE: a walk stopped in front of a committing slot
    ---casts with the answers so far and the paid cast appends the rest in place.
    local function spy_casts_by_ref()
        local real = Spells.play_spell
        Spells.play_spell = function(pk, name, targets, done)
            table.insert(casts, { pk = pk, card_name = name, targets = targets })
            return real(pk, name, targets, done)
        end
    end

    ---The option VALUES on the pending decision, as a multiset.
    ---@return table<string, number> counts
    ---@return number total
    local function option_counts()
        local d = State.pending_decision
        local counts = {}
        local total = 0
        for _, opt in ipairs((d and d.context and d.context.options) or {}) do
            local v = type(opt) == "table" and opt.value or opt
            counts[v] = (counts[v] or 0) + 1
            total = total + 1
        end
        return counts, total
    end

    ---Assert the EXACT set of names offered -- missing entries AND extras.
    ---@param expected string[]
    ---@param msg? string
    local function assert_options(expected, msg)
        local prefix = (msg or "option list") .. " -- "
        assert.is_not_nil(State.pending_decision, prefix .. "no decision is pending")
        local counts, total = option_counts()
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

    ---A card_filter that keeps only channel cards ("Scout's Boots" is an
    ---attachment, so it is the excluded half of every filter test).
    ---@param card table|nil the CARD_DB row
    ---@return boolean
    local function channels_only(card)
        return card ~= nil and card.card_type == "channel"
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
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
        slot_backups = {}
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Units here are logical-only (no TTS objects), so the button painters
        -- would silently drop every entry. Under test is the walk's answer
        -- composition, not the button layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        for def, orig in pairs(slot_backups or {}) do
            def.target_slots = orig or nil
        end
        slot_backups = {}
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---Seed the standard board: an activated caster and one enemy.
    ---@return string caster uid
    local function seed()
        local caster = make_unit("u1", "player1")
        make_unit("e1", "player2", { health = 10, max_health = 10 })
        Actions.begin_activation(caster)
        return caster
    end

    -- ============================================================
    -- A1. pk threaded into function-valued slot fields.
    -- ============================================================

    describe("A1: pk as the 4th argument to function-valued fields", function()
        it("resolve_field hands (answers, per_slot, trigger_context, pk) to a field function", function()
            seed()
            local got = {}
            with_slots("Shatter", {
                {
                    kind = "mode",
                    prompt = "probe",
                    options = function(a, _p, c, pk_arg)
                        got.answers = a
                        got.ctx = c
                        got.pk = pk_arg
                        return { { value = "go", label = "go" } }
                    end,
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_mode")
            assert.are.equal("player1", got.pk, "the walk must hand its own pk as the 4th field argument")
        end)

        it("the pk handed to a field function is the WALK's pk, never State.active_player", function()
            -- The reaction shape: SpellsSwift casts a swift through this same
            -- walk with the RESPONDER's key while the active player is the other
            -- seat. A field function that needs the answering seat must get it
            -- as an argument -- reading State.active_player here answers for
            -- the attacker.
            seed()
            State.active_player = "player1"
            local got_pk, got_ctx
            local ctx = { marker = "trigger" }
            local def = {
                target_slots = {
                    {
                        kind = "mode",
                        prompt = "probe",
                        options = function(_a, _p, c, pk_arg)
                            got_pk = pk_arg
                            got_ctx = c
                            return { { value = "go", label = "go" } }
                        end,
                    },
                },
            }

            Phases._walk_target_slots("player2", "probe", def, {
                on_targets = function() end,
                on_cancel = function() end,
                trigger_context = ctx,
            })

            assert.are.equal(
                "player2",
                got_pk,
                "a responder-pk walk must hand the RESPONDER's key, not the active player's"
            )
            assert.are.equal(ctx, got_ctx, "and the trigger context must still ride third, unchanged")
        end)

        it("the liveness mirror hands pk as the 4th field argument too", function()
            -- The mirror exists to agree with the walk; an options function that
            -- narrows on pk would otherwise answer differently here than there.
            local got_pk, got_ctx
            local ctx = { marker = "trigger" }
            local slot = {
                kind = "mode",
                options = function(_a, _p, c, pk_arg)
                    got_pk = pk_arg
                    got_ctx = c
                    return { { value = "go", label = "go" } }
                end,
            }

            local live = Phases._slot_has_candidates("player2", {}, slot, ctx)

            assert.is_true(live)
            assert.are.equal("player2", got_pk, "the mirror must hand the probe's pk as the 4th field argument")
            assert.are.equal(ctx, got_ctx)
        end)
    end)

    -- ============================================================
    -- A2. The peek source.
    -- ============================================================

    describe("A2: source = peek", function()
        it("paints the deduped top N of the caster's deck, and ONLY the top N", function()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "peek",
                    -- A function, deliberately: peek_count rides resolve_field,
                    -- so this is also the A1 fence on the peek path -- a
                    -- peek_count that narrows on the wrong seat is exactly the
                    -- doctrine violation A1 exists to prevent.
                    peek_count = function(_a, _p, _c, pk_arg)
                        assert.are.equal("player1", pk_arg, "peek_count must receive the walk's pk")
                        return 3
                    end,
                    prompt = "Shatter -- keep which of the top 3?",
                },
            })
            -- Two copies in the window (dedupe), and a fourth card BELOW the
            -- window that must not leak in.
            State.players.player1.deck = { "Twin Flames", "Twin Flames", "Bone Shard", "Dark Bindings" }

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name", "a peek slot raises the shared card_name picker")
            assert_options({ "Twin Flames", "Bone Shard" }, "deduped top-3")
        end)

        it("peeking is PURE: the deck is byte-identical after the paint and after the answer", function()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "peek", peek_count = 2, prompt = "Shatter -- keep one" },
            })
            State.players.player1.deck = { "Twin Flames", "Bone Shard", "Dark Bindings" }

            -- S276: a peek slot is asked after the payment (Phases.slot_commits_cast); the walk itself is what
            -- this pins, so it is driven unpaid (no_defer), as the resumed walk asks it.
            Phases._walk_target_slots("player1", "Shatter", Spells.DEFINITIONS["Shatter"], {
                no_defer = true,
                on_targets = function(t)
                    local copy = {}
                    for i, v in ipairs(t or {}) do
                        copy[i] = v
                    end
                    table.insert(casts, { pk = "player1", card_name = "Shatter", targets = copy })
                end,
            })

            assert_pending("action_select_spell_slot_card_name")
            assert.are.same(
                { "Twin Flames", "Bone Shard", "Dark Bindings" },
                State.players.player1.deck,
                "the paint must not reorder, draw or remove -- the resolver's own re-peek must see the painted list"
            )

            answer({ card_name = "Bone Shard" })

            assert.are.same(
                { "Twin Flames", "Bone Shard", "Dark Bindings" },
                State.players.player1.deck,
                "the WALK does no engine work until the last slot -- moving the card is the resolver's job"
            )
            assert.are.equal(1, #casts)
            assert.are.same({ "Bone Shard" }, casts[1].targets)
        end)

        it("card_filter runs over the peek window, not the whole deck", function()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "peek",
                    peek_count = 2,
                    prompt = "Shatter -- keep a channel",
                    card_filter = function(card)
                        return channels_only(card)
                    end,
                },
            })
            -- Scout's Boots (attachment) is IN the window and must be filtered
            -- out; Dark Bindings (channel) is BELOW the window and must not be
            -- offered even though the filter would keep it.
            State.players.player1.deck = { "Scout's Boots", "Twin Flames", "Dark Bindings" }

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Twin Flames" }, "filtered peek window")
        end)

        it("a peek answered by the opponent is refused: deck tops are hidden", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "peek", peek_count = 3, answered_by = "opponent" },
            })
            State.players.player1.deck = { "Twin Flames", "Bone Shard" }

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("would show a hidden"),
                "the existing hidden-pile refusal must fire for a peek routed to the other seat"
            )
            assert_pending("action_choose_action", "refused at raise: no slot prompt, seat handed back")
            assert.are.equal(0, #casts, "a refused walk must not cast")
            assert.are.equal(30, State.players.player1.echo, "and must spend nothing")
        end)

        it("a peek of the OPPONENT's deck is refused by name", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "peek", peek_count = 2, source_owner = "opponent" },
            })
            State.players.player2.deck = { "Convoke" }

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("peek the opponent's deck"),
                "an opponent-deck peek is a leak with no printed card behind it -- refused BY NAME, not silently"
            )
            assert.are.equal(0, #casts)
            assert.are.equal(30, State.players.player1.echo)
        end)

        it("a faulted peek_count aborts loudly with nothing spent", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "peek",
                    peek_count = function()
                        error("boom")
                    end,
                },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("Could not compute the peek count"),
                "F3: a throw is not a number and not a skip -- it aborts loudly"
            )
            assert.are.equal(0, #casts)
            assert.are.equal(30, State.players.player1.echo)
            assert.are.equal("Shatter", State.players.player1.hand[1], "the card stays in hand")
        end)

        it("a non-number peek_count aborts loudly", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "peek", peek_count = "three" },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")

            assert.is_true(said_anything_about("Could not compute the peek count"))
            assert.are.equal(0, #casts)
        end)

        -- S35 fix round (F3-3): a count that cannot yield a window is the same
        -- authoring mistake as a non-number. Before the guard rejected these,
        -- _peek_top returned an empty window and the walk printed "No cards to
        -- name" -- a rules-shaped refusal for an authoring bug, exactly the
        -- misattribution the guard's own comment says it exists to close.
        for _, case in ipairs({ { 0, "zero" }, { -3, "negative" }, { 0 / 0, "NaN" } }) do
            local bad, label = case[1], case[2]
            it("a " .. label .. " peek_count aborts loudly, never as a rules outcome", function()
                capture_casts()
                seed()
                with_slots("Shatter", {
                    { kind = "card_name", source = "peek", peek_count = bad },
                })
                State.players.player1.deck = { "Twin Flames", "Bone Shard" }

                cast("player1", "Shatter")

                assert.is_true(
                    said_anything_about("Could not compute the peek count"),
                    label .. " must be named an authoring mistake"
                )
                assert.is_false(
                    said_anything_about("No cards to name"),
                    "a windowless count must NOT read as an empty deck -- the deck holds two cards"
                )
                assert.are.equal(0, #casts)
                assert.are.equal(30, State.players.player1.echo, "nothing spent")
            end)
        end

        it("the liveness mirror falls OPEN on a windowless peek_count", function()
            -- The walk names the mistake loudly at raise time; withholding the
            -- card here would hide it instead (the mirror's own doctrine).
            State.players.player1.deck = { "Twin Flames" }
            for _, bad in ipairs({ 0, -3, 0 / 0 }) do
                local slot = { kind = "card_name", source = "peek", peek_count = bad }
                assert.is_true(
                    Phases._slot_has_candidates("player1", {}, slot, nil),
                    "peek_count " .. tostring(bad) .. " must fall open, not probe an empty window"
                )
            end
        end)

        it("an empty deck aborts a mandatory peek slot with nothing spent", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "peek", peek_count = 3 },
            })
            State.players.player1.deck = {}

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("No cards to name"),
                "the shared empty-options machinery must own the empty window"
            )
            assert.are.equal(0, #casts)
            assert.are.equal(30, State.players.player1.echo)
        end)

        it("an empty deck SKIPS an optional peek slot and the walk continues", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "peek", peek_count = 3, optional = true },
                { kind = "mode", prompt = "after", options = { { value = "go", label = "go" } } },
            })
            State.players.player1.deck = {}

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_mode", "the walk must step past the empty optional peek")
            answer({ card_name = "go" })
            assert.are.equal(1, #casts)
            assert.are.same({ "go" }, casts[1].targets)
        end)

        describe("mirror-walk agreement under a card_filter", function()
            local slot = {
                kind = "card_name",
                source = "peek",
                peek_count = 2,
                card_filter = function(card)
                    return card ~= nil and card.card_type == "channel"
                end,
            }

            it("offerable when the window holds a filter-passing card", function()
                State.players.player1.deck = { "Scout's Boots", "Twin Flames", "Dark Bindings" }
                assert.is_true(Phases._slot_has_candidates("player1", {}, slot, nil))
            end)

            it("withheld when the only passing card sits BELOW the window -- and the walk agrees", function()
                seed()
                State.players.player1.deck = { "Scout's Boots", "Scout's Boots", "Dark Bindings" }

                assert.is_false(
                    Phases._slot_has_candidates("player1", {}, slot, nil),
                    "the mirror must probe the same top-N window the walk paints"
                )

                -- The walk's half of the agreement: offered anyway (a scan that
                -- lied, or a proactive cast), the same window aborts.
                with_slots("Shatter", {
                    {
                        kind = "card_name",
                        source = "peek",
                        peek_count = 2,
                        card_filter = function(card)
                            return channels_only(card)
                        end,
                    },
                })
                cast("player1", "Shatter")
                assert.is_true(said_anything_about("No cards to name"), "walk and mirror must agree on the window")
            end)

            it("withheld on an empty deck", function()
                State.players.player1.deck = {}
                assert.is_false(Phases._slot_has_candidates("player1", {}, slot, nil))
            end)
        end)
    end)

    -- ============================================================
    -- A3. The optional-slot toolkit.
    -- ============================================================

    describe("A3: slot.skip / skip_value / decline_skips / fn-mandatory", function()
        it("a truthy skip skips the slot with NO prompt and contributes skip_value", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "hand",
                    skip = function()
                        return true
                    end,
                    skip_value = "",
                },
                { kind = "mode", prompt = "after", options = { { value = "go", label = "go" } } },
            })

            cast("player1", "Shatter")

            assert_pending(
                "action_select_spell_slot_mode",
                "the skipped slot must raise nothing -- the NEXT slot prompts"
            )
            answer({ card_name = "go" })
            assert.are.equal(1, #casts)
            assert.are.same({ "", "go" }, casts[1].targets, "the skipped slot contributes its placeholder")
        end)

        it("a truthy skip with no skip_value contributes nothing", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "hand",
                    skip = function()
                        return true
                    end,
                },
                { kind = "mode", prompt = "after", options = { { value = "go", label = "go" } } },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_mode")
            answer({ card_name = "go" })
            assert.are.same({ "go" }, casts[1].targets)
        end)

        it("a falsy skip prompts normally", function()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "hand",
                    skip = function()
                        return false
                    end,
                },
            })

            cast("player1", "Shatter", { "Twin Flames" })

            assert_pending("action_select_spell_slot_card_name", "a falsy skip must change nothing")
        end)

        it("skip receives (answers, per_slot, trigger_context, pk) -- the Chaotic Bargain shape", function()
            capture_casts()
            seed()
            local got = {}
            with_slots("Shatter", {
                {
                    kind = "mode",
                    prompt = "roll stand-in",
                    options = { { value = "even", label = "even" }, { value = "odd", label = "odd" } },
                },
                {
                    kind = "card_name",
                    source = "hand",
                    skip = function(a, _p, _c, pk_arg)
                        got.first = a[1]
                        got.pk = pk_arg
                        return a[1] == "even"
                    end,
                    skip_value = "",
                },
            })

            cast("player1", "Shatter", { "Twin Flames" })
            assert_pending("action_select_spell_slot_mode")
            answer({ card_name = "even" })

            assert.are.equal("even", got.first, "skip must see the earlier slot's answer")
            assert.are.equal("player1", got.pk, "and the walk's pk, via resolve_field (A1)")
            assert.are.equal(1, #casts, "even -> the discard question is never asked")
            assert.are.same({ "even", "" }, casts[1].targets)
        end)

        it("a FAULTED skip aborts loudly with nothing spent -- a throw is not a skip", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "hand",
                    skip = function()
                        error("boom")
                    end,
                },
            })

            cast("player1", "Shatter", { "Twin Flames" })

            assert.is_true(
                said_anything_about("Could not compute the skip condition"),
                "F3: faulted fields abort loudly, never skip, never throw out"
            )
            -- Not nil: the abort teardown hands the seat BACK, so the pending
            -- decision is the re-raised action menu -- the s31 decline test
            -- pins the same terminal. What must NOT be pending is a slot prompt.
            assert_pending("action_choose_action", "a faulted skip must abort the walk and hand the seat back")
            assert.are.equal(0, #casts)
            assert.are.equal(30, State.players.player1.echo)
            assert.are.equal("Shatter", State.players.player1.hand[1])
        end)

        it(
            "skip_value keeps answer arity on an optional MIDDLE card_name slot (the anti-Rippling-shift spec)",
            function()
                -- The Rippling Potential class: an optional middle slot that skips
                -- by contributing NOTHING shifts every later answer down one index,
                -- so the resolver reads slot 3's answer at targets[2] -- wrong pile,
                -- silently lost deploy. The placeholder is what keeps targets[3]
                -- meaning slot 3.
                capture_casts()
                seed()
                with_slots("Shatter", {
                    { kind = "mode", prompt = "first", options = { { value = "alpha", label = "alpha" } } },
                    { kind = "card_name", source = "discard", optional = true, skip_value = "" },
                    { kind = "mode", prompt = "third", options = { { value = "omega", label = "omega" } } },
                })
                State.players.player1.discard = {}

                cast("player1", "Shatter")
                assert_pending("action_select_spell_slot_mode")
                answer({ card_name = "alpha" })
                assert_pending(
                    "action_select_spell_slot_mode",
                    "the empty optional middle slot must skip straight through"
                )
                answer({ card_name = "omega" })

                assert.are.equal(1, #casts)
                assert.are.same(
                    { "alpha", "", "omega" },
                    casts[1].targets,
                    "slot 3's answer must stay at index 3 -- a skipped middle slot contributes its placeholder"
                )
            end
        )

        it("the placeholder carries the slot's OWN skip_value, not a hardcoded sentinel", function()
            -- S35 verifier C2: every other skip_value in this suite is "", so a
            -- skip_values() hardcoded to { "" } stayed green -- only arity was
            -- pinned, never the value. A def authoring a non-"" sentinel (which
            -- its resolver switches on) must receive it verbatim.
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "mode", prompt = "first", options = { { value = "alpha", label = "alpha" } } },
                { kind = "card_name", source = "discard", optional = true, skip_value = "none" },
                { kind = "mode", prompt = "third", options = { { value = "omega", label = "omega" } } },
            })
            State.players.player1.discard = {}

            cast("player1", "Shatter")
            answer({ card_name = "alpha" })
            answer({ card_name = "omega" })

            assert.are.equal(1, #casts)
            assert.are.same(
                { "alpha", "none", "omega" },
                casts[1].targets,
                "the skipped slot must contribute ITS skip_value, verbatim"
            )
        end)

        it("skip_value keeps answer arity on an optional empty MODE slot too", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "mode", prompt = "first", options = { { value = "alpha", label = "alpha" } } },
                {
                    kind = "mode",
                    prompt = "middle",
                    optional = true,
                    skip_value = "",
                    options = function()
                        return {}
                    end,
                },
                { kind = "mode", prompt = "third", options = { { value = "omega", label = "omega" } } },
            })

            cast("player1", "Shatter")
            answer({ card_name = "alpha" })
            answer({ card_name = "omega" })

            assert.are.equal(1, #casts)
            assert.are.same({ "alpha", "", "omega" }, casts[1].targets)
        end)

        it("decline_skips: a decline CONTINUES the walk with the placeholder", function()
            -- The missing "you MAY" channel: today declining any non-empty
            -- optional pile aborts the whole walk. Mind Harvest needs the
            -- decline to mean "take nothing" while the cast still resolves --
            -- looking IS casting, so a decline must not be a free peek.
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "hand", decline_skips = true, skip_value = "" },
                { kind = "mode", prompt = "after", options = { { value = "go", label = "go" } } },
            })

            cast("player1", "Shatter", { "Twin Flames" })
            assert_pending("action_select_spell_slot_card_name")

            answer("decline")

            assert_pending("action_select_spell_slot_mode", "a decline on a decline_skips slot must SKIP, not abort")
            answer({ card_name = "go" })
            assert.are.equal(1, #casts, "the cast still resolves")
            assert.are.same({ "", "go" }, casts[1].targets)
        end)

        it("decline_skips: an UNRECOGNIZED answer re-raises; only a literal decline skips", function()
            -- S35 fix round (F3-4): the shared slot-choice callback used to land
            -- a declined pick and an invalid envelope in the same on_cancel
            -- branch, and decline_skips turns that branch into accept-and-
            -- continue -- so a bot/driver typo silently COMMITTED the whole cast
            -- with the placeholder. Garbage is not consent: it must ride the
            -- same bounded re-raise machinery every other rejected answer does.
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "hand", decline_skips = true, skip_value = "" },
            })

            cast("player1", "Shatter", { "Twin Flames" })
            assert_pending("action_select_spell_slot_card_name")

            answer({ card_name = "Definitely Not A Card" })

            assert.are.equal(0, #casts, "an unrecognized envelope must NOT commit the cast with the placeholder")
            assert_pending("action_select_spell_slot_card_name", "it must RE-RAISE the same prompt instead")
            assert.is_true(said_anything_about("re-prompting"), "on the shared amber unrecognized-answer beacon")

            answer("decline")

            assert.are.equal(1, #casts, "a LITERAL decline still skips and the cast resolves")
            assert.are.same({ "" }, casts[1].targets)
        end)

        it(
            "decline_skips: the unrecognized-answer re-raise is bounded, and its escape is the decline teardown",
            function()
                -- The bounded escape and an ordinary decline must land on exactly
                -- the same teardown (the mandatory branch's own doctrine) -- and a
                -- decline_skips slot's decline teardown IS skip-and-continue, so
                -- after the cap the cast commits with the placeholder, LOUDLY.
                -- An abort here would re-open the free browse the flag exists to
                -- close: the window was already painted.
                capture_casts()
                seed()
                with_slots("Shatter", {
                    { kind = "card_name", source = "hand", decline_skips = true, skip_value = "" },
                })

                cast("player1", "Shatter", { "Twin Flames" })
                for _ = 1, 3 do
                    assert_pending("action_select_spell_slot_card_name")
                    answer({ card_name = "Definitely Not A Card" })
                end
                assert.are.equal(0, #casts, "three rejections, three re-raises, nothing committed yet")
                assert_pending("action_select_spell_slot_card_name")

                answer({ card_name = "Definitely Not A Card" })

                assert.is_true(said_anything_about("cancelling this choice"), "the give-up line names the escape")
                assert.are.equal(1, #casts, "the escape lands on the decline teardown: skip-and-continue")
                assert.are.same({ "" }, casts[1].targets)
            end
        )

        it("regression: a plain optional decline still aborts the walk", function()
            -- decline_skips is OPT-IN. Without it, a decline keeps meaning
            -- "cancel the cast" on every shipped def, optional or not.
            --
            -- S35 fix round (B-REV-2): the trailing mode slot is what makes
            -- this spec killable. On a single-slot def the conflated
            -- implementation (optional OR decline_skips skipping on decline)
            -- still showed 0 casts, because the wrongly-skipped decline left
            -- answers == {} and finish()'s empty-answers guard aborted anyway
            -- -- green for the wrong reason. With a second slot, a conflated
            -- decline STEPS THERE instead of aborting, and the pending-decision
            -- assertion below goes red.
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "hand", optional = true },
                { kind = "mode", prompt = "after", options = { { value = "go", label = "go" } } },
            })

            cast("player1", "Shatter", { "Twin Flames" })
            assert_pending("action_select_spell_slot_card_name")

            answer("decline")

            assert_pending(
                "action_choose_action",
                "the decline must annul the WHOLE walk and hand the seat back -- not step to the next slot"
            )
            assert.are.equal(0, #casts, "a plain decline must still annul the cast")
            assert.are.equal(30, State.players.player1.echo)
        end)

        it("decline_skips + mandatory both set is refused by name at raise", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "hand", decline_skips = true, mandatory = true, skip_value = "" },
            })

            cast("player1", "Shatter", { "Twin Flames" })

            assert.is_true(
                said_anything_about("decline_skips"),
                "a slot that both must be answered and skips on decline is a contradiction -- refused BY NAME"
            )
            assert_pending("action_choose_action", "refused at raise: no slot prompt, seat handed back")
            assert.are.equal(0, #casts)
        end)

        it("decline_skips on a non-card_name kind is refused by name, not silently ignored", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                {
                    kind = "mode",
                    decline_skips = true,
                    skip_value = "",
                    options = { { value = "go", label = "go" } },
                },
            })

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("decline_skips"),
                "v1 supports decline_skips on card_name only -- any other kind must refuse loudly"
            )
            assert_pending("action_choose_action", "refused at raise: no slot prompt, seat handed back")
            assert.are.equal(0, #casts)
        end)

        it("decline_skips WITHOUT skip_value is refused by name at raise", function()
            -- S35 fix round (B-R5): with no placeholder, the skip leaves
            -- answers empty on a single-slot def and finish()'s empty-answers
            -- guard annuls the cast at zero cost -- on a reveal_hidden slot
            -- that silently re-opens the exact free browse decline_skips
            -- exists to close (and on a multi-slot def it is the Rippling
            -- arity shift instead). Nothing designed authors the pair apart,
            -- so the shape is refused in the same family as the two above.
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "hand", decline_skips = true },
            })

            cast("player1", "Shatter", { "Twin Flames" })

            assert.is_true(
                said_anything_about("skip_value"),
                "decline_skips without a placeholder is refused BY NAME, not silently mis-handled"
            )
            assert_pending("action_choose_action", "refused at raise: no slot prompt, seat handed back")
            assert.are.equal(0, #casts)
            assert.are.equal(30, State.players.player1.echo)
        end)

        it("fn-mandatory: compelled exactly when the function is truthy", function()
            seed()
            local mand = function(a)
                return a[1] == "odd"
            end
            with_slots("Shatter", {
                {
                    kind = "mode",
                    prompt = "roll stand-in",
                    options = { { value = "odd", label = "odd" }, { value = "even", label = "even" } },
                },
                { kind = "card_name", source = "hand", mandatory = mand },
            })

            cast("player1", "Shatter", { "Twin Flames" })
            answer({ card_name = "odd" })
            assert_pending("action_select_spell_slot_card_name")
            assert.are.equal(
                true,
                State.pending_decision.context.mandatory,
                "odd -> the discard is FORCED, so the prompt paints no decline"
            )

            -- Same def, other branch: the raw truthy read would call a FUNCTION
            -- compelled in both. This is the half that distinguishes
            -- resolve_field from `slot.mandatory and true or nil`.
            State.clear_pending_decision()
            State.init()
            State.current_phase = "action"
            State.initiative = "player1"
            State.active_player = "player1"
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            State.players.player1.echo = 30
            seed()

            cast("player1", "Shatter", { "Twin Flames" })
            answer({ card_name = "even" })
            assert_pending("action_select_spell_slot_card_name")
            assert.is_nil(
                State.pending_decision.context.mandatory,
                "even -> not compelled: a function-valued mandatory must be RESOLVED, not read as truthy"
            )
        end)

        it("a faulted mandatory aborts loudly with nothing spent", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "hand",
                    mandatory = function()
                        error("boom")
                    end,
                },
            })

            cast("player1", "Shatter", { "Twin Flames" })

            assert.is_true(said_anything_about("Could not compute"), "F3 again: a faulted field aborts loudly")
            assert_pending("action_choose_action", "a faulted mandatory must abort the walk and hand the seat back")
            assert.are.equal(0, #casts)
            assert.are.equal(30, State.players.player1.echo)
        end)

        it("the liveness mirror treats a slot carrying skip as answerable", function()
            -- Worst case the walk skips it -- so the card must not be withheld
            -- over an empty pile the skip may never consult. A wrong true costs
            -- one self-declining picker; a wrong false hides a held card.
            State.players.player1.hand = {}
            local slot = {
                kind = "card_name",
                source = "hand",
                skip = function()
                    return true
                end,
            }
            assert.is_true(Phases._slot_has_candidates("player1", {}, slot, nil))
        end)

        it("the liveness mirror treats a decline_skips slot as answerable", function()
            -- S35 fix round (F3-1): the walk can ALWAYS resolve a decline_skips
            -- slot -- an empty window skips with the placeholder, a decline
            -- skips with the placeholder -- so the mirror must never withhold
            -- the card over its pile. Same reasoning as the skip arm above,
            -- and for the Mind Harvest shape it also stops the mirror from
            -- enumerating the opponent's hidden hand to decide an offer.
            State.players.player2.hand = {}
            local slot = {
                kind = "card_name",
                source = "hand",
                source_owner = "opponent",
                reveal_hidden = true,
                decline_skips = true,
                skip_value = "",
            }
            assert.is_true(Phases._slot_has_candidates("player1", {}, slot, nil))
        end)
    end)

    -- ============================================================
    -- A4. reveal_hidden.
    -- ============================================================

    describe("A4: reveal_hidden on the hidden-pile refusal", function()
        it("hand + caster-answered: the picker raises over the opponent's hand and announces EXACTLY once", function()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "hand",
                    source_owner = "opponent",
                    reveal_hidden = true,
                    prompt = "Shatter -- take which card?",
                },
            })
            State.players.player2.hand = { "Twin Flames", "Bone Shard" }

            cast("player1", "Shatter")

            assert_pending(
                "action_select_spell_slot_card_name",
                "reveal_hidden must open the HAND browse (Mind Harvest)"
            )
            assert.are.equal("player1", State.pending_decision.player_key, "answered by the CASTER")
            assert_options({ "Twin Flames", "Bone Shard" }, "the opponent's hand")
            assert.are.equal(
                1,
                count_said("is looking at"),
                "the browse must be publicly announced, exactly once -- no quiet leak"
            )
            local line
            for _, msg in ipairs(said) do
                if type(msg) == "string" and msg:find("is looking at", 1, true) then
                    line = msg
                end
            end
            assert.is_truthy(line:find("Player 1", 1, true), "the announcement names the looker")
            assert.is_truthy(line:find("Player 2", 1, true), "and the seat being looked at")
            assert.is_truthy(line:find("Shatter", 1, true), "and the card that authorised it")
            -- S35 verifier C1: containment alone is direction-blind -- a
            -- looker/shown swap ("Player 2 is looking at Player 1's hand",
            -- publicly accusing the WRONG seat of browsing) satisfies all
            -- three finds above. Pin the direction.
            assert.is_truthy(
                line:find("Player 1 is looking at Player 2", 1, true),
                "the line must read looker-first: " .. tostring(line)
            )
        end)

        it("a flagless opponent-hand slot stays refused: reveal_hidden is the ONLY door", function()
            -- S35 fix round (B-SEC-2): the flag REQUIREMENT itself had no red
            -- test -- deleting `slot.reveal_hidden and` from the guard (every
            -- flagless opponent-hand slot silently opens the opponent's hand
            -- to the caster) left the whole suite green. This is the exact
            -- shape that mutation opens: hand + source_owner=opponent +
            -- caster-answered, NO flag.
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "hand", source_owner = "opponent" },
            })
            State.players.player2.hand = { "Twin Flames", "Bone Shard" }

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("would show a hidden"),
                "without the flag the hidden-pile refusal must fire"
            )
            assert.are.equal(0, count_said("is looking at"), "and nothing is announced")
            assert_pending("action_choose_action", "no picker raised; seat handed back")
            assert.are.equal(0, #casts)
        end)

        it("decline_skips: an EMPTY revealed window still announces, then SKIPS -- the cast resolves", function()
            -- S35 fix round (F3-1): the Mind Harvest shape, over an opponent
            -- hand with zero filter-passing cards. The empty-window arm used to
            -- consult only slot.optional, so this slot ABORTED free of charge
            -- AFTER the public announce -- a repeatable zero-cost probe of
            -- whether the opponent's hand holds a filter-passing card, behind
            -- an "is looking at" line for a browse that never happened. With a
            -- non-empty window the seat could always decline into a full-price
            -- skip; the empty window must reach the same terminal: the walk
            -- skips with the placeholder and the cast dispatches. Looking IS
            -- casting -- the caster pays every time.
            -- S273: the reveal slot commits the cast (Phases.slot_commits_cast),
            -- so it is asked after the payment, inside the real play_spell: the
            -- recorder forwards, and keeps the targets table by reference.
            spy_casts_by_ref()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "hand",
                    source_owner = "opponent",
                    reveal_hidden = true,
                    decline_skips = true,
                    skip_value = "",
                    card_filter = function(card)
                        return channels_only(card)
                    end,
                },
            })
            -- An attachment: in the hand, filtered out -- zero options.
            State.players.player2.hand = { "Scout's Boots" }

            cast("player1", "Shatter")

            assert.are.equal(1, count_said("is looking at"), "the browse still announces, exactly once")
            assert.is_false(
                said_anything_about("No cards to name"),
                "the empty window must SKIP, not abort as a rules-shaped refusal"
            )
            assert.are.equal(1, #casts, "the cast dispatches having taken nothing")
            assert.are.same({ "" }, casts[1].targets, "with the slot's placeholder in its authored index")
        end)

        it("a truly EMPTY opponent hand still announces exactly once, then skips", function()
            -- S35 verifier C3: the empty-window spec above holds a non-empty
            -- raw hand emptied by the filter, so an announce conditioned on
            -- hand CONTENTS (`#hand > 0`) stayed green -- yet the boxed
            -- comment at the announce site calls unconditional printing
            -- load-bearing ("what keeps 'announced' from becoming a function
            -- of the hidden hand's contents"). Pin it against the bare shape.
            spy_casts_by_ref() -- S273: see the test above
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "hand",
                    source_owner = "opponent",
                    reveal_hidden = true,
                    decline_skips = true,
                    skip_value = "",
                },
            })
            State.players.player2.hand = {}

            cast("player1", "Shatter")

            assert.are.equal(1, count_said("is looking at"), "an empty hand is still a browse the caster paid for")
            assert.are.equal(1, #casts, "and the cast still dispatches")
            assert.are.same({ "" }, casts[1].targets)
        end)

        it("reveal_hidden on a DECK stays refused unconditionally", function()
            -- No printed card browses a deck; a decklist cannot leak via this
            -- flag even from a malicious def.
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "deck", source_owner = "opponent", reveal_hidden = true },
            })
            State.players.player2.deck = { "Convoke" }

            cast("player1", "Shatter")

            assert.is_true(said_anything_about("would show a hidden"), "deck + reveal_hidden is still the refusal")
            assert.are.equal(0, count_said("is looking at"), "and nothing is announced")
            assert.are.equal(0, #casts)
        end)

        it(
            "reveal_hidden honoured only when the CASTER answers: an opponent-answered reveal slot stays refused",
            function()
                capture_casts()
                seed()
                with_slots("Shatter", {
                    { kind = "card_name", source = "hand", answered_by = "opponent", reveal_hidden = true },
                })

                cast("player1", "Shatter", { "Twin Flames" })

                assert.is_true(
                    said_anything_about("would show a hidden"),
                    "the caster's hand routed to the opponent is the refusal's own leak -- the flag must not open it"
                )
                assert.are.equal(0, count_said("is looking at"))
                assert.are.equal(0, #casts)
            end
        )

        it("reveal_hidden never opens a peek: peek + answered_by=opponent stays refused with the flag set", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "peek", peek_count = 2, answered_by = "opponent", reveal_hidden = true },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("would show a hidden"),
                "the exemption is HAND-only by guard, not by luck"
            )
            assert.are.equal(0, #casts)
        end)
    end)
end)
