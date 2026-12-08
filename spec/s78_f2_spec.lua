-- S78 F2 (D-3 batch 4, second fix round): owner rulings LD-d (a printed "X"
-- reads 0 outside a cast being priced), MR-g (no Mystic Reverberation class
-- may rest on bearer-rank unreachability) and the Great Shield edges under
-- Soul Mimicry. Every fixture unit is built from its REAL CARD_DB row.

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
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.soul_mimicry")
require("effects.convoke")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local LD = "Liastrum Decimation"
local RAIDER = "Boneclaw Raider" -- elite, 12 HP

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
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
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
        health = health,
        base_radius = 0.75,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    local unit = State.units[uid]
    State.activation_order = {
        last_player = (unit.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Actions.begin_activation(uid)
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function has_value(list, v)
    for _, x in ipairs(list or {}) do
        if x == v then
            return true
        end
    end
    return false
end

local lines
local real = {}

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    lines = {}
    real.print = _G.printToAll
    real.prompt_action = Phases._prompt_action
    Phases._prompt_action = function() end
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
end)

after_each(function()
    _G.printToAll = real.print
    Phases._prompt_action = real.prompt_action
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

local HEAL = "Healing Light" -- basic channel, 2
local BARTER = "Barter" -- basic channel, 1

-- =========================================================================
-- R-X (ruling LD-d): a printed "X" reads 0 outside a cast being priced
-- =========================================================================
describe("S78 F2 -- R-X: a printed X reads 0 (LD-d)", function()
    it("X0. the census: Liastrum Decimation is the ONLY card printing a non-numeric cost", function()
        local odd = {}
        for name, card in pairs(CARD_DB) do
            if card.echo_cost ~= nil and type(card.echo_cost) ~= "number" then
                table.insert(odd, name)
            end
        end
        table.sort(odd)
        assert.are.same({ LD }, odd)
    end)

    it("X1. the shared reading: X -> 0, a number -> itself, a missing cost / unknown card -> 0", function()
        assert.are.equal(0, Config.printed_echo_cost(LD))
        assert.are.equal(0, Config.printed_echo_cost(CARD_DB[LD]))
        assert.are.equal(1, Config.printed_echo_cost(BARTER))
        assert.are.equal(0, Config.printed_echo_cost("No Such Card"))
        assert.are.equal(0, Config.printed_echo_cost(nil))
        assert.are.equal(0, Spells.printed_cost(LD))
        assert.are.equal(0, PackSpellsB.printed_cost(LD))
    end)

    it("X2. the setup bid: Liastrum Decimation bids as 0 (it used to throw on the comparison)", function()
        local ok, res = pcall(Bidding._resolve_bid, LD, BARTER)
        -- catches: `"X" > 1` thrown out of the bid
        assert.is_true(ok, tostring(res))
        assert.are.equal("b", res.winner)
        assert.are.equal(0, res.cost_a)
        assert.are.equal(1, res.cost_b)
        assert.are.equal("tie", Bidding._resolve_bid(LD, "Guardian's Aegis").winner, "0 against a relic's 0")
        assert.are.equal(0, Bidding._echo_cost(LD))
    end)

    it("X3. Choice of Brutality banishing Liastrum Decimation deals 0 and the cast completes", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
        Engagement.update()
        activate("c")
        table.insert(State.players.player1.hand, "Choice of Brutality")
        State.players.player1.echo = 10
        State.players.player1.deck = { HEAL, LD, BARTER }
        local got = nil
        -- The old throw was SWALLOWED (the after-mirror body is pcall'd and
        -- finishes on a fault), so the outcome looked right; record every
        -- pcall fault during the cast to see it.
        local faults = {}
        local real_pcall = _G.pcall
        _G.pcall = function(f, ...)
            local res = { real_pcall(f, ...) }
            if not res[1] then
                table.insert(faults, tostring(res[2]))
            end
            return table.unpack(res)
        end
        local ok_cast, cast_err = real_pcall(
            Spells.play_spell,
            "player1",
            "Choice of Brutality",
            { HEAL, "e" },
            function(r)
                got = r
            end
        )
        _G.pcall = real_pcall
        assert.is_true(ok_cast, tostring(cast_err))
        -- catches: `"X" > 0` thrown (and swallowed) inside the resolver
        for _, f in ipairs(faults) do
            assert.is_nil(f:find("attempt to compare", 1, true), f)
        end
        assert.is_true(has_value(State.players.player1.banish, LD), "fixture: LD was the banished card")
        assert.is_true(has_value(State.players.player1.hand, HEAL))
        assert.are.equal(12, State.units.e.health, "X reads 0: no damage")
        assert.is_true(got ~= nil and got.valid == true, "the cast settled")
        assert.is_true(has_value(State.players.player1.discard, "Choice of Brutality"))
        for _, l in ipairs(lines) do
            assert.is_nil(l:find("attempt to compare", 1, true), l)
        end
    end)

    it("X4. Bridge.effective_unit_cost hands back a number for Liastrum Decimation", function()
        -- catches: the public accessor returning CARD_DB's raw "X"
        assert.are.equal(0, Bridge.effective_unit_cost("player1", LD))
    end)

    it("X5. the Liastrum Transmuter panel renders an LD entry (it used to throw on X - 2)", function()
        local texts = {}
        local saved = _G.UI.setAttribute
        _G.UI.setAttribute = function(_id, attr, val)
            if attr == "text" then
                table.insert(texts, tostring(val))
            end
        end
        local ok, shown = pcall(UI_Decision.show, {
            type = "liastrum_transmuter",
            player_key = "player1",
            context = { playable = { LD, BARTER }, discount = 2 },
        })
        _G.UI.setAttribute = saved
        assert.is_true(ok, tostring(shown))
        assert.is_true(shown)
        local found_ld, found_barter = false, false
        for _, t in ipairs(texts) do
            found_ld = found_ld or t:find("Liastrum Decimation (X - 2", 1, true) ~= nil
            found_barter = found_barter or t:find("Barter (0)", 1, true) ~= nil
        end
        assert.is_true(found_ld, "the LD slot names its X price")
        assert.is_true(found_barter, "a fixed-cost spell still shows its discounted number")
    end)
end)

-- =========================================================================
-- R-DB (ruling MR-g): a Soul Mimicry copy of Mystic Reverberation is a bearer
-- =========================================================================
describe("S78 F2 -- R-DB: Mystic Reverberation on a Soul Mimicry bearer (MR-g)", function()
    it("DB1. Deadly Bargain is classed by its shape (refused), not by bearer rank", function()
        -- catches: the no_unit row resting on "no bearer (legendary) can hold it"
        assert.are.equal("refused", MysticReverberation.CLASS["Deadly Bargain"])
    end)

    it("DB2. end to end: a Raider that copied Kar-Mamok's skill reverberates a Healing Light", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 4) -- the future bearer, active
        card_unit("k", "player1", { 3, 1, 0 }, "Kar-Mamok") -- the source
        card_unit("s", "player1", { 0, 1, 3 }, RAIDER, 4) -- the substitute
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        Engagement.update()
        activate("a")
        assert.is_true(State.units.a.exhausted == true, "fixture: the active unit is exhausted")
        table.insert(State.players.player1.hand, "Soul Mimicry")
        State.players.player1.echo = 20
        local r = Spells.play_spell("player1", "Soul Mimicry", { "a", "k" })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_truthy(EffectRegistry.has_skill("a", "Mystic Reverberation"), "fixture: the copy")
        -- SEEDED (said so): a second channel in the same activation, so the
        -- one-channel limit is lowered for the test's second cast.
        State.current_activation.channel_played = false
        table.insert(State.players.player1.hand, HEAL)
        Spells.play_spell("player1", HEAL, { "a" })
        assert.are.equal("mystic_reverberation", pending_type())
        assert.are.equal("player1", State.pending_decision.player_key)
        local before = State.units.s.health
        State.resolve_decision({ card_name = "s" })
        assert.is_true(State.units.s.health > before, "the replay healed the substitute")
    end)
end)

-- =========================================================================
-- R-GS: the Great Shield edges under Soul Mimicry
-- =========================================================================
describe("S78 F2 -- R-GS: Great Shields that come and go mid-mimicry", function()
    local KNIGHT = "Knight of Astaris" -- Protection 1, Shield Wall 1 (printed)
    local SHAMAN = "Spirit Shaman" -- Battle Cry 1, Heal 2
    local GS = "Great Shield"
    local AEGIS = "Guardian's Aegis" -- relic: Shield Wall 2 (a GRANTED copy)

    local function sw_records(uid)
        local printed, granted = nil, {}
        for _, s in ipairs(State.units[uid].skills or {}) do
            if type(s) == "table" and s.name == "Shield Wall" then
                if s.granted_by then
                    table.insert(granted, s)
                else
                    printed = s
                end
            end
        end
        return printed, granted
    end

    local function aegis_record(uid)
        local _, granted = sw_records(uid)
        for _, s in ipairs(granted) do
            if tostring(s.granted_by):find(AEGIS, 1, true) then
                return s
            end
        end
        return nil
    end

    local function equip(uid, name)
        local ok, err = EffectRegistry.equip_attachment(uid, name, nil, { reason = "play" })
        assert.is_true(ok, "fixture: " .. name .. " equips -> " .. tostring(err))
    end

    ---SEEDED (said so): a GRANTED Man-at-Arms, the only way a printed-Shield-Wall
    ---unit can carry two items -- no card prints both (Man-at-Arms is printed on
    ---Astaris Battlemaster and Auric Evenhand only). A grant survives the
    ---mimicry (SM-b), so the second item slot holds throughout.
    local function grant_maa(uid)
        EffectRegistry.grant_skill(uid, {
            source_id = "spec:s78f2:maa",
            skill_name = "Man-at-Arms",
            level = 1,
            source_type = "legacy",
            owner = State.units[uid].owner,
        })
    end

    ---Knight "kn" carrying `items` (in order), the `source` (default the
    ---Shaman) active; Soul Mimicry cast on the Knight, copying the source.
    local function mimic(items, maa, source)
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        if maa then
            grant_maa("kn")
        end
        card_unit("sh", "player1", { 2, 1, 0 }, source or SHAMAN)
        card_unit("en", "player2", { 12, 1, 12 }, RAIDER)
        Engagement.update()
        for _, name in ipairs(items) do
            equip("kn", name)
        end
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        assert.is_true(Actions.begin_activation("sh").valid)
        table.insert(State.players.player1.hand, "Soul Mimicry")
        State.players.player1.echo = 10
        local r = Spells.play_spell("player1", "Soul Mimicry", { "kn", "sh" })
        assert.is_true(r.valid, tostring(r.reason))
    end

    it(
        "GS1. a Shield re-equipped mid-mimicry never bumps the Aegis' granted copy; the end state is printed + 1",
        function()
            mimic({ AEGIS, GS })
            assert.are.equal(2, aegis_record("kn").level, "fixture: the Aegis' own 2")
            EffectRegistry.unequip_attachment("kn", GS)
            equip("kn", GS)
            -- catches (R-GS): the re-equip bumping the first GRANTED Shield Wall (the Aegis')
            assert.are.equal(2, aegis_record("kn").level)
            assert.is_nil(aegis_record("kn").great_shield_bumped)
            Actions.end_activation()
            local printed = sw_records("kn")
            assert.are.equal(2, printed.level, "printed 1 + the Shield's bump")
            assert.is_true(printed.great_shield_bumped == true)
            assert.are.equal(2, aegis_record("kn").level)
            EffectRegistry.unequip_attachment("kn", GS)
            assert.are.equal(1, sw_records("kn").level)
            assert.are.equal(2, aegis_record("kn").level)
        end
    )

    it("GS2. a Shield re-equipped mid-mimicry (no other Shield Wall): one printed record, 2, marked", function()
        mimic({ GS })
        EffectRegistry.unequip_attachment("kn", GS)
        equip("kn", GS)
        assert.are.equal(1, EffectRegistry.has_skill("kn", "Shield Wall"), "the Shield's own 1 meanwhile")
        Actions.end_activation()
        local printed, granted = sw_records("kn")
        assert.are.equal(2, printed.level)
        assert.is_true(printed.great_shield_bumped == true)
        assert.are.same({}, granted, "no stand-in left behind")
    end)

    it("GS3. two Shields: outside mimicry printed 1 -> 3; during, the two Shields give 2; restored to 3", function()
        mimic({ GS, GS }, true)
        -- What the engine does with two Shields outside mimicry, read back:
        -- (the cast happened after both equips; the restore must land here again)
        -- catches (R-GS): one stand-in of 1 for two Shields
        assert.are.equal(2, EffectRegistry.has_skill("kn", "Shield Wall"))
        Actions.end_activation()
        local printed, granted = sw_records("kn")
        assert.are.equal(3, printed.level)
        assert.are.same({}, granted)
        EffectRegistry.unequip_attachment("kn", GS)
        EffectRegistry.unequip_attachment("kn", GS)
        assert.are.equal(1, sw_records("kn").level, "both bumps come back off")
    end)

    it("GS4. two Shields, one unequipped mid-mimicry: during 1, restored to printed + 1, then 1", function()
        mimic({ GS, GS }, true)
        EffectRegistry.unequip_attachment("kn", GS)
        assert.are.equal(1, EffectRegistry.has_skill("kn", "Shield Wall"))
        Actions.end_activation()
        -- catches (R-GS): the restore adding one bump for a Shield that left
        -- (or two for the one that stayed)
        assert.are.equal(2, sw_records("kn").level)
        EffectRegistry.unequip_attachment("kn", GS)
        assert.are.equal(1, sw_records("kn").level)
    end)

    it(
        "GS5. the unseeded path: the Knight copies Astaris Battlemaster's Man-at-Arms and takes a SECOND Shield",
        function()
            mimic({ GS }, false, "Astaris Battlemaster")
            assert.are.equal(1, EffectRegistry.has_skill("kn", "Man-at-Arms"), "fixture: the copied second slot")
            equip("kn", GS)
            assert.are.equal(2, EffectRegistry.has_skill("kn", "Shield Wall"), "two Shields on a Shield-Wall-less unit")
            -- S78 F3: SM-e then sheds the over-slot Shield (SE1); the restore's
            -- own result is read at that hand-off, before the shed.
            local at_shed = nil
            local real_shed = SoulMimicry.shed_excess_items
            SoulMimicry.shed_excess_items = function(uid)
                local p, g = sw_records(uid)
                at_shed = { level = p and p.level, granted = #g }
                return real_shed(uid)
            end
            Actions.end_activation()
            SoulMimicry.shed_excess_items = real_shed
            -- catches (R-GS): the second Shield's bump landing on the stand-in and
            -- vanishing with it (printed + 1)
            assert.is_table(at_shed, "fixture: the restore handed over to the shed")
            assert.are.equal(3, at_shed.level)
            assert.are.equal(0, at_shed.granted)
        end
    )

    it("GS6. a FIRST Shield equipped mid-mimicry: the Aegis untouched; restored to printed + 1, marked", function()
        mimic({ AEGIS })
        equip("kn", GS)
        -- catches: only a BUMPED printed entry flagged -- an unbumped stash
        -- lets the Shield bump the Aegis' granted copy
        assert.are.equal(2, aegis_record("kn").level)
        Actions.end_activation()
        local printed = sw_records("kn")
        assert.are.equal(2, printed.level)
        assert.is_true(printed.great_shield_bumped == true)
        assert.are.equal(2, aegis_record("kn").level)
        local _, granted = sw_records("kn")
        assert.are.equal(1, #granted, "only the Aegis' grant")
    end)

    -- S78 F3 (ruling SM-e): the over-slot after the restore.
    local function count(list, v)
        local n = 0
        for _, x in ipairs(list or {}) do
            if x == v then
                n = n + 1
            end
        end
        return n
    end

    it(
        "SE1. GS5's path: the copied Man-at-Arms goes, the most recent Shield goes to the discard; Shield Wall 2",
        function()
            mimic({ GS }, false, "Astaris Battlemaster")
            equip("kn", GS)
            lines = {}
            local mastery_before = State.players.player2.mastery or 0
            Actions.end_activation()
            -- not a destroy: no mastery to the opponent
            assert.are.equal(mastery_before, State.players.player2.mastery or 0)
            -- catches (SM-e): two items kept on a one-slot unit
            assert.are.equal(1, count(State.units.kn.attachments, GS))
            assert.are.equal(1, count(State.players.player1.discard, GS))
            assert.is_false(EffectRegistry.has_skill("kn", "Man-at-Arms"))
            -- the unequip ran Great Shield's hook: printed 1 + the one Shield left
            local printed, granted = sw_records("kn")
            assert.are.equal(2, printed.level)
            assert.are.same({}, granted)
            local said = 0
            for _, l in ipairs(lines) do
                if l:find("no longer has the item slot for Great Shield", 1, true) then
                    said = said + 1
                end
            end
            assert.are.equal(1, said, "announced once")
        end
    )

    it("SE2. the MOST RECENTLY equipped item is the one shed (an Amulet taken mid-mimicry)", function()
        mimic({ GS }, false, "Astaris Battlemaster")
        equip("kn", "Amulet of Vigor")
        Actions.end_activation()
        assert.are.same({ GS }, State.units.kn.attachments)
        assert.are.equal(1, count(State.players.player1.discard, "Amulet of Vigor"))
        assert.are.equal(2, sw_records("kn").level, "the Shield kept, its bump kept")
    end)

    it("SE3. nothing happens when the slots still fit (a granted Man-at-Arms survives the mimicry)", function()
        mimic({ GS, GS }, true)
        lines = {}
        Actions.end_activation()
        assert.are.equal(2, count(State.units.kn.attachments, GS))
        assert.are.same({ "Soul Mimicry" }, State.players.player1.discard, "only the cast card")
        assert.are.equal(3, sw_records("kn").level)
        for _, l in ipairs(lines) do
            assert.is_nil(l:find("no longer has the item slot", 1, true), l)
        end
    end)

    it("GS0. control, no mimicry: two Shields bump the printed Shield Wall to 3, and come off to 1", function()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        grant_maa("kn")
        equip("kn", GS)
        equip("kn", GS)
        assert.are.equal(3, sw_records("kn").level)
        EffectRegistry.unequip_attachment("kn", GS)
        assert.are.equal(2, sw_records("kn").level)
        EffectRegistry.unequip_attachment("kn", GS)
        assert.are.equal(1, sw_records("kn").level)
    end)
end)
