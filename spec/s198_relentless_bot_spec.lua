-- S198 fix round (F1): the bot's damage model and the agent view read Relentless.
--
-- Bot.attack_profile's static damage-time picture (bot.lua _defence / _mitigate) and M5.kill_p subtract
-- Resistance / Shielded / the Aegis aura, Phasing on a graze and an armed ward. Against a RELENTLESS
-- attacker ("Damage dealt by this unit cannot be prevented, absorbed, or reduced") none of those apply;
-- Frailty (an increase) and an armed health floor (not a reduction: builder's ruling) still do. The agent
-- view's AB.damage_mods names the same modifiers as not applying when the attacker is Relentless.
--
-- Every unit is a REAL CARD_DB row; Relentless arrives through the real equip of Anga-Kith Fangs.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local FANGS = "Anga-Kith Fangs"
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12
local CORPSE = "Stitched Corpse" -- Resistance 1, DEF 8, HP 8
local SHADE = "Umberland Shade" -- Phasing

local PRISTINE = Events.snapshot()

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fangs(id)
    local ok, why = EffectRegistry.equip_attachment(id, FANGS)
    assert.is_true(ok == true, "equip refused: " .. tostring(why))
    assert.is_true(Combat.is_relentless(id, "nobody"))
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function profile(a, t, kind)
    Bot.eval_reset()
    local p = Bot.attack_profile(a, t, kind or "melee")
    assert.is_table(p, "no profile")
    return p
end

describe("S198 F1 -- the bot's damage model and the agent view read Relentless", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        State.round = 2
        State.current_phase = "action"
        State._legacy_effects = {}
        State.terrain_pieces = {}
        State.bot_players = {}
        State.initiative = "player1"
        State.active_player = "player1"
    end)
    after_each(function()
        State.pending_decision = nil
        State.current_activation = nil
        State.activation_spell_effects = {}
        State.bot_players = {}
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    it("Resistance: the profile takes 1 off without Fangs, nothing with them", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE)
        local p = profile("A", "T")
        assert.are.equal(3, p.dmg.hit, "control: 4 - 1")
        assert.are.equal(1, p.dmg.graze, "control: 2 - 1")
        fangs("A")
        p = profile("A", "T")
        assert.are.equal(4, p.dmg.hit, "Relentless: the engine deals 4")
        assert.are.equal(2, p.dmg.graze)
        assert.are.equal(6, p.dmg.crit_hit)
    end)

    it("Phasing: a graze does 0 without Fangs, its POW with them", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, SHADE)
        assert.are.equal(0, profile("A", "T").dmg.graze, "control: the graze is prevented")
        fangs("A")
        assert.are.equal(2, profile("A", "T").dmg.graze)
    end)

    it("an armed ward: it prevents the first damage without Fangs, nothing with them", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("A")
        assert.is_table(Spells.arm_activation_effect("prevent_damage", { target_id = "T", prevention = 5 }))
        local p = profile("A", "T")
        assert.are.equal(0, p.dmg.hit, "control: 4 - 5")
        assert.are.equal(4, p.dmg_next.hit, "control: the next swing, the ward spent")
        fangs("A")
        p = profile("A", "T")
        assert.are.equal(4, p.dmg.hit, "Relentless: the ward does not prevent")
        assert.are.equal(4, p.dmg_next.hit)
    end)

    it("Frailty still adds and an armed health floor still holds", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE, 6)
        activate("A")
        assert.is_table(Spells.arm_activation_effect("apply_frailty", { target_id = "T", frailty_level = 2 }))
        assert.are.equal(5, profile("A", "T").dmg.hit, "control: 4 - 1 + 2")
        fangs("A")
        assert.are.equal(6, profile("A", "T").dmg.hit, "Relentless: 4 + 2")
        assert.is_table(Spells.arm_activation_effect("floor_health", { target_id = "T", floor = 1 }))
        local p = profile("A", "T")
        assert.are.equal(5, p.dmg.hit, "the floor caps it at health - 1")
        assert.are.equal(0, p.p_kill)
    end)

    it("M5.kill_p reads the attacker: a Relentless hit kills a 4-health Corpse", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE, 4)
        assert.are.equal(1 / 20, Bot._M5.kill_p("A", "T", "melee"), "control: only the critical hit (6 - 1)")
        fangs("A")
        assert.is_true(Bot._M5.kill_p("A", "T", "melee") > 0.5, "Relentless: every hit's 4 kills")
    end)

    it("the other readers: a Knockback's pending hit, Fang's free attack, the Phasing tie-break", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE)
        card_unit("S", "player2", { 0, 1, 4 }, SHADE)
        -- the pending hit of a Knockback (S3.landed), read with the attacker
        assert.are.equal(3, Bot._M6S3.landed("T", 4, "hit", "A"), "control: 4 - 1")
        local f0 = Bot._M6S2.fang_read("A", "T", "melee").e_dealt
        local b0 = Bot._PP.target_bias("S", "A")
        -- Relentless as a printed skill here, not through Fangs: Fangs' +1 ACC would raise Fang's read anyway
        table.insert(State.units.A.skills, { name = "Relentless", level = 1 })
        EffectRegistry.register_unit_skills("A")
        assert.is_true(Combat.is_relentless("A", "T"))
        assert.are.equal(4, Bot._M6S3.landed("T", 4, "hit", "A"), "Relentless: all 4")
        assert.are.equal(3, Bot._M6S3.landed("T", 4, "hit", nil), "no attacker named (spell / legacy): as before")
        assert.is_true(Bot._M6S2.fang_read("A", "T", "melee").e_dealt > f0, "Fang's free attack: not reduced")
        assert.are.equal(b0 - Bot.TUNE.TARGET_TIE, Bot._PP.target_bias("S", "A"), "a Phasing target is no worse")
        assert.are.equal(b0, Bot._PP.target_bias("S"), "no attacker named: as before")
    end)

    it("the agent view names the modifiers a Relentless attacker ignores as not applying", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE)
        card_unit("K", "player2", { 3, 1, 0 }, "Knight of Astaris") -- Protection 1
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = "player1"
        AV._rc = {}
        local function mod(a, prefix)
            for _, m in ipairs(AV.damage_mods("T", a)) do
                if m.name:find(prefix, 1, true) == 1 then
                    return m
                end
            end
            return nil
        end
        assert.is_true(mod("A", "Resistance").applied, "control: applied")
        assert.is_false(mod("A", "Protection on").applied, "control: a choice at the table")
        assert.is_falsy(mod("A", "Protection on").note:find("Relentless", 1, true))
        local o = AV.odds("A", "T").text
        assert.truthy(o:find("Resistance 1 (applied", 1, true), o)
        assert.truthy(o:find("PROTECTION:", 1, true), o)
        fangs("A")
        local r = mod("A", "Resistance")
        assert.is_false(r.applied)
        assert.truthy(r.note:find(AV.code("A") .. " is Relentless", 1, true), r.note)
        assert.truthy(mod("A", "Protection on").note:find("is Relentless", 1, true))
        assert.is_true(mod(nil, "Resistance").applied, "no attacker named: as before")
        o = AV.odds("A", "T").text
        assert.truthy(
            o:find("Resistance 1 (NOT applied: not available: " .. AV.code("A") .. " is Relentless", 1, true),
            o
        )
        assert.is_falsy(o:find("PROTECTION:", 1, true), o)
    end)
