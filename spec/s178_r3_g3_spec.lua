-- S178 round 3, group 3: no engine build inside TTS while the agent plays. The closures a mirror build called
-- (named again by the function index, or turned into recipes), the transient value handlers (named registrations
-- the mirror re-registers), and the announced fallbacks.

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
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.convoke")
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")
require("agent_view")
require("agent_link")
require("agent_snapshot")

local SN = AgentSnapshot

describe("S178 r3 group 3: the function index", function()
    after_each(function()
        SN.reset_fn_index()
    end)

    it("G3a-1 names every function of Bot._M7's constant tables, by a path that finds it again", function()
        -- (D7 / F7 / E6: 52 of the 54 measured fallbacks were M7.DECK_DRAWS / M7.CAST_PLANS shipped as closure
        -- stubs: the index visited Bot._M7 first at depth 2 through an alias and never descended into it)
        -- an alias of Bot._M7 two levels down a global that sorts before Bot (the live game has such paths)
        _G.AAG3 = { x = { m7 = Bot._M7 } }
        SN.reset_fn_index()
        SN.fn_name(print)
        _G.AAG3 = nil
        local n = 0
        for _, tname in ipairs({ "DECK_DRAWS", "CAST_PLANS" }) do
            for k, f in pairs(Bot._M7[tname]) do
                if type(f) == "function" then
                    n = n + 1
                    local name = SN.fn_name(f)
                    assert.is_truthy(name, tname .. "[" .. tostring(k) .. "] has no name")
                    assert.are.equal(f, SN.path_get(name), "the name " .. tostring(name) .. " finds another value")
                end
            end
        end
        assert.is_true(n > 5)
    end)

    it("G3a-2 a table reached first deep is still expanded where it is reached shallower", function()
        _G.ZZG3 = { a = { b = { c = {} } } }
        local deep = { fn = function() end }
        _G.ZZG3.a.b.c.t = deep -- depth 3: not expanded there
        _G.AAG3 = { t = deep } -- depth 1 (sorted after ZZ? no: AA first) -- the order must not matter
        _G.ZZG3.a.x = deep
        SN.reset_fn_index()
        local name = SN.fn_name(deep.fn)
        _G.ZZG3, _G.AAG3 = nil, nil
        assert.are.equal("AAG3.t.fn", name)
    end)

    it("G3a-3 the shallowest path wins over an alias reached first in sorted order", function()
        local t = { fn = function() end }
        _G.AAG3 = { x = { y = t } } -- depth 2 alias, sorted first
        _G.ZZG3 = { t = t } -- depth 1
        SN.reset_fn_index()
        local name = SN.fn_name(t.fn)
        _G.ZZG3, _G.AAG3 = nil, nil
        assert.are.equal("ZZG3.t.fn", name)
    end)
end)

local PRISTINE_EVENTS = Events.snapshot()
local RAIDER = "Boneclaw Raider"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end
local function args(...)
    return { n = select("#", ...), ... }
end

local function card_unit(id, owner, pos, card_name)
    local card = CARD_DB[card_name]
    local stats = Bridge._map_card_stats(card)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = {},
        max_health = stats.hp,
        health = stats.hp,
    })
    return id
end

local function reset()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    State.current_phase = "action"
    State.round = 2
    Bot._cast_plan = nil
    Bot._cost_pick = nil
    Bot._barter_found = nil
    Bot._tether_plan = nil
end

local function restore()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    _tts_mock.restore()
end

