-- S53 / CA-30 -- an item destroyed WITHOUT its bearer being defeated pays the
-- OPPONENT mastery equal to the item's echo cost.
--
-- S121: SUPERSEDED BY THE JULY 2026 RULES; every paying example below now
-- asserts NO mastery. July 2026 FAQ p4 Errata RULEBOOK, ITEMS: "In this
-- version of the rules (July 2026), destroying items does not grant mastery."
-- FAQ p12 ITEMS / p22 SHATTER / p25 WILL OF THE FORGE answer "No" for an item
-- destroyed without its bearer's defeat, by the opponent, and by its owner.
-- RB p16: a defeat pays "mastery equal to the defeated unit's cost" -- no kit.
-- Combat.award_item_destroyed_mastery is removed (its examples are gone).
--
-- THE RULE. docs/reference/game_rules.md §11 Mastery Gains: "If an item is
-- destroyed WITHOUT the unit being defeated -> opponent gains mastery = item's
-- cost", and the FAQ beside it: "Destroying your own item DOES give opponent
-- mastery." Until S53 the engine had ZERO code for it: Shatter, Caldera's Fist,
-- Everlasting Heart's kit and the transfer overflow all destroyed items and
-- moved no mastery at all.
--
-- THE SHAPE OF THE FIX. `EffectRegistry.fire_item_destroyed` is the ONE emitter
-- of `on_item_destroyed`, so it is the one place the rule can live without a
-- second census of call sites. It awards on the RESOLVED reason `destroy`. A
-- defeat already counts the unit AND its kit (`process_defeat`'s
-- `_after_defeat_window` in combat.lua, and Gift of Flesh's half-award), so the
-- two defeat paths now fire a new reason `defeat` -- still a destruction for
-- Hammerhaft's Heritage, never a second mastery payment.
--
-- Ruling R-S53-2: EVERY `destroy`-reason event awards, with no per-site special
-- case -- one rule, one listener.
--
-- Ruling R-S53-3: Deadly Bargain's un-received kit is banish collateral, not a
-- destruction ("Banishing without defeating does NOT give mastery",
-- game_rules.md:61, :415). It fires a third reason, `banish`: Hammerhaft's
-- Heritage is paid (R-S44-2), no mastery moves.
--
-- FIXTURE SHAPE is spec/s43_ca50_spells_spec.lua (logical units, real CARD_DB
-- rows, the scripted door `Spells.play_spell`) and spec/s44_ca52_spec.lua (the
-- Caldera's Fist picker answered through `State._decision_auto_resolver`).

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

describe("S53 CA-30: a destroyed item pays the opponent its echo cost in mastery", function()
    local BOW = "Hunter's Bow" -- real row: attachment, elite, echo_cost 2
    local BEARER_CARD = "Arcane Sentinel" -- real row: unit, basic, echo_cost 4
    local RELIC = "S53 Crown" -- synthetic relic, echo_cost 5

    ---Every printToAll call, in order: `{ msg = string, color = any }`.
    local said

    ---@param needle string
    ---@return table[] every chat line containing `needle`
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

    ---@param uid string
    ---@param owner string
    ---@param opts? table
    ---@return string uid
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = "guid_" .. uid,
            card_name = opts.card_name or BEARER_CARD,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.health or 20,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = opts.max_health or 20 },
            -- Not the card's skill list: Arcane Sentinel's row carries Clumsy,
            -- which refuses every equip (same choice s43_ca50_spells_spec makes).
            skills = opts.skills or {},
        }
        return uid
    end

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
        State.players.player1.mastery = 0
        State.players.player2.mastery = 0

        _G.CARD_DB[RELIC] = { card_type = "relic", name = RELIC, rank = "unique", echo_cost = 5, skills = {} }

        said = {}
        _G.printToAll = function(msg, color)
            table.insert(said, { msg = msg, color = color })
        end
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end

        Bridge._deck_guids = { player1 = nil, player2 = nil }
        Bridge._in_flight_take_guids = {}
        Bridge.show_spell_target_buttons = function() end
        Bridge.show_attack_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
        Bridge.move_attachment_card_to_discard = function()
            return true
        end
        Bridge.move_card_to_discard = function() end
        Bridge.move_card_to_banish = function() end
        Bridge.move_card_to_hand = function() end
        Bridge.return_standee_to_origin = function() end
        Bridge.return_relic_to_deck = function() end
        Bridge.spawn_husk = function() end
        EffectRegistry.reflow_attachment_cards = function()
            return 0
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        _G.CARD_DB[RELIC] = nil
    end)

    -- =========================================================
    -- (a) Shatter -- the canonical "destroyed, bearer survives".
    -- =========================================================
    describe("Shatter", function()
        ---@return string victim_id
        local function shatter_scenario()
            local caster = make_unit("s53_caster", "player1")
            local victim = make_unit("s53_victim", "player2", { position = { 4, 1, 0 } })
            assert.is_true(
                EffectRegistry.equip_attachment(victim, BOW, nil, { reason = "play" }),
                "PRECONDITION: the victim wears Hunter's Bow"
            )
            Engagement.update()
            Actions.begin_activation(caster)
            return victim
        end

        it("pays the CASTER's seat exactly the item's 2, once, and says so in one chat line", function()
            local victim = shatter_scenario()

            cast("Shatter", { victim, BOW })

            assert.is_not_nil(State.units[victim], "PRECONDITION: the victim survived the 2 damage")
            assert.are.equal(0, #State.units[victim].attachments, "PRECONDITION: the bow came off")
            assert.are.equal(1, count_in(State.players.player2.discard, BOW), "the bow is in its owner's discard")
            -- S121 (FAQ p4 / p22): destroying items does not grant mastery.
            assert.are.equal(0, State.players.player1.mastery, "July 2026 FAQ p22: the destroyer gains NO mastery")
            assert.are.equal(0, State.players.player2.mastery, "the item's owner gains nothing")
            assert.are.equal(0, #lines_with("gains 2 mastery"), "no award line")
        end)

        -- (h) the HUD shows it.
        it("the HUD's P1 cell carries the new mastery number on the next UI_Engine.update()", function()
            local victim = shatter_scenario()
            cast("Shatter", { victim, BOW })

            local painted = {}
            _G.UI.setAttribute = function(id, attr, val)
                if attr == "text" then
                    painted[id] = val
                end
            end
            UI_Engine.update()

            assert.is_not_nil(painted.engineP1Info, "the P1 info cell was repainted")
            assert.is_truthy(
                painted.engineP1Info:find("Mastery: 0", 1, true),
                "P1 cell reads: " .. tostring(painted.engineP1Info)
            )
            assert.is_truthy(
                painted.engineP2Info:find("Mastery: 0", 1, true),
                "P2 cell reads: " .. tostring(painted.engineP2Info)
            )
        end)
    end)

    -- =========================================================
    -- (b) the defeat sweep -- counted once, by the defeat.
    -- =========================================================
    describe("the defeat sweep", function()
        it("S121 (RB p16): a killed bearer pays the UNIT cost only: 4, not 4 + 2", function()
            local attacker = make_unit("s53_attacker", "player1")
            local victim = make_unit("s53_dying", "player2", { position = { 3, 1, 0 }, health = 5 })
            assert.is_true(EffectRegistry.equip_attachment(victim, BOW, nil, { reason = "play" }))
            local reasons = {}
            Events.on("on_item_destroyed", function(data)
                table.insert(reasons, data.reason)
            end, { source_id = "s53_sweep_probe", priority = 9 })

            -- `Combat.apply_damage` only zeroes HP; the attack pipeline follows it
            -- with the defeat, exactly as below (see project memory "apply_damage
            -- Doesn't Defeat").
            Combat.apply_damage(victim, 50, { source = "attack", source_unit_id = attacker }, function() end)
            assert.are.equal(0, State.units[victim].health, "PRECONDITION: the attack was lethal")
            Combat.process_defeat(victim, attacker)

            assert.is_nil(State.units[victim], "PRECONDITION: the bearer was defeated")
            assert.are.equal(1, count_in(State.players.player2.discard, BOW), "PRECONDITION: the bow was discarded")
            assert.are.equal(
                4,
                State.players.player1.mastery,
                "July 2026 RB p16: mastery equal to the defeated unit's cost -- Arcane Sentinel 4, no kit term"
            )
            assert.are.equal(0, State.players.player2.mastery)
            assert.are.same({ "defeat" }, reasons, "the sweep fires reason `defeat`")
            assert.are.equal(0, #lines_with("was destroyed"), "no item-destroyed announcement on a defeat")
        end)
    end)

    -- =========================================================
    -- (c) Gift of Flesh -- a defeat, half-awarded, never double-paid.
    -- =========================================================
    describe("Gift of Flesh", function()
        it("S121: its half-award is half the UNIT cost (floor(4 / 2) = 2) and fires reason `defeat`", function()
            local caster = make_unit("s53_caster", "player1")
            local ally = make_unit("s53_ally", "player1", { position = { 10, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(ally, BOW, nil, { reason = "play" }))
            Engagement.update()
            Actions.begin_activation(caster)
            local reasons = {}
            Events.on("on_item_destroyed", function(data)
                table.insert(reasons, data.reason)
            end, { source_id = "s53_gof_probe", priority = 9 })

            cast("Gift of Flesh", { ally })

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was sacrificed")
            assert.are.equal(1, count_in(State.players.player1.discard, BOW), "PRECONDITION: the bow was discarded")
            assert.are.same({ "defeat" }, reasons, "Gift of Flesh is a DEFEAT -- its kit fires `defeat`")
            assert.are.equal(2, State.players.player2.mastery, "July 2026 RB p16: half of the unit's 4, no kit term")
            assert.are.equal(0, State.players.player1.mastery)
            assert.are.equal(31, State.players.player1.echo, "30 - 1 cast + 2 echo for the caster")
            assert.are.equal(0, #lines_with("was destroyed"))
        end)
    end)

    -- =========================================================
    -- Deadly Bargain -- banish collateral (R-S53-3): no mastery.
    -- =========================================================
    describe("Deadly Bargain", function()
        it("no Spirit played: the un-received kit pays NO mastery, but Hammerhaft is still paid", function()
            -- game_rules.md:61 / :415: "Banishing without defeating does NOT
            -- give mastery". R-S44-2 sends the kit to the discard and pays
            -- Hammerhaft; R-S53-3 fires it as `banish`, which §11 never pays.
            local caster = make_unit("s53_caster", "player1")
            local ally = make_unit("s53_ally", "player1", { position = { 10, 1, 0 } })
            assert.is_true(EffectRegistry.equip_attachment(ally, BOW, "s53_bow_guid", { reason = "play" }))
            Engagement.update()
            Actions.begin_activation(caster)
            Legacies.register("player1", "Hammerhaft's Heritage")
            local reasons = {}
            Events.on("on_item_destroyed", function(data)
                table.insert(reasons, data.reason)
            end, { source_id = "s53_db_probe", priority = 9 })

            cast("Deadly Bargain", { ally })

            assert.is_nil(State.units[ally], "PRECONDITION: the ally was banished")
            assert.are.equal(1, count_in(State.players.player1.discard, BOW), "PRECONDITION: the bow was discarded")
            assert.are.same({ "transfer", "banish" }, reasons, "the strip is a transfer, the loss a banish")
            assert.are.equal(0, State.players.player2.mastery, "a banish grants the opponent NO mastery")
            assert.are.equal(0, State.players.player1.mastery)
            assert.are.equal(30, State.players.player1.echo, "30 - 2 cast + 2 Hammerhaft echo for the lost bow")
            assert.are.equal(0, #lines_with("was destroyed"))
        end)
    end)

    -- =========================================================
    -- (d) Hammerhaft's Heritage reads all three destructions: destroy,
    --     defeat, banish.
    -- =========================================================
    describe("Hammerhaft's Heritage", function()
        before_each(function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.echo = 0
        end)

        it("is paid on reason `destroy`", function()
            EffectRegistry.fire_item_destroyed("s53_u", BOW, "player1", "destroy")
            assert.are.equal(2, State.players.player1.echo)
        end)

        it("is paid on reason `defeat` -- a unit dying with its kit is the canonical destroy", function()
            EffectRegistry.fire_item_destroyed("s53_u", BOW, "player1", "defeat")
            assert.are.equal(2, State.players.player1.echo)
        end)

        it("is paid on reason `banish` -- Deadly Bargain's un-received kit (R-S44-2, R-S53-3)", function()
            EffectRegistry.fire_item_destroyed("s53_u", BOW, "player1", "banish")
            assert.are.equal(2, State.players.player1.echo)
        end)

        it("is NOT paid on reason `returned`", function()
            EffectRegistry.fire_item_destroyed("s53_u", BOW, "player1", "returned")
            assert.are.equal(0, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- (e)-(g) the emitter, driven directly.
    -- =========================================================
    describe("EffectRegistry.fire_item_destroyed", function()
        local fired
        before_each(function()
            fired = {}
            Events.on("on_item_destroyed", function(data)
                table.insert(fired, data)
            end, { source_id = "s53_emitter_probe", priority = 9 })
        end)

        -- The relic fixture is SYNTHETIC with echo_cost 5 on purpose: real
        -- relic rows carry no echo_cost, so a real relic could not tell "the
        -- relic gate held" apart from "the cost lookup found nothing".
        it("(e) a relic pays no mastery and fires no event", function()
            local ok = EffectRegistry.fire_item_destroyed("s53_u", RELIC, "player1", "destroy")
            assert.is_false(ok)
            assert.are.equal(0, #fired)
            assert.are.equal(0, State.players.player1.mastery)
            assert.are.equal(0, State.players.player2.mastery)
        end)

        for _, reason in ipairs({ "returned", "transfer", "swap", "rollback", "defeat", "banish", "play" }) do
            it("(f) reason `" .. reason .. "` pays no mastery but still fires", function()
                local ok = EffectRegistry.fire_item_destroyed("s53_u", BOW, "player1", reason)
                assert.is_true(ok)
                assert.are.equal(1, #fired)
                assert.are.equal(reason, fired[1].reason)
                assert.are.equal(0, State.players.player1.mastery)
                assert.are.equal(0, State.players.player2.mastery)
            end)
        end

        it("(f) S121 (FAQ p4): reason `destroy` fires and pays NO mastery", function()
            local ok = EffectRegistry.fire_item_destroyed("s53_u", BOW, "player2", "destroy")
            assert.is_true(ok)
            assert.are.equal(1, #fired)
            assert.are.equal(0, State.players.player1.mastery)
            assert.are.equal(0, State.players.player2.mastery)
        end)

        it("(f) S121 (FAQ p4): an ABSENT reason defaults to `destroy` and pays nothing", function()
            EffectRegistry.fire_item_destroyed("s53_u", BOW, "player1", nil)
            assert.are.equal(0, State.players.player2.mastery)
            assert.are.equal(0, State.players.player1.mastery)
        end)

        it("(f) S121 (FAQ p4): a throwing listener still moves no mastery", function()
            Events.on("on_item_destroyed", function()
                error("S53 hostile listener")
            end, { source_id = "s53_thrower", priority = 1 })
            pcall(EffectRegistry.fire_item_destroyed, "s53_u", BOW, "player1", "destroy")
            assert.are.equal(0, State.players.player2.mastery)
        end)

        it("(g) S121: an unknown owner pays nothing and raises no award line (nothing is ever awarded)", function()
            local ok = EffectRegistry.fire_item_destroyed("s53_u", BOW, "", "destroy")
            assert.is_true(ok, "the event still fires")
            assert.are.equal(0, State.players.player1.mastery)
            assert.are.equal(0, State.players.player2.mastery)
            assert.are.equal(0, #lines_with("gains"), "no award line")
        end)

        it("(g) an unknown item name pays nothing and does not throw", function()
            local ok, err = pcall(EffectRegistry.fire_item_destroyed, "s53_u", "S53 No Such Card", "player1", "destroy")
            assert.is_true(ok, tostring(err))
            assert.are.equal(0, State.players.player1.mastery)
            assert.are.equal(0, State.players.player2.mastery)
        end)
    end)

    -- S121: Combat.award_item_destroyed_mastery is removed (July 2026 FAQ p4:
    -- "destroying items does not grant mastery"); its examples went with it.
    it("S121: Combat.award_item_destroyed_mastery no longer exists; real 1- and 3-cost items pay 0", function()
        assert.is_nil(Combat.award_item_destroyed_mastery)
        EffectRegistry.fire_item_destroyed("s53_u", "Tear of Gold", "player1", "destroy")
        EffectRegistry.fire_item_destroyed("s53_u", "Ring of Vitality", "player2", "destroy")
        assert.are.equal(0, State.players.player1.mastery)
        assert.are.equal(0, State.players.player2.mastery)
    end)

    -- =========================================================
    -- (i) Caldera's Fist -- R-S53-2 on a non-spell path, own item.
    -- =========================================================
    describe("Caldera's Fist", function()
        it("S121 (FAQ p25): spending your OWN item pays the opponent NOTHING", function()
            Legacies.register("player1", "Caldera's Fist")
            local attacker = make_unit("s53_fister", "player1")
            make_unit("s53_target", "player2", { position = { 3, 1, 0 }, health = 10 })
            assert.is_true(EffectRegistry.equip_attachment(attacker, BOW, "s53_bow_guid", { reason = "play" }))
            State._decision_auto_resolver = function(d)
                if d.type ~= "calderas_fist" then
                    return nil
                end
                for _, opt in ipairs(d.context.options) do
                    if opt.label:find(BOW, 1, true) and opt.label:find("+", 1, true) then
                        return { card_name = opt.name }
                    end
                end
                return nil
            end

            Combat.apply_damage("s53_target", 5, { source = "attack", source_unit_id = attacker }, function() end)

            assert.are.equal(0, #State.units[attacker].attachments, "PRECONDITION: the bow was spent")
            assert.are.equal(1, count_in(State.players.player1.discard, BOW), "PRECONDITION: and discarded")
            assert.are.equal(
                0,
                State.players.player2.mastery,
                "July 2026 FAQ p25: own item destroyed -> opponent gains No"
            )
            assert.are.equal(0, State.players.player1.mastery)
        end)
    end)
end)
