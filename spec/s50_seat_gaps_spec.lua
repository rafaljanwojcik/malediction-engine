-- S50 Stage 1b round 2, Part 2 -- two seat-visible gaps the seat auditor saw.
--
-- P2a -- a SEEKER card dropped in the bid zone. Bridge.detect_zone_card has a
--   seeker fallback (the deploy handlers need it), so the bid branch of
--   onObjectEnterZone used to store and conceal the seeker face-down as a bid;
--   W16 then refused the answer (a bid is "one card from hand",
--   game_rules.md:102) and nothing ever returned the card. Now the bid branch
--   refuses a card that is not in the bidder's hand BEFORE it is stored or
--   concealed, with one amber line, and sends it home to its seeker zone once
--   the dragger lets go (a transform issued on a HELD card is reverted by
--   TTS's drop-snap -- the reason the branch never moves a card directly).
--
-- P2b -- Spirit Master's second click. After the first pick the multi-target
--   accumulator's repaint used to offer every remaining valid unit, so a seat
--   could build {proxy, proxy}, {foe, foe} or {proxy A, a foe only proxy B
--   reaches} and land on a resolver refusal. The repaint now offers only the
--   complementary role that pairs with the first pick
--   (APSkills.spirit_master_second_targets), on both pickers; the callback's
--   membership check still reads the ORIGINAL valid_targets. The HUD prompt
--   says which role goes first.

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
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    if Templates and Templates.reset then
        Templates.reset()
    end
    if Terrain and Terrain.reset then
        Terrain.reset()
    end
    if Spells and Spells.reset then
        Spells.reset()
    end
    if SpellsSwift and SpellsSwift.reset then
        SpellsSwift.reset()
    end
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
    Bidding._die_roll_fn = nil
    Bridge._unit_buttons = {}
end

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
    State._decision_auto_resolver = nil
end)

local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg, color)
        table.insert(lines, { msg = tostring(msg), color = color })
    end
    return lines
end

local function lines_with(lines, needles)
    local found = {}
    for _, l in ipairs(lines) do
        local all = true
        for _, n in ipairs(needles) do
            if not string.find(l.msg, n, 1, true) then
                all = false
                break
            end
        end
        if all then
            table.insert(found, l)
        end
    end
    return found
end

local function is_amber(color)
    return type(color) == "table" and color.r == 1 and color.g == 0.7 and color.b == 0.4
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type
end

-- =========================================================================
-- P2a -- a seeker card dropped in the bid zone
-- =========================================================================

