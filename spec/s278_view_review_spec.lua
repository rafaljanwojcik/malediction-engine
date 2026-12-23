-- S278 review (faults7 review_findings.md, LUA group L1-L15): the defects three reviewers found in the S278 view
-- change, each pinned here. Fixture shape as spec/s278_view_faults_spec.lua (REAL CARD_DB rows, engine-raised
-- decisions).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S278_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12, Dash, Nimble, pow h4/g2
local GREED = "Tragedy of Greed" -- a Spirit
local GRIZA = "Griza, Lingering Wound" -- Spirit Master
local ARTILLERIST = "Conclave Artillerist" -- Spell Strike, a shooter
local FORGE = "Will of the Forge" -- legacy: Hammerhaft's Heritage, Caldera's Fist
local GAUNTLETS = "Feral Gauntlets" -- Rend 3, Accuracy 2
local FANGS = "Anga-Kith Fangs" -- grants Relentless

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert(ok, "fixture: equip " .. item .. ": " .. tostring(why))
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    State.husks = {}
    State.activation_spell_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.activation_spell_effects = {}
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function texts_of(list)
    local t = {}
    for _, s in ipairs(list or {}) do
        t[#t + 1] = type(s) == "table" and tostring(s.text) or tostring(s)
    end
    return table.concat(t, " || ")
end

-- =========================================================================
describe("S278 review L1: Spell Strike in the activation in progress", function()
    before_each(fresh)
    after_each(teardown)

    it("L1. a non-active Spell Strike unit's free hit NOW keeps the +1 of its owner's spell this activation", function()
        -- Warden's Lancer (Spell Strike) engaged with the ACTIVE enemy Mashr; the Lancer's owner plays a swift spell in
        -- this activation: the engine's free hit gets +1 POW (stat_mods.lua: whichever seat is active)
        card_unit("m", "player1", { 0, 1, 0 }, "Warden's Lancer")
        card_unit("x", "player2", { 1.3, 1, 0 }, MASHR)
        activate("x")
        Spells.mark_spell_played("player1")
        Bot.eval_reset()
        local eng = Bot.attack_profile("m", "x", "melee").dmg.hit
        local AV = view("player2")
        local f = AV.free_hit_fact("x", "move")
        assert.is_table(f, "PRECONDITION: a free hit")
        assert.truthy(f.text:find("hit 60% for " .. eng .. ",", 1, true), "engine hit " .. eng .. ": " .. f.text)
        assert.are.equal(4, eng, "PRECONDITION: the engine's +1 (3 -> 4)")
    end)

    it("L1. the odds' Riposte line of that unit, on the active attacker, keeps the +1 too", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Warden's Lancer")
        card_unit("x", "player2", { 1.3, 1, 0 }, MASHR)
        activate("x")
        Spells.mark_spell_played("player1")
        Bot.eval_reset()
        local eng = Bot.attack_profile("m", "x", "melee").dmg.hit
        local AV = view("player2")
        local o = AV.odds("x", "m")
        local line = tostring(o and o.text):match("Riposte of " .. AV.code("m") .. " on " .. AV.code("x") .. ": [^\n]*")
        assert.truthy(line, AV.json(o or {}))
        assert.truthy(line:find("hit 60% (dmg " .. eng .. ")", 1, true), "engine hit " .. eng .. ": " .. line)
    end)

    it("L1. the odds' free-hit line of that unit, on an engaged active shooter, keeps the +1 too", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Warden's Lancer")
        card_unit("t", "player1", { 0, 1, 7 }, MASHR)
        card_unit("x", "player2", { 1.3, 1, 0 }, ARTILLERIST)
        activate("x")
        Spells.mark_spell_played("player1")
        Bot.eval_reset()
        local eng = Bot.attack_profile("m", "x", "melee").dmg.hit
        local AV = view("player2")
        local o = AV.odds("x", "t")
        local line =
            tostring(o and o.text):match("free hit by " .. AV.code("m") .. " on " .. AV.code("x") .. ": [^\n]*")
        assert.truthy(line, AV.json(o or {}))
        assert.truthy(line:find("(dmg " .. eng .. "), graze", 1, true), "engine hit " .. eng .. ": " .. line)
    end)

    -- verifier item 4a: no card prints Spell Strike with Overwatch or Spellbreaker, so these two use a CONSTRUCTED
    -- unit: the real Warden's Lancer row (Spell Strike) granted the reaction skill the way agent_bridge_view_spec does
    -- (EffectRegistry.grant_skill)
    it("L1. constructed: a non-active Spell Strike unit's Overwatch shot NOW keeps the +1", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Warden's Lancer")
        EffectRegistry.grant_skill("m", { skill_name = "Overwatch", source_id = "spec_l1_ow", level = 1 })
        card_unit("x", "player2", { 1.3, 1, 0 }, MASHR)
        activate("x")
        Spells.mark_spell_played("player1")
        Bot.eval_reset()
        local eng = Bot.attack_profile("m", "x", "melee").dmg.hit
        assert.are.equal(4, eng, "PRECONDITION: the engine's +1 (3 -> 4)")
        local AV = view("player2")
        local ow = AV.overwatch_at("x", { 1.3, 0 })
        assert.are.equal(1, #ow, "PRECONDITION: the Lancer's Overwatch shot: " .. AV.json(ow))
        assert.are.equal("melee", ow[1].kind, AV.json(ow))
        -- the shot's +2 POW on top of the engine's figure with the spell's +1
        assert.are.equal(eng + 2, ow[1].pr.dmg.hit, AV.json(ow))
    end)

    it("L1. constructed: a non-active Spell Strike unit's Spellbreaker shot keeps the +1", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Warden's Lancer")
        EffectRegistry.grant_skill("m", { skill_name = "Spellbreaker", source_id = "spec_l1_sb", level = 1 })
        card_unit("x", "player2", { 1.3, 1, 0 }, MASHR)
        activate("x")
        Spells.mark_spell_played("player1")
        Bot.eval_reset()
        local eng = Bot.attack_profile("m", "x", "melee").dmg.hit
        assert.are.equal(4, eng, "PRECONDITION: the engine's +1 (3 -> 4)")
        local AV = view("player2")
        local sb = AV.spellbreaker_at("player2")
        assert.are.equal(1, #sb, "PRECONDITION: the Lancer hunts the caster: " .. AV.json(sb))
        assert.are.equal("melee", sb[1].kind, AV.json(sb))
        -- the shot's +level (1) POW on top of the engine's figure with the spell's +1
        assert.are.equal(eng + 1, sb[1].pr.dmg.hit, AV.json(sb))
    end)

    it("L1 control. the same unit's figure for its own later activation drops it", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Warden's Lancer")
        card_unit("x", "player2", { 1.3, 1, 0 }, MASHR)
        activate("x")
        local AV = view("player1")
        local before = AV.profile_at("m", "x", { via = "now", kind = "melee" })
        Spells.mark_spell_played("player1")
        AV = view("player1")
        local after = AV.profile_at("m", "x", { via = "now", kind = "melee" })
        assert.are.equal(before.dmg.hit, after.dmg.hit)
    end)
end)

-- =========================================================================
describe("S278 review L3: the kill plan's 'or:' alternative to a charge", function()
    before_each(fresh)
    after_each(teardown)

    local function step_line(AV, t)
        local kp = AV.kill_plan(t)
        return kp.text:match("\n  1%. [^\n]*") or kp.text
    end

    it("L3. a shooter's tie (charge or a shot after a move, the same kill above 0) names the shot", function()
        card_unit("m", "player1", { 0, 1, 0 }, ARTILLERIST)
        card_unit("e", "player2", { 12, 1, 0 }, MASHR, 2)
        card_unit("z", "player2", { -20, 1, -20 }, MASHR)
        activate("m")
        local AV = view("player1")
        local p = AV.attack_plan("m", "e")
        assert.are.equal("charge", p and p.via, "PRECONDITION: the charge kept: " .. AV.json(p or {}))
        assert.is_table(p.alt, AV.json(p))
        local s = step_line(AV, "e")
        assert.truthy(s:find("; or: ranged x1 after a move to (", 1, true), s)
    end)

    it("L3 control. a shooter's tie at 0% is not named", function()
        card_unit("m", "player1", { 0, 1, 0 }, ARTILLERIST)
        card_unit("e", "player2", { 12, 1, 0 }, RAIDER)
        card_unit("z", "player2", { -20, 1, -20 }, MASHR)
        activate("m")
        local AV = view("player1")
        local p = AV.attack_plan("m", "e")
        assert.are.equal("charge", p and p.via, "PRECONDITION: " .. AV.json(p or {}))
        assert.is_nil(p.alt, AV.json(p))
    end)

    it("L3 control. a melee attack after a move on a 0% tie is not named", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 5, 1, 0 }, RAIDER)
        activate("m")
        local AV = view("player1")
        local p = AV.attack_plan("m", "e")
        assert.are.equal("charge", p and p.via, "PRECONDITION: " .. AV.json(p or {}))
        assert.is_nil(p.alt, AV.json(p))
        assert.is_nil(step_line(AV, "e"):find("; or:", 1, true))
    end)

    it(
        "L3 control. a melee attack after a move on a tie above 0 (no more attacks than the charge) is not named",
        function()
            card_unit("m", "player1", { 0, 1, 0 }, MASHR)
            card_unit("e", "player2", { 5, 1, 0 }, RAIDER, 1)
            activate("m")
            local AV = view("player1")
            local p = AV.attack_plan("m", "e")
            assert.are.equal("charge", p and p.via, "PRECONDITION: " .. AV.json(p or {}))
            assert.is_nil(p.alt, AV.json(p))
            assert.is_nil(step_line(AV, "e"):find("; or:", 1, true))
        end
    )
end)

-- =========================================================================
describe("S278 review L4: no Rend after a retaliation or free hit", function()
    before_each(fresh)
    after_each(teardown)

    ---The active Raider (Rend 3 from Feral Gauntlets) has made one melee hit on `e`; then a damage to `e` by it
    ---with combat.lua's own retaliation context (source_context.retaliation, attack_type melee) or an attack's.
    local function one_hit_then(AV, retaliation, via_pipeline)
        local ctx = {
            source = "attack",
            source_unit_id = "a",
            source_context = {
                attack_result = "hit",
                attack = { result_type = "hit", attack_type = "melee" },
                attack_type = "melee",
                retaliation = retaliation or nil,
            },
        }
        AV._dsrc.e = nil
        if via_pipeline then
            Combat.apply_damage("e", 1, ctx)
            AV._dsrc.e = nil
        else
            AV.note_damage("e", ctx)
        end
        return AV.rend_due("a", "e")
    end

    local function setup()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", GAUNTLETS)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("a")
        Combat._die_override = 13
        Combat._die_override_persist = true
        Actions.perform_attack("a", "e", "melee", function() end)
        assert.are.equal(1, Actions.melee_hits_by("a", "e"), "PRECONDITION: one melee hit")
        local AV = view("player1")
        AV.attack_watch_ensure()
        return AV
    end

    -- S289 (December 2026 FAQ, ATTACK p12; owner): Rend is part of the hit's damage, so no Rend is ever "due after"
    -- a hit (AB.rend_due is nil). Was: an attack's record gave a Rend due, a retaliation's did not.
    it("L4. no Rend is due after a hit: an attack's record or a retaliation's", function()
        local AV = setup()
        assert.is_nil(one_hit_then(AV, false, false))
        assert.is_nil(one_hit_then(AV, true, false))
    end)

    it("L4. nor after a pending-damage record", function()
        local AV = setup()
        assert.is_nil(one_hit_then(AV, false, true))
        assert.is_nil(one_hit_then(AV, true, true))
    end)
end)

-- =========================================================================
describe("S278 review L5: a ward's prevented line, final damage", function()
    before_each(fresh)
    after_each(teardown)

    local SHIELDMAGE = "Akhenzan Shieldmage" -- Resistance 1

    local function logged(AV)
        local got = {}
        -- the hook wraps Events.fire_pipeline: put the real one back at teardown
        stub(Events, "fire_pipeline", Events.fire_pipeline)
        AV._prevent_hooked = nil
        AV.install_prevent_log(function(txt)
            got[#got + 1] = txt
        end)
        return got
    end

    it("L5. two wards: neither line counts the other ward among 'its other reductions'", function()
        card_unit("m", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        local AV = view("player1")
        local got = logged(AV)
        Spells.arm_activation_effect("resonant_guard", { target_id = "m", spell_count = 1 })
        Spells.arm_activation_effect("resonant_guard", { target_id = "m", spell_count = 1 })
        Combat.apply_damage("m", 4, { source = "spell" })
        AV._prevent_hooked = nil
        assert.are.equal(2, #got, "PRECONDITION: two ward lines: " .. table.concat(got, " | "))
        -- 4 damage, wards 1 + 1, Resistance 1: it takes 1; the other reductions are Resistance's 1 alone
        for _, l in ipairs(got) do
            assert.truthy(l:find("its other reductions took 1: it takes 1", 1, true), l)
        end
    end)

    it("L5. a continuation still queued (an absorb): no final 'it takes N'", function()
        card_unit("m", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        local AV = view("player1")
        local got = logged(AV)
        Spells.arm_activation_effect("resonant_guard", { target_id = "m", spell_count = 2 })
        -- the engine's own async channel: a handler queues a continuation (as Protection's absorb does) that takes 1
        Events.on("on_damage_about_to_be_dealt", function(p)
            if p.target_id == "m" and type(p.continuations) == "table" then
                p.continuations[#p.continuations + 1] = function(done)
                    p.amount = math.max(0, p.amount - 1)
                    done()
                end
            end
        end)
        local hp0 = State.units.m.health
        Combat.apply_damage("m", 4, { source = "spell" }, function() end)
        AV._prevent_hooked = nil
        local all = table.concat(got, " | ")
        assert.are.equal(hp0, State.units.m.health, "PRECONDITION: the queued absorb took the last 1")
        assert.is_nil(all:find("it takes 1", 1, true), all)
        assert.truthy(all:find("its other reductions took 1: 1 left before any absorb", 1, true), all)
    end)
end)

-- =========================================================================
describe("S278 review L6: the Fist option that loses the Rend names the attacker's item only", function()
    before_each(fresh)
    after_each(teardown)

    it("L6. friendly fire, both units holding Feral Gauntlets: only the attacker's options lose the Rend", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", GAUNTLETS)
        card_unit("f", "player1", { 1.6, 1, 0 }, MASHR)
        equip("f", GAUNTLETS)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        State._legacy_effects.player1 = { FORGE }
        activate("a")
        -- the attacker's first melee hit on f (the engine's counter), and the hit in flight's damage record
        Actions.note_hit("a", "f", "melee", { result_type = "hit" })
        local AV = view("player1")
        AV.note_damage("f", {
            source = "attack",
            source_unit_id = "a",
            -- S289: the Rend rides the hit's own result (Templates.attack_riders)
            source_context = {
                attack = { result_type = "hit", riders = { { name = "Rend", amount = 3 } } },
                attack_type = "melee",
            },
        })
        assert.is_table(AV.rend_in_hit("a", "f"), "PRECONDITION: the Rend is in the hit")
        -- the engine's labels with items of two units (legacies.lua multi_unit): "<card>: <item> (+-2 dmg)"
        local d = {
            type = "calderas_fist",
            player_key = "player1",
            context = {
                unit_id = "a",
                item_name = GAUNTLETS,
                is_attack = true,
                damage = 3,
                target_id = "f",
                attacker_id = "a",
                options = {
                    { label = RAIDER .. ": " .. GAUNTLETS .. " (+2 dmg)", name = "cf1" },
                    { label = RAIDER .. ": " .. GAUNTLETS .. " (-2 dmg)", name = "cf2" },
                    { label = MASHR .. ": " .. GAUNTLETS .. " (-2 dmg)", name = "cf3" },
                    { label = MASHR .. ": " .. GAUNTLETS .. " (+2 dmg)", name = "cf4" },
                },
            },
        }
        local okp, inf = pcall(AV.prompt_info, { pk = "player1", decision = d, kind = "decision" }, d, d.context)
        assert.is_true(okp, tostring(inf))
        local it = type(inf) == "table" and table.concat(inf, " | ") or tostring(inf)
        assert.truthy(it:find("'" .. RAIDER .. ": " .. GAUNTLETS .. " (+2 dmg)' destroys", 1, true), it)
        assert.is_nil(it:find(MASHR .. ": " .. GAUNTLETS .. " (-2 dmg)' destroys", 1, true), it)
        assert.is_nil(it:find(MASHR .. ": " .. GAUNTLETS .. " (+2 dmg)' destroys", 1, true), it)
    end)

    it("L6 control. both units the same card: the label cannot tell them apart, so no such line", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", GAUNTLETS)
        card_unit("f", "player1", { 1.6, 1, 0 }, RAIDER)
        equip("f", GAUNTLETS)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        State._legacy_effects.player1 = { FORGE }
        activate("a")
        Actions.note_hit("a", "f", "melee", { result_type = "hit" })
        local AV = view("player1")
        AV.note_damage("f", {
            source = "attack",
            source_unit_id = "a",
            -- S289: the Rend rides the hit's own result (Templates.attack_riders)
            source_context = {
                attack = { result_type = "hit", riders = { { name = "Rend", amount = 3 } } },
                attack_type = "melee",
            },
        })
        assert.is_table(AV.rend_in_hit("a", "f"), "PRECONDITION: the Rend is in the hit")
        local lab = RAIDER .. ": " .. GAUNTLETS
        local d = {
            type = "calderas_fist",
            player_key = "player1",
            context = {
                unit_id = "a",
                item_name = GAUNTLETS,
                is_attack = true,
                damage = 3,
                target_id = "f",
                attacker_id = "a",
                options = {
                    { label = lab .. " (+2 dmg)", name = "cf1" },
                    { label = lab .. " (-2 dmg)", name = "cf2" },
                    { label = lab .. " (-2 dmg)", name = "cf3" },
                    { label = lab .. " (+2 dmg)", name = "cf4" },
                },
            },
        }
        local okp, inf = pcall(AV.prompt_info, { pk = "player1", decision = d, kind = "decision" }, d, d.context)
        assert.is_true(okp, tostring(inf))
        local it = type(inf) == "table" and table.concat(inf, " | ") or tostring(inf)
        assert.is_nil(it:find("only source of Rend", 1, true), it)
    end)

    it("L6 defender. an enemy's second melee hit on my Gauntlets unit: my Fist options lose no Rend of E1's", function()
        -- verifier's shape, driven through the engine: the enemy Raider (Feral Gauntlets, its only Rend) makes its
        -- second melee hit on my Raider (Feral Gauntlets); I hold Caldera's Fist. Only MY items are listed, so the
        -- labels carry no "<card>:" prefix; destroying them never touches the attacker's Rend.
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", GAUNTLETS)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        equip("e", GAUNTLETS)
        State._legacy_effects.player1 = { FORGE }
        Legacies._register_calderas_fist("player1")
        activate("e")
        local AV = view("player1")
        AV.attack_watch_ensure()
        local info, d2, rd = nil, nil, nil
        local fists = 0
        State._decision_auto_resolver = function(d)
            if d.type == "calderas_fist" then
                fists = fists + 1
                if fists == 2 then
                    d2 = d
                    rd = AV.rend_in_hit("e", "a")
                    local okp, inf =
                        pcall(AgentView.prompt_info, { pk = "player1", decision = d, kind = "decision" }, d, d.context)
                    info = okp and inf or tostring(inf)
                end
                return { decline = true }
            end
            return nil
        end
        Combat._die_override = 13
        Combat._die_override_persist = true
        Actions.perform_attack("e", "a", "melee", function() end)
        assert.are.equal(1, Actions.melee_hits_by("e", "a"), "PRECONDITION: the first attack was a melee hit")
        Actions.perform_attack("e", "a", "melee", function() end)
        assert.is_table(d2, "PRECONDITION: the second hit's Fist prompt")
        assert.are.equal("player1", d2.player_key, "PRECONDITION: the Fist prompt is the defender's")
        -- S289: the Rend is inside this hit's damage (was: due after it)
        assert.is_table(rd, "PRECONDITION: E1's Rend is in this hit")
        for _, o in ipairs(d2.context.options or {}) do
            assert.is_nil(tostring(o.label):find(": ", 1, true), "PRECONDITION: unprefixed label " .. o.label)
        end
        local it = type(info) == "table" and table.concat(info, " | ") or tostring(info)
        assert.truthy(it:find("Caldera's Fist", 1, true), it)
        assert.is_nil(it:find("only source of Rend", 1, true), it)
    end)

    ---The first Fist prompt of one melee attack by `atk` on `tgt` (both holding Anga-Kith Fangs, Relentless): its
    ---decision and its INFO text, read by player1 (who holds Caldera's Fist).
    local function relentless_fist(atk, tgt)
        State._legacy_effects.player1 = { FORGE }
        Legacies._register_calderas_fist("player1")
        activate(atk)
        local AV = view("player1")
        AV.attack_watch_ensure()
        local info, d1 = nil, nil
        State._decision_auto_resolver = function(d)
            if d.type == "calderas_fist" then
                if not d1 then
                    d1 = d
                    assert.is_true(Combat.relentless_ends_with(atk, FANGS), "PRECONDITION: the Fangs are its only one")
                    local okp, inf =
                        pcall(AgentView.prompt_info, { pk = "player1", decision = d, kind = "decision" }, d, d.context)
                    info = okp and inf or tostring(inf)
                end
                return { decline = true }
            end
            return nil
        end
        Combat._die_override = 13
        Combat._die_override_persist = true
        Actions.perform_attack(atk, tgt, "melee", function() end)
        assert.is_table(d1, "PRECONDITION: the Fist prompt")
        assert.are.equal("player1", d1.player_key, "PRECONDITION: the Fist prompt is player1's")
        local lab = false
        for _, o in ipairs(d1.context.options or {}) do
            assert.is_nil(tostring(o.label):find(": ", 1, true), "PRECONDITION: unprefixed label " .. o.label)
            lab = lab or tostring(o.label):find(FANGS, 1, true) ~= nil
        end
        assert.is_true(lab, "PRECONDITION: a Fangs option")
        return type(info) == "table" and table.concat(info, " | ") or tostring(info)
    end

    it("L6 Relentless defender. an enemy whose only Relentless is Fangs hits my Fangs unit: no such line", function()
        -- coordinator follow-up: the same misreading in the Relentless block. The enemy Raider's only Relentless is
        -- its Anga-Kith Fangs; my attacked Raider holds Fangs too; my Fist options would destroy MY Fangs only.
        -- CONSTRUCTED prompt: the engine raises none for this shape (legacies.lua S198 / fix round F4: against a
        -- Relentless hit an item on the unit suffering it offers nothing), so the decision is built here in the
        -- engine's own shape (one seat's units only: labels without the "<card>:" prefix) on real equipped units
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", FANGS)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        equip("e", FANGS)
        State._legacy_effects.player1 = { FORGE }
        activate("e")
        assert.is_true(Combat.relentless_ends_with("e", FANGS), "PRECONDITION: the enemy's Fangs are its only one")
        local AV = view("player1")
        local d = {
            type = "calderas_fist",
            player_key = "player1",
            context = {
                unit_id = "a",
                item_name = FANGS,
                is_attack = true,
                damage = 4,
                target_id = "a",
                attacker_id = "e",
                options = {
                    { label = FANGS .. " (+2 dmg)", name = "cf1" },
                    { label = FANGS .. " (-2 dmg)", name = "cf2" },
                },
            },
        }
        local okp, inf = pcall(AV.prompt_info, { pk = "player1", decision = d, kind = "decision" }, d, d.context)
        assert.is_true(okp, tostring(inf))
        local it = type(inf) == "table" and table.concat(inf, " | ") or tostring(inf)
        assert.truthy(it:find("Caldera's Fist", 1, true), it)
        assert.is_nil(it:find("only source of Relentless", 1, true), it)
    end)

    it("L6 Relentless control. I attack with my only Relentless, the Fangs: the line prints", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", FANGS)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local it = relentless_fist("a", "e")
        assert.truthy(it:find("destroys " .. AgentView.code("a") .. "'s only source of Relentless", 1, true), it)
    end)
end)

-- =========================================================================
-- S289 (December 2026 FAQ, ATTACK p12; owner): Rend is part of the hit's damage, so the Persist recap names no Rend
-- after the hit. Was: "the Rend after it is named".
describe("S278 review L7: the Persist recap names no Rend after the hit", function()
    before_each(fresh)
    after_each(teardown)

    local function setup(hits)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", GAUNTLETS)
        card_unit("e", "player2", { 1.6, 1, 0 }, "Dead-at-Arms")
        activate("a")
        for _ = 1, hits do
            Actions.note_hit("a", "e", "melee", { result_type = "hit" })
        end
        local AV = view("player2")
        AV.note_damage("e", {
            source = "attack",
            source_unit_id = "a",
            source_context = { attack = { result_type = "hit" }, attack_type = "melee" },
        })
        local d = { type = "persist", unit_id = "e", player_key = "player2", context = { target_id = "e", amount = 9 } }
        return AV, tostring(AV.opp_answer_text(d, "persist", { persist = true }, "persist"))
    end

    it("L7. the second melee hit: no Rend clause (its Rend was in the hit's damage)", function()
        local _, t = setup(1)
        assert.truthy(t:find("survives this hit on 1 health and is exhausted", 1, true), t)
        assert.is_nil(t:find("Rend", 1, true), t)
    end)

    it("L7 control. a first hit (no Rend due): no Rend clause", function()
        local _, t = setup(0)
        assert.truthy(t:find("survives this hit on 1 health and is exhausted", 1, true), t)
        assert.is_nil(t:find("Rend", 1, true), t)
    end)
end)

-- =========================================================================
describe("S278 review L8: an exhausted Spirit the pair check refuses for another reason", function()
    before_each(fresh)
    after_each(teardown)

    it("L8. a refusal on line of effect is worded with its own reason, not 'not within its melee reach'", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("s", "player1", { 3, 1, 0 }, GREED)
        State.units.s.exhausted = true
        card_unit("e", "player2", { 4.6, 1, 0 }, MASHR)
        -- the engine's own refusal shape for a blocked line (Combat.validate_attack_geometry's reason)
        stub(APSkills, "spirit_master_pair_check", function()
            return { valid = false, reason = "no line of effect" }
        end)
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        assert.truthy(
            kp.text:find(
                "Spirit Master, but it cannot attack "
                    .. AV.code("e")
                    .. " for "
                    .. AV.code("g")
                    .. " now (no line of effect)",
                1,
                true
            ),
            kp.text
        )
        assert.is_nil(kp.text:find("not within its melee reach", 1, true), kp.text)
    end)
end)

-- =========================================================================
describe("S278 review L9: a typed point at a granted move that provokes nothing", function()
    before_each(fresh)
    after_each(teardown)

    local function check(no_ret)
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.4, 1, 0 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        State.pending_decision = {
            type = "action_granted_move",
            player_key = "player1",
            context = { unit_id = "a", card_name = "Liastrum Stride", no_retaliation = no_ret, max_inches = 4 },
        }
        local r = AV.query({ op = "check_move", unit = AV.code("a"), target = { -2.5, 0 }, granted = true })
        assert.is_true(r.valid == true and r.granted == true, "PRECONDITION: " .. AV.json(r))
        return AV, texts_of(r.stops)
    end

    it("L9. no_retaliation: check_move(granted) carries no free-hit stop", function()
        local _, s = check(true)
        assert.is_nil(s:find("free hit", 1, true), s)
    end)

    it("L9 control. a grant that provokes: the free-hit stop stays", function()
        local _, s = check(false)
        assert.truthy(s:find("free hit", 1, true), s)
    end)
end)

-- =========================================================================
describe("S278 review L12: the Reversion words only for the cast Reversion cancelled", function()
    before_each(fresh)
    after_each(teardown)

    it("L12. a second copy cancelled by another counter in the same activation is 'spent'", function()
        local said = {}
        stub(_G, "printToAll", function(m)
            said[#said + 1] = tostring(m)
        end)
        stub(Phases, "_prompt_action", function() end)
        -- Polinore's Dual Spell: a second channel from the hand in one activation
        card_unit("x", "player1", { 0, 1, 0 }, "Polinore, Prime Archivist")
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER)
        State.players.player1.hand = { "Twin Flames", "Twin Flames" }
        State.players.player2.hand = { "Reversion", "Runefold Ward" }
        activate("x")
        local function cast_countered_by(counter)
            Spells.play_spell("player1", "Twin Flames", { "d" }, function() end)
            for _ = 1, 40 do
                local pd = State.pending_decision
                if not pd then
                    break
                end
                local w = pd.type == "swift_reaction" and pd.context and pd.context.window_type or nil
                State.resolve_decision(
                    (w == "spell_play" and pd.player_key == "player2") and { card_name = counter } or nil
                )
            end
        end
        cast_countered_by("Reversion")
        cast_countered_by("Runefold Ward")
        local cancels = {}
        for _, l in ipairs(said) do
            if l:find("Twin Flames is cancelled -- it does not resolve (", 1, true) then
                cancels[#cancels + 1] = l
            end
        end
        assert.are.equal(2, #cancels, "PRECONDITION: both cancelled: " .. table.concat(said, "\n"))
        assert.truthy(cancels[1]:find("Reversion returns the card", 1, true), cancels[1])
        assert.truthy(cancels[2]:find("(the card and its echo are spent)", 1, true), cancels[2])
    end)
end)

-- =========================================================================
describe("S278 review L14: the S278 gaps that had no spec", function()
    before_each(fresh)
    after_each(teardown)

    it("G36. Rush of Salvation beside an attacker with another attack: it covers this attack only", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("e")
        local AV = view("player1")
        local function row(ap)
            State.current_activation.ap_remaining = ap
            local d = {
                type = "swift_reaction",
                player_key = "player1",
                context = {
                    window_type = "attack_declared",
                    available_swifts = { "Rush of Salvation" },
                    trigger_context = { attacker_id = "e", target_id = "m" },
                },
            }
            for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
                if o.card == "Rush of Salvation" then
                    return o
                end
            end
            return nil
        end
        local r2 = row(2)
        assert.is_table(r2, "PRECONDITION: the Rush row")
        assert.truthy(
            tostring(r2.text):find(
                "it covers this attack only: " .. AV.code("e") .. "'s next attack is not covered",
                1,
                true
            ),
            AV.json(r2)
        )
        local r0 = row(0)
        assert.is_nil(tostring(r0 and r0.text):find("covers this attack only", 1, true), AV.json(r0 or {}))
    end)

    it("G38. Rebounding Throw with an engaged thrower: the free hits it draws are named", function()
        card_unit("a", "player1", { -10, 1, 0 }, MASHR)
        card_unit("t", "player1", { 0, 1, 0 }, MASHR)
        equip("t", "Horned Helmet")
        card_unit("e", "player2", { 1.4, 1, 0 }, MASHR)
        State.players.player1.hand = { "Rebounding Throw" }
        activate("a")
        Phases._prompt_action()
        local AV = view("player1")
        local d = State.pending_decision
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.kind == "spell" and o.card == "Rebounding Throw" then
                row = o
            end
        end
        assert.is_table(row, "PRECONDITION: the Throw is offered: " .. AV.json(AV.cur.gated or {}))
        assert.truthy(
            tostring(row.text):find(
                "a thrower engaged now draws a free hit from each engaged enemy before it throws: " .. AV.code("t"),
                1,
                true
            ),
            AV.json(row)
        )
    end)

    local function offer_why(card, result)
        card_unit("m", "player1", { 0, 1, 0 }, card)
        card_unit("e", "player2", { 1.4, 1, 0 }, MASHR)
        activate("e")
        local AV = view("player1")
        AV.attack_watch_ensure()
        -- the attack's damage on m, with its result (the pipeline's own record)
        Combat.apply_damage(
            "m",
            1,
            { source = "attack", source_unit_id = "e", source_context = { attack_result = result } }
        )
        local d = {
            type = "retaliation_offer",
            player_key = "player1",
            unit_id = "m",
            context = { kind = "retaliation", retaliator_card = card, target_card = MASHR, target_id = "e" },
        }
        local st = AV.prompt_stakes(d)
        return AV, tostring(st and st.attacks_note)
    end

    it("G50. a Riposte offer says a graze opened it", function()
        local AV, n = offer_why("Brighthold Custodian", "graze")
        assert.truthy(n:find("why: Riposte (a graze was scored against " .. AV.code("m") .. ")", 1, true), n)
    end)

    it("G50. a Counterattack offer says a hit opened it", function()
        local AV, n = offer_why("Auric Evenhand", "hit")
        assert.truthy(n:find("why: Counterattack (a hit was scored against " .. AV.code("m") .. ")", 1, true), n)
    end)

    it("G56. a two-move route's first move ending in Hazardous terrain is marked", function()
        State.husks.h1 = { husk_id = "h1", position = { 10, 1, 0 }, active = true }
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { -20, 1, -20 }, MASHR)
        -- Hazardous 3 at every point read with the leg probe's 0.75" radius (agent_view hazard_at), the engine's
        -- own reading elsewhere
        local real = Bot.hazard_at
        stub(Bot, "hazard_at", function(pos, r)
            if r == 0.75 then
                return 3
            end
            return real(pos, r)
        end)
        local AV = view("player1")
        local x = AV.husk_reach("a", "h1")
        assert.is_true(x.could and x.via and x.via.moves == 2, "PRECONDITION: 2 moves: " .. AV.json(x))
        assert.are.equal(3, x.via.first.hazard)
        local text = tostring(AV.husk_race() and AV.husk_race().text)
        assert.truthy(text:find("first move to (", 1, true) and text:find("[ends in Hazardous 3]", 1, true), text)
    end)

    it("G57a. Soul Sacrifice's choice says a cancel leaves the cost paid", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("e", "player2", { 20, 1, 0 }, MASHR)
        local AV = view("player1")
        local d = {
            type = "soul_sacrifice",
            player_key = "player1",
            unit_id = "g",
            context = { unit_id = "g", card_name = "Twin Flames", cost = 2 },
        }
        local t = AV.CHOICE_INFO.soul_sacrifice({ pk = "player1" }, d, d.context)
        assert.truthy(
            tostring(t):find("paid before the enemy may cancel the spell: a cancel leaves it paid", 1, true),
            tostring(t)
        )
    end)

    it("F22 toward (and L13). 'move toward husk' landing off the husks line's route says so; no dead field", function()
        State.husks.h1 = { husk_id = "h1", position = { 10, 1, 0 }, active = true }
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { -20, 1, -20 }, MASHR)
        activate("a")
        local AV = view("player1")
        local x = AV.husk_reach("a", "h1")
        assert.is_true(x.could and x.via and x.via.moves == 2 and x.via.first ~= nil, "PRECONDITION: " .. AV.json(x))
        -- the husks line's first leg moved off this landing's way (a route by another side)
        x.via.first.z = x.via.first.z + 3
        stub(AV, "husk_reach", function()
            return x
        end)
        local r = AV.query({ op = "toward", unit = AV.code("a"), target = "h1" })
        assert.is_number(r.x, AV.json(r))
        assert.truthy(
            tostring(r.warning):find(
                "the husks line's route reaches claim range in 2 moves by a first move to (",
                1,
                true
            ),
            AV.json(r)
        )
        assert.is_nil(r.husk_first, AV.json(r))
    end)
end)

-- =========================================================================
describe("S278 review L15: the snapped reach point is the nearest passing grid point", function()
    before_each(fresh)
    after_each(teardown)

    it("L15. nearest first: the same point a full search of the grid gives", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        local ru = Movement.base_radius_of(State.units.a)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        local re = Movement.base_radius_of(State.units.e)
        local edge, ez = 3.04, 0.07
        State.units.e.position = { edge + ru + re + 1, 1, ez }
        activate("a")
        local AV = view("player1")
        local x, z = AV.snap_reach_point("a", "e", edge, ez, "melee")
        -- the full search: every grid point round it, the nearest that passes the move and attack checks
        local best = nil
        local gx, gz = math.floor(edge * 10) / 10, math.floor(ez * 10) / 10
        for _, cx in ipairs({ gx - 0.1, gx, gx + 0.1, gx + 0.2 }) do
            for _, cz in ipairs({ gz - 0.1, gz, gz + 0.1, gz + 0.2 }) do
                local qx, qz = math.floor(cx * 10 + 0.5) / 10, math.floor(cz * 10 + 0.5) / 10
                local dd = (qx - edge) ^ 2 + (qz - ez) ^ 2
                local v = AV.vm("a", { qx, 1, qz })
                if
                    (not best or dd < best.dd)
                    and v
                    and v.valid
                    and AV.attack_ok_from("a", "e", { qx, 1, qz }, "melee")
                then
                    best = { x = qx, z = qz, dd = dd }
                end
            end
        end
        assert.is_table(best, "PRECONDITION: a grid point passes")
        assert.is_false(
            x == math.floor(edge * 10 + 0.5) / 10 and z == math.floor(ez * 10 + 0.5) / 10,
            "PRECONDITION: the rounded point fails"
        )
        assert.are.same({ best.x, best.z }, { x, z })
    end)
end)
