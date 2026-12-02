-- S77 (D-3 batch 3, builder B3): CONVOKE FALLEN (Mashr, basic, Legion of the
-- Fallen, subtype Human).
--
-- Printed: "When this unit is defeated, you may search your deck for a Fallen
-- unit of its rank or lower and play it exhausted without spending echo. If
-- you do, deploy it in this unit's place equipped with any attachments this
-- unit had. Shuffle your deck."
--
-- Zero engine code before S77 (it sat in EffectRegistry.UNIMPLEMENTED_SKILLS).
-- The delegated rulings CF-a .. CF-f, BOT and RELOAD are stated at the top of
-- lua/effects/convoke.lua; each describe() below names the one it pins.
--
-- Real CARD_DB rows throughout: Mashr; the Fallen units Dead-at-Arms and
-- Stitched Corpse (basic, the Corpse with Clumsy), Duskwood Prowler (elite),
-- Champion of Drav (unique), Vorendal (a Fallen SEEKER); Barrow Defiler
-- (unique, not Fallen); the attachments Amulet of Vigor (an item, Max Health
-- 3) and Guardian's Aegis (a relic, Resistance 1 / Shield Wall 2); the spell
-- Twin Flames as deck ballast; Boneclaw Raider as the enemy.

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

local MASHR = "Mashr" -- basic, Human, Convoke Fallen 1, 2 echo
local DAA = "Dead-at-Arms" -- basic Fallen
local CORPSE = "Stitched Corpse" -- basic Fallen, Clumsy
local PROWLER = "Duskwood Prowler" -- elite Fallen
local CHAMPION = "Champion of Drav" -- unique Fallen
local VORENDAL = "Vorendal, the Dreadheart" -- a Fallen SEEKER
local DEFILER = "Barrow Defiler" -- unique, not Fallen
local RAIDER = "Boneclaw Raider"
local AMULET = "Amulet of Vigor" -- item, basic, Max Health 3, 1 echo
local AEGIS = "Guardian's Aegis" -- relic, Resistance 1 / Shield Wall 2
local SPELL = "Twin Flames"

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

---A unit built from its REAL CARD_DB row: stats and printed skills.
local function card_unit(id, owner, pos, card_name, health, base_radius)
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
        base_radius = base_radius or 0.75,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function count_in(list, card)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == card then
            n = n + 1
        end
    end
    return n
end

local function entry_names()
    local out = {}
    for _, e in ipairs((State.pending_decision.context or {}).entries or {}) do
        table.insert(out, e.name)
    end
    return out
end

---The player1 units other than `except`, by card name.
local function p1_units_named(card_name)
    local out = {}
    for uid, u in pairs(State.units) do
        if u.owner == "player1" and u.card_name == card_name then
            table.insert(out, uid)
        end
    end
    table.sort(out)
    return out
end

---Every raise (set + enqueue) during `fn`, by type.
local function raises_during(fn)
    local seen = {}
    local real_set = State.set_pending_decision
    local real_enqueue = State.enqueue_decision
    State.set_pending_decision = function(entry, ...)
        table.insert(seen, type(entry) == "table" and entry.type or "?")
        return real_set(entry, ...)
    end
    State.enqueue_decision = function(entry, ...)
        table.insert(seen, type(entry) == "table" and entry.type or "?")
        return real_enqueue(entry, ...)
    end
    local ok, err = pcall(fn)
    State.set_pending_decision = real_set
    State.enqueue_decision = real_enqueue
    assert(ok, err)
    return seen
end

local function has_value(list, v)
    for _, x in ipairs(list or {}) do
        if x == v then
            return true
        end
    end
    return false
end

-- Spies installed per example.
local shuffles -- { kind, pk }
local takes -- captured deck takes { pk, name, source, cb }
local docks -- { kind, uid, guid, slot }
local lines -- every printToAll message
local defer_bind -- when true the deck take's callback is held in `takes`

local real = {}

