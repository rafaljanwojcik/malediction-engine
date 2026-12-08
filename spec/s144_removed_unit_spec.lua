-- S144 Q1 -- a REMOVED unit's abilities stop (July 2026 rulebook p16, diff row
-- 11: "its abilities cease to be in effect").
--
-- Mechanism under test. Combat.process_defeat's `_after_defeat_window`
-- (combat.lua `State.units[unit_id] = nil` + `Events.off(unit_id)`) is the
-- defeat removal. Events.off matches an EXACT source_id, and a unit's skill
-- handlers are registered as "<uid>:<skill>" (EffectRegistry.register_unit_skills),
-- so the off removes none of them, and nothing on the defeat path calls
-- EffectRegistry.deregister_unit. The handlers stay registered; this file asks
-- whether any of them still DOES anything.
--
-- Method: a DIFFERENTIAL. Two worlds per row, identical except that world B
-- also had the bearer, which was then defeated through the real defeat path.
-- After the defeat every probe (stat reads, damage, two activations, a second
-- defeat) runs in both worlds and the observable deltas (health, echo,
-- mastery, hand / discard / deck sizes, decisions raised, chat lines, errors,
-- AP) must be equal. A row that differs is an ability of a removed unit still
-- in effect. Then a direct call of every leaked handler with a payload naming
-- a live unit, and the leak itself (the handler table, the uid reuse).
--
-- Every unit a REAL CARD_DB row (fixture shape: s138_owner_rulings_spec.lua).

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
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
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

local PRISTINE_EVENTS = Events.snapshot()

-- S145: the two S144 `known_bad` (pending) examples of this file are fixed
-- and live; the helper went with them.

local XBOW = "Citadel Crossbowman" -- the live ally the auras would reach
local RAIDER = "Boneclaw Raider" -- the live enemies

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local real_print
local chat = {}
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    real_print = _G.printToAll
    chat = {}
    _G.printToAll = function(msg)
        table.insert(chat, tostring(msg))
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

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
    State.units[id].guid = "g_" .. id
    EffectRegistry.register_unit_skills(id)
    return id
end

local log = {}
local function driver()
    log = {}
    State._decision_auto_resolver = function(entry)
        table.insert(log, entry.type)
        if entry.type == "die_roll" then
            return 10
        end
        return {}
    end
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    State.current_activation = nil
    Engagement.update()
    Actions.begin_activation(uid)
end

---The board both worlds share. ally (p1) at the origin, damaged by 4 so a heal
---shows; foe (p2) 3.2" away (engaged with the bearer's spot, not the ally);
---foe2 (p2) 2.6" from the bearer's spot, 1 hp, the second defeat's victim.
local B_POS = { 1.6, 1, 0 }
local function board()
    local hp = Bridge._map_card_stats(CARD_DB[XBOW]).hp
    card_unit("ally", "player1", { 0, 1, 0 }, XBOW, hp - 4)
    card_unit("foe", "player2", { 3.2, 1, 0 }, RAIDER)
    card_unit("foe2", "player2", { 1.6, 1, 2.6 }, RAIDER, 1)
    for _, pk in ipairs({ "player1", "player2" }) do
        local p = State.players[pk]
        p.hand = { "Healing Light", "Brutal Outburst", "Valcarist Priest" }
        p.deck = { "Healing Light", "Healing Light", "Healing Light", "Healing Light" }
        p.discard = {}
        p.echo = 10
    end
end

