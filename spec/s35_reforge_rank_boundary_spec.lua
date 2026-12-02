-- S35 fix round (DBR-1) -- the Reforge rank-gate boundary pair, pinned on
-- REAL CARD_DB rows.
--
-- The S35 rank truthing (item 6 + the census-gap extension) flipped a
-- presence-gated gate the stage never listed: Reforge's item-rank <= unit-rank
-- check (Phases._get_reforge_targets + _skill_resolvers["reforge"]) skips when
-- EITHER rank is nil and enforces via Config.RANK_ORDER when both are present.
-- Pre-truthing, a unique item's rank was nil, so the gate never fired and a
-- unique item could be Reforged onto ANY ally. Post-truthing the gate sees the
-- truth: RANK_ORDER unique=3, so a unique item now refuses a basic (1) or
-- elite (2) bearer. SESSION OWNER'S RULING (2026-09-06): ACCEPT the flip --
-- this is the gate working as written, not a regression.
--
-- Real rows, so the pin is double-sided: it goes red if the DATA reverts
-- (Winged Sandals / Herald of Salvation losing rank "unique") OR if either
-- gate is neutered. Both halves of the mirror are sampled -- the picker
-- (phases.lua) and the resolver (effects/skills.lua) flip TOGETHER.
--
-- S164: the divergence this note recorded (the engine compared the equip
-- TARGET's rank; the printed text and the July 2026 FAQ name the CASTER's) is
-- closed; the examples below are amended to the caster's rank.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("terrain")
require("bridge")
require("phases")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S35 Reforge rank boundary (unique-rank truthing)", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
    end)

    ---@param opts table
    ---@return string
    local function make_unit(opts)
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    ---@param unit_id string
    local function activate(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    -- Fixture sanity: the pin is only as real as its rows. If any of these
    -- go red, the DATA moved -- fix the data (or this file's premise), not
    -- the gate.
    it("fixture: the three real rows carry the ranks the boundary needs", function()
        assert.are.equal("unique", CARD_DB["Winged Sandals"].rank, "Winged Sandals is the unique-rank item")
        assert.are.equal("attachment", CARD_DB["Winged Sandals"].card_type)
        assert.are.equal("basic", CARD_DB["Cabra Mauler"].rank, "Cabra Mauler is the basic bearer")
        assert.are.equal("unique", CARD_DB["Herald of Salvation"].rank, "Herald of Salvation is the unique bearer")
    end)

    -- S164 (amended with its reason): the rank is the CASTER's, not the equip target's. Reforge: "Choose an
    -- item of this unit's rank or lower from your discard pile"; July 2026 FAQ, REFORGE: "Does this ability
    -- consider the rank of the unit using this ability or the one equipping the item ...? A: The unit using this
    -- ability." (delegated ruling 31; review12d D6). The boundary pair now sits on the caster.
    it("filter: a basic caster offers a unique item to NOBODY; a unique caster offers it to a basic ally", function()
        local caster = make_unit({
            unit_id = "caster",
            owner = "player1",
            position = { 0, 1, 0 },
            card_name = "Cabra Mauler",
            skills = { { name = "Reforge", level = 1 } },
        })
        make_unit({
            unit_id = "ally_basic",
            owner = "player1",
            position = { 0, 1, 2 },
            card_name = "Cabra Mauler",
        })
        make_unit({
            unit_id = "ally_unique",
            owner = "player1",
            position = { 2, 1, 0 },
            card_name = "Herald of Salvation",
        })
        local got = Phases._get_reforge_targets(caster, "Winged Sandals", 6)
        assert.are.same({}, got, "a basic caster (1) cannot Reforge a unique item (3), onto anyone")
        local herald = make_unit({
            unit_id = "caster_unique",
            owner = "player1",
            position = { -2, 1, 0 },
            card_name = "Herald of Salvation",
            skills = { { name = "Reforge", level = 1 } },
        })
        local ids = {}
        for _, e in ipairs(Phases._get_reforge_targets(herald, "Winged Sandals", 6)) do
            ids[e.unit_id] = true
        end
        assert.is_true(
            ids["ally_basic"],
            "a unique caster (3 >= 3) equips it on a BASIC ally: the target's rank is not read"
        )
    end)

    it("resolver: a basic caster's unique item is refused even onto a unique bearer; it stays in discard", function()
        local caster = make_unit({
            unit_id = "caster",
            owner = "player1",
            position = { 0, 1, 0 },
            card_name = "Cabra Mauler",
            skills = { { name = "Reforge", level = 1 } },
        })
        local target = make_unit({
            unit_id = "ally_unique",
            owner = "player1",
            position = { 0, 1, 2 },
            card_name = "Herald of Salvation",
        })
        State.players.player1.discard = { "Winged Sandals" }
        activate(caster)

        local result
        APSkills.use_skill(caster, "Reforge", { "Winged Sandals", target }, function(r)
            result = r
        end)

        assert.is_false(result.valid, "the resolver must mirror the picker's refusal")
        assert.are.same({ "Winged Sandals" }, State.players.player1.discard, "a refused Reforge moves nothing")
        assert.are.equal(0, #State.units[target].attachments)
    end)

    it("resolver: a unique caster equips the unique item on a basic ally", function()
        local caster = make_unit({
            unit_id = "caster",
            owner = "player1",
            position = { 0, 1, 0 },
            card_name = "Herald of Salvation",
            skills = { { name = "Reforge", level = 1 } },
        })
        local target = make_unit({
            unit_id = "ally_basic",
            owner = "player1",
            position = { 0, 1, 2 },
            card_name = "Cabra Mauler",
        })
        State.players.player1.discard = { "Winged Sandals" }
        activate(caster)

        local result
        APSkills.use_skill(caster, "Reforge", { "Winged Sandals", target }, function(r)
            result = r
        end)

        assert.is_true(result.valid, "unique caster, basic bearer: the accepted side of the boundary")
        assert.are.equal(0, #State.players.player1.discard)
        assert.are.same({ "Winged Sandals" }, State.units[target].attachments)
    end)
end)
