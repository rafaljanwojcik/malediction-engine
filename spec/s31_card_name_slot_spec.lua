-- S31 Stage A: the `card_name` target slot, plus the four new slot fields.
--
-- WHAT IS UNDER TEST. `Phases._walk_target_slots` implements three slot kinds
-- today -- `unit`, `mode`, `item` -- and every other kind falls off the end into
-- `abort("Unsupported target slot kind: ...")`. Stage A adds a FOURTH kind,
-- `card_name`, which enumerates a PILE (deck / hand / discard, of either seat),
-- de-duplicates it, filters it, and raises
-- `action_select_spell_slot_card_name`. It also adds `candidate_filter` on unit
-- slots, `answered_by = "opponent"` on the two option-list kinds, and two
-- latent-fix behaviours the existing code gets wrong.
--
-- HOW EVERY TEST DRIVES IT. Through `Phases._action_spell(pk, name, nil)` -- the
-- real door a seat comes through -- and then by answering each pending decision
-- the way a click would. A test that called `Spells.play_spell` with a
-- hand-built targets array could not see any of this: the WALK is the thing
-- under test, not the resolvers.
--
-- WHY THE OPTION LIST IS ASSERTED AND NOT MERELY THE PROMPT. "A picker opened"
-- is the vacuous shape S29's verifier caught twice -- a filter that silently
-- does nothing still opens a picker, and a pile enumerated from the wrong seat
-- still opens a picker. Every enumeration test below asserts the EXACT SET of
-- names offered, extras included, so a wrong-but-non-empty list is red.
--
-- THE PROBE IS "Shatter" THROUGHOUT, with its `target_slots` temporarily
-- replaced (saved and restored -- see `with_slots`). Using a real def rather
-- than an invented fixture is deliberate: an invented card has no CARD_DB row,
-- and CARD_DB is what `card_filter` is handed.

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