describe("S178 r3 group 3: the bot answers' deliveries are recipes", function()
    before_each(reset)
    after_each(restore)

    it("G3a-4 every new recipe has its check; each check refuses the other seat or a bad argument", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 10, 1, 10 }, RAIDER)
        local ok_cases = {
            { "arm_plan", args("player2", "Healing Light") },
            { "bid_deliver", args("Healing Light") },
            { "kb_button", args(0) },
            { "kb_button", args(3, "push") },
            { "cost_pick", args("Soul Tithe", "T") },
            { "barter_found", args("player2", "Some Item") },
            -- (round 6, REVIEW6A I-B: amended from args("why"): the die recipe carries no text)
            { "die_roll", args() },
            { "equip_target", args("player2", "Healing Light", "T") },
            { "equip_select", args("player2", "Healing Light", "T") },
        }
        -- (round 6, REVIEW6A I-B, amended: cost_pick and barter_found now check their strings against the seat's
        -- pending prompt -- its card, its offered values)
        State.pending_decision = {
            type = "action_select_spell_slot_item",
            player_key = "player2",
            context = { card_name = "Soul Tithe", options = { { value = "Some Item" } } },
        }
        for _, c in ipairs(ok_cases) do
            assert.is_function(Bot.RECIPES[c[1]], c[1])
            assert.is_function(Bot.RECIPE_CHECK[c[1]], c[1] .. " has no check")
            local fn, why = Bot.recipe_checked(c[1], c[2], "player2")
            assert.is_function(fn, c[1] .. ": " .. tostring(why))
        end
        local pd_offer = State.pending_decision
        State.pending_decision = nil
        local bad = {
            { "arm_plan", args("player1", "Healing Light") },
            { "arm_plan", args("player2", "No Such Card") },
            { "bid_deliver", args("No Such Card") },
            { "kb_button", args(2) }, -- a decline is 0
            { "kb_button", args(1.5, "push") },
            { "kb_button", args(3, "push now") },
            { "cost_pick", args("Soul Tithe", "nobody") },
            { "barter_found", args("player1", "Some Item") },
            { "die_roll", args({}) },
            { "die_roll", args("why") }, -- (round 6, I-B) any text
            { "equip_target", args("player2", "Healing Light", "R") },
            { "equip_target", args("player1", "Healing Light", "T") },
            { "equip_select", args("player2", "No Such Card", "T") },
            { "equip_select", args("player2", "Healing Light", "R") },
            { "tether_plan", args("T", "Healing Light", "x") }, -- no activation
            { "reforge_sent", args("player2") }, -- no activation
            { "reaction_before", args("player2", "Healing Light") }, -- no open prompt
            { "echo_pick", args("player2", "Healing Light") }, -- no planned fetch
        }
        for _, c in ipairs(bad) do
            assert.is_nil((Bot.recipe_checked(c[1], c[2], "player2")), c[1] .. " accepted a bad argument")
        end
        -- (round 6, I-B) strings the prompt does not offer
        State.pending_decision = pd_offer
        assert.is_nil((Bot.recipe_checked("barter_found", args("player2", "Other Item"), "player2")))
        assert.is_nil((Bot.recipe_checked("cost_pick", args("Other Skill", "T"), "player2")))
        State.pending_decision = nil
    end)

    it("G3a-5 the recipes do what the closures did", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        Bot.recipe("arm_plan", "player2", "Healing Light")()
        assert.are.equal("Healing Light", Bot._cast_plan.card_name)
        assert.are.equal("player2", Bot._cast_plan.pk)
        Bot.recipe("cost_pick", "Soul Tithe", "T")()
        assert.are.same({ name = "Soul Tithe", unit_id = "T", health = State.units.T.health }, Bot._cost_pick)
        Bot.recipe("barter_found", "player2", "Some Item")()
        assert.are.same({ pk = "player2", name = "Some Item" }, Bot._barter_found)
        local clicked = 0
        stub(_G, "onKnockbackBtn0Click", function()
            clicked = clicked + 1
        end)
        Bot.recipe("kb_button", 0)()
        assert.are.equal(1, clicked)
        -- the bid recipe: the module-local _deliver_bid with the delivery's own decision (a card the seat does not
        -- hold: nothing is sent, no fault)
        local okb = pcall(Bot.recipe("bid_deliver", "Healing Light"), { type = "setup_bid", player_key = "player2" })
        assert.is_true(okb)
        local pushed = {}
        stub(_G, "onKnockbackBtn3Click", function()
            pushed[#pushed + 1] = 3
        end)
        Bot.recipe("kb_button", 3, "push")()
        assert.are.same({ 3 }, pushed)
    end)

    it("G3a-6 a raised reaction prompt's answer carries the reaction recipe; a silent one keeps its closure", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        local d = { type = "swift_reaction", player_key = "player2", context = { window_type = "x" } }
        State.pending_decision = d
        local a = Bot._reaction_answer(d, "Healing Light")
        local spec = Bot.recipe_of(a.before)
        assert.are.equal("reaction_before", spec and spec.name)
        assert.is_function((Bot.recipe_checked("reaction_before", args("player2", "Healing Light"), "player2")))
        State.pending_decision = nil
        local silent = Bot._reaction_answer({ player_key = "player2", context = {} }, "Healing Light")
        assert.is_nil(Bot.recipe_of(silent.before))
    end)
