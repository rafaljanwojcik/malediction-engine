-- S45 / Stage A: DECREE OF VALCARIS IS THE FOURTH DOOR ONTO THE S44 FREEZE.
--
-- 🔴 THE CLASS, not a new incident. `Combat.process_defeat`'s own defeat window
-- (`_after_defeat_window`, a local closure at combat.lua:~1443 -- not
-- `_finalize_defeat`, which is a different closure that merely calls it) tears the
-- activation down when the unit it is killing IS the active unit, so every
-- removal that deliberately does NOT route through `Combat.process_defeat` has
-- to do it itself. S44 found three such sites, each one live, each one after the
-- feature that made it reachable shipped:
--
--  * `Spells._return_unit_to_hand` -- the S29 review BLOCKER, the moment
--    Demanifest gained a filter that paints the caster's own active unit;
--  * Gift of Flesh -- S44 fix round 1, "choose an ally you own" admits the
--    active unit;
--  * Deadly Bargain -- S44 fix round 3, the same clause and a BANISH rather
--    than a defeat, which is why nobody thought to look.
--
-- `_resolvers["decree_of_valcaris"]` is the FOURTH, and it was already shipping
-- when S44 closed the other three. Its slot-1 filter is `owned_allies` with
-- `card_type_exclude = "seeker"` and NOTHING else (effects/spells.lua, the
-- "Decree of Valcaris" def) -- so it paints the caster's own ACTIVE unit exactly
-- the way Gift of Flesh's does, and the resolver dropped it out of `State.units`
-- with no teardown at all.
--
-- WHAT THE FREEZE LOOKS LIKE. `State.current_activation` keeps naming a unit
-- `State.units` no longer holds, so `Phases._handoff_if_activation_ended` sees a
-- LIVE activation and refuses to hand off, and `Phases._prompt_action`
-- early-returns on a unit that is gone: no prompt, an empty queue, `phase ==
-- "action"`, and neither seat able to act. Nothing throws. Nothing prints.
--
-- ⚠️ DRIVEN THROUGH THE REAL DOOR, NOT THE RESOLVER, and that is the whole
-- reason this file exists beside the six Decree describes that already pass.
-- Every one of those calls `Spells._resolvers["decree_of_valcaris"](...)` or
-- `Spells.play_spell(...)` directly (spec/s28_attachment_guids_spec.lua:279,
-- spec/effects/spells_spec.lua:3981, spec/s31_card_name_defs_spec.lua:720,
-- spec/s35_micro_guards_spec.lua:273) -- and the freeze is in the TAIL that runs
-- AFTER the resolver returns, so not one of them could ever have seen it.
-- `Phases._action_execute` is what the `action_choose_action` button resolves
-- to, and `UI_Decision.resolve` is what answers the two pickers it raises.
--
-- FIXTURE SHAPE and the whole `before_each` are lifted from
-- spec/s44_ca51_ca53_spec.lua:1005-1120 ("removing the ACTIVE unit hands the
-- turn on"), deliberately: this is the same assertion set, one card over.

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

describe("S45: Decree of Valcaris on the ACTIVE unit hands the turn on", function()
    -- Both REAL CARD_DB rows, and both BASIC, so the resolver's rank gate
    -- (`repl_rank > ally_rank -> return`) and slot 2's `card_filter` both have
    -- something true to read. Two DIFFERENT names on purpose: the replacement
    -- is identified by `card_name` below, and reusing the ally's name would
    -- make "a new unit was deployed" and "the ally is still here" the same
    -- assertion.
    local ALLY_CARD = "Arcane Sentinel" -- unit, basic, 4 echo
    local REPLACEMENT = "Disgraced Kinship" -- unit, basic, 3 echo
    local FILLER = "Twin Flames" -- a real basic channel, deck ballast

    ---A logical unit whose `card_name` is a REAL row -- Decree reads the ally's
    ---rank out of CARD_DB on both sides of its gate, and a nameless fixture
    ---makes every one of those reads nil.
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
            -- carries Clumsy. Same choice s43/s44 make, for the same reason.
            skills = {},
        }
        return uid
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

    ---Cast the way a seat does: the action button, then BOTH pickers.
    ---
    ---Decree has TWO slots -- `{ kind = "unit" }` then `{ kind = "card_name",
    ---source = "hand" }` -- so a one-answer drive leaves the walk parked on
    ---slot 2 and the resolver never runs at all. Each answer is asserted to
    ---have landed on the picker it is answering, so a refused cast cannot
    ---satisfy the examples below vacuously.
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

        -- Strict by default, the s44 choice: the shared mock answers EVERY guid
        -- with a fresh throwaway object, so anything at all would "resolve" that
        -- is not on the table.
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end
        _G.printToAll = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Bridge._in_flight_take_guids = {}
        Combat._die_override = nil
        Combat._die_override_persist = nil
    end)

    it("🔴 THE FOURTH DOOR: the activation is torn down and the next seat is prompted", function()
        -- The ally activates ITSELF, with an enemy on the table so the opponent
        -- has something left to activate.
        local ally = make_unit("s45_ally", "player1", { position = { 10, 1, 0 } })
        make_unit("s45_enemy", "player2", { position = { 30, 1, 0 } })
        Engagement.update()
        Actions.begin_activation(ally)
        State.players.player1.deck = { FILLER }

        drive_decree(ally, REPLACEMENT)

        assert.is_nil(State.units[ally], "PRECONDITION: the active unit really was returned to hand")
        -- The spell still did its job: this is a FREEZE fix, not a refusal.
        local new_id = find_deployed(REPLACEMENT)
        assert.is_string(new_id, "the replacement was deployed in the ally's place")
        assert.are.same(
            { 10, 1, 0 },
            State.units[new_id].position,
            "and it stands on the square the returned ally vacated"
        )

        -- THE DEFECT FIRST, the mechanism second: an empty slot beside an empty
        -- queue and a live "action" phase is the table nobody could act on. The
        -- teardown below is only how it is reached.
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

    it("the control: Decreeing a NON-active ally leaves the caster's own activation running", function()
        -- The same door, one target over. Without this the fix could be "tear
        -- the activation down on every Decree", which would end the caster's
        -- turn for it every time it swapped an ally -- the ORDINARY case, and
        -- the commoner one.
        local caster = make_unit("s45_caster", "player1")
        local ally = make_unit("s45_ally", "player1", { position = { 10, 1, 0 } })
        make_unit("s45_enemy", "player2", { position = { 30, 1, 0 } })
        Engagement.update()
        Actions.begin_activation(caster)
        State.players.player1.deck = { FILLER }

        drive_decree(ally, REPLACEMENT)

        assert.is_nil(State.units[ally], "PRECONDITION: the ally was returned to hand")
        assert.is_string(find_deployed(REPLACEMENT), "PRECONDITION: and the replacement took its place")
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
end)
