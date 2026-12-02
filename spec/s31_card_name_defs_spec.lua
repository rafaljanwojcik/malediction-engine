-- S31 Stage B: the CARD_NAME WAVE -- the four defs the new slot kind unlocks.
--
-- WHAT IS UNDER TEST. Not the walk. `spec/s31_card_name_slot_spec.lua` owns
-- `Phases._walk_target_slots` and proves the MECHANISM over a probe def whose
-- slots it writes itself. This file owns the four SHIPPED defs that the
-- mechanism exists for: Convoke, Death Undone, Decree of Valcaris and Barter.
-- Each already has a resolver that reads a card NAME out of its positional
-- `targets` array -- three of them since Phase 2E/2F -- and until Stage A there
-- was no slot kind that could put one there, so no seat could ever supply it.
--
-- WHAT THAT MEANS FOR TODAY'S RED. None of the four carries `target_slots` or
-- `target_filter`, so `Phases._action_spell` falls past BOTH branches and calls
-- `Spells.play_spell` with no targets at all. The cast succeeds, the echo is
-- spent, the resolver's own `if not targets[1] then return end` fires, the card
-- goes to the discard and the seat is handed back to `action_choose_action`.
-- Every failure below should therefore read "expected a picker, saw
-- action_choose_action" (or "no pending decision"), never a nil index inside
-- this harness.
--
-- WHY THE OPTION LIST IS ASSERTED AND NOT MERELY THE PROMPT. A `card_filter`
-- that silently does nothing still opens a picker; a pile read from the wrong
-- seat still opens a picker; a de-dup that never ran still opens a picker. So
-- every enumeration test asserts the EXACT set offered, extras included, and
-- every fixture deliberately holds a card the filter MUST drop -- chosen so
-- that each half of a compound filter is fenced separately. Convoke's pile, for
-- instance, holds "Scout's Boots" and "Twin Flames" (both rank BASIC, neither a
-- unit) alongside "Akhenzan Shieldmage" (a unit, but ELITE): a filter that
-- checked only the rank offers the first two, one that checked only the
-- card_type offers the third.
--
-- WHY THE FLATTENED ARRAY IS ASSERTED SEPARATELY. Three of these defs read more
-- than one answer, positionally. A resolver handed slot 2's answer at index 1
-- fails SILENTLY -- Decree's `if not ally_id or not replacement_card` and
-- Barter's `if not item_name` both just return, at full echo, with nothing
-- printed. Echo and health assertions cannot see that; `capture_casts` can.
--
-- FIXTURES ARE REAL CARD_DB ROWS THROUGHOUT. `card_filter` is handed the
-- CARD_DB row, and every rank/card_type decision below is the real one, so an
-- invented fixture would test the filter against itself. Cross-checked against
-- lua/cards.lua: "Arcane Sentinel"/"Cabra Mauler"/"Deadeye Archer"/"Citadel
-- Crossbowman" are basic units, "Akhenzan Shieldmage" is an elite unit,
-- "Rogarth, the Breaker" is a unit with NO rank at all, "Sigrith Andravos" is a
-- legendary seeker, "Scout's Boots"/"Great Shield"/"Goredrinker Axe"/"Amulet of
-- Vigor" are basic attachments, "Feral Gauntlets" is an elite attachment,
-- "Guardian's Aegis"/"Reaper's Edge" are relics, and "Twin Flames" is a basic
-- channel.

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