---Red's Mashr "m" at the origin (base 0.75") and Blue's Raider "e" far away.
---Red's deck: the eligible basic Fallen DAA (x2) and CORPSE, the elite PROWLER,
---the unique CHAMPION, the Fallen seeker VORENDAL, a second MASHR (Legion of the
---Fallen by FACTION, Human by subtype) and a spell.
local function board(opts)
    opts = opts or {}
    card_unit("m", "player1", opts.pos or { 0, 1, 0 }, MASHR, opts.health or 1, opts.mashr_radius)
    card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
    State.players.player1.deck = opts.deck or { CHAMPION, PROWLER, DAA, MASHR, VORENDAL, CORPSE, SPELL, DAA }
    State.players.player1.discard = {}
    State.players.player1.banish = {}
    State.players.player1.echo = 7
    State.players.player1.mastery = opts.p1_mastery or 0
    State.players.player2.mastery = 0
    for _, a in ipairs(opts.kit or {}) do
        assert(EffectRegistry.equip_attachment("m", a.name, a.guid, { reason = "play" }), "fixture: equip " .. a.name)
    end
    Engagement.update()
end

local KIT = {
    { name = AMULET, guid = "g_amulet" },
    { name = AEGIS, guid = "g_aegis" },
}

---Defeat "m" through the production async arm; returns a table whose `.done`
---counts on_complete calls.
local function defeat(uid, killer)
    local res = { done = 0 }
    Combat.process_defeat(uid or "m", killer, function()
        res.done = res.done + 1
        res.units_at_done = {}
        for id, u in pairs(State.units) do
            res.units_at_done[id] = u.card_name
        end
    end)
    return res
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    shuffles, takes, docks, lines = {}, {}, {}, {}
    defer_bind = false
    real.shuffle_after_take = Phases.shuffle_deck_after_take
    real.shuffle_if_synced = Phases.shuffle_deck_if_synced
    real.take = Bridge.take_card_to_deployed_area
    real.slot = Bridge.move_card_to_attachment_slot
    real.relic = Bridge.attach_relic_to_unit
    real.print = _G.printToAll
    Phases.shuffle_deck_after_take = function(pk, name, what)
        table.insert(shuffles, { kind = "after_take", pk = pk, name = name })
        return real.shuffle_after_take(pk, name, what)
    end
    Phases.shuffle_deck_if_synced = function(pk, why)
        table.insert(shuffles, { kind = "if_synced", pk = pk })
        return real.shuffle_if_synced(pk, why)
    end
    Bridge.take_card_to_deployed_area = function(pk, name, source, cb)
        local t = { pk = pk, name = name, source = source, cb = cb }
        table.insert(takes, t)
        if not defer_bind then
            cb(true, "g_card_" .. #takes)
        end
    end
    Bridge.move_card_to_attachment_slot = function(uid, guid, slot)
        table.insert(docks, { kind = "item", uid = uid, guid = guid, slot = slot })
    end
    Bridge.attach_relic_to_unit = function(guid, uid)
        table.insert(docks, { kind = "relic", uid = uid, guid = guid })
        if State.units[uid] then
            State.units[uid].relic_card_guid = guid
        end
    end
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
end)

