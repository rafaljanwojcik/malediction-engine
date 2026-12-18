-- S44 / CA-51 + CA-53: the two kit-orphaning exits, closed.
--
-- CA-51 -- DEADLY BARGAIN'S UN-RECEIVED KIT. The resolver snapshots the ally's
-- attachments (`Spells._snapshot_attachments`, `{ name, guid }` pairs), strips
-- them with `reason = "transfer"`, banishes the unit card, and then hands the
-- snapshot to `Spells._reequip_snapshot` ONLY when a Spirit was named, is a
-- Spirit, and is in hand. Every other exit dropped the whole table on the
-- floor: the item was in no unit's attachments, no hand, no deck and no
-- discard, and its physical card stayed docked under a unit card that had
-- already flown to the banish pile. A Hammerhaft's Heritage seat was paid
-- NOTHING for an item that had genuinely left the game.
--
-- RULING R-S44-2 (`.superpowers/sdd/s44/contract.md`): a banished ally's
-- UN-RECEIVED items are DESTROYED -- owner's discard, plus one
-- `EffectRegistry.fire_item_destroyed(..., "destroy")` each, exactly the defeat
-- sweep's shape. The rules' only kit-destination rule is "unit card + equipped
-- items -> owner's discard" (`docs/reference/game_rules.md:402`) and the discard
-- is defined as holding destroyed items (`:57`); the card text only ever covers
-- the Spirit-received case. The STRIP keeps `transfer` -- its outcome is not
-- known when it runs -- and the explicit fire is the destroy.
--
-- CA-53 -- GIFT OF FLESH IS A DEFEAT. The printed text says "It is defeated"
-- and the resolver fires `on_unit_defeated` itself rather than routing through
-- `Combat.process_defeat`, so the sweep's relic block never ran: a Gift of
-- Flesh on a relic-bearer orphaned the relic card, spawned no husk, and pushed
-- the relic NAME nowhere -- the logical and physical relic decks then disagreed
-- by one card for the rest of the game, and the owner paid no penalty.
--
-- RULING R-S44-3: it IS a defeat, so §11 Losing Relics applies in full. The
-- card's "half the mastery" clause modifies the OPPONENT'S GAIN only; the
-- owner still loses `Config.RELIC_CARRIER_MASTERY_PENALTY`.
--
-- FIXTURE SHAPE is `spec/s43_ca50_spells_spec.lua` (synthetic CARD_DB rows so
-- every echo figure is arithmetic, real unit rows so the rank/slot gates read
-- something, `Legacies.register(pk, "Hammerhaft's Heritage")` as the destroy
-- OBSERVABLE, the scripted door `Spells.play_spell`) plus a Bridge double that
-- records the three physical moves this file cares about.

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

