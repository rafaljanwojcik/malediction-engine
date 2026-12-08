-- S96 (Stage 3 M6 hardening): the bot's item-role table, audited item by item.
--
-- phase_3f.md §9 recorded "item roles outside the harness decks are guesses
-- from the item's first skill". This spec is the audit's result: every
-- attachment in CARD_DB (20 at the time of writing), the role
-- Bot._M6S1.item_role gives it, the skill that decides that role, and why the
-- role is right for the bearer, read against the card's REAL CARD_DB row and
-- its SKILL_DB text. The audit changed no role: every item's first mapped
-- skill already names what the item mainly does for its bearer (the table at
-- the foot of each row says why). A card-DB update that adds an item, drops
-- one or reorders an item's skills turns this red, so the new row gets judged
-- instead of silently falling to "support" or to a minor first skill.
--
-- No fixture here is invented: every name is looked up in CARD_DB / SKILL_DB.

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
require("flow")
require("test_harness")
require("main")
require("bot")

---item -> { role, the skill that decides it, why (quoting the card) }
local AUDIT = {
    ["Amulet of Vigor"] = { "guard", "Max Health", "Max Health 3: 'This unit gets +3 HP'" },
    -- S198 (Nar'Tak stage 1): both skills serve the bearer's own attacks.
    ["Anga-Kith Fangs"] = {
        "attack",
        "Accuracy",
        "Accuracy 1 'This unit gets +1 ACC' + Relentless 'Damage dealt by this unit cannot be ... reduced'",
    },
    ["Avakran Flute"] = {
        "aura",
        "Battle Cry",
        "Battle Cry: 'An ally you own ... within 6 inches performs an attack or a move'",
    },
    ["Expiatrine Scourge"] = {
        "attack",
        "Penance",
        "Penance 2: 'Whenever this unit performs an attack ... that attack deals that much extra damage'",
    },
    ["Feral Gauntlets"] = {
        "attack",
        "Rend",
        "Rend 3 'deals 3 extra damage' on a second melee hit + Accuracy 2 '+2 ACC'",
    },
    ["Goredrinker Axe"] = {
        "attack",
        "Berserk",
        "Berserk 2: '+2 POW' at half health; Recoil 1 is its drawback, not a role",
    },
    ["Great Shield"] = {
        "guard",
        "Shield Wall",
        "Defense 1 'This unit gets +1 DEF' + Shield Wall 1 '+1 DEF' to allies nearby (1\", not the 6\" aura)",
    },
    ["Horned Helmet"] = {
        "attack",
        "Knockback",
        "Knockback 4 'Whenever this unit scores a hit, it may push' + Power 1 '+1 POW'",
    },
    -- S199 (Nar'Tak stage 2): a sturdier bearer in the enemies' reach, where Disruptor works too
    -- (the guard score prefers a bearer near enemies and husks).
    ["Intemerate Charm"] = {
        "guard",
        "Max Health",
        "Max Health 5 'This unit gets +5 HP' + Disruptor 3 'During this unit's activation and the activation of "
            .. "enemies within 3 inches, spells your opponents play cost 3 extra echo'",
    },
    ["Hunter's Bow"] = {
        "ranged",
        "Ranged Expert",
        "Ranged Expert 1 '+1 POW on ranged attacks' + Range 3 '+3 RNG'",
    },
    -- S211 (Mad Jonru stage 0): Arcane Precision is +X ACC, so the item serves the bearer's attacks.
    ["Myrkosian Magnifier"] = {
        "attack",
        "Arcane Precision",
        "Arcane Precision 1: 'This unit gets +X ACC' (Clean Strike 1 is minor)",
    },
    -- S211 (Mad Jonru stage 1): the free move or attack Single Minded gives serves a bearer that attacks.
    ["Liastrum Mindcage"] = {
        "attack",
        "Single Minded",
        "Single Minded 1: 'it can only perform either move or attack actions. It may perform a free action'",
    },
    ["Oskarite Blade"] = {
        "attack",
        "Power",
        "Power 1 '+1 POW' + Reap 2 'Whenever this unit defeats an enemy, you score 2 extra mastery'",
    },
    ["Reinforced Plate"] = {
        "guard",
        "Ironclad",
        "Ironclad 2 '+2 DEF against ranged attacks' + Defense 2 '+2 DEF'",
    },
    ["Ring of Vitality"] = {
        "guard",
        "Regeneration",
        "Regeneration 3: 'Whenever you activate this unit, it recovers 3 health'",
    },
    ["Sacred Prayerbook"] = {
        "aura",
        "Inspire",
        "Inspire 2 / Pray 4: allies 'within 6 inches' get +2 ACC / give echo",
    },
    ["Scoundrel's Blade"] = {
        "attack",
        "Swarm",
        "Swarm 1 '+1 POW on attacks against enemies engaged with another ally' + Accuracy 2",
    },
    ["Scout's Boots"] = {
        "mobility",
        "Hit and Run",
        "Hit and Run 1 'may perform a free move' after a kill + Speed 2 '+2 SPD'",
    },
    ["Seal of the Nexi"] = {
        "caster",
        "Empower Spell",
        "Empower Spell 1 'During this unit's activation' + Spell Focus 1 'next spell ... costs 1 fewer echo'",
    },
    -- S211: -3 ACC to enemies within 6" and Unnerve on a graze work on a bearer the enemies reach.
    ["Tormented Head"] = {
        "guard",
        "Aura of Fear",
        "Aura of Fear 3 'While enemies are within 6 inches, they get -3 ACC' + Unnerve 2 (a graze on it mills two)",
    },
    ["Shadow Shroud"] = { "attack", "Ambush", "Ambush 1: '+1 POW on attacks against refreshed enemies'" },
    ["Tear of Gold"] = {
        "caster",
        "Empower Healing",
        "Empower Healing 1: 'During this unit's activation, whenever an ally unit recovers health'",
    },
    ["Umberland Lantern"] = {
        "mobility",
        "Flying",
        "Flying 1 'can pass over any obstacle' (elite or lower; Phasing for basic)",
    },
    ["Winged Sandals"] = {
        "mobility",
        "Flying",
        "Flying 1 'can pass over any obstacle' + Speed 2 '+2 SPD'",
    },
}

---Items the audit leaves on the "support" (sturdiest-unit) fallback, each
---with its reason. None: every item helps a specific bearer type.
local SUPPORT = {}

local ROLES =
    { guard = true, ranged = true, attack = true, mobility = true, caster = true, aura = true, support = true }

local function items()
    local out = {}
    for name, cd in pairs(CARD_DB) do
        if cd.card_type == "attachment" then
            table.insert(out, name)
        end
    end
    table.sort(out)
    return out
end

---The skill whose ITEM_ROLES entry decides `name`'s role (nil: support).
local function deciding_skill(name)
    for _, s in ipairs(CARD_DB[name].skills or {}) do
        if Bot.M6S1.ITEM_ROLES[s.name] then
            return s.name
        end
    end
    return nil
end

describe("S96 bot item roles (audit of every CARD_DB attachment)", function()
    it("R1. census: every attachment in CARD_DB is audited and resolves to a known role", function()
        local all = items()
        -- catches: a card-DB update adding or dropping an item without an audit row
        -- S198: + Anga-Kith Fangs; S199: + Intemerate Charm; S211: + Liastrum Mindcage, Tormented Head
        assert.are.equal(24, #all, "attachment count")
        local support = 0
        for _, name in ipairs(all) do
            local role = Bot._M6S1.item_role(name)
            assert.is_true(ROLES[role] == true, name .. " -> " .. tostring(role))
            assert.is_not_nil(AUDIT[name] or SUPPORT[name], "no audit row for " .. name)
            if role == "support" then
                support = support + 1
                -- catches: an item falling to the HP-only fallback unexplained
                assert.is_not_nil(SUPPORT[name], name .. " is support without a listed reason")
            end
        end
        local listed = 0
        for _ in pairs(SUPPORT) do
            listed = listed + 1
        end
        assert.are.equal(0, listed, "items the audit leaves on support")
        assert.are.equal(listed, support, "support count")
    end)

    it("R2. every audited item gets its audited role, decided by the audited skill", function()
        for name, row in pairs(AUDIT) do
            local cd = CARD_DB[name]
            assert.is_not_nil(cd, "fixture drift: no CARD_DB row for " .. name)
            assert.are.equal("attachment", cd.card_type, name)
            -- catches: an ITEM_ROLES entry retargeted, removed, or a skill
            -- reorder in CARD_DB moving the decision onto a minor skill
            assert.are.equal(row[1], Bot._M6S1.item_role(name), name .. ": " .. row[3])
            assert.are.equal(row[2], deciding_skill(name), name .. " decided by")
            assert.is_not_nil(SKILL_DB[row[2]], "no SKILL_DB text for " .. row[2])
        end
    end)

    it("R3. no audited item is dead in the engine (its role would never be read)", function()
        for name in pairs(AUDIT) do
            -- catches: a role audited for an item no door may equip
            assert.is_false(EffectRegistry.attachment_implementation(name).dead, name)
        end
    end)

    it("R4. Easy ignores the role table (beginner flavour: the sturdiest unit, M6-own-2)", function()
        -- The table only feeds Normal / Hard; this pins that rank_targets'
        -- Easy branch never consults it.
        local called = false
        local real = Bot._M6S1.item_role
        Bot._M6S1.item_role = function(n)
            called = true
            return real(n)
        end
        local ok, err = pcall(Bot._M6S1.rank_targets, "player1", "Hunter's Bow", {}, true)
        Bot._M6S1.item_role = real
        assert.is_true(ok, tostring(err))
        assert.is_false(called)
    end)
end)