describe("S50 P2a: a seeker card dropped in the bid zone is refused before it is stored", function()
    local lines
    local SEEKER = "Griza, Lingering Wound"
    local real_get

    ---A card object that records its transforms.
    local function card(name, guid, held)
        local o = _tts_mock.make_object({ guid = guid })
        o.type = "Card"
        o.held_by_color = held
        o.getName = function()
            return name
        end
        o.getData = function()
            return {}
        end
        o.moves = {}
        o.rotations = {}
        o.setPositionSmooth = function(p)
            table.insert(o.moves, p)
        end
        o.setRotation = function(r)
            table.insert(o.rotations, r)
        end
        return o
    end

    local function zone()
        local z = _tts_mock.make_object({ guid = "bz_shared" })
        z.getGUID = function()
            return "bz_shared"
        end
        return z
    end

    local function face_down(o)
        for _, r in ipairs(o.rotations) do
            if (r.z or r[3]) == 180 then
                return true
            end
        end
        return false
    end

    before_each(function()
        reset_all()
        lines = capture_prints()
        Bridge._bid_zone_guids = { player1 = "bz_shared", player2 = "bz_shared" }
        Bridge._bid_card_objects = { player1 = nil, player2 = nil }
        Bridge._card_owners = {}
        State.current_phase = "setup"
        State.players.player1.hand = { "Unmake" }
        State.players.player2.hand = { "Twin Flames" }
        State.players.player1.seeker_card = SEEKER
        real_get = _G.getObjectFromGUID
    end)

    after_each(function()
        _G.getObjectFromGUID = real_get
    end)

    ---Route getObjectFromGUID to `o` for its own GUID.
    local function resolvable(o)
        _G.getObjectFromGUID = function(g)
            if g == o.getGUID() then
                return o
            end
            return real_get(g)
        end
    end

    it("not stored, not concealed, no confirm dialog; ONE amber line; the bid prompt stays up", function()
        Bidding.start_setup_bid(function() end)
        local seeker = card(SEEKER, "s50_seeker")
        Bridge._card_owners["s50_seeker"] = "player1"
        resolvable(seeker)
        onObjectEnterZone(zone(), seeker)
        assert.is_nil(Bridge._bid_card_objects.player1, "the seeker card was stored as a bid")
        assert.is_false(face_down(seeker), "the seeker card was concealed face-down")
        assert.is_false(UI_Decision.is_bid_confirm_active(), "a confirm dialog was offered for an illegal bid")
        local hits = lines_with(lines, { SEEKER, "not a card in" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
        local d = State.pending_decision
        assert.are.equal("setup_bid", d and d.type)
        assert.are.equal("player1", d.player_key)
    end)

    it("dropped (not held): it goes straight back to the seeker zone", function()
        Bidding.start_setup_bid(function() end)
        local seeker = card(SEEKER, "s50_seeker")
        Bridge._card_owners["s50_seeker"] = "player1"
        resolvable(seeker)
        onObjectEnterZone(zone(), seeker)
        assert.are.equal(1, #seeker.moves, "the seeker card was not sent home")
    end)

    it("still HELD: nothing moves until the dragger lets go, then it goes home", function()
        Bidding.start_setup_bid(function() end)
        local seeker = card(SEEKER, "s50_seeker", "Red")
        Bridge._card_owners["s50_seeker"] = "player1"
        resolvable(seeker)
        onObjectEnterZone(zone(), seeker)
        assert.are.equal(0, #seeker.moves, "a held card was transformed")
        seeker.held_by_color = nil
        _tts_mock.wait_settle()
        assert.are.equal(1, #seeker.moves, "the released seeker card was not sent home")
    end)

    it("destroyed while still held: the wait retires and nothing touches the dead handle", function()
        Bidding.start_setup_bid(function() end)
        local seeker = card(SEEKER, "s50_seeker", "Red")
        Bridge._card_owners["s50_seeker"] = "player1"
        resolvable(seeker)
        onObjectEnterZone(zone(), seeker)
        seeker.isDestroyed = function()
            return true
        end
        _tts_mock.wait_settle()
        assert.are.equal(0, #seeker.moves, "a destroyed card was moved")
        assert.are.equal(0, _tts_mock.wait_pending(), "the release wait never retired")
    end)

    it("untagged (no ownership evidence): refused and left where it is, face-up", function()
        Bidding.start_setup_bid(function() end)
        local seeker = card(SEEKER, "s50_seeker")
        resolvable(seeker)
        onObjectEnterZone(zone(), seeker)
        assert.is_nil(Bridge._bid_card_objects.player1)
        assert.are.equal(0, #seeker.moves)
        assert.is_false(face_down(seeker))
        assert.are.equal(1, #lines_with(lines, { SEEKER, "not a card in" }))
    end)

    it("(pin) a hand card is still stored, concealed and offered for confirmation", function()
        Bidding.start_setup_bid(function() end)
        local c = card("Unmake", "s50_hand_card")
        resolvable(c)
        onObjectEnterZone(zone(), c)
        assert.are.equal(c, Bridge._bid_card_objects.player1)
        assert.is_true(face_down(c))
        assert.is_true(UI_Decision.is_bid_confirm_active())
        assert.are.equal(0, #lines_with(lines, { "not a card in" }))
        UI_Decision.resolve_bid_confirm("confirm")
        assert.are.equal("player2", State.pending_decision and State.pending_decision.player_key)
    end)
end)

-- =========================================================================
-- P2b -- Spirit Master's second click
-- =========================================================================

describe("S50 P2b: Spirit Master's repaint after the first click offers only the partner role", function()
    local lines
    local painted
    local MELEE_STATS = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 }
    local FOE_STATS = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 0, hp = 20 }

    local function add_unit(id, owner, pos, extra)
        local opts = { unit_id = id, card_name = id, owner = owner, position = pos }
        for k, v in pairs(extra or {}) do
            opts[k] = v
        end
        return State.add_test_unit(opts)
    end

    local real_paint
    -- Optional extra units an example seeds before the picker raises.
    local seed_extra

    before_each(function()
        reset_all()
        lines = capture_prints()
        Combat._die_override = 20
        Combat._die_override_persist = true
        painted = nil
        seed_extra = nil
        real_paint = Bridge.show_attack_target_buttons
        Bridge.show_attack_target_buttons = function(targets, label)
            painted = {}
            for _, t in ipairs(targets or {}) do
                painted[t.unit_id] = true
            end
            return real_paint(targets, label)
        end
    end)

    after_each(function()
        Bridge.show_attack_target_buttons = real_paint
    end)

    ---Griza (the real CARD_DB Spirit Master), Spirit A engaged with foe A,
    ---Spirit B engaged with foe B on her other side.
    local function seed()
        add_unit("s50_griza", "player1", { 0, 1, 0 }, {
            card_name = "Griza, Lingering Wound",
            skills = { { name = "Spirit Master", level = 1 } },
            stats = MELEE_STATS,
        })
        EffectRegistry.register_unit_skills("s50_griza")
        add_unit("s50_sa", "player1", { 2, 1, 0 }, { stats = MELEE_STATS })
        State.units["s50_sa"].spirit_type = true
        add_unit("s50_sb", "player1", { -2, 1, 0 }, { stats = MELEE_STATS })
        State.units["s50_sb"].spirit_type = true
        add_unit("s50_fa", "player2", { 2.5, 1, 0 }, { health = 20, max_health = 20, stats = FOE_STATS })
        add_unit("s50_fb", "player2", { -2.5, 1, 0 }, { health = 20, max_health = 20, stats = FOE_STATS })
        -- An own unit that is NOT a Spirit, in melee reach of foe A: never a
        -- proxy, so never offered.
        add_unit("s50_plain", "player1", { 3, 1, 0 }, { stats = MELEE_STATS })
        if seed_extra then
            seed_extra()
        end
        Engagement.update()
        assert.is_true(Combat.validate_melee_attack("s50_plain", "s50_fa").valid, "fixture")
        assert.is_true(Combat.validate_melee_attack("s50_sa", "s50_fa").valid, "fixture")
        assert.is_false(Combat.validate_melee_attack("s50_sa", "s50_fb").valid, "fixture")
        assert.is_false(Combat.validate_melee_attack("s50_sb", "s50_fa").valid, "fixture")
    end

    local function click(uid)
        onUnitTargetClick(_tts_mock.make_object({ guid = State.units[uid].guid }), "Red", false)
    end

    local function open_activation(uid)
        State.current_phase = "action"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local r = Actions.begin_activation(uid)
        assert.is_true(r and r.valid or false, "fixture: activation")
    end

    local function painted_set(ids)
        local s = {}
        for _, id in ipairs(ids) do
            s[id] = true
        end
        return s
    end

    ---Open the normal picker, or the granted picker for Griza inside a grant.
    local PICKERS = {
        {
            "normal",
            "action_select_skill_target",
            function()
                seed()
                open_activation("s50_griza")
                Phases._action_skill("s50_griza", "Spirit Master")
            end,
        },
        {
            "granted",
            "action_granted_ap_skill_target",
            function()
                add_unit("s50_caster", "player1", { 0, 1, 10 })
                seed()
                open_activation("s50_caster")
                local entry = { unit_id = "s50_griza", action = "ap_action", ap_budget = 2 }
                table.insert(State.current_activation.granted_actions, entry)
                Phases._run_granted_ap_action(entry, function() end)
                State.resolve_decision({ action = "skill", skill_name = "Spirit Master" })
                return entry
            end,
        },
    }

    for _, p in ipairs(PICKERS) do
        local name, dtype, open = p[1], p[2], p[3]

        it(name .. " picker: the first paint offers both roles, all four", function()
            open()
            assert.are.equal(dtype, pending_type())
            assert.are.same(painted_set({ "s50_sa", "s50_sb", "s50_fa", "s50_fb" }), painted)
        end)

        it(name .. " picker: proxy A first -> only the foe A can reach is repainted", function()
            open()
            click("s50_sa")
            assert.are.equal(dtype, pending_type(), "the first click resolved early")
            assert.are.same(painted_set({ "s50_fa" }), painted)
            assert.are.equal(4, #State.pending_decision.context.valid_targets, "valid_targets was narrowed in place")
        end)

        it(name .. " picker: foe B first -> only the proxy that can reach it is repainted", function()
            open()
            click("s50_fb")
            assert.are.same(painted_set({ "s50_sb" }), painted)
        end)

        it(
            name .. " picker: foe A first -> only Spirit A (never Spirit B, nor the non-Spirit ally beside A)",
            function()
                open()
                click("s50_fa")
                assert.are.same(painted_set({ "s50_sa" }), painted)
            end
        )

        ---A Reach foe 2.5in from Spirit A: it can hit A, A cannot hit it -- the
        ---DIRECTION of the pair matters (the resolver runs proxy -> enemy).
        ---Spirit C is base to base with it, so it is a valid target.
        local function seed_reach_foe()
            seed_extra = function()
                add_unit("s50_freach", "player2", { 2, 1, 4 }, {
                    health = 20,
                    max_health = 20,
                    stats = FOE_STATS,
                    skills = { { name = "Reach", level = 1 } },
                })
                EffectRegistry.register_unit_skills("s50_freach")
                add_unit("s50_sc", "player1", { 2, 1, 5.5 }, { stats = MELEE_STATS })
                State.units["s50_sc"].spirit_type = true
            end
        end

        local function assert_reach_fixture()
            assert.is_true(Combat.validate_melee_attack("s50_freach", "s50_sa").valid, "fixture: F reaches A")
            assert.is_false(Combat.validate_melee_attack("s50_sa", "s50_freach").valid, "fixture: A cannot hit F")
            assert.is_true(Combat.validate_melee_attack("s50_sc", "s50_freach").valid, "fixture: C hits F")
        end

        it(name .. " picker: proxy A first -> never a Reach foe that can hit A but A cannot hit", function()
            seed_reach_foe()
            open()
            assert_reach_fixture()
            assert.is_true(painted["s50_freach"] or false, "fixture: F is a valid target (C reaches it)")
            click("s50_sa")
            assert.are.same(painted_set({ "s50_fa" }), painted)
        end)

        it(name .. " picker: the Reach foe first -> only the Spirit that can hit IT", function()
            seed_reach_foe()
            open()
            assert_reach_fixture()
            click("s50_freach")
            assert.are.same(painted_set({ "s50_sc" }), painted)
        end)

        for _, order in ipairs({ { "s50_sa", "s50_fa" }, { "s50_fa", "s50_sa" } }) do
            it(name .. " picker: " .. order[1] .. " then " .. order[2] .. " attacks", function()
                local entry = open()
                click(order[1])
                click(order[2])
                assert.is_true(State.units["s50_fa"].health < 20, "the pair did not resolve")
                if entry then
                    assert.is_true(entry.consumed)
                else
                    assert.are.equal(1, State.current_activation.ap)
                end
                assert.are.equal(0, #lines_with(lines, { "failed" }))
                assert.are.equal(0, #lines_with(lines, { "not a valid target" }))
            end)
        end

        it(name .. " picker: the HUD prompt names the click order", function()
            local texts = {}
            local real_set = _G.UI.setAttribute
            _G.UI.setAttribute = function(id, attr, value)
                if id == "enginePromptText" and attr == "text" then
                    table.insert(texts, value)
                end
                return real_set(id, attr, value)
            end
            finally(function()
                _G.UI.setAttribute = real_set
            end)
            open()
            -- (reset_all unhooks _on_pending_decision, so render the raise
            -- through the real dispatcher; the first click re-renders itself.)
            UI_Decision.show(State.pending_decision)
            local hint = "click the Spirit ally, then the enemy it attacks"
            assert.is_truthy(string.find(texts[#texts] or "", hint, 1, true), tostring(texts[#texts]))
            click("s50_sa")
            assert.is_truthy(string.find(texts[#texts] or "", hint, 1, true), "the repaint dropped the hint")
        end)
    end

    it("(pin) another multi-target skill's repaint is untouched (Sweep keeps every unpicked enemy)", function()
        add_unit("s50_sw", "player1", { 0, 1, 0 }, { skills = { { name = "Sweep", level = 1 } }, stats = MELEE_STATS })
        EffectRegistry.register_unit_skills("s50_sw")
        add_unit("s50_e1", "player2", { 1.5, 1, 0 }, { health = 20, max_health = 20, stats = FOE_STATS })
        add_unit("s50_e2", "player2", { -1.5, 1, 0 }, { health = 20, max_health = 20, stats = FOE_STATS })
        Engagement.update()
        open_activation("s50_sw")
        Phases._action_skill("s50_sw", "Sweep")
        click("s50_e1")
        assert.are.same(painted_set({ "s50_e2" }), painted)
    end)
end)
