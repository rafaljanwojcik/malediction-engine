-- S43 / CA-50, Stage B: the spell and skill call sites say WHY an item moved.
--
-- THE DEFECT, measured live in S42. Hammerhaft's Heritage reads "whenever you
-- PLAY an item, you MAY draw a card; whenever an item you own is DESTROYED,
-- gain echo equal to its cost" -- but the engine had exactly one emitter for
-- each half and both fired on EVERY non-relic `EffectRegistry.equip_attachment`
-- / `unequip_attachment` call. Of the 30 production call sites only 4 are plays
-- and only 3 are destroys; the rest are return-to-deck (Barter, Rebounding
-- Throw, Demanifest), a snapshot transfer (Decree of Valcaris, Deadly Bargain,
-- `_reequip_snapshot`) or a rollback. So a Hammerhaft seat DREW on a refused
-- swap's rollback re-equip and was PAID "destroyed" echo on a Barter
-- return-to-deck -- while the two most canonical destroys in the game, the
-- defeat sweep and Gift of Flesh, pushed items straight to the discard without
-- touching the registry at all and therefore paid nothing.
--
-- THE FIX, per `.superpowers/sdd/stage2_spec/contract.md`: every call site
-- passes `{ reason = ... }` as a 4th `opts` argument, the two emitters carry
-- `reason` in their payload, Hammerhaft gates the DRAW on `reason == "play"`
-- and the ECHO on `reason == "destroy"`, and a new
-- `EffectRegistry.fire_item_destroyed(unit_id, name, owner, reason)` is the one
-- emitter of `on_item_destroyed` -- which the two registry-bypassing destroys
-- call directly.
--
-- 🔴 WHAT THIS FILE OWNS AND WHAT IT DOES NOT. Stage B owns
-- `lua/effects/spells.lua`, `lua/effects/skills.lua` and
-- `lua/effects/spells_swift.lua`: the reasons at the call sites, and Gift of
-- Flesh's new `fire_item_destroyed` call. The GATES live in Stage A's
-- `lua/effects/legacies.lua` and the emitter in Stage A's
-- `lua/effects/registry.lua`. So this file is written against the CONTRACT's
-- final behaviour and is EXPECTED to be red until Stage A lands. Each red
-- assertion says, at its own site, whether it is waiting on Stage A or would be
-- a real defect in Stage B's own files.
--
-- WHY THE DRAW IS COUNTED AS A RAISE RATHER THAN AS A CARD IN HAND. Post-Stage-A
-- the legacy no longer draws inside the equip: it raises a
-- `hammerhafts_heritage_draw` decision ("you MAY") through
-- `State.enqueue_decision`, and `Phases.draw_card` runs in that entry's callback
-- when the seat answers `{ draw = true }`. With no auto-resolver set the entry
-- is merely queued, so the OBSERVABLE at the end of a cast is the number of
-- raises, not the size of the hand. Both are asserted where both are pinned:
-- the raise count says the gate fired, the hand says no draw leaked past it.
--
-- FIXTURE SHAPE is `spec/s42_ca48_spec.lua` (logical units, REAL CARD_DB rows,
-- `Legacies.register(pk, "Hammerhaft's Heritage")`, the scripted door
-- `Spells.play_spell`) plus `spec/s42_barter_collapse_spec.lua`'s deck-box
-- stubs, which are what make a Barter swap either succeed or refuse on demand.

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