describe("S31 Stage B -- the four card_name defs", function()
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
            attachments = opts.attachments or {},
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

    ---Answer the decision currently on screen, the way a seat click would.
    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---Assert what is on screen. The is_not_nil half matters: with no
    ---`target_slots` on the def the cast resolves straight through and the seat
    ---may be sitting on no decision at all under `capture_casts`, so a bare
    ---`.type` read would report a nil index in this harness instead of naming
    ---the picker that never opened.
    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---Cast a spell the way a seat does: the card is in hand, and the cast goes
    ---through Phases._action_spell with NO targets -- the real door, and the one
    ---the drag path lands on (main.lua's spell drop resolves
    ---`{action = "spell", card_name = ...}`, which phases.lua dispatches here).
    ---@param pk string
    ---@param card_name string
    ---@param also_in_hand? string[] extra cards the hand holds
    local function cast(pk, card_name, also_in_hand)
        local hand = { card_name }
        for _, name in ipairs(also_in_hand or {}) do
            table.insert(hand, name)
        end
        State.players[pk].hand = hand
        Phases._action_spell(pk, card_name, nil)
    end

    ---Record every cast instead of resolving it. Used wherever the assertion is
    ---about the FLATTENED answers array the walk composes -- which is otherwise
    ---observable only through whatever the resolver happens to do with it, and
    ---three of these four resolvers do NOTHING AT ALL when an answer lands at
    ---the wrong index. `Spells` is snapshot/restored by _tts_mock, so this
    ---cannot leak.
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

    ---The unit ids the PAINTED picker offers, as a set. Read off
    ---context.valid_targets, which is `_prompt_spell_target`'s own recompute --
    ---not the walk's internal copy.
    ---@return table<string, boolean>
    local function painted()
        local offered = {}
        for _, entry in ipairs(((State.pending_decision or {}).context or {}).valid_targets or {}) do
            offered[entry.unit_id] = true
        end
        return offered
    end

    ---Assert the EXACT set of unit ids painted.
    ---@param expected string[]
    ---@param msg? string
    local function assert_candidates(expected, msg)
        local prefix = (msg or "candidate list") .. " -- "
        assert.is_not_nil(State.pending_decision, prefix .. "no decision is pending")
        local offered = painted()
        local want = {}
        local n = 0
        for _, uid in ipairs(expected) do
            want[uid] = true
            assert.is_true(offered[uid] == true, prefix .. "missing candidate: " .. uid)
        end
        for uid in pairs(offered) do
            n = n + 1
            assert.is_true(want[uid] == true, prefix .. "unexpected candidate painted: " .. tostring(uid))
        end
        assert.are.equal(#expected, n, prefix .. "wrong number of candidates")
    end

    ---The declared slot list, asserted to exist. Every describe below opens with
    ---this because the shape of the failure matters: a def with no slot spec at
    ---all fails HERE, by name, instead of ten lines later as "expected a picker,
    ---saw action_choose_action" in a test that was really about a filter.
    ---@param spell string
    ---@return table[]
    local function slots_of(spell)
        local def = Spells.DEFINITIONS[spell]
        assert.is_not_nil(def, "no such spell definition: " .. tostring(spell))
        assert.is_table(
            def.target_slots,
            spell
                .. " must declare target_slots -- without one no seat can ever supply the card name its resolver reads"
        )
        return def.target_slots
    end

    ---The ordered `kind` of each declared slot. Asserted rather than the whole
    ---slot table: the KINDS and their ORDER are what fix the positional indices
    ---the resolver reads, and nothing else about a slot's authoring is a
    ---contract this file may pin.
    ---@param spell string
    ---@return string[]
    local function slot_kinds(spell)
        local out = {}
        for _, slot in ipairs(slots_of(spell)) do
            table.insert(out, tostring(slot.kind))
        end
        return out
    end

    ---Every place a card name can be, as a list of location strings.
    ---
    ---🔴 THE INSTRUMENT FOR "DESTROYED". A card that is in no pile and on no
    ---unit asserts as nothing -- `count_in(deck, x) == 0` is equally true of a
    ---card that was equipped and of one that left the game -- so the only way
    ---to catch it is to enumerate every place it could be and require the total
    ---to be right.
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

    ---How many times a name appears in a list.
    ---@param list string[]
    ---@param name string
    ---@return number
    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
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

    -- ============================================================
    -- 1. CONVOKE -- one card_name slot over the caster's own DECK.
    --
    --    Resolver (effects/spells.lua, `convoke`): targets[1] is a card
    --    name; it refuses anything whose CARD_DB row is not a unit or a
    --    seeker, refuses anything whose rank is not "basic", then pulls
    --    that name out of the deck into the hand and shuffles.
    -- ============================================================

    describe("Convoke", function()
        ---Caster plus one enemy, activated.
        local function seed()
            local caster = make_unit("u1", "player1", { card_name = "Citadel Crossbowman" })
            make_unit("e1", "player2", { card_name = "Cabra Mauler", health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            return caster
        end

        it("declares exactly one card_name slot", function()
            assert.are.same({ "card_name" }, slot_kinds("Convoke"))
        end)

        it("opens a card-name picker over the deck instead of resolving to nothing", function()
            seed()
            State.players.player1.deck = { "Cabra Mauler" }

            cast("player1", "Convoke")

            assert.is_false(
                said_anything_about("Unsupported target slot kind"),
                "card_name must be the IMPLEMENTED kind Stage A added"
            )
            assert_pending("action_select_spell_slot_card_name", "Convoke must raise a card-name picker")
        end)

        it("offers exactly the BASIC UNITS in the caster's own deck", function()
            -- Each excluded card fences a different half of the filter:
            --   Akhenzan Shieldmage -- a unit, but ELITE (rank half)
            --   Sigrith Andravos    -- a seeker, but LEGENDARY (rank half, on
            --                          the seeker arm the resolver also allows)
            --   Scout's Boots       -- rank BASIC, but an attachment (type half)
            --   Twin Flames         -- rank BASIC, but a channel (type half)
            -- A filter that checked only the rank offers the last two; one that
            -- checked only the card_type offers the first two.
            seed()
            State.players.player1.deck = {
                "Arcane Sentinel",
                "Cabra Mauler",
                "Akhenzan Shieldmage",
                "Sigrith Andravos",
                "Scout's Boots",
                "Twin Flames",
            }
            -- Seeded so a slot that quietly read the wrong seat's deck produces
            -- a plausible NON-EMPTY picker rather than an empty one.
            State.players.player2.deck = { "Deadeye Archer" }
            State.players.player1.discard = { "Citadel Crossbowman" }

            cast("player1", "Convoke")

            assert_pending("action_select_spell_slot_card_name")
            assert.are.equal(
                "player1",
                State.pending_decision.player_key,
                "your own deck is a hidden pile -- only you may be shown it"
            )
            assert_options({ "Arcane Sentinel", "Cabra Mauler" }, "Convoke deck enumeration")
        end)

        it("keeps the SEEKER arm reachable, and the resolver agrees with it", function()
            -- 🔴 THE ARM THE FIXTURE ABOVE ONLY LOOKS LIKE IT FENCES. Sigrith
            -- Andravos is excluded by the RANK half, not the type half: every
            -- seeker row in CARD_DB ships `rank = "legendary"` (10 rows,
            -- measured), so against real cards `(unit or seeker) and basic` and
            -- `unit and basic` are indistinguishable -- dropping `and
            -- card.card_type ~= "seeker"` from the filter left the whole suite
            -- green.
            --
            -- So the arm gets a witness that cannot exist in cards.lua today: a
            -- basic-ranked seeker row, injected the way the door-7 spec injects
            -- its champion channel (and restored by _tts_mock). The card_filter
            -- MIRRORS `_resolvers["convoke"]`, whose own test is `(card_type ==
            -- "unit" or card_type == "seeker") and rank == "basic"` -- so this
            -- drives the whole cast rather than just reading the picker: a
            -- filter that offered a name the resolver then refused would tutor
            -- nothing at full echo, which is the drift the mirror exists to
            -- prevent.
            CARD_DB["Basic Seeker NB"] = {
                ability_text = "A basic-rank seeker, which no shipped row is, so the seeker arm has a witness.",
                card_type = "seeker",
                name = "Basic Seeker NB",
                rank = "basic",
            }
            seed()
            State.players.player1.deck = { "Basic Seeker NB", "Sigrith Andravos", "Akhenzan Shieldmage" }

            cast("player1", "Convoke")

            assert_pending("action_select_spell_slot_card_name")
            assert_options(
                { "Basic Seeker NB" },
                "the seeker arm is what admits it; the rank half is what drops Sigrith"
            )
            answer({ card_name = "Basic Seeker NB" })

            assert.are.equal(
                1,
                count_in(State.players.player1.hand, "Basic Seeker NB"),
                "and the resolver must accept the same shape the picker painted"
            )
            assert.are.equal(0, count_in(State.players.player1.deck, "Basic Seeker NB"), "it leaves the deck")
        end)

        it("offers a duplicated name exactly once", function()
            -- A 30-card deck legally holds three copies. Three identical buttons
            -- is not a choice, and on the paginating panel it costs a page.
            seed()
            State.players.player1.deck = { "Cabra Mauler", "Cabra Mauler", "Cabra Mauler", "Arcane Sentinel" }

            cast("player1", "Convoke")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Cabra Mauler", "Arcane Sentinel" }, "de-duplicated deck")
        end)

        it("aborts on a deck with no basic unit, charges nothing and leaves the card in hand", function()
            -- 🔴 THE DECK IS NOT EMPTY, deliberately. An empty deck would make
            -- this pass for a def that enumerated the pile and never filtered
            -- it. Every card here is present and every card here is illegal, so
            -- only a running card_filter produces the abort.
            seed()
            State.players.player1.echo = 10
            State.players.player1.deck = { "Akhenzan Shieldmage", "Twin Flames", "Scout's Boots" }

            cast("player1", "Convoke")

            assert.is_false(
                said_anything_about("Unsupported target slot kind"),
                "the abort must come from the FILTER, not from card_name being unimplemented"
            )
            assert.are.equal(10, State.players.player1.echo, "an aborted walk must charge nothing")
            assert.are.equal("Convoke", State.players.player1.hand[1], "and must leave the card in hand")
            assert.are.equal(3, #State.players.player1.deck, "and must not touch the deck")
            assert_pending("action_choose_action", "the seat must be handed back, not stranded")
        end)

        it("the picked name lands at targets[1], where the resolver reads it", function()
            capture_casts()
            seed()
            State.players.player1.deck = { "Cabra Mauler", "Twin Flames" }

            cast("player1", "Convoke")
            assert_pending("action_select_spell_slot_card_name")
            answer({ card_name = "Cabra Mauler" })

            assert.are.equal(1, #casts, "the walk must cast once the only slot resolves")
            assert.are.equal("Convoke", casts[1].card_name)
            assert.are.equal(1, #casts[1].targets, "one slot, one answer")
            assert.are.equal("Cabra Mauler", casts[1].targets[1])
        end)

        it("end to end: the named unit moves deck -> hand and the spell is paid for", function()
            -- The half `capture_casts` cannot see: that the answer the walk
            -- composes is one the RESOLVER accepts. A name that reached
            -- targets[1] but failed the resolver's own card_type/rank re-check
            -- would spend 2 echo and do nothing, and every assertion above
            -- would still be green.
            seed()
            State.players.player1.deck = { "Cabra Mauler", "Twin Flames" }

            cast("player1", "Convoke")
            assert_pending("action_select_spell_slot_card_name")
            answer({ card_name = "Cabra Mauler" })

            assert.are.equal(28, State.players.player1.echo, "Convoke costs 2 -- an abort would leave 30")
            assert.are.equal(0, count_in(State.players.player1.deck, "Cabra Mauler"), "pulled out of the deck")
            assert.are.equal(1, count_in(State.players.player1.hand, "Cabra Mauler"), "and into the hand")
            assert.are.equal(0, count_in(State.players.player1.hand, "Convoke"), "the spell itself leaves the hand")
        end)
    end)

    -- ============================================================
    -- 2. DEATH UNDONE -- one card_name slot over the caster's own
    --    DISCARD, filtered against what died THIS ACTIVATION.
    --
    --    Resolver (effects/spells_swift.lua, `return_defeated`):
    --    targets[1] is a card name; it walks
    --    State.current_activation.defeated_allies for a record whose
    --    `card_name` matches AND whose `owner` is the caster, then moves
    --    that name from the caster's discard to their hand.
    --
    --    ⚠️ THIS ONE IS A SWIFT. It reaches the walk because
    --    `Phases._action_spell` is kind-agnostic, and it is CASTABLE
    --    proactively because its window is `any_time` -- the one entry in
    --    `_PROACTIVE_WINDOWS`, so `SpellsSwift.is_reaction_only` answers
    --    false for it. Pinned below rather than assumed.
    -- ============================================================

    describe("Death Undone", function()
        ---Caster plus one enemy, activated, with a defeat log already written.
        local function seed()
            local caster = make_unit("u1", "player1", { card_name = "Citadel Crossbowman" })
            make_unit("e1", "player2", { card_name = "Cabra Mauler", health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            return caster
        end

        it("declares exactly one card_name slot", function()
            assert.are.same({ "card_name" }, slot_kinds("Death Undone"))
        end)

        it("is proactive, so the cast door is reachable at all", function()
            -- A control, and the precondition every test below rests on: a
            -- reaction-only swift has nothing to react to when a seat plays it
            -- on its own turn, and `_PROACTIVE_WINDOWS = { any_time = true }` is
            -- the whole allow-list. If this ever goes red, the slot spec is not
            -- the thing that broke.
            assert.is_false(
                SpellsSwift.is_reaction_only("Death Undone"),
                "Death Undone's timing.window is any_time, which is not a reaction window"
            )
            seed()
            State.current_activation.defeated_allies = {
                { unit_id = "d1", card_name = "Cabra Mauler", owner = "player1" },
            }
            State.players.player1.discard = { "Cabra Mauler" }

            cast("player1", "Death Undone")

            assert_pending("action_select_spell_slot_card_name", "a swift walks its slots through the same door")
        end)

        it("offers only allies of the CASTER defeated this activation, from the caster's discard", function()
            -- Three cards in the discard, one legal answer, and each rejection
            -- fences a different clause of the resolver's own check:
            --   Deadeye Archer -- IS in the defeat log, but `owner` is the other
            --                     seat (the `da.owner == pk` clause)
            --   Twin Flames    -- in the discard, never defeated at all (the
            --                     `da.card_name == card_name` clause)
            -- A mirror match makes the first entirely realistic.
            seed()
            State.current_activation.defeated_allies = {
                { unit_id = "d1", card_name = "Cabra Mauler", owner = "player1" },
                { unit_id = "d2", card_name = "Deadeye Archer", owner = "player2" },
            }
            State.players.player1.discard = { "Cabra Mauler", "Deadeye Archer", "Twin Flames" }
            -- A plausible non-empty wrong answer if the pile were read from the
            -- other seat.
            State.players.player2.discard = { "Deadeye Archer" }

            cast("player1", "Death Undone")

            assert_pending("action_select_spell_slot_card_name")
            assert.are.equal("player1", State.pending_decision.player_key, "the caster names the card")
            assert_options({ "Cabra Mauler" }, "Death Undone discard enumeration")
        end)

        it("offers a duplicated name exactly once", function()
            seed()
            State.current_activation.defeated_allies = {
                { unit_id = "d1", card_name = "Cabra Mauler", owner = "player1" },
                { unit_id = "d2", card_name = "Cabra Mauler", owner = "player1" },
            }
            State.players.player1.discard = { "Cabra Mauler", "Cabra Mauler", "Twin Flames" }

            cast("player1", "Death Undone")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Cabra Mauler" }, "two copies died, one button")
        end)

        it("aborts when nothing of yours died this activation, charging nothing", function()
            -- The discard is FULL and every card in it is a unit -- so a slot
            -- that enumerated the pile without consulting the defeat log opens a
            -- three-button picker here.
            seed()
            State.players.player1.echo = 10
            State.current_activation.defeated_allies = {}
            State.players.player1.discard = { "Cabra Mauler", "Deadeye Archer", "Arcane Sentinel" }

            cast("player1", "Death Undone")

            assert.are.equal(10, State.players.player1.echo, "an aborted walk must charge nothing")
            assert.are.equal("Death Undone", State.players.player1.hand[1], "and must leave the card in hand")
            assert.are.equal(3, #State.players.player1.discard, "and must not touch the discard")
            assert_pending("action_choose_action")
        end)

        it("end to end: the named ally moves discard -> hand", function()
            seed()
            State.current_activation.defeated_allies = {
                { unit_id = "d1", card_name = "Cabra Mauler", owner = "player1" },
            }
            State.players.player1.discard = { "Cabra Mauler", "Twin Flames" }

            cast("player1", "Death Undone")
            assert_pending("action_select_spell_slot_card_name")
            answer({ card_name = "Cabra Mauler" })

            assert.are.equal(28, State.players.player1.echo, "Death Undone costs 2 -- an abort would leave 30")
            assert.are.equal(1, count_in(State.players.player1.hand, "Cabra Mauler"), "returned to hand")
            assert.are.equal(0, count_in(State.players.player1.discard, "Cabra Mauler"), "and out of the discard")
            assert.are.equal(
                1,
                count_in(State.players.player1.discard, "Death Undone"),
                "the swift itself lands in the discard"
            )
        end)
    end)

    -- ============================================================
    -- 3. DECREE OF VALCARIS -- a unit slot, then a card_name slot over
    --    the caster's own HAND whose filter is a FUNCTION of the unit the
    --    first slot named.
    --
    --    Resolver (effects/spells.lua, `decree_of_valcaris`): targets[1]
    --    is an owned non-Seeker ally that goes back to hand; targets[2] is
    --    a card name in the caster's hand whose rank is <= that ally's,
    --    deployed free onto the vacated position with the ally's kit.
    -- ============================================================

    describe("Decree of Valcaris", function()
        ---Caster (a SEEKER, so `card_type_exclude` has something real to
        ---exclude), two owned allies of different rank, one enemy.
        local function seed()
            local caster = make_unit("u1", "player1", { card_name = "Sigrith Andravos" })
            make_unit("a1", "player1", { card_name = "Arcane Sentinel" })
            make_unit("a2", "player1", { card_name = "Akhenzan Shieldmage" })
            make_unit("e1", "player2", { card_name = "Cabra Mauler", health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            return caster
        end

        ---The hand a Decree cast starts from. "Decree of Valcaris" itself is
        ---supplied by `cast`; these are the four cards beside it.
        local function hand_extras()
            return { "Arcane Sentinel", "Akhenzan Shieldmage", "Scout's Boots" }
        end

        it("declares a unit slot and then a card_name slot, in that order", function()
            -- The ORDER is the contract: the resolver reads the unit id at
            -- targets[1] and the card name at targets[2], and swapping them
            -- makes both of its lookups miss and the spell do nothing at 6 echo.
            assert.are.same({ "unit", "card_name" }, slot_kinds("Decree of Valcaris"))
        end)

        it("slot 1 offers the caster's own NON-SEEKER units and nobody else", function()
            seed()

            cast("player1", "Decree of Valcaris", hand_extras())

            assert_pending("action_select_spell_target", "Decree must open a unit picker first")
            assert_candidates({ "a1", "a2" }, "Decree ally slot")
            -- Spelled out because both exclusions are load-bearing and they fail
            -- for different reasons: u1 is owned but a Seeker, e1 is neither.
            assert.is_nil(painted()["u1"], "the Seeker is excluded by card_type_exclude, not by ownership")
            assert.is_nil(painted()["e1"], "and an enemy is excluded by the owned_allies filter")
        end)

        it("slot 2 offers hand UNITS of rank <= the named ally, and never the Decree itself", function()
            -- 🔴 THE TRAP EVERY HAND-SOURCED SLOT SHARES. The spell being cast
            -- is STILL IN THE LOGICAL HAND while the walk runs -- nothing
            -- removes it until the resolution tail -- so a hand enumeration sees
            -- it. And the rank clause alone does NOT save you: "Decree of
            -- Valcaris" has NO rank in CARD_DB, and the resolver's own
            -- `rank_order[...] or 1` scores an absent rank as BASIC. It is the
            -- card_type half of the filter that excludes it, and nothing else.
            seed()

            cast("player1", "Decree of Valcaris", hand_extras())
            assert_pending("action_select_spell_target")
            answer({ target_id = "a1" }) -- Arcane Sentinel: BASIC

            assert_pending("action_select_spell_slot_card_name", "the ally pick must advance to the replacement pick")
            assert.are.equal("player1", State.pending_decision.player_key, "your own hand is yours alone to be shown")
            assert_options({ "Arcane Sentinel" }, "replacements for a BASIC ally")
        end)

        it("slot 2 widens when the named ally is higher rank", function()
            -- The control that stops the previous test being satisfied by a
            -- filter hard-coded to "basic". Same hand, different ally, larger
            -- list -- so the filter must actually be reading answers[1].
            seed()

            cast("player1", "Decree of Valcaris", hand_extras())
            assert_pending("action_select_spell_target")
            answer({ target_id = "a2" }) -- Akhenzan Shieldmage: ELITE

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Arcane Sentinel", "Akhenzan Shieldmage" }, "replacements for an ELITE ally")
        end)

        it("never offers a SEEKER in hand as a replacement", function()
            -- ⚠️ AND THE RANK CLAUSE CANNOT DO THIS ONE EITHER. The resolver's
            -- `rank_order = { basic = 1, elite = 2, champion = 3, seeker = 4 }`
            -- is keyed on rank strings CARD_DB DOES NOT USE: every seeker row
            -- ships `rank = "legendary"`, so `rank_order[...] or 1` scores a
            -- Seeker as BASIC and its rank gate waves one through as a
            -- replacement for a basic ally. It is the card_type half of the
            -- filter -- the same half that excludes the Decree itself -- that
            -- has to stop it, and a filter written only against the rank table
            -- passes every other test in this describe.
            seed()

            cast("player1", "Decree of Valcaris", { "Thundersteps", "Arcane Sentinel" })
            assert_pending("action_select_spell_target")
            answer({ target_id = "a1" })

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Arcane Sentinel" }, "a Seeker is never a legal replacement")
        end)

        it("scores a UNIQUE unit card the way the resolver does", function()
            -- ⚠️ AN AGREEMENT TEST, NOT A RULES CLAIM. A card_filter that
            -- ranks differently from the resolver makes the PICKER narrower or
            -- wider than the RULE: either the seat is refused a replacement the
            -- engine would have accepted, or it is offered one the engine then
            -- silently refuses at 6 echo. This pins the two together.
            --
            -- 🔴 S35 F10 CORRECTED THIS TEST'S PREMISE, WHICH WAS FALSE, AND
            -- WITH IT THE VALUE IT PINNED. It read: "CARD_DB ships twelve unit
            -- cards with `rank = nil` ('Rogarth, the Breaker' among them)".
            -- Measured against cards.lua on 2026-09-06: Rogarth is
            -- `rank = "unique"`, and there are ZERO unranked unit rows -- all 66
            -- units carry a rank, and the only 15 rankless rows in CARD_DB are
            -- relics, which this filter's card_type half excludes anyway. What
            -- the test was really exercising was a rank the OLD rank table did
            -- not KNOW: `{ basic, elite, champion, seeker }` had no `unique`
            -- key, so the `or 1` tail scored a unique unit as BASIC -- on both
            -- sides, which is why they agreed. Both now read Config.RANK_ORDER,
            -- where unique is 3, so a BASIC ally may not take one and an ELITE
            -- ally may not either. Still agreeing; agreeing on the right answer.
            seed()

            cast("player1", "Decree of Valcaris", { "Rogarth, the Breaker", "Arcane Sentinel" })
            assert_pending("action_select_spell_target")
            answer({ target_id = "a1" }) -- BASIC ally

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Arcane Sentinel" }, "a UNIQUE replacement outranks a basic ally on BOTH sides")
        end)

        it("does not offer a unique replacement to an ELITE ally either", function()
            -- The control for the test above: `unique` (3) outranks `elite` (2)
            -- as well, so widening the ally's rank does not widen the offer.
            -- Under the pre-S35 table this pair scored 1 vs 2 and Rogarth was
            -- offered.
            seed()

            cast("player1", "Decree of Valcaris", { "Rogarth, the Breaker", "Arcane Sentinel" })
            assert_pending("action_select_spell_target")
            answer({ target_id = "a2" }) -- Akhenzan Shieldmage: ELITE

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Arcane Sentinel" }, "elite < unique, so Rogarth stays out")
        end)

        it("composes the unit id at targets[1] and the card name at targets[2]", function()
            capture_casts()
            seed()

            cast("player1", "Decree of Valcaris", hand_extras())
            assert_pending("action_select_spell_target")
            answer({ target_id = "a1" })
            assert_pending("action_select_spell_slot_card_name")
            answer({ card_name = "Arcane Sentinel" })

            assert.are.equal(1, #casts, "the walk must cast once the last slot resolves")
            assert.are.equal(2, #casts[1].targets, "two slots, two answers")
            assert.are.equal("a1", casts[1].targets[1], "the UNIT ID first -- the resolver reads it as ally_id")
            assert.are.equal(
                "Arcane Sentinel",
                casts[1].targets[2],
                "the CARD NAME second -- read as replacement_card; reversed, both lookups miss silently"
            )
        end)

        it("aborts mid-walk with no legal replacement, and unwinds the ally it already had", function()
            -- The half that proves the walk does no engine work until the LAST
            -- slot resolves. Slot 1 has been answered; slot 2 has nothing to
            -- offer (the only other hand card is an ELITE unit and the ally is
            -- BASIC). The ally must still be on the board, the hand untouched
            -- and the 6 echo unspent -- Decree is the most expensive channel in
            -- the game and a half-applied one would be unrecoverable.
            seed()
            State.players.player1.echo = 10

            cast("player1", "Decree of Valcaris", { "Akhenzan Shieldmage" })
            assert_pending("action_select_spell_target")
            answer({ target_id = "a1" })

            assert.are.equal(10, State.players.player1.echo, "an aborted walk must charge nothing")
            assert.is_not_nil(State.units["a1"], "and must not have returned the ally it already collected")
            assert.are.equal(1, count_in(State.players.player1.hand, "Decree of Valcaris"), "card stays in hand")
            assert_pending("action_choose_action", "and the seat is handed back")
        end)
    end)

    -- ============================================================
    -- 4. BARTER -- S130 (item B): a card_name slot over the caster's own DECK,
    --    a RETURN slot ("none" or an item the caster owns in play), and an ally
    --    slot asked only when an item was returned.
    --
    -- 🔴 AMENDED IN S130 BY THE CARD TEXT AND THE FAQ, which outrank the S31
    --    owner ruling this block used to pin ("swap current one with the one
    --    from deck" -- an automatic return, and an equip onto a bearer with a
    --    free slot that returned nothing). The card: "Search your deck for an
    --    item and reveal it. You may return an item you own in play of the same
    --    rank or higher to your deck. If you do, play the revealed item without
    --    spending echo and equip it to any ally you own. Shuffle your deck."
    --    July 2026 FAQ p16: "If I do not return an item to my hand (either by
    --    not having items on the battlefield or by choosing not to), do I
    --    reshuffle the revealed item into my deck? A: Yes." The S31 ruling's
    --    other half -- cancellable before the item is named, "execute till end"
    --    after -- survives as `mandatory` on slots 2 and 3.
    -- ============================================================

    describe("Barter", function()
        ---Caster with an item of its own, one ally, one enemy. Amulet of Vigor,
        ---Goredrinker Axe and Great Shield are BASIC; Feral Gauntlets ELITE.
        ---@param ally_attachments string[]
        local function seed(ally_attachments)
            local caster = make_unit("u1", "player1", {
                card_name = "Citadel Crossbowman",
                attachments = { "Amulet of Vigor" },
            })
            make_unit("a1", "player1", {
                card_name = "Arcane Sentinel",
                attachments = ally_attachments or {},
            })
            make_unit("e1", "player2", {
                card_name = "Cabra Mauler",
                health = 10,
                max_health = 10,
                attachments = { "Great Shield" },
            })
            Actions.begin_activation(caster)
            return caster
        end

        it("declares card_name, mode (the return) and unit (the ally)", function()
            assert.are.same({ "card_name", "mode", "unit" }, slot_kinds("Barter"))
            local slots = slots_of("Barter")
            assert.is_not_true(slots[1].mandatory, "slot 1 is cancellable (S31 ruling, kept)")
            assert.is_true(slots[2].mandatory == true, "past the item, the cast runs to the end")
            assert.is_true(slots[3].optional == true, "the ally slot is skipped when nothing is returned")
        end)

        it("slot 1 offers exactly the ATTACHMENTS in the caster's deck, de-duplicated", function()
            seed()
            State.players.player1.deck = {
                "Goredrinker Axe",
                "Goredrinker Axe",
                "Feral Gauntlets",
                "Reaper's Edge",
                "Cabra Mauler",
                "Twin Flames",
            }
            State.players.player2.deck = { "Great Shield" }

            cast("player1", "Barter")

            assert_pending("action_select_spell_slot_card_name", "Barter must name the item first")
            assert.are.equal("player1", State.pending_decision.player_key)
            assert_options({ "Goredrinker Axe", "Feral Gauntlets" }, "Barter deck enumeration")
        end)

        it("aborts on a deck with no attachment, charging nothing", function()
            seed()
            State.players.player1.echo = 10
            State.players.player1.deck = { "Reaper's Edge", "Cabra Mauler", "Twin Flames" }

            cast("player1", "Barter")

            assert.are.equal(10, State.players.player1.echo, "an aborted walk must charge nothing")
            assert.are.equal("Barter", State.players.player1.hand[1], "and must leave the card in hand")
            assert.are.equal(3, #State.players.player1.deck, "and must not touch the deck")
            assert_pending("action_choose_action")
        end)

        it("CANCELS at slot 1 for free -- the card comes home and nothing is spent", function()
            seed()
            State.players.player1.echo = 10
            State.players.player1.deck = { "Goredrinker Axe", "Feral Gauntlets", "Twin Flames" }

            cast("player1", "Barter")
            assert_pending("action_select_spell_slot_card_name", "fixture: the walk must reach slot 1")
            answer("decline")

            assert.are.equal(10, State.players.player1.echo, "cancelling before the item is named charges nothing")
            assert.are.equal(1, count_in(State.players.player1.hand, "Barter"), "and leaves the card in hand")
            assert.are.equal(3, #State.players.player1.deck, "and takes nothing out of the deck")
            assert_pending("action_choose_action", "and hands the seat back")
        end)

        it("slot 2 offers 'none' and every owned non-relic item of the same rank or higher", function()
            -- "an item you own in play of the same rank or higher": the caster's
            -- own Amulet (basic) and the ally's Great Shield (elite) both qualify
            -- for a BASIC revealed item; the ally's RELIC does not ("item"), nor
            -- does the ENEMY's Great Shield ("you own").
            seed({ "Great Shield", "Guardian's Aegis" })
            State.players.player1.deck = { "Goredrinker Axe" }

            cast("player1", "Barter")
            answer({ card_name = "Goredrinker Axe" })

            assert_pending("action_select_spell_slot_mode", "the return is asked after the item")
            assert_options({ "none", "a1|Great Shield", "u1|Amulet of Vigor" }, "Barter return options")
            assert.is_true(State.pending_decision.context.mandatory == true)
        end)

        it("slot 2 drops a LOWER-rank item for an ELITE revealed item", function()
            seed({ "Oskarite Blade" }) -- ELITE
            State.players.player1.deck = { "Feral Gauntlets" }

            cast("player1", "Barter")
            answer({ card_name = "Feral Gauntlets" })

            assert_options({ "none", "a1|Oskarite Blade" }, "the BASIC Amulet is of a lower rank")
        end)

        it("'none' resolves at once: the revealed item stays in the deck, nothing moves", function()
            seed({ "Great Shield" })
            State.players.player1.deck = { "Goredrinker Axe", "Twin Flames" }

            cast("player1", "Barter")
            answer({ card_name = "Goredrinker Axe" })
            answer({ card_name = "none" })

            assert_pending("action_choose_action", "no ally is asked when nothing is returned")
            assert.are.equal(29, State.players.player1.echo, "Barter was cast (1 echo)")
            assert.are.same({ "player1.deck" }, where_is("Goredrinker Axe"), located("Goredrinker Axe"))
            assert.are.equal(1, count_in(State.units["a1"].attachments, "Great Shield"))
            assert.are.equal(1, count_in(State.units["u1"].attachments, "Amulet of Vigor"))
        end)

        it("a return from the CASTER equips ANOTHER ally; the caster's item goes to the deck", function()
            seed()
            State.players.player1.deck = { "Goredrinker Axe", "Twin Flames" }

            cast("player1", "Barter")
            answer({ card_name = "Goredrinker Axe" })
            answer({ card_name = "u1|Amulet of Vigor" })
            assert_pending("action_select_spell_target", "the ally is asked after a return")
            assert_candidates({ "u1", "a1" }, "both owned units have room once the Amulet is off")
            answer({ target_id = "a1" })

            assert_pending("action_choose_action")
            assert.are.same({ "equipped:a1" }, where_is("Goredrinker Axe"), located("Goredrinker Axe"))
            assert.are.same({ "player1.deck" }, where_is("Amulet of Vigor"), located("Amulet of Vigor"))
        end)

        it("the ally slot paints only bearers with room after the return", function()
            -- a1 holds Great Shield (full, one slot) and the return is the
            -- caster's Amulet: a1 has no room, the caster has.
            seed({ "Great Shield" })
            State.players.player1.deck = { "Goredrinker Axe" }

            cast("player1", "Barter")
            answer({ card_name = "Goredrinker Axe" })
            answer({ card_name = "u1|Amulet of Vigor" })

            assert_candidates({ "u1" }, "a1's slot is full; it returned nothing")
        end)

        it("composes { item, return, ally } at targets 1..3", function()
            capture_casts()
            seed({ "Feral Gauntlets" })
            State.players.player1.deck = { "Goredrinker Axe" }

            cast("player1", "Barter")
            answer({ card_name = "Goredrinker Axe" })
            answer({ card_name = "a1|Feral Gauntlets" })
            answer({ target_id = "a1" })

            assert.are.equal(1, #casts)
            assert.are.same({ "Goredrinker Axe", "a1|Feral Gauntlets", "a1" }, casts[1].targets)
        end)

        it("composes { item, 'none' } -- no ally entry -- on a decline of the return", function()
            capture_casts()
            seed({ "Feral Gauntlets" })
            State.players.player1.deck = { "Goredrinker Axe" }

            cast("player1", "Barter")
            answer({ card_name = "Goredrinker Axe" })
            answer({ card_name = "none" })

            assert.are.equal(1, #casts)
            assert.are.same({ "Goredrinker Axe", "none" }, casts[1].targets)
        end)

        it("the scripted door refuses an ENEMY's item as the return, moving nothing", function()
            seed()
            State.players.player1.hand = { "Barter" }
            State.players.player1.deck = { "Goredrinker Axe" }

            Spells.play_spell("player1", "Barter", { "Goredrinker Axe", "e1|Great Shield", "a1" })

            assert.is_true(said_anything_about("not an item you own"))
            assert.are.equal(1, count_in(State.units["e1"].attachments, "Great Shield"))
            assert.are.same({ "player1.deck" }, where_is("Goredrinker Axe"), located("Goredrinker Axe"))
        end)

        it("the scripted door refuses an ENEMY bearer, moving nothing", function()
            seed()
            State.players.player1.hand = { "Barter" }
            State.players.player1.deck = { "Goredrinker Axe" }

            Spells.play_spell("player1", "Barter", { "Goredrinker Axe", "u1|Amulet of Vigor", "e1" })

            assert.is_true(said_anything_about("is not your ally -- Barter only equips an ally you own"))
            assert.are.equal(1, count_in(State.units["u1"].attachments, "Amulet of Vigor"))
            assert.are.same({ "player1.deck" }, where_is("Goredrinker Axe"), located("Goredrinker Axe"))
        end)

        it("the scripted door refuses a CLUMSY bearer, moving nothing", function()
            seed()
            State.units["a1"].skills = { { name = "Clumsy", level = 1 } }
            State.players.player1.hand = { "Barter" }
            State.players.player1.deck = { "Goredrinker Axe" }

            Spells.play_spell("player1", "Barter", { "Goredrinker Axe", "u1|Amulet of Vigor", "a1" })

            assert.is_true(said_anything_about("cannot equip"))
            assert.are.equal(1, count_in(State.units["u1"].attachments, "Amulet of Vigor"))
            assert.are.same({ "player1.deck" }, where_is("Goredrinker Axe"), located("Goredrinker Axe"))
        end)

        it("puts the tutored item back and re-equips the return when the registry refuses the equip", function()
            seed()
            State.players.player1.hand = { "Barter" }
            State.players.player1.deck = { "Goredrinker Axe" }
            local real_equip = EffectRegistry.equip_attachment
            EffectRegistry.equip_attachment = function(uid, name, guid, opts)
                if name == "Goredrinker Axe" then
                    return false, "test refusal"
                end
                return real_equip(uid, name, guid, opts)
            end

            Spells.play_spell("player1", "Barter", { "Goredrinker Axe", "u1|Amulet of Vigor", "a1" })
            EffectRegistry.equip_attachment = real_equip

            assert.are.same({ "player1.deck" }, where_is("Goredrinker Axe"), located("Goredrinker Axe"))
            assert.are.same({ "equipped:u1" }, where_is("Amulet of Vigor"), located("Amulet of Vigor"))
        end)
    end)
end)