local function obs()
    local o = { hp = {}, pl = {} }
    for uid, u in pairs(State.units) do
        o.hp[uid] = u.health
    end
    for pk, p in pairs(State.players) do
        o.pl[pk] = { echo = p.echo, mastery = p.mastery, hand = #(p.hand or {}), discard = #(p.discard or {}) }
    end
    o.decisions = #log
    o.chat = #chat
    return o
end

local function delta(a, b)
    local d = { hp = {}, pl = {} }
    for uid, h in pairs(b.hp) do
        d.hp[uid] = h - (a.hp[uid] or h)
    end
    for pk, p in pairs(b.pl) do
        local q = a.pl[pk]
        d.pl[pk] = {
            echo = p.echo - q.echo,
            mastery = p.mastery - q.mastery,
            hand = p.hand - q.hand,
            discard = p.discard - q.discard,
        }
    end
    d.decisions = {}
    for i = a.decisions + 1, #log do
        table.insert(d.decisions, log[i])
    end
    d.chat = b.chat - a.chat
    return d
end

local STATS = { "acc", "def", "pow_hit", "pow_graze", "pow_mod", "spd", "rng", "bonus_damage" }

---Run every probe in the current world; returns a table of results.
local function probes()
    local out = {}
    -- P1 stats of the live ally and the live enemy
    out.stats = {}
    for _, uid in ipairs({ "ally", "foe" }) do
        for _, s in ipairs(STATS) do
            out.stats[uid .. "." .. s] = Combat.effective_stat(uid, s, { attack_type = "melee" })
        end
    end
    -- P2 damage to the ally (a spell's 3)
    local o0 = obs()
    local ok, err = pcall(Combat.apply_damage, "ally", 3, { source = "spell" }, function() end)
    out.damage_ally = { ok = ok, err = ok and nil or tostring(err), d = delta(o0, obs()) }
    -- P3 the ally activates (Bestow Regeneration would heal it)
    o0 = obs()
    ok, err = pcall(activate, "ally")
    out.act_ally = {
        ok = ok,
        err = ok and nil or tostring(err),
        d = delta(o0, obs()),
        ap = State.current_activation and State.current_activation.ap,
    }
    State.current_activation = nil
    State.pending_decision = nil
    State._decision_queue = {}
    -- P4 the enemy activates (Noxious Fumes / Dire / Draining Presence)
    o0 = obs()
    ok, err = pcall(activate, "foe")
    out.act_foe = {
        ok = ok,
        err = ok and nil or tostring(err),
        d = delta(o0, obs()),
        ap = State.current_activation and State.current_activation.ap,
    }
    State.current_activation = nil
    State.pending_decision = nil
    State._decision_queue = {}
    -- P5 a second defeat near the bearer's spot (Jinx / Death Throes / Martyr's
    -- Blessing / Reap / Triumphant / Essence Binder answer a defeat)
    o0 = obs()
    if State.units.foe2 then
        State.units.foe2.health = 0
        ok, err = pcall(Combat.process_defeat, "foe2", "ally", function() end)
    end
    out.defeat_other = { ok = ok, err = ok and nil or tostring(err), d = delta(o0, obs()) }
    State.pending_decision = nil
    State._decision_queue = {}
    return out
end

---Build a world; with `row`, also the bearer, defeated through the real path.
local function world(row)
    reset_all()
    chat = {}
    driver()
    board()
    if row then
        card_unit("B", row.owner or "player1", row.pos or B_POS, row.card)
        for _, att in ipairs(row.attachments or {}) do
            EffectRegistry.equip_attachment("B", att)
        end
        -- The bearer's OWN defeat legitimately fires its on-defeat abilities
        -- (Death Throes, Jinx, Martyr's Blessing). So the board is shielded
        -- through it (full health, nobody dies) and then put back exactly as
        -- the baseline world has it: only B's absence differs afterwards.
        local saved = {}
        for uid, u in pairs(State.units) do
            saved[uid] = u.health
            u.health = 99
        end
        State.units.B.health = 0
        Combat.process_defeat("B", "foe", function() end)
        assert.is_nil(State.units.B, "fixture: the bearer left play")
        for uid, h in pairs(saved) do
            if uid ~= "B" then
                assert.is_truthy(State.units[uid], "fixture: " .. uid .. " survived B's defeat")
                State.units[uid].health = h
            end
        end
        for _, pk in ipairs({ "player1", "player2" }) do
            local p = State.players[pk]
            p.hand = { "Healing Light", "Brutal Outburst", "Valcarist Priest" }
            p.discard = {}
            p.echo = 10
            p.mastery = 0
        end
        State.pending_decision = nil
        State._decision_queue = {}
        State.current_activation = nil
    end
    return probes()
end

local function same(a, b, path, diffs)
    if type(a) ~= type(b) then
        table.insert(diffs, path .. ": " .. tostring(a) .. " vs " .. tostring(b))
        return
    end
    if type(a) ~= "table" then
        if a ~= b then
            table.insert(diffs, path .. ": " .. tostring(a) .. " vs " .. tostring(b))
        end
        return
    end
    local keys = {}
    for k in pairs(a) do
        keys[k] = true
    end
    for k in pairs(b) do
        keys[k] = true
    end
    for k in pairs(keys) do
        same(a[k], b[k], path .. "." .. tostring(k), diffs)
    end
end

-- One row per per-unit ability that a removed bearer could still exert. The
-- bearer sits 0.1" (rim to rim) from both the ally and `foe`, 1.1" from foe2.
local ROWS = {
    { card = "Warfront Commander", what = "Inspire (stat aura, other allies' ACC) + Battle Cry" },
    { card = "Vorendal, the Dreadheart", what = "Aura of Fear (stat aura, enemies' ACC -2)" },
    { card = "Sigrith Andravos", what = "Aura of Fortitude (stat aura, other allies' DEF)" },
    { card = "Knight of Astaris", what = "Shield Wall (DEF aura) + Protection (absorb for a nearby ally)" },
    { card = "Truestone Exemplar", what = "Shield Wall + Protection" },
    { card = "Revalis Penitent", what = "Bestow Regeneration + Noxious Fumes (activation auras)" },
    { card = "Cursehost Boar", what = "Dire (engaged enemy activates) + Death Throes (own defeat)" },
    { card = "Bloodfeast Raptor", what = "Dire" },
    { card = "Tragedy of the Wronged", what = "Draining Presence (engaged enemy's AP cap)" },
    { card = "Masarin Deathsinger", what = "Jinx (own defeat) + Mockery" },
    { card = "Tragedy of Greed", what = "Jinx" },
    { card = "Herald of Salvation", what = "Martyr's Blessing (own defeat) + Protection" },
    { card = "Fleshripper", what = "Death Throes" },
    { card = "Brighthold Custodian", what = "Distract + Riposte" },
    { card = "Armored Revenant", what = "Cleave + Counterattack" },
    { card = "Champion of Drav", what = "Triumphant (on kill)" },
    { card = "Arcane Sentinel", what = "Overwatch" },
    { card = "Gilded Sentries", what = "Sentinel (reactive charge)" },
    { card = "Discordant Voice", what = "Unleash + Dire" },
    { card = "Irynia and Aratan", what = "Command Beast" },
    { card = "Gateway Guardian", what = "Protection + Spell Immunity" },
    { card = "Akhenzan Shieldmage", what = "Protection (ranged elite)" },
    { card = "Griza, Lingering Wound", what = "Spirit Master (seeker; an AP skill, no handler)", no_handlers = true },
    { card = "In'Gor, the Spiritbound", what = "Death's Whisper (seeker)" },
    { card = "Countess Morrida Umberland", what = "Necromancy (seeker; an AP skill, no handler)", no_handlers = true },
    { card = "Armored Revenant", what = "Sacred Prayerbook (item Inspire)", attachments = { "Sacred Prayerbook" } },
    { card = "Armored Revenant", what = "Great Shield (item Shield Wall)", attachments = { "Great Shield" } },
}

describe("S144 Q1 -- a defeated unit's abilities cease to be in effect (RB p16)", function()
    describe("differential: every probe reads the same as a world that never had the bearer", function()
        for _, row in ipairs(ROWS) do
            it(row.card .. " -- " .. row.what, function()
                local base = world(nil)
                local with = world(row)
                local diffs = {}
                same(base, with, "probe", diffs)
                assert.are.same({}, diffs)
            end)
        end
    end)

    -- Anti-theatre: the SAME probes, with the bearer left alive, do see it --
    -- so a green differential above is a real "no effect", not a probe that
    -- never reaches the ability. Rows whose ability no probe can reach (an
    -- own-defeat trigger, an attack / move reaction, an AP skill) are covered
    -- by the direct-handler sweep below instead.
    local SEEN = {
        ["Warfront Commander"] = "stats.ally.acc",
        ["Vorendal, the Dreadheart"] = "stats.foe.acc",
        ["Sigrith Andravos"] = "stats.ally.def",
        ["Knight of Astaris"] = "damage_ally.d.decisions",
        ["Truestone Exemplar"] = "damage_ally.d.decisions",
        ["Revalis Penitent"] = "act_foe.d.hp.foe",
        ["Cursehost Boar"] = "act_foe.d.hp.foe",
        ["Bloodfeast Raptor"] = "act_foe.d.hp.foe",
        ["Tragedy of the Wronged"] = "act_foe.ap",
        ["Herald of Salvation"] = "damage_ally.d.decisions",
        ["Discordant Voice"] = "act_foe.d.hp.foe",
        ["Gateway Guardian"] = "damage_ally.d.decisions",
        ["Akhenzan Shieldmage"] = "damage_ally.d.decisions",
    }
    describe("control: with the bearer ALIVE the probes do see its ability", function()
        for _, row in ipairs(ROWS) do
            local key = row.attachments and (row.attachments[1] == "Sacred Prayerbook" and "stats.ally.acc")
                or row.attachments and "stats.ally.def"
                or SEEN[row.card]
            if key then
                it(row.card .. " -- " .. row.what .. " (" .. key .. ")", function()
                    local base = world(nil)
                    reset_all()
                    chat = {}
                    driver()
                    board()
                    card_unit("B", "player1", B_POS, row.card)
                    for _, att in ipairs(row.attachments or {}) do
                        EffectRegistry.equip_attachment("B", att)
                    end
                    local alive = probes()
                    local diffs = {}
                    same(base, alive, "probe", diffs)
                    local hit = false
                    for _, d in ipairs(diffs) do
                        if d:find("probe." .. key, 1, true) == 1 then
                            hit = true
                        end
                    end
                    assert.is_true(hit, "the probe did not see the live ability: " .. table.concat(diffs, "; "))
                end)
            end
        end
    end)

    -- Every handler the removed bearer left behind, called directly with each
    -- REACHABLE payload of its event: one naming only live units (a removed
    -- unit is never a fresh event's attacker, mover, activator or victim).
    describe("direct sweep: each leaked handler, fired with live-unit payloads, does nothing", function()
        local function payloads(event)
            local P = {}
            if event == "on_compute_stat" then
                for _, uid in ipairs({ "ally", "foe" }) do
                    for _, s in ipairs(STATS) do
                        table.insert(P, { unit_id = uid, stat_name = s, base = 5, value = 5, context = {} })
                    end
                end
            elseif event == "on_damage_about_to_be_dealt" then
                for _, t in ipairs({ "ally", "foe" }) do
                    for _, src in ipairs({ "attack", "spell" }) do
                        table.insert(P, {
                            target_id = t,
                            amount = 3,
                            original_amount = 3,
                            source = src,
                            source_unit_id = (t == "ally") and "foe" or "ally",
                            source_context = { attack_result = "hit" },
                            continuations = {},
                        })
                    end
                end
            elseif event == "on_activation_start" then
                for _, uid in ipairs({ "ally", "foe" }) do
                    table.insert(P, { unit_id = uid, continuations = {} })
                end
            elseif event == "on_unit_defeated" then
                for _, killer in ipairs({ "ally", "foe" }) do
                    table.insert(P, {
                        unit_id = "foe2",
                        owner = "player2",
                        card_name = RAIDER,
                        killer_id = killer,
                        killer_owner = State.units[killer].owner,
                        continuations = {},
                        after_removal = {},
                    })
                end
            elseif event == "on_attack_resolved" or event == "on_attack_outcome" then
                for _, pair in ipairs({ { "foe", "ally" }, { "ally", "foe" } }) do
                    for _, rt in ipairs({ "hit", "crit_hit", "graze", "crit_graze" }) do
                        for _, at in ipairs({ "melee", "ranged" }) do
                            table.insert(P, {
                                attacker_id = pair[1],
                                target_id = pair[2],
                                attack_type = at,
                                result = { result_type = rt, damage = 2, is_critical = rt:sub(1, 4) == "crit" },
                                defeated = false,
                                continuations = {},
                                retaliators = {},
                            })
                        end
                    end
                end
            elseif event == "on_move_resolved" then
                table.insert(P, {
                    unit_id = "foe",
                    origin = { 6, 1, 0 },
                    destination = { 3.2, 1, 0 },
                    continuations = {},
                })
            elseif event == "on_heal_amount" then
                table.insert(P, { unit_id = "ally", amount = 2 })
            end
            return P
        end

        local function deep_copy(t)
            if type(t) ~= "table" then
                return t
            end
            local o = {}
            for k, v in pairs(t) do
                o[k] = deep_copy(v)
            end
            return o
        end

        for _, row in ipairs(ROWS) do
            it(row.card .. " -- " .. row.what, function()
                world(row) -- B defeated through the real path; probes ran
                local entries = {}
                for event, list in pairs(Events._handlers) do
                    for _, e in ipairs(list) do
                        local sid = e.source_id
                        if e.unit_id == "B" or (type(sid) == "string" and sid:sub(1, 2) == "B:") then
                            table.insert(entries, { event = event, entry = e })
                        end
                    end
                end
                -- S145: the defeat now deregisters the unit (RB p16, "its
                -- abilities cease to be in effect"), so NO handler of the
                -- removed bearer is left (S144 measured some for every row but
                -- the two AP-skill seekers). The sweep below stays as the belt
                -- for any that a future registration path leaves behind.
                assert.are.equal(0, #entries, "S145: no handler of the removed bearer stays registered")
                local o0 = obs()
                local problems = {}
                for _, x in ipairs(entries) do
                    for _, p in ipairs(payloads(x.event)) do
                        local before = deep_copy(p)
                        local ok, err = pcall(x.entry.fn, p)
                        if not ok then
                            table.insert(
                                problems,
                                x.event .. " " .. tostring(x.entry.source_id) .. " threw " .. tostring(err)
                            )
                        else
                            local diffs = {}
                            same(before, p, x.event .. " " .. tostring(x.entry.source_id), diffs)
                            for _, d in ipairs(diffs) do
                                table.insert(problems, d)
                            end
                        end
                    end
                end
                local d = delta(o0, obs())
                local d_diffs = {}
                local zero = {}
                for uid in pairs(State.units) do
                    zero[uid] = 0
                end
                assert.is_truthy(zero.ally and zero.foe, "fixture: the live units are still in play")
                same({ hp = zero, decisions = {}, chat = 0 }, {
                    hp = d.hp,
                    decisions = d.decisions,
                    chat = d.chat,
                }, "world", d_diffs)
                for _, x in ipairs(d_diffs) do
                    table.insert(problems, x)
                end
                assert.are.same({}, problems)
            end)
        end
    end)

    -- The leak itself (bookkeeping, not an ability in effect): S144 found that
    -- nothing on the defeat path called EffectRegistry.deregister_unit, and
    -- Events.off(unit_id) matches no "<uid>:<skill>" source. Gift of Flesh,
    -- Decree of Valcaris, Deadly Bargain and Spells._return_unit_to_hand DO
    -- deregister (so did the Everlasting Heart's own handler, until S220); S145 added it to the defeat (combat.lua
    -- _after_defeat_window) and the Cleave force-clean (resolve_retaliation).
    local function handler_count()
        local n = 0
        for _, list in pairs(Events._handlers) do
            n = n + #list
        end
        return n
    end

    -- S145: live (was pending under S144). The defeat removal
    -- (combat.lua _after_defeat_window) calls EffectRegistry.deregister_unit.
    it("no handler of a defeated unit stays registered", function()
        reset_all()
        board()
        local before = handler_count()
        card_unit("B", "player1", B_POS, "Knight of Astaris")
        State.units.B.health = 0
        Combat.process_defeat("B", "foe", function() end)
        assert.is_nil(State.units.B)
        assert.is_nil(EffectRegistry._by_unit.B)
        assert.are.equal(before, handler_count())
    end)

    it("S145: twenty defeats leave the handler table where it started (was: grows by every unit)", function()
        reset_all()
        board()
        local before = handler_count()
        local per = nil
        for i = 1, 20 do
            local id = "L" .. i
            card_unit(id, "player1", { 1.6, 1, 6 + i * 3 }, "Knight of Astaris")
            if i == 1 then
                per = handler_count() - before
            end
            State.units[id].health = 0
            Combat.process_defeat(id, "foe", function() end)
            assert.is_nil(State.units[id])
        end
        -- S144 pinned before + 20 * per here (every handler of all 20 removed
        -- units still registered). S145: none is.
        assert.is_true(per > 0)
        assert.are.equal(before, handler_count())
    end)

    -- A uid is reused only by chance: Necromancy names a raise
    -- `<card>_necro_<random 1000-9999>` (effects/skills.lua) and Call
    -- Spellbound `<card>_called_<random>`, neither checking State.units, and
    -- Spells._deploy_unit uses os.clock(). A raise that draws a dead unit's
    -- number gets NO fresh registration: EffectRegistry.register refuses a
    -- source_id already in _effects ("Don't double-register"), so the new unit
    -- runs on the dead one's entries -- its seat, its level.
    -- S145: live (was pending under S144).
    it("a new unit on a removed unit's uid gets its own registration", function()
        reset_all()
        board()
        card_unit("R", "player1", B_POS, "Knight of Astaris")
        State.units.R.health = 0
        Combat.process_defeat("R", "foe", function() end)
        assert.is_nil(State.units.R)
        card_unit("R", "player2", { 3.2, 1, 3 }, "Knight of Astaris")
        local eff = EffectRegistry._effects["R:Protection"]
        assert.are.equal("player2", eff and eff.owner)
    end)
end)
