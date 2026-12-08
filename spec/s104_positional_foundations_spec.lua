-- S104 (phase 3L step 1): the positional-play FOUNDATIONS -- pure reads on
-- Bot._PP that later steps (do not go alone, roles in play, the round as a
-- plan, deployment) will call. NOTHING calls them yet: no answer list moves.
--
--   R. roles     PP.card_roles(card) ports docs/reference/unit_roles.md's
--                derivation (roles.lua) exactly; PP.roles(uid) reads the SAME
--                rules off the unit on the board (effective stats, live
--                skills incl. attachments; a relic makes a king, a relic's
--                Range a shooter).
--   G. reach     PP.reach(uid): the engine's own bounds (charge door rim <=
--                2 x effective SPD, move + Config.MELEE_RANGE / REACH_RANGE,
--                SPD + effective RNG), Boosting through effective SPD, Dash's
--                free move, stationary = no melee move.
--   T. threats   PP.threats(pk, point, radius, opts): who can hit a base at
--                `point` this round (unactivated) and next, each with the
--                expected damage of its best line from the Hard value model
--                (the attack profile), both sides of every boundary by 0.2".
--   S. support   PP.support: own attackers, aura carriers, bodyguards.
--   E. exposure  PP.exposure / PP.alone.
--   C. cache     PP.snapshot lives in H.memo: one decision, never a tick.
--   B. boards    three regressions from docs/progress/phase_3l_games.md.
--
-- Every unit is a REAL CARD_DB row (stats through Bridge._map_card_stats,
-- printed skills registered by EffectRegistry.register_unit_skills, items
-- through EffectRegistry.equip_attachment). PP_REPORT=1 prints the measured
-- numbers (cost per call, the regression readings).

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

local PRISTINE_EVENTS = Events.snapshot()
local PP = Bot._PP
local H = Bot._H
local REPORT = os.getenv("PP_REPORT") ~= nil

local function report(...)
    if REPORT then
        print("PP_REPORT " .. string.format(...))
    end
end

local R = 0.75 -- every fixture base: the engine's fallback radius, explicit

local function card_unit(id, owner, card_name, x, z, opts)
    opts = opts or {}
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
        position = { x, 1, z },
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = opts.health or stats.hp,
        exhausted = opts.exhausted or false,
        base_radius = opts.radius or R,
    })
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    for _, att in ipairs(opts.attachments or {}) do
        local ok, why = EffectRegistry.equip_attachment(id, att)
        assert(ok, "fixture: cannot equip " .. att .. ": " .. tostring(why))
    end
    return id
end