end)

describe("owner's ruling 2026-12-10 -- Caldera's Fist on the attacker's only Relentless source", function()
    -- Destroying the item that is the attacker's ONLY source of Relentless ends Relentless for the rest of
    -- the hit (Combat.relentless_lost): the +2 lands, then the defender's reductions apply again.
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.restore(PRISTINE)
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        if Legacies and Legacies.reset then
            Legacies.reset()
        end
        State.round = 2
        State.current_phase = "action"
        State._legacy_effects = {}
        State.terrain_pieces = {}
        State.bot_players = {}
        State.initiative = "player1"
        State.active_player = "player1"
    end)
    after_each(function()
        State.pending_decision = nil
        State.current_activation = nil
        State.activation_spell_effects = {}
        State.bot_players = {}
        Events.restore(PRISTINE)
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    local function printed_relentless(id)
        table.insert(State.units[id].skills, { name = "Relentless", level = 1 })
        EffectRegistry.register_unit_skills(id)
    end

    ---The attacker's seat's Caldera's Fist prompt, as the engine raises it, over `items` ("+2" each).
    local function prompt(items, damage)
        local options = {}
        for i, it in ipairs(items) do
            options[i] = { label = it .. " (+2 dmg)", name = "cf" .. i }
        end
        return {
            type = "calderas_fist",
            player_key = "player1",
            context = {
                unit_id = "A",
                item_name = items[1],
                is_attack = true,
                damage = damage,
                target_id = "T",
                attacker_id = "A",
                options = options,
            },
        }
    end

    local function picks(d)
        local out = {}
        for _, a in ipairs(Bot.SPECIFIC.calderas_fist(d)) do
            out[#out + 1] = a.value and a.value.card_name
        end
        return out
    end

    it("Combat.relentless_ends_with: only when the item is the attacker's only source", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("B", "player1", { 0, 1, 3 }, RAIDER)
        assert.is_false(Combat.relentless_ends_with("A", FANGS), "not Relentless at all")
        fangs("A")
        assert.is_true(Combat.relentless_ends_with("A", FANGS), "Fangs alone")
        -- (Scout's Boots shares the Fangs' item slot; Guardian's Aegis does not)
        assert.is_true(EffectRegistry.equip_attachment("A", "Guardian's Aegis") == true)
        assert.is_false(Combat.relentless_ends_with("A", "Guardian's Aegis"), "the Aegis does not grant it")
        printed_relentless("B")
        fangs("B")
        assert.is_false(Combat.relentless_ends_with("B", FANGS), "printed Relentless survives")
    end)

    it("the bot does not destroy its only Fangs for +2 when the returning Resistance saves the target", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE, 6)
        fangs("A")
        -- 4 + 2 = 6 would kill a Relentless hit; without Relentless 4 + 2 - 1 = 5 does not.
        assert.are.same({}, picks(prompt({ FANGS }, 4)))
    end)

    it("control: it does when the kill holds after the reduction (5 health: 4 + 2 - 1)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE, 5)
        fangs("A")
        assert.are.same({ "cf1" }, picks(prompt({ FANGS }, 4)))
    end)

    it("it prefers another item that keeps Relentless and still gives the kill", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE, 6)
        fangs("A")
        assert.is_true(EffectRegistry.equip_attachment("A", "Guardian's Aegis") == true)
        assert.are.same({ "cf2" }, picks(prompt({ FANGS, "Guardian's Aegis" }, 4)))
    end)

    it("both items give the kill: it still offers only the one that keeps Relentless", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE, 5)
        fangs("A")
        assert.is_true(EffectRegistry.equip_attachment("A", "Guardian's Aegis") == true)
        assert.are.same({ "cf2" }, picks(prompt({ FANGS, "Guardian's Aegis" }, 4)))
    end)

    it("a printed-Relentless attacker's Fangs are not a risk (Relentless survives the destruction)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE, 6)
        printed_relentless("A")
        fangs("A")
        assert.are.same({ "cf1" }, picks(prompt({ FANGS }, 4)))
    end)

    it("conservative: a defender who could absorb the re-run hit (Protection nearby) is not a kill", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER, 6)
        card_unit("K", "player2", { 3, 1, 0 }, "Knight of Astaris")
        fangs("A")
        -- 4 + 2 = 6 kills a 6-health Raider without any reduction; the Knight's Protection returns.
        assert.are.same({}, picks(prompt({ FANGS }, 4)))
    end)

    it("the agent view says the hit stops being Relentless on the option that destroys the only source", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE, 6)
        fangs("A")
        assert.is_true(EffectRegistry.equip_attachment("A", "Guardian's Aegis") == true)
        local AV = fresh_av()
        AV.C.me = "player1"
        AV._rc = {}
        local d = prompt({ FANGS, "Guardian's Aegis" }, 4)
        local info = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {}) or ""
        local want = "'" .. FANGS .. " (+2 dmg)' destroys " .. AV.code("A") .. "'s only source of Relentless"
        assert.truthy(info:find(want, 1, true), info)
        assert.truthy(info:find("this hit stops being Relentless", 1, true), info)
        assert.truthy(info:find("reductions apply again", 1, true), info)
        assert.is_falsy(info:find("'Guardian's Aegis (+2 dmg)' destroys", 1, true), info)
        -- printed Relentless: no such line
        printed_relentless("A")
        info = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {}) or ""
        assert.is_falsy(info:find("only source of Relentless", 1, true), info)
    end)
end)
