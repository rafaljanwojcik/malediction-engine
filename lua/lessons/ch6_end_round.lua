-- Lesson chapter 6: End of round (S244 round C). The scripted game after
-- chapter 5: round 3 is over. Every unit stands in the fight in the middle
-- (all engaged), so the end of round 3 claims nothing; the claim is taught at
-- the end of round 4, by a unit this chapter brings in:
--
--   1. watch: round 3 ends (no unit by a husk: no claim), round 4 begins:
--      both draw 2 and gain 8 echo;
--   2. the initiative bid: drag Answer the Call (cost 2) onto the bid spot;
--   3. Confirm the bid;
--   4. watch: Blue, the holder, gives up (Forfeit): the human holds the
--      initiative now and deploys first (the deploy-order prompt is the
--      scripted answer: the holder first);
--   5. stage Valcarist Priest (cost 4) on the marked spot in the corner;
--   6. Confirm;  7. Done staging;
--   8. drag the Priest's model from the tray onto the spot;  9. Confirm;
--  10. watch: Blue buys nothing; the human lets Blue activate first (the
--      scripted answer); Auric ends its turn;
--  11. Activate the Priest;
--  12-13. walk it twice to the marked spots, the second beside the husk the
--      human placed in chapter 1 (HUSK_PLAN[2]);
--  14. End Activation;
--  15. watch: the Mauler, Sigrith and the Knight end their turns (the lesson
--      ends the human's two); round 4 ends; the claim order is the scripted
--      answer;
--  16. click Claim over the Priest;
--  17. pick a relic: Select on a face-up relic (or From Deck);
--  18. watch: +10 mastery; the race to 40.
-- Round 5 then begins; its first prompt (Blue's initiative bid) is held by
-- chapter 7 until the lesson ends.
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    L.CH6_BID = "Answer the Call" -- printed cost 2 (Blue forfeits: no contest)
    L.CH6_UNIT = "Valcarist Priest" -- cost 4, Speed 6
    ---The Priest stops this far from the husk's centre (centre to centre):
    ---inside the 1-inch claim reach rim to rim, clear of the husk's base.
    L.CH6_HUSK_GAP = 1.9
    ---A dropped walk counts when it ends this close to its marked spot.
    L.CH6_SPOT_SLACK = 1.5

    local PROMPT_BTN1 = { kind = "hud", id = "enginePromptBtn1" }
    local PROMPT_BTN2 = { kind = "hud", id = "enginePromptBtn2" }

    -- =====================================================================
    -- Readers
    -- =====================================================================

    function H.priest()
        return H.unit_named(L.SEAT, L.CH6_UNIT)
    end

    ---The husk the human placed in chapter 1 (the active husk nearest
    ---HUSK_PLAN[2]): id and {x, z}, or nil.
    function H.ch6_husk()
        local plan = L.HUSK_PLAN and L.HUSK_PLAN[2]
        if not plan then
            return nil
        end
        local best, best_d, best_p = nil, nil, nil
        for id, h in pairs(State.husks or {}) do
            local p = type(h) == "table" and h.position
            if p and h.active ~= false then
                local xz = { p.x or p[1], p.z or p[3] }
                local d = H.dist(xz, plan.at)
                if best_d == nil or d < best_d then
                    best, best_d, best_p = id, d, xz
                end
            end
        end
        return best, best_p
    end

    ---The Priest's deploy spot: in the human's corner, on the line toward
    ---the husk, as far forward as the zone allows ({x, y, z}), or nil.
    function H.ch6_deploy_point()
        local _, hp = H.ch6_husk()
        local c = H.corner(L.SEAT)
        if not (hp and c) then
            return H.deploy_point(L.SEAT, L.CH6_UNIT)
        end
        -- H.arc_point's angle is measured from the corner-to-centre line.
        local to_husk = math.deg(math.atan2(hp[2] - c[2], hp[1] - c[1]))
        local to_centre = math.deg(math.atan2(-c[2], -c[1]))
        return H.arc_point(L.SEAT, to_husk - to_centre, L.CH6_UNIT)
    end

    ---The Priest's two walk spots {m1, m2} ({x, z} each): m2 CH6_HUSK_GAP
    ---from the husk on the line from where the Priest stood before walking,
    ---m1 half way. Fixed once the Priest has walked (L._ch6_from).
    function H.ch6_walk_spots()
        local _, hp = H.ch6_husk()
        local uid = H.priest()
        if not (hp and uid) then
            return nil
        end
        local act = State.current_activation
        local fresh = act and act.unit_id == uid and (act.ap or 0) >= 2
        if fresh or L._ch6_from == nil then
            L._ch6_from = H.xz(uid)
        end
        local s = L._ch6_from
        if not s then
            return nil
        end
        local dx, dz = hp[1] - s[1], hp[2] - s[2]
        local len = math.sqrt(dx * dx + dz * dz)
        if len < L.CH6_HUSK_GAP + 0.1 then
            return { s, s }
        end
        local run = len - L.CH6_HUSK_GAP
        local m1 = { s[1] + dx / len * run / 2, s[2] + dz / len * run / 2 }
        local m2 = { s[1] + dx / len * run, s[2] + dz / len * run }
        return { m1, m2 }
    end

    ---Can the Priest claim the husk now (the engine's own test)?
    function H.ch6_can_claim()
        local id = H.ch6_husk()
        local uid = H.priest()
        if not (id and uid and Endgame and Endgame.can_claim_relic) then
            return false
        end
        local ok, r = pcall(Endgame.can_claim_relic, uid, id)
        return ok and type(r) == "table" and r.valid == true
    end

    ---Does the Priest carry a relic?
    function H.ch6_has_relic()
        local u = State.units and State.units[H.priest() or ""]
        for _, a in ipairs((u and u.attachments) or {}) do
            local cd = CARD_DB and CARD_DB[a]
            if cd and cd.card_type == "relic" then
                return true
            end
        end
        return false
    end

    ---A camera over a few table points {x, z} from the human's side.
    function H.view_points(points, pitch)
        local cx, cz, n = 0, 0, 0
        for _, p in ipairs(points) do
            if p then
                cx, cz, n = cx + p[1], cz + p[2], n + 1
            end
        end
        if n == 0 then
            return H.overview(36, 62)
        end
        cx, cz = cx / n, cz / n
        local span = 0
        for _, p in ipairs(points) do
            if p then
                span = math.max(span, H.dist(p, { cx, cz }) * 2)
            end
        end
        return {
            position = { x = cx, y = 1, z = cz },
            pitch = pitch or 65,
            yaw = H.seat_yaw() or 0,
            distance = 16 + span * 1.2,
        }
    end

    local function corner_view()
        local _, hp = H.ch6_husk()
        local c = H.corner(L.SEAT)
        return H.view_points({ hp, c }, 62)
    end

    ---The first face-up relic with a Select button painted on it: its GUID.
    function H.ch6_relic_button()
        for _, e in ipairs((Bridge and Bridge._unit_buttons) or {}) do
            if e.btn_type == "relic_display" and e.guid then
                return e.guid
            end
        end
        return nil
    end

    local function is_guid(fn)
        return function(detail)
            return detail.guid ~= nil and detail.guid == fn()
        end
    end

    local function priest_guid()
        return H.guid(H.priest())
    end

    local function bid_card()
        return H.card_guid(L.SEAT, L.CH6_BID)
    end

    local function priest_card()
        return H.card_guid(L.SEAT, L.CH6_UNIT)
    end

    local function priest_model()
        return H.tray_model(L.SEAT, L.CH6_UNIT)
    end

    local function point_at3(p)
        return p and { kind = "point", at = { p[1], p[3] } } or nil
    end

    local function priest_menu()
        local act = State.current_activation
        return H.pending("action_choose_action", L.SEAT) ~= nil
            and act ~= nil
            and act.unit_id == H.priest()
            and H.calm()
    end

    ---A walk step of the Priest to walk spot `k` (1 or 2).
    local function walk_step(k, id, title, caption, say)
        local function spot()
            local s = H.ch6_walk_spots()
            return s and s[k]
        end
        local function arrived()
            local p = H.xz(H.priest())
            local act = State.current_activation
            local ap = act and act.unit_id == H.priest() and act.ap or nil
            if k == 2 then
                return H.ch6_can_claim() and (ap == nil or ap <= 0)
            end
            return p ~= nil and spot() ~= nil and H.dist(p, spot()) <= L.CH6_SPOT_SLACK and ap == 1
        end
        return {
            id = id,
            title = title,
            caption = caption,
            say = say,
            camera = corner_view,
            point = function()
                local at = spot()
                return at and { kind = "point", at = at } or nil
            end,
            drag = function()
                return { piece = priest_guid(), to = spot() }
            end,
            lock = true,
            movable = function()
                return { H.priest() }
            end,
            allow = { { kind = "pickup", test = is_guid(priest_guid) } },
            claims = { "action_choose_action@player1" },
            on_event = function(ctx, event, data)
                -- A walk that ended off the marked spot: undone (the HUD's
                -- Undo, btn2) and asked again.
                if event == "decision_set" and type(data) == "table" and data.type == "action_choose_action" then
                    L._await(H.calm, function()
                        if L._cur == nil or L._cur.ctx ~= ctx then
                            return
                        end
                        local act = State.current_activation
                        local walked = act and act.unit_id == H.priest() and (act.ap or 2) <= 2 - k
                        if walked and not arrived() then
                            L._say("Not quite: end on the marked spot. Try again.", { r = 1, g = 0.8, b = 0.4 })
                            L.call("onDecisionBtn2")
                        end
                    end, 10)
                end
            end,
            expect = {
                check = function()
                    return H.calm() and arrived() and H.pending("action_choose_action", L.SEAT) ~= nil
                end,
            },
            when = function()
                return priest_menu() and not arrived()
            end,
            do_it = function()
                -- Once per walk: a driver run again (a Skip pressed twice)
                -- must not spend the next point.
                local act = State.current_activation
                if not (act and act.unit_id == H.priest() and (act.ap or 0) >= 3 - k) or arrived() then
                    return
                end
                local at = spot()
                local o = H.obj(H.priest())
                if at and o then
                    H.drop_at(o, at[1], at[2], 1.1)
                end
            end,
            again = 3,
            timeout = 60,
        }
    end

    ---A watched beat: the lesson activates `uid_fn()` and ends its turn.
    local function wait_beats(pk, uid_fn, caption, say)
        return {
            {
                caption = caption,
                say = say,
                pace = 1.5,
                ready = function()
                    return H.pending("action_select_unit", pk) ~= nil and H.calm()
                end,
                act = function()
                    L.activate(uid_fn())
                end,
                done = function()
                    return H.pending("action_choose_action", pk) ~= nil
                end,
            },
            {
                -- (the caption above stays up)
                pace = 1.0,
                act = function()
                    if H.pending("action_choose_action", pk) then
                        L.btn1() -- End Activation
                    end
                end,
                done = function()
                    return H.pending("action_choose_action", pk) == nil and H.calm()
                end,
            },
        }
    end

    local function concat(...)
        local out = {}
        for _, list in ipairs({ ... }) do
            for _, b in ipairs(list) do
                out[#out + 1] = b
            end
        end
        return out
    end

    local DEPLOY_CLAIMS = { "deploy_select@player1" }

    L.define_chapter({
        index = 6,
        written = true,
        expects = {
            "initiative_bid_challenger",
            "initiative_bid_holder",
            "deploy_order",
            "deploy_select",
            "deploy_place",
            "deploy_equip_select",
            "action_first_activator",
            "action_select_unit",
            "action_choose_action",
            "end_phase_claim_order",
            "relic_claim",
        },
        steps = {
            {
                id = "round_over",
                title = "The round ends",
                caption = "Every unit has acted: round 3 is over.",
                camera = function()
                    return H.overview(40, 65)
                end,
                claims = { "initiative_bid_challenger@player1" },
                watch = {
                    {
                        caption = "At the end of a round, a unit beside a husk claims a relic.\n"
                            .. "Nobody stands by a husk now: no claim this time.",
                        say = "At the end of a round, a unit beside a husk claims a relic. Nobody stands by a husk "
                            .. "now, so there is no claim this time.",
                        pace = 4.0,
                    },
                    {
                        caption = "Round 4: both players draw 2 cards and gain 8 echo.",
                        say = "Round four. Both players draw two cards and gain eight echo.",
                        pace = 2.5,
                        act = function(ctx)
                            if ctx.paced then
                                L.hud_flash("enginePlayerInfo")
                            end
                        end,
                    },
                },
                expect = {
                    check = function()
                        return H.pending("initiative_bid_challenger", L.SEAT) ~= nil
                    end,
                },
                do_it = function() end,
                timeout = 90,
            },
            {
                id = "bid_card",
                title = "Bid for the initiative",
                caption = "The initiative holder decides who goes first.\n"
                    .. "Bid for it: drag the glowing card onto the spot.",
                say = "The initiative holder decides who goes first. Bid for it: drag the glowing card onto the spot.",
                input = "ldrag",
                highlight = bid_card,
                point = function()
                    return point_at3(H.bid_spot(L.SEAT))
                end,
                allow = {
                    { kind = "pickup", test = is_guid(bid_card) },
                    { kind = "zone_enter" },
                },
                claims = { "initiative_bid_challenger@player1" },
                expect = {
                    any = {
                        { check = H.bid_confirm_up },
                        { decision = "initiative_bid_challenger", seat = L.SEAT },
                    },
                },
                when = function()
                    return H.pending("initiative_bid_challenger", L.SEAT) ~= nil and not H.bid_confirm_up()
                end,
                do_it = function()
                    L.bid(L.SEAT, L.CH6_BID)
                end,
                again = 2,
                timeout = 60,
            },
            {
                id = "confirm_bid",
                title = "Confirm the bid",
                caption = "Press Confirm. Answer the Call costs 2.\nThe bid card is used up either way.",
                say = "Press Confirm. Answer the Call costs two. The bid card is used up either way.",
                point = PROMPT_BTN1,
                allow = { { kind = "hud", test = L.btn1_on(nil, "bid_confirm") } },
                claims = { "initiative_bid_challenger@player1" },
                skip_if = function()
                    return H.pending("initiative_bid_challenger", L.SEAT) == nil and not H.bid_confirm_up()
                end,
                expect = {
                    any = {
                        { decision = "initiative_bid_challenger", seat = L.SEAT },
                        {
                            check = function()
                                return H.pending("initiative_bid_challenger", L.SEAT) == nil and not H.bid_confirm_up()
                            end,
                        },
                    },
                },
                when = H.bid_confirm_up,
                do_it = L.btn1,
            },
            {
                id = "opp_forfeits",
                title = "Blue answers",
                caption = "Blue holds the initiative. It may bid back.",
                camera = function()
                    return H.overview(40, 65)
                end,
                claims = { "initiative_bid_holder@player2", "deploy_select@player1" },
                watch = {
                    {
                        caption = "Blue may bid a dearer card to keep the initiative.\nIt gives up instead.",
                        say = "Blue may bid a dearer card to keep the initiative. It gives up instead.",
                        pace = 2.5,
                        ready = function()
                            return H.pending("initiative_bid_holder", L.OPP) ~= nil and H.calm()
                        end,
                        act = function()
                            L.btn1() -- Forfeit
                        end,
                        done = function()
                            return State.initiative == L.SEAT
                        end,
                    },
                    {
                        caption = "You hold the initiative now: you deploy first.",
                        say = "You hold the initiative now, so you deploy first.",
                        pace = 2.5,
                        done = function()
                            return H.pending("deploy_select", L.SEAT) ~= nil and H.calm()
                        end,
                    },
                },
                expect = {
                    check = function()
                        return State.initiative == L.SEAT and H.pending("deploy_select", L.SEAT) ~= nil
                    end,
                },
                do_it = function() end,
                timeout = 90,
            },
            {
                id = "stage_priest",
                title = "Deploy a new unit",
                caption = "New units deploy in your corner (later also beside your\n"
                    .. "units). Drag Valcarist Priest (cost 4) onto the spot.",
                say = "New units deploy in your corner, and later also beside your units. Drag the Valcarist Priest, "
                    .. "which costs four, onto the spot.",
                input = "ldrag",
                camera = corner_view,
                highlight = priest_card,
                point = function()
                    return point_at3(H.ch6_deploy_point())
                end,
                allow = { { kind = "pickup", test = is_guid(priest_card) } },
                claims = DEPLOY_CLAIMS,
                expect = { check = H.deploy_confirm_up },
                when = function()
                    return H.pending("deploy_select", L.SEAT) ~= nil and not H.deploy_confirm_up()
                end,
                do_it = function()
                    local card = H.card_obj(L.SEAT, L.CH6_UNIT)
                    local at = H.ch6_deploy_point()
                    if card and at then
                        H.drop_at(card, at[1], at[3], 1.5)
                        return
                    end
                    L._say("[Lesson] staged by name (no card object): " .. L.CH6_UNIT)
                    L._drive(State.resolve_decision, { card_name = L.CH6_UNIT, position = at })
                end,
                again = 2,
                timeout = 60,
            },
            {
                -- Fix round: the deploy was taught in chapter 2; here the
                -- lesson presses its buttons and places the model (watched).
                id = "priest_down",
                title = "The Priest arrives",
                caption = "The lesson does the rest of the deploy for you.",
                camera = corner_view,
                claims = { "deploy_select@player1", "deploy_place@player1" },
                watch = {
                    {
                        caption = "The lesson does the rest, as in chapter 2: Confirm (pay 4),\n"
                            .. "Done staging, then the model goes on the spot.",
                        say = "The lesson does the rest, as in chapter two. It confirms and pays four, presses Done "
                            .. "staging, and puts the model on the spot.",
                        pace = 2.5,
                        ready = H.deploy_confirm_up,
                        act = L.btn1, -- Confirm: pay for it
                        done = function()
                            return H.is_staged(L.SEAT, L.CH6_UNIT) and not H.deploy_confirm_up()
                        end,
                        after = function(ctx)
                            if ctx.paced then
                                L.hud_flash("enginePlayerInfo")
                            end
                        end,
                    },
                    {
                        pace = 1.0,
                        ready = function()
                            return H.pending("deploy_select", L.SEAT) ~= nil and not H.deploy_confirm_up()
                        end,
                        act = L.btn1, -- Done staging
                        done = function()
                            return H.pending("deploy_place", L.SEAT) ~= nil
                        end,
                    },
                    {
                        pace = 1.0,
                        ready = function()
                            return H.pending("deploy_place", L.SEAT) ~= nil and not H.place_confirm_up()
                        end,
                        act = function(ctx)
                            local at = H.ch6_deploy_point()
                            local g = priest_model()
                            if at and g then
                                L.carry(g, { at[1], at[3] }, 1.1, ctx.paced)
                                return
                            end
                            L.place_model(L.SEAT, L.CH6_UNIT, ctx.paced)
                        end,
                        done = H.place_confirm_up,
                    },
                    {
                        pace = 1.0,
                        act = function()
                            if H.place_confirm_up() then
                                L.btn1() -- Confirm placement
                            end
                        end,
                        done = function()
                            return H.unit_down(L.SEAT, L.CH6_UNIT) and not H.place_confirm_up() and H.calm()
                        end,
                    },
                },
                expect = {
                    check = function()
                        return H.unit_down(L.SEAT, L.CH6_UNIT) and not H.place_confirm_up()
                    end,
                },
                do_it = function() end,
                timeout = 90,
            },
            {
                id = "opp_turn",
                title = "Blue's turn",
                caption = "Blue buys nothing this round.",
                camera = function()
                    return H.overview(40, 65)
                end,
                claims = { "action_select_unit@player2", "action_choose_action@player2" },
                watch = concat({
                    {
                        caption = "Blue buys nothing. With the initiative you may go first;\n"
                            .. "here you let Blue start.",
                        say = "Blue buys nothing. With the initiative you may go first, but here you let Blue start.",
                        pace = 3.0,
                        done = function()
                            return H.pending("action_select_unit", L.OPP) ~= nil and H.calm()
                        end,
                        timeout = 60,
                    },
                }, wait_beats(
                    L.OPP,
                    H.auric,
                    "Blue chooses to end Auric's turn.",
                    "Blue chooses to end Auric's turn."
                )),
                expect = {
                    check = function()
                        return H.pending("action_select_unit", L.SEAT) ~= nil and H.calm()
                    end,
                },
                do_it = function() end,
                timeout = 90,
            },
            {
                id = "activate_priest",
                title = "Activate the Priest",
                caption = "The husk you placed is near your corner.\nClick Activate above the Priest.",
                say = "The husk you placed is near your corner. Click Activate above the Priest.",
                camera = corner_view,
                point = function()
                    return { kind = "unit", unit = H.priest() }
                end,
                lock = true,
                allow = { { kind = "activate", test = is_guid(priest_guid) } },
                expect = {
                    any = {
                        { decision = "action_select_unit", seat = L.SEAT },
                        { check = priest_menu },
                    },
                },
                when = function()
                    return H.pending("action_select_unit", L.SEAT) ~= nil and H.calm()
                end,
                do_it = function()
                    L.activate(H.priest())
                end,
            },
            walk_step(
                1,
                "walk1",
                "Walk to the husk",
                "Drag the Priest onto the marked spot (one move).",
                "Drag the Priest onto the marked spot. That is one move."
            ),
            walk_step(
                2,
                "walk2",
                "Beside the husk",
                "Again, onto the spot by the husk: within 1 inch of it,\nnot engaged, no enemy that close.",
                "Again, onto the spot by the husk. It must end within one inch of the husk, "
                    .. "not engaged, with no enemy that close."
            ),
            {
                id = "end_priest",
                title = "End the activation",
                caption = "Both points spent. Press End Activation.",
                say = "Both points are spent. Press End Activation.",
                point = PROMPT_BTN1,
                skip_if = function()
                    return not priest_menu()
                end,
                allow = { { kind = "hud", test = L.btn1_on("action_choose_action", false) } },
                expect = {
                    any = {
                        {
                            decision = "action_choose_action",
                            seat = L.SEAT,
                            value = function(choice)
                                return choice == "end"
                            end,
                        },
                        {
                            check = function()
                                local act = State.current_activation
                                return act == nil or act.unit_id ~= H.priest()
                            end,
                        },
                    },
                },
                when = priest_menu,
                do_it = L.btn1,
            },
            {
                id = "round4_ends",
                title = "Round 4 ends",
                caption = "The other units end their turns.",
                camera = function()
                    return H.overview(40, 65)
                end,
                claims = {
                    "action_select_unit@player1",
                    "action_choose_action@player1",
                    "action_select_unit@player2",
                    "action_choose_action@player2",
                },
                watch = concat(
                    wait_beats(L.OPP, H.mauler, "The Mauler ends its turn.", "The Mauler ends its turn."),
                    wait_beats(
                        L.SEAT,
                        H.sigrith,
                        "This round the lesson ends Sigrith's turn for you,",
                        "This round the lesson ends Sigrith's turn for you."
                    ),
                    wait_beats(
                        L.SEAT,
                        H.knight,
                        "and the Knight's. Round 4 ends.",
                        "And the Knight's turn too. Round four ends."
                    ),
                    {
                        {
                            caption = "The end of the round: your Priest claims a relic.",
                            say = "At the end of the round, your Priest claims a relic.",
                            pace = 1.5,
                            done = function()
                                return H.pending("relic_claim", L.SEAT) ~= nil and H.calm()
                            end,
                            timeout = 60,
                        },
                    }
                ),
                expect = {
                    check = function()
                        return H.pending("relic_claim", L.SEAT) ~= nil
                    end,
                },
                do_it = function() end,
                timeout = 120,
            },
            {
                id = "claim",
                title = "Claim the relic",
                caption = "A unit that can claim must claim.\nClick Claim above the Priest.",
                say = "A unit that can claim must claim. Click Claim above the Priest.",
                camera = corner_view,
                point = function()
                    return { kind = "unit", unit = H.priest() }
                end,
                allow = { { kind = "claim", test = is_guid(priest_guid) } },
                expect = {
                    any = {
                        {
                            check = function()
                                return UI_Decision
                                    and UI_Decision.get_relic_claim_sub_step
                                    and UI_Decision.get_relic_claim_sub_step() == "source"
                            end,
                        },
                        { check = H.ch6_has_relic },
                    },
                },
                when = function()
                    return H.pending("relic_claim", L.SEAT) ~= nil and H.calm()
                end,
                do_it = function()
                    local o = H.obj(H.priest())
                    if o then
                        L.call("onClaimUnitClick", o, nil)
                    end
                end,
            },
            {
                id = "relic_pick",
                title = "Pick a relic",
                caption = "Click Select on a face-up relic\n(or From Deck for the top card).",
                say = "Click Select on a face up relic, or From Deck for the top card.",
                point = function()
                    local g = H.ch6_relic_button()
                    if g then
                        return { kind = "object", guid = g }
                    end
                    return PROMPT_BTN2
                end,
                allow = {
                    { kind = "relic" },
                    {
                        kind = "hud",
                        test = function(detail)
                            return detail.button == "btn2" and detail.type == "relic_claim"
                        end,
                    },
                },
                expect = {
                    any = {
                        { decision = "relic_claim", seat = L.SEAT },
                        { check = H.ch6_has_relic },
                    },
                },
                when = function()
                    return H.pending("relic_claim", L.SEAT) ~= nil
                        and UI_Decision.get_relic_claim_sub_step
                        and UI_Decision.get_relic_claim_sub_step() == "source"
                end,
                do_it = function()
                    local g = H.ch6_relic_button()
                    local o = g and getObjectFromGUID and getObjectFromGUID(g)
                    if o then
                        L.call("onRelicDisplayClick", o, nil)
                    else
                        L.call("onDecisionBtn2") -- From Deck
                    end
                end,
            },
            {
                id = "mastery",
                title = "Mastery",
                caption = "A claimed relic is worth 10 mastery.",
                camera = corner_view,
                claims = { "initiative_bid_challenger@player2" },
                watch = {
                    {
                        caption = "A relic is worth 10 mastery, a defeated enemy its cost.\n"
                            .. "At a round's end, 40 or more wins (the higher score if both).",
                        say = "A relic is worth ten mastery, and a defeated enemy is worth its cost. At the end of a "
                            .. "round, forty or more wins. If both players have that much, the higher score wins.",
                        pace = 4.5,
                        act = function(ctx)
                            if ctx.paced then
                                L._ptr("pop", priest_guid(), "+10 mastery", { r = 1, g = 0.85, b = 0.3 })
                                L.hud_flash("enginePlayerInfo")
                            end
                        end,
                    },
                    {
                        caption = "A relic also gives its carrier power, but if the carrier\n"
                            .. "is defeated, you lose 10 mastery.",
                        say = "A relic also gives its carrier power. But if the carrier is defeated, you lose ten "
                            .. "mastery.",
                        pace = 4.0,
                    },
                },
                expect = { check = H.ch6_has_relic },
                do_it = function() end,
                timeout = 60,
            },
        },
    })

    L.PLAN = L.PLAN or {}
    L.PLAN[6] = nil
end