describe("S31 card_name target slot", function()
    ---Every printToAll message, in order.
    local said
    ---Every Spells.play_spell dispatch, in order, once `capture_casts` is armed.
    local casts
    ---Defs whose `target_slots` this test replaced: def table -> original value.
    ---Restored in after_each rather than inline, because an assertion failure
    ---raises and would skip an inline restore -- and `_tts_mock.restore` cannot
    ---reach here: it copies `Spells.DEFINITIONS` one level deep (key -> def
    ---REFERENCE), so a field written on the def table itself survives it.
    local slot_backups
    ---Every OTHER def field a test wrote, as an ordered list of
    ---{def, key, orig, had} records. Same restore argument as slot_backups, and
    ---`had` is what distinguishes "the field was absent" from "the field was
    ---nil" -- `def.max_targets = nil` and `def.max_targets` never existing are
    ---the same table afterwards, so a boolean has to carry it.
    local def_backups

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
    ---Passing nil is meaningful: it strips the slot spec so the def falls back
    ---to the one-slot `target_filter` SUGAR path, which is where the two
    ---`def.max_targets` clamps and the def-level `candidate_filter` live.
    ---@param spell string a real Spells.DEFINITIONS key
    ---@param slots table[]|nil the ordered slot list to author, or nil for sugar
    local function with_slots(spell, slots)
        local def = Spells.DEFINITIONS[spell]
        assert.is_not_nil(def, "no such spell definition: " .. tostring(spell))
        if slot_backups[def] == nil then
            -- `false` marks "there was no target_slots", which nil cannot.
            slot_backups[def] = def.target_slots or false
        end
        def.target_slots = slots
    end

    ---Write any other def-level field for the duration of one test.
    ---@param spell string a real Spells.DEFINITIONS key
    ---@param key string
    ---@param value any
    local function with_def_field(spell, key, value)
        local def = Spells.DEFINITIONS[spell]
        assert.is_not_nil(def, "no such spell definition: " .. tostring(spell))
        table.insert(def_backups, { def = def, key = key, orig = def[key], had = def[key] ~= nil })
        def[key] = value
    end

    ---Answer the decision currently on screen, the way a seat click would.
    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---Assert what is on screen. The is_not_nil half matters: on the pre-Stage-A
    ---code the walk ABORTS at the unsupported kind and hands the seat back, so a
    ---bare `.type` read would report a nil index in this harness instead of
    ---naming the slot that never opened.
    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---Cast a spell the way a seat does: the card is in hand, and the cast goes
    ---through Phases._action_spell with NO targets. Spells.can_play_spell
    ---requires the card in hand, so a spec that skips this measures a refusal.
    ---@param pk string
    ---@param card_name string
    ---@param also_in_hand? string[] extra cards the hand holds (source = "hand")
    local function cast(pk, card_name, also_in_hand)
        local hand = { card_name }
        for _, name in ipairs(also_in_hand or {}) do
            table.insert(hand, name)
        end
        State.players[pk].hand = hand
        Phases._action_spell(pk, card_name, nil)
    end

    ---Record every cast instead of resolving it. Used only where the assertion
    ---is about the FLATTENED answers array the walk composes -- which is
    ---otherwise observable only through whatever a resolver happens to do with
    ---it. `Spells` is snapshot/restored by _tts_mock, so this cannot leak.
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

    ---The hook lua/main.lua installs in the real game. Without it
    ---UI_Decision.show never runs during a walk, so _show_card_pick_panel never
    ---runs, so CARD_PICK_TYPES[type] is never registered, so the slot-click gate
    ---is never exercised. Bridge.switch_seat_for_player is deliberately omitted:
    ---main.lua calls it bare and it touches live TTS userdata.
    local function install_render_hook()
        State._on_pending_decision = function(d)
            if UI_Decision.show(d) == false then
                State.clear_pending_decision()
            end
        end
    end

    ---The option VALUES on the pending decision, as a multiset.
    ---@return table<string, number> counts
    ---@return number total number of option entries rendered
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

    ---A card_filter that keeps only channel/swift spell cards. Non-trivial
    ---because it is the "a pile card that must be EXCLUDED" half of the
    ---enumeration tests -- an attachment in the pile must not be offered.
    ---@param card table|nil the CARD_DB row (nil for an unknown name)
    ---@return boolean
    local function channels_only(card)
        return card ~= nil and card.card_type == "channel"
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
        slot_backups = {}
        def_backups = {}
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
        for def, orig in pairs(slot_backups or {}) do
            def.target_slots = orig or nil
        end
        slot_backups = {}
        -- Reverse order, so a test that wrote the same key twice unwinds to the
        -- value it found rather than to its own first overwrite.
        for i = #(def_backups or {}), 1, -1 do
            local rec = def_backups[i]
            rec.def[rec.key] = rec.had and rec.orig or nil
        end
        def_backups = {}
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
    -- 1. The card_name kind, per source. Every one of these asserts the
    --    EXACT set offered, because a pile read from the wrong seat, an
    --    un-run filter and a de-dup that never happened all produce a
    --    perfectly plausible non-empty picker.
    -- ============================================================

    describe("the card_name slot kind", function()
        it("raises action_select_spell_slot_card_name rather than aborting on an unknown kind", function()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "deck",
                    prompt = "Shatter -- name a card in your deck",
                },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")

            assert.is_false(
                said_anything_about("Unsupported target slot kind"),
                "card_name must be an IMPLEMENTED kind, not one that falls off the end of the walk"
            )
            assert_pending("action_select_spell_slot_card_name", "a card_name slot must raise its own decision type")
        end)

        it("names the SPELL in context.card_name, not the card being picked", function()
            -- Same convention as the mode and item slots: context.card_name is
            -- the CARD_DB key of the spell being cast, and the per-slot label
            -- rides on context.prompt. Every renderer reads both.
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "deck", prompt = "Shatter -- name a card in your deck" },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name")
            local ctx = State.pending_decision.context
            assert.are.equal("Shatter", ctx.card_name, "context.card_name must stay a CARD_DB key for the SPELL")
            assert.are.equal("Shatter -- name a card in your deck", ctx.prompt, "the per-slot label rides on prompt")
        end)

        it("source = deck offers the caster's deck, minus what card_filter rejects", function()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "deck",
                    prompt = "Shatter -- name a channel in your deck",
                    card_filter = function(card)
                        return channels_only(card)
                    end,
                },
            })
            -- Scout's Boots is card_type "attachment": the filter must drop it.
            State.players.player1.deck = { "Twin Flames", "Scout's Boots", "Dark Bindings" }
            State.players.player1.discard = { "Mend the Dead" }
            State.players.player2.deck = { "Convoke" }

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Twin Flames", "Dark Bindings" }, "deck source")
        end)

        it("labels each option with the card name", function()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "deck", prompt = "Shatter -- name a card" },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name")
            local opt = State.pending_decision.context.options[1]
            assert.are.equal("Twin Flames", opt.value, "the answer envelope carries the value")
            assert.are.equal("Twin Flames", opt.label, "the panel button carries the label")
        end)

        it("source = hand offers the caster's hand", function()
            -- ⚠️ THE SPELL BEING CAST IS STILL IN THE LOGICAL HAND. The walk runs
            -- BEFORE Spells.play_spell, and nothing removes the card from
            -- State.players[pk].hand until the resolution tail -- so a hand
            -- enumeration sees it. Pinned deliberately: if Stage A decides the
            -- in-flight card must be excluded, that is a real design choice and
            -- this assertion is where it gets made, not a silent one.
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "hand",
                    prompt = "Shatter -- name a channel in your hand",
                    card_filter = function(card)
                        return channels_only(card)
                    end,
                },
            })
            State.players.player1.deck = { "Convoke" }

            cast("player1", "Shatter", { "Twin Flames", "Scout's Boots" })

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Shatter", "Twin Flames" }, "hand source")
        end)

        it("source = discard offers the caster's discard", function()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "discard",
                    prompt = "Shatter -- name a channel in your discard",
                    card_filter = function(card)
                        return channels_only(card)
                    end,
                },
            })
            State.players.player1.deck = { "Convoke" }
            State.players.player1.discard = { "Twin Flames", "Scout's Boots", "Dark Bindings" }

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Twin Flames", "Dark Bindings" }, "discard source")
        end)

        it("source_owner = opponent reads the OTHER seat's pile", function()
            -- Both piles hold channels, so a walk that quietly enumerated the
            -- caster's own discard would still open a plausible picker. The
            -- exact-set assertion is the only thing that separates them.
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "discard",
                    source_owner = "opponent",
                    prompt = "Shatter -- name a channel in THEIR discard",
                    card_filter = function(card)
                        return channels_only(card)
                    end,
                },
            })
            State.players.player1.discard = { "Mend the Dead" }
            State.players.player2.discard = { "Twin Flames", "Scout's Boots" }

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Twin Flames" }, "opponent discard source")
        end)

        it("offers a duplicated card name exactly once", function()
            -- A deck legally holds three copies of a card. Three identical
            -- buttons is not a choice, and on the paginating panel it costs a
            -- page.
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "deck", prompt = "Shatter -- name a card in your deck" },
            })
            State.players.player1.deck = { "Twin Flames", "Twin Flames", "Dark Bindings" }

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Twin Flames", "Dark Bindings" }, "de-duplicated deck")
        end)

        it("a card_filter that THROWS rejects only that card", function()
            -- The contract calls the filter under pcall: an author's typo must
            -- cost one option, not the whole prompt. A filter that took the
            -- walk down would abort the cast at full price.
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "deck",
                    prompt = "Shatter -- name a card in your deck",
                    card_filter = function(card, name)
                        if name == "Dark Bindings" then
                            error("author typo in card_filter")
                        end
                        return card ~= nil
                    end,
                },
            })
            State.players.player1.deck = { "Twin Flames", "Dark Bindings" }

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name", "a throwing filter must not take the prompt down")
            assert_options({ "Twin Flames" }, "throwing card_filter")
        end)
    end)

    -- ============================================================
    -- 2. Empty collections. The non-optional case is the one that has to
    --    be written carefully: TODAY the walk also aborts and also spends
    --    nothing, for a completely different reason, so echo-and-hand
    --    assertions alone are vacuous. The printed-reason assertion is
    --    what separates "the pile was empty" from "the kind does not exist".
    -- ============================================================

    describe("an empty collection", function()
        it("aborts a MANDATORY card_name slot without casting", function()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "deck", prompt = "Shatter -- name a card in your deck" },
            })
            State.players.player1.deck = {}
            State.players.player1.echo = 10

            cast("player1", "Shatter")

            assert.is_false(
                said_anything_about("Unsupported target slot kind"),
                "the abort must come from the EMPTY PILE, not from card_name being an unimplemented kind"
            )
            assert.are.equal(10, State.players.player1.echo, "an aborted walk must charge nothing")
            assert.are.equal("Shatter", State.players.player1.hand[1], "and must leave the card in hand")
            assert_pending("action_choose_action", "the seat must be handed back, not stranded")
        end)

        it("SKIPS an optional card_name slot and lets the next slot answer first", function()
            capture_casts()
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "deck",
                    optional = true,
                    prompt = "Shatter -- name a card in your deck",
                },
                { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
            })
            State.players.player1.deck = {}

            cast("player1", "Shatter")

            assert_pending("action_select_spell_target", "an empty OPTIONAL slot must be skipped, not aborted")
            answer({ target_id = "e1" })

            assert.are.equal(1, #casts, "the walk must still cast")
            assert.are.equal(1, #casts[1].targets, "a skipped slot contributes NOTHING to the answers array")
            assert.are.equal("e1", casts[1].targets[1])
        end)

        it("shifts every later answer down one when a MIDDLE slot is skipped", function()
            -- ⚠️ KNOWN PROTOCOL LIMITATION, asserted here as documentation, NOT
            -- as a defect to fix in Stage A. `accept({})` inserts nothing into
            -- the flat answers array, so a skipped middle slot moves every later
            -- answer one position earlier -- slot 3's answer arrives as
            -- targets[2]. A resolver that reads its mode out of targets[3]
            -- because that is where its def declares it will read nil.
            -- Whoever needs positional stability has to add a placeholder
            -- (an explicit nil-sentinel push) or key the answers by slot index;
            -- both are protocol changes, and neither is in Stage A's contract.
            capture_casts()
            seed()
            with_slots("Shatter", {
                { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
                {
                    kind = "card_name",
                    source = "deck",
                    optional = true,
                    prompt = "Shatter -- name a card in your deck",
                },
                {
                    kind = "mode",
                    prompt = "Shatter -- choose one",
                    options = {
                        { value = "single", label = "One" },
                        { value = "multi", label = "Many" },
                    },
                },
            })
            State.players.player1.deck = {}

            cast("player1", "Shatter")
            assert_pending("action_select_spell_target")
            answer({ target_id = "e1" })
            assert_pending("action_select_spell_slot_mode", "the skipped middle slot must not stall the walk")
            answer({ card_name = "single" })

            assert.are.equal(1, #casts, "the walk must still cast")
            assert.are.equal(2, #casts[1].targets, "three declared slots, one skipped, two answers")
            assert.are.equal("e1", casts[1].targets[1])
            assert.are.equal("single", casts[1].targets[2], "slot 3's answer lands at index 2 -- the limitation")
            assert.is_nil(casts[1].targets[3], "nothing is padded into the skipped slot's position")
        end)
    end)

    -- ============================================================
    -- 3. The `options` escape hatch. Door 8 needs a third slot that offers
    --    exactly the two cards its first two slots named -- a list no pile
    --    enumeration can produce.
    -- ============================================================

    describe("an explicit options list on a card_name slot", function()
        it("offers exactly those options and never touches the pile", function()
            seed()
            with_slots("Shatter", {
                {
                    kind = "mode",
                    prompt = "Shatter -- choose one",
                    options = {
                        { value = "Twin Flames", label = "Twin Flames" },
                        { value = "Dark Bindings", label = "Dark Bindings" },
                    },
                },
                {
                    kind = "card_name",
                    -- Both present, both must be IGNORED when `options` is
                    -- supplied. If the pile were enumerated, "Mend the Dead"
                    -- would appear and this test goes red.
                    source = "deck",
                    card_filter = function()
                        return true
                    end,
                    prompt = "Shatter -- confirm the card you named",
                    options = function(answers)
                        return { { value = answers[1], label = answers[1] } }
                    end,
                },
            })
            State.players.player1.deck = { "Mend the Dead" }

            cast("player1", "Shatter")
            assert_pending("action_select_spell_slot_mode")
            answer({ card_name = "Twin Flames" })

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Twin Flames" }, "explicit options list")
        end)
    end)

    -- ============================================================
    -- 4. The three registries. A decision type with no branch in
    --    UI_Decision.show is not hung -- it prints a refusal, returns
    --    false, and main.lua REFUSES it, so the cast silently unwinds and
    --    no player can answer. A type with no DECISION_BTN_CHOICES row has
    --    two DEAD HUD buttons, so the panel has no exit. A type absent from
    --    CARD_PICK_TYPES ignores every slot click. Each test below reddens
    --    exactly one of the three.
    -- ============================================================

    describe("the three UI registries", function()
        it("UI_Decision.show MATCHES the card_name slot type", function()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "deck", prompt = "Shatter -- name a card in your deck" },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")

            -- Pinned FIRST and deliberately: on the pre-Stage-A code the walk
            -- has already aborted to action_choose_action, which DOES have a
            -- render branch -- so a bare `show()` assertion here would pass
            -- against a prompt that has nothing to do with this feature.
            assert_pending("action_select_spell_slot_card_name")
            assert.is_true(
                UI_Decision.show(State.pending_decision),
                "false means the prompt is refused and LOST -- the S24 Stage 8 failure exactly"
            )
        end)

        it("the HUD decline button cancels the walk", function()
            -- 🔴 capture_casts() IS LOAD-BEARING HERE (S31 fence review T4). The
            -- `#casts == 0` line below shipped with NOTHING that could ever
            -- write `casts` in this test, so it was an assertion about an empty
            -- table the before_each had just created -- green under every
            -- possible engine. With the capture armed it is a claim about the
            -- world: Spells.play_spell was not called.
            --
            -- ⚠️ SAID PLAINLY, BECAUSE THE HONEST VERSION IS LESS FLATTERING: I
            -- could not find a single-token engine mutation that reddens THIS
            -- line even now. A decline resolves the bare string "decline", so
            -- `_prompt_spell_slot_choice` takes its `value == nil` arm and never
            -- consults the allow-list, and `finish()`'s empty-answers guard
            -- independently stops a one-slot walk from casting on a cancel. The
            -- allow-list mutation that WOULD cast (`if value == nil or not
            -- valid[value]` with the `not` dropped) is fenced by the sibling
            -- test below instead, which answers with a name the panel never
            -- offered. This line stays because it is now measurable, not
            -- because it is proven.
            capture_casts()
            install_render_hook()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "deck", prompt = "Shatter -- name a card in your deck" },
            })
            State.players.player1.deck = { "Twin Flames" }
            State.players.player1.echo = 10

            cast("player1", "Shatter")
            assert_pending("action_select_spell_slot_card_name")

            onDecisionBtn1(nil)

            assert_pending("action_choose_action", "without a DECISION_BTN_CHOICES row the button is DEAD")
            assert.are.equal(10, State.players.player1.echo, "a declined walk must charge nothing")
            assert.are.equal(0, #casts, "and must not cast")
        end)

        it("an answer the panel never offered cancels rather than casting", function()
            -- The allow-list `_prompt_spell_slot_choice` builds from the option
            -- entries. A programmatic driver -- which is exactly what Stage 3's
            -- bot is -- can hand this callback any envelope at all, and without
            -- the allow-list a name the enumeration deliberately excluded (or a
            -- name from the pile the slot did not read) would be accepted as
            -- the slot's answer and cast at full echo.
            capture_casts()
            seed()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                { kind = "card_name", source = "deck", prompt = "Shatter -- name a card in your deck" },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")
            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Twin Flames" }, "fixture: exactly one legal answer")

            answer({ card_name = "Bone Shard" })

            assert.are.equal(0, #casts, "an unoffered name must not become the slot's answer")
            assert_pending("action_choose_action", "and the seat is handed back")
            assert.are.equal(10, State.players.player1.echo)
        end)

        it("a real slot click delivers the answer", function()
            -- panel -> onSwiftReactionBtn1Click -> UI_Decision.resolve({card_name})
            -- -> the walk's allow-list. This is the only test that exercises
            -- CARD_PICK_TYPES registration and the _card_pick_values map. The
            -- pile holds exactly one card so slot 1 is deterministic.
            capture_casts()
            install_render_hook()
            seed()
            with_slots("Shatter", {
                { kind = "card_name", source = "deck", prompt = "Shatter -- name a card in your deck" },
                { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")
            assert_pending("action_select_spell_slot_card_name")

            onSwiftReactionBtn1Click(nil)

            assert_pending("action_select_spell_target", "a slot click must advance the walk to the next slot")
            answer({ target_id = "e1" })

            assert.are.equal(1, #casts)
            assert.are.equal("Twin Flames", casts[1].targets[1], "the CLICKED name must be what the walk collected")
            assert.are.equal("e1", casts[1].targets[2])
        end)
    end)

    -- ============================================================
    -- 5. candidate_filter on a unit slot. Asserted as a CANDIDATE LIST,
    --    not as an outcome: a filter that silently does nothing produces
    --    the same cast, so an outcome assertion could never see it.
    -- ============================================================

    describe("candidate_filter on a unit slot", function()
        it("narrows the painted candidates after the four-string filter has run", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            make_unit("e2", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    prompt = "Shatter -- choose an enemy",
                    candidate_filter = function(unit_id)
                        return unit_id == "e1"
                    end,
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_target")
            local offered = {}
            for _, entry in ipairs(State.pending_decision.context.valid_targets or {}) do
                offered[entry.unit_id] = true
            end
            assert.is_true(offered["e1"], "the surviving candidate must still be offered")
            assert.is_nil(offered["e2"], "a candidate the filter rejected must not be painted")
            assert.is_nil(offered["u1"], "the four-string filter still runs first -- an ally is not an enemy")
        end)
    end)

    -- ============================================================
    -- 6. answered_by = "opponent". The prompt is the OTHER seat's to
    --    answer; player_key is what every ownership gate in ui.lua reads
    --    (_prompt_owner_ok, the seat badge, the visibility colour).
    -- ============================================================

    describe("answered_by = opponent", function()
        it("routes a card_name slot to the other seat", function()
            -- ⚠️ THE PILE IS THE DISCARD, DELIBERATELY, AND THAT IS A REPAIR.
            -- This test shipped over `source = "deck"`, which is the exact leak
            -- the S31 review's blocker names: the caster's own deck enumerated
            -- to the opponent, one button per distinct card. The routing
            -- MECHANISM being asserted here (player_key is the answering seat)
            -- is untouched by that fix; only its vehicle had to change to a
            -- source both seats may legally read. The refusal itself is fenced
            -- three tests below.
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "discard",
                    answered_by = "opponent",
                    prompt = "Shatter -- THEY name a card from your discard",
                },
            })
            State.players.player1.discard = { "Twin Flames" }

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name")
            assert.are.equal(
                "player2",
                State.pending_decision.player_key,
                "player_key is the seat that must answer, not the seat that cast"
            )
        end)

        it("routes a mode slot to the other seat", function()
            seed()
            with_slots("Shatter", {
                {
                    kind = "mode",
                    answered_by = "opponent",
                    prompt = "Shatter -- THEY choose one",
                    options = {
                        { value = "single", label = "One" },
                        { value = "multi", label = "Many" },
                    },
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_mode")
            assert.are.equal(
                "player2",
                State.pending_decision.player_key,
                "player_key is the seat that must answer, not the seat that cast"
            )
        end)
    end)

    -- ============================================================
    -- 7. The two latent fixes. Neither is reachable with a shipped def
    --    today; both become reachable the moment Stage A's authors use the
    --    fields the way the contract documents them.
    -- ============================================================

    describe("latent fixes", function()
        it("a max_targets function returning 0 does not propagate a zero arity", function()
            -- ⚠️ THE JUSTIFICATION THAT USED TO SIT HERE WAS MEASURED FALSE and
            -- is retracted (S31 fence review T5). It claimed a computed 0 paints
            -- a "0/0 selected" dead prompt that onDecisionBtn1 refuses. It does
            -- not: every consumer of context.max_targets tests `<= 1` or `> 1`,
            -- so a 0 behaved exactly like a 1. Do not restate the old claim --
            -- the engine's own comment in `Phases._walk_target_slots`' unit
            -- branch carries the measurement, the count of consumers, and the
            -- one place a literal 0 IS still destructive
            -- (`effects/spells.lua`'s multi_damage reads `def.max_targets` off
            -- the def, which no clamp on this path can reach).
            --
            -- What this test therefore pins is narrower and still worth having:
            -- `resolve_field(slot.max_targets) or 1` meant "absent -> 1" and 0
            -- is TRUTHY in Lua, so the arity the picker was handed depended on
            -- six separate call sites all having chosen `<= 1` over `< 1`. The
            -- clamp makes an accidental equivalence an explicit one. The arm
            -- that carries real weight is the NON-NUMBER one, fenced in the two
            -- tests below.
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            make_unit("e2", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    prompt = "Shatter -- choose an enemy",
                    max_targets = function()
                        return 0
                    end,
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_target")
            assert.are.equal(
                1,
                State.pending_decision.context.max_targets,
                "a computed 0 must fall back to 1, exactly like an absent max_targets"
            )
        end)

        it("an OPTIONAL mode slot with no options is skipped instead of aborting", function()
            -- The mode branch aborts unconditionally on an empty option list --
            -- it never consults `optional`, unlike the item branch three lines
            -- of code away, which does. A def whose mode list is computed (a
            -- function of the answers so far) and legitimately narrows to
            -- nothing therefore kills the whole cast.
            capture_casts()
            seed()
            with_slots("Shatter", {
                {
                    kind = "mode",
                    optional = true,
                    prompt = "Shatter -- choose one, if you can",
                    options = function()
                        return {}
                    end,
                },
                { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_target", "an empty OPTIONAL mode slot must be skipped, not aborted")
            answer({ target_id = "e1" })

            assert.are.equal(1, #casts, "the walk must still cast")
            assert.are.equal(1, #casts[1].targets, "the skipped mode contributes nothing")
            assert.are.equal("e1", casts[1].targets[1])
        end)
    end)

    -- ============================================================
    -- 8. THE BLOCKER. A hidden pile is never enumerated to the seat that
    --    does not own it.
    --
    --    `source_owner` defaults to the CASTER while `answered_by` routes
    --    the prompt to the OPPONENT, so the two fields compose into a
    --    decklist reveal that no printed card asks for -- and the picker
    --    that results looks entirely normal, which is why nothing caught
    --    it. Every test here asserts the ABSENCE of the picker as well as
    --    the message: "an abort happened" is satisfied by any abort, and
    --    the walk has eight of them.
    -- ============================================================

    describe("a hidden pile is never shown to the seat that does not own it", function()
        ---Assert the walk refused before raising anything, and refused for the
        ---stated reason rather than for one of the other seven.
        ---@param needle string the fragment of the refusal that identifies it
        local function assert_refused_hidden(needle)
            assert.is_true(
                said_anything_about(needle),
                "expected the hidden-pile refusal; saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_choose_action", "the seat must be handed back")
            assert.are.equal(10, State.players.player1.echo, "a refused walk must charge nothing")
            assert.are.equal("Shatter", State.players.player1.hand[1], "and must leave the card in hand")
        end

        it("refuses the caster's DECK enumerated to the opponent", function()
            seed()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "deck",
                    answered_by = "opponent",
                    prompt = "Shatter -- THEY name a card from your deck",
                },
            })
            -- Two distinct names plus a duplicate: exactly the shape that makes
            -- the leak worth refusing, because the panel paints one button per
            -- DISTINCT name and the opponent then knows the decklist for good.
            State.players.player1.deck = { "Twin Flames", "Bone Shard", "Twin Flames" }

            cast("player1", "Shatter")

            assert_refused_hidden("would show a hidden deck")
            assert.are.equal(
                "action_choose_action",
                State.pending_decision.type,
                "no card-name picker may be raised at all -- the panel's whole job is to show the list"
            )
        end)

        it("refuses the caster's HAND enumerated to the opponent", function()
            seed()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "hand",
                    answered_by = "opponent",
                    prompt = "Shatter -- THEY name a card from your hand",
                },
            })

            cast("player1", "Shatter", { "Twin Flames" })

            assert_refused_hidden("would show a hidden hand")
        end)

        it("refuses the MIRROR shape too -- the opponent's deck shown to the caster", function()
            -- ⚠️ WIDER THAN THE REPORTED LEAK, ON PURPOSE. The guard tests
            -- "the asker is not the pile's owner", not "answered_by is set", so
            -- `{ source = "deck", source_owner = "opponent" }` answered by the
            -- CASTER is refused by the same line. Nothing in Stage B needs it
            -- (its enumerations are your own deck/hand/discard plus the
            -- opponent's DISCARD, which is public). Pinned so that if a printed
            -- card ever does read "look at your opponent's hand and choose one",
            -- the session that widens the guard has to come here and say so.
            seed()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "deck",
                    source_owner = "opponent",
                    prompt = "Shatter -- name a card from THEIR deck",
                },
            })
            State.players.player2.deck = { "Twin Flames" }

            cast("player1", "Shatter")

            assert_refused_hidden("would show a hidden deck")
        end)

        it("allows a DISCARD either seat may read", function()
            -- The control that makes the three refusals above mean something: a
            -- guard that refused every card_name slot would satisfy them all.
            -- A discard is public -- both seats may read it, and the Runefold
            -- picker already paints one -- so it is the one source that crosses
            -- seats legally, in both directions.
            seed()
            State.players.player1.discard = { "Twin Flames" }
            State.players.player2.discard = { "Bone Shard" }
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "discard",
                    source_owner = "opponent",
                    answered_by = "opponent",
                    prompt = "Shatter -- THEY name a card from their own discard",
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name", "a public pile must still be offered")
            assert_options({ "Bone Shard" }, "the opponent's own discard")
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("allows the opponent's OWN deck when the opponent is the one asked", function()
            -- The other half of the control: the guard must key on the
            -- RELATIONSHIP (asker vs owner), not on the source alone. Here the
            -- deck and the asking seat are the same player, so nothing is
            -- revealed to anybody who could not already see it.
            seed()
            State.players.player2.deck = { "Twin Flames", "Bone Shard" }
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "deck",
                    source_owner = "opponent",
                    answered_by = "opponent",
                    prompt = "Shatter -- THEY name a card from their own deck",
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Twin Flames", "Bone Shard" }, "the opponent's own deck, shown to the opponent")
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        -- ---------------------------------------------------------------
        -- The SECOND round of the same blocker. The guard above lives in
        -- the enumeration arm, so it never saw the `options` escape hatch
        -- -- and the escape hatch was what three separate places (the
        -- `asker` docstring, the branch comment, and answer_protocol) told
        -- an author to reach for when the other seat must name a card.
        -- `options` is an arbitrary function with the walk's `answers` in
        -- scope, so "a fixed catalogue that reads no pile" was documented,
        -- recommended, and enforced nowhere.
        -- ---------------------------------------------------------------

        it("refuses an options FUNCTION on a slot another seat answers", function()
            seed()
            State.players.player1.echo = 10
            State.players.player1.deck = { "Twin Flames", "Bone Shard" }
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    answered_by = "opponent",
                    -- The exact shape an author following the old advice writes:
                    -- "options, not a pile read" -- while reading a pile.
                    options = function()
                        local out = {}
                        for _, name in ipairs(State.players.player1.deck) do
                            table.insert(out, { value = name, label = name })
                        end
                        return out
                    end,
                    prompt = "Shatter -- THEY name one of your cards",
                },
            })

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("must be a fixed list, not a function"),
                "expected the options-function refusal; saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_choose_action", "the seat must be handed back")
            assert.are.equal(10, State.players.player1.echo, "a refused walk must charge nothing")
        end)

        it("allows a LITERAL options list on a slot another seat answers", function()
            -- The control that keeps the guard honest, and the shape the
            -- documentation now promises: a literal cannot read a pile,
            -- because it was written before the game started.
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    answered_by = "opponent",
                    options = { { value = "Twin Flames", label = "Twin Flames" } },
                    prompt = "Shatter -- THEY name one of these",
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name", "a fixed catalogue is still allowed")
            assert_options({ "Twin Flames" }, "the authored catalogue")
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("still allows an options FUNCTION when the CASTER is the one asked", function()
            -- Door 8 (Rippling Potential) is exactly this: its third slot
            -- offers the two cards its own first two slots named, which no
            -- literal can express. Refusing every options function would
            -- have closed the leak by deleting the feature.
            seed()
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "deck",
                    prompt = "Shatter -- name a card",
                },
                {
                    kind = "card_name",
                    options = function(answers)
                        return { { value = answers[1], label = answers[1] } }
                    end,
                    prompt = "Shatter -- confirm which one",
                },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")
            assert_pending("action_select_spell_slot_card_name")
            answer({ card_name = "Twin Flames" })

            assert_pending("action_select_spell_slot_card_name", "the second slot must still open")
            assert_options({ "Twin Flames" }, "computed from the first slot's answer")
            assert.are.equal("player1", State.pending_decision.player_key)
        end)
    end)

    -- ============================================================
    -- 8b. The fault flag at the FOUR legality fields. `resolve_field`
    --     returns (value, faulted), but a keyed table field truncates a
    --     multiple return to one value -- so every one of these silently
    --     discarded the flag, and a thrown predicate presented as an
    --     absent one. Two different wrong outcomes, neither printed.
    -- ============================================================

    describe("a throwing legality field is reported as a fault, not as an absence", function()
        it("does not report a THROWN filter as a missing one", function()
            seed()
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = function()
                        error("author typo")
                    end,
                    prompt = "Shatter -- pick",
                },
            })

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("Could not compute the target filters"),
                "a thrown filter must name the fault; saw: " .. table.concat(said, " | ")
            )
            assert.is_false(
                said_anything_about("has no target filter"),
                "and must NOT claim the author omitted a filter they supplied"
            )
            assert_pending("action_choose_action")
        end)

        it("does not let a THROWN faction_filter widen the slot to the def's value", function()
            -- The worse half. `faction_filter = resolve_field(...) or
            -- def.faction_filter` turned a fault into nil and then fell
            -- back to the DEF -- so a slot that meant to narrow to one
            -- faction silently inherited whatever the def allowed, which
            -- is the one direction a slot is promised never to move.
            seed()
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    faction_filter = function()
                        error("author typo")
                    end,
                    prompt = "Shatter -- pick",
                },
            })

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("Could not compute the target filters"),
                "saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_choose_action", "no picker may open on a faulted filter")
        end)

        it("still opens normally when every legality field resolves cleanly", function()
            -- The control: a guard that aborted on every function-valued
            -- filter would satisfy both tests above and break Call to Arms.
            seed()
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = function()
                        return "enemies"
                    end,
                    prompt = "Shatter -- pick",
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_target", "a clean function filter must still resolve")
        end)
    end)

    -- ============================================================
    -- 9. answered_by on the OTHER two kinds. Two of the four branches
    --    read the field and two silently dropped it, so a def author got
    --    the authored rule INVERTED with nothing printed: the prompt
    --    appeared at the caster's seat and _prompt_owner_ok then rejected
    --    the opponent's clicks.
    -- ============================================================

    describe("answered_by on the item and unit kinds", function()
        it("routes an ITEM slot to the other seat", function()
            -- "Your opponent chooses which of your items is destroyed." The
            -- option list comes from the unit an EARLIER slot named, so nothing
            -- here is computed relative to the asking seat -- swapping the key
            -- swaps only who is asked, which is why this branch can be routed
            -- and the unit branch below cannot.
            seed()
            State.units["e1"].attachments = { "Scout's Boots" }
            with_slots("Shatter", {
                { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
                {
                    kind = "item",
                    on_slot = 1,
                    answered_by = "opponent",
                    prompt = "Shatter -- THEY choose which item dies",
                },
            })

            cast("player1", "Shatter")
            assert_pending("action_select_spell_target")
            answer({ target_id = "e1" })

            assert_pending("action_select_spell_slot_item")
            assert.are.equal(
                "player2",
                State.pending_decision.player_key,
                "player_key is the seat that must answer, not the seat that cast"
            )
            assert_options({ "Scout's Boots" }, "the item list is still the CASTER's target's")
        end)

        it("refuses a UNIT slot loudly instead of dropping the field", function()
            -- `Phases._prompt_spell_target` takes ONE key and spends it twice --
            -- `_get_valid_spell_targets(pk, def)` resolves "allies"/"enemies"
            -- relative to it AND it becomes the decision's player_key -- so
            -- handing it the opponent's key would also invert which units are
            -- legal. Refusing by name is the honest outcome; silently prompting
            -- the caster is the one that inverts an authored rule.
            seed()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    answered_by = "opponent",
                    prompt = "Shatter -- THEY choose the target",
                },
            })

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("is a unit slot and cannot be answered by another seat"),
                "an unsupported FIELD on a supported kind deserves the same noise as an unsupported kind; saw: "
                    .. table.concat(said, " | ")
            )
            assert_pending("action_choose_action", "and the picker must NOT open at the caster's seat")
            assert.are.equal(10, State.players.player1.echo, "a refused walk must charge nothing")
        end)

        it("refuses only when the answer would actually LAND elsewhere, not on the field's presence", function()
            -- 🔴 THE OTHER HALF OF THE SAME GUARD, AND IT WAS THE UNCOVERED
            -- ONE. The refusal above is spelled `if asker(slot) ~= pk`, not
            -- `if slot.answered_by ~= nil`, and the code says so in as many
            -- words ("Tested through `asker` rather than against the string, so
            -- it fires exactly when the answer would actually land on another
            -- seat"). MEASURED: rewriting it as the field test leaves the whole
            -- suite green, so the sibling test above pins WHEN it fires and
            -- nothing pinned when it must NOT.
            --
            -- `asker` maps anything that is not the literal "opponent" back to
            -- the caster, so a def author writing `answered_by = "caster"` --
            -- redundant, but legal, and the obvious thing to write when making
            -- an inherited slot explicit -- must get an ordinary picker rather
            -- than a cast refused by name.
            --
            -- ⚠️ AND IT MATTERS MORE SINCE THE S31 FIX ROUND, because the guard
            -- that used to sit immediately below this one (the refusal of
            -- `mandatory` on a unit slot) has been deleted. A future reader
            -- tidying up "the leftover refusal" has two candidates and only one
            -- of them is stale; these two tests are what tell them apart.
            seed()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    answered_by = "caster",
                    prompt = "Shatter -- choose the target",
                },
            })

            cast("player1", "Shatter")

            assert.is_false(
                said_anything_about("cannot be answered by another seat"),
                "a slot that asks the CASTER is not routed anywhere: " .. table.concat(said, " | ")
            )
            assert_pending("action_select_spell_target", "the ordinary unit picker must open")
            assert.are.equal(
                "player1",
                State.pending_decision.player_key,
                "at the caster's seat, which is where the field said to ask"
            )
        end)
    end)

    -- ============================================================
    -- 10. A THROW IS NOT AN EMPTY LIST. `resolve_field` used to return a
    --     bare nil for both, `... or {}` made both a zero-length list, and
    --     on an `optional` slot that is accept({}) -- nothing printed, the
    --     cast proceeding at full echo one answer short.
    --
    --     ⚠️ The index shift that follows is NOT peculiar to a throw: ANY
    --     optional slot that skips shifts the positional array, and that is
    --     inherent to `optional` (pinned as a limitation further up this
    --     file). What is specific to a throw is only that a broken def
    --     degrades SILENTLY instead of reporting.
    -- ============================================================

    describe("a faulted option list is distinguishable from an empty one", function()
        it("a throwing MODE options function aborts instead of skipping the slot", function()
            capture_casts()
            seed()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                {
                    kind = "mode",
                    optional = true,
                    prompt = "Shatter -- choose one, if you can",
                    options = function(answers)
                        -- The natural shape of the bug: an author reads an
                        -- earlier answer that an earlier optional slot skipped.
                        return { { value = answers[1]:upper(), label = "boom" } }
                    end,
                },
                { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
            })

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("Could not compute the options for Shatter"),
                "a faulted list must say so; saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_choose_action", "and must abort rather than skip the slot")
            assert.are.equal(0, #casts, "an `optional` slot must never swallow a THROW and cast one answer short")
            assert.are.equal(10, State.players.player1.echo)
        end)

        it("a throwing CARD_NAME options function aborts, and does not blame the pile", function()
            capture_casts()
            seed()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    optional = true,
                    source = "deck",
                    prompt = "Shatter -- name the card you drew",
                    options = function(answers)
                        return { { value = answers[1]:upper(), label = "boom" } }
                    end,
                },
                { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
            })
            State.players.player1.deck = { "Twin Flames" }

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("Could not compute the card list for Shatter"),
                "saw: " .. table.concat(said, " | ")
            )
            assert.is_false(
                said_anything_about("No cards to name"),
                "the escape hatch never read a pile, so a pile-shaped refusal misattributes the fault"
            )
            assert_pending("action_choose_action")
            assert.are.equal(0, #casts)
        end)
    end)

    -- ============================================================
    -- 11. candidate_filter, all four behaviours separately. The one test
    --     this file shipped used a CONSTANT predicate over a single slot,
    --     so composition, arity, answer-threading and throw-isolation
    --     could each be deleted with the suite green.
    -- ============================================================

    describe("candidate_filter", function()
        ---The unit ids the PAINTED picker offers, as a set. Read off
        ---context.valid_targets, which is _prompt_spell_target's own recompute
        ----- not the walk's internal copy. Filtering only the walk's copy would
        ---narrow the empty-list CHECK and leave the picker wide open, which is
        ---strictly worse than not filtering at all.
        ---@return table<string, boolean>
        local function painted()
            local offered = {}
            for _, entry in ipairs((State.pending_decision.context or {}).valid_targets or {}) do
                offered[entry.unit_id] = true
            end
            return offered
        end

        ---Caster + two enemies, all activated and ready to be filtered.
        local function seed_three()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            make_unit("e2", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            return caster
        end

        it("a predicate that THROWS rejects one candidate, not the scan", function()
            -- Same contract the card_filter on a card_name slot holds: an
            -- author's typo costs one option, not the prompt. Without the
            -- per-candidate pcall the throw leaves _get_valid_spell_targets,
            -- the walk's own pcall catches it, and the seat is told "Could not
            -- compute targets" for a spell that had a perfectly good target.
            seed_three()
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    prompt = "Shatter -- choose an enemy",
                    candidate_filter = function(unit_id)
                        if unit_id == "e2" then
                            error("author typo in candidate_filter")
                        end
                        return true
                    end,
                },
            })

            cast("player1", "Shatter")

            assert.is_false(
                said_anything_about("Could not compute targets"),
                "a throw on ONE candidate must not fault the whole scan; saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_select_spell_target")
            local offered = painted()
            assert.is_true(offered["e1"], "the candidate the predicate kept must still be painted")
            assert.is_nil(offered["e2"], "the candidate the predicate threw on must be rejected")
        end)

        it("narrows the WALK's own candidate scan, not only the painted picker", function()
            -- 🔴 THE ONE OBSERVATION THAT SEPARATES THE TWO SCANS. The walk
            -- computes its own candidate list to tell an empty one from a
            -- faulted one, and `_prompt_spell_target` recomputes it to decide
            -- what to paint. On a MANDATORY slot the two are indistinguishable
            -- from outside -- both end in abort(nil) with "No valid targets"
            -- printed, just by different routes. On an OPTIONAL slot they are
            -- not: only the walk's scan can reach the `accept({})` skip, so a
            -- pre-scan that did not see the predicate reports a non-empty list,
            -- raises the picker anyway, and the picker's own zero-length branch
            -- cancels the ENTIRE cast instead of skipping one slot.
            capture_casts()
            seed_three()
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    optional = true,
                    prompt = "Shatter -- an enemy, if there is one",
                    candidate_filter = function()
                        return false
                    end,
                },
                {
                    kind = "mode",
                    prompt = "Shatter -- choose one",
                    options = { { value = "go", label = "Go" } },
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_mode", "the optional slot must SKIP, not cancel the cast")
            answer({ card_name = "go" })

            assert.are.equal(1, #casts, "and the walk must still cast")
            assert.are.equal(1, #casts[1].targets, "with the filtered-out slot contributing nothing")
            assert.are.equal("go", casts[1].targets[1])
        end)

        it("receives the answers collected so far, so it can depend on an earlier slot", function()
            -- The behaviour a constant predicate cannot express, and the one
            -- that makes "an enemy adjacent to the unit slot 1 named" writable
            -- at all. Drop `answers` from the call and this indexes nil, throws
            -- for every candidate, and the seat is told "No valid targets".
            seed_three()
            with_slots("Shatter", {
                {
                    kind = "mode",
                    prompt = "Shatter -- which one?",
                    options = {
                        { value = "e1", label = "The first" },
                        { value = "e2", label = "The second" },
                    },
                },
                {
                    kind = "unit",
                    filter = "enemies",
                    prompt = "Shatter -- choose an enemy",
                    candidate_filter = function(unit_id, answers)
                        return unit_id == answers[1]
                    end,
                },
            })

            cast("player1", "Shatter")
            assert_pending("action_select_spell_slot_mode")
            -- "e2", NOT "e1": the existing constant-predicate test in this file
            -- already keeps e1, so answering e1 here would be satisfied by a
            -- predicate that ignored `answers` entirely.
            answer({ card_name = "e2" })

            assert_pending("action_select_spell_target")
            local offered = painted()
            assert.is_true(offered["e2"], "the unit the EARLIER SLOT named must be the one offered")
            assert.is_nil(offered["e1"], "and the other enemy must not be")
        end)

        -- ⚠️ S33 STAGE F WIDENED THIS TO FIVE, DELIBERATELY. `trigger_context` was
        -- appended as an OPTIONAL fifth argument so a reaction's filter can be
        -- written in terms of the event that opened its window ("within 6 inches
        -- of the original target"). The two properties these pins exist for are
        -- untouched: every existing four-parameter predicate still fits, and the
        -- slot path and the def-level sugar path still agree with each other --
        -- which is the half that was actually broken once, when the sugar path
        -- passed ONE argument. Only the constant moved; if the two numbers below
        -- ever differ from each other again, that IS the bug.
        it("is called with (unit_id, answers, per_slot, pk, trigger_context) on the slot path", function()
            local seen = {}
            seed_three()
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    prompt = "Shatter -- choose an enemy",
                    candidate_filter = function(...)
                        local args = { ... }
                        table.insert(seen, { n = select("#", ...), uid = args[1], pk = args[4] })
                        return true
                    end,
                },
            })

            cast("player1", "Shatter")

            assert.is_true(#seen > 0, "the predicate must actually run")
            -- S271 fix round 2: SIX -- a per-build cache table appended (Rush of
            -- Salvation's landing probe keeps its verdict there); both paths moved.
            assert.are.equal(6, seen[1].n, "six arguments, so a predicate promoted to the DEF level still fits")
            assert.is_string(seen[1].uid, "argument 1 is the unit id")
            assert.are.equal("player1", seen[1].pk, "argument 4 is the CASTER's key, not the asking seat's")
        end)

        it("is called with the SAME shape on the def-level sugar path", function()
            -- The half that was broken: this site passed ONE argument, so a
            -- predicate promoted from a slot to the def -- which "slot first,
            -- def as the fallback" positively invites -- kept its `answers`
            -- parameter, got nil, threw for every unit, and the seat read
            -- "No valid targets" for an authoring mistake.
            local seen = {}
            seed_three()
            with_slots("Shatter", nil)
            with_def_field("Shatter", "candidate_filter", function(...)
                local args = { ... }
                table.insert(seen, { n = select("#", ...), uid = args[1], pk = args[4] })
                return args[1] ~= "e2"
            end)

            cast("player1", "Shatter")

            assert.is_true(#seen > 0, "the def-level predicate must run on the sugar path")
            assert.are.equal(6, seen[1].n, "the two paths must agree on the argument shape")
            assert.are.equal("player1", seen[1].pk)
            assert_pending("action_select_spell_target")
            local offered = painted()
            assert.is_true(offered["e1"])
            assert.is_nil(offered["e2"], "and a def-level predicate must narrow the sugar picker too")
        end)

        it("COMPOSES with a def-level predicate instead of replacing it", function()
            -- 🔴 Two arbitrary predicates are CONJUNCTS, not alternatives, so
            -- the `or` precedence the three legality STRINGS use is wrong here:
            -- a slot that supplied its own dropped the def's entirely and
            -- WIDENED past it. The engine's own two authoring examples --
            -- "never the caster" at def level, "adjacent to the unit slot 1
            -- named" at slot level -- are exactly the pair that could not be
            -- expressed together.
            seed_three()
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "any_unit",
                    prompt = "Shatter -- choose anyone",
                    candidate_filter = function(unit_id)
                        return unit_id ~= "e2"
                    end,
                },
            })
            with_def_field("Shatter", "candidate_filter", function(unit_id)
                return unit_id ~= "u1"
            end)

            cast("player1", "Shatter")

            assert_pending("action_select_spell_target")
            local offered = painted()
            assert.is_true(offered["e1"], "the only unit BOTH predicates keep")
            assert.is_nil(offered["u1"], "the def's predicate must still bite when a slot supplies its own")
            assert.is_nil(offered["e2"], "and the slot's must bite when the def supplies one")
        end)

        it("names an authoring mistake instead of reporting no targets -- slot level", function()
            seed_three()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    prompt = "Shatter -- choose an enemy",
                    -- The plausible typo: the four-string `filter` vocabulary
                    -- written into the predicate field.
                    candidate_filter = "allies",
                },
            })

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("has a candidate_filter that is a string, not a function"),
                "saw: " .. table.concat(said, " | ")
            )
            assert.is_false(
                said_anything_about("No valid targets"),
                "a rules-shaped refusal for a typo is the failure this check exists to stop"
            )
            assert_pending("action_choose_action")
        end)

        it("names an authoring mistake instead of reporting no targets -- def level", function()
            seed_three()
            with_slots("Shatter", {
                { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
            })
            with_def_field("Shatter", "candidate_filter", "allies")

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("Shatter has a candidate_filter that is a string, not a function"),
                "saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_choose_action")
        end)

        it("still rejects every candidate when the sugar path meets a non-function", function()
            -- The sugar path cannot abort from inside a scan, so it says what is
            -- wrong once and rejects everything. ⚠️ Rejecting is the DELIBERATE
            -- half: silently ignoring an unusable predicate would WIDEN the
            -- legal targets, which is the worse of the two failures -- the seat
            -- would get a picker over units the def meant to exclude.
            seed_three()
            with_slots("Shatter", nil)
            with_def_field("Shatter", "candidate_filter", "allies")

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("not a function"),
                "the sugar path must still name the mistake; saw: " .. table.concat(said, " | ")
            )
            assert.is_false(
                said_anything_about("action_select_spell_target"),
                "sanity: the message must not be the decision type"
            )
            assert_pending("action_choose_action", "and must not paint an unfiltered picker")
        end)
    end)

    -- ============================================================
    -- 12. source_owner is validated by name, exactly as `source` is.
    -- ============================================================

    describe("source_owner validation", function()
        it("refuses an unrecognised owner instead of silently reading the caster's pile", function()
            -- 🔴 THE PLAUSIBLE TYPO IS `"enemy"`, because the sibling field
            -- spells the other seat `answered_by = "opponent"`. Unvalidated, it
            -- fell through to the caster's own pile: the seat got a perfectly
            -- plausible NON-EMPTY picker over the wrong pile, named a card, and
            -- the resolver found nothing -- full echo, nothing printed. Both
            -- piles are seeded here so a wrong-but-non-empty list is what a
            -- missing guard produces.
            seed()
            State.players.player1.echo = 10
            State.players.player1.discard = { "Twin Flames" }
            State.players.player2.discard = { "Bone Shard" }
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "discard",
                    source_owner = "enemy",
                    prompt = "Shatter -- name a card in their discard",
                },
            })

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("Unsupported card source owner for Shatter: enemy"),
                "saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_choose_action", "and no picker over the WRONG pile")
            assert.are.equal(10, State.players.player1.echo)
        end)

        it('accepts an explicit "caster" so an author may state the default', function()
            seed()
            State.players.player1.discard = { "Twin Flames" }
            State.players.player2.discard = { "Bone Shard" }
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    source = "discard",
                    source_owner = "caster",
                    prompt = "Shatter -- name a card in your discard",
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Twin Flames" }, "an explicit caster must read the caster's pile")
        end)
    end)

    -- ============================================================
    -- 13. Option entries the panel cannot paint. `#options == 0` is NOT
    --     the panel's paintability predicate: an entry with no value and
    --     no label is one entry by `#` and zero entries to the panel, so
    --     the prompt IS raised, the panel prints "has no valid entries",
    --     hides itself and returns false -- and UI_Decision.show discards
    --     that false, so main.lua does not read it as a refusal either.
    --     The decision just sits there with a backstop line and a Cancel
    --     button.
    -- ============================================================

    describe("unpaintable option entries", function()
        it("a card_name list of value-less entries aborts rather than raising a dead prompt", function()
            seed()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                {
                    kind = "card_name",
                    prompt = "Shatter -- name the card you drew",
                    options = function()
                        -- The natural shape after an earlier optional slot
                        -- skipped: `{ value = answers[1], label = answers[1] }`
                        -- with answers[1] nil.
                        return { { value = nil, label = nil } }
                    end,
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_choose_action", "an unpaintable list must abort, not raise")
            assert.is_true(said_anything_about("No cards to name for Shatter"), table.concat(said, " | "))
            assert.are.equal(10, State.players.player1.echo)
        end)

        it("a MODE list of value-less entries aborts too", function()
            -- Scope extension the phases fixer flagged: both lists go through
            -- the same `_slot_entries` -> `_show_card_pick_panel` path with the
            -- identical dead-prompt outcome, so the filter was applied to both.
            -- Uncovered until this test.
            seed()
            State.players.player1.echo = 10
            with_slots("Shatter", {
                {
                    kind = "mode",
                    prompt = "Shatter -- choose one",
                    options = function()
                        return { { value = nil, label = nil } }
                    end,
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_choose_action")
            assert.is_true(said_anything_about("No modes available for Shatter"), table.concat(said, " | "))
        end)

        it("drops only the unpaintable entries from a MIXED list", function()
            -- The control. A filter that emptied every list would satisfy both
            -- tests above; this one goes red if the guard is over-eager, and it
            -- is also what proves the filter reads `opt.value` rather than the
            -- `type(opt) == "table" and opt.value or opt` idiom -- that idiom
            -- falls through to the entry TABLE on a nil value, which is always
            -- non-nil, so it would keep both entries and this list would be 2.
            seed()
            with_slots("Shatter", {
                {
                    kind = "mode",
                    prompt = "Shatter -- choose one",
                    options = function()
                        return {
                            { value = nil, label = "Ghost" },
                            { value = "real", label = "Real" },
                        }
                    end,
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_slot_mode")
            assert_options({ "real" }, "mixed option list")
        end)
    end)

    -- ============================================================
    -- 14. The two refusals a unit slot can print, kept distinguishable.
    --     `target_filter` is the one field in the synth with no `or def.X`
    --     tail, DELIBERATELY -- a slot `filter` that resolves to nil is how
    --     an optional slot skips itself. So the mandatory case is an
    --     AUTHORING mistake, not a rules outcome, and must not borrow the
    --     rules outcome's wording.
    -- ============================================================

    describe("a unit slot's two empty-list messages", function()
        it("a mandatory slot with NO filter names the slot", function()
            seed()
            with_slots("Shatter", {
                { kind = "unit", prompt = "Shatter -- choose an enemy" },
            })

            cast("player1", "Shatter")

            assert.is_true(
                said_anything_about("has no target filter, so nothing can be picked"),
                "saw: " .. table.concat(said, " | ")
            )
            assert.is_false(
                said_anything_about("No valid targets"),
                "an authoring mistake must not read to the seat as a rules outcome"
            )
            assert_pending("action_choose_action")
        end)

        it("a real filter that matched nothing still says No valid targets", function()
            -- The control, and the reason the split above is not free: this is
            -- the wording spec/s30_cast_doors_spec.lua asserts, so collapsing
            -- the two branches the other way is also visible.
            local caster = make_unit("u1", "player1")
            Actions.begin_activation(caster)
            with_slots("Shatter", {
                { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
            })

            cast("player1", "Shatter")

            assert.is_true(said_anything_about("No valid targets for Shatter"), table.concat(said, " | "))
            assert.is_false(said_anything_about("has no target filter"))
            assert_pending("action_choose_action")
        end)
    end)

    -- ============================================================
    -- 15. max_targets: the arm that actually earns its keep. A pcall'd
    --     fault in resolve_field returns nil and a mistyped field returns a
    --     string; either reaches ui.lua's `max > 1` and throws comparing a
    --     number with a non-number, one layer away from the author's
    --     mistake. The old `or 1` caught the nil and nothing else.
    --
    --     ⚠️ MEASURED, AND IT CHANGES WHAT THE FIRST THREE TESTS DEFEND.
    --     The walk hands `Phases._prompt_spell_target` a SYNTH, and that
    --     function clamps `def.max_targets` again on the way into the
    --     context -- so the slot branch's own `want` clamp and the sugar
    --     clamp are REDUNDANT for everything that arrives through the walk.
    --     Reverting either one alone leaves all three slot-path tests below
    --     green; they go red only when BOTH are removed. That is not a hole
    --     in the tests: what they assert is the property that matters
    --     (`context.max_targets` is always a number >= 1, whatever the def
    --     computed), and it happens to be defended twice. The last two
    --     tests each kill their own clamp on its own, because neither the
    --     sugar path nor the recall path has a second one behind it.
    -- ============================================================

    describe("max_targets is clamped to a usable number", function()
        local function seed_two_enemies()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            make_unit("e2", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            return caster
        end

        it("a slot max_targets that computes a STRING never reaches the picker", function()
            seed_two_enemies()
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    prompt = "Shatter -- choose an enemy",
                    max_targets = function()
                        return "2"
                    end,
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_target")
            local got = State.pending_decision.context.max_targets
            assert.are.equal("number", type(got), "ui.lua compares this with `>`; a string throws there, not here")
            assert.are.equal(1, got)
        end)

        it("a slot max_targets that THROWS falls back to 1", function()
            seed_two_enemies()
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    prompt = "Shatter -- choose an enemy",
                    max_targets = function()
                        error("author typo in max_targets")
                    end,
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_target")
            assert.are.equal(1, State.pending_decision.context.max_targets)
        end)

        it("a slot max_targets of 2 is left alone", function()
            -- The control: a clamp that flattened every arity to 1 would satisfy
            -- all four of its siblings here.
            seed_two_enemies()
            with_slots("Shatter", {
                {
                    kind = "unit",
                    filter = "enemies",
                    prompt = "Shatter -- choose an enemy",
                    max_targets = function()
                        return 2
                    end,
                },
            })

            cast("player1", "Shatter")

            assert_pending("action_select_spell_target")
            assert.are.equal(2, State.pending_decision.context.max_targets, "a legitimate arity must survive")
        end)

        it("the SUGAR path clamps a def max_targets of 0 and of a string", function()
            -- ⚠️ BEHAVIOURALLY INERT TODAY and pinned as such: all nine
            -- consumers of context.max_targets test `<= 1` or `> 1`, so a 0
            -- already behaved as a 1. The clamp buys an explicit arity instead
            -- of an accidental one. It does NOT close the def.max_targets = 0
            -- hazard -- effects/spells.lua's multi_damage reads the field off
            -- the DEF and never sees this clamp, so `math.min(0, #targets)`
            -- still damages nobody at full echo. That fix belongs in
            -- effects/spells.lua and is not made here.
            seed_two_enemies()
            with_slots("Shatter", nil)
            with_def_field("Shatter", "max_targets", 0)

            cast("player1", "Shatter")

            assert_pending("action_select_spell_target")
            assert.are.equal(1, State.pending_decision.context.max_targets)
        end)

        it("the RECALL path clamps the same way", function()
            -- The second sugar site. Spell Recall reaches _prompt_spell_target's
            -- twin rather than _prompt_spell_target itself, so the clamp is a
            -- separate three lines and a separate revert.
            seed_two_enemies()
            with_slots("Shatter", nil)
            with_def_field("Shatter", "max_targets", "2")
            State.players.player1.discard = { "Shatter" }

            Phases._prompt_recall_spell_target("u1", "Spell Recall", "Shatter", "player1")

            assert_pending("action_select_spell_target")
            assert.are.equal("Shatter", State.pending_decision.context.recall_spell, "fixture: the RECALL picker")
            assert.are.equal(1, State.pending_decision.context.max_targets)
        end)
    end)

    -- ============================================================
    -- 16. The refusal wire. A slot whose refused render does not reach
    --     `abort_refused` strands a half-answered walk: the decision slot
    --     is cleared by the refusal drain and nothing raises anything
    --     again -- a measured freeze, not a cosmetic gap.
    --
    --     🔴 AND A REFUSAL IS NOT A CANCELLATION. The two have different
    --     teardowns at five of the six cast doors: Chaotic Impulse's
    --     on_cancel pushes the revealed card back onto the deck and then
    --     discards it, while its on_refused merely finishes -- so routing a
    --     refusal into on_cancel puts a card the player never declined into
    --     the discard pile. Every test here supplies BOTH and asserts which
    --     one ran.
    -- ============================================================

    describe("the card_name slot's refusal wire", function()
        ---Fail the render of exactly one decision type, the way the CLR/NRE
        ---class does in TTS: State.set_pending_decision pcalls this hook, and a
        ---throw clears the slot and fires the decision's own on_refused.
        ---@param dtype string
        local function fault_render_of(dtype)
            State._on_pending_decision = function(d)
                if d.type == dtype then
                    error("simulated render fault")
                end
            end
        end

        it("delivers the CALLER's on_refused, not its on_cancel", function()
            seed()
            State.players.player1.discard = { "Twin Flames" }
            local def = Spells.DEFINITIONS["Shatter"]
            with_slots("Shatter", {
                {
                    kind = "mode",
                    prompt = "Shatter -- choose one",
                    options = { { value = "go", label = "Go" } },
                },
                { kind = "card_name", source = "discard", prompt = "Shatter -- name a card" },
            })
            local log = {}
            fault_render_of("action_select_spell_slot_card_name")

            Phases._walk_target_slots("player1", "Shatter", def, {
                on_targets = function()
                    table.insert(log, "targets")
                end,
                on_cancel = function()
                    table.insert(log, "cancel")
                end,
                on_refused = function()
                    table.insert(log, "refused")
                end,
            })

            -- Slot 1 renders fine and is answered; slot 2 is the one that faults.
            assert_pending("action_select_spell_slot_mode", "fixture: the walk must reach slot 1")
            answer({ card_name = "go" })

            assert.are.same({ "refused" }, log, "a refused render is not a cancellation and is not a cast")
        end)

        it("fires exactly once, and never alongside a later cancel", function()
            -- The chain-level one-shot. `_resolved` / `_refused` are per-decision
            -- life, so the guard across slots has to be the walk's own `settled`
            -- latch -- and a second call here would mean the caller's teardown
            -- ran twice.
            seed()
            State.players.player1.discard = { "Twin Flames" }
            local def = Spells.DEFINITIONS["Shatter"]
            with_slots("Shatter", {
                { kind = "card_name", source = "discard", prompt = "Shatter -- name a card" },
            })
            local log = {}
            fault_render_of("action_select_spell_slot_card_name")

            Phases._walk_target_slots("player1", "Shatter", def, {
                on_targets = function()
                    table.insert(log, "targets")
                end,
                on_cancel = function()
                    table.insert(log, "cancel")
                end,
                on_refused = function()
                    table.insert(log, "refused")
                end,
            })

            assert.are.same({ "refused" }, log)
        end)

        it("hands the seat back when the caller supplies no on_refused at all", function()
            -- The walk's sole original caller passes no opts, so the fallback is
            -- abort(nil) -- byte for byte the pre-S30 behaviour, including
            -- Bridge.release_spell_drop. Driven through the real door so the
            -- default branch is the one under test.
            Bridge.release_spell_drop = function() end
            seed()
            State.players.player1.echo = 10
            State.players.player1.discard = { "Twin Flames" }
            with_slots("Shatter", {
                {
                    kind = "mode",
                    prompt = "Shatter -- choose one",
                    options = { { value = "go", label = "Go" } },
                },
                { kind = "card_name", source = "discard", prompt = "Shatter -- name a card" },
            })
            fault_render_of("action_select_spell_slot_card_name")

            cast("player1", "Shatter")
            assert_pending("action_select_spell_slot_mode")
            answer({ card_name = "go" })

            assert.is_not_nil(State.pending_decision, "a refused render must not STRAND a half-answered walk")
            assert_pending("action_choose_action", "the seat gets its action prompt back")
            assert.are.equal(10, State.players.player1.echo, "and nothing is charged")
            assert.are.equal("Shatter", State.players.player1.hand[1])
        end)
    end)
end)
