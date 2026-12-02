-- S45 / CA-55: DECREE OF VALCARIS' REFUSED KIT HAS A DESTINATION.
--
-- 🔴 THE DEFECT. `_resolvers["decree_of_valcaris"]` returns an ally to its
-- owner's hand and deploys a replacement in its place, carrying the kit across
-- with `Spells._reequip_snapshot(new_id, snap_attachments)`. That helper has
-- reported its REFUSALS since S44 / CA-51 -- the second item of a two-item ally
-- replaced by a one-slot basic, a relic on a Clumsy replacement -- and this call
-- site dropped the report on the floor. The refused item was then in no unit's
-- attachments, no hand, no deck and no discard, with its physical card left
-- docked under a unit card that had already flown to the hand zone. When the
-- deploy itself failed (`new_id == nil`) the helper was not even called, so the
-- WHOLE snapshot went the same way.
--
-- S44 saw this and stopped: the comment it left said the site "DELIBERATELY
-- STOPS SHORT" because Decree is NOT Deadly Bargain's case -- that ally is
-- BANISHED and its dock is gone, while this one is returned to HAND and could be
-- redeployed under the refused card. The session owner filed the open question
-- as CA-55.
--
-- RULING R-S45-1:
--   * a refused NON-RELIC goes to the OWNER'S HAND. The ally itself went to
--     hand; its unreceived kit follows it. Logical insert first, then
--     `Bridge.move_card_to_hand(owner, guid)`, and a physical half that did not
--     happen prints, exactly as `_destroy_unreceived_kit` does for the banish.
--   * a refused RELIC never reaches a hand -- it belongs to the relic deck. It
--     takes R-S44-6's destination, `Combat.lose_relic_on_defeat` with
--     `penalty = false` (a return to hand is not a defeat, and §11's -10 is
--     defeat-scoped).
--   * `new_id == nil` -> the whole snapshot is refused, which is what
--     `Spells._reequip_snapshot` already answers for a non-string unit_id. The
--     call is therefore UNCONDITIONAL, so there is one definition of "refused".
--   * NO `returned` item event is fired for these: the strip above already said
--     `transfer`, a transfer-then-return nets nothing for a Hammerhaft's
--     Heritage seat, and `unequip_attachment` has already run.
--
-- FIXTURE SHAPE is `spec/s44_ca51_ca53_spec.lua` (synthetic CARD_DB item rows so
-- every echo figure is arithmetic, real unit rows so the rank and slot gates read
-- something, `Legacies.register(pk, "Hammerhaft's Heritage")` as the item-event
-- OBSERVABLE, `EffectRegistry.equip_attachment` with guids asserted as
-- PRECONDITIONS) plus `spec/s45_decree_active_spec.lua`'s real-door drive
-- (`Phases._action_execute` + both pickers), which one example here uses so the
-- refusal is measured on the path a seat actually takes.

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

