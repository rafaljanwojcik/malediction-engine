-- S189 (backlog section 9, game 3 of the battle reports; the owner's decisions of 2026-11-30): the agent bridge's
-- unit facts (STATS: hit / graze / crit, what a defeat scores, a carried relic's text), the staging option's printed
-- facts, the per-unit `reach` query's moves / damage / kill chance / AP skills, the risk text (the step's target
-- left out, the step's gain, what the figure does not include, the score when behind, ONE DEFEAT's wording), the
-- relic actives and legacy verbs the engine lists, Relentless Surge for a unit with no SPD, the trigger-order
-- count, and the seat's own win by one or two defeats. Real CARD_DB rows only.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler" -- unit, cost 4
local RAIDER = "Boneclaw Raider" -- unit, cost 6
local BERSERKER = "Bloodfrenzy Berserker" -- unit, cost 7
local THUNDER = "Thundersteps" -- seeker, cost 10, pow 7/3
local SIGRITH = "Sigrith Andravos" -- seeker, cost 10, Heal 3
local TOTEM = "Primal Totem" -- unit, no SPD
local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection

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

local function ids()
    local out = {}
    for uid in pairs(State.units) do
        out[#out + 1] = uid
    end
    table.sort(out)
    return out
end

local function row_of(v, code)
    for _, u in ipairs(v.units or {}) do
        if u.id == code then
            return u
        end
    end
    return nil
end

describe("S189 agent facts (Lua)", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].discard = {}
            State.players[pk].banish = {}
            State.players[pk].hand = {}
            State.players[pk].deck = {}
            State.players[pk].echo = 10
            State.players[pk].mastery = 0
        end
    end)
    after_each(function()
        if State then
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
            State.deploy_state = nil
        end
        -- (EffectRegistry.register_legacy's module-level guard: a later example registers the legacy again)
        if EffectRegistry and EffectRegistry._legacy_registered then
            EffectRegistry._legacy_registered["player1:Andravon"] = nil
        end
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local function board(me)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        AV._exp_cache = nil
        return AV
    end

    describe("item 1: the STATS row", function()
        it("reads pow as hit / graze / crit and says what the Seeker's defeat scores, from each side", function()
            card_unit("T", "player1", { 0, 1, 0 }, THUNDER)
            card_unit("E", "player2", { 12, 1, 0 }, MAULER)
            local AV = board("player1")
            local r = row_of(AV.view(nil, true), AV.code("T"))
            assert.is_table(r)
            -- a crit deals hit + graze (Combat.resolve_attack: pow_hit + pow_graze)
            assert.are.equal("h7/g3/c10", r.pow)
            assert.are.equal("defeat: enemy +10 (back to your Seeker zone)", r.defeat)
            local re = row_of(AV.view(nil, true), AV.code("E"))
            assert.are.equal("defeat: you +4", re.defeat)
            -- the enemy seat's own reading of the same Seeker
            local AV2 = board("player2")
            local r2 = row_of(AV2.view(nil, true), AV2.code("T"))
            assert.are.equal("defeat: you +10 (back to its Seeker zone)", r2.defeat)
        end)

        it(
            "a relic's Regeneration shows in the skills, its text beside the relic, the carrier's -10 and hand",
            function()
                card_unit("B", "player1", { 0, 1, 0 }, BERSERKER)
                assert.is_true(
                    EffectRegistry.equip_attachment("B", "Everlasting Heart") ~= false,
                    "PRECONDITION: equip"
                )
                -- (S189 fix: the seat holds 20, so the whole 10 is lost; the floor is the next example)
                State.players.player1.mastery = 20
                local AV = board("player1")
                local r = row_of(AV.view(nil, true), AV.code("B"))
                local skills = tostring(r.skills)
                assert.truthy(skills:find("Regeneration 3", 1, true), skills)
                assert.truthy(
                    tostring(r.relic_text):find("^Everlasting Heart: When this unit is defeated"),
                    r.relic_text
                )
                -- rulebook p17 (-10, the Heart's handler charges it too) and the Heart's return to hand
                assert.are.equal("defeat: enemy +7, you -10 (back to your hand)", r.defeat)
                -- S189 fix (review A F6b): the engine floors mastery at 0 (combat.lua): 4 held, 4 lost
                State.players.player1.mastery = 4
                assert.are.equal(
                    "defeat: enemy +7, you -4 (10, never below 0) (back to your hand)",
                    AV.defeat_words("B", "player1")
                )
            end
        )

        it("AB.defeat_worth: a carrier that is not a Heart loses 10 and goes nowhere special", function()
            card_unit("M", "player2", { 0, 1, 0 }, MAULER)
            assert.is_true(EffectRegistry.equip_attachment("M", "Spelleater Mask") ~= false, "PRECONDITION: equip")
            State.players.player2.mastery = 20
            local AV = board("player1")
            local dw = AV.defeat_worth("M")
            assert.are.same({ worth = 4, loss = 10, carrier = true }, dw)
            assert.are.equal("defeat: you +4, enemy -10", AV.defeat_words("M", "player1"))
        end)

        it("S189 fix (review A F6): an enemy Reap holder's extra mastery is said on the own unit's defeat", function()
            card_unit("M", "player1", { 0, 1, 0 }, MAULER)
            card_unit("R", "player2", { 1.6, 1, 0 }, RAIDER)
            assert.is_true(EffectRegistry.equip_attachment("R", "Oskarite Blade") ~= false, "PRECONDITION: equip")
            local AV = board("player1")
            assert.is_true(AV.live_level("R", "Reap") == 2, "PRECONDITION: the Blade grants Reap 2")
            assert.are.equal(
                "defeat: enemy +4 (+2 more if " .. AV.code("R") .. " makes the kill: Reap 2)",
                AV.defeat_words("M", "player1")
            )
            -- the Reap holder's own defeat: no Reap of its own side is said
            assert.are.equal("defeat: you +6", AV.defeat_words("R", "player1"))
        end)

        it("S189 fix (review A F5b): one pow format: the engine's stat unreadable, and the card query", function()
            card_unit("T", "player1", { 0, 1, 0 }, THUNDER)
            local AV = board("player1")
            local real = Combat.effective_stat
            Combat.effective_stat = function(uid, name, ...)
                if name == "pow_hit" or name == "pow_graze" then
                    return nil
                end
                return real(uid, name, ...)
            end
            local ok, v = pcall(AV.view, nil, true)
            Combat.effective_stat = real
            assert.is_true(ok, tostring(v))
            assert.are.equal("h7/g3/c10", row_of(v, AV.code("T")).pow)
            local q = AV.query({ op = "card", name = THUNDER })
            assert.truthy(tostring(q.stats):find(" pow h7/g3/c10 ", 1, true), tostring(q.stats))
        end)
    end)

    describe("item 2: the staging option", function()
        it("carries the printed facts and the cost, and names the seat's own Seeker", function()
            State.current_phase = "deploy"
            State.players.player1.seeker_card = THUNDER
            State.players.player1.hand = { MAULER }
            State.players.player1.echo = 20
            local AV = board("player1")
            local d = { type = "deploy_select", player_key = "player1", context = {} }
            local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
            local by = {}
            for _, o in ipairs(opts) do
                if o.card then
                    by[o.card] = o
                end
            end
            assert.is_table(by[THUNDER], "PRECONDITION: the Seeker is stageable")
            assert.are.equal(
                "YOUR SEEKER, from your Seeker zone: hp20 spd6 rng0 def12 acc5 pow h7/g3/c10 "
                    .. "[skills: Berserk 2, Cleave, Devastate 3]; cost 10",
                by[THUNDER].text
            )
            assert.truthy(tostring(by[MAULER].text):find("^hp%d+ spd%d+ rng%d+ def%d+ acc%d+ pow h%d+/g%d+/c%d+"))
            assert.is_nil(tostring(by[MAULER].text):find("SEEKER", 1, true))
        end)

        it(
            "a unit with no SPD reads spd- (the engine's stationary sentinel), and no attack as the card query",
            function()
                local AV = board("player1")
                assert.truthy(AV.printed_line(TOTEM):find(" spd- ", 1, true), AV.printed_line(TOTEM))
                -- S189 fix (review A F4): a card that prints no RNG, ACC or POW has no attack (never "pow h0/g0/c0")
                assert.are.equal(
                    "hp8 spd- def8; no attack [skills: Clumsy, Inspire, Pray 3, Rally]",
                    AV.printed_line(TOTEM)
                )
            end
        )
    end)

    describe("item 3: reach's own-unit facts", function()
        it("moves left, the GAINS reading of each enemy and the AP skills with their costs", function()
            card_unit("S", "player1", { 0, 1, 0 }, SIGRITH)
            card_unit("E", "player2", { 2, 1, 0 }, MAULER, 3)
            State.current_activation = { unit_id = "S", ap_remaining = 2, ap = 2 }
            local AV = board("player1")
            local q = AV.query({ op = "reach", unit = AV.code("S") })
            assert.is_table(q.look)
            assert.are.equal(2, q.look.moves)
            assert.are.equal(5, q.look.spd)
            local rows = AV.shot_rows("player1", ids())
            assert.is_true(#rows > 0, "PRECONDITION: an attack on E")
            local sh = q.look.shots[AV.code("E")]
            assert.is_table(sh)
            assert.are.equal(rows[1].kill, sh.kill)
            assert.are.equal(rows[1].mean, sh.mean)
            local heal = nil
            for _, s in ipairs(q.look.skills) do
                if s.name == "Heal" then
                    heal = s
                end
            end
            assert.is_table(heal, "Sigrith's Heal")
            assert.are.equal(1, heal.ap)
        end)

        it("an enemy unit gets no own-unit facts", function()
            card_unit("S", "player1", { 0, 1, 0 }, SIGRITH)
            card_unit("E", "player2", { 2, 1, 0 }, MAULER)
            local AV = board("player1")
            assert.is_nil(AV.query({ op = "reach", unit = AV.code("E") }).look)
        end)
    end)

    describe("item 4: the risk text", function()
        it("(a) the exposure leaves out the enemy the step attacks when asked", function()
            card_unit("M", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E1", "player2", { 1.6, 1, 0 }, MAULER)
            card_unit("E2", "player2", { -1.6, 1, 0 }, MAULER)
            local AV = board("player1")
            local all = AV.exposure("M")
            assert.truthy(all.text:find(AV.code("E1") .. " ", 1, true), all.text)
            local left = AV.exposure("M", nil, nil, 0, "E1")
            assert.is_nil(left.text:find(AV.code("E1") .. " ", 1, true), left.text)
            assert.truthy(left.text:find(AV.code("E2") .. " ", 1, true), left.text)
            assert.are.equal(AV.code("E1"), left.skipped)
        end)

        -- S189 fix (review A F2 / F3, review B #7): the real AB.exposure and AB.step_gain, no stubs. A Berserker on
        -- 6 hp charges a 1-hp Mauler with two more Berserkers beyond it: the landing is exposed, the step's own charge
        -- defeats its target nearly surely, so both figures are said, and the stop is judged on the one WITH it
        local function charge_board(health, with_others)
            card_unit("M", "player1", { 0, 1, 0 }, BERSERKER, health)
            card_unit("E", "player2", { 7, 1, 0 }, MAULER, 1)
            if with_others then
                -- S246: a charge may sidestep inside its traced line, so the two stand
                -- on the axis behind E (E screens B1 dead centre, B1 screens B2):
                -- at (15, +-2) they now charge round E to M's start
                card_unit("B1", "player2", { 14.5, 1, 0 }, BERSERKER)
                card_unit("B2", "player2", { 16, 1, 0 }, BERSERKER)
            end
            State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
            local AV = board("player1")
            local plan = AV.attack_plan("M", "E")
            assert.is_true(plan ~= nil and plan.via == "charge", "PRECONDITION: a charge on E")
            return AV, { plan.x, 1.1, plan.z }
        end

        it("(a/b) a charge's stop: the gain of that charge from its landing, and both figures", function()
            local AV, d3 = charge_board(6, true)
            local e = AV.code("E")
            local g = AV.step_gain("M", "E", d3, { kind = "charge", target = "E" })
            assert.is_table(g)
            assert.is_true(g.kill >= AV.STEP_KILL_SKIP, "PRECONDITION: the charge likely defeats E")
            local c = AV.exposure_stop("M", d3, 0, { kind = "charge", target = "E" })
            assert.is_table(c, "the stop")
            assert.truthy(c.text:find("GAIN of this charge: " .. e .. " melee x1 from the landing", 1, true), c.text)
            local without = AV.exposure("M", d3[1], d3[3], 0, "E")
            local full = AV.exposure("M", d3[1], d3[3], 0)
            local kw = math.floor(AV.exposure_worst(without) * 100 + 0.5)
            local kf = math.floor(AV.exposure_worst(full) * 100 + 0.5)
            assert.is_true(kw < kf, "PRECONDITION: E's attacks count in the full figure")
            local want = e
                .. " is this step's target: if it is defeated ("
                .. math.floor(g.kill * 100 + 0.5)
                .. "%): kill "
                .. kw
                .. "%; if it survives: kill "
                .. kf
                .. "%"
            assert.truthy(c.text:find(want, 1, true), c.text)
            -- the figure the stop shows is the full one (E counted)
            assert.truthy(c.text:find(e .. " melee x2", 1, true), c.text)
        end)

        it("(a) the stop never vanishes because the target is left out (the target alone threatens there)", function()
            local AV, d3 = charge_board(4, false)
            local e = AV.code("E")
            assert.is_falsy(AV.exposure("M", d3[1], d3[3], 0, "E"), "PRECONDITION: nothing threatens without E")
            local c = AV.exposure_stop("M", d3, 0, { kind = "charge", target = "E" })
            assert.is_table(c, "the stop is judged on the figure with its target")
            assert.truthy(c.text:find("if it is defeated (100%): kill 0%; if it survives: kill ", 1, true), c.text)
            assert.truthy(c.text:find(e .. " melee x2", 1, true), c.text)
        end)

        it("(a) the second figure from a kill chance of AB.STEP_KILL_SKIP (0.9), not below", function()
            local AV, d3 = charge_board(6, true)
            assert.are.equal(0.9, AV.STEP_KILL_SKIP)
            local k = 0.9
            AV.step_gain = function()
                return { kill = k, text = "GAIN" }
            end
            local asked = {}
            local real = AV.exposure
            AV.exposure = function(uid, x, z, loss, skip)
                -- (S303: the read at the Mauler's Knockback stop, AB.forced_exposure's own, is not a stop's figure)
                if x and not AV._forced_busy then
                    asked[#asked + 1] = skip or false
                end
                return real(uid, x, z, loss, skip)
            end
            local c1 = AV.exposure_stop("M", d3, 0, { kind = "charge", target = "E" })
            k = 0.89
            local c2 = AV.exposure_stop("M", d3, 0, { kind = "charge", target = "E" })
            -- a move made to fight the target is a step that attacks too
            k = 0.95
            local c3 = AV.exposure_stop("M", d3, 0, { kind = "move", target = "E" })
            AV.exposure = real
            assert.truthy(c1.text:find("is this step's target", 1, true), c1.text)
            assert.is_nil(c2.text:find("is this step's target", 1, true), c2.text)
            assert.truthy(c3.text:find("is this step's target", 1, true), c3.text)
            -- the full figure first, every time; the one without E only from 0.9
            assert.are.same({ false, "E", false, false, "E" }, asked)
        end)

        it("(b) a charge's gain is read at its landing (an ally's Inspire reaches it there only)", function()
            local function kill_with(totem)
                State.init()
                State.round = 3
                State.current_phase = "action"
                card_unit("M", "player1", { 0, 1, 0 }, BERSERKER)
                card_unit("E", "player2", { 7, 1, 0 }, SIGRITH, 4) -- DEF 15: the +1 ACC shows in the hit chance
                if totem then
                    -- Inspire 1 ("other allies within 6 inches get +1 ACC"): 4.9" from the landing, 10.2" from M now
                    card_unit("T", "player1", { 10, 1, 2 }, TOTEM)
                end
                State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
                local AV = board("player1")
                local plan = AV.attack_plan("M", "E")
                assert.is_true(plan ~= nil and plan.via == "charge", "PRECONDITION: a charge on E")
                return AV.step_gain("M", "E", { plan.x, 1.1, plan.z }, { kind = "charge", target = "E" }).kill
            end
            local without, with = kill_with(false), kill_with(true)
            assert.is_true(with > without, "the aura at the landing counts: " .. with .. " vs " .. without)
        end)

        it("(b) a move step's gain is the attack the move opens from its landing, else none", function()
            local AV = charge_board(6, true)
            local e = AV.code("E")
            -- a landing from which no attack on E is legal: no gain (never the charge's numbers)
            assert.is_nil(AV.step_gain("M", "E", { -3, 1.1, 0 }, { kind = "move", target = "E" }))
            -- a landing in melee reach: the plain attacks with the AP left after the move (2 - 1)
            local g = AV.step_gain("M", "E", { 5.4, 1.1, 0 }, { kind = "move", target = "E" })
            assert.is_table(g)
            assert.truthy(
                g.text:find("^GAIN of the attack after this move: " .. e .. " melee x1 from the landing"),
                g.text
            )
            assert.truthy(g.text:find("worth 4", 1, true), g.text)
            -- a free move leaves both AP for attacks
            local g2 = AV.step_gain("M", "E", { 5.4, 1.1, 0 }, { kind = "move", target = "E", free = true })
            assert.truthy(g2.text:find(" melee x2 from the landing", 1, true), g2.text)
        end)

        it("(c) heals in reach, Protection there and the unit's own Regeneration are said beside the figure", function()
            card_unit("B", "player1", { 0, 1, 0 }, BERSERKER)
            EffectRegistry.equip_attachment("B", "Everlasting Heart")
            card_unit("S", "player1", { 1.6, 1, 0 }, SIGRITH)
            card_unit("P", "player1", { 0, 1, 1.6 }, SHIELDMAGE)
            local AV = board("player1")
            local t = AV.exposure_extras("B")
            assert.is_string(t)
            assert.truthy(t:find(AV.code("S") .. " Heal 3", 1, true), t)
            assert.truthy(t:find(AV.code("P") .. " (Protection", 1, true), t)
            -- S189 fix (review A F9): when it applies (its NEXT activation, after this round's attacks)
            assert.truthy(
                t:find(
                    "its Regeneration 3 (recovers 3 at its next activation start, after this round's attacks)",
                    1,
                    true
                ),
                t
            )
            assert.is_nil(t:find("Andravon", 1, true), t)
            -- S189 fix (review A's gap): the seat's own legacy, by the engine's own registration
            EffectRegistry.register_legacy("player1", "Andravon")
            assert.is_true(AV.has_legacy("player1", "Andravon's Protection"), "PRECONDITION: the legacy")
            State.players.player1.hand = { MAULER, RAIDER }
            t = AV.exposure_extras("B")
            assert.truthy(
                t:find("your legacy Andravon's Protection: a discard (your hand 2) prevents up to 3 damage", 1, true),
                t
            )
            State.players.player1.hand = {}
            assert.is_nil(AV.exposure_extras("B"):find("Andravon", 1, true))
            -- an exhausted healer has activated: not counted
            State.units.S.exhausted = true
            AV = board("player1")
            assert.is_nil(AV.exposure_extras("B"):find("Heal", 1, true))
        end)

        it("(d) behind on mastery: the score; level: AB.LEVEL_RISK_WORDS unchanged", function()
            card_unit("M", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
            State.players.player1.mastery = 20
            State.players.player2.mastery = 30
            local AV = board("player1")
            AV.clock = function()
                return nil
            end
            assert.are.equal(
                "You are behind on mastery, 20 to 30; this risk may be worth taking ('!' sends it).",
                AV.losing_risk_words("M", { kind = "charge" })
            )
            State.players.player1.mastery = 30
            assert.are.equal(AV.LEVEL_RISK_WORDS, AV.losing_risk_words("M", { kind = "charge" }))
            -- S189 fix (review B #4, D1): not behind now but short first at the deck end: the LOSING words
            State.players.player1.mastery = 12
            State.players.player2.mastery = 12
            AV.clock = function()
                return { first_short = "me", me = { short_round = 4 } }
            end
            assert.are.equal(AV.LOSING_RISK_WORDS, AV.losing_risk_words("M", { kind = "charge" }))
            -- behind now while the enemy runs short first (winning at the deck end): the plain fact, no risk words
            State.players.player1.mastery = 20
            State.players.player2.mastery = 30
            AV.clock = function()
                return { first_short = "opp", opp = { short_round = 4 } }
            end
            assert.is_nil(AV.losing_risk_words("M", { kind = "charge" }))
            assert.are.equal("You are behind on mastery, 20 to 30.", AV.behind_words("player1"))
            assert.is_nil(AV.behind_words("player2"))
        end)

        it("(c) the extras reach the stop's text, read at the landing (a healer in reach there only)", function()
            local _, d3 = charge_board(6, true)
            card_unit("S", "player1", { 5.5, 1, 1.8 }, SIGRITH) -- RNG 0: Heal reaches a nearby ally only
            local AV = board("player1")
            local s = AV.code("S")
            assert.is_nil(
                tostring(AV.exposure_extras("M")):find(s .. " Heal", 1, true),
                "PRECONDITION: no heal where it stands"
            )
            assert.truthy(
                tostring(AV.exposure_extras("M", d3[1], d3[3])):find(s .. " Heal 3", 1, true),
                "PRECONDITION: the heal at the landing"
            )
            local c = AV.exposure_stop("M", d3, 0, { kind = "charge", target = "E" })
            assert.is_table(c)
            assert.truthy(c.text:find("not in the figure: heals in reach there: " .. s .. " Heal 3", 1, true), c.text)
        end)

        it("(d) behind now: the fact beside the free-hit figure too", function()
            card_unit("M", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E", "player2", { 1.6, 1, 0 }, BERSERKER)
            State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
            State.players.player1.mastery = 20
            State.players.player2.mastery = 30
            local AV = board("player1")
            local stops = AV.move_stops("M", { -5, 1.1, 0 }, { kind = "move", moved = 5 })
            local fh = nil
            for _, x in ipairs(stops) do
                if type(x) == "table" and x.kind == "free_hit" then
                    fh = x.text
                end
            end
            assert.is_string(fh, "PRECONDITION: a free hit as it leaves")
            assert.truthy(fh:find("%. You are behind on mastery, 20 to 30%.$"), fh)
            State.players.player1.mastery = 30
            AV = board("player1")
            stops = AV.move_stops("M", { -5, 1.1, 0 }, { kind = "move", moved = 5 })
            for _, x in ipairs(stops) do
                if type(x) == "table" and x.kind == "free_hit" then
                    assert.is_nil(x.text:find("behind", 1, true), x.text)
                end
            end
        end)

        it("(d) behind now: the fact beside the exposure figure, whatever the deck end says", function()
            local AV, d3 = charge_board(6, true)
            State.players.player1.mastery = 20
            State.players.player2.mastery = 30
            AV.clock = function()
                return { first_short = "opp", opp = { short_round = 4 } }
            end
            local c = AV.exposure_stop("M", d3, 0, { kind = "charge", target = "E" })
            assert.truthy(c.text:find("%. You are behind on mastery, 20 to 30%.$"), c.text)
            -- and a plain move (no attack) too
            local c2 = AV.exposure_stop("M", d3, 0, { kind = "move" })
            assert.truthy(c2.text:find("You are behind on mastery, 20 to 30.", 1, true), c2.text)
        end)

        -- S276 (run 5, H): a stand at now 5% / next 99% and a landing at now 98% was not stopped (the two parts' max
        -- was compared): the stop is judged part by part
        it("(H) a jump in one part is a stop even when the other part's figure hides it", function()
            card_unit("M", "player1", { -10, 1, 0 }, MAULER, 2)
            -- E beside M, exhausted: nothing this round, its next activation kills M where it stands
            card_unit("E", "player2", { -8.4, 1, 0 }, RAIDER)
            State.units.E.exhausted = true
            -- F far off and fresh: it attacks M this round at the landing beside it
            card_unit("F", "player2", { 10, 1, 0 }, RAIDER)
            local AV = board("player1")
            local d3 = { 8.4, 1.1, 0 }
            local here = AV.exposure("M")
            local land = AV.exposure("M", d3[1], d3[3], 0)
            local h_now = here and here.now and here.now.pkill or 0
            local h_next = here and here["next"] and here["next"].pkill or 0
            local l_now = land and land.now and land.now.pkill or 0
            assert.is_true(h_now < 0.05, "PRECONDITION: nothing this round where it stands")
            assert.is_true(l_now >= AV.EXPOSURE_STOP_KILL, "PRECONDITION: a kill this round at the landing")
            assert.is_true(
                AV.exposure_worst(land) <= AV.exposure_worst(here) + 0.05,
                "PRECONDITION: the two parts' max hides the jump: " .. h_next .. " vs " .. l_now
            )
            local c = AV.exposure_stop("M", d3, 0, { kind = "move" })
            assert.is_table(c, "the stop")
            assert.truthy(c.text:find("(where it stands now: kill 0% this round; ", 1, true), c.text)
            -- control: a landing no worse in either part is no stop
            assert.is_nil(AV.exposure_stop("M", { -10.5, 1.1, 0 }, 0, { kind = "move" }))
        end)

        -- S276 (H fix round): the part-by-part stop on stand-in figures (AB.exposure's shape: hp, text, now / next
        -- { pkill, mean }); M a Mauler on 2 hp, not the Seeker, no activation (only the mean can make the stop)
        local function stop_with(here, land, hp)
            hp = hp or 2
            card_unit("M", "player1", { 0, 1, 0 }, MAULER, hp)
            local AV = board("player1")
            local function fig(f)
                return {
                    hp = hp,
                    text = "EXPOSURE stub",
                    now = f[1] and { pkill = f[1], mean = f[2] } or nil,
                    ["next"] = f[3] and { pkill = f[3], mean = f[4] } or nil,
                }
            end
            AV.exposure = function(_, x)
                return fig(x and land or here)
            end
            return AV.exposure_stop("M", { 5, 1.1, 0 }, 0, { kind = "move" })
        end

        it("(H) a move that trades this round's danger for next round's is no stop", function()
            assert.is_nil(stop_with({ 0.99, 5, 0, 0 }, { 0, 0, 0.99, 5 }))
        end)

        it("(H) a jump this round hidden by next round's figure is a stop, said for this round", function()
            local c = stop_with({ 0.05, 1, 0.99, 5 }, { 0.98, 5, 0.99, 5 })
            assert.truthy(c and c.text:find("(where it stands now: kill 5% this round; ", 1, true), c and c.text)
        end)

        it("(H) what the old max-against-max stopped is still stopped", function()
            local c = stop_with({ 0.5, 5, 0.5, 5 }, { 0.9, 5, 0.1, 1 })
            assert.truthy(c and c.text:find("(where it stands now: kill 50% this round; ", 1, true), c and c.text)
        end)

        it("(H) a jump under 10% in one part is no stop", function()
            assert.is_nil(stop_with({ 0, 0, 0.5, 5 }, { 0.08, 3, 0.5, 5 }))
        end)

        it("(H) the mean is the stop's part's: a small mean there and no other reason is no stop", function()
            assert.is_nil(stop_with({ 0, 0, 0.99, 5 }, { 0.5, 1, 0.99, 5 }))
            local c = stop_with({ 0, 0, 0.99, 5 }, { 0.5, 3, 0.99, 5 })
            assert.truthy(c and c.text:find("the summed mean reaches its hp", 1, true), c and c.text)
        end)

        it("(H) of two parts that both jump, the stop is the larger landing figure's (its mean is said)", function()
            -- hp 5: this round's part (90%, mean 6) stops; next round's (50%, mean 1) alone would not
            local c = stop_with({ 0, 0, 0, 0 }, { 0.9, 6, 0.5, 1 }, 5)
            assert.truthy(
                c and c.text:find("(where it stands now: kill 0% this round; the summed mean reaches its hp", 1, true),
                c and c.text
            )
        end)

        it("(H) a stop in next round's part reads next round's mean", function()
            -- next round's part jumps (this round's does not): its mean decides, not this round's
            assert.is_nil(stop_with({ 0.9, 6, 0, 0 }, { 0.9, 6, 0.95, 1 }, 5))
            local c = stop_with({ 0.9, 1, 0, 0 }, { 0.9, 1, 0.95, 6 }, 5)
            assert.truthy(
                c and c.text:find("(where it stands now: kill 0% next round; the summed mean reaches its hp", 1, true),
                c and c.text
            )
        end)

        it("(e) ONE DEFEAT says what reaching 40 does and when", function()
            card_unit("M", "player1", { 0, 1, 0 }, BERSERKER)
            card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
            State.players.player1.mastery = 12
            State.players.player2.mastery = 36
            local AV = board("player1")
            local r = AV.race("player1", ids(), {})
            local t = r.me.one_defeat and r.me.one_defeat.text
            assert.is_string(t)
            assert.is_nil(t:find("ENDS IT", 1, true), t)
            assert.truthy(t:find("^!!! ONE DEFEAT TAKES THE ENEMY TO 40: the enemy needs 4 %(36/40, you 12%)"), t)
            assert.truthy(
                t:find("victory is checked at the end of the End Phase: 40 or more and strictly ahead", 1, true)
            )
            -- S189 fix (review A F8): the seat at 40 or more: the enemy must pass it, the header says the real target
            State.players.player1.mastery = 41
            local r2 = AV.race("player1", ids(), {})
            local t2 = r2.me.one_defeat and r2.me.one_defeat.text
            assert.is_string(t2)
            assert.truthy(
                t2:find("^!!! ONE DEFEAT TAKES THE ENEMY TO 42 %(past your 41%): the enemy needs 6 %(36, you 41%)"),
                t2
            )
        end)
    end)

    -- item 5 (the relic actives and legacy verbs beside the engine's legal lists): spec/s189_menu_positions_spec.lua
    -- (S189 fix: several positions, a reader that also reads the bot list's own relic rows, review B #6)

    describe("item 6: Relentless Surge for a unit with no SPD", function()
        it("every discard the engine offers stays, each with the fact that no move follows (the owner)", function()
            -- S189 fix (the owner, 2026-11-30: "leave the engine prompt as it is and only fix what the agent is shown")
            card_unit("T", "player1", { 0, 1, 0 }, TOTEM)
            State.players.player1.hand = { MAULER, RAIDER }
            local AV = board("player1")
            local d = { type = "relentless_surge", player_key = "player1", context = { unit_id = "T" } }
            local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
            assert.are.equal(3, #opts)
            for i, c in ipairs({ MAULER, RAIDER }) do
                assert.are.equal("discard", opts[i].kind)
                assert.are.equal(c, opts[i].card)
                assert.is_nil(opts[i].label:find("for a move", 1, true), opts[i].label)
                assert.are.equal("no move follows: Primal Totem has no SPD", opts[i].text)
                assert.is_nil(opts[i].auto_answerable)
            end
            assert.are.equal("decline", opts[3].label)
            assert.is_nil(opts[3].auto_answerable)
        end)

        it("a unit with SPD keeps every discard", function()
            card_unit("M", "player1", { 0, 1, 0 }, MAULER)
            State.players.player1.hand = { MAULER, RAIDER }
            local AV = board("player1")
            local d = { type = "relentless_surge", player_key = "player1", context = { unit_id = "M" } }
            local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
            assert.are.equal(3, #opts)
            assert.truthy(opts[1].label:find('for a move of up to 3"', 1, true), opts[1].label)
            assert.is_nil(opts[1].text)
        end)
    end)

    describe("item 7: the trigger-order count", function()
        it("two listed: one pick, never 'pick 1 of 1'", function()
            local AV = board("player1")
            local ctx = { step = 1, steps = 1, options = { {}, {} }, event = "on_activation_start" }
            local t = AV.CHOICE_INFO.concurrent_trigger_order(nil, nil, ctx)
            assert.is_nil(t:find("pick 1 of 1", 1, true), t)
            assert.truthy(t:find("2 listed: this one pick sets the order", 1, true), t)
            local t3 = AV.trigger_order_count({ step = 1, steps = 2, options = { {}, {}, {} } })
            assert.are.equal("3 listed; pick 1 of the 2 picks for these triggers; the last one left resolves last", t3)
        end)
    end)

    describe("item 8: the seat's own win by defeats", function()
        local function kill_of(AV, target)
            local kc = nil
            for _, e in ipairs(AV.shot_rows("player1", ids())) do
                if e.target == target and (not kc or e.kill > kc) then
                    kc = e.kill
                end
            end
            return kc
        end

        it("a single defeat and a pair (a carrier's -10 counted), each with its best attack", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("SK", "player2", { 20, 1, 0 }, SIGRITH) -- worth 10: 31 + 10 = 41 > 38
            card_unit("C", "player2", { 1.6, 1, 0 }, MAULER, 2) -- worth 4, carrier: enemy -10
            assert.is_true(EffectRegistry.equip_attachment("C", "Spelleater Mask") ~= false, "PRECONDITION: equip")
            -- S292: 1 health, so its kill this round is above the 5% floor a listed pair needs.
            card_unit("R", "player2", { -1.6, 1, 0 }, RAIDER, 1) -- worth 6
            State.players.player1.mastery = 31
            State.players.player2.mastery = 38
            local AV = board("player1")
            local w = AV.win_defeats("player1", ids())
            assert.is_table(w)
            assert.are.equal(1, w.singles)
            assert.are.equal(1, w.pairs, w.text)
            local c, r, sk, m1 = AV.code("C"), AV.code("R"), AV.code("SK"), AV.code("M1")
            assert.truthy(
                w.text:find("alone: " .. sk .. " 10 Seeker %-> you 41, enemy 38 %(" .. sk .. " not attackable"),
                w.text
            )
            local pair = c .. " 4 carrier (enemy -10) + " .. r .. " 6 -> you 41, enemy 28"
            assert.truthy(w.text:find(pair, 1, true), w.text)
            -- S189 fix (review A F10): to the nearest 10%
            -- S311 (triage6 E7): both by one unit: each target's figure with M1's attacks split, never above the
            -- figure of all its attacks on that target alone
            local kc = AV.kill_band(kill_of(AV, c))
            local got = tonumber(w.text:match(c .. " kill ~(%d+)%% by " .. m1))
            assert.truthy(got and got <= kc, w.text)
            -- S189 fix (review A F7): one attacker for both halves only when it can attack both now, said so
            assert.truthy(
                w.text:find("both by " .. m1 .. ": both in reach now, 2 AP, so not every attack on each", 1, true),
                w.text
            )
            assert.truthy(w.text:find("strictly ahead", 1, true))
            -- in the view, beside ONE DEFEAT
            local v = AV.view(nil, true)
            assert.are.equal(w.text, v.race.me.one_win.text)
        end)

        it("nothing when no defeat or pair is enough", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
            State.players.player1.mastery = 10
            State.players.player2.mastery = 10
            local AV = board("player1")
            assert.is_nil(AV.win_defeats("player1", ids()))
        end)

        -- review B (proposal W1-W4): the boundaries of the win check
        it("W1. reaching 40 level with the enemy is not a win (strictly ahead); 41 to 40 is", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("R", "player2", { 20, 1, 0 }, RAIDER) -- worth 6: 34 + 6 = 40, level with 40
            card_unit("B", "player2", { -20, 1, 0 }, BERSERKER) -- worth 7: 41 > 40
            State.players.player1.mastery, State.players.player2.mastery = 34, 40
            local AV = board("player1")
            local w = AV.win_defeats("player1", ids())
            assert.is_table(w)
            assert.are.equal(1, w.singles, w.text)
            assert.is_nil(w.text:find(AV.code("R") .. " 6 ->", 1, true), w.text)
            assert.truthy(w.text:find(AV.code("B") .. " 7 -> you 41, enemy 40", 1, true), w.text)
        end)

        it("W2. exactly 40 and ahead is a win (>=, not >)", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("R", "player2", { 20, 1, 0 }, RAIDER)
            State.players.player1.mastery, State.players.player2.mastery = 34, 10
            local AV = board("player1")
            local w = AV.win_defeats("player1", ids())
            assert.is_table(w)
            assert.truthy(w.text:find(AV.code("R") .. " 6 -> you 40, enemy 10", 1, true), w.text)
        end)

        it("W3. a carrier's -10 decides a single defeat, and the enemy never goes below 0", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("C", "player2", { 20, 1, 0 }, MAULER) -- worth 4, a carrier
            assert.is_true(EffectRegistry.equip_attachment("C", "Spelleater Mask") ~= false, "PRECONDITION: equip")
            State.players.player1.mastery, State.players.player2.mastery = 36, 42
            local AV = board("player1")
            local w = AV.win_defeats("player1", ids())
            assert.is_table(w, "40 to 32 wins only with the -10 counted")
            assert.truthy(w.text:find(AV.code("C") .. " 4 carrier (enemy -10) -> you 40, enemy 32", 1, true), w.text)
            State.players.player2.mastery = 5
            w = AV.win_defeats("player1", ids())
            assert.truthy(w.text:find(AV.code("C") .. " 4 carrier (enemy -5) -> you 40, enemy 0", 1, true), w.text)
        end)

        it("W4. at most three singles, the rest counted as (+N more), best kill chance first", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E1", "player2", { 1.6, 1, 0 }, RAIDER, 1) -- attackable, likely killed
            card_unit("E2", "player2", { 20, 1, 0 }, RAIDER)
            card_unit("E3", "player2", { -20, 1, 0 }, RAIDER)
            card_unit("E4", "player2", { 0, 1, 20 }, RAIDER)
            State.players.player1.mastery, State.players.player2.mastery = 34, 10
            local AV = board("player1")
            local w = AV.win_defeats("player1", ids())
            assert.are.equal(4, w.singles)
            assert.truthy(w.text:find("(+1 more)", 1, true), w.text)
            assert.truthy(
                w.text:find("^!!! YOUR WIN BY DEFEATS: you 34/40, enemy 10: alone: " .. AV.code("E1")),
                w.text
            )
        end)

        it("at most three pairs, the rest counted as (+N more)", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            for i, x in ipairs({ 20, -20, 10, -10, 15 }) do
                card_unit("P" .. i, "player2", { x, 1, 18 }, MAULER) -- worth 4 each: 32 + 8 = 40
            end
            State.players.player1.mastery, State.players.player2.mastery = 32, 10
            local AV = board("player1")
            local w = AV.win_defeats("player1", ids())
            assert.are.equal(0, w.singles)
            assert.are.equal(10, w.pairs)
            local _, n = w.text:gsub(" %-> you 40, enemy 10", "")
            assert.are.equal(3, n, w.text)
            assert.truthy(w.text:find("(+7 more)", 1, true), w.text)
        end)

        it(
            "S189 fix (review A F7): the stronger attacker of both targets is not named twice when another can",
            function()
                card_unit("M1", "player1", { 0, 1, 0 }, BERSERKER)
                card_unit("M2", "player1", { -1.6, 1, 1.6 }, MAULER)
                card_unit("A", "player2", { 1.6, 1, 0 }, MAULER, 4)
                card_unit("B", "player2", { 0, 1, 1.6 }, MAULER, 4)
                State.players.player1.mastery, State.players.player2.mastery = 32, 10
                local AV = board("player1")
                local m1, m2 = AV.code("M1"), AV.code("M2")
                local best = {}
                for _, e in ipairs(AV.shot_rows("player1", ids())) do
                    if not best[e.target] or e.kill > best[e.target].kill then
                        best[e.target] = e
                    end
                end
                assert.are.equal(m1, best[AV.code("A")].unit, "PRECONDITION: M1 is the best attacker of A")
                assert.are.equal(m1, best[AV.code("B")].unit, "PRECONDITION: M1 is the best attacker of B")
                local w = AV.win_defeats("player1", ids())
                assert.are.equal(1, w.pairs, w.text)
                assert.truthy(w.text:find(" by " .. m2, 1, true), w.text)
                assert.is_nil(w.text:find("both by", 1, true), w.text)
            end
        )

        it("S189 fix (review A F7): a pair names two attackers when two can attack", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("M2", "player1", { 0, 1, 10 }, MAULER)
            card_unit("A", "player2", { 1.6, 1, 0 }, MAULER, 2)
            card_unit("B", "player2", { 1.6, 1, 10 }, MAULER, 2)
            State.players.player1.mastery, State.players.player2.mastery = 32, 10
            local AV = board("player1")
            local w = AV.win_defeats("player1", ids())
            assert.are.equal(1, w.pairs, w.text)
            local a, b = AV.code("A"), AV.code("B")
            assert.truthy(
                w.text:find(
                    a .. " kill ~%d+%% by " .. AV.code("M1") .. "; " .. b .. " kill ~%d+%% by " .. AV.code("M2")
                ),
                w.text
            )
            assert.is_nil(w.text:find("both by", 1, true), w.text)
        end)

        it("S189 fix (review A F7): one attacker that cannot attack both now: the second is said so", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("A", "player2", { 1.6, 1, 0 }, MAULER, 2) -- in reach now
            card_unit("B", "player2", { -5, 1, 0 }, MAULER, 2) -- a move or a charge away
            State.players.player1.mastery, State.players.player2.mastery = 32, 10
            local AV = board("player1")
            assert.is_true(kill_of(AV, AV.code("B")) ~= nil, "PRECONDITION: M1 can attack B this round")
            local w = AV.win_defeats("player1", ids())
            assert.are.equal(1, w.pairs, w.text)
            assert.truthy(
                w.text:find(AV.code("B") .. " only " .. AV.code("M1") .. " can attack it this round", 1, true),
                w.text
            )
        end)

        it("S189 fix (review A F6): the attacker's Reap counts toward the win", function()
            card_unit("M1", "player1", { 0, 1, 0 }, RAIDER)
            assert.is_true(EffectRegistry.equip_attachment("M1", "Oskarite Blade") ~= false, "PRECONDITION: equip")
            card_unit("A", "player2", { 1.6, 1, 0 }, MAULER, 1) -- worth 4: 34 + 4 = 38; + Reap 2 = 40
            State.players.player1.mastery, State.players.player2.mastery = 34, 10
            local AV = board("player1")
            local w = AV.win_defeats("player1", ids())
            assert.is_table(w, "only the Reap makes it a win")
            assert.truthy(
                w.text:find(AV.code("A") .. " 4 +2 Reap of " .. AV.code("M1") .. " -> you 40, enemy 10", 1, true),
                w.text
            )
        end)

        it(
            "S189 fix (review A F10): kill chances to the nearest 10%, so a small change leaves the text alone",
            function()
                card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
                card_unit("A", "player2", { 20, 1, 0 }, RAIDER)
                State.players.player1.mastery, State.players.player2.mastery = 34, 10
                local AV = board("player1")
                assert.are.same(
                    { 0, 60, 70, 100 },
                    { AV.kill_band(4), AV.kill_band(64), AV.kill_band(65), AV.kill_band(100) }
                )
                local a, m1 = AV.code("A"), AV.code("M1")
                local function rows(k)
                    return { { unit = m1, target = a, via = "now", kind = "melee", n = 2, kill = k, mean = 5 } }
                end
                local t61 = AV.win_defeats("player1", ids(), rows(61)).text
                assert.are.equal(t61, AV.win_defeats("player1", ids(), rows(64)).text)
                assert.truthy(t61:find(a .. " kill ~60% by " .. m1, 1, true), t61)
                assert.are_not.equal(t61, AV.win_defeats("player1", ids(), rows(66)).text)
            end
        )

        it(
            "the owner (2026-11-30): husk claims now count, alone or with one defeat; a deniable one is named",
            function()
                card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
                card_unit("A", "player2", { 14, 1, 0 }, MAULER) -- worth 4
                State.players.player1.mastery, State.players.player2.mastery = 31, 20
                local AV = board("player1")
                local mine = { husk = "husk_1", by = { AV.code("M1") } }
                local race = { me = { claims = { mine } }, opp = { claims = {} } }
                local w = AV.win_defeats("player1", ids(), nil, race)
                assert.is_table(w)
                assert.truthy(
                    w.text:find(
                        "^!!! YOUR WIN BY CLAIMS: you 31/40, enemy 20: "
                            .. "with your claims %(%+10 each at the End Phase%): husk_1 by "
                            .. AV.code("M1")
                            .. " %(%+10%) %-> you 41, enemy 20"
                    ),
                    w.text
                )
                -- S189 fix 2 (verify MAJOR-1): with one defeat 26 + 10 + 4 = 40, but the only claimer's only attack on
                -- A is a charge: it takes M1 out of the husk's 1" claim range, so both cannot happen
                State.players.player1.mastery = 26
                race.me.claims[2] = { husk = "husk_2", by = { AV.code("M1") }, denied_by = { AV.code("A") } }
                local rows0 = AV.shot_rows("player1", ids())
                assert.is_true(#rows0 > 0, "PRECONDITION: M1 can attack A this round")
                for _, e in ipairs(rows0) do
                    assert.is_true(e.unit == AV.code("M1") and e.via ~= "now", "PRECONDITION: only M1, by a move")
                end
                assert.is_nil(AV.win_defeats("player1", ids(), nil, race))
                -- a second unit makes the defeat while the claimer stays at the husk: that one is said
                card_unit("M2", "player1", { 10, 1, 4 }, MAULER)
                AV = board("player1")
                local m1, m2, a = AV.code("M1"), AV.code("M2"), AV.code("A")
                race = {
                    me = {
                        claims = {
                            { husk = "husk_1", by = { m1 } },
                            { husk = "husk_2", by = { m1 }, denied_by = { a } },
                        },
                    },
                    opp = { claims = {} },
                }
                w = AV.win_defeats("player1", ids(), nil, race)
                assert.is_table(w)
                assert.truthy(
                    w.text:find("husk_1 by " .. m1 .. " (+10) with " .. a .. " 4 -> you 40, enemy 20 (" .. a, 1, true),
                    w.text
                )
                assert.truthy(w.text:find("%% by " .. m2), w.text)
                assert.is_nil(w.text:find("%% by " .. m1), w.text)
                assert.truthy(w.text:find("not counted: husk_2 (" .. a .. " can deny it)", 1, true), w.text)
                -- the enemy's own undenied claim scores at the same End Phase: 40 is not ahead of 20 + 10 + 10
                State.players.player2.mastery = 30
                race.opp.claims = { { husk = "husk_3", by = { a } } }
                assert.is_nil(AV.win_defeats("player1", ids(), nil, race))
                State.players.player2.mastery = 20
                w = AV.win_defeats("player1", ids(), nil, race)
                assert.truthy(w.text:find("enemy 20 (+10 at the End Phase: its claim now)", 1, true), w.text)
                assert.truthy(w.text:find("-> you 40, enemy 30", 1, true), w.text)
            end
        )

        it("the claims part through the view's own race (a real husk in claim range)", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("A", "player2", { -14, 1, -14 }, MAULER) -- too far to deny this round
            State.husks = { husk_1 = { position = { 1.4, 1, 0 }, active = true } }
            State.players.player1.mastery, State.players.player2.mastery = 31, 20
            local AV = board("player1")
            assert.is_true(Endgame.can_claim_relic("M1", "husk_1").valid == true, "PRECONDITION: M1 can claim")
            local v = AV.view(nil, true)
            assert.are.same({}, v.race.me.claims[1].denied_by or {}, "PRECONDITION: nobody denies it")
            State.husks = {}
            local t = v.race and v.race.me.one_win and v.race.me.one_win.text
            assert.is_string(t)
            assert.truthy(t:find("husk_1 by " .. AV.code("M1") .. " (+10) -> you 41, enemy 20", 1, true), t)
        end)
    end)

    -- S189 fix 2 (the verifier's MAJOR-1, MINOR-2, MINOR-3 and its 22 mutations that no example caught): real CARD_DB
    -- rows, relics by EffectRegistry.equip_attachment, Entrap by Legacies.resolve_entrap_the_mind
    describe("S189 fix 2", function()
        local ARTILLERIST = "Conclave Artillerist" -- RNG 10
        local ARCHER = "Deadeye Archer" -- Persist 1
        local SKIRMISHER = "Twinblades Skirmisher" -- Onslaught (2 AP)

        local function race_of(claims, opp)
            return { me = { claims = claims }, opp = { claims = opp or {} } }
        end

        it("MAJOR-1: a claimer that attacks from where it stands keeps its claim (with one defeat)", function()
            card_unit("R1", "player1", { 0, 1, 0 }, ARTILLERIST)
            card_unit("A", "player2", { 8, 1, 0 }, MAULER, 2) -- worth 4: 26 + 10 + 4 = 40
            State.players.player1.mastery, State.players.player2.mastery = 26, 20
            local AV = board("player1")
            local r1, a = AV.code("R1"), AV.code("A")
            local best = nil
            for _, e in ipairs(AV.shot_rows("player1", ids())) do
                if e.target == a and (not best or e.kill > best.kill) then
                    best = e
                end
            end
            assert.is_true(best ~= nil and best.via == "now" and best.unit == r1, "PRECONDITION: R1 shoots A now")
            local w = AV.win_defeats("player1", ids(), nil, race_of({ { husk = "husk_1", by = { r1 } } }))
            assert.is_table(w)
            assert.truthy(
                w.text:find(
                    "husk_1 by " .. r1 .. " (+10) with " .. a .. " 4 -> you 40, enemy 20 (" .. a .. " kill ~",
                    1,
                    true
                ),
                w.text
            )
            assert.truthy(w.text:find("%% by " .. r1 .. "%)"), w.text)
        end)

        it("MAJOR-1: a claimer that charges leaves the claim to the other claimer of that husk, named alone", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("M2", "player1", { -20, 1, 0 }, MAULER)
            card_unit("A", "player2", { 8, 1, 0 }, MAULER, 2)
            State.players.player1.mastery, State.players.player2.mastery = 26, 20
            local AV = board("player1")
            local m1, m2, a = AV.code("M1"), AV.code("M2"), AV.code("A")
            for _, e in ipairs(AV.shot_rows("player1", ids())) do
                assert.is_true(e.unit == m1 and e.via ~= "now", "PRECONDITION: only M1 attacks A, by moving")
            end
            local w = AV.win_defeats("player1", ids(), nil, race_of({ { husk = "husk_1", by = { m1, m2 } } }))
            assert.is_table(w)
            assert.truthy(w.text:find("husk_1 by " .. m2 .. " (+10) with " .. a .. " 4 -> you 40", 1, true), w.text)
            assert.truthy(w.text:find("%% by " .. m1 .. " charge"), w.text)
        end)

        it("MAJOR-1: through the view: the only claimer charging the defeat's target is no win line", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("A", "player2", { 8, 1, 0 }, MAULER, 2)
            State.husks = { husk_1 = { position = { -1.4, 1, 0 }, active = true } }
            State.players.player1.mastery, State.players.player2.mastery = 26, 20
            State.units.A.exhausted = true -- (it cannot come to deny the claim)
            local AV = board("player1")
            assert.is_true(Endgame.can_claim_relic("M1", "husk_1").valid == true, "PRECONDITION: M1 can claim")
            local v = AV.view(nil, true)
            assert.are.same({}, v.race.me.claims[1].denied_by or {}, "PRECONDITION: nobody denies it")
            local rows = AV.shot_rows("player1", ids())
            assert.is_true(#rows > 0 and rows[1].via ~= "now", "PRECONDITION: M1 reaches A only by moving")
            assert.is_nil(v.race.me.one_win, v.race.me.one_win and v.race.me.one_win.text)
            -- the race's own "worth 4+ (after the end-phase claims)" list leaves A out the same way
            for _, d in ipairs(v.race.me.defeats or {}) do
                assert.are_not.equal(AV.code("A"), d.target, "A is no defeat counted with M1's claim")
            end
            -- a second unit (not a claimer) that can attack A: the defeat is counted with the claim, by it only
            card_unit("M2", "player1", { 10, 1, 4 }, MAULER)
            AV = board("player1")
            v = AV.view(nil, true)
            State.husks = {}
            local entry = nil
            for _, d in ipairs(v.race.me.defeats or {}) do
                if d.target == AV.code("A") then
                    entry = d
                end
            end
            assert.is_table(entry, "A counted with the claim")
            assert.is_true(entry.with_claims == true)
            assert.are.same({ AV.code("M2") }, entry.by)
            local t = v.race.me.one_win and v.race.me.one_win.text
            assert.truthy(tostring(t):find("%% by " .. AV.code("M2")), t)
        end)

        it("MINOR-2: one unit in range of two husks makes one claim (through the view)", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("A", "player2", { -20, 1, -20 }, MAULER)
            State.husks = {
                husk_1 = { position = { 1.4, 1, 0 }, active = true },
                husk_2 = { position = { -1.4, 1, 0 }, active = true },
            }
            State.players.player1.mastery, State.players.player2.mastery = 31, 20
            local AV = board("player1")
            assert.is_true(Endgame.can_claim_relic("M1", "husk_1").valid == true, "PRECONDITION: husk_1")
            assert.is_true(Endgame.can_claim_relic("M1", "husk_2").valid == true, "PRECONDITION: husk_2")
            local v = AV.view(nil, true)
            State.husks = {}
            local m1 = AV.code("M1")
            -- the race's total after the claims: 31 + 10, never 31 + 20
            assert.are.equal(41, v.race.me.after_claims.mastery)
            assert.are.equal(1, v.race.me.after_claims.claims)
            local t = v.race.me.one_win and v.race.me.one_win.text
            assert.truthy(tostring(t):find("husk_1 by " .. m1 .. " (+10) -> you 41, enemy 20", 1, true), t)
            assert.truthy(tostring(t):find("not counted: husk_2 (" .. m1 .. " claims one relic only)", 1, true), t)
        end)

        it("MINOR-2: the claims matched to their units (a unit taken by an earlier husk moves to its other)", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("M2", "player1", { 0, 1, 10 }, MAULER)
            card_unit("A", "player2", { -20, 1, -20 }, MAULER)
            State.players.player1.mastery, State.players.player2.mastery = 21, 20
            local AV = board("player1")
            local m1, m2 = AV.code("M1"), AV.code("M2")
            -- husk_1 first takes M1; husk_2 has only M1, so husk_1 goes to M2: two claims, +20
            local claims = { { husk = "husk_1", by = { m1, m2 } }, { husk = "husk_2", by = { m1 } } }
            local n, as = AV.claim_match(claims)
            assert.are.equal(2, n)
            assert.are.same({ m2, m1 }, { as[1], as[2] })
            local w = AV.win_defeats("player1", ids(), nil, race_of(claims))
            assert.truthy(w.text:find("(+20) -> you 41, enemy 20", 1, true), w.text)
            -- one claimer for both: one claim
            assert.are.equal(1, (AV.claim_match({ { by = { m1 } }, { by = { m1 } } })))
            assert.are.equal(0, (AV.claim_match({ { by = { m1 } } }, m1)))
        end)

        it("MINOR-2: the only denier of two husks that one unit is in range of opens one claim", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("E", "player2", { 0, 1, 1.6 }, MAULER) -- engaged with M1: its claims are refused
            State.husks = {
                husk_1 = { position = { 1.4, 1, 0 }, active = true },
                husk_2 = { position = { -1.4, 1, 0 }, active = true },
            }
            State.players.player1.mastery, State.players.player2.mastery = 20, 20
            local AV = board("player1")
            assert.are.equal("unit is engaged", Endgame.can_claim_relic("M1", "husk_1").reason, "PRECONDITION")
            local sd = AV.sole_denier("E")
            State.husks = {}
            assert.is_table(sd)
            assert.are.equal(2, #sd.husks, "PRECONDITION: E alone holds back both")
            assert.are.equal(10, sd.gain)
            assert.truthy(sd.text:find("(+10, one claim per unit)", 1, true), sd.text)
        end)

        it("MINOR-3: the STATS row of a unit with no attack says so, as its staging line does", function()
            card_unit("T", "player1", { 0, 1, 0 }, TOTEM)
            card_unit("M", "player1", { 5, 1, 0 }, MAULER)
            local AV = board("player1")
            local v = AV.view(nil, true)
            local r = row_of(v, AV.code("T"))
            assert.are.equal("no attack", r.pow)
            assert.is_true(r.no_attack == true)
            local rm = row_of(v, AV.code("M"))
            assert.is_nil(rm.no_attack)
            assert.truthy(tostring(rm.pow):find("^h%d+/g%d+/c%d+$"), rm.pow)
        end)

        it("F2c: a move step's gain is read at its landing (an ally's Inspire reaches it there only)", function()
            local function kill_with(totem)
                State.init()
                State.round = 3
                State.current_phase = "action"
                card_unit("M", "player1", { 0, 1, 0 }, BERSERKER)
                card_unit("E", "player2", { 7, 1, 0 }, SIGRITH, 4)
                if totem then
                    card_unit("T", "player1", { 10, 1, 2 }, TOTEM)
                end
                State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
                local AV = board("player1")
                local g = AV.step_gain("M", "E", { 5.4, 1.1, 0 }, { kind = "move", target = "E" })
                assert.is_table(g, "PRECONDITION: an attack from the landing")
                return g.kill
            end
            local without, with = kill_with(false), kill_with(true)
            assert.is_true(with > without, "the aura at the landing counts: " .. with .. " vs " .. without)
        end)

        it("F2g: a landing from which melee and ranged are both legal: the gain is the melee attack", function()
            card_unit("R", "player1", { -5, 1, 0 }, ARTILLERIST)
            card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
            State.current_activation = { unit_id = "R", ap_remaining = 2, ap = 2 }
            local AV = board("player1")
            local land = { 0, 1.1, 0 }
            assert.is_true(AV.attack_ok_from("R", "E", land, "melee") == true, "PRECONDITION: melee there")
            assert.is_true(AV.attack_ok_from("R", "E", land, "ranged") == true, "PRECONDITION: ranged there")
            local g = AV.step_gain("R", "E", land, { kind = "move", target = "E" })
            assert.truthy(g.text:find(AV.code("E") .. " melee x1 from the landing", 1, true), g.text)
        end)

        it("F2i: a move that spends the last AP opens no attack: no gain", function()
            card_unit("M", "player1", { 0, 1, 0 }, BERSERKER)
            card_unit("E", "player2", { 7, 1, 0 }, MAULER, 1)
            State.current_activation = { unit_id = "M", ap_remaining = 1, ap = 2 }
            local AV = board("player1")
            assert.is_nil(AV.step_gain("M", "E", { 5.4, 1.1, 0 }, { kind = "move", target = "E" }))
            -- a free move leaves the AP for the attack
            local g = AV.step_gain("M", "E", { 5.4, 1.1, 0 }, { kind = "move", target = "E", free = true })
            assert.truthy(g.text:find(" melee x1 from the landing", 1, true), g.text)
        end)

        it("F2h: a target that can still Persist: the gain counts its Persist", function()
            card_unit("M", "player1", { 0, 1, 0 }, BERSERKER)
            card_unit("E", "player2", { 7, 1, 0 }, ARCHER, 1)
            State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
            local AV = board("player1")
            local plan = AV.attack_plan("M", "E")
            assert.is_true(plan ~= nil and plan.via == "charge", "PRECONDITION: a charge on E")
            local d3 = { plan.x, 1.1, plan.z }
            assert.is_true(AV.persist_ready("E") == true, "PRECONDITION: E can Persist")
            local ready = AV.step_gain("M", "E", d3, { kind = "charge", target = "E" }).kill
            -- an exhausted unit cannot exhaust to Persist (rules 6.1)
            State.units.E.exhausted = true
            assert.is_false(AV.persist_ready("E") == true, "PRECONDITION: no Persist when exhausted")
            local spent = AV.step_gain("M", "E", d3, { kind = "charge", target = "E" }).kill
            assert.is_true(ready < 0.5 and spent >= 0.5, "Persist ready " .. ready .. ", spent " .. spent)
        end)

        it("F7b: one attacker of both with 1 AP left: no 'both by', the second said so", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("A", "player2", { 1.6, 1, 0 }, MAULER, 2)
            card_unit("B", "player2", { 0, 1, 1.6 }, MAULER, 2)
            State.current_activation = { unit_id = "M1", ap_remaining = 1, ap = 2 }
            State.players.player1.mastery, State.players.player2.mastery = 32, 10
            local AV = board("player1")
            local w = AV.win_defeats("player1", ids())
            assert.are.equal(1, w.pairs, w.text)
            assert.is_nil(w.text:find("both by", 1, true), w.text)
            assert.truthy(
                w.text:find(AV.code("B") .. " only " .. AV.code("M1") .. " can attack it this round", 1, true),
                w.text
            )
        end)

        it("F7c: one attacker, the first target only after a move: no 'both by'", function()
            card_unit("R", "player1", { 0, 1, 0 }, ARTILLERIST)
            card_unit("A", "player2", { -13, 1, 0 }, MAULER, 2) -- a move, then a shot
            card_unit("B", "player2", { 6, 1, 0 }, MAULER, 2) -- a shot from where it stands
            State.players.player1.mastery, State.players.player2.mastery = 32, 10
            local AV = board("player1")
            local via = {}
            for _, e in ipairs(AV.shot_rows("player1", ids())) do
                via[e.target] = e.via
            end
            assert.is_true(via[AV.code("A")] ~= nil and via[AV.code("A")] ~= "now", "PRECONDITION: A after a move")
            assert.are.equal("now", via[AV.code("B")], "PRECONDITION: B now")
            local w = AV.win_defeats("player1", ids())
            assert.are.equal(1, w.pairs, w.text)
            assert.is_nil(w.text:find("both by", 1, true), w.text)
            assert.truthy(w.text:find(AV.code("B") .. " only " .. AV.code("R") .. " can attack it", 1, true), w.text)
        end)

        it("F7e: of two pairings, the one whose smaller kill chance is the larger (50/50 over 90/10)", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("M2", "player1", { 0, 1, 10 }, MAULER)
            card_unit("A", "player2", { 20, 1, 0 }, MAULER)
            card_unit("B", "player2", { -20, 1, 0 }, MAULER)
            State.players.player1.mastery, State.players.player2.mastery = 32, 10
            local AV = board("player1")
            local m1, m2, a, b = AV.code("M1"), AV.code("M2"), AV.code("A"), AV.code("B")
            local function row(u, t, k)
                return { unit = u, target = t, via = "now", kind = "melee", n = 1, kill = k, mean = 5 }
            end
            local rows = { row(m1, a, 90), row(m1, b, 50), row(m2, a, 50), row(m2, b, 10) }
            local w = AV.win_defeats("player1", ids(), rows)
            assert.truthy(
                w.text:find(a .. " kill ~50% by " .. m2 .. "; " .. b .. " kill ~50% by " .. m1, 1, true),
                w.text
            )
        end)

        it("C10: a defeat that wins alone is not repeated in the claims part", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("M2", "player1", { -20, 1, 0 }, MAULER)
            card_unit("S", "player2", { 20, 1, 0 }, SIGRITH) -- a carrier Seeker: 30 + 10 = 40 to 40 - 10
            assert.is_true(EffectRegistry.equip_attachment("S", "Spelleater Mask") ~= false, "PRECONDITION: equip")
            card_unit("A", "player2", { 14, 1, 0 }, MAULER) -- worth 4: 30 + 10 + 4 = 44 to 40
            State.players.player1.mastery, State.players.player2.mastery = 30, 40
            local AV = board("player1")
            local s, a = AV.code("S"), AV.code("A")
            local w = AV.win_defeats("player1", ids(), nil, race_of({ { husk = "husk_1", by = { AV.code("M2") } } }))
            assert.truthy(w.text:find("alone: " .. s .. " 10 carrier", 1, true), w.text)
            local cp = w.text:match("with your claims.*$")
            assert.truthy(cp and cp:find("with " .. a .. " 4", 1, true), w.text)
            assert.is_nil(cp:find("with " .. s, 1, true), cp)
        end)

        it("C11: the enemy's floor at 0 comes before its own claims (5 - 10, then + 10)", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("C", "player2", { 20, 1, 0 }, MAULER)
            assert.is_true(EffectRegistry.equip_attachment("C", "Spelleater Mask") ~= false, "PRECONDITION: equip")
            State.players.player1.mastery, State.players.player2.mastery = 36, 5
            local AV = board("player1")
            local w = AV.win_defeats("player1", ids(), nil, race_of({}, { { husk = "husk_3", by = { AV.code("C") } } }))
            assert.truthy(w.text:find(AV.code("C") .. " 4 carrier (enemy -5) -> you 40, enemy 10", 1, true), w.text)
        end)

        it("W5: no win line outside the action phase", function()
            card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
            card_unit("R", "player2", { 20, 1, 0 }, RAIDER)
            State.players.player1.mastery, State.players.player2.mastery = 34, 10
            local AV = board("player1")
            assert.is_table(AV.win_defeats("player1", ids()), "PRECONDITION: a win in the action phase")
            for _, ph in ipairs({ "end", "setup", "deploy" }) do
                State.current_phase = ph
                assert.is_nil(AV.win_defeats("player1", ids()), ph)
            end
        end)

        it("BH6: behind and attacking: the behind fact said once (the risk words carry it)", function()
            card_unit("M", "player1", { 0, 1, 0 }, BERSERKER, 6)
            card_unit("E", "player2", { 7, 1, 0 }, MAULER, 1)
            -- S246: on the axis behind E (see charge_board above)
            card_unit("B1", "player2", { 14.5, 1, 0 }, BERSERKER)
            card_unit("B2", "player2", { 16, 1, 0 }, BERSERKER)
            State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
            State.players.player1.mastery, State.players.player2.mastery = 20, 30
            local AV = board("player1")
            AV.clock = function()
                return nil
            end
            local plan = AV.attack_plan("M", "E")
            local c = AV.exposure_stop("M", { plan.x, 1.1, plan.z }, 0, { kind = "charge", target = "E" })
            assert.is_table(c)
            local _, n = c.text:gsub("behind on mastery", "")
            assert.are.equal(1, n, c.text)
            assert.truthy(c.text:find("this risk may be worth taking", 1, true), c.text)
        end)

        it("AN3: a unit the seat controls but does not own (Entrap) gets no Andravon's Protection", function()
            card_unit("S", "player1", { 0, 1, 0 }, SIGRITH)
            card_unit("X1", "player2", { 6, 1, 0 }, MAULER)
            EffectRegistry.register_legacy("player1", "Andravon")
            State.players.player1.hand = { MAULER }
            State.current_activation = { unit_id = "S", ap_remaining = 2, ap = 2, skill_usage = {} }
            local ok = Legacies.resolve_entrap_the_mind("player1", "X1")
            local ok_x, t_x, t_s = pcall(function()
                assert.is_true(ok == true, "PRECONDITION: Entrap the Mind took X1")
                assert.is_true(State.units.X1.owner == "player1", "PRECONDITION: controlled")
                local AV = board("player1")
                return AV.exposure_extras("X1"), AV.exposure_extras("S")
            end)
            if Events and Events.off then
                Events.off("legacy:entrap_the_mind:X1")
            end
            if Legacies._entrap_restores then
                Legacies._entrap_restores.X1 = nil
            end
            assert.is_true(ok_x, tostring(t_x))
            assert.is_nil(tostring(t_x):find("Andravon", 1, true), t_x)
            assert.truthy(tostring(t_s):find("your legacy Andravon's Protection", 1, true), t_s)
        end)

        it("H2: an enemy Heal user in reach of the landing is not the seat's heal", function()
            card_unit("B", "player1", { 0, 1, 0 }, BERSERKER, 3)
            card_unit("S", "player2", { 1.6, 1, 0 }, SIGRITH)
            local AV = board("player1")
            assert.is_nil(tostring(AV.exposure_extras("B")):find("Heal", 1, true))
        end)

        it("H5 / H6: the healer acting now heals with its AP left; the moving healer is not its own", function()
            card_unit("S", "player1", { 0, 1, 0 }, SIGRITH, 10)
            card_unit("B", "player1", { 1.6, 1, 0 }, BERSERKER, 3)
            State.units.S.exhausted = true -- (the engine exhausts at activation start)
            State.current_activation = { unit_id = "S", ap_remaining = 2, ap = 2, skill_usage = {} }
            local AV = board("player1")
            local s = AV.code("S")
            -- another unit's step (a push, a granted move): S, acting now, can still Heal it
            local t = tostring(AV.exposure_extras("B"))
            assert.truthy(t:find("heals in reach there: " .. s .. " Heal 3 (acting now)", 1, true), t)
            -- S's own step: not its own healer in the figure's extras
            assert.is_nil(tostring(AV.exposure_extras("S")):find(s .. " Heal", 1, true))
            -- no AP left: no heal
            State.current_activation.ap_remaining = 0
            State.current_activation.ap = 0
            assert.is_nil(tostring(AV.exposure_extras("B")):find("Heal", 1, true))
        end)

        it("R2 / R3 / R4: the reach look: no SPD, a skill not usable now, a 2-AP skill", function()
            card_unit("T", "player1", { 0, 1, 0 }, TOTEM)
            card_unit("S", "player1", { 0, 1, 8 }, SIGRITH)
            card_unit("K", "player1", { 8, 1, 8 }, SKIRMISHER)
            card_unit("E", "player2", { -15, 1, -15 }, MAULER)
            -- (the engine's remaining AP is `ap`: Actions.has_ap)
            State.current_activation = { unit_id = "S", ap_remaining = 0, ap = 0, skill_usage = {} }
            local AV = board("player1")
            assert.is_true(AV.query({ op = "reach", unit = AV.code("T") }).look.stationary == true)
            assert.is_nil(AV.query({ op = "reach", unit = AV.code("S") }).look.stationary)
            local function skill(code, name)
                for _, x in ipairs(AV.query({ op = "reach", unit = code }).look.skills) do
                    if x.name == name then
                        return x
                    end
                end
                return nil
            end
            local heal = skill(AV.code("S"), "Heal")
            assert.is_table(heal)
            assert.is_false(heal.now, "no AP left: not usable now")
            local on = skill(AV.code("K"), "Onslaught")
            assert.is_table(on, "PRECONDITION: the Skirmisher's Onslaught")
            assert.are.equal(2, on.ap)
        end)

        it("U4: a long relic text is cut at 90 characters, said with '...'", function()
            local AV = board("player1")
            local full = AV.relic_note("Spelleater Mask", 1000)
            assert.is_true(#full > 90, "PRECONDITION: a text longer than 90")
            local cut = AV.relic_note("Spelleater Mask")
            assert.are.equal(90, #cut)
            assert.are.equal(full:sub(1, 87) .. "...", cut)
        end)
    end)
end)