end)

describe("S178 r3 group 3: transient value handlers are named, the far side registers them again", function()
    before_each(reset)
    after_each(restore)

    it("G3b-1 a named stat_add is the closure it replaced: the stat reads the same", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        local base = Combat.effective_stat("T", "acc")
        Events.on_recipe("on_compute_stat", "stat_add", { "T", "acc", -2 }, { source_id = "wild_strike_acc:T" })
        assert.are.equal(base - 2, Combat.effective_stat("T", "acc"))
        assert.are.equal(Combat.effective_stat("T", "pow_mod"), Combat.effective_stat("T", "pow_mod"))
        Events.off("wild_strike_acc:T")
        assert.are.equal(base, Combat.effective_stat("T", "acc"))
    end)

    it(
        "G3b-2 the eleven transient registrations are named (no closure left on a value event at those sites)",
        function()
            local function src(rel)
                local f = assert(io.open(rel, "r"))
                local s = f:read("*a")
                f:close()
                return s
            end
            local want = {
                ["lua/effects/skills.lua"] = {
                    "wild_strike_acc",
                    "smite_acc",
                    "sweep_acc",
                    "master_seed",
                    "master_pow_mod",
                },
                ["lua/actions.lua"] = { "swift_acc_mod" },
                ["lua/effects/spells.lua"] = { "rebounding_pow" },
                ["lua/effects/templates.lua"] = { '"stat_add"' },
            }
            for rel, keys in pairs(want) do
                local s = src(rel)
                for _, k in ipairs(keys) do
                    assert.is_truthy(s:find(k, 1, true), rel .. " lost " .. k)
                end
            end
            -- the transient sites' closures are gone: on_compute_stat closures remain only at the long-lived sites the
            -- far side rebuilds from the state (spells.lua 2: an activation effect builder each; terrain, stat_mods,
            -- registry: one each)
            local n = 0
            for _, rel in ipairs({
                "lua/effects/skills.lua",
                "lua/actions.lua",
                "lua/effects/spells.lua",
                "lua/effects/templates.lua",
            }) do
                for _ in src(rel):gmatch('Events%.on%("on_compute_stat", function') do
                    n = n + 1
                end
            end
            assert.are.equal(2, n)
        end
    )

    it("G3b-3 the capture names them with their place in TTS's order; the far side registers them so", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        Events.on_recipe("on_compute_stat", "stat_add", { "T", "acc", -2 }, { source_id = "wild_strike_acc:T" })
        local list = SN.named_handlers()
        assert.are.equal(1, #list)
        local r = list[1]
        assert.are.equal("on_compute_stat", r.e)
        assert.are.equal("wild_strike_acc:T", r.s)
        assert.are.equal("stat_add", r.r)
        assert.are.same({ "T", "acc", -2 }, r.a)
        local tts_acc = Combat.effective_stat("T", "acc")
        -- the far side: the handler is not there (it rebuilds from the state only)
        Events.off("wild_strike_acc:T")
        local ok, why = SN.install_named(list)
        assert.is_true(ok, tostring(why))
        assert.are.equal(tts_acc, Combat.effective_stat("T", "acc"))
        -- the next load without it drops it again
        assert.is_true((SN.install_named({})))
        assert.are.equal(tts_acc + 2, Combat.effective_stat("T", "acc"))
    end)

    it("G3b-4 an unknown recipe refuses (the decision is never built with another number)", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        local bad = { { e = "on_compute_stat", s = "x:T", p = 3, r = "no_such", a = {} } }
        assert.is_false((SN.install_named(bad)))
        -- (round 4, F-E) "another order" no longer refuses: TTS's order ships for every handler and the mirror takes
        -- it (spec/s178_r4_spec.lua FE1, FE2); the order half of this test is deleted
        SN.install_named({})
    end)
end)

describe("S178 r3 group 3: a position prompt's probe travels as its name", function()
    before_each(reset)
    after_each(restore)

    it("G3c-1 a named check in the open decision is shipped by name and made again on the far side", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        local calls = {}
        Events.RECIPES.zz_g3_probe = function(A, dest)
            calls[#calls + 1] = { A.k, dest }
            return dest == A.k, "why"
        end
        State.pending_decision = {
            type = "action_select_spell_slot_position",
            player_key = "player2",
            context = { check = Events.named("zz_g3_probe", { k = 7 }) },
        }
        local text = SN.capture({ seat = "player2" })
        assert.is_truthy(text:find('"q":"zz_g3_probe"', 1, true), "shipped as its name")
        local g = SN.decode(text)
        local vals = SN.materialize(g)
        local d = vals["State.pending_decision"]
        assert.is_table(d, "the decision came back")
        local check = d.context.check
        assert.is_function(check)
        assert.is_not_nil(Events.named_of(check))
        assert.are.equal(true, (check(7)))
        assert.are.equal(false, (check(3)))
        Events.RECIPES.zz_g3_probe = nil
    end)

    it("G3c-2 the three position prompts' checks are named functions", function()
        local f = assert(io.open("lua/phases.lua", "r"))
        local s = f:read("*a")
        f:close()
        local _, n1 = s:gsub('Events%.named%("skill_position_check"', "")
        local _, n2 = s:gsub('Events%.named%("spell_position_check"', "")
        local n = n1 + n2
        local _, m = s:gsub("check = function%(dest%)", "")
        assert.are.equal(0, m, "a position check left as a closure")
        assert.are.equal(3, n)
    end)
end)

describe("S178 r3 group 3: placement deliveries are recipes", function()
    before_each(reset)
    after_each(restore)

    it(
        "G3c-3 carry / skip / confirm are checked: no placement, another seat or a piece not the seat's is refused",
        function()
            assert.is_nil((Bot.recipe_checked("carry", args("player2", "g1", 1, 2, 0), "player2")), "no placement")
            assert.is_nil((Bot.recipe_checked("skip_terrain", args("player2"), "player2")), "no placement")
            assert.is_nil((Bot.recipe_checked("placement_confirm", args(), "player2")), "no placement")
            State.placement = { stage = "husks", _drops_open = true }
            State.husk_tray = { hz = true }
            State.husks = {}
            assert.is_function((Bot.recipe_checked("carry", args("player2", "hz", 1, 2, 0), "player2")))
            assert.is_nil((Bot.recipe_checked("carry", args("player1", "hz", 1, 2, 0), "player2")), "another seat")
            assert.is_nil((Bot.recipe_checked("carry", args("player2", "zz", 1, 2, 0), "player2")), "not a tray husk")
            assert.is_nil((Bot.recipe_checked("carry", args("player2", "hz", 0 / 0, 2, 0), "player2")), "nan")
            State.husks = { { guid = "hz" } }
            assert.is_nil((Bot.recipe_checked("carry", args("player2", "hz", 1, 2, 0), "player2")), "already placed")
            assert.is_function((Bot.recipe_checked("skip_terrain", args("player2"), "player2")))
            assert.is_nil((Bot.recipe_checked("skip_terrain", args("player1"), "player2")))
            assert.is_function((Bot.recipe_checked("placement_confirm", args(), "player2")))
            local carried = nil
            stub(Bot, "carry", function(pk, g, pt, yaw)
                carried = { pk, g, pt[1], pt[2], yaw }
            end)
            Bot.recipe("carry", "player2", "hz", 1, 2, 90)()
            assert.are.same({ "player2", "hz", 1, 2, 90 }, carried)
        end
    )
end)

describe("S178 r3 group 3: more cover (mutation survivors)", function()
    before_each(reset)
    after_each(restore)

    it("G3b-5 the before-set compares as a set (TTS's order of the others is not the far side's)", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        local function plain(sid)
            Events.on("on_compute_stat", function() end, { source_id = sid, priority = 3 })
        end
        plain("zz_b:T")
        plain("zz_a:T")
        Events.on_recipe("on_compute_stat", "stat_add", { "T", "acc", -2 }, { source_id = "zz_c:T", priority = 3 })
        local list = SN.named_handlers()
        assert.are.equal("zz_c:T", list[1].s)
        -- the far side rebuilt the two others in ANOTHER order: still the same set before it
        Events.off("zz_a:T")
        Events.off("zz_b:T")
        Events.off("zz_c:T")
        plain("zz_a:T")
        plain("zz_b:T")
        local ok, why = SN.install_named(list)
        SN.install_named({})
        Events.off("zz_a:T")
        Events.off("zz_b:T")
        assert.is_true(ok, tostring(why))
    end)

    -- (round 4, F-E) G3b-6 ("a far-side handler before it is another order: refused") is deleted with the order
    -- refusal: the mirror takes TTS's order itself (SN.apply_handler_order); a handler TTS does not hold on a value
    -- event is still refused by mirror_host.lua's reverse check (test_mirror.py)

    it("G3a-7 a Bot field with no owner rule never ships, even when allowed", function()
        local had = SN.ALLOW and SN.ALLOW.Bot and SN.ALLOW.Bot.zz_undeclared
        if SN.ALLOW and SN.ALLOW.Bot then
            SN.ALLOW.Bot.zz_undeclared = true
            SN.class_memo_reset() -- (shuffle) the rule memo must not outlive this edit
        end
        Bot.zz_undeclared = { secret = "ZZ_SECRET_VALUE" }
        local text = SN.capture({ seat = "player2" })
        Bot.zz_undeclared = nil
        if SN.ALLOW and SN.ALLOW.Bot then
            SN.ALLOW.Bot.zz_undeclared = had
            SN.class_memo_reset() -- (shuffle) the rule memo must not outlive this edit
        end
        assert.is_nil(text:find("ZZ_SECRET_VALUE", 1, true))
    end)
end)

describe("S178 r3 group 3: cover, second round", function()
    before_each(reset)
    after_each(restore)

    -- (round 4, F-A) G3d-1 (the rebuilt rows' digest) is deleted with the digest.

    it("G3d-2 a withheld slot reads as a counted trap in the mirror", function()
        Bot._charge_plan = { unit_id = "R", target_id = "T" }
        SN.install_traps({ skipped = {} }, { ["~withheld"] = { "Bot._charge_plan" } })
        local h0 = SN.trap_hits
        local _ = Bot._charge_plan
        local hits = SN.trap_hits - h0
        SN.install_traps({ skipped = {} }, { ["~withheld"] = {} })
        SN.withheld_now = nil
        assert.are.equal(1, hits)
    end)

    it("G3d-3 a capture step that throws ends the capture at once with no text", function()
        local real = SN.step
        local got, calls = "none", 0
        stub(SN, "step", function(job, budget)
            calls = calls + 1
            if calls == 2 then
                error("boom")
            end
            return real(job, budget)
        end)
        local q = {}
        SN.capture_async({ seat = "player2" }, function(fn)
            q[#q + 1] = fn
        end, function(text)
            got = text
        end)
        while #q > 0 do
            table.remove(q, 1)()
        end
        assert.is_nil(got)
    end)

    it("G3d-4 a placement turn's piece is probed in TTS before its rows are deferred", function()
        local probed = nil
        stub(Geometry, "probe_footprint", function(g)
            probed = g
        end)
        stub(Bot, "terrain_piece", function()
            return "gpiece"
        end)
        stub(AgentView, "rows_defer", function()
            return true
        end)
        local r = AgentView.rows({ kind = "placement", stage = "terrain_size_large", pk = "player2" })
        assert.are.equal(Bot.ROWS_PENDING, r)
        assert.are.equal("gpiece", probed)
    end)
end)