after_each(function()
    State.set_bot_driving(false)
    Phases.shuffle_deck_after_take = real.shuffle_after_take
    Phases.shuffle_deck_if_synced = real.shuffle_if_synced
    Bridge.take_card_to_deployed_area = real.take
    Bridge.move_card_to_attachment_slot = real.slot
    Bridge.attach_relic_to_unit = real.relic
    _G.printToAll = real.print
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

local function said(fragment)
    for _, l in ipairs(lines) do
        if l:find(fragment, 1, true) then
            return l
        end
    end
    return nil
end

-- =========================================================================
describe("S77 Convoke Fallen -- the registry", function()
    it("R1. is implemented: out of UNIMPLEMENTED_SKILLS, read as implemented", function()
        assert.is_nil(EffectRegistry.UNIMPLEMENTED_SKILLS["Convoke Fallen"])
        assert.is_true(EffectRegistry.is_skill_implemented("Convoke Fallen"))
        assert.are.same({ { name = "Convoke Fallen", level = 1 } }, CARD_DB[MASHR].skills, "fixture drift")
    end)

    it("R2. the decision type is Flow class B", function()
        assert.are.equal("B", Flow.CLASS.convoke_fallen)
    end)

    it("R3. one owned priority-3 on_unit_defeated listener per seat, re-armed by EffectRegistry.reset", function()
        Events.reset()
        EffectRegistry.reset()
        local seen = {}
        for _, h in ipairs(Events._sorted_handlers("on_unit_defeated")) do
            if type(h.source_id) == "string" and h.source_id:find("skill:Convoke Fallen:", 1, true) then
                seen[h.source_id] = { owner = h.owner, priority = h.priority, description = h.description }
            end
        end
        assert.are.same({
            ["skill:Convoke Fallen:player1"] = { owner = "player1", priority = 3, description = "Convoke Fallen" },
            ["skill:Convoke Fallen:player2"] = { owner = "player2", priority = 3, description = "Convoke Fallen" },
        }, seen)
    end)
end)

-- =========================================================================
describe("S77 Convoke Fallen -- CF-b: what the search can find", function()
    it("B1. a basic bearer: basic Fallen UNITS only, once each, in deck order", function()
        board()
        defeat()
        assert.are.equal("convoke_fallen", pending_type())
        assert.are.equal("player1", State.pending_decision.player_key)
        -- not the elite / unique Fallen (rank), not Vorendal (a seeker), not the
        -- second Mashr (Legion of the Fallen is its FACTION; Human its subtype),
        -- not the spell; Dead-at-Arms once although the deck holds two.
        assert.are.same({ DAA, CORPSE }, entry_names())
        assert.are.equal("m", State.pending_decision.context.unit_id)
        assert.are.equal("basic", State.pending_decision.context.rank)
    end)

    it("B2. the rank ladder: elite admits elites, unique admits uniques; a seeker never", function()
        board()
        assert.are.same({ PROWLER, DAA, CORPSE }, ConvokeFallen.eligible("player1", "elite"))
        assert.are.same({ CHAMPION, PROWLER, DAA, CORPSE }, ConvokeFallen.eligible("player1", "unique"))
        assert.are.same({ CHAMPION, PROWLER, DAA, CORPSE }, ConvokeFallen.eligible("player1", "legendary"))
        assert.are.same({}, ConvokeFallen.eligible("player1", nil), "an unknown rank finds nothing")
    end)

    it("B3. subtype, never faction: a deck of Legion-but-not-Fallen units offers nothing", function()
        board({ deck = { MASHR, DEFILER, SPELL } })
        assert.are.equal("Legion of the Fallen", CARD_DB[MASHR].faction, "fixture: the faction trap")
        local seen = raises_during(function()
            defeat()
        end)
        assert.is_false(has_value(seen, "convoke_fallen"))
    end)

    it("B4. the defeated unit's PRINTED rank caps it: a unique Defiler holding a copied Convoke", function()
        board()
        card_unit("bd", "player1", { -6, 1, 0 }, DEFILER, 1)
        EffectRegistry.grant_skill("bd", {
            source_id = "bd:necrophage:Convoke Fallen",
            skill_name = "Convoke Fallen",
            level = 1,
            source_type = "necrophage",
            owner = "player1",
        })
        defeat("bd")
        assert.are.equal("convoke_fallen", pending_type())
        assert.are.same({ CHAMPION, PROWLER, DAA, CORPSE }, entry_names())
    end)

    it("B5. no eligible card: no prompt, no shuffle, the defeat completes at once", function()
        board({ deck = { PROWLER, CHAMPION, SPELL } })
        local res
        local seen = raises_during(function()
            res = defeat()
        end)
        assert.is_false(has_value(seen, "convoke_fallen"))
        assert.are.equal(1, res.done)
        assert.is_nil(State.units.m)
        assert.are.same({}, shuffles)
        assert.are.same({ PROWLER, CHAMPION, SPELL }, State.players.player1.deck)
    end)

    it("B6. the enemy's defeat never asks Red; Blue's own Mashr asks Blue", function()
        board()
        card_unit("m2", "player2", { -8, 1, -8 }, MASHR, 1)
        State.players.player2.deck = { DAA }
        defeat("m2")
        assert.are.equal("convoke_fallen", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.same({ DAA }, entry_names())
    end)
end)

-- =========================================================================
describe("S77 Convoke Fallen -- decline (CF-e)", function()
    it("D1. Decline: nothing searched, no shuffle, the kit goes where a defeat sends it", function()
        board({ kit = KIT, p1_mastery = 20 })
        local res = defeat()
        assert.are.equal(0, res.done, "the defeat waits for the answer")
        assert.is_not_nil(State.units.m, "the dying unit is still in State while the prompt is up")
        State.resolve_decision("decline")
        assert.are.equal(1, res.done)
        assert.is_nil(State.units.m)
        assert.are.same({}, shuffles)
        assert.are.same({}, takes)
        assert.are.same({ CHAMPION, PROWLER, DAA, MASHR, VORENDAL, CORPSE, SPELL, DAA }, State.players.player1.deck)
        assert.are.same({ MASHR, AMULET }, State.players.player1.discard)
        -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no kit term.
        assert.are.equal(2, State.players.player2.mastery, "Mashr 2 only")
        assert.are.equal(10, State.players.player1.mastery, "section 11: the relic carrier's -10")
        assert.are.same({}, p1_units_named(DAA))
    end)

    it("D2. junk and a name not on offer are a decline", function()
        board()
        defeat()
        State.resolve_decision({ card_name = PROWLER })
        assert.are.same({}, p1_units_named(PROWLER))
        assert.are.same({}, shuffles)
        assert.are.equal(2, count_in(State.players.player1.deck, DAA))
    end)
end)

-- =========================================================================
describe("S77 Convoke Fallen -- the play (CF-c / CF-d / CF-e)", function()
    it("P1. a pick deploys the card exhausted, without echo, on the defeated unit's centre", function()
        board()
        local res = defeat("m", "e")
        State.resolve_decision({ card_name = DAA })
        assert.are.equal(1, res.done)
        assert.is_nil(State.units.m)
        local ids = p1_units_named(DAA)
        assert.are.equal(1, #ids)
        local u = State.units[ids[1]]
        assert.is_true(u.exhausted, "played exhausted")
        local x, _, z = Movement.xyz(u.position)
        assert.are.equal(0, x)
        assert.are.equal(0, z)
        assert.are.equal(7, State.players.player1.echo, "no echo spent")
        assert.are.equal(1, count_in(State.players.player1.deck, DAA), "one copy left the deck")
        assert.are.same({ MASHR }, State.players.player1.discard)
        -- the physical take came from the DECK and the deck was shuffled once
        assert.are.equal(1, #takes)
        assert.are.equal("deck", takes[1].source)
        assert.are.same({ { kind = "after_take", pk = "player1", name = DAA } }, shuffles)
        assert.is_truthy(said("[Convoke Fallen] Mashr is replaced by Dead-at-Arms"))
    end)

    it("P2. mastery is scored as for any defeat (S121: the unit only), with or without the play", function()
        board({ kit = KIT, p1_mastery = 20 })
        defeat("m", "e")
        State.resolve_decision({ card_name = DAA })
        -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no kit term.
        assert.are.equal(2, State.players.player2.mastery, "Mashr 2 only, as D1")
        -- the relic moved -- it was never dropped, so section 11 does not run
        assert.are.equal(20, State.players.player1.mastery, "no relic-carrier penalty")
    end)

    it("P3. the kit moves onto the new unit and is RE-GRANTED; nothing reaches a pile", function()
        board({ kit = KIT })
        local relic_deck_before = #(State.relic_deck or {})
        defeat()
        State.resolve_decision({ card_name = DAA })
        local nid = p1_units_named(DAA)[1]
        local u = State.units[nid]
        assert.are.same({ AMULET, AEGIS }, u.attachments)
        assert.are.equal("g_amulet", EffectRegistry.attachment_guid(u, 1))
        assert.are.equal("g_aegis", EffectRegistry.attachment_guid(u, 2))
        assert.are.equal(2, EffectRegistry.has_skill(nid, "Shield Wall"), "the relic's skill is granted")
        local base = Bridge._map_card_stats(CARD_DB[DAA]).hp
        assert.are.equal(base + 3, u.max_health, "the Amulet's Max Health 3 is granted")
        assert.are.same({ MASHR }, State.players.player1.discard, "the Amulet is not discarded")
        assert.are.equal(relic_deck_before, #(State.relic_deck or {}), "the relic is not returned")
        assert.are.same({}, State.husks or {}, "no husk")
    end)

    it("P4. the physical dock waits for the card bind, then docks each card at its live slot", function()
        defer_bind = true
        board({ kit = KIT })
        defeat()
        State.resolve_decision({ card_name = DAA })
        local nid = p1_units_named(DAA)[1]
        assert.are.same({}, docks, "nothing docks before the card is bound")
        takes[1].cb(true, "g_daa_card")
        assert.are.equal("g_daa_card", State.units[nid].card_guid)
        assert.are.same({
            { kind = "item", uid = nid, guid = "g_amulet", slot = 1 },
            { kind = "relic", uid = nid, guid = "g_aegis" },
        }, docks)
    end)

    it("P5. a synchronous bind docks at once", function()
        board({ kit = KIT })
        defeat()
        State.resolve_decision({ card_name = DAA })
        local nid = p1_units_named(DAA)[1]
        assert.are.equal(2, #docks)
        assert.are.equal(nid, docks[1].uid)
    end)

    it(
        "P6. refused kit (a Clumsy Stitched Corpse) goes where a defeat sends it; the husk is NOT on its centre",
        function()
            board({ kit = KIT, p1_mastery = 20 })
            local destroyed = {}
            Events.on("on_item_destroyed", function(p)
                table.insert(destroyed, p.item_name .. ":" .. p.reason)
            end, { source_id = "spec:s77:destroyed" })
            local relic_pos = "unset"
            local real_lose = Combat.lose_relic_on_defeat
            Combat.lose_relic_on_defeat = function(uid, unit, pos, o)
                if uid == "m" then
                    relic_pos = pos
                end
                return real_lose(uid, unit, pos, o)
            end
            local ok, err = pcall(function()
                defeat()
                State.resolve_decision({ card_name = CORPSE })
            end)
            Combat.lose_relic_on_defeat = real_lose
            assert(ok, err)
            local nid = p1_units_named(CORPSE)[1]
            assert.is_not_nil(nid, "the Corpse is deployed")
            assert.are.same({}, State.units[nid].attachments)
            assert.are.same({ MASHR, AMULET }, State.players.player1.discard)
            assert.are.same({ AMULET .. ":defeat" }, destroyed, "the item dies with the defeat (no second award)")
            -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no kit term.
            assert.are.equal(2, State.players.player2.mastery)
            assert.are.equal(10, State.players.player1.mastery, "the relic WAS lost: section 11's -10")
            assert.are.equal("table", type(relic_pos), "the husk point was handed over")
            local hx, _, hz = Movement.xyz(relic_pos)
            assert.is_true(math.abs(hx) + math.abs(hz) > 0.5, "the husk is nudged off the new unit's centre")
            assert.is_truthy(said("Aegis could not be equipped") or said("could not be equipped"))
        end
    )

    it("P7. a blocked centre: the nearest legal point within 1 inch", function()
        board()
        card_unit("b", "player2", { 1.2, 1, 0 }, RAIDER, nil, 0.75)
        assert.is_false(Movement.place_point_ok("probe", { 0, 1, 0 }, { radius = 0.75, exclude = { m = true } }))
        defeat()
        State.resolve_decision({ card_name = DAA })
        local nid = p1_units_named(DAA)[1]
        assert.is_not_nil(nid, "deployed")
        local x, _, z = Movement.xyz(State.units[nid].position)
        local d = math.sqrt(x * x + z * z)
        assert.is_true(d > 0.4 and d <= 1.0001, "off the centre, within 1 inch: " .. tostring(d))
        assert.is_true(Movement.place_point_ok("probe", { x, 1, z }, { radius = 0.75, exclude = { [nid] = true } }))
        -- no point on a smaller ring was legal
        assert.is_true(d > 0.25 + 0.0001)
    end)

    it("P8. no room within 1 inch: not deployed, the card stays in the deck, the deck is shuffled", function()
        -- a corner: Mashr (0.5" base) at (14.4, 14.4); any 0.75" base within 1"
        -- either hangs off the edge or overlaps the Raider at (13.2, 13.2).
        board({ pos = { 14.4, 1, 14.4 }, mashr_radius = 0.5, kit = KIT, p1_mastery = 20 })
        card_unit("b", "player2", { 13.2, 1, 13.2 }, RAIDER, nil, 0.75)
        local res = defeat()
        State.resolve_decision({ card_name = DAA })
        assert.are.equal(1, res.done)
        assert.are.same({}, p1_units_named(DAA))
        assert.are.equal(2, count_in(State.players.player1.deck, DAA), "it stays in the deck")
        assert.are.same({ { kind = "if_synced", pk = "player1" } }, shuffles, "the search happened: shuffle")
        assert.are.same({}, takes)
        assert.are.same({ MASHR, AMULET }, State.players.player1.discard, "the kit goes where a defeat sends it")
        assert.are.equal(10, State.players.player1.mastery, "the relic is lost normally")
        assert.is_truthy(said("there is no room for Dead-at-Arms within 1\" of Mashr's position"))
    end)

    it("P9. the chosen card left the deck before the deploy: nothing deployed, one line, a guarded shuffle", function()
        board()
        defeat()
        local cb = State.pending_decision.callback
        State.pending_decision.callback = function(c)
            -- the card leaves the deck between the pick and the deploy (the
            -- callback's done() runs the rest of the defeat synchronously)
            State.players.player1.deck = { SPELL }
            return cb(c)
        end
        State.resolve_decision({ card_name = DAA })
        assert.are.same({}, p1_units_named(DAA))
        assert.are.same({ { kind = "if_synced", pk = "player1" } }, shuffles)
        assert.is_truthy(said("Dead-at-Arms is no longer in the deck"))
    end)
end)

-- =========================================================================
describe("S77 Convoke Fallen -- CF-f: ordering, the active unit, follow-ups", function()
    it("F1. the killer's follow-up waits for the answer and sees the new unit, Mashr gone", function()
        board()
        local res = defeat("m", "e")
        assert.are.equal(0, res.done)
        State.resolve_decision({ card_name = DAA })
        assert.are.equal(1, res.done)
        assert.is_nil(res.units_at_done.m)
        local seen = false
        for _, name in pairs(res.units_at_done) do
            if name == DAA then
                seen = true
            end
        end
        assert.is_true(seen, "the deploy landed before on_complete")
    end)

    it("F2. the ACTIVE Mashr defeated: the activation is torn down, the new unit does not activate", function()
        board()
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Phases._action_activate("player1", "m")
        assert.are.equal("m", State.current_activation and State.current_activation.unit_id)
        State.pending_decision = nil -- the menu answered by an action that kills Mashr
        local res = defeat("m", "e")
        assert.are.equal("convoke_fallen", pending_type())
        State.resolve_decision({ card_name = DAA })
        assert.are.equal(1, res.done)
        assert.is_nil(State.current_activation, "the activation ended with its unit")
        local nid = p1_units_named(DAA)[1]
        assert.is_true(State.units[nid].exhausted)
    end)

    it("F3. a real attack: the killing blow raises the offer from the ordered defeat drain", function()
        board()
        State.units.e.position = { 1.6, 1, 0 }
        Engagement.update()
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        State.active_player = "player2"
        Phases._action_activate("player2", "e")
        assert.are.equal("e", State.current_activation and State.current_activation.unit_id)
        State.pending_decision = nil -- the menu answered "attack"
        Combat._die_override = 20
        Combat._die_override_persist = true
        local finished = 0
        Actions.perform_attack("e", "m", "melee", function()
            finished = finished + 1
        end)
        assert.are.equal("convoke_fallen", pending_type())
        assert.are.equal(0, finished, "the attacker's callback waits for the defeat")
        State.resolve_decision({ card_name = DAA })
        assert.is_nil(State.units.m)
        assert.are.equal(1, #p1_units_named(DAA))
        assert.are.equal(1, finished)
    end)

    it("F4. two Convoke defeats in one fire do not cross-contaminate (each payload has its own successor)", function()
        board()
        card_unit("m2", "player1", { -6, 1, -6 }, MASHR, 1)
        defeat("m")
        State.resolve_decision({ card_name = DAA })
        defeat("m2")
        State.resolve_decision({ card_name = CORPSE })
        assert.are.equal(1, #p1_units_named(DAA))
        assert.are.equal(1, #p1_units_named(CORPSE))
        local cx, _, cz = Movement.xyz(State.units[p1_units_named(CORPSE)[1]].position)
        assert.are.equal(-6, cx)
        assert.are.equal(-6, cz)
    end)
end)

-- =========================================================================
describe("S77 Convoke Fallen -- CF-a: routes that cannot pause, BOT", function()
    it("A1. the sync process_defeat arm: not offered, one line, the defeat is ordinary", function()
        board({ kit = KIT })
        local seen = raises_during(function()
            Combat.process_defeat("m", nil)
        end)
        assert.is_false(has_value(seen, "convoke_fallen"))
        assert.is_nil(State.units.m)
        assert.are.same({ MASHR, AMULET }, State.players.player1.discard)
        assert.is_truthy(said("resolves without pausing -- Convoke Fallen is not offered"))
    end)

    it("A2. Gift of Flesh's payload shape (no continuations; off process_defeat): not offered", function()
        board()
        local seen = raises_during(function()
            Events.fire("on_unit_defeated", {
                unit_id = "m",
                killer_id = nil,
                owner = "player1",
                card_name = MASHR,
                source = "gift_of_flesh",
            })
        end)
        assert.is_false(has_value(seen, "convoke_fallen"))
        assert.is_truthy(said("Convoke Fallen is not offered"))
    end)

    it("A3 (FLIPPED S92). a bot seat is asked; its decline is an ordinary defeat", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        board({ kit = KIT })
        State.bot_players = { player1 = true }
        local conts = {}
        ConvokeFallen._on_unit_defeated(
            "player1",
            { unit_id = "m", owner = "player1", continuations = conts, in_place = {} }
        )
        -- catches: the convoke bot gate back (nothing queued for a bot)
        assert.are.equal(1, #conts, "one trigger queued for the bot seat too")
        local res
        local seen = raises_during(function()
            res = defeat()
        end)
        assert.is_true(has_value(seen, "convoke_fallen"))
        assert.are.equal("convoke_fallen", State.pending_decision and State.pending_decision.type)
        State.resolve_decision("decline")
        assert.are.equal(1, res.done)
        assert.are.same({ MASHR, AMULET }, State.players.player1.discard)
        assert.are.same({}, shuffles)
    end)

    it("A3u (undriven). a bot seat is never asked: no prompt, no trigger queued, an ordinary defeat", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board({ kit = KIT })
        State.bot_players = { player1 = true }
        local conts = {}
        ConvokeFallen._on_unit_defeated(
            "player1",
            { unit_id = "m", owner = "player1", continuations = conts, in_place = {} }
        )
        assert.are.same({}, conts, "nothing queued for a bot (no order prompt can name it)")
        local res
        local seen = raises_during(function()
            res = defeat()
        end)
        assert.is_false(has_value(seen, "convoke_fallen"))
        assert.are.equal(1, res.done)
        assert.are.same({ MASHR, AMULET }, State.players.player1.discard)
        assert.are.same({}, shuffles)
    end)

    it("A4. the bearer with no eligible card queues nothing (S66 m9: no order prompt names a no-op)", function()
        board({ deck = { SPELL } })
        local conts = {}
        ConvokeFallen._on_unit_defeated(
            "player1",
            { unit_id = "m", owner = "player1", continuations = conts, in_place = {} }
        )
        assert.are.same({}, conts)
    end)
end)

-- =========================================================================
describe("S77 Convoke Fallen -- RELOAD (Flow class B)", function()
    local store

    local function deep(v)
        if type(v) ~= "table" then
            return v
        end
        local out = {}
        for k, x in pairs(v) do
            out[k] = deep(x)
        end
        return out
    end

    before_each(function()
        store = {}
        local n = 0
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S77JSON#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            local v = store[s]
            if v == nil then
                return nil
            end
            return deep(v)
        end
    end)

    local function round_trip()
        local saved = onSave()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State._on_pending_decision = nil
        State.init()
        onLoad(saved)
        State._on_pending_decision = nil
        return saved
    end

    it("L1. a reload AT the prompt: nothing searched or moved, the defeat settles, one notice", function()
        board({ kit = KIT })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        defeat("m", "e")
        assert.are.equal("convoke_fallen", pending_type())
        round_trip()
        assert.is_nil(State.units.m, "the started defeat is finished by the reload sweep")
        assert.are.same({}, p1_units_named(DAA))
        assert.are.equal(2, count_in(State.players.player1.deck, DAA), "the deck is untouched")
        assert.are.same({ MASHR, AMULET }, State.players.player1.discard)
        assert.is_true(pending_type() ~= "convoke_fallen", "the offer is not re-raised")
        assert.is_truthy(said("Reloaded: Red's Convoke Fallen search was abandoned."))
    end)
end)

-- =========================================================================
describe("S77 Convoke Fallen -- the HUD prompt", function()
    local texts, actives, saved_set

    before_each(function()
        texts, actives = {}, {}
        saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            elseif attr == "active" then
                actives[id] = val
            end
        end
    end)

    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    local function real_decision()
        board()
        defeat()
        assert.are.equal("convoke_fallen", pending_type())
        return State.pending_decision
    end

    it(
        "U1. the real raise renders: the title names the skill and the unit, Decline on btn1, one slot per card",
        function()
            local d = real_decision()
            assert.is_true(UI_Decision.show(d))
            local t = texts.enginePromptText or ""
            assert.is_truthy(t:find("CONVOKE FALLEN", 1, true), t)
            assert.is_truthy(t:find(MASHR, 1, true), t)
            assert.is_nil(t:find("Red", 1, true), "the badge names the seat, never the sentence: " .. t)
            assert.is_nil(t:find("player1", 1, true), t)
            assert.are.equal("Decline", texts.enginePromptBtn1)
            assert.are.equal("false", actives.enginePromptBtn2, "one button only")
            assert.is_truthy((texts.engineSwiftReactionBtn1 or ""):find(DAA, 1, true))
            assert.is_truthy((texts.engineSwiftReactionBtn2 or ""):find(CORPSE, 1, true))
        end
    )

    it("U2. btn1 resolves exactly 'decline'", function()
        local d = real_decision()
        local resolved = nil
        local cb = d.callback
        d.callback = function(c)
            resolved = c
            return cb(c)
        end
        UI_Decision.show(d)
        onDecisionBtn1({ color = "Red" })
        assert.are.equal("decline", resolved)
        assert.are.same({}, p1_units_named(DAA))
    end)

    it("U3. a slot click plays that card", function()
        local d = real_decision()
        UI_Decision.show(d)
        onSwiftReactionBtn2Click()
        assert.are.equal(1, #p1_units_named(CORPSE))
    end)

    it("U4. renders from an empty context (the in-TTS render sweep)", function()
        assert.is_true(UI_Decision.show({ type = "convoke_fallen", player_key = "player1", context = {} }))
        assert.is_truthy((texts.enginePromptText or ""):find("CONVOKE FALLEN", 1, true))
        assert.are.equal("Decline", texts.enginePromptBtn1)
    end)
end)