---A tall rectangle (the s100 route fixture's door: a real region polygon).
local function rock(guid, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local fp = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = "PP Rock " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = fp,
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

---A square Boosting piece with no regions (the s100 hazard fixture's door).
local function boosting(guid, cx, cz, half)
    Terrain.register_terrain({
        guid = guid,
        card_name = "PP Boost " .. guid,
        position = { cx, 0, cz },
        radius = half,
        regions = {},
        skills = { { name = "Boosting", level = 1 } },
    })
end

local function set_of(list)
    local s = {}
    for _, v in ipairs(list) do
        s[v] = true
    end
    return s
end

---The tag NAMES of a role set (aura / hostile_aura carry their radius).
local function names(tags)
    local out = {}
    for k, v in pairs(tags or {}) do
        if v then
            out[k] = true
        end
    end
    return out
end

local function entry(list, uid)
    for _, e in ipairs(list or {}) do
        if e.uid == uid then
            return e
        end
    end
    return nil
end

local function pt(x, z)
    return { x, 1, z }
end

before_each(function()
    _tts_mock.snapshot()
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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    State.current_phase = "action"
    State.round = 3
    State.players.player1.mastery = 10
    State.players.player2.mastery = 10
    H.reset()
end)

after_each(function()
    H.reset()
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- ===========================================================================
-- R. roles
-- ===========================================================================

describe("S104 R: PP.card_roles ports unit_roles.md's derivation", function()
    -- Expected sets: docs/reference/unit_roles.md section 7 (roles.lua table),
    -- at least two cards from each of the ten shipped decks.
    local EXPECT = {
        -- sigrith
        ["Knight of Astaris"] = { "front", "bodyguard", "aura" },
        ["Warfront Commander"] = { "aura", "commander" },
        ["Citadel Crossbowman"] = { "shooter" },
        ["Valcarist Priest"] = { "shooter_short", "healer", "economy" },
        ["Armored Revenant"] = { "front", "finisher" },
        ["Sigrith Andravos"] = { "king", "front", "striker", "brawler", "aura", "healer" },
        -- auric
        ["Primal Totem"] = { "stationary", "non_combatant", "aura", "economy", "anchor", "cannot_claim" },
        ["Twinblades Skirmisher"] = { "mobile", "glass_cannon", "brawler", "finisher", "claimer" },
        ["Astaris Battlemaster"] = { "front", "striker", "brawler" },
        -- thundersteps
        ["Tarok Beast"] = { "mobile", "swarm", "cannot_claim", "flanker", "screen" },
        ["Bloodfrenzy Berserker"] = { "mobile", "front", "striker" },
        ["Thundersteps"] = { "king", "front", "striker", "finisher" },
        ["Farsight Ambusher"] = { "shooter_long", "early" },
        ["Cabra Mauler"] = { "controller" },
        -- ingor
        ["Cursehost Boar"] = { "mobile", "tarpit", "death_effect", "cannot_claim", "flanker", "screen" },
        ["Spirit Shaman"] = { "shooter_short", "healer", "commander" },
        ["Boneclaw Raider"] = { "mobile", "flanker", "claimer" },
        -- vorendal
        ["Deadeye Archer"] = { "shooter", "hold" },
        ["Stitched Corpse"] = { "slow", "swarm", "cannot_claim", "screen" },
        ["Duskwood Prowler"] = { "mobile", "glass_cannon", "early" },
        -- morrida
        ["Countess Morrida Umberland"] = { "king", "shooter", "hostile_aura", "summoner" },
        ["Umberland Shade"] = { "mobile", "flanker", "claimer", "screen" },
        ["Fleshripper"] = { "front", "striker", "death_effect", "cannot_claim" },
        -- polinore
        ["Spellbound Gargoyle"] = { "mobile", "flanker", "claimer", "screen" },
        ["Momentum Weaver"] = { "shooter_long", "controller" },
        ["Spellbound Bahig'udjin"] = { "bodyguard", "screen" },
        -- londriel
        ["Gateway Guardian"] = { "front", "bodyguard", "striker" },
        ["Warden's Lancer"] = { "mobile", "caster", "flanker", "claimer" },
        -- griza
        ["Brighthold Custodian"] = { "bodyguard", "hold" },
        ["Revalis Penitent"] = { "slow", "non_combatant", "aura", "hostile_aura", "healer", "compelled" },
        ["Epher, the Setting Sun"] = { "slow", "front", "striker", "brawler" },
        -- liena
        ["Arcane Sentinel"] = { "stationary", "shooter_long", "hold", "cannot_claim", "anchor" },
        ["Kar-Mamok"] = { "king", "front", "striker", "caster", "hold" },
        ["Paxos Gorehorn"] = { "mobile", "compelled", "flanker", "screen" },
        ["Reckless Researcher"] = { "controller" },
    }
    for card, tags in pairs(EXPECT) do
        it(card .. " reads exactly " .. table.concat(tags, ", "), function()
            assert.are.same(set_of(tags), names(PP.card_roles(card)))
        end)
    end

    it("the owner's reference cases", function()
        local k = PP.card_roles("Knight of Astaris")
        assert.is_truthy(k.bodyguard and k.front)
        local c = PP.card_roles("Warfront Commander")
        assert.is_truthy(c.aura and c.commander)
        local t = PP.card_roles("Primal Totem")
        assert.is_truthy(t.stationary and t.anchor and t.economy and t.aura and t.cannot_claim and t.non_combatant)
        local p = PP.card_roles("Valcarist Priest")
        assert.is_truthy(p.healer and p.economy)
        assert.is_nil(p.shooter) -- RNG 6 is support range: shooter_short, never "shooter"
        local s = PP.card_roles("Arcane Sentinel")
        assert.is_truthy(s.stationary and s.shooter_long and s.hold)
        local b = PP.card_roles("Tarok Beast")
        assert.is_truthy(b.mobile and b.swarm and b.cannot_claim)
    end)

    it("an aura tag carries its radius: Shield Wall 1, the 6-inch auras 6", function()
        assert.are.equal(1, PP.card_roles("Knight of Astaris").aura)
        assert.are.equal(1, PP.card_roles("Truestone Exemplar").aura)
        assert.are.equal(6, PP.card_roles("Warfront Commander").aura)
        assert.are.equal(6, PP.card_roles("Primal Totem").aura)
        assert.are.equal(6, PP.card_roles("Sigrith Andravos").aura)
        assert.are.equal(6, PP.card_roles("Revalis Penitent").hostile_aura)
        assert.are.equal(6, PP.card_roles("Countess Morrida Umberland").hostile_aura)
    end)

    it("an unknown card and a non-unit card read nil", function()
        assert.is_nil(PP.card_roles("No Such Card"))
        assert.is_nil(PP.card_roles("Trapjaw Chain"))
    end)

    it("completeness: every unit / Seeker card is classified and holds a job tag", function()
        local n, missing, unclassified = 0, {}, {}
        for name, c in pairs(CARD_DB) do
            if c.card_type == "unit" or c.card_type == "seeker" then
                n = n + 1
                for _, s in ipairs(PP.unclassified(name)) do
                    table.insert(unclassified, name .. ": " .. s)
                end
                if not PP.has_job(PP.card_roles(name)) then
                    table.insert(missing, name)
                end
            end
        end
        table.sort(unclassified)
        table.sort(missing)
        assert.are.same({}, unclassified)
        assert.are.same({}, missing)
        assert.is_true(n >= 76, "fixture drift: " .. n .. " unit / Seeker cards")
    end)

    it("the tag counts over all cards match roles.lua's TAG COUNTS", function()
        local count = {}
        for name, c in pairs(CARD_DB) do
            if c.card_type == "unit" or c.card_type == "seeker" then
                for tg in pairs(names(PP.card_roles(name))) do
                    count[tg] = (count[tg] or 0) + 1
                end
            end
        end
        assert.are.same({
            anchor = 2,
            aura = 7,
            bodyguard = 7,
            -- S200: + Anga Ravager (Rend), + Knight of the Takras (Stance); S201: + Nar'Tak (Rushdown);
            -- S202: + Anga Pummeler (Tremor); S205: + Helena, Bane of the Striga (Demand Spell);
            -- S212: + Abyssal Hybrid (Invigorated)
            brawler = 14,
            cannot_claim = 9, -- S203: + Hunter's Scenthound (Clumsy)
            caster = 12, -- S204: + Ka'Raa, Eyes of Avakra (Syphon); S214: + Alekia (Arcane Precision)
            claimer = 7, -- S200: + Knight of the Takras
            commander = 6, -- S216: + Mad Jonru, Chimer Fleshgrafter (Graft)
            compelled = 4,
            controller = 4,
            death_effect = 4,
            early = 3,
            economy = 3,
            -- S214: + Alekia (Transmuter); S215: + Epitaph Librarian (Reclaim Spell); S216: + Chimer Fleshgrafter
            -- (Essence Binder)
            finisher = 15,
            flanker = 11, -- S200: + Anga Ravager; S203: + Hunter's Scenthound
            -- S201: + Nar'Tak Bluebane (its stats); S205: + Helena (its stats); S212: + Preserved Atrocity (its stats);
            -- S216: + Mad Jonru (its stats)
            front = 27,
            glass_cannon = 5, -- S214: + Experiment 2, Alekia (its stats)
            healer = 4,
            hold = 9, -- S206: + Striga Hunter (Spellbreaker)
            hostile_aura = 6,
            king = 12, -- S201: + Nar'Tak Bluebane (a Seeker); S216: + Mad Jonru
            -- S200: + Anga Ravager (SPD 8); S201: + Nar'Tak Bluebane (SPD 8, Nimble);
            -- S203: + Hunter's Scenthound (SPD 8); S214: + Experiment 2, Alekia (Flying)
            mobile = 24,
            non_combatant = 3,
            -- S203: + Hunter's Scenthound; S212: + Corpseleech (2 echo); S213: + Jonru's Collector (Echoing)
            screen = 17,
            -- S204: + Ka'Raa, Eyes of Avakra (its stats); S206: + Striga Hunter (Deadly Shot); S215: + the Librarian
            shooter = 9,
            shooter_long = 9, -- S214: + Experiment 2, Alekia (RNG 10)
            shooter_short = 7,
            slow = 5, -- S215: + Epitaph Librarian (SPD 4)
            stationary = 2,
            -- S200: + Anga Ravager; S201: + Nar'Tak Bluebane; S205: + Helena; S212: + Preserved Atrocity;
            -- S216: + Mad Jonru
            striker = 25,
            summoner = 5, -- S216: + Mad Jonru (Necrophage)
            swarm = 3,
            tarpit = 5, -- S212: + Corpseleech (Mind Drain)
        }, count)
    end)
end)

describe("S104 R: PP.roles reads the unit on the board", function()
    it("a plain unit on the board reads its card's tags", function()
        card_unit("k", "player1", "Knight of Astaris", 0, 0)
        assert.are.same(names(PP.card_roles("Knight of Astaris")), names(PP.roles("k")))
        card_unit("tot", "player1", "Primal Totem", 5, 0)
        assert.are.same(names(PP.card_roles("Primal Totem")), names(PP.roles("tot")))
        card_unit("sen", "player1", "Arcane Sentinel", 10, 0)
        assert.are.same(names(PP.card_roles("Arcane Sentinel")), names(PP.roles("sen")))
    end)

    it("a Seeker is a king; a relic carrier is a king", function()
        card_unit("sig", "player1", "Sigrith Andravos", 0, 0)
        assert.is_true(PP.roles("sig").king)
        card_unit("rev", "player1", "Armored Revenant", 5, 0)
        assert.is_nil(PP.roles("rev").king)
        card_unit("rev2", "player1", "Armored Revenant", 10, 0, { attachments = { "Boots of Celerity" } })
        assert.is_true(PP.roles("rev2").king)
    end)

    it("a melee unit holding an RNG relic reads as a shooter (effective RNG)", function()
        card_unit("trap", "player1", "Armored Revenant", 0, 0, { attachments = { "Trapjaw Chain" } })
        local t = PP.roles("trap")
        assert.is_true(t.shooter_short) -- Range 6 on a printed 0: RNG 6
        assert.is_true(t.controller) -- the relic's Pull 6
        assert.is_true(t.king) -- and it is a relic
        assert.is_nil(t.front) -- melee = RNG < 6: it is no longer a melee body
        card_unit("tem", "player1", "Bloodfrenzy Berserker", 5, 0, { attachments = { "Tempest Scepter" } })
        assert.is_true(PP.roles("tem").shooter_short)
        assert.is_nil(PP.card_roles("Bloodfrenzy Berserker").shooter_short)
    end)

    it("a null RNG can never gain range (Combat.printed_stat_is_null)", function()
        card_unit("gore", "player1", "Paxos Gorehorn", 0, 0, { attachments = { "Trapjaw Chain" } })
        local t = PP.roles("gore")
        assert.is_nil(t.shooter_short)
        assert.is_true(t.king)
    end)

    it("a missing unit reads an empty set", function()
        assert.are.same({}, PP.roles("nobody"))
    end)
end)

-- ===========================================================================
-- G. reach
-- ===========================================================================

describe("S104 G: PP.reach", function()
    -- S129 amendment (engine S128): the charge reach is 2 x SPD + the unit's
    -- melee reach -- July 2026 rulebook p22 CHARGE step 2: "... and is able to
    -- get in melee reach with 2x [SPD]." (was 2 x SPD: every melee_charge
    -- below grew by the unit's melee reach).
    it("a melee unit: charge 2 x SPD + 1, walk SPD + 1, no shot", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0) -- SPD 6, RNG 0
        local r = PP.reach("m")
        assert.are.equal(13, r.melee_charge)
        assert.are.equal(7, r.melee_walk)
        assert.are.equal(1, r.melee)
        assert.are.equal(0, r.shot)
        assert.are.equal(0, r.stand_shot)
        assert.is_true(r.can_act)
    end)

    it("a shooter: shot SPD + RNG, stand_shot RNG; it can still charge", function()
        card_unit("x", "player1", "Citadel Crossbowman", 0, 0) -- SPD 6, RNG 8
        local r = PP.reach("x")
        assert.are.equal(14, r.shot)
        assert.are.equal(8, r.stand_shot)
        assert.are.equal(13, r.melee_charge)
    end)

    it("Ranged Only: no melee reach at all", function()
        card_unit("d", "player1", "Deadeye Archer", 0, 0)
        local r = PP.reach("d")
        assert.are.equal(0, r.melee_charge)
        assert.are.equal(0, r.melee_walk)
        assert.are.equal(0, r.melee)
        assert.are.equal(14, r.shot)
    end)

    it("a stationary unit: melee reaches 0, its shot is RNG", function()
        card_unit("s", "player1", "Arcane Sentinel", 0, 0)
        local r = PP.reach("s")
        assert.are.equal(0, r.melee_charge)
        assert.are.equal(0, r.melee_walk)
        assert.are.equal(10, r.shot)
        assert.are.equal(10, r.stand_shot)
    end)

    it("Reach: walk SPD + Config.REACH_RANGE", function()
        card_unit("e", "player1", "Epher, the Setting Sun", 0, 0) -- SPD 4, Reach 3
        local r = PP.reach("e")
        assert.are.equal(3, r.melee)
        assert.are.equal(7, r.melee_walk)
        assert.are.equal(11, r.melee_charge) -- 2 x 4 + Reach 3
    end)

    it("Dash: the free move adds SPD to every moving reach", function()
        card_unit("b", "player1", "Boneclaw Raider", 0, 0) -- SPD 6, Dash
        local r = PP.reach("b")
        assert.are.equal(6, r.free_move)
        assert.are.equal(19, r.melee_charge)
        assert.are.equal(13, r.melee_walk)
    end)

    it("Boosting: a unit on the piece reaches with its effective SPD (+2)", function()
        boosting("boost", 0, 0, 3)
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        card_unit("m2", "player1", "Cabra Mauler", 10, 10)
        assert.are.equal(17, PP.reach("m").melee_charge)
        assert.are.equal(13, PP.reach("m2").melee_charge)
    end)

    it("an exhausted unit cannot act; its reach is still reported (next round)", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0, { exhausted = true })
        local r = PP.reach("m")
        assert.is_false(r.can_act)
        assert.are.equal(13, r.melee_charge)
    end)
end)

-- ===========================================================================
-- T. threats
-- ===========================================================================

describe("S104 T: PP.threats", function()
    -- Enemy at the origin, the point on +x: rim = cx - 2R.
    local function at_rim(rim)
        return pt(rim + 2 * R, 0)
    end

    before_each(function()
        card_unit("me", "player2", "Knight of Astaris", 30, 30)
    end)

    -- S129 amendment: the charge threat is 2 x SPD + melee reach (13 for the
    -- Mauler; RB p22 CHARGE step 2). Was "in at 11.8, out at 12.2".
    it("a charge: in at 12.8, out at 13.2", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        local t = PP.threats("player2", at_rim(12.8), R, { defender_uid = "me" })
        local e = entry(t.now, "m")
        assert.is_not_nil(e)
        assert.are.equal("charge", e.kind)
        assert.is_not_nil(entry(t.next, "m"))
        t = PP.threats("player2", at_rim(13.2), R, { defender_uid = "me" })
        assert.is_nil(entry(t.now, "m"))
        assert.is_nil(entry(t.next, "m"))
        assert.are.equal(0, t.sum_now)
    end)

    it("the charge's expected damage IS the Hard attack profile's (charging)", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        local t = PP.threats("player2", at_rim(11.8), R, { defender_uid = "me" })
        Bot.eval_reset()
        local prof = Bot.attack_profile("m", "me", "melee", nil, { charging = true })
        assert.is_true(math.abs(entry(t.now, "m").expected - prof.e_dealt) < 1e-9)
        assert.is_true(math.abs(t.sum_now - prof.e_dealt) < 1e-9)
    end)

    it("walk (move + attack) inside SPD + 1: in at 6.8, a charge at 7.2", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        local t = PP.threats("player2", at_rim(6.8), R, { defender_uid = "me" })
        assert.are.equal("walk", entry(t.now, "m").kind)
        t = PP.threats("player2", at_rim(7.2), R, { defender_uid = "me" })
        assert.are.equal("charge", entry(t.now, "m").kind)
    end)

    it("in contact (0.8): two attacks, more than one", function()
        card_unit("m", "player1", "Armored Revenant", 0, 0) -- no attack skill: plain x2
        local near = PP.threats("player2", at_rim(0.8), R, { defender_uid = "me" })
        local far = PP.threats("player2", at_rim(1.2), R, { defender_uid = "me" })
        local en, ef = entry(near.now, "m"), entry(far.now, "m")
        assert.are.equal(2, en.attacks)
        assert.are.equal(1, ef.attacks)
        assert.is_true(en.expected > ef.expected)
    end)

    it("an activated (exhausted) enemy threatens next round only", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0, { exhausted = true })
        local t = PP.threats("player2", at_rim(5), R, { defender_uid = "me" })
        assert.is_nil(entry(t.now, "m"))
        assert.is_not_nil(entry(t.next, "m"))
        assert.are.equal(0, t.sum_now)
        assert.is_true(t.sum_next > 0)
    end)

    it("own units never threaten", function()
        card_unit("ally", "player2", "Cabra Mauler", 0, 0)
        local t = PP.threats("player2", at_rim(5), R, { defender_uid = "me" })
        assert.is_nil(entry(t.now, "ally"))
        assert.is_nil(entry(t.next, "ally"))
    end)

    it("a stationary enemy: no melee move, a shot to RNG (9.8 in, 10.2 out)", function()
        card_unit("s", "player1", "Arcane Sentinel", 0, 0)
        local t = PP.threats("player2", at_rim(9.8), R, { defender_uid = "me" })
        assert.are.equal("shot", entry(t.now, "s").kind)
        t = PP.threats("player2", at_rim(10.2), R, { defender_uid = "me" })
        assert.is_nil(entry(t.now, "s"))
        -- in melee contact it still swings (no move needed)
        t = PP.threats("player2", at_rim(0.8), R, { defender_uid = "me" })
        assert.is_not_nil(entry(t.now, "s"))
    end)

    it("a shooter: move + shot to SPD + RNG (13.8 in, 14.2 out), the shot beats its charge", function()
        card_unit("x", "player1", "Citadel Crossbowman", 0, 0)
        local t = PP.threats("player2", at_rim(13.8), R, { defender_uid = "me" })
        assert.are.equal("shot", entry(t.now, "x").kind)
        t = PP.threats("player2", at_rim(14.2), R, { defender_uid = "me" })
        assert.is_nil(entry(t.now, "x"))
        t = PP.threats("player2", at_rim(11.8), R, { defender_uid = "me" })
        assert.are.equal("shot", entry(t.now, "x").kind) -- Ranged Expert 2 shot > its 3/1 charge
    end)

    it("Reload: one shot from where it stands, never two", function()
        card_unit("x", "player1", "Citadel Crossbowman", 0, 0)
        local t = PP.threats("player2", at_rim(5), R, { defender_uid = "me" })
        assert.are.equal(1, entry(t.now, "x").attacks)
        card_unit("d", "player1", "Deadeye Archer", 0, 3)
        t = PP.threats("player2", pt(0, 3 + 5 + 2 * R), R, { defender_uid = "me" })
        assert.are.equal(2, entry(t.now, "d").attacks) -- no Reload: two shots standing
    end)

    it("a tall wall blocks a stationary shooter's shot; without it the shot is on", function()
        card_unit("s", "player1", "Arcane Sentinel", 0, 0)
        local p = at_rim(5)
        assert.is_not_nil(entry(PP.threats("player2", p, R, { defender_uid = "me" }).now, "s"))
        rock("wall", 2.5, -3, 3.5, 3)
        H.reset()
        assert.is_nil(entry(PP.threats("player2", p, R, { defender_uid = "me" }).now, "s"))
    end)

    -- S129 amendment: + the melee reach (RB p22 CHARGE step 2); was 15.8 / 16.2.
    it("Boosting: the piece's +2 SPD reaches 16.8, not 17.2; off the piece 16.8 is out", function()
        boosting("boost", 0, 0, 3)
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        assert.is_not_nil(entry(PP.threats("player2", at_rim(16.8), R, { defender_uid = "me" }).now, "m"))
        assert.is_nil(entry(PP.threats("player2", at_rim(17.2), R, { defender_uid = "me" }).now, "m"))
        card_unit("m2", "player1", "Cabra Mauler", 0, 40)
        assert.is_nil(entry(PP.threats("player2", pt(16.8 + 2 * R, 40), R, { defender_uid = "me" }).now, "m2"))
    end)

    it("the target radius counts: a bigger base is reached from farther", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        -- S129 amendment: the charge reach is 13 (RB p22 CHARGE step 2); was 12.2 / 11.8.
        local p = pt(13.2 + 2 * R, 0) -- rim 13.2 for a 0.75 base, 12.8 for a 1.15 base
        assert.is_nil(entry(PP.threats("player2", p, R, { defender_uid = "me" }).now, "m"))
        assert.is_not_nil(entry(PP.threats("player2", p, 1.15, { defender_uid = "me" }).now, "m"))
    end)

    it("a hypothetical defender (opts.def / opts.hp) is scored with no unit at the point", function()
        card_unit("m", "player1", "Armored Revenant", 0, 0)
        local soft = PP.threats("player2", at_rim(0.8), R, { def = 8, hp = 20 })
        local hard = PP.threats("player2", at_rim(0.8), R, { def = 18, hp = 20 })
        assert.is_true(entry(soft.now, "m").expected > entry(hard.now, "m").expected)
        local one = PP.threats("player2", at_rim(0.8), R, { def = 12, hp = 1 })
        assert.is_true(math.abs(entry(one.now, "m").expected - 1) < 1e-9) -- every class kills a 1-hp body
        assert.is_true(math.abs(entry(one.now, "m").p_kill - 1) < 1e-9)
    end)

    it("opts.hp caps the expected damage on a real defender", function()
        card_unit("m", "player1", "Armored Revenant", 0, 0)
        local t = PP.threats("player2", at_rim(0.8), R, { defender_uid = "me", hp = 1 })
        assert.is_true(math.abs(entry(t.now, "m").p_kill - 1) < 1e-9)
    end)

    it("is a pure read: no unit, flag or AP changes and the Hard profile cap is untouched", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        card_unit("x", "player1", "Citadel Crossbowman", 0, 4)
        local before = { m = State.units.m.exhausted, pos = State.units.m.position[1], hp = State.units.me.health }
        Bot.eval_reset()
        PP.threats("player2", at_rim(4), R, { defender_uid = "me" })
        assert.are.equal(0, Bot._last_eval.profiles)
        assert.are.equal(before.m, State.units.m.exhausted)
        assert.are.equal(before.pos, State.units.m.position[1])
        assert.are.equal(before.hp, State.units.me.health)
    end)
end)

-- ===========================================================================
-- S. support
-- ===========================================================================

describe("S104 S: PP.support", function()
    local function at_rim(rim)
        return pt(rim + 2 * R, 0)
    end

    before_each(function()
        card_unit("foe", "player1", "Cabra Mauler", 40, 40)
    end)

    it("an unactivated own attacker supports now and next; exhausted, next only", function()
        card_unit("a", "player2", "Cabra Mauler", 0, 0)
        card_unit("b", "player2", "Cabra Mauler", 0, 5, { exhausted = true })
        -- S129 amendment: own charges reach 2 x SPD + melee reach = 13 (RB
        -- p22 CHARGE step 2); was 11.8 in / 12.2 out.
        local s = PP.support("player2", at_rim(12.8), R, { enemy_uid = "foe" })
        assert.is_not_nil(entry(s.now, "a"))
        assert.is_nil(entry(s.now, "b"))
        assert.is_true(entry(s.now, "a").expected > 0)
        local s2 = PP.support("player2", pt(12.8 + 2 * R, 5), R, { enemy_uid = "foe" })
        assert.is_not_nil(entry(s2.next, "b"))
        local far = PP.support("player2", at_rim(13.2), R, {})
        assert.is_nil(entry(far.now, "a"))
    end)

    it("exclude_uid and enemy units never support", function()
        card_unit("a", "player2", "Cabra Mauler", 0, 0)
        local s = PP.support("player2", at_rim(3), R, { exclude_uid = "a" })
        assert.is_nil(entry(s.now, "a"))
        assert.is_nil(entry(s.now, "foe"))
    end)

    it("aura carriers cover the point within their radius (5.8 in, 6.2 out)", function()
        card_unit("cmd", "player2", "Warfront Commander", 0, 0)
        local s = PP.support("player2", at_rim(5.8), R, {})
        assert.is_not_nil(entry(s.auras, "cmd"))
        assert.are.equal(6, entry(s.auras, "cmd").radius)
        assert.is_nil(entry(PP.support("player2", at_rim(6.2), R, {}).auras, "cmd"))
    end)

    it("a bodyguard covers the point only nearby (0.8 in, 1.2 out); Shield Wall is a 1-inch aura", function()
        card_unit("kn", "player2", "Knight of Astaris", 0, 0)
        local s = PP.support("player2", at_rim(0.8), R, {})
        assert.is_not_nil(entry(s.bodyguards, "kn"))
        assert.is_not_nil(entry(s.auras, "kn"))
        local s2 = PP.support("player2", at_rim(1.2), R, {})
        assert.is_nil(entry(s2.bodyguards, "kn"))
        assert.is_nil(entry(s2.auras, "kn"))
    end)
end)

-- ===========================================================================
-- E. exposure / alone
-- ===========================================================================

describe("S104 E: PP.exposure and PP.alone", function()
    it("survive_now is the convolution of every unactivated threat's best line", function()
        card_unit("me", "player2", "Citadel Crossbowman", 20, 0)
        card_unit("rev", "player1", "Armored Revenant", 0, 0) -- plain x2 in contact
        local p = pt(0.8 + 2 * R, 0)
        local x = PP.exposure("me", p)
        Bot.eval_reset()
        local pk2 = Bot.attacks_p_kill("rev", "me", "melee", 2)
        assert.is_true(math.abs(x.survive_now - (1 - pk2)) < 1e-9)
        assert.is_true(x.danger_now > 0)
        assert.are.equal(Bot.kill_value("me", "player1"), x.value_at_risk)
        assert.is_true(math.abs(x.expected_loss - x.value_at_risk * (1 - x.survive_now)) < 1e-9)
    end)

    it("two unactivated enemies in reach, no support: alone", function()
        card_unit("me", "player2", "Citadel Crossbowman", 20, 0)
        card_unit("m1", "player1", "Cabra Mauler", 0, 0)
        card_unit("m2", "player1", "Cabra Mauler", 0, 3)
        local p = pt(6, 0)
        assert.is_true((PP.alone("me", p)))
    end)

    it("an unactivated own attacker in reach of the point: not alone; exhausted: alone again", function()
        card_unit("me", "player2", "Citadel Crossbowman", 20, 0)
        card_unit("m1", "player1", "Cabra Mauler", 0, 0)
        card_unit("m2", "player1", "Cabra Mauler", 0, 3)
        card_unit("pal", "player2", "Armored Revenant", 12, 0)
        local p = pt(6, 0)
        assert.is_false((PP.alone("me", p)))
        State.units.pal.exhausted = true
        H.reset()
        assert.is_true((PP.alone("me", p)))
    end)

    it("one non-lethal threat: not alone; the same threat lethal: alone", function()
        card_unit("me", "player2", "Armored Revenant", 20, 0)
        card_unit("m1", "player1", "Cabra Mauler", 0, 0)
        local p = pt(6, 0)
        assert.is_false((PP.alone("me", p)))
        State.units.me.health = 1
        H.reset()
        assert.is_true((PP.alone("me", p)))
    end)

    it("activated enemies do not make a point lonely this round", function()
        card_unit("me", "player2", "Citadel Crossbowman", 20, 0)
        card_unit("m1", "player1", "Cabra Mauler", 0, 0, { exhausted = true })
        card_unit("m2", "player1", "Cabra Mauler", 0, 3, { exhausted = true })
        local alone, d = PP.alone("me", pt(6, 0))
        assert.is_false(alone)
        assert.are.equal(0, d.danger_now)
        assert.is_true(d.danger_next > 0)
    end)

    it("the unit's own position is not support for itself", function()
        card_unit("me", "player2", "Cabra Mauler", 6, 0)
        card_unit("m1", "player1", "Cabra Mauler", 0, 0)
        card_unit("m2", "player1", "Cabra Mauler", 0, 3)
        assert.is_true((PP.alone("me", pt(6, 0))))
    end)
end)

-- ===========================================================================
-- C. the snapshot
-- ===========================================================================

describe("S104 C: PP.snapshot", function()
    it("one table per decision scope; a new scope (or a tick's H.reset) rebuilds it", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        local a, b
        H.scope(function()
            a = PP.snapshot()
            b = PP.snapshot()
        end)
        assert.are.equal(a, b)
        local c
        H.scope(function()
            c = PP.snapshot()
        end)
        assert.are_not.equal(a, c)
    end)

    it("outside a decision scope every call is fresh (never stale)", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        assert.are_not.equal(PP.snapshot(), PP.snapshot())
    end)

    it("a unit moved between decisions is read where it stands now", function()
        card_unit("me", "player2", "Knight of Astaris", 30, 30)
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        local p = pt(11.8 + 2 * R, 0)
        H.scope(function()
            assert.is_not_nil(entry(PP.threats("player2", p, R, { defender_uid = "me" }).now, "m"))
        end)
        State.units.m.position = { -5, 1, 0 }
        H.scope(function()
            assert.is_nil(entry(PP.threats("player2", p, R, { defender_uid = "me" }).now, "m"))
        end)
    end)

    it("PP.snapshot(true) rebuilds inside a scope (a caller that moved a unit)", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        H.scope(function()
            local a = PP.snapshot()
            local b = PP.snapshot(true)
            assert.are_not.equal(a, b)
            assert.are.equal(b, PP.snapshot())
        end)
    end)

    it("cost: 1,000 PP.threats calls on a 12-unit board inside one decision", function()
        local foes = { "Cabra Mauler", "Tarok Beast", "Citadel Crossbowman", "Boneclaw Raider", "Arcane Sentinel" }
        local mine = { "Knight of Astaris", "Armored Revenant", "Valcarist Priest", "Warfront Commander" }
        for i = 1, 6 do
            card_unit("f" .. i, "player1", foes[(i - 1) % #foes + 1], -10 + 4 * i, 8)
            card_unit("o" .. i, "player2", mine[(i - 1) % #mine + 1], -10 + 4 * i, -8)
        end
        local t0 = os.clock()
        local sum = 0
        H.scope(function()
            for i = 1, 1000 do
                local p = pt(-12 + (i % 25), -6 + (i % 13))
                sum = sum + PP.threats("player2", p, R, { defender_uid = "o" .. (i % 6 + 1) }).sum_now
            end
        end)
        local dt = os.clock() - t0
        report("threats warm: 1000 calls %.3f s = %.3f ms per call (12 units)", dt, dt)
        assert.is_true(sum > 0)
        assert.is_true(dt < 5, "1000 threats calls took " .. dt .. " s")
        -- Cold: a fresh decision each call (snapshot + every profile rebuilt).
        t0 = os.clock()
        for i = 1, 100 do
            H.scope(function()
                PP.threats("player2", pt(-12 + (i % 25), -6 + (i % 13)), R, { defender_uid = "o" .. (i % 6 + 1) })
            end)
        end
        local cold = os.clock() - t0
        report("threats cold: 100 first calls %.3f s = %.3f ms per first call", cold, cold * 10)
        -- A decision's worth: one snapshot, 30 candidate points x PP.alone.
        t0 = os.clock()
        H.scope(function()
            for i = 1, 30 do
                PP.alone("o1", pt(-12 + i, -4 + (i % 7)))
            end
        end)
        report("alone: 30 points in one decision %.3f s", os.clock() - t0)
        assert.is_true(cold < 5)
    end)
end)

-- ===========================================================================
-- B. board regressions (docs/progress/phase_3l_games.md)
-- ===========================================================================

describe("S104 B: board regressions from real games", function()
    it("(a) game 3 R3: the relic Berserker at (1.1, 7.1) among seven Sigrith units is alone", function()
        -- Bot (player2, Thundersteps deck). The Berserker carries Everkeep
        -- Reliquary at 10/16 hp (the R4 note) and starts at (-12.4, -1.4).
        card_unit("bers", "player2", "Bloodfrenzy Berserker", -12.4, -1.4, {
            health = 10,
            attachments = { "Everkeep Reliquary" },
        })
        card_unit("totem", "player2", "Primal Totem", -11.5, 11.5)
        -- PLACED (no position in the note): Thundersteps "by husk_2", 20" away.
        card_unit("thun", "player2", "Thundersteps", -14, -6)
        -- The human's units (player1, Sigrith deck), all unactivated (ASSUMED).
        card_unit("rev", "player1", "Armored Revenant", 7.4, 2.6)
        card_unit("xbow", "player1", "Citadel Crossbowman", 5.6, 2.2)
        card_unit("kn", "player1", "Knight of Astaris", 8.4, 10.3)
        card_unit("sig", "player1", "Sigrith Andravos", 12.2, 1.2)
        card_unit("pr1", "player1", "Valcarist Priest", 6.4, -1.9)
        card_unit("pr2", "player1", "Valcarist Priest", 6.3, 0.6)
        local p = pt(1.1, 7.1)
        local alone, d = PP.alone("bers", p)
        local x = PP.exposure("bers", p)
        report(
            "(a) alone=%s threats_now=%d danger_now=%.2f danger_next=%.2f survive_now=%.3f value=%.1f support_now=%d",
            tostring(alone),
            d.threats_now,
            x.danger_now,
            x.danger_next,
            x.survive_now,
            x.value_at_risk,
            d.supporters_now
        )
        assert.is_true(alone)
        assert.is_true(d.threats_now >= 4)
        assert.is_true(x.danger_now >= 10) -- the carrier's whole health
        assert.is_true(x.survive_now < 0.5)
        assert.are.equal(0, d.supporters_now)
        -- the same unit at home is not alone
        assert.is_false((PP.alone("bers", pt(-12.4, -1.4))))
    end)

    it("(b) game 4 R2: the Crossbowman's charge landing at (-8.5, 0.5) vs the shot point (-2.0, 4.5)", function()
        -- Bot (player2, Sigrith deck) after its R1 moves; the Priest just deployed.
        card_unit("x4", "player2", "Citadel Crossbowman", 1.7, 5.9)
        card_unit("x2", "player2", "Citadel Crossbowman", 2.3, 4.1)
        card_unit("x3", "player2", "Citadel Crossbowman", 4.6, 5.5)
        card_unit("sig", "player2", "Sigrith Andravos", 6.3, 6.0)
        card_unit("rev", "player2", "Armored Revenant", 4.4, 9.2)
        card_unit("pri", "player2", "Valcarist Priest", 7.9, 4.5)
        -- The human's six Thundersteps-deck units around the landing: PLACED
        -- (the note gives none): the Mauler in contact with the landing.
        card_unit("mau", "player1", "Cabra Mauler", -10.3, -0.4)
        card_unit("ts", "player1", "Thundersteps", -12.0, 3.0)
        card_unit("b1", "player1", "Tarok Beast", -11.0, -4.0)
        card_unit("b2", "player1", "Tarok Beast", -13.5, 0.5)
        card_unit("raid", "player1", "Boneclaw Raider", -9.0, -6.0)
        card_unit("tot", "player1", "Primal Totem", -14.0, -3.0)
        local landing, shot = pt(-8.5, 0.5), pt(-2.0, 4.5)
        local la, ld = PP.alone("x4", landing)
        local lx = PP.exposure("x4", landing)
        local sa, sd = PP.alone("x4", shot)
        local sx = PP.exposure("x4", shot)
        local st = PP.threats("player2", shot, R, { defender_uid = "x4" })
        local charge_reach = 0
        for _, e in ipairs(st.now) do
            if e.kind == "charge" then
                charge_reach = charge_reach + 1
            end
        end
        report(
            "(b) landing alone=%s threats=%d danger=%.2f survive=%.3f supporters=%d support_dmg=%.2f",
            tostring(la),
            ld.threats_now,
            lx.danger_now,
            lx.survive_now,
            ld.supporters_now,
            ld.support_now
        )
        report(
            "(b) shot alone=%s threats=%d (charges %d) danger=%.2f survive=%.3f supporters=%d",
            tostring(sa),
            sd.threats_now,
            charge_reach,
            sx.danger_now,
            sx.survive_now,
            sd.supporters_now
        )
        -- The landing is deadly (six enemies, all in reach) ...
        assert.is_true(ld.threats_now >= 5)
        assert.is_true(lx.survive_now < 0.05)
        -- ... but by the brief's definition it is NOT alone: Crossbowmen 2 / 3
        -- (unactivated, RNG 8 + SPD 6) can move and shoot the point.
        assert.is_false(la)
        assert.is_true(ld.supporters_now >= 2)
        -- With them spent (they activated first), the landing is alone.
        State.units.x2.exhausted = true
        State.units.x3.exhausted = true
        State.units.sig.exhausted = true
        State.units.rev.exhausted = true
        State.units.pri.exhausted = true
        H.reset()
        assert.is_true((PP.alone("x4", landing)))
        -- The shot point is NOT outside enemy reach: all five attackers reach
        -- it (the Mauler and Thundersteps by a charge, the Beasts and the
        -- Raider by a move -- with Dash -- and a swing), for less damage.
        assert.are.equal(5, sd.threats_now)
        assert.are.equal(2, charge_reach)
        assert.is_true(sx.danger_now < lx.danger_now)
        assert.is_false(sa) -- and it is supported: every own unit is unactivated
        assert.is_true(sd.supporters_now >= 2)
    end)

    it("(c) game 5 R4: Kar-Mamok (Seeker, relic) at (9.7, 1.8) beside Sigrith is alone", function()
        -- Bot (player2, Liena deck): its last activation of R4, so every bot
        -- unit is exhausted (Kar-Mamok too: Shielded 2 is off).
        card_unit("kar", "player2", "Kar-Mamok", -1.9, 4.8, {
            exhausted = true,
            attachments = { "Guardian's Aegis" },
        })
        card_unit("sen", "player2", "Arcane Sentinel", -13.9, 12.7, { exhausted = true })
        card_unit("res", "player2", "Reckless Researcher", -8.0, -6.0, { exhausted = true, health = 6 })
        -- The human's six (player1, Sigrith deck): PLACED; Sigrith and the
        -- Priest in base contact with the point. ASSUMED unactivated:
        -- Sigrith, the Priest, the Commander; activated: the rest.
        card_unit("sig", "player1", "Sigrith Andravos", 11.6, 1.0)
        card_unit("pri", "player1", "Valcarist Priest", 8.6, 0.0)
        card_unit("cmd", "player1", "Warfront Commander", 12.0, 4.5)
        card_unit("rev", "player1", "Armored Revenant", 13.0, -1.5, { exhausted = true })
        card_unit("xb", "player1", "Citadel Crossbowman", 7.0, -3.0, { exhausted = true })
        card_unit("kn", "player1", "Knight of Astaris", 6.0, 3.5, { exhausted = true })
        local p = pt(9.7, 1.8)
        local alone, d = PP.alone("kar", p)
        local x = PP.exposure("kar", p)
        local t = PP.threats("player2", p, R, { defender_uid = "kar" })
        local sig = entry(t.now, "sig")
        report(
            "(c) alone=%s threats_now=%d danger_now=%.2f danger_next=%.2f survive_now=%.3f value=%.1f sigrith=%s %.2f",
            tostring(alone),
            d.threats_now,
            x.danger_now,
            x.danger_next,
            x.survive_now,
            x.value_at_risk,
            sig and sig.kind or "-",
            sig and sig.expected or 0
        )
        assert.is_true(alone)
        assert.are.equal(3, d.threats_now)
        assert.is_true(x.value_at_risk >= 20) -- 10 Seeker + relic + the carrier swing
        assert.is_not_nil(sig)
        assert.are.equal("walk", sig.kind) -- in contact: no move needed ...
        assert.are.equal(0, sig.moves)
        assert.are.equal("Smite", sig.skill) -- ... so the 2-AP Smite is her best line
    end)
end)
