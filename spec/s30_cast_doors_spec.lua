-- S30 Package A: the five cast doors that did not walk `target_slots`.
--
-- THE DEFECT. S29 built a typed multi-slot answer protocol
-- (Phases._walk_target_slots) and wired it into exactly ONE of the six doors a
-- spell can be cast through -- Phases._action_spell. The other five gate on
-- `def.target_filter` alone, so a spell reached through them silently drops
-- every slot after the first. Measured: a RECALLED "Shatter" deals its 2 damage
-- and keeps the target's item, while a normally-cast Shatter destroys it. The
-- same card obeys two different rules depending on which door it came through.
--
-- Every test here drives the REAL door -- the same function the button's global
-- calls -- and answers each pending decision the way a seat click would. A test
-- that called Spells.play_spell with a hand-built targets array could not see
-- this bug at all: the doors are the thing under test, not the resolvers.
--
-- Shatter is the probe throughout because it is `rank = "basic"` (so both the
-- Spell Recall and the Runefold listings offer it), its slot 2 is an ITEM slot
-- (so "the walk happened" is observable as an attachment leaving a unit rather
-- than merely as a second prompt appearing), and its slot 1 is a plain unit
-- pick that every door can raise.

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

describe("S30 cast doors", function()
    ---Captured HERE, in the describe body, because the before_each below stubs
    ---it out -- the F10 test needs the REAL sweeper.
    local real_clear_unit_buttons = Bridge.clear_unit_buttons

    ---Every Bridge.move_card_to_hand dispatch, in order. A non-empty list means
    ---Bridge.release_spell_drop fired.
    local returned
    ---Every printToAll message, in order.
    local said

    ---Did any printed message contain this substring? (Idiom borrowed from
    ---spec/s30_drop_paths_spec.lua: "the seat was told" is a separate claim
    ---from "a decision was raised", and a recovery owes both.)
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

    ---Build a unit whose stats.hp agrees with max_health -- a fixture where they
    ---disagree looks harmless until an attachment triggers a stat recompute, and
    ---then a health assertion is measuring the recompute, not the damage.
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

    ---Answer the decision currently on screen, the way a seat click would.
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---Assert what is on screen. The is_not_nil half matters: on the pre-fix
    ---code every door CASTS at the first answer and leaves nothing pending, so
    ---a bare `.type` read would report a nil-index error instead of naming the
    ---slot that never opened.
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    local function carries(uid, item_name)
        for _, n in ipairs((State.units[uid] and State.units[uid].attachments) or {}) do
            if n == item_name then
                return true
            end
        end
        return false
    end

    local function has_in(list, name)
        for _, c in ipairs(list or {}) do
            if c == name then
                return true
            end
        end
        return false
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
        returned = {}
        said = {}
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Bridge is snapshot/restored by _tts_mock, so these cannot leak.
        Bridge.move_card_to_hand = function(pk, guid)
            table.insert(returned, { pk = pk, guid = guid })
            return true
        end
        Bridge.move_card_to_discard = function()
            return true
        end
        Bridge.move_card_from_discard_to_banish = function()
            return true
        end
        -- Units here are logical-only (no TTS objects), so the button painters
        -- would silently drop every entry. What is under test is which door the
        -- answer travels through, not the button layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- ============================================================
    -- A2a. Spell Recall. NOT a _prompt_spell_target caller: it builds its own
    --      action_select_spell_target decision inline with recall_* context
    --      tags and re-enters _action_skill with an ARRAY in targets[3].
    -- ============================================================

    describe("A2a -- Spell Recall", function()
        local function seed(opts)
            opts = opts or {}
            local caster = make_unit("u1", "player1", { skills = { "Spell Recall" } })
            if not opts.no_enemy then
                make_unit("e1", "player2", { health = 10, max_health = 10 })
            end
            EffectRegistry.register_unit_skills(caster)
            State.players.player1.discard = { opts.card or "Shatter" }
            Actions.begin_activation(caster)
            if not opts.no_enemy then
                -- Scout's Boots grants Hit and Run: no health and no defence
                -- term, so nothing here can move e1's health except Shatter's
                -- 2 damage.
                EffectRegistry.equip_attachment("e1", "Scout's Boots")
            end
            return caster
        end

        ---Drive the WHOLE chain a seat drives -- action prompt, the skill's
        ---discard picker, then the pick -- rather than calling the door
        ---directly. The difference is load-bearing: called directly,
        ---Phases._action_mode is ALREADY nil on entry, so every "the teardown
        ---ran" assertion downstream is vacuous. Only
        ---_prompt_skill_discard_spell sets it.
        ---
        ---⚠️ The picker's callback tests `choice.choice`, NOT `choice.card_name`
        ----- a `{ card_name = ... }` answer falls silently through to its cancel
        ---tail and never reaches this door at all.
        local function pick_from_discard(caster, spell_name)
            Phases._prompt_action()
            Phases._prompt_skill_discard_spell(caster, "Spell Recall")
            assert_pending("action_select_skill_discard_spell", "the discard picker must be what is on screen")
            assert.are.equal(
                "skill_pick_discard_spell",
                Phases._action_mode,
                "the picker mode this door OWNS the teardown of must actually be set"
            )
            State.resolve_decision({ choice = spell_name, from_player = "player1" })
        end

        it("a recalled Shatter walks its item slot and actually destroys the item", function()
            local caster = seed()

            Phases._prompt_recall_spell_target(caster, "Spell Recall", "Shatter", "player1")
            answer({ target_id = "e1" })

            assert_pending(
                "action_select_spell_slot_item",
                "the recall door must WALK the slots, not stop at the one-slot sugar"
            )

            answer({ card_name = "Scout's Boots" })

            assert.is_false(carries("e1", "Scout's Boots"), "the recalled Shatter must strip the item")
            assert.is_true(
                has_in(State.players.player2.discard, "Scout's Boots"),
                "the stripped item must land in its owner's discard"
            )
        end)

        it("a recalled Shatter still deals its 2 damage through the walk", function()
            local caster = seed()

            Phases._prompt_recall_spell_target(caster, "Spell Recall", "Shatter", "player1")
            answer({ target_id = "e1" })
            -- Pin the intermediate state: without this the damage assertion is
            -- green on the OLD one-slot path too, which deals the same 2.
            assert_pending("action_select_spell_slot_item", "the recall door must raise Shatter's item slot")
            answer({ card_name = "Scout's Boots" })

            assert.are.equal(8, State.units["e1"].health)
            assert.is_true(has_in(State.players.player1.banish, "Shatter"), "the recalled card must be banished")
        end)

        it("cancelling a recalled walk clears the picker mode and spares an outer capture", function()
            -- S30 fix round F5(b). REWRITTEN because the old shape COULD NOT GO
            -- RED. MEASURED: deleting BOTH on_cancel and on_refused from the
            -- recall door's _walk_target_slots call left the FULL suite at
            -- 4402/0. Every assertion was dead --
            --   * _action_mode was already nil at entry, because the fixture
            --     called _prompt_recall_spell_target DIRECTLY instead of going
            --     through the discard picker that sets it;
            --   * action_choose_action is what the walk's DEFAULT abort produces
            --     too, so it does not discriminate;
            --   * health and discard are identical on both branches, because the
            --     walk does no engine work until the last slot resolves.
            -- What is actually unfenced is the DEFAULT abort's
            -- Bridge.release_spell_drop: without this door's own on_cancel,
            -- declining Shatter's item slot during a Spell Recall releases an
            -- UNRELATED outer drag's capture and flies that card home mid-cast.
            local caster = seed()
            -- The outer cast is legitimately in flight: a channel the player
            -- dragged is what got them to the action prompt in the first place.
            Bridge.capture_spell_drop("card_outer", "player1", "Unmake")

            pick_from_discard(caster, "Shatter")
            answer({ target_id = "e1" })
            assert_pending("action_select_spell_slot_item", "the recall door must raise Shatter's item slot")
            answer("decline")

            -- Asserted FIRST: this is the claim that was genuinely unfenced.
            assert.are.equal(0, #returned, "the OUTER capture belongs to a cast this cancel knows nothing about")
            assert.is_not_nil(Bridge._pending_spell_drop, "and it must stay armed")
            assert.is_nil(Phases._action_mode, "the recall door OWNS this teardown")
            assert.is_nil(Phases._pending_discard_spell_skill)
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(10, State.units["e1"].health, "a cancelled walk must cast nothing")
            assert.is_true(has_in(State.players.player1.discard, "Shatter"), "and must leave the card in the discard")
        end)

        it("a slotted recall with ZERO legal targets returns to the action prompt, not the discard picker", function()
            -- S30 fix round F5(b), second half. This is the DELIBERATE
            -- DIVERGENCE the nine comment lines at Phases._prompt_recall_spell_target
            -- document -- the target_filter branch beside it re-opens the discard
            -- picker ("choose a different spell") on an empty candidate list,
            -- while the SLOT branch deliberately does not, because the walk
            -- cannot tell "no candidates" from "the player cancelled" at the
            -- opts boundary and re-opening on a real cancel would trap the seat
            -- in a loop. It had no test at all.
            local caster = seed({ no_enemy = true })

            pick_from_discard(caster, "Shatter")

            assert.is_not_nil(State.pending_decision)
            assert.are.equal(
                "action_choose_action",
                State.pending_decision.type,
                "the slot path must NOT bounce back into the discard picker"
            )
            assert.is_nil(Phases._action_mode, "and must clear the picker mode it was handed")
            assert.is_nil(Phases._pending_discard_spell_skill)
            assert.is_true(
                said_anything_about("No valid targets"),
                "the walk still owes the seat a reason it went nowhere"
            )
            assert.is_true(has_in(State.players.player1.discard, "Shatter"), "nothing is spent, so nothing moves")
        end)

        it("an empty answers array must not banish the card without playing it", function()
            -- S30 fix round F3. _walk_target_slots' empty-answers guard is
            -- scoped to its DEFAULT branch, and all five routed doors supply
            -- on_targets -- survivable for four of them, because {} is the same
            -- call they already make for a targetless def. Spell Recall is the
            -- exception: its on_targets reaches _skill_resolvers["spell_recall"],
            -- which reads targets[3] only AFTER table.remove'ing the card from
            -- the discard and firing on_spell_played, so an empty array leaves
            -- "a card that has left the discard and was never played -- gone
            -- from the game entirely" (that resolver's own words).
            --
            -- Unreachable with the shipped defs (both slotted defs' LEADING
            -- slots are mandatory), so it is fenced against a def whose leading
            -- slot is `optional` -- which finish()'s own comment calls the
            -- documented pattern for the remaining spells.
            local saved = Spells.DEFINITIONS["Twin Flames"]
            finally(function()
                Spells.DEFINITIONS["Twin Flames"] = saved
            end)
            Spells.DEFINITIONS["Twin Flames"] = {
                spell_type = "channel",
                echo_cost = 2,
                effect = "multi_damage",
                damage = 2,
                target_filter = "enemies",
                target_slots = {
                    -- OPTIONAL and LEADING. With no enemies on the board the
                    -- walk accepts {} for it and finishes with a zero-length
                    -- answers array.
                    { kind = "unit", filter = "enemies", optional = true, prompt = "Twin Flames -- optional" },
                },
            }
            local caster = seed({ card = "Twin Flames", no_enemy = true })

            pick_from_discard(caster, "Twin Flames")

            assert.is_true(
                has_in(State.players.player1.discard, "Twin Flames"),
                "the card must still be in the discard -- the resolver removes it BEFORE it checks targets"
            )
            assert.is_false(
                has_in(State.players.player1.banish, "Twin Flames"),
                "and must not have been banished for an effect that never happened"
            )
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.is_nil(Phases._action_mode, "and the picker mode must not leak")
            assert.is_nil(Phases._pending_discard_spell_skill)
        end)
    end)

    -- ============================================================
    -- A2b. Runefold Acquisition.
    -- ============================================================

    describe("A2b -- Runefold Acquisition", function()
        local function seed()
            Legacies.register("player1", "Runefold Acquisition")
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")
            table.insert(State.players.player1.discard, "Shatter")
            State.players.player1.echo = 20
            return caster
        end

        it("a Runefold Shatter walks its item slot and actually destroys the item", function()
            local caster = seed()

            Phases._prompt_runefold_pick(caster)
            answer({ card_name = "Shatter" })
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            answer({ target_id = "e1" })

            assert_pending("action_select_spell_slot_item", "the Runefold door must WALK the slots")

            answer({ card_name = "Scout's Boots" })

            assert.is_false(carries("e1", "Scout's Boots"))
            assert.are.equal(8, State.units["e1"].health, "and the damage half must still land")
        end)

        it("a refused render at the Runefold target picker leaves the seat a prompt", function()
            -- The one door of the five whose _prompt_spell_target call passed NO
            -- on_refused: a refused render stranded the seat with nothing at all.
            -- Twin Flames is target_filter-only, so this exercises the SUGAR
            -- branch of the same door.
            local caster = seed()
            table.insert(State.players.player1.discard, "Twin Flames")

            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_target" then
                    error("simulated render fault")
                end
            end

            Phases._prompt_runefold_pick(caster)
            answer({ card_name = "Twin Flames" })

            assert.is_not_nil(State.pending_decision, "a refused render must not strand the Runefold seat")
            assert.are.equal("action_choose_action", State.pending_decision.type)
        end)

        it("cancelling a Runefold walk spares an outer capture", function()
            -- Added by the S30 independent verifier's report: it measured the
            -- Runefold door's `on_refused` as fenced (the test above) and its
            -- `on_cancel` as NOT fenced -- the exact mirror of what it found at
            -- the recall door, where the two verdicts are the other way round.
            -- Same argument as the recall door's outer-capture test: without
            -- this door's own on_cancel the walk falls through to its DEFAULT
            -- abort, which calls Bridge.release_spell_drop and flies an
            -- unrelated in-flight card home mid-cast. Runefold plays from the
            -- DISCARD, so it never has a capture of its own to release -- every
            -- capture live during a Runefold walk belongs to somebody else.
            local caster = seed()
            Bridge.capture_spell_drop("card_outer", "player1", "Unmake")

            Phases._prompt_runefold_pick(caster)
            answer({ card_name = "Shatter" })
            answer({ target_id = "e1" })
            assert_pending("action_select_spell_slot_item", "the Runefold door must raise Shatter's item slot")
            answer("decline")

            assert.are.equal(0, #returned, "the OUTER capture belongs to a cast this cancel knows nothing about")
            assert.is_not_nil(Bridge._pending_spell_drop, "and it must stay armed")
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(10, State.units["e1"].health, "a cancelled walk must cast nothing")
        end)
    end)

    -- ============================================================
    -- A2c. Liastrum Transmuter -- on_cancel and on_refused are both done_once().
    -- ============================================================

    describe("A2c -- Liastrum Transmuter", function()
        it("a discounted Shatter walks its item slot", function()
            Legacies.register("player1", "Liastrum Transmuter")
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            make_unit("fallen", "player2", { health = 1, max_health = 1 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")
            State.players.player1.hand = { "Shatter" }
            State.players.player1.echo = 10

            Events.fire("on_unit_defeated", { unit_id = "fallen", owner = "player2", killer_owner = "player1" })

            assert.is_not_nil(State.pending_decision, "the legacy must offer the discounted cast")
            assert.are.equal("liastrum_transmuter", State.pending_decision.type)
            answer({ card_name = "Shatter" })

            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            answer({ target_id = "e1" })

            assert_pending("action_select_spell_slot_item", "the Liastrum door must WALK the slots")
            answer({ card_name = "Scout's Boots" })

            assert.is_false(carries("e1", "Scout's Boots"))
            assert.are.equal(8, State.units["e1"].health)
        end)
    end)

    -- ============================================================
    -- A2d. Chaotic Impulse. THE case A1 exists for: on_cancel puts the revealed
    --      card back on the deck and discards it; on_refused merely finishes.
    -- ============================================================

    describe("A2d -- Chaotic Impulse", function()
        local function seed(top_card)
            Legacies.register("player1", "Chaotic Impulse")
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")
            State.players.player1.deck = { top_card or "Shatter" }
            State.players.player1.echo = 10
            return caster
        end

        ---What a refusal below Chaotic Impulse's point of no return must leave
        ---behind: the revealed card back on TOP of the deck (the reveal is not
        ---a free draw), and NOT in the discard -- the discard is on_cancel's
        ---teardown, and the player never declined.
        local function assert_refusal_teardown(card)
            assert.is_false(
                has_in(State.players.player1.hand, card),
                "S30 F4: a refusal must unwind the point-of-no-return hand insert"
            )
            assert.are.equal(card, State.players.player1.deck[1], "and put the revealed card back on TOP of the deck")
            assert.is_false(
                has_in(State.players.player1.discard, card),
                "but must NOT run on_cancel's discard -- the player never declined"
            )
        end

        local function reveal()
            Events.fire("on_unit_defeated", {
                unit_id = "fallen",
                owner = "player1",
                card_name = "Citadel Crossbowman",
            })
        end

        it("a revealed Shatter walks its item slot", function()
            seed()
            reveal()

            assert.is_not_nil(State.pending_decision, "the reveal must offer the free cast")
            assert.are.equal("chaotic_impulse", State.pending_decision.type)
            answer({ play = true })

            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            answer({ target_id = "e1" })

            assert_pending("action_select_spell_slot_item", "the Chaotic Impulse door must WALK the slots")
            answer({ card_name = "Scout's Boots" })

            assert.is_false(carries("e1", "Scout's Boots"))
            assert.are.equal(8, State.units["e1"].health)
        end)

        it("a REFUSED render mid-walk runs the door's on_refused, not its on_cancel", function()
            seed()
            reveal()
            answer({ play = true })

            -- The documented CLR/NRE render-fault class, on the SECOND slot,
            -- after the player has already answered the first. This is the ITEM
            -- slot -- the only one of the three slot kinds S30 A1 fenced.
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_item" then
                    error("simulated render fault")
                end
            end
            answer({ target_id = "e1" })

            -- 🔴 ASSERTION CHANGED, S30 fix round F4. This used to assert
            -- `has_in(hand, "Shatter")` as the EXPECTED outcome, which PINNED a
            -- second defect as correct: on_refused was finish() alone, so a card
            -- that was never cast and never declined came to rest in the
            -- player's hand -- permanent card advantage the legacy does not
            -- grant, with the deck one card shorter and no discard entry. The A1
            -- reasoning it was written to defend is still right (a refusal must
            -- not run the cancel teardown, i.e. must not DISCARD); the gap was
            -- that it ran no teardown at all. So the discriminator between the
            -- two paths is now the DISCARD, not the hand.
            assert_refusal_teardown("Shatter")
            assert.are.equal(10, State.units["e1"].health, "a refused walk must cast nothing")
        end)

        it("a REFUSED render on the FIRST (unit) slot runs on_refused too", function()
            -- S30 fix round F2. MEASURED before this test: reverting the UNIT
            -- slot's `on_refused = abort_refused` to the old `abort(nil)` left
            -- the FULL suite green -- only the ITEM slot was fenced, and the
            -- item slot is never the first prompt a player sees. Shatter's
            -- slot 1 is the plain unit pick, and it is reachable here through
            -- Chaotic Impulse's free cast, so a refusal on it ran on_cancel:
            -- the revealed card went back on the deck AND into the discard,
            -- which is exactly what the A1 comment says the change exists to
            -- prevent.
            seed()
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_target" then
                    error("simulated render fault")
                end
            end

            reveal()
            answer({ play = true })

            assert_refusal_teardown("Shatter")
            assert.are.equal(10, State.units["e1"].health, "a refused walk must cast nothing")
        end)

        it("a REFUSED render on a MODE slot runs on_refused too", function()
            -- S30 fix round F2, the other unfenced wiring. Rites of Healing is
            -- the ONLY shipped def with a mode slot, and it is its LEADING slot
            -- -- so `action_select_spell_slot_mode` is likewise the first prompt
            -- a player sees, and no S30 spec touched that decision type at all.
            -- MEASURED: reverting the MODE slot's wiring to `abort(nil)` also
            -- left the full suite green.
            seed("Rites of Healing")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_mode" then
                    error("simulated render fault")
                end
            end

            reveal()
            answer({ play = true })

            assert_refusal_teardown("Rites of Healing")
            assert.are.equal(5, State.units["a1"].health, "a refused walk must heal nobody")
        end)

        -- S126 (owner ruling 2026-11-15): a revealed spell that is not played
        -- stays on top of the deck -- the cancel no longer discards it.
        it("a CANCELLED walk runs the door's on_cancel -- the card back on top of the deck", function()
            seed()
            reveal()
            answer({ play = true })
            answer({ target_id = "e1" })

            assert_pending("action_select_spell_slot_item", "the Chaotic Impulse door must WALK the slots")
            answer("decline")

            assert.is_false(has_in(State.players.player1.hand, "Shatter"), "on_cancel takes the card back out of hand")
            assert.is_false(has_in(State.players.player1.discard, "Shatter"), "not discarded (owner ruling)")
            assert.are.equal("Shatter", State.players.player1.deck[1], "it stays on top of the deck")
            assert.are.equal(10, State.units["e1"].health, "a cancelled walk must cast nothing")
        end)
    end)

    -- ============================================================
    -- A2e. Echo of Sarstan -- itself draggable, and it NESTS this picker while
    --      an OUTER drag's Bridge.capture_spell_drop is legitimately armed.
    -- ============================================================

    describe("A2e -- Echo of Sarstan", function()
        local function seed()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")
            State.players.player1.deck = { "Shatter" }
            State.players.player1.echo = 10
            return caster
        end

        local function play_echo(on_done, scripted)
            SpellsSwift.resolve_swift_effect(
                Spells.DEFINITIONS["Echo of Sarstan"],
                "Echo of Sarstan",
                scripted or { "Shatter" },
                "player1",
                nil,
                on_done
            )
        end

        it("a tutored Shatter walks its item slot", function()
            seed()
            local tail = { n = 0 }

            play_echo(function()
                tail.n = tail.n + 1
            end)

            assert.is_not_nil(State.pending_decision, "the tutored spell must open its own target pick")
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            answer({ target_id = "e1" })

            assert_pending("action_select_spell_slot_item", "the Echo of Sarstan door must WALK the slots")
            answer({ card_name = "Scout's Boots" })

            assert.is_false(carries("e1", "Scout's Boots"))
            assert.are.equal(8, State.units["e1"].health)
            assert.are.equal(1, tail.n, "the swift's own tail must still complete exactly once")
        end)

        it("a SCRIPTED cast of a slotted spell answers every slot, not just the first", function()
            -- S30 fix round F9. The scripted short-circuit was
            -- `if targets[2] then cast({ targets[2] }) return end` -- one scalar
            -- wrapped in a one-element array, which for a multi-slot def is
            -- short by every slot after the first. So a bot / spec / replay
            -- driver got 2 damage and the item KEPT, while a human answering the
            -- SAME card got both slots. Per CLAUDE.md, Stage 3's bot is exactly
            -- that caller.
            seed()
            local tail = { n = 0 }

            play_echo(function()
                tail.n = tail.n + 1
            end, { "Shatter", "e1", "Scout's Boots" })

            assert.is_nil(State.pending_decision, "a fully scripted cast must not raise a prompt")
            assert.is_false(carries("e1", "Scout's Boots"), "the scripted item slot must be honoured")
            assert.are.equal(8, State.units["e1"].health, "and the damage half must still land")
            assert.are.equal(1, tail.n, "the swift's own tail must still complete exactly once")
        end)

        it("a cancelled NESTED walk does not release an outer drag's captured card", function()
            seed()
            -- The outer cast is still in flight: Echo of Sarstan is itself
            -- draggable, so its capture is legitimately armed while the picker
            -- for the card it tutored is on screen. The walk's default abort
            -- branch (which calls Bridge.release_spell_drop) must NOT fire,
            -- because this door supplies its OWN on_cancel.
            Bridge.capture_spell_drop("card_outer", "player1")
            play_echo(function() end)

            answer({ target_id = "e1" })
            assert_pending("action_select_spell_slot_item", "the Echo of Sarstan door must WALK the slots")
            answer("decline")

            assert.are.equal(0, #returned, "the OUTER capture belongs to a cast that is still in flight")
            assert.is_not_nil(Bridge._pending_spell_drop, "the outer capture must stay armed")
            assert.are.equal(10, State.units["e1"].health, "and the cancelled inner cast must do nothing")
        end)
    end)

    -- ============================================================
    -- A3. Phases._action_execute with State.current_activation == nil.
    -- ============================================================

    describe("A3 -- _action_execute with no activation", function()
        ---player1 has activated and its activation has since been torn down,
        ---which is the state the recovery is written for.
        ---
        ---player1 deliberately keeps a SECOND, un-exhausted unit. Without it
        ---Phases._prompt_activate("player1") finds nothing activatable and
        ---converges on the same _action_after_activation this test is trying to
        ---distinguish from -- MEASURED: with only the dead unit, swapping the
        ---handoff for a plain re-prompt left every assertion green.
        local function seed_dead_activation()
            local caster = make_unit("u1", "player1")
            make_unit("u1b", "player1")
            make_unit("p2u", "player2")
            Actions.begin_activation(caster)
            State.units["u1"] = nil
            State.current_activation = nil
            -- Exactly what Combat._finalize_defeat records when it tears down
            -- the activation of the unit it is killing (combat.lua): the seat
            -- bookkeeping Actions.end_activation would otherwise have done.
            State.activation_order.last_player = "player1"
            -- Two things _handoff_if_activation_ended clears that a plain
            -- re-prompt does not. Seeded dirty so "the handoff ran" is
            -- assertable rather than inferred from a prompt merely existing.
            Phases._action_mode = "charge"
            State.undo_snapshot = { anything = true }
            State.undo_available = true
            State.clear_pending_decision()
        end

        it("hands the TURN to the next seat, and says so", function()
            -- S30 fix round F6. The original assertion was only
            -- `is_not_nil(State.pending_decision)`, which cannot distinguish
            -- "the seat was handed the turn" from "some prompt exists".
            --
            -- ⚠️ MEASURED, and it corrects the fix brief: mutating the handoff's
            -- SEAT ARGUMENT is not a mutation at all. _handoff_if_activation_ended
            -- forwards it to Phases._action_after_activation, whose parameter is
            -- literally named `_last_pk` and is never read -- the next seat comes
            -- from Actions.get_next_activating_player(). So `player_key` is
            -- asserted as a property of the handoff, not as cover for that
            -- argument, and the teardown assertions below are what actually
            -- separate this recovery from a bare re-prompt.
            seed_dead_activation()

            Phases._action_execute({ action = "attack", target_id = "p2u" })

            assert.is_not_nil(
                State.pending_decision,
                "a bare return here froze the action phase -- no message, no prompt, no queue entry"
            )
            assert.are.equal(
                "action_select_unit",
                State.pending_decision.type,
                "the handoff must raise the NEXT seat's activation pick"
            )
            assert.are.equal(
                "player2",
                State.pending_decision.player_key,
                "and address it to the seat that still has an activation left"
            )
            assert.is_true(
                said_anything_about("That activation has already ended"),
                "a silent recovery reads as a dropped click"
            )
            assert.is_nil(Phases._action_mode, "the handoff owns this teardown -- a re-prompt would leave it set")
            assert.is_nil(State.undo_snapshot, "the undo snapshot belongs to an activation that is over")
            assert.is_false(State.undo_available)
        end)

        it("releases a captured spell drop instead of stranding the card", function()
            -- S30 fix round F1. main._handle_action_card_drop arms
            -- Bridge.capture_spell_drop and only THEN resolves
            -- { action = "spell" }, which lands here. Every OTHER rejection seam
            -- downstream of the capture releases; this one did not, and S30 B1
            -- made a non-matching resolution stop disarming the capture -- so
            -- the stale capture persisted until the next same-seat/same-name
            -- resolution flew the battlefield-stranded card into the discard
            -- while the logical hand still held a copy.
            seed_dead_activation()
            State.players.player1.hand = { "Unmake" }
            Bridge.capture_spell_drop("card_unmake", "player1", "Unmake")

            Phases._action_execute({ action = "spell", card_name = "Unmake" })

            assert.are.equal(1, #returned, "the dragged card must be sent home")
            assert.are.equal("player1", returned[1].pk)
            assert.are.equal("card_unmake", returned[1].guid)
            assert.is_nil(Bridge._pending_spell_drop, "and the capture must be DISARMED, not left armed")
        end)
    end)

    -- ============================================================
    -- A4. The bare _prompt_spell_target call in Phases._action_spell passed no
    --     opts at all, so on_refused was nil.
    -- ============================================================

    describe("A4 -- refused render at the _action_spell picker", function()
        it("returns the dragged card and re-prompts", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 20, max_health = 20 })
            Actions.begin_activation(caster)
            State.players.player1.hand = { "Unmake" }
            Bridge.capture_spell_drop("card_unmake", "player1")

            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_target" then
                    error("simulated render fault")
                end
            end

            Phases._action_spell("player1", "Unmake", nil)

            assert.are.equal(1, #returned, "a refused render must send the dragged card home")
            assert.is_nil(Bridge._pending_spell_drop, "and disarm the capture")
            assert.is_not_nil(State.pending_decision, "and leave the seat holding a prompt")
            assert.are.equal("action_choose_action", State.pending_decision.type)
        end)

        it("and sweeps the dead target buttons the refused picker painted", function()
            -- S30 fix round F10. _prompt_spell_target paints its purple "Target"
            -- buttons and clears them only inside its own `callback`, so an
            -- on_refused path leaves them on the standees. _prompt_action was
            -- the natural sweeper and did not sweep: it cleared only as a SIDE
            -- EFFECT of Bridge.show_attack_target_buttons, which it calls solely
            -- when #targets > 0.
            --
            -- The fixture therefore has NO enemy at all: with one in melee range
            -- the incidental paint clears the list anyway and the assertion
            -- cannot go red. An ally-targeting spell is what still opens a
            -- picker under those conditions.
            Bridge.clear_unit_buttons = real_clear_unit_buttons
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 10, max_health = 20 })
            Actions.begin_activation(caster)
            State.players.player1.hand = { "Gift of Flesh" }
            -- Stand in for the buttons the picker painted: the real sweeper
            -- reads this list, and getObjectFromGUID answering nil for a
            -- logical-only unit is fine -- emptying the list is the contract.
            Bridge._unit_buttons = { { guid = "guid_a1" } }

            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_target" then
                    error("simulated render fault")
                end
            end

            Phases._action_spell("player1", "Gift of Flesh", nil)

            assert.are.equal("action_choose_action", State.pending_decision.type, "the recovery must have re-prompted")
            assert.are.equal(
                0,
                #Bridge._unit_buttons,
                "a recovery that leaves clickable-looking dead buttons reads as a stuck engine"
            )
        end)
    end)

    -- ============================================================
    -- A5. has_target forward-proofing. Every SHIPPED def keeps target_filter, so
    --     a spec asserting "Shatter has_target == true" passes before the change
    --     and is not cover. Fenced with a def that has target_slots and NO
    --     target_filter -- the shape a future slots-only def will have.
    -- ============================================================

    describe("A5 -- has_target reads target_slots too", function()
        local function install_slots_only_twin_flames()
            local saved = Spells.DEFINITIONS["Twin Flames"]
            finally(function()
                Spells.DEFINITIONS["Twin Flames"] = saved
            end)
            -- The SHIPPED def verbatim (effect/damage/echo_cost matter: the
            -- resolver is real and must still deal its 2), minus target_filter,
            -- plus the equivalent slot. This is the shape a future slots-only
            -- def will have; no shipped def has it today, which is exactly why
            -- the change had to be fenced against an invented one.
            Spells.DEFINITIONS["Twin Flames"] = {
                spell_type = "channel",
                echo_cost = 2,
                effect = "multi_damage",
                damage = 2,
                -- deliberately NO target_filter
                target_slots = {
                    {
                        kind = "unit",
                        filter = "enemies",
                        max_targets = 2,
                        prompt = "Twin Flames -- choose two enemies",
                    },
                },
            }
        end

        local function seed()
            local caster = make_unit("u1", "player1", { skills = { "Spell Recall" } })
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            make_unit("e2", "player2", { health = 10, max_health = 10 })
            EffectRegistry.register_unit_skills(caster)
            State.players.player1.discard = { "Twin Flames" }
            Actions.begin_activation(caster)
            return caster
        end

        it("lists a slots-only spell as needing a target", function()
            install_slots_only_twin_flames()
            local caster = seed()

            Phases._prompt_skill_discard_spell(caster, "Spell Recall")

            local entry
            for _, e in ipairs((State.pending_decision.context or {}).valid_spells or {}) do
                if e.name == "Twin Flames" then
                    entry = e
                end
            end
            assert.is_not_nil(entry, "the spell must still be listed")
            assert.is_true(
                entry.has_target,
                "a slots-only def must not be advertised as targetless -- the picker would skip its walk"
            )
        end)

        it("and routes that spell through the walk when it is picked", function()
            install_slots_only_twin_flames()
            local caster = seed()

            Phases._prompt_skill_discard_spell(caster, "Spell Recall")
            answer({ choice = "Twin Flames", from_player = "player1" })

            assert.are.equal(
                "action_select_spell_target",
                State.pending_decision.type,
                "a slots-only recall must open its slot-1 picker"
            )
            answer({ targets = { "e1", "e2" } })

            assert.are.equal(8, State.units["e1"].health, "first chosen enemy must take 2")
            assert.are.equal(8, State.units["e2"].health, "second chosen enemy must ALSO take 2")
        end)
    end)
end)
