-- Validation pass: verify all 184 cards have working handlers.
-- Phase 2F-4 Batch 5.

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
require("effects.resolution")
require("actions")
require("effects.spells")
require("effects.spells_swift")
-- S78: the pack spells' real defs live in their own files (the S34 stubs are gone).
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
require("effects.necrophage")
require("effects.soul_mimicry")
require("phases")
require("terrain")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("Card Coverage Validation", function()
    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
    end)

    it("CARD_DB has 234 cards", function()
        -- 184 base + 28 v14.2.2 Reinforcement Pack cards (S34) + Anga-Kith Fangs (S198) + Intemerate Charm (S199)
        -- + Anga Ravager and Knight of the Takras (S200) + Nar'Tak Bluebane (S201) + Anga Pummeler (S202)
        -- + Hunter's Scenthound (S203) + Ka'Raa, Eyes of Avakra (S204) + Helena, Bane of the Striga (S205)
        -- + Striga Hunter (S206) + Guise of the Videre (S207) + Warana, Ritual of the Bloodfruit, Break the Striga and
        -- Speak no Evil (S208) + For Hate's Sake and Triumph Over Weakness (S209)
        -- + Liastrum Mindcage and Tormented Head (S211) + Corpseleech, Abyssal Hybrid and Preserved Atrocity (S212)
        -- + Jonru's Collector (S213) + Experiment 2, Alekia (S214) + Epitaph Librarian (S215)
        -- + Mad Jonru, Starving Maw and Chimer Fleshgrafter (S216) + Malwat Cauldron (S217)
        -- + Chimer Improvement and Body Harvest (S218) + Whispers from the Epitaph (S221) + Lobotomy (S222)
        -- + Expropriate (S223) + Jonru's Mastercraft (S224)
        local count = 0
        for _ in pairs(CARD_DB) do
            count = count + 1
        end
        assert.are.equal(246, count)
    end)

    it("every spell card has a Spells.DEFINITIONS entry", function()
        local missing = {}
        for name, card in pairs(CARD_DB) do
            if card.card_type == "channel" or card.card_type == "swift" then
                if not Spells.DEFINITIONS[name] then
                    table.insert(missing, name)
                end
            end
        end
        table.sort(missing)
        if #missing > 0 then
            print("Missing spell definitions: " .. table.concat(missing, ", "))
        end
        assert.are.equal(0, #missing, "All spells must have definitions")
    end)

    it("every card skill is handled by a DEFINITIONS table, Legacies, BUILTIN, or declared unimplemented", function()
        local missing = {}
        local checked = {}

        -- S56 / CA-38: the walk covers ATTACHMENTS too (the audit row's item
        -- 4), and the allowlist is no longer an inline table the suite could be
        -- kept green by editing: it is the registry's own two declarations,
        -- which the engine reads at every equip door. Disjointness is asserted
        -- so a name cannot satisfy this spec by appearing in both.
        for name in pairs(EffectRegistry.UNIMPLEMENTED_SKILLS) do
            assert.is_nil(EffectRegistry.BUILTIN_SKILLS[name], name .. " is declared BOTH built-in and unimplemented")
        end

        for name, card in pairs(CARD_DB) do
            local t = card.card_type
            if (t == "unit" or t == "seeker" or t == "attachment") and card.skills then
                for _, skill in ipairs(card.skills) do
                    local sn = type(skill) == "table" and skill.name or skill
                    if not checked[sn] then
                        checked[sn] = true
                        local handled = false

                        -- Check StatMods
                        if StatMods and StatMods.DEFINITIONS and StatMods.DEFINITIONS[sn] then
                            handled = true
                        end

                        -- Check Templates
                        if Templates and Templates.DEFINITIONS and Templates.DEFINITIONS[sn] then
                            handled = true
                        end

                        -- Check APSkills
                        if APSkills and APSkills.DEFINITIONS and APSkills.DEFINITIONS[sn] then
                            handled = true
                        end

                        -- Check Legacies
                        if Legacies and Legacies._handlers and Legacies._handlers[sn] then
                            handled = true
                        end

                        -- Skills handled via has_skill checks throughout the
                        -- codebase (EffectRegistry.BUILTIN_SKILLS), and skills
                        -- the engine has DECLARED it has no code for
                        -- (EffectRegistry.UNIMPLEMENTED_SKILLS — the S29 census's
                        -- three "ZERO ENGINE CODE" passives, the S34 pack
                        -- placeholders, and S56's three attachment-only names).
                        -- Both sets live in lua/effects/registry.lua since S56 /
                        -- CA-38, where the equip doors read them; the
                        -- declared-dead set is "handled" here in the sense that
                        -- the engine refuses / skips it knowingly rather than
                        -- granting it inert. Remove a name from UNIMPLEMENTED
                        -- as its handler lands — the S56 fence then demands the
                        -- DEFINITIONS entry it was removed for.
                        if EffectRegistry.BUILTIN_SKILLS[sn] or EffectRegistry.UNIMPLEMENTED_SKILLS[sn] then
                            handled = true
                        end

                        if not handled then
                            table.insert(missing, sn .. " (on " .. name .. ")")
                        end
                    end
                end
            end
        end
        table.sort(missing)
        if #missing > 0 then
            print("Unhandled card skills (unit/seeker/attachment): " .. table.concat(missing, ", "))
        end
        assert.are.equal(0, #missing, "Every printed card skill must be handled or declared unimplemented")
    end)

    it("every legacy card skill is handled", function()
        local missing = {}

        for name, card in pairs(CARD_DB) do
            if card.card_type == "legacy" and card.skills then
                for _, skill in ipairs(card.skills) do
                    local sn = type(skill) == "table" and skill.name or skill
                    local handled = false

                    -- Check Legacies handlers
                    if Legacies and Legacies._handlers and Legacies._handlers[sn] then
                        handled = true
                    end

                    -- Check existing EffectRegistry legacy handlers
                    if sn == "Undying Will" or sn == "Fevered Surge" or sn == "Brutal Charge" then
                        handled = true
                    end

                    if not handled then
                        table.insert(missing, sn .. " (on " .. name .. ")")
                    end
                end
            end
        end
        table.sort(missing)
        if #missing > 0 then
            print("Unhandled legacy skills: " .. table.concat(missing, ", "))
        end
        assert.are.equal(0, #missing, "All legacy skills must have handlers")
    end)

    -- S29: the allowlist below IS the test. Measured 2026-08-15: the set of
    -- relics with non-empty ability_text and the set of KNOWN_RELIC_HANDLERS
    -- keys are the SAME 12 elements, so the old trailing clause
    -- `if card.skills and #card.skills > 0 then handled = true end` exempted
    -- ZERO relics and was dead code. Tightening it into a per-skill walk (the
    -- obvious "harden it" move) also fails nothing: every skill on every relic
    -- resolves through StatMods / Templates / APSkills / the builtin list. A
    -- guard that cannot go red is worse than no guard, because it reads as
    -- coverage. The live assertion is the SYMMETRIC DIFFERENCE below: it goes
    -- red when a relic gains ability_text with no handler decision, and when an
    -- allowlist entry stops naming a real card -- which is exactly the
    -- "Spelleater Shield" defect, and that one needed a human to spot.
    local KNOWN_RELIC_HANDLERS = {
        -- Actions module active relic abilities
        ["Fang of the Damned"] = "actions.lua:1645-1930 + effects/active_relics.lua:106-129",
        ["Spelleater Mask"] = "actions.lua:1983-2014 + effects/active_relics.lua:131-141",
        -- Legacies module
        ["Martyr's Vexillum"] = "effects/legacies.lua:4312-4528",
        ["Everkeep Reliquary"] = "effects/active_relics.lua:143-155 + phases.lua:3372-3453",
        ["Tempest Scepter"] = "effects/legacies.lua:4534-4767",
        ["Everlasting Heart"] = "combat.lua Combat.heart_returns_to_hand + process_defeat (S220)",
        -- equip_attachment special cases / has_skill checks
        ["Trapjaw Chain"] = "effects/registry.lua EffectRegistry._arm_trapjaw (S69)",
        ["Guardian's Aegis"] = "effects/templates.lua:224/300/366",
        ["Helm of Wrath"] = "effects/templates.lua:293 + effects/registry.lua:983",
        ["Reaper's Edge"] = "combat.lua:937-955",
        ["Veilpiercer"] = "combat.lua:166-173",
        -- S29: the old comment here claimed "SPD bonus via skill registration".
        -- That is false on both halves -- the ability_text is "does not provoke
        -- retaliation" and it grants Dash, not Speed. The entry is legitimate;
        -- the stated reason was not.
        ["Boots of Celerity"] = "engagement.lua:158-172 (no-provoke); grants Dash via Templates",
    }

    ---Relics carrying non-empty ability_text, read from CARD_DB.
    ---@return table<string, boolean>
    local function relics_with_ability_text()
        local out = {}
        for name, card in pairs(CARD_DB) do
            if card.card_type == "relic" and card.ability_text and card.ability_text ~= "" then
                out[name] = true
            end
        end
        return out
    end

    it("every relic with ability_text has a handler", function()
        local missing = {}
        for name in pairs(relics_with_ability_text()) do
            local handled = false
            if Legacies and Legacies._handlers and Legacies._handlers[name] then
                handled = true
            end
            if KNOWN_RELIC_HANDLERS[name] then
                handled = true
            end
            if not handled then
                table.insert(missing, name)
            end
        end
        table.sort(missing)
        if #missing > 0 then
            print("Unhandled relics with ability_text: " .. table.concat(missing, ", "))
        end
        assert.are.equal(0, #missing, "All relics with ability_text must have handlers")
    end)

    it("the relic allowlist names exactly the relics that need it -- no phantoms, no gaps", function()
        local need = relics_with_ability_text()

        -- Direction 1: no phantom entries. An allowlist key that is not a real
        -- relic with ability_text exempts nothing and hides the next real gap.
        local phantoms = {}
        for name in pairs(KNOWN_RELIC_HANDLERS) do
            if not need[name] then
                local card = CARD_DB[name]
                local why
                if not card then
                    why = "no such card in CARD_DB"
                elseif card.card_type ~= "relic" then
                    why = "card_type is " .. tostring(card.card_type)
                else
                    why = "ability_text is empty"
                end
                table.insert(phantoms, name .. " (" .. why .. ")")
            end
        end
        table.sort(phantoms)
        assert.are.equal(
            0,
            #phantoms,
            "allowlist names cards that are not relics-with-ability_text: " .. table.concat(phantoms, ", ")
        )

        -- Direction 2: no gaps. Every relic needing a handler decision is
        -- named, so a newly-added relic cannot ride in on a vacuous clause.
        local unnamed = {}
        for name in pairs(need) do
            if not (KNOWN_RELIC_HANDLERS[name] or (Legacies and Legacies._handlers and Legacies._handlers[name])) then
                table.insert(unnamed, name)
            end
        end
        table.sort(unnamed)
        assert.are.equal(
            0,
            #unnamed,
            "relics with ability_text absent from the allowlist: " .. table.concat(unnamed, ", ")
        )
    end)

    -- S29: the old body here asserted `count > 0` and `assert.is_truthy(Terrain)`.
    -- Neither can fail: `Terrain` is require()d at the top of this file (:23), so
    -- the second is unconditionally true, and the first is satisfied by card data
    -- that has no relationship to any handler. It would have passed with zero
    -- terrain handlers in the engine.
    --
    -- It is replaced by a behavioural walk, because there IS a real coverage hole
    -- underneath: every behavioural test in spec/terrain_spec.lua passes
    -- `skills = { ... }` explicitly, which OVERRIDES CARD_DB
    -- (Terrain.register_terrain only falls back to _lookup_card_skills when
    -- opts.skills is nil, terrain.lua:183-186). So the card -> skill binding was
    -- exercised for Starcast Halls/Arcane alone, and nothing asserted that
    -- Deathshroud Mire actually obscures or that Noxious Fleshgardens actually
    -- hurts. Every register_terrain below deliberately OMITS `skills` so the
    -- binding under test is the one in CARD_DB.
    --
    -- NOTE: the assertion is deliberately NOT "every terrain skill resolves to
    -- something in terrain.lua" -- that rule would be wrong. `Arcane` has no
    -- handling code in terrain.lua at all (only comments at :3, :560, :600); it
    -- lives in effects/spells.lua:555-565 and is reached via
    -- Terrain.get_terrain_with_skill.
    local TERRAIN_SKILL_PROBES = { "Boosting", "Arcane", "Hazardous", "Concealing", "Obscuring" }

    it("terrain cards have handlers -- each CARD_DB terrain skill produces its effect", function()
        -- Measured 2026-08-15: State.current_phase must be "action" or
        -- Actions.begin_activation no-ops, and the Hazardous/Arcane probes then
        -- read their unmodified baselines -- a failure with nothing to do with
        -- terrain.
        local function fresh(phase_unit_owner)
            Terrain.reset()
            State.init()
            Events.reset()
            EffectRegistry.reset()
            State.current_phase = "action"
            return phase_unit_owner
        end

        local function make_unit(opts)
            local uid = State.add_test_unit(opts)
            EffectRegistry.register_unit_skills(uid)
            return uid
        end

        local function activate(unit_id)
            local unit = State.units[unit_id]
            State.activation_order = {
                last_player = (unit.owner == "player1") and "player2" or "player1",
                player1_done = false,
                player2_done = false,
            }
            Actions.begin_activation(unit_id)
        end

        -- Boosting (Astarian Pathways): +2 SPD to a unit standing on it.
        fresh()
        Terrain.register_terrain({ guid = "t1", card_name = "Astarian Pathways", position = { 0, 0, 0 }, radius = 3 })
        local u = make_unit({
            unit_id = "u1",
            position = { 0, 1, 0 },
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
        })
        local payload = Events.fire_pipeline("on_compute_stat", { unit_id = u, stat_name = "spd", value = 4 })
        assert.are.equal(6, payload.value, "Astarian Pathways must grant Boosting +2 SPD from CARD_DB")

        -- Arcane (Starcast Halls): channel echo cost reduced by 1.
        fresh()
        Terrain.register_terrain({ guid = "t1", card_name = "Starcast Halls", position = { 0, 0, 0 }, radius = 3 })
        local caster = make_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 } })
        activate(caster)
        assert.are.equal(
            1,
            Spells.get_echo_cost("player1", "Healing Light"),
            "Starcast Halls must grant Arcane -1 echo from CARD_DB (Healing Light base 2)"
        )

        -- Hazardous (Noxious Fleshgardens): 3 damage on activating atop it.
        fresh()
        Terrain.register_terrain({
            guid = "t1",
            card_name = "Noxious Fleshgardens",
            position = { 0, 0, 0 },
            radius = 3,
        })
        local victim = make_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 }, health = 10 })
        activate(victim)
        assert.are.equal(7, State.units[victim].health, "Noxious Fleshgardens must deal Hazardous 3 from CARD_DB")

        -- Concealing (Deathshroud Mire): an Ambush unit may deploy onto it.
        fresh()
        Terrain.register_terrain({ guid = "t1", card_name = "Deathshroud Mire", position = { 0, 0, 0 }, radius = 3 })
        local ambusher = make_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 }, skills = { "Ambush" } })
        assert.is_true(
            Terrain.can_deploy_on_concealing(ambusher, { 0, 1, 0 }),
            "Deathshroud Mire must grant Concealing from CARD_DB"
        )

        -- Obscuring (Deathshroud Mire): blocks line of sight drawn across it.
        fresh()
        Terrain.register_terrain({ guid = "t1", card_name = "Deathshroud Mire", position = { 0, 0, 0 }, radius = 3 })
        local shooter = make_unit({ unit_id = "u1", owner = "player1", position = { -10, 1, 0 } })
        local mark = make_unit({ unit_id = "u2", owner = "player2", position = { 10, 1, 0 } })
        assert.is_true(Terrain.check_obscuring(shooter, mark), "Deathshroud Mire must grant Obscuring from CARD_DB")
    end)

    it("no terrain skill escapes the behavioural walk above", function()
        -- Closure, both directions, so a NEW terrain card or a renamed skill
        -- cannot slip past the probe list without turning this red.
        local declared = {}
        local terrain_cards = 0
        for _, card in pairs(CARD_DB) do
            if card.card_type == "terrain" then
                terrain_cards = terrain_cards + 1
                for _, skill in ipairs(card.skills or {}) do
                    declared[type(skill) == "table" and skill.name or skill] = true
                end
            end
        end
        assert.is_true(terrain_cards > 0, "CARD_DB must contain terrain cards")

        local probed = {}
        for _, name in ipairs(TERRAIN_SKILL_PROBES) do
            probed[name] = true
        end

        local unprobed, phantom = {}, {}
        for name in pairs(declared) do
            if not probed[name] then
                table.insert(unprobed, name)
            end
        end
        for name in pairs(probed) do
            if not declared[name] then
                table.insert(phantom, name)
            end
        end
        table.sort(unprobed)
        table.sort(phantom)
        assert.are.equal(0, #unprobed, "terrain skills with no behavioural probe: " .. table.concat(unprobed, ", "))
        assert.are.equal(0, #phantom, "probes naming skills no terrain card declares: " .. table.concat(phantom, ", "))
    end)
end)