describe("S45 CA-55: the kit Decree of Valcaris' replacement refuses", function()
    local ITEM = "S45 Buckler" -- basic attachment, 1 echo
    local SECOND = "S45 Charm" -- basic attachment, 2 echo
    local RELIC = "S45 Reliquary" -- relic, 5 echo -- never fires an item event
    local FILLER = "Twin Flames" -- a real basic channel, deck ballast

    local ITEM_GUID = "s45_item_guid"
    local SECOND_GUID = "s45_second_guid"
    local RELIC_GUID = "s45_relic_guid"

    -- 🔴 THE THREE REAL UNIT ROWS, AND WHY EACH ONE. Decree reads CARD_DB on both
    -- sides of its rank gate and `EffectRegistry.equip_attachment` reads the
    -- receiver's skills for its slot count, so every one of these is load-bearing
    -- and none of them is invented:
    --  * ALLY_CARD -- basic, so a basic replacement clears `repl_rank > ally_rank`.
    --    Its own row carries Clumsy, which `make_unit` deliberately does NOT copy
    --    (same choice s43/s44/s45_decree_active make) -- the ally must be able to
    --    hold the kit it is going to lose.
    --  * ONE_SLOT_CARD -- basic, ONE skill (Onslaught): no Man-at-Arms, so
    --    `max_items` is 1, and no Clumsy, so the FIRST item is accepted. That is
    --    what makes the refusal of the second REAL rather than assumed.
    --  * CLUMSY_CARD -- basic, and its row carries Clumsy, which refuses EVERY
    --    equip including a relic. A fresh deploy holds no relic, so
    --    `relic_count >= 1` can never refuse one (s44 measured exactly that) and
    --    Clumsy is the only way a replacement turns a relic down.
    local ALLY_CARD = "Arcane Sentinel" -- unit, basic, 4 echo
    local ONE_SLOT_CARD = "Disgraced Kinship" -- unit, basic, 3 echo, one item slot
    local CLUMSY_CARD = "Stitched Corpse" -- unit, basic, 2 echo, Clumsy

    ---Every `hammerhafts_heritage_draw` entry handed to State.enqueue_decision.
    ---THE observable for "the seat was offered a draw" -- a transfer offers none.
    local raises
    local real_enqueue

    ---The real `Spells._deploy_unit`, restored in after_each -- one example
    ---replaces it to reach the failed-deploy arm.
    local real_deploy

    ---Every `on_item_destroyed` / `on_item_equipped` payload, in order.
    local destroyed, equipped_events

    ---Every printToAll line, in order.
    local said

    ---Every Bridge physical move this file measures.
    local hand_moves, relic_returns, dock_moves

    ---What the `move_card_to_hand` double reports. Flipped to false by the
    ---example that pins the beacon on a refused move.
    local hand_move_result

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

    ---Every reason `on_item_destroyed` carried, in order.
    ---@return string[]
    local function destroyed_reasons()
        local out = {}
        for _, data in ipairs(destroyed) do
            table.insert(out, data.reason)
        end
        return out
    end

    ---Every reason `on_item_equipped` carried, in order.
    ---@return string[]
    local function equipped_reasons()
        local out = {}
        for _, data in ipairs(equipped_events) do
            table.insert(out, data.reason)
        end
        return out
    end

    ---Forget every item event fired so far.
    ---
    ---The FIXTURE's own `EffectRegistry.equip_attachment` calls are three-arg and
    ---carry no reason, so they default to `play` -- correctly: seeding a kit onto
    ---an ally IS a play. Measured: without this the equip census reads
    ---`{ "play", "play", "transfer" }`. Called immediately before the cast so the
    ---census that follows is the CAST's, and so a reason the resolver stops firing
    ---cannot be masked by a setup fire of the same word.
    local function forget_item_events()
        destroyed, equipped_events = {}, {}
    end

    ---@return string[] the GUIDs the Bridge was asked to walk to a hand zone
    local function handed_guids()
        local out = {}
        for _, mv in ipairs(hand_moves) do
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

    ---The unit id of the single unit on the table carrying `card_name`.
    ---@param card_name string
    ---@return string|nil
    local function find_deployed(card_name)
        for uid, u in pairs(State.units) do
            if u.card_name == card_name then
                return uid
            end
        end
        return nil
    end

    ---A logical unit whose `card_name` is a REAL row -- Decree reads the ally's
    ---rank out of CARD_DB on both sides of its gate, and a nameless fixture makes
    ---every one of those reads nil.
    ---@param uid string
    ---@param owner string
    ---@param opts? table
    ---@return string uid
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_name = opts.card_name or ALLY_CARD,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = 20,
            max_health = 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
            -- Deliberately NOT the card's own skill list: Arcane Sentinel's row
            -- carries Clumsy, which refuses every equip.
            skills = opts.skills or {},
        }
        return uid
    end

    ---The ally that returns to hand, plus a caster to pay for the cast.
    ---@param opts table `items` = { { name, guid }, ... }, `skills`, `position`
    ---@return string ally_id
    local function seed(opts)
        local caster = make_unit("s45_caster", "player1")
        local ally = make_unit("s45_ally", "player1", {
            position = opts.position or { 10, 1, 0 },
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
    ---
    ---Man-at-Arms is GRANTED rather than found on a card: it is the cheapest real
    ---way for any ally to hold two items, and s44's kit fixture does the same.
    ---@return string ally_id
    local function two_item_ally()
        local ally = seed({
            items = {
                { name = ITEM, guid = ITEM_GUID },
                { name = SECOND, guid = SECOND_GUID },
            },
            skills = { { name = "Man-at-Arms", level = 1 } },
        })
        assert.are.same(
            { ITEM, SECOND },
            State.units[ally].attachments,
            "PRECONDITION: the ally really holds BOTH items -- one slot cannot refuse what was never equipped"
        )
        return ally
    end

    ---Cast through the SCRIPTED door and assert the cast was ACCEPTED. A refused
    ---cast changes nothing, which satisfies every assertion below vacuously.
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

    ---Cast the way a seat does: the action button, then BOTH pickers. Lifted from
    ---spec/s45_decree_active_spec.lua, where it is the whole point of the file.
    ---@param ally_id string
    ---@param replacement string
    local function drive_decree(ally_id, replacement)
        State.players.player1.hand = { "Decree of Valcaris", replacement }
        Phases._action_execute({ action = "spell", card_name = "Decree of Valcaris" })
        assert.is_not_nil(State.pending_decision, "PRECONDITION: the spell-target picker was raised")
        assert.are.equal(
            "action_select_spell_target",
            State.pending_decision.type,
            "PRECONDITION: slot 1 -- the ally that returns to hand, not a refusal"
        )
        UI_Decision.resolve({ target_id = ally_id })
        assert.is_not_nil(State.pending_decision, "PRECONDITION: the ally pick advanced to the replacement pick")
        assert.are.equal(
            "action_select_spell_slot_card_name",
            State.pending_decision.type,
            "PRECONDITION: slot 2 -- the replacement unit from the caster's hand"
        )
        UI_Decision.resolve({ card_name = replacement })
    end

    ---The replacement deployed in the ally's place, asserted to exist and to hold
    ---exactly `held`.
    ---@param card_name string
    ---@param held string[]
    ---@return string new_id
    local function assert_replacement_holds(card_name, held)
        local new_id = find_deployed(card_name)
        assert.is_string(new_id, "PRECONDITION: the replacement was deployed")
        assert.are.same(held, State.units[new_id].attachments, "PRECONDITION: and this is what it accepted")
        return new_id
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

        hand_moves, relic_returns, dock_moves = {}, {}, {}
        hand_move_result = true
        -- `hand_len` is the OBSERVABLE for "the logical insert precedes the
        -- physical dispatch". The hand zone's own drop height does not depend on
        -- `#hand`, so unlike the discard mirror this ordering has no physical
        -- consequence -- but it is the house rule at every other pile site and a
        -- site that reads differently is the one a later reader mistrusts.
        Bridge.move_card_to_hand = function(pk, guid)
            local snapshot = {}
            for _, c in ipairs((State.players[pk] or {}).hand or {}) do
                table.insert(snapshot, c)
            end
            table.insert(hand_moves, { pk = pk, guid = guid, hand_at_call = snapshot })
            return hand_move_result
        end
        Bridge.return_relic_to_deck = function(guid)
            table.insert(relic_returns, guid)
            return true
        end
        Bridge.move_card_to_attachment_slot = function(uid, guid, index)
            table.insert(dock_moves, { uid = uid, guid = guid, index = index })
            return true
        end

        _G.CARD_DB[ITEM] = { card_type = "attachment", name = ITEM, rank = "basic", echo_cost = 1, skills = {} }
        _G.CARD_DB[SECOND] = { card_type = "attachment", name = SECOND, rank = "basic", echo_cost = 2, skills = {} }
        -- ⚠️ `rank` / `echo_cost` are NOT on any real relic row (`Umbral Cloak`,
        -- lua/cards.lua, carries `card_type`, `name` and `skills` only). Nothing on
        -- these paths reads either field -- Decree's rank gate reads the
        -- REPLACEMENT's row, and the cast's echo is the spell's -- so they cannot
        -- move a result here; they are left for symmetry with the two attachment
        -- rows above. If a relic gate is ever written against `rank`, this fixture
        -- would give it a fake pass: drop the two fields then.
        _G.CARD_DB[RELIC] = { card_type = "relic", name = RELIC, rank = "unique", echo_cost = 5, skills = {} }

        -- Strict by default, the s44/s45 choice: the shared mock answers EVERY
        -- guid with a fresh throwaway object, so anything at all would "resolve"
        -- that is not on the table.
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end
        said = {}
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end

        destroyed, equipped_events = {}, {}
        Events.on("on_item_destroyed", function(data)
            table.insert(destroyed, data)
        end, { source_id = "s45_destroy_watch" })
        Events.on("on_item_equipped", function(data)
            table.insert(equipped_events, data)
        end, { source_id = "s45_equip_watch" })

        raises = {}
        real_enqueue = State.enqueue_decision
        State.enqueue_decision = function(entry)
            if type(entry) == "table" and entry.type == "hammerhafts_heritage_draw" then
                table.insert(raises, entry)
            end
            return real_enqueue(entry)
        end
        real_deploy = Spells._deploy_unit
    end)

    after_each(function()
        State.enqueue_decision = real_enqueue
        Spells._deploy_unit = real_deploy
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
    -- The non-relic refusal: it follows the ally into the hand.
    -- =========================================================
    describe("a refused NON-RELIC follows the ally into the owner's hand", function()
        it("🔴 CA-55: the one-slot replacement takes item 1, and item 2 is in the HAND", function()
            -- 🔴 CA-55 ITSELF. Pre-S45 the Charm was in no unit's attachments, no
            -- hand, no deck and no discard, and its card stayed docked under a
            -- unit card that had flown to the hand zone.
            --
            -- ARITHMETIC. 30 - 6 for the cast and nothing else: a transfer pays
            -- no Hammerhaft echo and a return is not a destroy.
            local ally = two_item_ally()

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was returned to hand")
            assert_replacement_holds(ONE_SLOT_CARD, { ITEM })

            assert.are.same(
                { ALLY_CARD, SECOND },
                State.players.player1.hand,
                "the hand holds the returned ally's card AND the item its replacement could not take -- "
                    .. "counted in full so the 'exactly once' below is honest"
            )
            assert.are.equal(1, count_in(State.players.player1.hand, SECOND), "the refused item is there exactly once")
            assert.are.equal(
                0,
                count_in(State.players.player1.discard, SECOND),
                "and it is NOT destroyed -- this ally went to hand, it was not banished"
            )
            assert.are.equal(0, count_in(State.players.player1.discard, ITEM), "nor is the item that WAS received")
            assert.are.equal(24, State.players.player1.echo, "30 - 6 for the cast, and no item echo either way")
        end)

        it("its CARD is walked to the hand zone once, by the GUID the snapshot captured", function()
            local ally = two_item_ally()

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            -- EXACTLY ONE CALL, and the ally's own unit card is why that has to be
            -- said out loud: `Spells._release_unit_model(ally, "hand")` dispatches
            -- it through this SAME primitive, and it is silent here only because
            -- the fixture leaves `card_guid` unset (the normal state for a unit
            -- whose printed card was never bound). So this list is the ITEM's move
            -- and nothing else.
            assert.are.equal(
                1,
                #hand_moves,
                "ONE call, counted as a CALL. 🔴 MEASURED: `handed_guids()` alone cannot see a call made with a "
                    .. "nil guid, because `table.insert(out, nil)` appends nothing -- dropping the guid gate in "
                    .. "the resolver left the whole suite green until this line existed"
            )
            assert.are.same(
                { SECOND_GUID },
                handed_guids(),
                "the refused card is the only thing walked to the hand zone"
            )
            assert.are.equal(1, #dock_moves, "and the RECEIVED item's card went to the replacement's dock, not a hand")
            assert.are.equal(ITEM_GUID, dock_moves[1].guid, "by its own binding")
            assert.is_true(
                has_in(hand_moves[1].hand_at_call, SECOND),
                "the logical insert precedes the physical dispatch -- the hand ALREADY named the card when the "
                    .. "Bridge was called, the house order at every pile site in the engine"
            )
        end)

        it("driven through the REAL door -- the action button and both pickers", function()
            -- The scripted door above cannot see the tail that runs after the
            -- resolver returns, and CA-55's sibling (the S45 freeze) lived in
            -- exactly that tail. Same refusal, same hand, one door over.
            local caster = make_unit("s45_caster", "player1")
            local ally = make_unit("s45_ally", "player1", {
                position = { 10, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            make_unit("s45_enemy", "player2", { position = { 30, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(ally, ITEM, ITEM_GUID))
            assert.is_true(EffectRegistry.equip_attachment(ally, SECOND, SECOND_GUID))
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { FILLER }

            drive_decree(ally, ONE_SLOT_CARD)

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was returned to hand")
            assert_replacement_holds(ONE_SLOT_CARD, { ITEM })
            assert.are.equal(
                1,
                count_in(State.players.player1.hand, SECOND),
                "the refused item reached the hand on the path a seat actually takes"
            )
            assert.are.same({ SECOND_GUID }, handed_guids(), "and its card was walked there")
        end)

        it("an UNBOUND refusal is a logical-only move, and it SAYS the card is untracked", function()
            -- `Spells._snapshot_attachments` normalises the `""` sentinel to nil,
            -- so an item equipped without a GUID -- a Deck-Importer game, a card
            -- with no printed copy -- arrives here with nothing to move. The
            -- logical half must still happen and the physical half must not be
            -- attempted.
            --
            -- 🔴 BUT IT MUST NOT BE SILENT, and the first cut of this example
            -- pinned the silence as correct (S45 review, lens 2 MAJOR-3).
            -- "Unbound" is not exotic: it is the state of EVERY attachment
            -- equipped via Barter or Call to Arms (combat.lua:~1613 says so
            -- outright -- both are DECK-sourced, so no GUID exists to bind at the
            -- moment of the equip). A Barter'd item refused by a one-slot
            -- replacement therefore leaves its physical card docked at the
            -- departed ally's anchor -- now under the REPLACEMENT's own card --
            -- while the seat's hand lists it. There is no by-name hand primitive
            -- to fall back on (`Bridge.move_card_to_hand` is GUID-only), so the
            -- line is the whole remedy. `_destroy_unreceived_kit`'s S44 doc block
            -- exists because its own name-and-position scan is "the ONLY route
            -- for an item with no bound GUID"; this path has no such route, which
            -- makes saying so more important, not less.
            local ally = seed({
                items = {
                    { name = ITEM, guid = ITEM_GUID },
                    { name = SECOND, guid = "" },
                },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            assert_replacement_holds(ONE_SLOT_CARD, { ITEM })
            assert.are.equal(1, count_in(State.players.player1.hand, SECOND), "the logical insert still happens")
            assert.are.equal(
                0,
                #hand_moves,
                "but the Bridge is NOT CALLED -- counted as a call, not as a guid: a call made with a nil guid "
                    .. "records nothing in `handed_guids()` and the real Bridge would answer false to it, which "
                    .. "would then print the FAILED-MOVE line for an item that never had a card"
            )
            assert.is_true(
                said_anything_about("[Decree of Valcaris]"),
                "an untracked card is reported -- the hand names a card nothing can move"
            )
            assert.is_true(said_anything_about(SECOND), "and the line names the card")
            assert.is_true(said_anything_about("no card GUID"), "and says WHY it was not moved")
            assert.is_false(
                said_anything_about("could not be moved"),
                "but NOT as a failed move -- nothing was attempted, and the two outcomes need different lines"
            )
        end)

        it("a refused physical move says so, instead of vanishing silently", function()
            -- The hand would otherwise name a card still locked at the old dock,
            -- with nothing in chat. `_destroy_unreceived_kit` prints for exactly
            -- this outcome on the banish side.
            local ally = two_item_ally()
            hand_move_result = false

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            assert.are.equal(
                1,
                count_in(State.players.player1.hand, SECOND),
                "PRECONDITION: the logical half still happened -- the item IS in the hand"
            )
            assert.is_true(said_anything_about("[Decree of Valcaris]"), "a physical half that did not happen is said")
            assert.is_true(said_anything_about(SECOND), "and the line names the card that is still on the table")
            assert.is_true(said_anything_about("player1"), "and the seat whose hand is now one card short physically")
        end)

        it("fires NO item event for the refusal -- the strip already said transfer", function()
            -- 🔴 THE ONE THING THIS PATH MUST NOT DO. A `returned` fire here would
            -- pair a transfer with a return and net a Hammerhaft's Heritage seat
            -- nothing while looking like two events; a `destroy` would pay it 2
            -- echo for a card that is sitting in its own hand. And
            -- `unequip_attachment` has ALREADY run for every entry in the
            -- snapshot -- there is no second unequip to carry a word.
            local ally = two_item_ally()
            forget_item_events()

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            assert.are.same(
                { "transfer", "transfer" },
                destroyed_reasons(),
                "both strips, and NOTHING else -- no destroy and no returned for the refused item"
            )
            assert.are.same(
                { "transfer" },
                equipped_reasons(),
                "one re-equip, also a transfer -- the refused item equips nothing at all"
            )
            assert.are.equal(0, #raises, "a transfer is not a play: no draw is offered")
            assert.are.equal(24, State.players.player1.echo, "and no echo is paid for anything but the cast")
        end)
    end)

    -- =========================================================
    -- The relic refusal: §11's destination, not a hand.
    -- =========================================================
    describe("a refused RELIC takes §11's destination", function()
        ---An ally carrying one item and one relic, and a replacement with Clumsy,
        ---which refuses BOTH.
        ---@return string ally_id
        local function relic_ally()
            local ally = seed({
                items = {
                    { name = ITEM, guid = ITEM_GUID },
                    { name = RELIC, guid = RELIC_GUID },
                },
            })
            assert.are.same(
                { ITEM, RELIC },
                State.units[ally].attachments,
                "PRECONDITION: the ally holds the item AND the relic"
            )
            return ally
        end

        it("🔴 R-S44-6 applies here too: the relic reaches the relic deck, never the hand", function()
            -- A relic in a player's HAND is not a state this game has: relics are
            -- claimed from the relic deck and returned to it. So the hand rule
            -- above cannot be the whole ruling, and the alternative -- leaving it
            -- where it fell -- is what CA-55 IS: the strip has already taken it
            -- off the ally, so it would be in no unit, no pile and not in
            -- `State.relic_deck`, i.e. out of the game.
            -- `Endgame.check_win_conditions` counts equipped relics over
            -- `State.units`, so losing one can hand the OPPONENT an instant
            -- relic_dominance win on the caster's own turn.
            --
            -- ⚠️ ONE ARM OF THAT DESTINATION IS NOT A GUARANTEE, and this
            -- paragraph used to read as though it were (S45 review, lens 5 J1).
            -- `Combat.lose_relic_on_defeat` spawns the husk FIRST and mirrors only
            -- what the spawn actually did (R-S45-2), so on the one arm where
            -- `Endgame.spawn_husk` REFUSES -- tray populated and every husk in use
            -- -- nothing moves at all: neither deck changes, the card stays at the
            -- ally's former dock anchor, and the relic is then in NO engine list
            -- until a husk is freed. That is the same "out of the game" state this
            -- example argues against, and it is still the right ruling, because the
            -- alternative is the CA-56 desync: pushing the name while no husk
            -- exists makes the logical deck permanently one ahead of the physical
            -- one, silently and for the rest of the game. R-S45-2 trades a silent
            -- permanent desync for a visible one-card mess, and the engine says so
            -- in one amber line naming the relic, its card and the unit.
            --
            -- AND IT IS UNREACHABLE IN HONEST PLAY, which is why it is a residue
            -- rather than a defect. Every relic a unit CARRIES came off a husk
            -- claim (`Endgame.claim_relic` -> `Endgame.remove_husk`, which frees
            -- the standee back to the tray), so "husks in use + live carriers" is
            -- always the §3.3 pool of 4: a relic loss can only happen while a
            -- carrier exists, and that carrier's own claim already freed the husk
            -- this spawn needs. Only a SEEDED relic -- a spec fixture, or a
            -- `State.add_test_unit` with an `attachments` list, which is exactly
            -- how `spec/s45_ca56_spec.lua` reaches the arm -- can put a fifth relic
            -- in play and find the tray full.
            local ally = relic_ally()

            cast("Decree of Valcaris", { ally, CLUMSY_CARD }, { CLUMSY_CARD })

            assert_replacement_holds(CLUMSY_CARD, {})

            assert.are.equal(
                RELIC,
                State.relic_deck[#State.relic_deck],
                "the relic's NAME is at the bottom of the relic deck -- it did not leave the game"
            )
            assert.are.same(
                { RELIC_GUID },
                relic_returns,
                "and its CARD is returned to the deck box by the binding the snapshot captured"
            )
            assert.is_false(has_in(State.players.player1.hand, RELIC), "a relic never goes to a hand")
            assert.are.equal(0, count_in(State.players.player1.discard, RELIC), "nor to a discard pile")
            -- S45 fix round: the relic beacons take their event WORD from the
            -- caller. This ally went to its owner's HAND, and every one of those
            -- lines said "defeated" until now -- a seat that Decreed a relic
            -- carrier read "Carrier deployed_N defeated" about a unit it was
            -- holding in its hand.
            assert.is_true(
                said_anything_about("to deck on carrier return to hand"),
                "the physical-return line says what happened to the carrier: " .. table.concat(said, " | ")
            )
            assert.is_false(said_anything_about("on carrier defeat"), "and a return to hand is not a defeat")

            assert.are.same({ ITEM_GUID }, handed_guids(), "only the non-relic item's card is walked to the hand zone")
            assert.are.equal(1, count_in(State.players.player1.hand, ITEM), "and the item itself is in the hand")

            assert.are.equal(1, husk_count(), "a husk stands where the carrier stood")
            local husk = nil
            for _, h in pairs(State.husks) do
                husk = h
            end
            -- 🔴 BESIDE THE REPLACEMENT, NOT UNDER IT (S45 review, lens 2
            -- BLOCKER-1, measured). The refusal spawns the husk at the ally's
            -- square -- which is the square the REPLACEMENT was just deployed on.
            -- `Movement.has_clear_charge_path` clamps its projection parameter to
            -- [0,1], so a blocker sitting AT the origin measures distance 0 and
            -- blocks EVERY destination: the replacement could then neither Move
            -- nor Charge anywhere until the husk was removed (only a 2-AP Shift
            -- escapes, `Movement.validate_shift` skips unit/husk hits). Deadly
            -- Bargain cannot reach this -- no Spirit-subtype card in CARD_DB has
            -- Clumsy, and a fresh Spirit always accepts a relic -- so Decree + a
            -- Clumsy basic is the first path that puts a model and a husk on one
            -- point, and a seat can choose it deliberately.
            local new_id = find_deployed(CLUMSY_CARD)
            assert.are_not.same(
                { 10, 1, 0 },
                husk.position,
                "the husk must NOT be dropped on the square the replacement is standing on"
            )
            assert.are.same({ 10, 1, 2 }, husk.position, "the first free point on Endgame's 2\" compass ring")
            assert.is_true(
                Movement.to_inches(Movement.distance(husk.position, State.units[new_id].position)) <= 3.2,
                'and still AT the death spot for §12 purposes -- a claim is rim-to-rim within 1" of the husk, '
                    .. "so the displacement has to be small enough that the same ground reaches it"
            )
            local step = Movement.validate_move(new_id, { 11, 1, 0 })
            assert.is_true(
                step.valid,
                "and the replacement can still move: it was IMMOBILE before this fix (reason: "
                    .. tostring(step.reason)
                    .. ")"
            )
            assert.are.equal(
                -- S121: July 2026 RB p17 "When a unit equipped with a relic is defeated (or removed from the
                -- battlefield for any other reason) ... the unit's owner loses 10 mastery."
                10,
                State.players.player1.mastery,
                "S121: the -10 applies -- a return to hand is a removal from the battlefield (RB p17)"
            )
            assert.are.equal(24, State.players.player1.echo, "30 - 6: a relic pays no Hammerhaft echo either")
        end)

        it("the husk lands on a KEYED position too, not at {nil,nil,nil}", function()
            -- `unit.position` is shape-tolerant in this engine: every forced move
            -- -- Knockback, Pull, Teleport -- leaves the keyed `{x=,y=,z=}` form
            -- behind, while the rest of the code writes the `{x,y,z}` array.
            -- `Endgame.spawn_husk` indexes `[1] [2] [3]` and
            -- `Combat.lose_relic_on_defeat` SKIPS its own normalisation when
            -- `death_pos` is already a table, so handing it `ally.position` RAW
            -- spawns the husk with a lost position. Live reachability: any relic
            -- carrier that was ever pushed before its seat Decreed it.
            local ally = relic_ally()
            State.units[ally].position = { x = 7, y = 1, z = -4 }

            cast("Decree of Valcaris", { ally, CLUMSY_CARD }, { CLUMSY_CARD })

            assert.are.equal(1, husk_count(), "PRECONDITION: a husk was spawned")
            local husk = nil
            for _, h in pairs(State.husks) do
                husk = h
            end
            -- Displaced one ring step off the replacement's square, exactly as the
            -- example above -- so what this pins is that the ARRAY reached
            -- `Endgame.spawn_husk` at all.
            -- ⚠️ S46 correction: this pins `Endgame.free_husk_position_near`'s
            -- OWN normalisation (it reads its input through `Movement.xyz` and
            -- always returns an array), NOT Decree's `{ Movement.xyz(snap_position) }`
            -- line -- measured: replacing that line with the raw `snap_position`
            -- leaves this example green, because the helper normalises the keyed
            -- shape itself. Decree's own normalisation only matters when the
            -- helper is absent.
            assert.are.same(
                { 7, 1, -2 },
                husk.position,
                "the keyed shape must be normalised to the array Endgame.spawn_husk indexes"
            )
        end)

        it("the control: a replacement that CAN take the relic still takes it", function()
            -- MEASURED, and it is why the relic cannot simply be routed to the
            -- deck at the strip: `Spells._reequip_snapshot` applies NO relic
            -- filter and `equip_attachment`'s slot check gates a relic only on
            -- `relic_count >= 1`, which a fresh deploy never trips. The relic's
            -- fate is unknown until `_reequip_snapshot` has answered.
            local ally = seed({ items = { { name = RELIC, guid = RELIC_GUID } } })

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            assert_replacement_holds(ONE_SLOT_CARD, { RELIC })
            assert.are.same({}, State.relic_deck, "so nothing was returned to the relic deck")
            assert.are.same({}, relic_returns, "and no card was walked there")
            assert.are.equal(0, husk_count(), "and no husk was spawned")
            assert.are.equal(20, State.players.player1.mastery, "and no penalty either way")
            assert.are.same(
                { ALLY_CARD },
                State.players.player1.hand,
                "the hand holds the ally's card and nothing else"
            )
        end)
    end)

    -- =========================================================
    -- The deploy that fails: the WHOLE snapshot is refused.
    -- =========================================================
    describe("a FAILED deploy refuses the whole snapshot", function()
        it("🔴 every item follows the ally into the hand, not one of them onto the floor", function()
            -- The worst of the four shapes and the only one S44 could not even
            -- see: with `new_id == nil` the old code never CALLED
            -- `_reequip_snapshot`, so the whole kit went nowhere at once. Reached
            -- live by a replacement whose CARD_DB row the deploy cannot map (a
            -- Deck-Importer game, a renamed card); stubbed here because
            -- `Spells._deploy_unit`'s own refusals are all gated upstream by the
            -- resolver's card_type check.
            local ally = two_item_ally()
            Spells._deploy_unit = function()
                return nil
            end

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            assert.is_nil(State.units[ally], "PRECONDITION: the ally still left the table")
            assert.is_nil(find_deployed(ONE_SLOT_CARD), "PRECONDITION: and nothing was deployed in its place")
            assert.are.same(
                { ALLY_CARD, ITEM, SECOND },
                State.players.player1.hand,
                "the ally's card and its ENTIRE kit are in the hand, in snapshot order"
            )
            assert.are.same({ ITEM_GUID, SECOND_GUID }, handed_guids(), "and both cards were walked to the hand zone")
            assert.are.same({}, dock_moves, "nothing was docked -- there is no unit to dock onto")
            assert.are.equal(0, count_in(State.players.player1.discard, ITEM), "nothing was destroyed")
            assert.are.equal(0, count_in(State.players.player1.discard, SECOND), "on either card")
        end)

        it("a relic in that snapshot still goes to the relic deck (husk beside the replacement)", function()
            -- Same exit, the other destination -- so the failed deploy cannot be
            -- fixed by "send the snapshot to the hand" alone.
            local ally = seed({ items = { { name = RELIC, guid = RELIC_GUID } } })
            Spells._deploy_unit = function()
                return nil
            end

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            assert.are.equal(RELIC, State.relic_deck[#State.relic_deck], "the relic reached the relic deck")
            assert.are.same({ RELIC_GUID }, relic_returns, "and its card was walked there")
            assert.is_false(has_in(State.players.player1.hand, RELIC), "and not into the hand")
            assert.are.equal(1, husk_count(), "with a husk beside where the carrier stood")
            local husk = nil
            for _, h in pairs(State.husks) do
                husk = h
            end
            -- Displaced even though the deploy failed and the square is EMPTY:
            -- the arm asks for free ground beside the death spot unconditionally,
            -- because it cannot know which of its own two outcomes happened, and
            -- a husk 2" off the body is the same claim for §12 either way.
            assert.are.same({ 10, 1, 2 }, husk.position)
        end)
    end)

    -- =========================================================
    -- The helper the relic arm leans on, on its own.
    -- =========================================================
    describe("Endgame.free_husk_position_near", function()
        ---A bare logical unit at `pos`, with no guid, so `Bridge.get_base_radius`
        ---answers its 0.75" FALLBACK_BASE_RADIUS_INCHES -- the radius live play
        ---reads for a full-size standee.
        ---@param uid string
        ---@param pos table
        local function blocker(uid, pos)
            State.units[uid] = {
                card_name = ALLY_CARD,
                owner = "player1",
                position = pos,
                health = 20,
                max_health = 20,
                attachments = {},
                attachment_guids = {},
                stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
                skills = {},
            }
        end

        it("walks the compass ring in order and takes the first free point", function()
            -- Nothing on the table at all: the very first candidate (N, 2") wins,
            -- so the ORDER is pinned and not just the outcome.
            assert.are.same({ 0, 1, 2 }, Endgame.free_husk_position_near({ 0, 1, 0 }))
        end)

        it("skips the candidates a model is standing on -- two blocked, the third taken", function()
            -- Clearance is unit_radius + husk_radius + 0.2 = 0.75 + 0.4 + 0.2 =
            -- 1.35". Candidate 1 is N (0, +2) and candidate 2 is NE (+1.41,
            -- +1.41); the blockers sit on both. Candidate 3 is E (+2, 0), which is
            -- 1.53" from the NE blocker -- clear, and the first one that is.
            blocker("ring_n", { 0, 1, 2 })
            blocker("ring_ne", { 1.41, 1, 1.41 })

            assert.are.same({ 2, 1, 0 }, Endgame.free_husk_position_near({ 0, 1, 0 }))
        end)

        it("sees a HUSK as a blocker too, and reads a KEYED position", function()
            -- Two terms of the same gate, each of which a mutation can kill on its
            -- own: the `State.husks` loop (a husk is not in `State.units`), and the
            -- shape-tolerant read (`Movement.xyz`, not raw `pos[1]`). A forced move
            -- -- Knockback, Pull, Teleport -- leaves the keyed form behind, and a
            -- raw index would read nil and treat the blocker as absent.
            State.husks["keyed_husk"] = { position = { x = 0, y = 1, z = 2 }, active = true }
            blocker("ring_ne", { 1.41, 1, 1.41 })

            assert.are.same(
                { 2, 1, 0 },
                Endgame.free_husk_position_near({ 0, 1, 0 }),
                'a husk 0" from candidate 1 must block it (2 x 0.4 + 0.2 = 1.0" of clearance is required)'
            )
        end)

        it("returns the point it was given, and says so, when the whole ring is unusable", function()
            -- Reached through the bounds half rather than by seeding sixteen
            -- blockers: every candidate is >= 2" away, so a 1"-square battlefield
            -- rejects all sixteen. `Movement.clamp_to_bounds` and every deploy
            -- clamp read the same table.
            local saved_bounds = Config.BATTLEFIELD_BOUNDS
            Config.BATTLEFIELD_BOUNDS = { min_x = -1, max_x = 1, min_z = -1, max_z = 1 }
            finally(function()
                Config.BATTLEFIELD_BOUNDS = saved_bounds
            end)

            assert.are.same({ 0, 1, 0 }, Endgame.free_husk_position_near({ 0, 1, 0 }))
            assert.is_true(
                said_anything_about("No free ground for a husk"),
                "a husk placed ON a model is a recoverable nuisance, but a SILENT one is not: "
                    .. "lines seen: "
                    .. table.concat(said, " | ")
            )
        end)

        it("hands back an unreadable position untouched instead of inventing one", function()
            -- `{nil, nil, nil}` is what `Combat.lose_relic_on_defeat` produces from
            -- an unreadable `unit.position`, and it beacons for that itself. Doing
            -- arithmetic on it would throw; defaulting it to the origin would
            -- relocate the husk silently, which is the bug that comment warns of.
            local lost = { nil, nil, nil }
            local ok, out = pcall(Endgame.free_husk_position_near, lost)

            assert.is_true(ok, "an unreadable position must not throw: " .. tostring(out))
            assert.are.equal(lost, out, "the SAME table comes back")
        end)
    end)
end)
