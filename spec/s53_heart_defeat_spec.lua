-- S53 Stage 4 / R-S53-4 -- Everlasting Heart's return-to-hand IS a defeat for
-- §11 Mastery Gains.
--
-- The printed card: "When this unit is defeated, if it's not a Seeker, return it
-- to its owner's hand." game_rules.md §11: "Opponent gains mastery = defeated
-- unit's cost + cost of all equipped attachments." Until this stage the engine
-- modelled the Heart as "the unit lives -- no defeat, no mastery", and after S53
-- Stage 2 (CA-30) its `destroy` unequips paid the opponent each ITEM's cost one
-- by one but never the UNIT's cost.
--
-- THE SHAPE SINCE S220 (spec/s220_everlasting_heart_defeat_spec.lua): the
-- carrier is defeated by the ordinary `Combat.process_defeat` -- on_unit_defeated,
-- the unit's cost to the opponent once (S121: no kit term), the kit to the
-- discard with reason `defeat` (Hammerhaft's Heritage still paid), the relic
-- penalty and the husk -- and only the card's destination changes: its owner's
-- hand, with one "[Everlasting Heart] ... was defeated" line. Before S220 a Heart
-- handler on on_lethal_damage did all of this itself and fired no
-- on_unit_defeated (the old scope fence, now closed).
--
-- Fixture shape: spec/s53_item_mastery_spec.lua (real rows, recording chat,
-- HUD read through `UI.setAttribute`) crossed with spec/s44_ca52_spec.lua's
-- Heart carrier (relic_card_guid, husk via the real Endgame.spawn_husk).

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

describe("S53 R-S53-4: Everlasting Heart is a defeat -- the opponent is paid unit + kit, once", function()
    local HEART = "Everlasting Heart" -- real relic row, no echo_cost
    local BOW = "Hunter's Bow" -- real row: attachment, echo_cost 2
    local CARRIER = "Knight of Astaris" -- real row: unit, echo_cost 5
    local SEEKER = "Auric Evenhand" -- real row: seeker

    ---Every printToAll call, in order: `{ msg = string, color = any }`.
    local said
    ---Every on_item_destroyed payload, in order.
    local destroys

    ---@param needle string
    ---@return table[]
    local function lines_with(needle)
        local out = {}
        for _, entry in ipairs(said) do
            if type(entry.msg) == "string" and entry.msg:find(needle, 1, true) then
                out[#out + 1] = entry
            end
        end
        return out
    end

    ---@param list string[]|nil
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

    ---A logical Heart carrier owned by player1, at `health` HP, wearing the
    ---Heart and then each of `items`.
    ---@param card_name string
    ---@param items string[]
    ---@return string uid
    local function carrier(card_name, items)
        local uid = "s53_heart_carrier"
        State.units[uid] = {
            guid = "guid_" .. uid,
            card_guid = "s53_carrier_card",
            card_name = card_name,
            owner = "player1",
            position = { 0, 1, 0 },
            exhausted = false,
            health = 3,
            max_health = 10,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 10 },
            -- Not the card's skill list (Protection etc. would react); the item
            -- cap is the only thing that reads skills here.
            skills = { "Man-at-Arms" },
        }
        assert.is_true(
            EffectRegistry.equip_attachment(uid, HEART, "s53_heart_guid", { reason = "play" }),
            "PRECONDITION: the carrier wears Everlasting Heart"
        )
        for i, item in ipairs(items) do
            assert.is_true(
                EffectRegistry.equip_attachment(uid, item, "s53_item_guid_" .. i, { reason = "play" }),
                "PRECONDITION: the carrier wears " .. item
            )
        end
        State.units[uid].relic_card_guid = "s53_heart_guid"
        return uid
    end

    ---Deal a lethal hit through the real damage pipeline, then the defeat check
    ---and Combat.process_defeat, as every production damage caller does (S220:
    ---the Heart carrier is defeated there).
    ---@param uid string
    local function kill(uid)
        local completed = 0
        Combat.apply_damage(uid, 50, { source = "attack" }, function()
            if Combat.check_defeat(uid) then
                Combat.process_defeat(uid, nil, function()
                    completed = completed + 1
                end)
            else
                completed = completed + 1
            end
        end)
        assert.are.equal(1, completed, "PRECONDITION: the damage and the defeat reached their terminal")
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
        State.active_player = "player2"
        State.players.player1.echo = 0
        State.players.player2.echo = 0
        State.players.player1.mastery = 0
        State.players.player2.mastery = 0
        State.players.player1.hand = {}
        State.players.player1.discard = {}
        State.relic_deck = {}

        assert.are.equal(5, CARD_DB[CARRIER].echo_cost, "PRECONDITION: the carrier row costs 5")
        assert.are.equal(2, CARD_DB[BOW].echo_cost, "PRECONDITION: the bow row costs 2")
        assert.are.equal("relic", CARD_DB[HEART].card_type, "PRECONDITION: the Heart row is a relic")
        assert.are.equal("seeker", CARD_DB[SEEKER].card_type, "PRECONDITION: the seeker row is a seeker")

        said, destroys = {}, {}
        _G.printToAll = function(msg, color)
            table.insert(said, { msg = msg, color = color })
        end
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end

        Bridge.move_attachment_card_to_discard = function()
            return true
        end
        Bridge.move_card_to_hand = function() end
        Bridge.return_standee_to_origin = function() end
        Bridge.return_relic_to_deck = function() end
        Bridge.spawn_husk = function() end
        EffectRegistry.reflow_attachment_cards = function()
            return 0
        end

        Legacies.register("player1", HEART)
        Events.on("on_item_destroyed", function(payload)
            table.insert(destroys, payload)
        end, { source_id = "s53_heart_destroy_probe", priority = 9 })
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- (a) unit + kit, exactly once.
    it("(a) S121: pays the opponent the unit's 5 EXACTLY (no kit) and returns the card to hand", function()
        local uid = carrier(CARRIER, { BOW })

        kill(uid)

        assert.is_nil(State.units[uid], "PRECONDITION: the carrier left the table")
        -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no kit term.
        assert.are.equal(
            5,
            State.players.player2.mastery,
            "Knight of Astaris 5 only, awarded once by the defeat -- the kit pays nothing"
        )
        assert.are.equal(0, State.players.player1.mastery, "the defeated unit's owner gains nothing")
        assert.are.equal(1, count_in(State.players.player1.hand, CARRIER), "the unit card is in its owner's hand")
        assert.are.equal(1, count_in(State.players.player1.discard, BOW), "the bow is in its owner's discard")
        assert.are.equal(0, count_in(State.players.player1.discard, CARRIER), "the unit card is NOT discarded")

        -- Controller ruling (fix round 1): ONE line for the one event -- the
        -- mastery is folded into the Heart's own line, printed where the old
        -- "returned to hand." line was, in that line's colour.
        local defeated = lines_with("was defeated")
        assert.are.equal(1, #defeated, "exactly one defeat line")
        assert.are.equal(
            "[Everlasting Heart] Red " .. CARRIER .. " was defeated — Blue gains 5 mastery; the card returns to hand.",
            defeated[1].msg
        )
        assert.are.same({ 0.6, 0.9, 0.7 }, defeated[1].color, "the Heart line's own colour")
        assert.are.equal(0, #lines_with("returned to hand"), "the old second line is gone")
        assert.are.equal(1, #lines_with("[Everlasting Heart]"), "the Heart says ONE thing about this event")
        assert.are.equal(0, #lines_with("was destroyed"), "no per-item announcement -- the kit was counted above")
    end)

    -- (b) the Heart alone.
    it("(b) the Heart alone pays the unit's cost exactly: 5", function()
        local uid = carrier(CARRIER, {})

        kill(uid)

        assert.is_nil(State.units[uid], "PRECONDITION: the carrier left the table")
        assert.are.equal(5, State.players.player2.mastery, "the relic has no echo_cost and adds nothing")
        assert.are.equal(0, State.players.player1.mastery)
        assert.are.equal(1, #lines_with("gains 5 mastery"))
    end)

    -- (b1)/(b3) the kit sum reads EACH attachment's own cost. Every other
    -- example carries the cost-2 bow, so a kit term hard-coded to 2 stayed
    -- green (final review, mutation M1). Real rows at cost 1 and cost 3.
    for _, case in ipairs({ { item = "Tear of Gold", cost = 1 }, { item = "Ring of Vitality", cost = 3 } }) do
        it(
            "(b"
                .. case.cost
                .. ") a cost-"
                .. case.cost
                .. " "
                .. case.item
                .. " pays 5, not 5 + "
                .. case.cost
                .. " (S121)",
            function()
                assert.are.equal(case.cost, CARD_DB[case.item].echo_cost, "PRECONDITION: the real row's cost")
                local uid = carrier(CARRIER, { case.item })

                kill(uid)

                assert.is_nil(State.units[uid], "PRECONDITION: the carrier left the table")
                -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no kit term.
                assert.are.equal(5, State.players.player2.mastery, "unit 5 only, whatever the item costs")
                assert.are.equal(0, State.players.player1.mastery)
            end
        )
    end

    -- (c) Hammerhaft's Heritage is still paid.
    it("(c) Hammerhaft's Heritage still pays its owner the bow's echo, and nothing for the relic", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local uid = carrier(CARRIER, { BOW })

        kill(uid)

        assert.are.equal(2, State.players.player1.echo, "the bow's 2, paid once; the Heart (a relic) pays nothing")
        -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no kit term.
        assert.are.equal(5, State.players.player2.mastery, "and the mastery is the unit's 5")
    end)

    -- (d) the reason on the wire.
    it("(d) the bow's on_item_destroyed carries reason `defeat`, and the relic fires none", function()
        local uid = carrier(CARRIER, { BOW })

        kill(uid)

        assert.are.equal(1, #destroys, "one non-relic item, one event")
        assert.are.equal(BOW, destroys[1].item_name)
        assert.are.equal("defeat", destroys[1].reason, "already counted by the defeat -- must not be `destroy`")
    end)

    -- (e) the Seeker arm. Before S220 this fired on_lethal_damage alone and
    -- asserted the Heart handler left a Seeker untouched; the handler is gone, so
    -- it now asserts the ordinary Seeker defeat: Seeker zone, not the hand.
    it("(e) a Seeker carrier is defeated as a Seeker: its Seeker zone, not the hand, no Heart line", function()
        local uid = carrier(SEEKER, { BOW })

        kill(uid)

        assert.is_nil(State.units[uid], "the Seeker was defeated")
        assert.are.equal(0, #State.players.player1.hand, "a Seeker never returns to hand")
        assert.are.equal(1, count_in(State.players.player1.seeker_zone, SEEKER), "its Seeker zone")
        assert.are.equal(0, #lines_with("[Everlasting Heart]"))
    end)

    -- (f) the HUD shows it.
    it("(f) the HUD's P2 cell carries the new mastery on the next UI_Engine.update()", function()
        local uid = carrier(CARRIER, { BOW })
        kill(uid)

        local painted = {}
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                painted[id] = val
            end
        end
        UI_Engine.update()

        assert.is_not_nil(painted.engineP2Info, "the P2 info cell was repainted")
        assert.is_truthy(
            painted.engineP2Info:find("Mastery: 5", 1, true), -- S121: RB p16, unit cost only
            "P2 cell reads: " .. tostring(painted.engineP2Info)
        )
        assert.is_truthy(
            painted.engineP1Info:find("Mastery: 0", 1, true),
            "P1 cell reads: " .. tostring(painted.engineP1Info)
        )
    end)

    -- =========================================================
    -- Fix round 1
    -- =========================================================

    -- (g) A real production damage caller. Before S220 this pinned that
    -- process_defeat NEVER ran (the Heart had nil'd the unit) and that no
    -- on_unit_defeated fired. S220 reverses both: the sweep runs exactly once and
    -- is the only award, and the defeat event fires exactly once.
    it("(g) through Combat.apply_damage_seq, process_defeat runs once and pays 5 once", function()
        local uid = carrier(CARRIER, { BOW })
        local real_process_defeat = Combat.process_defeat
        local sweeps = 0
        Combat.process_defeat = function(...)
            sweeps = sweeps + 1
            return real_process_defeat(...)
        end
        finally(function()
            Combat.process_defeat = real_process_defeat
        end)
        State.units.s53_attacker = {
            guid = "guid_s53_attacker",
            card_name = "Arcane Sentinel",
            owner = "player2",
            position = { 2, 1, 0 },
            exhausted = false,
            health = 10,
            max_health = 10,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 10 },
            skills = {},
        }
        local defeats = 0
        Events.on("on_unit_defeated", function()
            defeats = defeats + 1
        end, { source_id = "s53_heart_defeat_probe", priority = 9 })

        local completed = 0
        Combat.apply_damage_seq(
            { uid },
            50,
            { source = "attack", source_unit_id = "s53_attacker" },
            "s53_attacker",
            function()
                completed = completed + 1
            end
        )

        assert.are.equal(1, completed, "PRECONDITION: the sequence reached its terminal")
        assert.is_nil(State.units[uid], "PRECONDITION: the carrier left the table")
        assert.are.equal(1, sweeps, "S220: the ordinary defeat runs, once")
        -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no kit term.
        assert.are.equal(5, State.players.player2.mastery, "5 once")
        assert.are.equal(0, State.players.player1.mastery)
        assert.are.equal(1, defeats, "S220: the carrier's defeat fires on_unit_defeated, once")
        assert.are.equal(1, count_in(State.players.player1.hand, CARRIER))
    end)

    -- (h) a unit already inside process_defeat (its on_unit_defeated drain
    -- keeps it in State.units with `_defeating = true`) is that defeat's: a
    -- re-entrant lethal hit and a second process_defeat must not pay or move the
    -- card on top. (Before S220 this fired on_lethal_damage at the Heart handler;
    -- the handler is gone and the re-entry guard is process_defeat's own.)
    it("(h) a carrier already being defeated (_defeating) is left to that defeat: no award, no return", function()
        local uid = carrier(CARRIER, { BOW })
        State.units[uid]._defeating = true

        Events.fire("on_lethal_damage", { target_id = uid, amount = 50, context = {} })
        Combat.process_defeat(uid, nil, function() end)

        assert.is_not_nil(State.units[uid], "the handler did not take the unit")
        assert.are.equal(0, State.players.player2.mastery, "no Heart award on top of the in-flight defeat")
        assert.are.equal(0, State.players.player1.mastery)
        assert.are.equal(0, #State.players.player1.hand, "no return-to-hand from this handler")
        assert.are.equal(2, #State.units[uid].attachments, "the kit is untouched (Heart + bow)")
        assert.are.equal(0, #destroys)
    end)

    -- (i)/(j) Entrap the Mind + a Heart carrier (R-S53-6). The entrap flips
    -- `owner` to the caster; its lethal-damage restore must run STRICTLY
    -- before every Heart handler, or the Heart reads the flipped owner.
    describe("an Entrapped Heart carrier (R-S53-6)", function()
        ---player2 casts Entrap on player1's carrier, inside a player2 activation.
        ---@return string uid
        local function entrapped(both_seats)
            local uid = carrier(CARRIER, { BOW })
            if both_seats then
                Legacies.register("player2", HEART)
            end
            State.units.s53_caster = {
                guid = "guid_s53_caster",
                card_name = "Arcane Sentinel",
                owner = "player2",
                position = { 6, 1, 0 },
                exhausted = false,
                health = 10,
                max_health = 10,
                conditions = {},
                attachments = {},
                attachment_guids = {},
                stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 10 },
                skills = {},
            }
            State.active_player = "player2"
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            Actions.begin_activation("s53_caster")
            assert.is_not_nil(State.current_activation, "PRECONDITION: the caster is activating")
            assert.is_true(Legacies.resolve_entrap_the_mind("player2", uid), "PRECONDITION: Entrap accepted")
            assert.are.equal("player2", State.units[uid].owner, "PRECONDITION: the owner is flipped to the caster")
            return uid
        end

        it("(i) both seats hold the Heart: the TRUE owner's opponent is paid, once; card to the TRUE owner", function()
            local uid = entrapped(true)

            kill(uid)

            assert.is_nil(State.units[uid], "PRECONDITION: the carrier left the table")
            -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no kit term.
            assert.are.equal(5, State.players.player2.mastery, "player1 lost its unit -- player2 gains 5")
            assert.are.equal(0, State.players.player1.mastery, "the true owner is never paid for its own loss")
            assert.are.equal(1, count_in(State.players.player1.hand, CARRIER), "the TRUE owner's hand")
            assert.are.equal(0, count_in(State.players.player2.hand, CARRIER), "never the caster's")
            assert.are.equal(1, #lines_with("was defeated"))
        end)

        it("(j) only the true owner holds the Heart: its handler still sees its own unit", function()
            local uid = entrapped(false)

            kill(uid)

            assert.is_nil(State.units[uid], "the carrier was defeated")
            -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no kit term.
            assert.are.equal(5, State.players.player2.mastery)
            assert.are.equal(0, State.players.player1.mastery)
            assert.are.equal(1, count_in(State.players.player1.hand, CARRIER))
        end)

        -- Before S220 this pinned the Entrap restore's priority strictly below
        -- the Heart's priority-1 on_lethal_damage handler. S220 removed that
        -- handler: the Heart is decided in process_defeat, after the restore.
        it("no Heart handler listens on on_lethal_damage; the Entrap restore stays first (priority 0)", function()
            entrapped(false)
            local heart_seen, entrap_p = false, nil
            for _, h in ipairs(Events._handlers.on_lethal_damage or {}) do
                if type(h.source_id) == "string" and h.source_id:find("everlasting_heart", 1, true) then
                    heart_seen = true
                elseif type(h.source_id) == "string" and h.source_id:find("legacy:entrap_the_mind:", 1, true) then
                    entrap_p = h.priority
                end
            end
            assert.is_false(heart_seen, "the Heart has no lethal-damage handler since S220")
            assert.are.equal(0, entrap_p, "the Entrap restore runs before every priority-1 handler")
        end)
    end)

    -- =========================================================
    -- R-S53-7: Caldera's Fist ("destroy an item equipped to a unit you own")
    -- must not offer items on an ENTRAPPED enemy. Entrap flips `owner` to the
    -- caster, and the Fist collects by `owner` -- so without the fix the caster
    -- could destroy the enemy's item, the S53 award would pay the TRUE owner
    -- (who lost it), Hammerhaft would pay the caster, and the card would go to
    -- the caster's discard.
    -- =========================================================
    describe("Caldera's Fist and an Entrapped enemy (R-S53-7)", function()
        local RING = "Ring of Vitality" -- real row: attachment, echo_cost 3

        ---@param uid string
        ---@param owner string
        ---@param pos table
        ---@param item string|nil
        local function plain_unit(uid, owner, pos, item)
            State.units[uid] = {
                guid = "guid_" .. uid,
                card_name = "Arcane Sentinel",
                owner = owner,
                position = pos,
                exhausted = false,
                health = 20,
                max_health = 20,
                conditions = {},
                attachments = {},
                attachment_guids = {},
                deployed_this_round = false,
                stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
                skills = {},
            }
            if item then
                assert.is_true(
                    EffectRegistry.equip_attachment(uid, item, nil, { reason = "play" }),
                    "PRECONDITION: " .. uid .. " wears " .. item
                )
            end
        end

        ---player2 holds Caldera's Fist and Entraps player1's `s53_thrall`,
        ---which wears the Ring. Returns the Fist's offered option labels when
        ---the thrall attacks `victim_id` (nil when no Fist prompt was raised).
        ---@param victim_id string
        ---@return string[]|nil labels
        local function thrall_attacks(victim_id)
            Legacies.register("player2", "Caldera's Fist")
            plain_unit("s53_caster", "player2", { 8, 1, 0 })
            plain_unit("s53_thrall", "player1", { 0, 1, 0 }, RING)
            State.active_player = "player2"
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            Actions.begin_activation("s53_caster")
            assert.is_not_nil(State.current_activation, "PRECONDITION: the caster is activating")
            assert.is_true(Legacies.resolve_entrap_the_mind("player2", "s53_thrall"), "PRECONDITION: Entrap accepted")
            assert.are.equal("player2", State.units.s53_thrall.owner, "PRECONDITION: the owner is flipped")

            local labels = nil
            State._decision_auto_resolver = function(d)
                if d.type == "calderas_fist" then
                    labels = {}
                    for _, opt in ipairs(d.context.options) do
                        labels[#labels + 1] = opt.label
                    end
                end
                return nil
            end
            Combat.apply_damage(victim_id, 3, { source = "attack", source_unit_id = "s53_thrall" }, function() end)
            if not labels and State.pending_decision and State.pending_decision.type == "calderas_fist" then
                labels = {}
                for _, opt in ipairs(State.pending_decision.context.options) do
                    labels[#labels + 1] = opt.label
                end
            end
            return labels
        end

        ---@param labels string[]|nil
        ---@param needle string
        ---@return boolean
        local function offers(labels, needle)
            for _, l in ipairs(labels or {}) do
                if l:find(needle, 1, true) then
                    return true
                end
            end
            return false
        end

        it("does not offer the entrapped enemy's item to the caster", function()
            plain_unit("s53_victim", "player1", { 2, 1, 0 })

            local labels = thrall_attacks("s53_victim")

            assert.is_false(offers(labels, RING), "the Ring is the TRUE owner's -- the caster does not own it")
            assert.are.equal(0, State.players.player1.mastery, "no item-destroyed award was paid")
            assert.are.equal(1, #State.units.s53_thrall.attachments, "the Ring is still worn")
        end)

        it("control: the caster's OWN unit's bow is still offered when the thrall hits it", function()
            plain_unit("s53_own", "player2", { 2, 1, 0 }, BOW)

            local labels = thrall_attacks("s53_own")

            assert.is_true(
                offers(labels, BOW),
                "the caster really owns this bow: " .. table.concat(labels or {}, " | ")
            )
            assert.is_false(offers(labels, RING), "and still never the thrall's Ring")
        end)

        it("Entrap marks the controlled unit with its true owner and clears it on restore", function()
            plain_unit("s53_victim", "player1", { 2, 1, 0 })
            thrall_attacks("s53_victim")
            assert.are.equal("player1", State.units.s53_thrall._entrapped_true_owner, "set by the flip")

            Events.fire("on_activation_end", { unit_id = "s53_caster" })

            assert.are.equal("player1", State.units.s53_thrall.owner, "PRECONDITION: control returned")
            assert.is_nil(State.units.s53_thrall._entrapped_true_owner, "cleared by the restore")
        end)
    end)
end)
