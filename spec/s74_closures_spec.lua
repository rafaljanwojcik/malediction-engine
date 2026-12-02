require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    State.current_phase = "action"
end

-- S74 (fixer FN's flag): game over is a route that ends an activation without
-- on_activation_end. It now drops the activation records through
-- Spells.abandon_activation_effects, but it skipped the other half of that
-- teardown -- Entrap the Mind's control hand-back -- which every other such
-- route runs (State.end_activation_if_active, S69 ADJ-7).
describe("S74: game over hands Entrap the Mind's control back", function()
    local saved = nil
    local calls = 0
    before_each(function()
        _tts_mock.snapshot()
        reset_all()
        saved = Legacies.restore_entrap_on_abandon
        calls = 0
        Legacies.restore_entrap_on_abandon = function()
            calls = calls + 1
        end
    end)
    after_each(function()
        Legacies.restore_entrap_on_abandon = saved
        _tts_mock.restore()
    end)

    it("calls the restore once", function()
        State.close_flow_for_game_over()
        assert.are.equal(1, calls)
    end)

    it("a throwing restore does not stop the flow closing", function()
        Legacies.restore_entrap_on_abandon = function()
            calls = calls + 1
            error("boom")
        end
        State.pending_decision = { type = "x" }
        assert.has_no.errors(function()
            State.close_flow_for_game_over()
        end)
        assert.are.equal(1, calls)
        assert.is_nil(State.pending_decision)
    end)

    it("a real entrapped unit returns to its true owner", function()
        Legacies.restore_entrap_on_abandon = saved
        State.add_test_unit({
            unit_id = "E",
            owner = "player1",
            position = { 0, 1, 0 },
            skills = {},
            attachments = {},
            stats = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 },
            max_health = 10,
        })
        State.units.E._entrapped_true_owner = "player2"
        State.close_flow_for_game_over()
        assert.are.equal("player2", State.units.E.owner)
        assert.is_nil(State.units.E._entrapped_true_owner)
    end)
end)

-- S74 (fixer FS's residual 6): a seat with NO Soul Sacrifice bearer whose echo
-- covers the reserve but not the spell PLUS the reserve paid the spell and then
-- had the unit silently refused by the resolver (a scripted / bot array -- the
-- picker never offers it). No payment can cover both, so it is a true
-- shortfall: refused up front, nothing spent.
describe("S74: pay_cast_cost refuses a no-bearer cast that cannot also pay the reserve", function()
    before_each(function()
        _tts_mock.snapshot()
        reset_all()
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    it("echo 4, cost 3, reserve 3, no bearer: refused, echo untouched", function()
        State.players.player1.echo = 4
        local got_ok, got_reason = nil, nil
        Spells.pay_cast_cost("player1", "Dimension Breach", 3, true, function(ok, reason)
            got_ok, got_reason = ok, reason
        end, 3)
        assert.is_false(got_ok)
        assert.are.equal("insufficient echo", got_reason)
        assert.are.equal(4, State.players.player1.echo)
    end)

    it("echo 6 covers both: pays echo", function()
        State.players.player1.echo = 6
        local got_ok = nil
        Spells.pay_cast_cost("player1", "Dimension Breach", 3, true, function(ok)
            got_ok = ok
        end, 3)
        assert.is_true(got_ok)
        assert.are.equal(3, State.players.player1.echo)
    end)

    it("no reserve: the old path is untouched (echo 3, cost 3 pays)", function()
        State.players.player1.echo = 3
        local got_ok = nil
        Spells.pay_cast_cost("player1", "Healing Light", 3, true, function(ok)
            got_ok = ok
        end)
        assert.is_true(got_ok)
        assert.are.equal(0, State.players.player1.echo)
    end)
end)

-- S74 (verifier's latent MINOR): with a Soul Sacrifice bearer but a caller that
-- cannot wait for the prompt (no async) or an occupied decision slot, the seam
-- paid echo with NO reserve check -- the spell spent, the unit refused after.
describe("S74: a non-waiting bearer cast that echo cannot cover with the reserve is refused", function()
    before_each(function()
        _tts_mock.snapshot()
        reset_all()
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    local function griza_active()
        State.add_test_unit({
            unit_id = "G",
            owner = "player1",
            card_name = "Griza, Lingering Wound",
            position = { 0, 1, 0 },
            skills = { { name = "Soul Sacrifice", level = 1 } },
            attachments = {},
            stats = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 14 },
            max_health = 14,
        })
        State.current_activation = { unit_id = "G", ap = 2 }
        assert.is_not_nil(Spells.soul_sacrifice_unit("player1", 4), "fixture: Griza is a bearer")
    end

    it("no async: echo 5, cost 4, reserve 3 -> refused, nothing spent", function()
        griza_active()
        State.players.player1.echo = 5
        local got_ok, got_reason = nil, nil
        Spells.pay_cast_cost("player1", "Dimension Breach", 4, false, function(ok, reason)
            got_ok, got_reason = ok, reason
        end, 3)
        assert.is_false(got_ok)
        assert.are.equal("insufficient echo", got_reason)
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(14, State.units.G.health)
    end)

    it("occupied slot: the same refusal", function()
        griza_active()
        State.players.player1.echo = 5
        State.pending_decision = { type = "die_roll", player_key = "player2" }
        local got_ok = nil
        Spells.pay_cast_cost("player1", "Dimension Breach", 4, true, function(ok)
            got_ok = ok
        end, 3)
        assert.is_false(got_ok)
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("no async but echo covers spell + reserve: pays echo as before", function()
        griza_active()
        State.players.player1.echo = 7
        local got_ok = nil
        Spells.pay_cast_cost("player1", "Dimension Breach", 4, false, function(ok)
            got_ok = ok
        end, 3)
        assert.is_true(got_ok)
        assert.are.equal(3, State.players.player1.echo)
    end)
end)
