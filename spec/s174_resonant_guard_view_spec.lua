-- S174 (live drive 3, LD3-4): a Resonant Guard reaction window was offered with no statement of what the cast would
-- do there (the pilot: offered with 0 spells in the discard, "where it prevents nothing"). The window line now states,
-- as one engine fact, what the cast would prevent at this window: the resolver's X (channel and swift cards in the
-- caster's discard, spells_swift.lua resonant_guard), the hit's landing with and without it (AB.pending_net, the
-- pipeline's own order), and the echo the resolver gains (X). No advice.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"
local RG = "Resonant Guard"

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

describe("S174 LD3-4: the Resonant Guard window says what the cast would prevent here", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State.activation_spell_effects = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].discard = {}
            State.players[pk].hand = {}
            State.players[pk].echo = 10
        end
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.current_activation = { unit_id = "E", ap_remaining = 1, ap = 2 }
        Engagement.update()
    end)
    after_each(function()
        State.current_activation = nil
        State.activation_spell_effects = {}
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local function window(amount, win)
        return {
            window_type = win or "damage_about_to_be_dealt",
            available_swifts = { RG },
            trigger_context = { target_id = "M", amount = amount, source = "attack", source_unit_id = "E" },
        }
    end

    local function rg_line(AV, ctx)
        AV.C.me = "player1"
        local w = AV.swift_window({ pk = "player1" }, ctx)
        local t = w.text or ""
        return t:match("Resonant Guard here: [^%.]*") or t
    end

    it("G1. no spell in the discard: it prevents nothing and gains nothing", function()
        State.players.player1.discard = { "Boneclaw Raider" } -- a unit card: not a spell
        local AV = fresh_av()
        local line = rg_line(AV, window(5))
        assert.are.equal(
            "Resonant Guard here: X = 0 (no channel or swift card in your discard): it prevents nothing and gains no "
                .. "echo; the card and its echo are spent",
            line
        )
    end)

    it("G2. X spells in the discard: the hit's landing with it and the echo gained", function()
        State.players.player1.discard = { "Healing Light", "Ward of Valcaris", "Boneclaw Raider" }
        local AV = fresh_av()
        local before = AV.pending_net("M", 5)
        assert.are.equal(5, before, "PRECONDITION: no reduction on the target")
        local line = rg_line(AV, window(5))
        -- catches: X counting the unit card, the landing without it, the echo as the prevented amount
        assert.are.equal(
            "Resonant Guard here: X = 2 (channel and swift cards in your discard): the hit on "
                .. AV.code("M")
                .. " lands 5 -> 3 with it (it prevents up to 2); you gain 2 echo",
            line
        )
    end)

    it("G3. a ward already armed on the target is read first (the pipeline's order)", function()
        State.players.player1.discard = { "Healing Light", "Ward of Valcaris", "Barter" }
        Spells.arm_activation_effect("prevent_damage", { target_id = "M", prevention = 4 })
        local AV = fresh_av()
        local line = rg_line(AV, window(5))
        assert.truthy(line:find("lands 1 -> 0 with it (it prevents up to 3); you gain 3 echo", 1, true), line)
    end)

    it("G4. the fact is the engine's: the armed record lands the hit as the fact says", function()
        State.players.player1.discard = { "Healing Light", "Ward of Valcaris" }
        local AV = fresh_av()
        local line = rg_line(AV, window(5))
        assert.truthy(line:find("lands 5 -> 3", 1, true), line)
        Spells.arm_activation_effect("resonant_guard", { target_id = "M", spell_count = 2 })
        assert.are.equal(3, (AV.pending_net("M", 5)))
        -- and the pipeline itself lands 3 (the engine's on_damage_about_to_be_dealt handler)
        local payload = { target_id = "M", amount = 5 }
        Events.fire("on_damage_about_to_be_dealt", payload)
        assert.are.equal(3, payload.amount)
    end)

    it("G5. only at the damage window and only for Resonant Guard", function()
        State.players.player1.discard = { "Healing Light" }
        local AV = fresh_av()
        AV.C.me = "player1"
        local w = AV.swift_window({ pk = "player1" }, window(5, "spell_play"))
        assert.falsy((w.text or ""):find("Resonant Guard here", 1, true))
        local ctx = window(5)
        ctx.available_swifts = { "Ward of Valcaris" }
        w = AV.swift_window({ pk = "player1" }, ctx)
        assert.falsy((w.text or ""):find("here: X =", 1, true))
    end)
end)