describe("S44 CA-51 / CA-53: no kit and no relic leaves the game silently", function()
    local ITEM = "S44 Buckler" -- basic attachment, 1 echo
    local SECOND = "S44 Charm" -- basic attachment, 2 echo
    local RELIC = "S44 Reliquary" -- relic, 5 echo -- never fires an item event
    local FILLER = "Twin Flames" -- a real basic channel, deck ballast

    local BEARER_CARD = "Arcane Sentinel" -- unit, basic, 4 echo
    local SPIRIT_CARD = "Tragedy of Greed" -- unit, basic, 3 echo, subtype Spirit, ONE item slot

    ---Every `hammerhafts_heritage_draw` entry handed to State.enqueue_decision.
    ---THE observable for "the seat was offered a draw" -- a destroy offers none.
    local raises
    local real_enqueue

    ---Every `on_item_destroyed` payload, in order.
    local destroyed

    ---Every printToAll line, in order.
    local said

    ---What the `move_attachment_card_to_discard` double reports. Flipped to
    ---false by the example that pins the beacon on a refused move.
    local discard_move_result

    ---@param needle string
    ---@return boolean
    local function said_anything_about(needle)
        for _, line in ipairs(said) do
            if line:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    ---Every Bridge physical move this file measures.
    local discard_moves, relic_returns, banish_moves

    ---GUID -> live object. Fix round 2 / L3-fixtures-2: this file used to answer
    ---nil for EVERY guid, which silently disabled the standee branch inside
    ---`Combat.lose_relic_on_defeat` -- so the husk landed on `unit.position`
    ---whatever the call order was, and the "call this BEFORE the model is
    ---released" contract had no cover at all.
    local objects

    ---Register a positioned object under `guid`.
    ---@param guid string
    ---@param pos table {x=,y=,z=}
    ---@return table obj
    local function object_at(guid, pos)
        local here = pos
        local obj = _tts_mock.make_object({
            guid = guid,
            getPosition = function()
                return here
            end,
            setPosition = function(p)
                here = p
            end,
        })
        ---Move it, the way Bridge.return_standee_to_origin would.
        obj.move_to = function(p)
            here = p
        end
        objects[guid] = obj
        return obj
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

    ---@param list string[]
    ---@param name string
    ---@return boolean
    local function has_in(list, name)
        return count_in(list, name) > 0
    end

    ---The item names fired as a LOSS -- `reason = "destroy"`, or since S53
    ---`"defeat"` (Gift of Flesh's kit: destroyed WITH its bearer, so it pays no
    ---item mastery of its own) or `"banish"` (Deadly Bargain's un-received kit,
    ---R-S53-3: Hammerhaft paid, no mastery) -- in order. Examples that care
    ---which it was assert `fired_reasons()` as well.
    ---
    ---FILTERED ON THE REASON, because `on_item_destroyed` has TWO producers on
    ---this path and only one of them is a loss: `unequip_attachment`'s own tail
    ---fires it for the `transfer` strip as well, which is exactly the
    ---distinction CA-50 built the reason for. An unfiltered count reads every
    ---banished item twice and would be satisfied by the strip alone.
    ---@return string[]
    local function destroyed_names()
        local out = {}
        for _, data in ipairs(destroyed) do
            if data.reason == "destroy" or data.reason == "defeat" or data.reason == "banish" then
                table.insert(out, data.item_name)
            end
        end
        return out
    end

    ---Every reason `on_item_destroyed` carried, in order -- the strip's
    ---`transfer` included.
    ---@return string[]
    local function fired_reasons()
        local out = {}
        for _, data in ipairs(destroyed) do
            table.insert(out, data.reason)
        end
        return out
    end

    ---@return string[] the GUIDs the Bridge was asked to walk to a discard pile
    local function discarded_guids()
        local out = {}
        for _, mv in ipairs(discard_moves) do
            table.insert(out, mv.guid)
        end
        return out
    end

    ---@return integer
    local function husk_count()
        local n = 0
        for _ in pairs(State.husks) do
            n = n + 1
        end
        return n
    end

    ---A logical unit whose `card_name` is a REAL row -- the equip's rank cap,
    ---Gift of Flesh's mastery sum and Deadly Bargain's rank gate all read card
    ---data, and a nameless fixture makes every one of those reads nil.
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
            -- Deliberately NOT the card's own skill list: Arcane Sentinel's row
            -- carries Clumsy, which refuses every equip. Same choice
            -- s43_ca50_spells_spec makes, for the same reason.
            skills = opts.skills or {},
        }
        return uid
    end

    ---Cast through the SCRIPTED door and assert the cast was ACCEPTED. A refused
    ---cast changes nothing, which satisfies every echo assertion below vacuously.
    ---@param name string
    ---@param targets any[]
    ---@param also_in_hand? string[]
    local function cast(name, targets, also_in_hand)
        State.players.player1.hand = { name }
        for _, c in ipairs(also_in_hand or {}) do
            table.insert(State.players.player1.hand, c)
        end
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

    ---The sacrificed / banished ally, and the caster that pays for it.
    ---@param opts table `items` = { { name, guid }, ... }, `skills`
    ---@return string ally_id
    local function seed(opts)
        local caster = make_unit("s44_caster", "player1")
        local ally = make_unit("s44_ally", "player1", {
            position = { 10, 1, 0 },
            skills = opts.skills or {},
        })
        for _, entry in ipairs(opts.items or {}) do
            assert.is_true(
                EffectRegistry.equip_attachment(ally, entry.name, entry.guid),
                "PRECONDITION: " .. entry.name .. " equipped on the ally"
            )
        end
        Engagement.update()
        Actions.begin_activation(caster)
        Legacies.register("player1", "Hammerhaft's Heritage")
        State.players.player1.deck = { FILLER }
        return ally
    end

    ---A two-item ally: Man-at-Arms, ITEM (1 echo) then SECOND (2 echo), both BOUND.
    ---@return string ally_id
    local function two_item_ally()
        return seed({
            items = {
                { name = ITEM, guid = "s44_item_guid" },
                { name = SECOND, guid = "s44_second_guid" },
            },
            skills = { { name = "Man-at-Arms", level = 1 } },
        })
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
        State.players.player1.mastery = 20
        State.players.player2.mastery = 20

        Bridge._deck_guids = { player1 = nil, player2 = nil }
        Bridge._deck_objects = {}
        Bridge._in_flight_take_guids = {}
        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        Bridge.show_spell_target_buttons = function() end
        Bridge.show_attack_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end

        discard_moves, relic_returns, banish_moves = {}, {}, {}
        discard_move_result = true
        -- `discard_len` is the OBSERVABLE for "the logical insert precedes the
        -- physical dispatch" (fix round 2 / L3-fixtures-1). The real Bridge
        -- computes the card's drop HEIGHT from `#State.players[pk].discard` at
        -- call time, so swapping the two lines flings the card at the height of
        -- the card already on top -- two coincident unlocked Cards, which TTS
        -- auto-groups into a Deck. Recording only pk/name/anchor/guid cannot see
        -- that. Copied from spec/s44_ca52_spec.lua's double, which had it first.
        Bridge.move_attachment_card_to_discard = function(pk, name, anchor, guid)
            table.insert(discard_moves, {
                pk = pk,
                name = name,
                anchor = anchor,
                guid = guid,
                discard_len = #((State.players[pk] or {}).discard or {}),
            })
            return discard_move_result
        end
        Bridge.return_relic_to_deck = function(guid)
            table.insert(relic_returns, guid)
            return true
        end
        Bridge.move_card_to_banish = function(pk, guid)
            table.insert(banish_moves, { pk = pk, guid = guid })
            return true
        end

        _G.CARD_DB[ITEM] = { card_type = "attachment", name = ITEM, rank = "basic", echo_cost = 1, skills = {} }
        _G.CARD_DB[SECOND] = { card_type = "attachment", name = SECOND, rank = "basic", echo_cost = 2, skills = {} }
        _G.CARD_DB[RELIC] = { card_type = "relic", name = RELIC, rank = "unique", echo_cost = 5, skills = {} }

        -- Strict by default: the shared mock answers EVERY guid with a fresh
        -- throwaway object, so anything at all would "resolve" that is not on the
        -- table. Examples that need a live object register it with `object_at`.
        objects = {}
        _G.getObjectFromGUID = function(guid)
            return objects[guid]
        end
        _G.getAllObjects = function()
            return {}
        end
        said = {}
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end

        destroyed = {}
        Events.on("on_item_destroyed", function(data)
            table.insert(destroyed, data)
        end, { source_id = "s44_destroy_watch" })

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
        _G.CARD_DB[SECOND] = nil
        _G.CARD_DB[RELIC] = nil
    end)

    -- =========================================================
    -- CA-51 -- every exit that does not hand the kit to a Spirit.
    -- =========================================================
    describe("CA-51: Deadly Bargain's un-received kit is destroyed", function()
        ---The three assertions every un-received exit owes, shared so an exit
        ---that is fixed by accident on one path and not another cannot hide.
        local function assert_whole_kit_destroyed()
            assert.are.equal(
                1,
                count_in(State.players.player1.discard, ITEM),
                "the first item reached the discard once"
            )
            assert.are.equal(
                1,
                count_in(State.players.player1.discard, SECOND),
                "the second item reached the discard once"
            )
            assert.are.same({ ITEM, SECOND }, destroyed_names(), "each un-received item fired exactly one destroy")
            -- S53 / R-S53-3: the loss is `banish` -- banish collateral, which
            -- Hammerhaft still pays (R-S44-2) and §11 grants NO mastery for.
            assert.are.same(
                { "transfer", "transfer", "banish", "banish" },
                fired_reasons(),
                "the strip is still a transfer and the loss is a separate, explicit banish"
            )
            -- The fixture seats both at 20 mastery (before_each).
            assert.are.equal(20, State.players.player2.mastery, "a banish grants the opponent NO mastery")
            assert.are.equal(20, State.players.player1.mastery)
            assert.are.same(
                { "s44_item_guid", "s44_second_guid" },
                discarded_guids(),
                "each physical card was walked to the discard by the GUID the snapshot captured"
            )
            assert.are.equal(0, #raises, "a destroy is not a play -- no draw is offered")
            assert.are.equal(
                31,
                State.players.player1.echo,
                "30 - 2 cast + 1 + 2 Hammerhaft echo for two genuinely destroyed items"
            )
        end

        it("S92: a card the Bridge cannot move is retried, then raises Deadly Bargain retry_failed per item", function()
            discard_move_result = false
            local ally = two_item_ally()

            cast("Deadly Bargain", { ally })

            assert.are.equal(2 * (1 + #Bridge.RETRY_DELAYS), #discard_moves, "each item retried (Wait.time is inline)")
            local hits = {}
            for _, a in ipairs(State._attention_log) do
                if a.source == "Deadly Bargain" then
                    table.insert(hits, a)
                end
            end
            assert.are.equal(2, #hits)
            assert.are.equal("retry_failed", hits[1].class)
            assert.are.equal("player1", hits[1].seat)
            assert.is_true(said_anything_about("Move it by hand"))
        end)

        it("S92: the kit loop threads every card it moved into the scan's exclusion", function()
            local excludes = {}
            Bridge.move_attachment_card_to_discard = function(_pk, _name, _anchor, _guid, exclude)
                local copy = {}
                for k, v in pairs(exclude or {}) do
                    copy[k] = v and true or nil
                end
                table.insert(excludes, copy)
                return true, "moved_" .. #excludes
            end
            local ally = two_item_ally()

            cast("Deadly Bargain", { ally })

            assert.are.equal(2, #excludes)
            assert.are.same({}, excludes[1])
            assert.are.same({ moved_1 = true }, excludes[2], "the second scan cannot retake the first card")
        end)

        it("no Spirit named: both items reach the owner's discard and pay out", function()
            -- 🔴 CA-51 ITSELF, and the example the S43 pending row was holding
            -- open. Pre-S44 the snapshot was simply dropped here: the items were
            -- in no list at all and the seat was paid nothing.
            local ally = two_item_ally()

            cast("Deadly Bargain", { ally })

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was banished")
            assert.is_true(has_in(State.players.player1.banish, BEARER_CARD), "PRECONDITION: its card went to banish")
            assert_whole_kit_destroyed()
        end)

        it("a named card that is NOT a Spirit: the deploy is refused, the kit is still destroyed", function()
            -- spells.lua's `spirit_ok` gate returns EARLY -- its own exit, which
            -- is why it gets its own destroy call rather than sharing the tail.
            local ally = two_item_ally()

            cast("Deadly Bargain", { ally, "", BEARER_CARD }, { BEARER_CARD })

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was banished")
            assert_whole_kit_destroyed()
        end)

        it("a named Spirit that is NOT in hand: nothing is deployed, the kit is still destroyed", function()
            local ally = two_item_ally()

            -- S268: the scripted door now refuses this answer BEFORE the payment
            -- (Deadly Bargain's `refuse_targets`), nothing spent and nothing
            -- banished ...
            State.players.player1.hand = { "Deadly Bargain" }
            local echo0 = State.players.player1.echo
            local res = Spells.play_spell("player1", "Deadly Bargain", { ally, "", SPIRIT_CARD })
            assert.is_false(res ~= nil and res.valid == true, "S268: refused at the scripted door")
            assert.is_not_nil(State.units[ally], "S268: nothing resolved")
            assert.are.equal(echo0, State.players.player1.echo, "S268: nothing spent")
            -- ... so CA-51's resolver exit (the backstop for any door past the
            -- seam) is driven directly, the cast's 2 echo paid by hand to keep
            -- the helper's arithmetic.
            State.players.player1.echo = echo0 - 2
            Spells._resolvers["deadly_bargain"](
                Spells.DEFINITIONS["Deadly Bargain"],
                { ally, "", SPIRIT_CARD },
                "player1"
            )

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was banished")
            local spirit = nil
            for uid, u in pairs(State.units) do
                if u.card_name == SPIRIT_CARD then
                    spirit = uid
                end
            end
            assert.is_nil(spirit, "PRECONDITION: no Spirit was deployed -- the card was not in hand")
            assert_whole_kit_destroyed()
        end)

        it("a Spirit that takes one item and refuses the other destroys ONLY the refused one", function()
            -- A basic Spirit has ONE item slot and the ally is a Man-at-Arms
            -- carrying two, so the second equip is genuinely refused in normal
            -- play -- the case the old comment called deliberate. R-S44-2
            -- overrides it: what the Spirit does not take is destroyed.
            --
            -- ARITHMETIC. 30 - 2 cast - the Spirit's echo (S266) + 2 for the
            -- refused Charm.
            local ally = two_item_ally()

            cast("Deadly Bargain", { ally, "", SPIRIT_CARD }, { SPIRIT_CARD })

            local spirit = nil
            for uid, u in pairs(State.units) do
                if u.card_name == SPIRIT_CARD then
                    spirit = uid
                end
            end
            assert.is_not_nil(spirit, "PRECONDITION: the Spirit was deployed")
            assert.are.same({ ITEM }, State.units[spirit].attachments, "the Spirit received the first item only")

            assert.are.equal(0, count_in(State.players.player1.discard, ITEM), "the RECEIVED item is not destroyed")
            assert.are.equal(1, count_in(State.players.player1.discard, SECOND), "the REFUSED item is")
            assert.are.same({ SECOND }, destroyed_names(), "and fires exactly once")
            assert.are.same({ "transfer", "transfer", "banish" }, fired_reasons(), "R-S53-3: the refusal is a banish")
            assert.are.equal(20, State.players.player2.mastery, "a banish grants the opponent NO mastery")
            assert.are.same(
                { "s44_second_guid" },
                discarded_guids(),
                "only the refused card is walked to the discard pile"
            )
            assert.are.equal(0, #raises, "the transfer is not a play and the destroy offers no draw")
            -- S266 (owner ruling 2026-12-18, R-17): minus the Spirit's own echo.
            assert.are.equal(
                30 - CARD_DB[SPIRIT_CARD].echo_cost,
                State.players.player1.echo,
                "30 - 2 cast - the Spirit + 2 for the refused Charm"
            )
        end)

        it("🔴 R-S44-6: a relic no Spirit receives goes to the RELIC DECK, not out of the game", function()
            -- 🔴 REVIEW ROUND 1, L4-rules-1. The relic is NOT discarded -- it
            -- belongs to the relic deck, not to a seat's discard pile, and
            -- `fire_item_destroyed` is relic-gated INSIDE, so the two skips
            -- agree and the seat is never paid 5 echo for it. That much was
            -- already right. What was WRONG is what happened instead of a
            -- discard: nothing. The strip had already taken the relic off the
            -- ally, `_destroy_unreceived_kit`'s `not is_relic` gate sent it
            -- nowhere, and no husk, no `State.relic_deck` push and no
            -- `Bridge.return_relic_to_deck` followed -- so the relic left the
            -- game. `Endgame.check_win_conditions` counts equipped relics over
            -- `State.units`, so losing one can hand the OPPONENT an instant
            -- relic_dominance win on the caster's own turn.
            --
            -- RULING R-S44-6: it returns to the BOTTOM of the relic deck with a
            -- husk at the ally's position -- §11's destination -- and NO mastery
            -- penalty, because §11's −10 is defeat-scoped and a banish is not a
            -- defeat. `Combat.lose_relic_on_defeat` grows an `opts` argument for
            -- exactly that one difference.
            --
            -- ARITHMETIC. 30 - 2 cast + 1 for the Buckler = 29. The relic pays
            -- nothing, on either side of the gate.
            local ally = seed({
                items = {
                    { name = ITEM, guid = "s44_item_guid" },
                    { name = RELIC, guid = "s44_relic_guid" },
                },
            })

            cast("Deadly Bargain", { ally })

            assert.are.equal(1, count_in(State.players.player1.discard, ITEM), "the item is destroyed")
            assert.are.equal(0, count_in(State.players.player1.discard, RELIC), "the relic is NOT")
            assert.are.same({ ITEM }, destroyed_names(), "and only the item fires")
            assert.are.same({ "s44_item_guid" }, discarded_guids(), "only the item's card is walked to a discard")
            assert.are.equal(29, State.players.player1.echo, "30 - 2 cast + 1 for the Buckler only")

            assert.are.equal(
                RELIC,
                State.relic_deck[#State.relic_deck],
                "the relic's NAME is at the bottom of the relic deck -- it did not leave the game"
            )
            assert.are.same(
                { "s44_relic_guid" },
                relic_returns,
                "and its CARD is returned to the deck box by the binding the snapshot captured"
            )
            -- S45 fix round: the relic beacons take their event WORD from the
            -- caller (`opts.event_label`). Every one of them said "defeated" until
            -- now, on a path that BANISHES the ally -- three of
            -- `Combat.lose_relic_on_defeat`'s five callers (S46 added
            -- Demanifest) are not defeats.
            assert.is_true(
                said_anything_about("to deck on carrier banish"),
                "the physical-return line must say what actually happened to the carrier: " .. table.concat(said, " | ")
            )
            assert.is_false(said_anything_about("on carrier defeat"), "and must not call a banish a defeat")

            assert.are.equal(1, husk_count(), "a husk stands where the carrier was banished")
            local husk = nil
            for _, h in pairs(State.husks) do
                husk = h
            end
            assert.are.same({ 10, 1, 0 }, husk.position, "at the ally's position, not the origin")
            assert.are.equal(
                -- S121: July 2026 RB p17 "When a unit equipped with a relic is defeated (or removed from the
                -- battlefield for any other reason) ... the unit's owner loses 10 mastery."
                10,
                State.players.player1.mastery,
                "S121: the -10 applies -- a banish is a removal from the battlefield (RB p17)"
            )
        end)

        it("the husk lands on a KEYED position too, not at {nil,nil,nil}", function()
            -- 🔴 FIX ROUND 3 ADDENDUM. `unit.position` is shape-tolerant in this
            -- engine: every forced move -- Knockback, Pull, Teleport -- leaves
            -- the keyed `{x=,y=,z=}` form behind, while the rest of the code
            -- writes the `{x,y,z}` array. The relic arm handed `ally.position`
            -- to `Combat.lose_relic_on_defeat` RAW, and the helper skips its own
            -- normalisation when `death_pos` is already a table -- so
            -- `Endgame.spawn_husk`'s `position[1]/[2]/[3]` read nothing and the
            -- husk spawned with a lost position. combat.lua's own capture runs
            -- `Movement.xyz` for precisely this reason.
            --
            -- Live reachability: any relic carrier that was ever pushed before
            -- its seat cast Deadly Bargain on it.
            local ally = seed({ items = { { name = RELIC, guid = "s44_relic_guid" } } })
            State.units[ally].position = { x = 7, y = 1, z = -4 }

            cast("Deadly Bargain", { ally })

            assert.are.equal(1, husk_count(), "PRECONDITION: a husk was spawned")
            local husk = nil
            for _, h in pairs(State.husks) do
                husk = h
            end
            assert.are.same(
                { 7, 1, -4 },
                husk.position,
                "the keyed shape must be normalised to the array Endgame.spawn_husk indexes"
            )
        end)

        it("the control: a Spirit that CAN take the relic still takes it -- no husk, no relic deck", function()
            -- MEASURED, and it is why the relic cannot simply be routed to the
            -- deck at the strip: `Spells._reequip_snapshot` applies NO relic
            -- filter, and `EffectRegistry.equip_attachment`'s slot check gates a
            -- relic only on `relic_count >= 1`. A freshly deployed Spirit holds
            -- none, so it RECEIVES the relic today. The relic's fate is
            -- therefore unknown until after `_reequip_snapshot` has run, exactly
            -- like every other entry in the snapshot.
            local ally = seed({ items = { { name = RELIC, guid = "s44_relic_guid" } } })

            cast("Deadly Bargain", { ally, "", SPIRIT_CARD }, { SPIRIT_CARD })

            local spirit = nil
            for uid, u in pairs(State.units) do
                if u.card_name == SPIRIT_CARD then
                    spirit = uid
                end
            end
            assert.is_not_nil(spirit, "PRECONDITION: the Spirit was deployed")
            assert.are.same({ RELIC }, State.units[spirit].attachments, "the Spirit inherited the relic")
            assert.are.same({}, State.relic_deck, "so nothing was returned to the relic deck")
            assert.are.same({}, relic_returns, "and no card was walked there")
            assert.are.equal(0, husk_count(), "and no husk was spawned")
            assert.are.equal(20, State.players.player1.mastery, "and no penalty either way")
        end)

        it("the ANCHOR is the ally's unit card, captured before it flies to the banish pile", function()
            -- 🔴 REVIEW ROUND 1, L4-rules-2 / L5-drift-1. This mirror used to
            -- pass `nil`, on the stated premise that "there is no honest anchor
            -- -- the ally's card is already on the banish pile". That premise is
            -- FALSE: `Bridge.move_attachment_card_to_discard`'s own contract says
            -- the anchor is the unit card's PRE-MOVE position and that
            -- "attachments are locked, so even after the unit card has been
            -- smooth-moved to discard the attachment still sits at this anchor
            -- until we move it". With nil, path 2 -- the name-and-position scan,
            -- the ONLY route for an item with no bound GUID -- returns false
            -- before it starts, so an unbound item got a discard entry while its
            -- locked card stayed at the banished ally's dock.
            local card_obj = object_at("s44_ally_card", { x = 12, y = 1, z = 3 })
            local ally = seed({ items = { { name = ITEM, guid = "s44_item_guid" } } })
            State.units[ally].card_guid = "s44_ally_card"

            cast("Deadly Bargain", { ally })

            assert.are.equal(1, #discard_moves, "PRECONDITION: the item's card was dispatched once")
            assert.is_not_nil(discard_moves[1].anchor, "an anchor must be passed -- nil makes the scan unreachable")
            assert.are.same(
                card_obj.getPosition(),
                discard_moves[1].anchor,
                "and it is the ally's unit-card position, read while the card was still parked"
            )
        end)

        it("the Spirit-refusal arm passes NO anchor -- the Spirit's card now holds that slot", function()
            -- 🔴 WRITTEN BECAUSE THE MUTATION CAME BACK GREEN. Fix round 2's G7
            -- deleted the `kit_anchor = nil` on the deploy arm and the whole
            -- suite stayed green (5970/0) -- the one line in this change that
            -- narrows rather than widens had no cover at all.
            --
            -- THE HAZARD IT GUARDS. On every other exit the anchor is the
            -- banished ally's dock and nothing else is there. Here the Spirit
            -- has just been deployed INTO the slot the ally vacated, so the
            -- anchor names the SPIRIT's dock -- and
            -- `Bridge.move_attachment_card_to_discard`'s scan matches by name
            -- within TOL_X, so on a Spirit wearing an identically-named copy it
            -- would fling the card the Spirit IS wearing onto the discard pile.
            -- A refused entry with a bound GUID takes path 1 and needs no
            -- anchor; an unbound one stays the logical-only move it already was.
            object_at("s44_ally_card", { x = 12, y = 1, z = 3 })
            local ally = two_item_ally()
            State.units[ally].card_guid = "s44_ally_card"

            cast("Deadly Bargain", { ally, "", SPIRIT_CARD }, { SPIRIT_CARD })

            assert.are.equal(1, #discard_moves, "PRECONDITION: only the REFUSED item was dispatched")
            assert.are.equal(SECOND, discard_moves[1].name, "PRECONDITION: and it is the one the Spirit turned down")
            assert.is_nil(
                discard_moves[1].anchor,
                "no anchor on this arm -- it would now name the Spirit's own dock, not the banished ally's"
            )
        end)

        it("a refused physical move says so, instead of vanishing silently", function()
            -- The discard list would otherwise name a card that is still locked
            -- on the battlefield, with nothing in chat. The defeat sweep prints
            -- for exactly this outcome; this path printed nothing at all.
            local ally = seed({ items = { { name = ITEM, guid = "s44_item_guid" } } })
            discard_move_result = false

            cast("Deadly Bargain", { ally })

            assert.are.equal(
                1,
                count_in(State.players.player1.discard, ITEM),
                "PRECONDITION: the logical half still happened -- the item IS destroyed"
            )
            assert.is_true(
                said_anything_about("[Deadly Bargain]"),
                "a physical half that did not happen must be reported"
            )
            assert.is_true(said_anything_about(ITEM), "and the line must name the card that is still on the table")
        end)

        it("the item reaches the discard with NO physical Bridge at all", function()
            -- 🔴 FIX ROUND 4. The independent verifier's mutation 38b moved the
            -- logical insert INSIDE the `if Bridge and
            -- Bridge.move_attachment_card_to_discard then` guard -- still ahead
            -- of the dispatch, so the ordering example below is correctly
            -- unmoved by it, and the whole suite stayed green (5976/0).
            --
            -- WHAT IT ACTUALLY BREAKS is not the order but the INDEPENDENCE of
            -- the two halves: with the insert re-parented into that guard, a
            -- seat with no physical layer -- headless, a Deck-Importer game, or
            -- any host where the primitive is absent -- loses the item from the
            -- ENGINE too. It is destroyed off the ally and then reaches no pile
            -- at all, which is CA-51 reopened by the back door in exactly the
            -- world where nothing on the table could show it.
            --
            -- Every other example in this file stubs the primitive, so the
            -- guard is always true and none of them can see this. This one
            -- removes it.
            Bridge.move_attachment_card_to_discard = nil
            local ally = two_item_ally()

            cast("Deadly Bargain", { ally })

            assert.are.equal(
                1,
                count_in(State.players.player1.discard, ITEM),
                "the LOGICAL half does not depend on the physical one"
            )
            assert.are.equal(1, count_in(State.players.player1.discard, SECOND), "for either item")
            assert.are.same({ ITEM, SECOND }, destroyed_names(), "and the destroy still fires for both")
            assert.are.equal(
                31,
                State.players.player1.echo,
                "30 - 2 cast + 1 + 2 Hammerhaft echo -- the seat is paid whether or not a card moved"
            )
        end)

        it("the logical insert precedes the physical dispatch", function()
            -- 🔴 REVIEW ROUND 1, L3-fixtures-1. `Bridge.move_attachment_card_to_discard`
            -- computes the card's drop HEIGHT from `#State.players[pk].discard`
            -- at call time, so the insert has to land first or the card is flung
            -- at the height of the card already on top: two coincident unlocked
            -- Cards, which TTS auto-groups into a Deck. Swapping the two lines
            -- left the whole suite green before this example existed.
            local ally = two_item_ally()

            cast("Deadly Bargain", { ally })

            assert.are.equal(2, #discard_moves, "PRECONDITION: both items were dispatched")
            assert.are.equal(
                1,
                discard_moves[1].discard_len,
                "the first item is already IN the discard when its card is dispatched"
            )
            assert.are.equal(2, discard_moves[2].discard_len, "and the second stacks one higher")
        end)

        it("an ally carrying nothing changes no pile", function()
            local ally = seed({ items = {} })

            cast("Deadly Bargain", { ally })

            -- The spell's OWN card reaches the discard on resolution, so the
            -- pile is not empty -- what must be absent is any attachment.
            assert.are.same({ "Deadly Bargain" }, State.players.player1.discard, "an empty kit inserts nothing")
            assert.are.same({}, discard_moves, "and moves no card")
            assert.are.same({}, destroyed_names(), "and fires nothing")
            assert.are.equal(28, State.players.player1.echo, "30 - 2 cast, and nothing was destroyed")
        end)
    end)

    -- =========================================================
    -- CA-51's plumbing: _reequip_snapshot now REPORTS what it refused.
    -- =========================================================
    describe("Spells._reequip_snapshot reports its refusals", function()
        it("returns the entries it could not equip, with their GUIDs intact", function()
            local bearer = make_unit("s44_bearer", "player1") -- basic: ONE item slot
            local snapshot = {
                { name = ITEM, guid = "s44_item_guid" },
                { name = SECOND, guid = "s44_second_guid" },
            }

            local refused = Spells._reequip_snapshot(bearer, snapshot)

            assert.are.same({ ITEM }, State.units[bearer].attachments, "PRECONDITION: only the first fits")
            assert.are.same({ { name = SECOND, guid = "s44_second_guid" } }, refused, "the refused entry is reported")
        end)

        it("reports the WHOLE snapshot when there is no unit to receive it", function()
            -- A dropped kit is the defect this return value exists to prevent;
            -- an unresolvable receiver is the one case where the caller most
            -- needs to hear that nothing landed.
            local snapshot = { { name = ITEM, guid = "s44_item_guid" } }

            local refused = Spells._reequip_snapshot(nil, snapshot)

            assert.are.same(snapshot, refused, "nothing was equipped, so everything is refused")
        end)

        it("returns an empty list when everything is received", function()
            local bearer = make_unit("s44_bearer", "player1", { skills = { { name = "Man-at-Arms", level = 1 } } })
            local refused = Spells._reequip_snapshot(bearer, {
                { name = ITEM, guid = "s44_item_guid" },
                { name = SECOND, guid = "s44_second_guid" },
            })
            assert.are.same({}, refused, "two slots, two items, nothing refused")
        end)
    end)

    -- =========================================================
    -- CA-53 -- Gift of Flesh is a defeat, so §11 Losing Relics applies.
    -- =========================================================
    describe("CA-53: Gift of Flesh on a relic-bearer", function()
        it("its items reach the discard with NO physical Bridge either", function()
            -- The sibling of the CA-51 example above, and the same shape in
            -- source: `table.insert(...discard, ...)` OUTSIDE the `if Bridge`
            -- guard, then the dispatch inside it. Re-parenting the insert into
            -- that guard would cost a headless seat the item logically as well
            -- as physically, and nothing measured it on this path either.
            Bridge.move_attachment_card_to_discard = nil
            local ally = seed({ items = { { name = ITEM, guid = "s44_item_guid" } } })

            cast("Gift of Flesh", { ally })

            assert.are.equal(
                1,
                count_in(State.players.player1.discard, ITEM),
                "the LOGICAL half does not depend on the physical one"
            )
            assert.are.same({ ITEM }, destroyed_names(), "and the destroy still fires")
            -- S53 / CA-30: as reason `defeat` -- Gift of Flesh is a defeat, and
            -- its half-award already counted this item.
            assert.are.same({ "defeat" }, fired_reasons())
        end)

        it("spawns the husk where the STANDEE stands, not where the model is parked afterwards", function()
            -- 🔴 REVIEW ROUND 1, L3-fixtures-2. This file answered nil for every
            -- GUID, so `Combat.lose_relic_on_defeat`'s standee branch never ran
            -- and the husk landed on `unit.position` whatever the call order
            -- was. The ordering contract the resolver states -- "BEFORE
            -- `Spells._release_unit_model` on purpose: the helper reads the death
            -- position off the bound standee, and the release parks that standee
            -- back at its tray slot" -- therefore had no cover: moving the call
            -- below the release left the whole suite green while the husk
            -- spawned AT THE TRAY.
            --
            -- The standee here is deliberately NOT at `unit.position`: physics
            -- settles a model a little off its logical square, and the husk is
            -- supposed to land where the player SAW the unit die.
            local standee = object_at("guid_s44_ally", { x = 10.4, y = 1.2, z = -0.3 })
            Bridge.return_standee_to_origin = function(guid)
                -- What the real one does: parks the model back in its tray.
                if objects[guid] then
                    objects[guid].move_to({ x = -40, y = 1, z = -40 })
                end
                return true
            end

            local ally = seed({ items = { { name = RELIC, guid = "s44_relic_guid" } } })

            cast("Gift of Flesh", { ally })

            assert.are.equal(1, husk_count(), "PRECONDITION: a husk was spawned")
            local husk = nil
            for _, h in pairs(State.husks) do
                husk = h
            end
            assert.are.same(
                { 10.4, 1.2, -0.3 },
                husk.position,
                "the husk stands where the standee stood, so the call must precede the park"
            )
            assert.are.same(
                { x = -40, y = 1, z = -40 },
                standee.getPosition(),
                "PRECONDITION: and the model really was parked afterwards -- otherwise this proves nothing"
            )
        end)

        it("pays the relic penalty, returns the card, spawns a husk and decks the relic", function()
            -- ARITHMETIC. Gift of Flesh costs 1. Its own payout is
            -- floor(mastery/2) where mastery = the unit's 4 plus the Buckler's 1
            -- plus the Reliquary's 5 = 10, so floor(10/2) = 5. Hammerhaft adds
            -- the Buckler's 1 (the relic pays nothing, on either side of the
            -- gate). Echo: 30 - 1 + 5 + 1 = 35. Mastery: the OPPONENT gains 5;
            -- the owner still loses the full RELIC_CARRIER_MASTERY_PENALTY --
            -- the card's "half" clause modifies the opponent's GAIN only.
            local ally = seed({
                items = {
                    { name = ITEM, guid = "s44_item_guid" },
                    { name = RELIC, guid = "s44_relic_guid" },
                },
            })

            cast("Gift of Flesh", { ally })

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was sacrificed")
            assert.are.equal(
                20 - Config.RELIC_CARRIER_MASTERY_PENALTY,
                State.players.player1.mastery,
                "the carrier's owner loses the relic penalty -- Gift of Flesh IS a defeat"
            )
            -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no attachment
            -- term
            assert.are.equal(22, State.players.player2.mastery, "and the opponent still gains only half (of the unit)")
            assert.are.same(
                { "s44_relic_guid" },
                relic_returns,
                "the relic CARD is returned to the deck by its binding"
            )
            assert.are.equal(1, husk_count(), "a husk stands where the carrier fell")
            local husk = nil
            for _, h in pairs(State.husks) do
                husk = h
            end
            assert.are.same({ 10, 1, 0 }, husk.position, "at the death position, not the origin")
            assert.are.equal(RELIC, State.relic_deck[#State.relic_deck], "the relic name is at the BOTTOM of the deck")
            assert.are.equal(0, count_in(State.players.player1.discard, RELIC), "and NOT in the seat's discard")
            assert.are.equal(1, count_in(State.players.player1.discard, ITEM), "the non-relic item still is")
            -- S121: July 2026 RB p16 -- half of the UNIT's cost (4 / 2 = 2), no kit term.
            assert.are.equal(32, State.players.player1.echo, "30 - 1 cast + 2 half-mastery + 1 Hammerhaft")
        end)

        it("a bearer with no relic pays no penalty and spawns no husk", function()
            -- ARITHMETIC. mastery = 4 + 1 = 5, half = 2: 30 - 1 + 2 + 1 = 32.
            local ally = seed({ items = { { name = ITEM, guid = "s44_item_guid" } } })

            cast("Gift of Flesh", { ally })

            assert.are.equal(20, State.players.player1.mastery, "no relic, no penalty")
            assert.are.equal(22, State.players.player2.mastery, "the opponent still gains half")
            assert.are.same({}, relic_returns, "nothing is returned to the relic deck")
            assert.are.equal(0, husk_count(), "and no husk is spawned")
            assert.are.same({}, State.relic_deck, "the relic deck is untouched")
            assert.are.equal(32, State.players.player1.echo, "30 - 1 cast + 2 half-mastery + 1 Hammerhaft")
        end)
    end)

    -- =========================================================
    -- The extraction itself. The defeat sweep and Gift of Flesh now share one
    -- implementation of §11; these pin the helper's own contract.
    -- =========================================================
    describe("Combat.lose_relic_on_defeat", function()
        it("reports false and touches nothing for a unit with no relic", function()
            local uid = make_unit("s44_plain", "player1")
            EffectRegistry.equip_attachment(uid, ITEM, "s44_item_guid")

            local lost = Combat.lose_relic_on_defeat(uid, State.units[uid])

            assert.is_false(lost, "an item is not a relic")
            assert.are.equal(20, State.players.player1.mastery, "no penalty")
            assert.are.equal(0, husk_count(), "no husk")
        end)

        it("reports false for a missing unit rather than throwing", function()
            -- Both production callers hand it a live table, so this guard is
            -- defensive -- and an unmeasured defensive guard is indistinguishable
            -- from a broken one.
            local lost
            assert.has_no.errors(function()
                lost = Combat.lose_relic_on_defeat("s44_gone", nil)
            end)
            assert.is_false(lost, "nothing to lose")
        end)

        it("uses a death position handed to it in place of reading the unit's own", function()
            local uid = make_unit("s44_carrier", "player1", { position = { 10, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(uid, RELIC, "s44_relic_guid"))

            local lost = Combat.lose_relic_on_defeat(uid, State.units[uid], { 3, 2, 7 })

            assert.is_true(lost, "the relic was lost")
            local husk = nil
            for _, h in pairs(State.husks) do
                husk = h
            end
            assert.is_not_nil(husk, "a husk was spawned")
            assert.are.same({ 3, 2, 7 }, husk.position, "at the position the caller supplied")
        end)
    end)

    -- =========================================================
    -- The class: a registry-BYPASSING removal of the ACTIVE unit froze the seat.
    -- Round 1 closed Gift of Flesh; round 3 closed Deadly Bargain and made the
    -- teardown one shared helper.
    -- =========================================================
    describe("removing the ACTIVE unit hands the turn on", function()
        -- 🔴 FOUND LIVE, on a real game, driving CA-53: Gift of Flesh cast from
        -- the Skirmisher's own activation, TARGETING THE SKIRMISHER. The defeat
        -- half was right (−10 to the caster, half to the opponent, the relic
        -- card to the deck bottom, the items discarded) and then NEITHER SEAT
        -- COULD ACT: `State.current_activation` still named the dead unit,
        -- `State.pending_decision` was nil, the queue was empty, the phase was
        -- still "action".
        --
        -- THE CAUSE, verified in source. `Combat._finalize_defeat` tears the
        -- activation down when the unit it is killing IS the active unit
        -- (combat.lua, `if State.current_activation and
        -- State.current_activation.unit_id == unit_id then` -- records
        -- `State.activation_order.last_player = unit.owner`, then nils
        -- `State.current_activation`). Gift of Flesh deliberately does NOT route
        -- through `Combat.process_defeat`, and it recorded only
        -- `defeated_allies` -- so the spell tail's
        -- `Phases._handoff_if_activation_ended(pk, { queue = true })` saw a LIVE
        -- activation, returned false, and `_drain_granted_actions` ->
        -- `Phases._prompt_action(...)` early-returned silently on a unit that
        -- was gone. R-21's "every terminal reachable after a kill", with the
        -- kill being the caster's own.
        --
        -- DRIVEN THROUGH THE REAL DOOR, not the resolver: the freeze is in the
        -- TAIL that runs after the resolver returns, so a `Spells.play_spell`
        -- call cannot see it. `Phases._action_execute` is what the
        -- `action_choose_action` button resolves to, and `UI_Decision.resolve`
        -- is what answers the target picker it raises.

        ---Activate the ally ITSELF, with an enemy on the table so the opponent
        ---has something left to activate.
        ---@param opts table
        ---@return string ally_id
        local function seed_self_activated(opts)
            local ally = make_unit("s44_ally", "player1", {
                position = { 10, 1, 0 },
                skills = opts.skills or {},
            })
            make_unit("s44_enemy", "player2", { position = { 30, 1, 0 } })
            for _, entry in ipairs(opts.items or {}) do
                assert.is_true(
                    EffectRegistry.equip_attachment(ally, entry.name, entry.guid),
                    "PRECONDITION: " .. entry.name .. " equipped on the ally"
                )
            end
            Engagement.update()
            Actions.begin_activation(ally)
            State.players.player1.deck = { FILLER }
            return ally
        end

        ---Cast the way a seat does: the action button, then the target picker.
        ---@param card_name string
        ---@param target_id string
        ---@param also_in_hand? string[]
        local function drive(card_name, target_id, also_in_hand)
            State.players.player1.hand = { card_name }
            for _, c in ipairs(also_in_hand or {}) do
                table.insert(State.players.player1.hand, c)
            end
            Phases._action_execute({ action = "spell", card_name = card_name })
            local picker = State.pending_decision
            assert.is_not_nil(picker, "PRECONDITION: the spell-target picker was raised")
            assert.are.equal(
                "action_select_spell_target",
                picker.type,
                "PRECONDITION: and it is the target picker, not a refusal"
            )
            UI_Decision.resolve({ target_id = target_id })
        end

        ---@param card_name string
        ---@param target_id string
        local function drive_gift_of_flesh(target_id)
            drive("Gift of Flesh", target_id)
        end

        it("the seat is not frozen: the activation is torn down and the next seat is prompted", function()
            local ally = seed_self_activated({
                items = { { name = ITEM, guid = "s44_item_guid" } },
            })

            drive_gift_of_flesh(ally)

            assert.is_nil(State.units[ally], "PRECONDITION: the active unit really was sacrificed")
            -- THE DEFECT FIRST, the mechanism second: an empty slot beside an
            -- empty queue and a live "action" phase is the table nobody could
            -- act on. The teardown below is only how it is reached.
            assert.is_not_nil(
                State.pending_decision,
                "THE FREEZE: no prompt, an empty queue and a live phase is a table nobody can act on"
            )
            assert.are.equal(0, #(State._decision_queue or {}), "and nothing is waiting behind it either")
            assert.is_nil(
                State.current_activation,
                "the activation of a unit that no longer exists must not survive the cast"
            )
            assert.are.equal(
                "action_select_unit",
                State.pending_decision.type,
                "the hand-off must raise the NEXT seat's activation pick"
            )
            assert.are.equal(
                "player2",
                State.pending_decision.player_key,
                "and address it to the seat that still has an activation left"
            )
            assert.are.equal(
                "player1",
                State.activation_order.last_player,
                "the seat bookkeeping Actions.end_activation would have done -- it cannot, the unit is gone"
            )
        end)

        it("the control: sacrificing a NON-active ally leaves the caster's own activation running", function()
            -- The same door, one target over. Without this the fix could be
            -- "tear the activation down on every Gift of Flesh", which would end
            -- the caster's turn for it every time it eats an ally.
            local caster = make_unit("s44_caster", "player1")
            local ally = make_unit("s44_ally", "player1", { position = { 10, 1, 0 } })
            make_unit("s44_enemy", "player2", { position = { 30, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(ally, ITEM, "s44_item_guid"))
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { FILLER }

            drive_gift_of_flesh(ally)

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was sacrificed")
            assert.is_not_nil(State.current_activation, "the CASTER's activation is not over")
            assert.are.equal(caster, State.current_activation.unit_id, "and it is still the caster's")
            assert.is_not_nil(State.pending_decision, "the caster keeps the slot")
            assert.are.equal(
                "action_choose_action",
                State.pending_decision.type,
                "and is asked what to do next, not handed off"
            )
            assert.are.equal("player1", State.pending_decision.player_key)
        end)

        it("🔴 THE THIRD DOOR: Deadly Bargain banishing the ACTIVE unit hands the turn on", function()
            -- 🔴 FOUND LIVE ON THE FINAL BUILD, and it is the class fix round 1
            -- named in its own Concerns rather than a new discovery. Deadly
            -- Bargain cast from Cabra's activation, targeting Cabra, no Spirit:
            -- R-S44-6 did everything it was built to do -- `State.relic_deck`
            -- 11 -> 12 with the Tempest Scepter last, a husk at Cabra's square,
            -- mastery unchanged, the Ring of Vitality in the discard -- and then
            -- neither seat could act. `State.current_activation` still named the
            -- banished Cabra, `pending_decision` was nil, the queue was empty.
            --
            -- SAME CAUSE AS GIFT OF FLESH, third site: a removal that bypasses
            -- `Combat.process_defeat` also bypasses `Combat._finalize_defeat`,
            -- which is where the activation teardown lives. A banish is not even
            -- a defeat, which is exactly why nobody looked for it here.
            --
            -- ROUND 3 CLOSED THE CLASS rather than adding a fourth copy: all
            -- three registry-bypassing removals now call one file-local
            -- `_end_activation_if_active`.
            local ally = seed_self_activated({
                items = { { name = ITEM, guid = "s44_item_guid" } },
            })

            drive("Deadly Bargain", ally)

            assert.is_nil(State.units[ally], "PRECONDITION: the active unit really was banished")
            assert.is_true(
                has_in(State.players.player1.banish, BEARER_CARD),
                "PRECONDITION: and its card went to the banish pile"
            )
            assert.is_not_nil(
                State.pending_decision,
                "THE FREEZE: no prompt, an empty queue and a live phase is a table nobody can act on"
            )
            assert.are.equal(0, #(State._decision_queue or {}), "and nothing is waiting behind it either")
            assert.is_nil(
                State.current_activation,
                "the activation of a unit that no longer exists must not survive the cast"
            )
            assert.are.equal(
                "action_select_unit",
                State.pending_decision.type,
                "the hand-off must raise the NEXT seat's activation pick"
            )
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.are.equal("player1", State.activation_order.last_player)
        end)

        it("the control: banishing a NON-active ally leaves the caster's own activation running", function()
            local caster = make_unit("s44_caster", "player1")
            local ally = make_unit("s44_ally", "player1", { position = { 10, 1, 0 } })
            make_unit("s44_enemy", "player2", { position = { 30, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(ally, ITEM, "s44_item_guid"))
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { FILLER }

            drive("Deadly Bargain", ally)

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was banished")
            assert.is_not_nil(State.current_activation, "the CASTER's activation is not over")
            assert.are.equal(caster, State.current_activation.unit_id, "and it is still the caster's")
            assert.is_not_nil(State.pending_decision, "the caster keeps the slot")
            assert.are.equal(
                "action_choose_action",
                State.pending_decision.type,
                "and is asked what to do next, not handed off"
            )
            assert.are.equal("player1", State.pending_decision.player_key)
        end)

        it("the SPIRIT arm: a Spirit deployed in the active unit's place does NOT inherit its turn", function()
            -- ASKED FOR EXPLICITLY IN THE FIX BRIEF, and the answer is the
            -- interesting half. The teardown runs BEFORE the Spirit block (it
            -- sits next to `State.units[ally_id] = nil`, matching combat.lua's
            -- order), so by the time `Spells._deploy_unit` runs
            -- `State.current_activation` is already nil.
            --
            -- Nothing on the deploy path reads it back: `_deploy_unit` sets the
            -- Spirit's own `exhausted` flag from its opts and never consults the
            -- activation, and `_reequip_snapshot` only equips. So the Spirit
            -- arrives EXHAUSTED and un-activated, the banished unit's turn is
            -- over, and the seat is handed on -- which is the right answer under
            -- the rules (a unit deployed mid-turn does not get the dead unit's
            -- activation), and is what would have happened anyway had the
            -- teardown been placed after the Spirit block.
            local ally = seed_self_activated({
                items = { { name = ITEM, guid = "s44_item_guid" } },
            })

            -- The full walk, not just slot 1. Deadly Bargain has THREE slots and
            -- the third one only raises a picker when the hand actually holds a
            -- Spirit -- which is why the sibling examples above, whose hand holds
            -- the spell alone, resolve on one answer.
            State.players.player1.hand = { "Deadly Bargain", SPIRIT_CARD }
            Phases._action_execute({ action = "spell", card_name = "Deadly Bargain" })
            assert.are.equal("action_select_spell_target", State.pending_decision.type, "PRECONDITION: slot 1")
            UI_Decision.resolve({ target_id = ally })
            -- Slot 2 (a unit from the discard) has no candidate and is skipped.
            assert.are.equal(
                "action_select_spell_slot_card_name",
                State.pending_decision.type,
                "PRECONDITION: slot 3 -- the Spirit to deploy in the ally's place"
            )
            UI_Decision.resolve({ card_name = SPIRIT_CARD })

            local spirit = nil
            for uid, u in pairs(State.units) do
                if u.card_name == SPIRIT_CARD then
                    spirit = uid
                end
            end
            assert.is_not_nil(spirit, "PRECONDITION: the Spirit was deployed in the banished unit's place")
            assert.are.same({ ITEM }, State.units[spirit].attachments, "PRECONDITION: and inherited the kit")

            assert.is_nil(State.current_activation, "the banished unit's activation is over")
            assert.is_not_nil(State.pending_decision, "and the seat is not frozen")
            -- S121: July 2026 RB p10 "Units enter play refreshed."
            assert.is_false(
                State.units[spirit].exhausted,
                "S121: the Spirit arrives REFRESHED -- and (above) it did not inherit the dead unit's turn"
            )
        end)
    end)
end)