describe("S43 CA-50: an item event says WHY the item moved", function()
    -- Synthetic rows, so every echo figure below is arithmetic rather than a
    -- lookup that a card-data edit could move underneath the assertions.
    local ITEM = "S43 Buckler" -- basic attachment, 1 echo
    local WORN = "S43 Greatblade" -- elite attachment, 3 echo
    local SECOND = "S43 Charm" -- basic attachment, 2 echo
    local RELIC = "S43 Reliquary" -- relic, 5 echo -- never fires either event
    local FILLER = "Twin Flames" -- a real basic channel, deck ballast

    -- Real rows, read by the resolvers themselves.
    local BEARER_CARD = "Arcane Sentinel" -- unit, basic, 4 echo
    local SPIRIT_CARD = "Tragedy of Greed" -- unit, basic, 3 echo, subtype Spirit

    ---Every printToAll message, in order.
    local said

    ---Every `hammerhafts_heritage_draw` entry handed to State.enqueue_decision,
    ---in order. THE observable for "the seat was offered a draw".
    local raises

    local real_enqueue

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

    ---@param list string[]
    ---@param name string
    ---@return boolean
    local function has_in(list, name)
        for _, c in ipairs(list or {}) do
            if c == name then
                return true
            end
        end
        return false
    end

    ---@param list string[]
    ---@param name string
    ---@return integer
    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---A logical unit whose `stats.hp` agrees with max_health and whose
    ---`card_name` is a REAL row -- the equip's rank cap, Gift of Flesh's mastery
    ---sum and Decree's rank gate all read card data, and a nameless fixture
    ---makes every one of those reads nil.
    ---@param uid string
    ---@param owner string
    ---@param opts? table
    ---@return string uid
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_name = opts.card_name or BEARER_CARD,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.max_health or 20,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = opts.stats or { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = opts.max_health or 20 },
            -- Deliberately NOT the card's skill list: `EffectRegistry.has_skill`
            -- reads the UNIT, and Arcane Sentinel's own row carries Clumsy,
            -- which refuses every equip. Same choice s42_barter_collapse_spec
            -- makes, for the same reason.
            skills = opts.skills or {},
        }
        return uid
    end

    ---A resolvable deck box for `player_key`, so the deck mirrors take their
    ---PHYSICAL arm rather than the headless one. Returns the object.
    ---@param pk string
    ---@param guid string
    ---@return table box
    local function deck_box(pk, guid)
        local box = _tts_mock.make_object({ guid = guid, type = "Deck", tag = "Deck" })
        Bridge._deck_guids[pk] = guid
        _G.getObjectFromGUID = function(g)
            if g == guid then
                return box
            end
            return nil
        end
        return box
    end

    ---Both deck mirrors succeed: the swapped-out card merges into the box and
    ---the tutored card comes back out. The physical halves are not what this
    ---file measures.
    local function mirrors_succeed()
        Bridge.move_attachment_card_to_deck = function()
            return true
        end
        Bridge.take_deck_card_to_attachment_slot = function(_pk, _name, _uid, on_done)
            if on_done then
                on_done(true)
            end
            return true
        end
    end

    ---Cast through the SCRIPTED door -- the same door the resolver specs use and
    ---the one Stage 3's bot will use -- and assert the cast was ACCEPTED. A
    ---refused cast changes nothing, which satisfies every echo assertion below
    ---vacuously.
    ---@param name string
    ---@param targets any[]
    local function cast(name, targets)
        State.players.player1.hand = { name }
        local res = Spells.play_spell("player1", name, targets)
        assert.is_true(
            res ~= nil and res.valid == true,
            "PRECONDITION: the cast of "
                .. name
                .. " was ACCEPTED (refused with: "
                .. tostring(res and res.reason)
                .. ")"
        )
        return res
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
        APSkills.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        Bridge._deck_guids = { player1 = nil, player2 = nil }
        Bridge._deck_objects = {}
        Bridge._in_flight_take_guids = {}
        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        -- Units here are logical-only (no TTS objects), so the button painters
        -- would silently drop every entry.
        Bridge.show_spell_target_buttons = function() end
        Bridge.show_attack_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end

        _G.CARD_DB[ITEM] = { card_type = "attachment", name = ITEM, rank = "basic", echo_cost = 1, skills = {} }
        _G.CARD_DB[WORN] = { card_type = "attachment", name = WORN, rank = "elite", echo_cost = 3, skills = {} }
        _G.CARD_DB[SECOND] = { card_type = "attachment", name = SECOND, rank = "basic", echo_cost = 2, skills = {} }
        _G.CARD_DB[RELIC] = { card_type = "relic", name = RELIC, rank = "unique", echo_cost = 5, skills = {} }

        said = {}
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Strict by default: the shared mock answers EVERY guid with a fresh
        -- throwaway object, so an example could otherwise "resolve" a deck box
        -- that is not on the table.
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end

        raises = {}
        real_enqueue = State.enqueue_decision
        State.enqueue_decision = function(entry)
            if type(entry) == "table" and entry.type == "hammerhafts_heritage_draw" then
                table.insert(raises, entry)
            end
            return real_enqueue(entry)
        end
    end)

    after_each(function()
        State.enqueue_decision = real_enqueue
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Bridge._in_flight_take_guids = {}
        Combat._die_override = nil
        Combat._die_override_persist = nil
        _G.CARD_DB[ITEM] = nil
        _G.CARD_DB[WORN] = nil
        _G.CARD_DB[SECOND] = nil
        _G.CARD_DB[RELIC] = nil
    end)

    -- =========================================================
    -- Barter -- the site CA-50 was measured on.
    -- =========================================================
    describe("Barter", function()
        ---The bearer is at its item cap wearing a BOUND elite it must give up,
        ---and the tutored basic is the only card in the deck box. The seat runs
        ---Hammerhaft's Heritage.
        ---@return string ally_id
        local function swap_scenario()
            local caster = make_unit("s43_caster", "player1")
            local ally = make_unit("s43_ally", "player1", { position = { 10, 1, 0 } })
            assert.is_true(
                EffectRegistry.equip_attachment(ally, WORN, "s43_worn_guid"),
                "PRECONDITION: the bearer wears its own item, BOUND"
            )
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { ITEM, FILLER }
            deck_box("player1", "s43_box")
            return ally
        end

        it(
            "🔴 CA-50 ITSELF: a successful swap costs exactly the cast, and the return-to-deck pays NOTHING",
            function()
                -- MEASURED IN S42 on the shipped build: the seat ENDED this cast on
                -- 32 echo -- 30, minus Barter's 1, PLUS 3 for the Greatblade it had
                -- merely put back in its own deck. `unequip_attachment`'s tail fired
                -- `on_item_destroyed` for every non-relic call, and the legacy paid.
                --
                -- RED UNTIL STAGE A: the reason reaches the payload from this file,
                -- but the gate that reads it (`data.reason == "destroy"`) lives in
                -- legacies.lua. Expect 32 here until Stage A lands.
                local ally = swap_scenario()
                mirrors_succeed()

                cast("Barter", { ITEM, ally .. "|" .. WORN, ally })

                assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the swap really happened")
                assert.is_true(has_in(State.players.player1.deck, WORN), "PRECONDITION: the worn item went to the deck")
                assert.are.equal(
                    29,
                    State.players.player1.echo,
                    "Barter costs 1 and nothing was DESTROYED -- a return-to-deck must pay no Hammerhaft echo"
                )
            end
        )

        it("the tutored equip raises EXACTLY ONE draw prompt -- the one play in the cast", function()
            -- Two registry calls happen in a successful swap: the worn item's
            -- unequip (`returned`) and the tutored item's equip (`play`). Only
            -- the second is a play, so only the second may offer the draw.
            --
            -- RED UNTIL STAGE A: pre-Stage-A the legacy draws straight from the
            -- handler and never enqueues anything, so this reads 0.
            local ally = swap_scenario()
            mirrors_succeed()

            cast("Barter", { ITEM, ally .. "|" .. WORN, ally })

            assert.are.equal(1, #raises, "one play in the cast, one prompt")
            assert.are.equal(
                "player1",
                raises[1] and raises[1].player_key,
                "the prompt belongs to the seat that owns the legacy"
            )
            assert.are.equal(
                ITEM,
                raises[1] and raises[1].context and raises[1].context.item_name,
                "and it names the item that was played"
            )
        end)

        it("the prompt is MAY: an unanswered queue draws nothing", function()
            -- The card says "you may draw a card". With no auto-resolver the
            -- entry is queued and promoted but never answered, so the hand holds
            -- nothing at the end of the cast -- the cast copy left for the
            -- discard in post_resolved.
            --
            -- RED UNTIL STAGE A: the unconditional draw puts a card in hand.
            local ally = swap_scenario()
            mirrors_succeed()

            cast("Barter", { ITEM, ally .. "|" .. WORN, ally })

            assert.are.same({}, State.players.player1.hand, "an unanswered MAY draws nothing")
        end)

        it("answering {draw=true} draws exactly one card through Phases.draw_card", function()
            -- The other half of MAY. `Phases.draw_card` must stay the only draw
            -- call in legacies.lua (spec/s37_deck_mirror_spec.lua:4769 counts
            -- it), so the card that arrives is the engine's deck[1].
            --
            -- RED UNTIL STAGE A.
            local ally = swap_scenario()
            mirrors_succeed()
            State._decision_auto_resolver = function(d)
                if d.type == "hammerhafts_heritage_draw" then
                    return { draw = true }
                end
                return nil
            end

            cast("Barter", { ITEM, ally .. "|" .. WORN, ally })

            -- 🔴 THE RAISE COUNT IS ASSERTED HERE TOO, AND IT IS WHAT MAKES THIS
            -- EXAMPLE A DISCRIMINATOR. Measured against a copy of the tree with
            -- the S42 handler restored: the hand assertions alone were GREEN --
            -- an unconditional draw also puts exactly deck[1] in the hand. Only
            -- the raise count tells the two mechanisms apart.
            assert.are.equal(1, #raises, "the draw went through the prompt, not around it")
            assert.are.equal(1, #State.players.player1.hand, "the seat said yes, so exactly one card came across")
            assert.are.equal(
                FILLER,
                State.players.player1.hand[1],
                "and it is the card the tutored item was sitting on"
            )
        end)

        it("the lone-card REFUSAL pays nothing, draws nothing and leaves the tutored item in the deck", function()
            -- `spec/s42_barter_collapse_spec.lua`'s shape: the physical merge
            -- refuses, so the whole swap aborts and `restore_returned` puts the
            -- bearer's own item back. TWO registry calls happen and NEITHER is a
            -- play or a destroy -- the unequip is `returned`, the restore is
            -- `rollback`.
            --
            -- RED UNTIL STAGE A on all three counts: pre-Stage-A the unequip
            -- pays 3 echo (32) and the rollback re-equip draws (hand 1).
            local ally = swap_scenario()
            Bridge.move_attachment_card_to_deck = function()
                return false, "the deck box swallowed the merge"
            end

            cast("Barter", { ITEM, ally .. "|" .. WORN, ally })

            assert.is_true(said_anything_about("the swap is off"), table.concat(said, " | "))
            assert.are.same({ WORN }, State.units[ally].attachments, "PRECONDITION: the bearer kept its own item")
            assert.are.equal(29, State.players.player1.echo, "the abort charges the cast and nothing else")
            assert.are.equal(0, #raises, "a rollback re-equip is not a play")
            assert.are.same({}, State.players.player1.hand, "so nothing was drawn")
            assert.are.same({ ITEM, FILLER }, State.players.player1.deck, "and the tutored item never left the deck")
        end)

        it("the Man-at-Arms duplicate-name rollback takes off the APPENDED copy and fires nothing", function()
            -- spells.lua ~6966. The bearer has room (Man-at-Arms, two slots) and
            -- already carries a BOUND copy of the very card being tutored, so no
            -- swap is planned and the equip APPENDS a second, unbound copy. The
            -- deck-take then refuses and `unequip_attachment_at` must remove that
            -- appended copy -- by index, never by name, or it strips the bound
            -- one and leaves the unbound one in its place.
            --
            -- The rollback's own reason is `rollback`, so it pays no echo. The
            -- equip above it is a genuine `play` and DOES raise one prompt: a
            -- prompt raised for an equip that was subsequently rolled back is
            -- what the contract's census produces, and it is asserted here so
            -- the behaviour is pinned rather than discovered.
            --
            -- RED UNTIL STAGE A on the raise count (0 pre-Stage-A) and on the
            -- hand (the unconditional draw fires).
            local caster = make_unit("s43_caster", "player1")
            local ally = make_unit("s43_ally", "player1", {
                position = { 10, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            -- S130: Barter equips only "If you do" return an item (card text);
            -- the CASTER returns its own bound WORN, so the ally's duplicate
            -- copy is still the appended one.
            assert.is_true(EffectRegistry.equip_attachment(caster, WORN, "s43_caster_worn", { reason = "transfer" }))
            assert.is_true(
                EffectRegistry.equip_attachment(ally, ITEM, "s43_bound_copy"),
                "PRECONDITION: the bearer already wears a BOUND copy of the tutored card"
            )
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { ITEM, FILLER }
            deck_box("player1", "s43_box")
            Bridge.move_attachment_card_to_deck = function()
                return true
            end
            Bridge.take_deck_card_to_attachment_slot = function()
                return false, nil, "the box would not give it up"
            end

            cast("Barter", { ITEM, "s43_caster|" .. WORN, ally })

            assert.are.same({ ITEM }, State.units[ally].attachments, "the appended copy came back off")
            assert.are.equal(
                "s43_bound_copy",
                EffectRegistry.attachment_guid(State.units[ally], 1),
                "and the survivor is the BOUND one -- a by-name strip would have eaten it"
            )
            assert.are.equal(29, State.players.player1.echo, "a rollback pays no Hammerhaft echo")
            assert.are.equal(1, #raises, "the play above the rollback still offered its draw, exactly once")
            assert.are.same({}, State.players.player1.hand, "and the MAY was never answered")
        end)
    end)

    -- =========================================================
    -- Call to Arms
    -- =========================================================
    describe("Call to Arms", function()
        it("a refused mirror rolls back: one prompt total, and no echo", function()
            -- spells.lua ~6485 (`play`) and ~6537 (`rollback`). The equip offers
            -- the draw; the rollback that undoes it must not pay a destroy.
            --
            -- RED UNTIL STAGE A on the raise count.
            local caster = make_unit("s43_caster", "player1")
            local ally = make_unit("s43_ally", "player1", { position = { 10, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { ITEM, FILLER }
            deck_box("player1", "s43_box")
            Bridge.take_deck_card_to_attachment_slot = function()
                return false, nil, "the box would not give it up"
            end

            cast("Call to Arms", { "play", ally })

            assert.are.same({}, State.units[ally].attachments, "the refused mirror undid the logical equip")
            assert.are.equal(1, #raises, "one play, one prompt -- the rollback adds none")
            assert.are.equal(28, State.players.player1.echo, "Call to Arms costs 2 and the rollback destroys nothing")
        end)
    end)

    -- =========================================================
    -- The return-to-hand family: Rebounding Throw, Demanifest.
    -- =========================================================
    describe("return-to-hand sites", function()
        it("Rebounding Throw pays 0 echo -- the item comes BACK", function()
            -- spells.lua ~3934. The thrown item is inserted into its owner's
            -- hand one line later, so calling that a destroy paid the seat for a
            -- card it still has.
            --
            -- RED UNTIL STAGE A: pre-Stage-A this reads 29 (28 + the Buckler's 1).
            local caster = make_unit("s43_caster", "player1")
            local thrower = make_unit("s43_thrower", "player1", {
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
            })
            local victim = make_unit("s43_victim", "player2", {
                position = { 4, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            assert.is_true(EffectRegistry.equip_attachment(thrower, ITEM))
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { FILLER }
            Combat._die_override = 18
            Combat._die_override_persist = true

            cast("Rebounding Throw", { thrower, victim, ITEM })

            assert.is_false(has_in(State.units[thrower].attachments, ITEM), "PRECONDITION: the item left the thrower")
            assert.is_true(has_in(State.players.player1.hand, ITEM), "PRECONDITION: and it came back to the hand")
            assert.are.equal(
                28,
                State.players.player1.echo,
                "Rebounding Throw costs 2 and returns the item -- nothing was destroyed"
            )
            assert.are.equal(0, #raises, "and nothing was played")
        end)

        it("Demanifest on a two-item Man-at-Arms bearer pays 0 echo", function()
            -- spells.lua ~7869, the NON-RELIC arm: `returned`. The items are in
            -- the seat's own hand one line later, so nothing was destroyed.
            -- (The relic arm above it says `destroy` -- the card's text splits
            -- the two, "return ... to its owner's hand. It LOSES any equipped
            -- relic" -- and is covered by its own example below.)
            --
            -- RED UNTIL STAGE A: pre-Stage-A this reads 24 + 1 + 2 = 27.
            local caster = make_unit("s43_caster", "player1")
            local bearer = make_unit("s43_bearer", "player1", {
                position = { 10, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            assert.is_true(EffectRegistry.equip_attachment(bearer, ITEM))
            assert.is_true(EffectRegistry.equip_attachment(bearer, SECOND))
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { FILLER }

            cast("Demanifest", { bearer })

            assert.is_nil(State.units[bearer], "PRECONDITION: the unit was returned to hand")
            assert.is_true(has_in(State.players.player1.hand, ITEM), "PRECONDITION: both items went to the hand")
            assert.is_true(has_in(State.players.player1.hand, SECOND))
            assert.are.equal(
                24,
                State.players.player1.echo,
                "Demanifest costs 6 and destroys nothing -- both items are in the seat's hand"
            )
            assert.are.equal(0, #raises, "and returning an item to hand is not playing one")
        end)

        it(
            "Demanifest's RELIC arm says `destroy` and still pays nothing -- the gate is the relic, not the word",
            function()
                -- 🔴 S43 FIX ROUND 1 RULED THE TWO ARMS APART. The census gave both
                -- `returned`; the card's own text does not -- "return a non-Seeker
                -- unit and any of its equipped NON-RELIC attachments to its owner's
                -- hand. It LOSES any equipped relic." So the relic arm now reads
                -- `destroy`, matching the comment that has sat over it since S28.
                --
                -- THIS EXAMPLE IS WHY THAT IS SAFE TO WRITE. `fire_item_destroyed`
                -- is relic-gated INSIDE (`CARD_DB[name].card_type == "relic"` ->
                -- fires nothing, returns false), so the honest label costs the seat
                -- nothing: 30 - 6 and not a coin more. Were the gate ever to move to
                -- the CALLERS -- each one deciding for itself whether a relic counts
                -- -- this arm would start paying 5 echo for a relic that reaches no
                -- discard, and this assertion is what would say so.
                local caster = make_unit("s43_caster", "player1")
                local bearer = make_unit("s43_bearer", "player1", { position = { 10, 1, 0 } })
                assert.is_true(EffectRegistry.equip_attachment(bearer, RELIC), "PRECONDITION: the bearer holds a relic")
                assert.is_true(EffectRegistry.equip_attachment(bearer, ITEM), "PRECONDITION: and one item")
                Engagement.update()
                Actions.begin_activation(caster)
                Legacies.register("player1", "Hammerhaft's Heritage")
                State.players.player1.deck = { FILLER }

                cast("Demanifest", { bearer })

                assert.is_nil(State.units[bearer], "PRECONDITION: the unit was returned to hand")
                assert.is_true(has_in(State.players.player1.hand, ITEM), "the item came back to the hand")
                assert.is_false(
                    has_in(State.players.player1.hand, RELIC),
                    "PRECONDITION: the relic did NOT -- it is lost"
                )
                assert.are.equal(
                    24,
                    State.players.player1.echo,
                    "Demanifest costs 6; a relic pays no Hammerhaft echo even on an arm labelled `destroy`"
                )
                assert.are.equal(0, #raises, "and nothing was played")
            end
        )
    end)

    -- =========================================================
    -- The transfer family: Decree of Valcaris, Deadly Bargain.
    -- =========================================================
    describe("snapshot transfers", function()
        it("Decree of Valcaris nets 0 echo and 0 prompts -- transfer on BOTH halves", function()
            -- spells.lua ~5572 (`transfer`, the strip) and ~7316
            -- (`_reequip_snapshot`, also `transfer`). The kit never leaves the
            -- seat's control: it moves from the returned unit to the replacement.
            --
            -- RED UNTIL STAGE A: pre-Stage-A the strip pays 1 and the re-equip
            -- draws, so the seat reads 25 echo with a drawn card in hand.
            local caster = make_unit("s43_caster", "player1")
            local ally = make_unit("s43_ally", "player1", { position = { 10, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(ally, ITEM, "s43_kit_guid"))
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { FILLER }

            State.players.player1.hand = { "Decree of Valcaris", SPIRIT_CARD }
            local res = Spells.play_spell("player1", "Decree of Valcaris", { ally, SPIRIT_CARD })
            assert.is_true(res ~= nil and res.valid == true, "PRECONDITION: the cast was ACCEPTED")

            -- The replacement is the only unit at the returned unit's position.
            local replacement = nil
            for uid, u in pairs(State.units) do
                if uid ~= caster and u.card_name == SPIRIT_CARD then
                    replacement = uid
                end
            end
            assert.is_not_nil(replacement, "PRECONDITION: the replacement was deployed")
            assert.are.same({ ITEM }, State.units[replacement].attachments, "PRECONDITION: it inherited the kit")

            assert.are.equal(
                24,
                State.players.player1.echo,
                "Decree costs 6; a transfer pays no destroy echo on the way out"
            )
            assert.are.equal(0, #raises, "and no draw prompt on the way in -- a transfer is not a play")
            assert.are.same(
                { BEARER_CARD },
                State.players.player1.hand,
                "the hand holds the returned unit's card and NOTHING drawn"
            )
        end)

        it("Deadly Bargain with a Spirit receiving the kit nets 0 echo and 0 prompts", function()
            -- spells.lua ~5638 (`transfer`) paired with `_reequip_snapshot`.
            --
            -- RED UNTIL STAGE A: pre-Stage-A 28 + 1 = 29 echo and a drawn card.
            local caster = make_unit("s43_caster", "player1")
            local ally = make_unit("s43_ally", "player1", { position = { 10, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(ally, ITEM, "s43_kit_guid"))
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { FILLER }

            State.players.player1.hand = { "Deadly Bargain", SPIRIT_CARD }
            local res = Spells.play_spell("player1", "Deadly Bargain", { ally, "", SPIRIT_CARD })
            assert.is_true(res ~= nil and res.valid == true, "PRECONDITION: the cast was ACCEPTED")

            local spirit = nil
            for uid, u in pairs(State.units) do
                if uid ~= caster and u.card_name == SPIRIT_CARD then
                    spirit = uid
                end
            end
            assert.is_not_nil(spirit, "PRECONDITION: the Spirit was deployed")
            assert.are.same({ ITEM }, State.units[spirit].attachments, "PRECONDITION: it inherited the kit")

            -- S266 (owner ruling 2026-12-18, R-17): the Spirit is PLAYED and
            -- costs its own echo too -- 30 - 2 - the Spirit's cost.
            assert.are.equal(
                28 - CARD_DB[SPIRIT_CARD].echo_cost,
                State.players.player1.echo,
                "Deadly Bargain costs 2, the Spirit its echo, and the kit was transferred"
            )
            assert.are.equal(0, #raises, "a transfer is not a play")
            assert.are.same({}, State.players.player1.hand, "nothing was drawn")
        end)

        it("Deadly Bargain with NO Spirit raises 0 prompts -- the STRIP is still a transfer", function()
            -- The banish happens, the kit is stripped, and nothing receives it.
            -- The strip itself is still a `transfer`: at strip time the outcome
            -- is not yet known, and a transfer neither pays nor prompts.
            --
            -- ⚠️ REWRITTEN BY S44 / CA-51. This example used to read 28 and
            -- claim "nothing was destroyed". That claim was the DEFECT, not the
            -- rule: the stripped item reached no pile at all and had left the
            -- game. Ruling R-S44-2 destroys it, so the seat is now paid the
            -- Buckler's 1 by a SEPARATE explicit `destroy` fire and the total is
            -- 29. The transfer/destroy split is asserted in full in
            -- spec/s44_ca51_ca53_spec.lua; what this file still owns is that the
            -- strip did not become a play or a second payment.
            --
            -- RED UNTIL STAGE A: pre-Stage-A this also read 29, for the opposite
            -- reason -- the STRIP paid 1.
            local caster = make_unit("s43_caster", "player1")
            local ally = make_unit("s43_ally", "player1", { position = { 10, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(ally, ITEM, "s43_kit_guid"))
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { FILLER }

            State.players.player1.hand = { "Deadly Bargain" }
            local res = Spells.play_spell("player1", "Deadly Bargain", { ally })
            assert.is_true(res ~= nil and res.valid == true, "PRECONDITION: the cast was ACCEPTED")

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was banished")
            assert.are.equal(
                29,
                State.players.player1.echo,
                "Deadly Bargain costs 2; the un-received Buckler is destroyed and pays 1, ONCE"
            )
            assert.are.equal(0, #raises, "and nothing was played")
            assert.are.same({}, State.players.player1.hand, "nothing was drawn")
        end)

        it("🔴 CA-51 CLOSED: Deadly Bargain with no Spirit DESTROYS the kit", function()
            -- WAS A `pending()` HERE. The audit row read: the snapshot is taken,
            -- the items are stripped off the banished ally, and when no Spirit
            -- is named `Spells._reequip_snapshot` is never reached -- so the
            -- item was in no unit's attachments, no hand, no deck and no
            -- discard. It had left the game silently, and CA-50 made that
            -- visible rather than worse: with the strip labelled `transfer` a
            -- Hammerhaft seat was no longer paid for an item it had not lost to
            -- a destroy, but neither was it compensated for one that had
            -- genuinely vanished.
            --
            -- S44 / ruling R-S44-2 answers the rules question the row was
            -- waiting on: the un-received kit is DESTROYED -- owner's discard,
            -- one explicit `destroy` fire each. This example is the row's
            -- closure and the minimum CA-50-shaped claim; the full behaviour
            -- (all four exits, the refused-by-the-Spirit arm, the relic skip)
            -- lives in spec/s44_ca51_ca53_spec.lua.
            local caster = make_unit("s43_caster", "player1")
            local ally = make_unit("s43_ally", "player1", { position = { 10, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(ally, ITEM, "s43_kit_guid"))
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { FILLER }

            local walked = {}
            Bridge.move_attachment_card_to_discard = function(_pk, _name, _anchor, guid)
                table.insert(walked, guid)
                return true
            end

            State.players.player1.hand = { "Deadly Bargain" }
            local res = Spells.play_spell("player1", "Deadly Bargain", { ally })
            assert.is_true(res ~= nil and res.valid == true, "PRECONDITION: the cast was ACCEPTED")

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was banished")
            assert.is_true(
                has_in(State.players.player1.discard, ITEM),
                "the orphan reaches the owner's discard, which is where destroyed items live"
            )
            assert.are.same(
                { "s43_kit_guid" },
                walked,
                "and its physical card is walked there by the GUID the snapshot captured"
            )
            assert.are.equal(29, State.players.player1.echo, "30 - 2 cast + 1 for the destroyed Buckler")
            assert.are.equal(0, #raises, "a destroy is not a play")
        end)
    end)

    -- =========================================================
    -- Gift of Flesh -- a registry-BYPASSING destroy, which fired nothing.
    -- =========================================================
    describe("Gift of Flesh", function()
        ---The sacrificed bearer, and the caster that sacrifices it.
        ---@param opts table
        ---@return string ally_id
        local function seed(opts)
            local caster = make_unit("s43_caster", "player1")
            local ally = make_unit("s43_ally", "player1", {
                position = { 10, 1, 0 },
                skills = opts.skills or {},
            })
            for _, name in ipairs(opts.items or {}) do
                assert.is_true(
                    EffectRegistry.equip_attachment(ally, name),
                    "PRECONDITION: " .. name .. " equipped on the sacrifice"
                )
            end
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { FILLER }
            return ally
        end

        it("a two-item bearer pays the SUM of both item costs, and both items reach the discard", function()
            -- 🔴 THE OTHER HALF OF CA-50. This resolver pushes each item's name
            -- straight into the discard and never touches
            -- `EffectRegistry.unequip_attachment`, so `on_item_destroyed` was
            -- never fired at all -- the most canonical destroy in the card pool
            -- paid a Hammerhaft seat nothing.
            --
            -- ARITHMETIC. Gift of Flesh costs 1. Its own payout is
            -- floor(mastery/2) where mastery = the unit's 4 plus both items'
            -- 1 + 2 = 7, so floor(7/2) = 3. Hammerhaft adds 1 + 2. Total:
            -- 30 - 1 + 3 + 3 = 35.
            --
            -- RED UNTIL STAGE A: `EffectRegistry.fire_item_destroyed` does not
            -- exist yet, so Stage B's guarded call is skipped and this reads 32.
            local ally = seed({
                items = { ITEM, SECOND },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })

            cast("Gift of Flesh", { ally })

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was sacrificed")
            assert.is_true(has_in(State.players.player1.discard, ITEM), "PRECONDITION: the first item is discarded")
            assert.is_true(has_in(State.players.player1.discard, SECOND), "PRECONDITION: and so is the second")
            assert.are.equal(
                -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no
                -- attachment term (half of the unit only)
                34,
                State.players.player1.echo,
                "30 - 1 cast + 3 half-mastery + (1 + 2) Hammerhaft echo for two genuinely destroyed items"
            )
            assert.are.equal(0, #raises, "a destroy offers no draw")
        end)

        it("a relic on the same bearer pays nothing -- the emitter is relic-gated", function()
            -- The relic is skipped by the discard loop (a relic belongs to the
            -- relic deck, not a seat's discard) and `fire_item_destroyed` gates
            -- relics out INSIDE, so the two skips agree.
            --
            -- ARITHMETIC. Mastery = 4 + 1 (item) + 5 (relic) = 10, half = 5.
            -- Hammerhaft adds the item's 1 only. Total: 30 - 1 + 5 + 1 = 35.
            --
            -- RED UNTIL STAGE A: reads 34 without the emitter.
            local ally = seed({ items = { ITEM, RELIC } })

            cast("Gift of Flesh", { ally })

            assert.is_true(has_in(State.players.player1.discard, ITEM), "PRECONDITION: the item is discarded")
            assert.is_false(
                has_in(State.players.player1.discard, RELIC),
                "PRECONDITION: the relic is NOT -- it belongs to the relic deck"
            )
            assert.are.equal(
                -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no
                -- attachment term (half of the unit only)
                32,
                State.players.player1.echo,
                "the item pays 1; the relic pays nothing, on either side of the gate"
            )
        end)

        it("does not double-pay: one item, one payment", function()
            -- One item, one walk, one payment. Mastery = 4 + 1 = 5, half = 2:
            -- 30 - 1 + 2 + 1 = 32. The MULTI-item guarantees the snapshot buys
            -- are pinned by the two examples below, which is where a mutation
            -- can actually reach them.
            --
            -- RED UNTIL STAGE A: reads 31 without the emitter.
            local ally = seed({ items = { ITEM } })

            cast("Gift of Flesh", { ally })

            assert.are.equal(1, count_in(State.players.player1.discard, ITEM), "the item is discarded exactly once")
            assert.are.equal(32, State.players.player1.echo, "and paid for exactly once")
        end)

        it("a listener that STRIPS the other item mid-sweep cannot make the sweep skip it", function()
            -- 🔴 S43 REVIEW ROUND 1, FINDING F5. The `doomed` snapshot (spells.lua
            -- ~4919) had NO example that could go red: the adjudicator replaced
            -- it with a single live-list walk and the entire suite stayed green.
            -- A comment claiming a hazard is closed, with nothing able to observe
            -- the closure, is indistinguishable from the hazard being open.
            --
            -- THE HAZARD, EXACTLY. The fire is the first thing on this path that
            -- hands control to a listener, and `on_item_destroyed` is a public
            -- event -- any card, legacy or relic may answer it. A listener that
            -- removes an entry from `unit.attachments` while an `ipairs` over
            -- that same list is mid-flight makes the walk end early and SILENTLY:
            -- the second item is never discarded, never fired for, and its
            -- physical card is left docked under a unit that is about to be
            -- removed from `State.units` two blocks below. That is the S28 W1
            -- orphan this whole block exists to prevent, re-opened from the
            -- inside.
            --
            -- The listener here is deliberately the crudest possible version of
            -- that: on the FIRST fire it strips every OTHER name off the bearer.
            -- Against the snapshot it changes nothing, because the names and
            -- GUIDs were read before any listener could run.
            local ally = seed({
                items = { ITEM, SECOND },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })

            local fires = {}
            Events.on("on_item_destroyed", function(data)
                table.insert(fires, data.item_name)
                if #fires > 1 then
                    return
                end
                local bearer = State.units[ally]
                if not (bearer and bearer.attachments) then
                    return
                end
                -- Downwards, so the removal cannot renumber an entry this loop
                -- has yet to look at.
                for i = #bearer.attachments, 1, -1 do
                    if bearer.attachments[i] ~= data.item_name then
                        table.remove(bearer.attachments, i)
                    end
                end
            end, { source_id = "s43_f5_hostile_listener", priority = 1 })

            cast("Gift of Flesh", { ally })

            assert.are.same(
                { ITEM, SECOND },
                fires,
                "BOTH items must fire, in list order -- a live-list walk fires only the first"
            )
            assert.is_true(
                has_in(State.players.player1.discard, ITEM),
                "the first item reaches the discard: " .. table.concat(State.players.player1.discard, ", ")
            )
            assert.is_true(
                has_in(State.players.player1.discard, SECOND),
                "and so does the one the listener stripped: " .. table.concat(State.players.player1.discard, ", ")
            )
            -- The echo is the same arithmetic as the plain two-item example --
            -- 30 - 1 + 3 + (1 + 2) -- which is only reachable if both items were
            -- genuinely destroyed.
            -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no attachment
            -- term: 30 - 1 + 2 + (1 + 2)
            assert.are.equal(34, State.players.player1.echo, "and both are paid for")
        end)

        it("fires AFTER both halves of the discard, so a listener reading the pile sees the item in it", function()
            -- 🔴 S43 REVIEW ROUND 1, FINDING F7. The comment at the call site
            -- says "Fired AFTER both halves of the discard so a listener reading
            -- the pile sees the item in it" -- and nothing pinned it. Move the
            -- fire above the logical insert and every other example in this file
            -- stays green, because they all read the pile only after the cast.
            --
            -- The listener asks its two questions from INSIDE the event, which is
            -- the only moment the ordering is observable, and records the answers
            -- for assertion outside: the emitter is wrapped in a `pcall` at the
            -- call site, so an assertion thrown in here would be swallowed and
            -- the example would pass on a silent failure.
            local moved = {}
            Bridge.move_attachment_card_to_discard = function(_pk, name)
                table.insert(moved, name)
            end

            local ally = seed({ items = { ITEM } })

            local seen = {}
            Events.on("on_item_destroyed", function(data)
                table.insert(seen, {
                    name = data.item_name,
                    in_discard = has_in(State.players[data.owner].discard, data.item_name),
                    card_dispatched = has_in(moved, data.item_name),
                })
            end, { source_id = "s43_f7_ordering_listener", priority = 1 })

            cast("Gift of Flesh", { ally })

            assert.are.equal(1, #seen, "PRECONDITION: the listener saw exactly one destroy")
            assert.are.equal(ITEM, seen[1].name)
            assert.is_true(seen[1].in_discard, "the LOGICAL insert had already happened when the event fired")
            assert.is_true(
                seen[1].card_dispatched,
                "and so had the PHYSICAL dispatch -- the Bridge stacks the card at the height the pile already has"
            )
        end)
    end)

    -- =========================================================
    -- Reforge (skills.lua) -- the fourth play.
    -- =========================================================
    describe("Reforge", function()
        it("raises exactly one draw prompt -- taking an item out of the discard is a PLAY", function()
            -- skills.lua ~1186. Reforge is the only equip call site outside
            -- spells.lua and phases.lua, and it is unambiguously a play.
            --
            -- RED UNTIL STAGE A: pre-Stage-A the legacy draws instead of
            -- enqueueing, so this reads 0 raises and one card in hand.
            local smith = make_unit("s43_smith", "player1", {
                position = { 0, 1, 0 },
                skills = { { name = "Reforge", level = 1 } },
            })
            local target = make_unit("s43_target", "player1", { position = { 3, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(smith)
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.deck = { FILLER }
            State.players.player1.discard = { ITEM }

            local result = nil
            APSkills.use_skill(smith, "Reforge", { ITEM, target }, function(r)
                result = r
            end)

            assert.is_true(
                result ~= nil and result.valid == true,
                "PRECONDITION: the skill resolved (refused with: " .. tostring(result and result.reason) .. ")"
            )
            assert.are.same({ ITEM }, State.units[target].attachments, "PRECONDITION: the item was equipped")
            assert.are.equal(1, #raises, "one play, one prompt")
            assert.are.same({}, State.players.player1.hand, "and the MAY was never answered, so nothing was drawn")
        end)
    end)
end)
