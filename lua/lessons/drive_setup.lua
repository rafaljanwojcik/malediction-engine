-- Lesson chapters 1 (Setup) and 2 (Deploy), drivers only (S244).
--
-- Not taught yet (`written = false`): a lesson that starts at a later chapter
-- plays them out at instant pace -- the fast-forward. Every step performs what
-- a player would do through the SAME global handler the button, the drop or
-- the zone event reaches; what a real player does differently is said at each
-- driver (the report of S244 lists them).
--
-- The script: Red = Sigrith (the human), Blue = Auric (the scripted opponent).
-- TERRAIN ORDER forced Red 20 / Blue 1; both seats Skip rest (no terrain);
-- four husks off the diagonal; both keep their hands; Red bids its cheapest
-- card, Blue its dearest (a tie: Blue's tiebreak roll forced 20); Blue takes
-- the initiative, Red picks corner 4, Blue gets corner 1; each deploys only its
-- seeker, as far forward as its zone allows; Blue activates first. Round 1:
-- each seeker walks twice toward the other. Round 2 opens on Blue's activation:
-- chapter 3 starts there.
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    ---Where the four husks go: off the corner-to-corner diagonal the seekers
    ---walk, at least 10" apart, clear of every deployment zone.
    L.HUSK_SPOTS = { { 0, 10 }, { 10, 0 }, { 0, -10 }, { -10, 0 } }

    ---A round-1 walk: a hair under a seeker's Speed (the engine's own
    ---tolerance is 0.001; the clamp never has to act).
    L.WALK = 4.99

    -- =====================================================================
    -- Readers
    -- =====================================================================

    ---The seat holding the placement turn.
    function H.placement_seat()
        local pl = State.placement
        return (pl and pl.turn == 2) and "player2" or "player1"
    end

    ---A tray husk not yet on the battlefield, or nil.
    function H.free_husk()
        local placed = {}
        for _, h in pairs(State.husks or {}) do
            if h.guid then
                placed[h.guid] = true
            end
        end
        local best = nil
        for guid, _ in pairs(State.husk_tray or {}) do
            if not placed[guid] and (best == nil or guid < best) then
                best = guid
            end
        end
        return best
    end

    ---How many husks are on the battlefield.
    function H.husks_placed()
        local n = 0
        for _, h in pairs(State.husks or {}) do
            if h.guid then
                n = n + 1
            end
        end
        return n
    end

    ---A card object of `pk`'s by name (the hand, else the table), or nil.
    function H.card_obj(pk, name)
        if Bot and Bot.find_card_object and name then
            local ok, o = pcall(Bot.find_card_object, pk, name)
            if ok then
                return o
            end
        end
        return nil
    end

    ---The card of `pk`'s hand with the lowest (or highest) printed echo cost.
    function H.bid_card(pk, dearest)
        local hand = State.players and State.players[pk] and State.players[pk].hand or {}
        local best, best_cost = nil, nil
        for _, name in ipairs(hand) do
            local c = (Bidding and Bidding._echo_cost and Bidding._echo_cost(name)) or 0
            local better = best == nil
                or (dearest and c > best_cost)
                or (not dearest and c < best_cost)
                or (c == best_cost and name < best)
            if better then
                best, best_cost = name, c
            end
        end
        return best
    end

    ---The deployment corner {x, z} of `pk`, or nil before the corner is chosen.
    function H.corner(pk)
        local zone = nil
        if Bridge and Bridge._zone_id_for then
            local ok, z = pcall(Bridge._zone_id_for, pk)
            zone = ok and z or nil
        end
        zone = zone or L.ZONES[pk]
        local c = Config.DEPLOYMENT_CORNERS and Config.DEPLOYMENT_CORNERS[zone]
        if not c then
            return nil
        end
        return { c[1], c[3] }
    end

    ---The deploy point of `pk`'s seeker: on the line from its corner to the
    ---table centre, as far forward as the whole base stays in the zone (checked
    ---with the engine's own Bridge.validate_placement; stepped back until it
    ---passes).
    function H.forward_point(pk, obj, name)
        local c = H.corner(pk)
        if not c then
            return nil
        end
        local len = math.sqrt(c[1] * c[1] + c[2] * c[2])
        local r = 1.15
        if obj and Bridge and Bridge.get_base_radius then
            local ok_g, g = pcall(function()
                return obj.getGUID()
            end)
            local ok_r, rr = pcall(Bridge.get_base_radius, ok_g and g or nil)
            if ok_r and type(rr) == "number" and rr > 0 then
                r = rr
            end
        end
        local zr = Config.DEPLOYMENT_ZONE_RADIUS or 6
        local d = zr - r - 0.05
        while d > 0 do
            local p = { c[1] - c[1] / len * d, 1.1, c[2] - c[2] / len * d }
            local ok = true
            if Bridge and Bridge.validate_placement then
                local okv, legal = pcall(Bridge.validate_placement, pk, p, obj, name)
                ok = okv and legal and true or false
            end
            if ok then
                return p
            end
            d = d - 0.2
        end
        return nil
    end

    ---Is `pk`'s seeker on the battlefield (a unit with a standee)?
    function H.seeker_down(pk)
        local uid = H.seeker_uid(pk)
        return uid ~= nil and H.guid(uid) ~= nil
    end

    ---Is the first activation of round `round` up (seat `pk` selecting)?
    function H.activation_up(round, pk)
        return State.current_phase == "action"
            and (State.round or 1) == round
            and H.pending("action_select_unit", pk) ~= nil
    end

    -- =====================================================================
    -- Drivers
    -- =====================================================================

    ---Press the HUD's first prompt button (Start the Game, Skip rest,
    ---Confirm, I go first, End Activation...). A player clicks it.
    function L.btn1()
        L.call("onDecisionBtn1")
    end

    ---Place one husk: carry it to its spot, drop, Confirm. A player drags it
    ---from the tray and clicks Confirm; the drop handler is the same.
    function L.drive_husk()
        if UI_Decision and UI_Decision._placement_pending then
            L.btn1()
            return
        end
        if State.placement and State.placement.pending_drop then
            return
        end
        local guid = H.free_husk()
        local spot = L.HUSK_SPOTS[H.husks_placed() + 1]
        local obj = guid and getObjectFromGUID and getObjectFromGUID(guid)
        if not (obj and spot) then
            return
        end
        H.drop_at(obj, spot[1], spot[2], 1.2)
        L._after(0.3, function()
            if UI_Decision and UI_Decision._placement_pending then
                L.btn1()
            end
        end)
    end

    ---Bid: the card goes onto the shared bid zone, the zone event fires (TTS
    ---fires it as a card lands; here a separate call, a frame later), then
    ---Confirm. A player drags the card there and clicks Confirm.
    function L.drive_bid(d)
        if UI_Decision and UI_Decision.is_bid_confirm_active and UI_Decision.is_bid_confirm_active() then
            L.btn1()
            return
        end
        local pk = d.player_key
        local name = H.bid_card(pk, pk == L.OPP)
        local card = H.card_obj(pk, name)
        local zone_guid = Bridge and Bridge._bid_zone_guids and Bridge._bid_zone_guids.player1
        local zone = zone_guid and getObjectFromGUID and getObjectFromGUID(zone_guid)
        if not (card and zone) then
            -- No object to carry (a headless table): the decision by name, the
            -- S68 driver's fallback -- said aloud, it is not the drag.
            L._say("[Lesson] bid by name (no card object): " .. tostring(name))
            L._drive(State.resolve_decision, name)
            return
        end
        local zx, zy, zz = 0, 1.5, 0
        pcall(function()
            local p = zone.getPosition()
            zx, zy, zz = p.x or p[1], p.y or p[2], p.z or p[3]
        end)
        -- Each seat's card a little apart (two cards on one spot merge into a deck).
        local off = (pk == "player1") and -3 or 3
        local spot = { zx + off, (zy or 1.5) + 0.5, zz }
        if Bot and Bot.bid_spot then
            local ok, sp = pcall(Bot.bid_spot, pk, { zx, zy, zz })
            if ok and type(sp) == "table" and sp[1] then
                spot = { sp[1], Bot.BID_LAND_Y or 1.2, sp[2] }
            end
        end
        pcall(function()
            card.setPosition(spot)
            card.setRotation({ 0, 180, 180 })
        end)
        L._after(0.3, function()
            if State.pending_decision == d then
                L.call("onObjectEnterZone", zone, card)
            end
            L._after(0.3, function()
                if UI_Decision.is_bid_confirm_active and UI_Decision.is_bid_confirm_active() then
                    L.btn1()
                end
            end)
        end)
    end

    ---Deploy the seeker of the seat whose prompt is up. Staging: the card is
    ---dropped (a player drags it off its zone onto the table), Confirm; then
    ---Done staging. Placing: the seat's standee is claimed from the pool and
    ---flown to the forward point (a player drags it out of the tray), dropped
    ---there, Confirm.
    function L.drive_deploy()
        local d = State.pending_decision
        if type(d) ~= "table" then
            return
        end
        local pk = d.player_key
        local seeker = State.players[pk] and State.players[pk].seeker_card
        if d.type == "deploy_select" then
            if UI_Decision.is_deploy_confirm_active and UI_Decision.is_deploy_confirm_active() then
                L.btn1()
                return
            end
            local staged = State.deploy_state and State.deploy_state.staged and State.deploy_state.staged[pk] or {}
            if H.seeker_down(pk) or #staged > 0 then
                L.btn1() -- Done staging
                return
            end
            local card = H.card_obj(pk, seeker)
            if card then
                L.call("onObjectDrop", nil, card)
                L._after(0.2, function()
                    if UI_Decision.is_deploy_confirm_active and UI_Decision.is_deploy_confirm_active() then
                        L.btn1()
                    end
                end)
            end
        elseif d.type == "deploy_place" then
            if UI_Decision.is_place_confirm_active and UI_Decision.is_place_confirm_active() then
                L.btn1()
                return
            end
            if L._claiming then
                return
            end
            local staged = State.deploy_state and State.deploy_state.staged and State.deploy_state.staged[pk] or {}
            local name = staged[1] and staged[1].card_name
            if not (name and Bridge and Bridge.claim_standee_for_card) then
                return
            end
            local at = H.forward_point(pk, nil, name)
            if not at then
                return
            end
            L._claiming = true
            Bridge.claim_standee_for_card(name, pk, at, function(ok, guid)
                local obj = ok and guid and getObjectFromGUID and getObjectFromGUID(guid) or nil
                if not obj then
                    L._claiming = false
                    return
                end
                L._await(function()
                    return not (Bridge.standee_in_motion and Bridge.standee_in_motion(guid))
                end, function()
                    local p = H.forward_point(pk, obj, name) or at
                    H.drop_at(obj, p[1], p[3], p[2])
                    L._after(0.2, function()
                        L._claiming = false
                        if UI_Decision.is_place_confirm_active and UI_Decision.is_place_confirm_active() then
                            L.btn1()
                        end
                    end)
                end, 10)
            end)
        end
    end

    ---One round-1 activation step of the seat whose prompt is up: Activate the
    ---seeker (a player clicks its Activate button), walk it L.WALK toward the
    ---enemy seeker while it has AP (a player drags it), then End Activation.
    function L.drive_walk()
        local d = State.pending_decision
        if type(d) ~= "table" or not H.calm() then
            return
        end
        local pk = d.player_key
        local other = (pk == "player1") and "player2" or "player1"
        local me, foe = H.seeker_uid(pk), H.seeker_uid(other)
        if d.type == "action_select_unit" then
            local obj = H.obj(me)
            if obj then
                L.call("onUnitActivateClick", obj, nil)
            end
        elseif d.type == "action_choose_action" then
            local act = State.current_activation
            if act and (act.ap or 0) >= 1 then
                local to = H.toward(me, foe, L.WALK)
                local obj = H.obj(me)
                if to and obj then
                    H.drop_at(obj, to[1], to[2], 1.1)
                    return
                end
            end
            L.btn1() -- End Activation
        end
    end

    -- =====================================================================
    -- Chapter 1: Setup
    -- =====================================================================

    L.define_chapter({
        index = 1,
        written = false,
        steps = {
            {
                id = "start_game",
                title = "Start the game",
                caption = "Press Start the Game.",
                expect = {
                    check = function()
                        return H.pending("setup_ready") == nil
                    end,
                },
                when = function()
                    return H.pending("setup_ready") ~= nil
                end,
                do_it = L.btn1,
                claims = { "setup_ready" },
            },
            {
                id = "terrain_order",
                title = "Roll for terrain order",
                caption = "Both players roll a d20.\nThe higher roll places terrain first.",
                -- The rolls are incidental prompts (Lesson.INCIDENTAL, forced by Lesson.DICE).
                expect = {
                    check = function()
                        return Placement and Placement.drops_open and Placement.drops_open() or false
                    end,
                },
                do_it = function() end,
                timeout = 60,
            },
            {
                id = "terrain_skip",
                title = "Skip the terrain",
                caption = "Both players press Skip rest.\nThis lesson plays on an open table.",
                expect = {
                    check = function()
                        local st = State.placement and State.placement.stage
                        return st == "husks" or st == "done"
                    end,
                },
                when = function()
                    return Placement.drops_open()
                        and not (State.placement and State.placement.pending_drop)
                        and not UI_Decision._placement_pending
                end,
                do_it = L.btn1,
                again = 1,
            },
            {
                id = "husks",
                title = "Place the husks",
                caption = "Players take turns placing the four husks.",
                expect = {
                    check = function()
                        local st = State.placement and State.placement.stage
                        return st == "done" or st == nil
                    end,
                },
                when = function()
                    return State.placement and State.placement.stage == "husks"
                end,
                do_it = L.drive_husk,
                again = 1,
                timeout = 60,
            },
            {
                id = "mulligan",
                title = "Keep your hand",
                caption = "Each player may redraw the opening hand once.",
                -- Keep: incidental (btn1). A hand still flying is waited for by the engine.
                expect = {
                    check = function()
                        return H.pending("setup_bid") ~= nil
                    end,
                },
                do_it = function() end,
                timeout = 60,
            },
            {
                id = "setup_bid",
                title = "Bid a card",
                caption = "Both players bid a card from hand.\nThe dearer card wins the bid.",
                expect = {
                    check = function()
                        return State.pending_decision ~= nil
                            and State.pending_decision.type ~= "setup_bid"
                            and State.pending_decision.type ~= "setup_bid_tiebreak_roll"
                    end,
                },
                when = function()
                    return H.pending("setup_bid") ~= nil
                end,
                do_it = function()
                    L.drive_bid(State.pending_decision)
                end,
                claims = { "setup_bid" },
                again = 1.5,
                timeout = 60,
            },
            {
                id = "bid_reward",
                title = "Initiative and corners",
                caption = "The bid winner takes the initiative.\nThe other player picks a corner.",
                -- Both answers are incidental (setup_bid_choice, deployment_zone_choice).
                expect = {
                    check = function()
                        return State.current_phase == "deploy" or H.pending("deploy_order") ~= nil
                    end,
                },
                do_it = function() end,
                timeout = 60,
            },
        },
    })

    -- =====================================================================
    -- Chapter 2: Deploy, and round 1 played out
    -- =====================================================================

    L.define_chapter({
        index = 2,
        written = false,
        steps = {
            {
                id = "deploy_seekers",
                title = "Deploy the seekers",
                caption = "Each player puts its seeker into its corner.",
                expect = {
                    check = function()
                        return H.seeker_down("player1") and H.seeker_down("player2") and State.current_phase == "action"
                    end,
                },
                when = function()
                    return State.current_phase == "deploy"
                end,
                do_it = L.drive_deploy,
                claims = { "deploy_select", "deploy_place" },
                again = 1,
                timeout = 120,
            },
            {
                id = "round1",
                title = "Round 1",
                caption = "Both seekers walk toward each other.",
                expect = {
                    check = function()
                        return H.activation_up(2, L.OPP)
                    end,
                },
                when = function()
                    return State.current_phase == "action" and (State.round or 1) == 1
                end,
                do_it = L.drive_walk,
                claims = { "action_select_unit", "action_choose_action" },
                again = 0.5,
                timeout = 120,
            },
        },
    })
end
