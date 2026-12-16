-- Lesson chapter 4: Charge and position (S244 round B). The scripted game
-- (lua/lessons/drive_setup.lua) after chapter 3: round 2, Sigrith (15 health)
-- beside Auric (15), the Knight of Astaris (Great Shield) and the Cabra Mauler
-- still near their corners; Blue's Mauler and Red's Knight have not acted.
--
--   round 2
--   1. watch: Blue's Cabra Mauler is too far to charge anyone (a charge
--      reaches twice its Speed, 12 inches): it walks twice, to a spot from
--      which Sigrith is in charge reach next round (H.ch4_mauler_spot: the
--      engine's own charge and move checks, probed);
--   2. watch: the lesson ends the Knight's turn (it waits for its charge);
--   3. watch: round 3 begins (draw 2, echo +6; the initiative, deploy and
--      first-activator prompts are the scripted answers: Blue goes first);
--   round 3
--   4. watch: Blue charges Sigrith with the Mauler: the charge, the landing,
--      a forced 5 beside the Mauler: 5 + 3 = 8 short of Defense 15, a graze
--      for 2 (Sigrith 15 -> 13; Andravon's Protection declined, as taught);
--   5. click Activate on the Knight;
--   6. press Charge in the prompt row (enginePromptModeCharge);
--   7. click the green Charge button on Auric (the lane is drawn, armed);
--   8. click Confirm (the same button, now "Confirm"): the Knight charges;
--   9. press R: forced 15 + Accuracy 2 = 17 against Defense 13, a hit for 4
--      (Auric 15 -> 11);
--  10. watch: Auric could strike back (Counterattack) and does not; engaged
--      units cannot simply walk away (a caption: the Knight has no action
--      point left for a Shift, which costs 2);
--  11. End Activation.
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    L.CH4_MAULER_ROLL = 5 -- 5 + Accuracy 3 = 8 < Defense 15: a graze (2)
    L.CH4_KNIGHT_ROLL = 15 -- 15 + Accuracy 2 = 17 >= Defense 13: a hit (4)
    ---A walk of the Mauler: a hair under its Speed 6.
    L.CH4_MAULER_WALK = 5.99

    local PROMPT_BTN1 = { kind = "hud", id = "enginePromptBtn1" }

    -- =====================================================================
    -- Readers (shared with chapter 5)
    -- =====================================================================

    function H.sigrith()
        return H.seeker_uid(L.SEAT)
    end
    function H.auric()
        return H.seeker_uid(L.OPP)
    end
    function H.knight()
        return H.unit_named(L.SEAT, L.CARDS.red_unit)
    end
    function H.mauler()
        return H.unit_named(L.OPP, L.CARDS.blue_unit)
    end

    ---A HUD-click test: the decision `dtype` (any when nil) under button
    ---`button` ("btn1" / "btn2"; nil = a panel button, not the prompt row's).
    function H.hud_click(dtype, button)
        return function(detail)
            return detail.button == button and (dtype == nil or detail.type == dtype)
        end
    end

    ---A test for `allow`: the detail's guid is unit `uid_fn()`'s.
    function H.guid_of(uid_fn)
        return function(detail)
            return detail.guid ~= nil and detail.guid == H.guid(uid_fn())
        end
    end

    ---A camera looking down on a few units from the human's side (steeper
    ---than H.frame: a nearer unit's health bar then does not cover the
    ---Target or Charge button of one behind it).
    function H.top_view(uids, pitch)
        local pts = {}
        for _, uid in ipairs(uids) do
            local p = H.xz(uid)
            if p then
                pts[#pts + 1] = p
            end
        end
        if #pts == 0 then
            return H.overview(34, 70)
        end
        local cx, cz = 0, 0
        for _, p in ipairs(pts) do
            cx, cz = cx + p[1], cz + p[2]
        end
        cx, cz = cx / #pts, cz / #pts
        local span = 0
        for _, p in ipairs(pts) do
            span = math.max(span, H.dist(p, { cx, cz }) * 2)
        end
        return {
            position = { x = cx, y = 1, z = cz },
            pitch = pitch or 72,
            yaw = H.seat_yaw() or 0,
            distance = 14 + span * 1.3,
        }
    end

    ---Run `fn()` with unit `uid` standing at {x, z} (the engine's state only;
    ---put back whatever happens). Returns fn's result, or nil on an error.
    function H.with_position(uid, at, fn)
        local u = State.units and State.units[uid]
        if not (u and u.position and at) then
            return nil
        end
        local was = u.position
        local y = was.y or was[2] or 1
        u.position = { at[1], y, at[2] }
        local ok, r = pcall(fn)
        u.position = was
        return ok and r or nil
    end

    ---The landing of a charge by `uid` on `target` the charge door accepts
    ---(base contact preferred, as the Charge button's), or nil.
    function H.charge_landing(uid, target)
        if not (Movement and Movement.pure_query and Movement.charge_door_landing_any) then
            return nil
        end
        local ok, dest = Movement.pure_query(Movement.charge_door_landing_any, uid, target, { prefer_contact = true })
        if ok and type(dest) == "table" then
            return dest
        end
        return nil
    end

    ---Can `uid` charge `target` from {x, z}? (Movement.validate_charge and a
    ---landing, with the unit moved there for the question only.)
    function H.could_charge_from(uid, target, at)
        return H.with_position(uid, at, function()
            local ok, v = Movement.pure_query(Movement.validate_charge, uid, target)
            if not (ok and type(v) == "table" and v.valid) then
                return false
            end
            return H.charge_landing(uid, target) ~= nil
        end) == true
    end

    ---Is a walk of `uid` from {x, z} `from` to `to` legal (Movement.validate_move)?
    function H.walk_ok(uid, from, to)
        return H.with_position(uid, from, function()
            local ok, v = Movement.pure_query(Movement.validate_move, uid, { to[1], 1, to[2] })
            return ok and type(v) == "table" and v.valid == true
        end) == true
    end

    ---The spots tried for the Mauler's round-2 walk, around Sigrith in the
    ---human's frame: degrees from the human's right toward the far side,
    ---and inches centre to centre. The first is the one measured headless
    ---(spec/s244_lesson_round_b_spec.lua): a straight lane that passes clear
    ---of Auric and lands on Sigrith's far side.
    L.CH4_MAULER_TRIES = {
        { 60, 9 },
        { 60, 10 },
        { 45, 9 },
        { 75, 9 },
        { 60, 8 },
        { 45, 10 },
        { 75, 10 },
        { 30, 10 },
        { 90, 9 },
    }

    ---Where the Mauler ends its round-2 walk: the first spot of
    ---CH4_MAULER_TRIES it reaches in two legal walks, out of every unit's
    ---reach, from which it could charge Sigrith. nil when none passes.
    function H.ch4_mauler_spot()
        local m, s = H.mauler(), H.sigrith()
        local from, sp = H.xz(m), H.xz(s)
        if not (from and sp) then
            return nil
        end
        local r, f = H.right_vec(), H.forward_vec()
        for _, t in ipairs(L.CH4_MAULER_TRIES) do
            local a = math.rad(t[1])
            local dx = r[1] * math.cos(a) + f[1] * math.sin(a)
            local dz = r[2] * math.cos(a) + f[2] * math.sin(a)
            local to = { sp[1] + dx * t[2], sp[2] + dz * t[2] }
            local d = H.dist(from, to)
            local mid = { (from[1] + to[1]) / 2, (from[2] + to[2]) / 2 }
            local clear = true
            for uid, _ in pairs(State.units or {}) do
                if uid ~= m and H.xz(uid) then
                    local gap = H.dist(to, H.xz(uid)) - H.radius(uid) - H.radius(m)
                    if gap < 2 then
                        clear = false
                    end
                end
            end
            -- Clear of every husk too (an end-phase claim is chapter 6's).
            for _, hk in pairs(State.husks or {}) do
                local hp = type(hk) == "table" and hk.position
                if hp and H.dist(to, { hp.x or hp[1], hp.z or hp[3] }) < 3.5 then
                    clear = false
                end
            end
            local edge = math.abs(to[1]) < 14 and math.abs(to[2]) < 14
            if
                clear
                and edge
                and d <= 2 * L.CH4_MAULER_WALK - 0.02
                and H.walk_ok(m, from, mid)
                and H.walk_ok(m, mid, to)
                and H.could_charge_from(m, s, to)
            then
                return to
            end
        end
        return nil
    end

    ---The Mauler's next walk toward ctx.mspot: half way while over one walk
    ---away, then the spot.
    local function mauler_next(ctx)
        if ctx.mspot == nil then
            ctx.mspot = H.ch4_mauler_spot() or false
            if ctx.mspot == false then
                L._say("[Lesson] no clear spot for the Mauler's walk: it walks straight at Sigrith.")
            end
        end
        local m = H.xz(H.mauler())
        if not m then
            return nil
        end
        local to = ctx.mspot
        if not to then
            to = H.toward(H.mauler(), H.sigrith(), L.CH4_MAULER_WALK)
            return to
        end
        if H.dist(m, to) > L.CH4_MAULER_WALK then
            return { (m[1] + to[1]) / 2, (m[2] + to[2]) / 2 }
        end
        return to
    end

    ---Answer a pending action_first_activator with "Blue first", whichever
    ---seat holds the initiative: the prompt's btn1 is "the holder first"
    ---(UI_Decision._show_action_first_activator), so a fixed button word
    ---means a different seat when the initiative changes hands. The answer
    ---is the button that names Blue.
    function H.blue_first()
        local d = H.pending("action_first_activator")
        if not d or H._blue_first_sent == d then
            return
        end
        H._blue_first_sent = d
        local holder = (d.context and d.context.initiative_player) or d.player_key
        if holder == L.OPP then
            L.call("onDecisionBtn1")
        else
            L.call("onDecisionBtn2")
        end
    end

    ---Click Activate on unit `uid` (a player clicks the button over it).
    function L.activate(uid)
        local o = H.obj(uid)
        if o then
            L.call("onUnitActivateClick", o, nil)
        end
    end

    local function opp_walk_beat(caption, say)
        return {
            caption = caption,
            say = say,
            pace = 1.5,
            ready = function()
                return H.pending("action_choose_action", L.OPP) ~= nil and H.calm()
            end,
            act = function(ctx)
                ctx.start = H.xz(H.mauler())
                local to = mauler_next(ctx)
                local o = H.obj(H.mauler())
                if to and o then
                    H.drop_at(o, to[1], to[2], 1.1, nil, ctx.paced)
                end
            end,
            done = function(ctx)
                return H.calm()
                    and ctx.start ~= nil
                    and H.dist(H.xz(H.mauler()), ctx.start) > 1
                    and H.pending("action_choose_action", L.OPP) ~= nil
            end,
            after = function(ctx)
                if ctx.paced and ctx.start then
                    local moved = H.dist(H.xz(H.mauler()), ctx.start)
                    L._ptr("pop", H.guid(H.mauler()), string.format('%.0f"', moved), { r = 1, g = 1, b = 1 })
                end
            end,
        }
    end

    ---Is round `n`'s action phase up with `pk` to choose a unit?
    local function selecting(n, pk)
        return State.current_phase == "action"
            and (State.round or 1) == n
            and H.pending("action_select_unit", pk) ~= nil
            and H.calm()
    end

    local function knight_menu()
        local act = State.current_activation
        return H.pending("action_choose_action", L.SEAT) ~= nil and act ~= nil and act.unit_id == H.knight()
    end

    L.define_chapter({
        index = 4,
        written = true,
        expects = {
            "action_select_unit",
            "action_choose_action",
            "die_roll",
            "andravons_protection",
            "initiative_bid_challenger",
            "deploy_order",
            "deploy_select",
            "deploy_equip_select",
            "action_first_activator",
            "end_phase_claim_order",
        },
        steps = {
            {
                id = "opp_walks",
                title = "Too far to charge",
                caption = "Blue's second unit, the Cabra Mauler, moves up.",
                camera = function()
                    return H.overview(36, 62)
                end,
                claims = { "action_select_unit@player2", "action_choose_action@player2" },
                watch = {
                    {
                        caption = "Blue activates its Cabra Mauler.",
                        say = "Blue activates its Cabra Mauler.",
                        ready = function()
                            return H.pending("action_select_unit", L.OPP) ~= nil and H.calm()
                        end,
                        act = function()
                            L.activate(H.mauler())
                        end,
                        done = function()
                            return H.pending("action_choose_action", L.OPP) ~= nil
                        end,
                    },
                    opp_walk_beat(
                        "A charge reaches 2x Speed (12 here) plus melee reach.\n"
                            .. "Sigrith is further: the Mauler walks instead.",
                        "A charge reaches twice the unit's Speed, twelve inches here, plus its melee reach. "
                            .. "Sigrith is further away, so the Mauler walks instead."
                    ),
                    opp_walk_beat(
                        "It walks again. Next round Sigrith is in its reach.",
                        "It walks again. Next round, Sigrith is within its reach."
                    ),
                    {
                        caption = "Its two action points are spent: its turn ends.",
                        say = "Its two action points are spent, so its turn ends.",
                        pace = 1.5,
                        act = function()
                            if H.pending("action_choose_action", L.OPP) then
                                L.btn1()
                            end
                        end,
                        done = function()
                            return H.pending("action_select_unit", L.SEAT) ~= nil
                        end,
                    },
                },
                expect = {
                    check = function()
                        return H.pending("action_select_unit", L.SEAT) ~= nil
                    end,
                },
                do_it = function() end,
                timeout = 90,
            },
            {
                -- One watched step (fix round: knight_waits and new_round
                -- merged): the lesson activates the Knight and ends its turn,
                -- the round ends, round 3's refresh, Blue first. Who activates
                -- first is answered here, by seat (not by button: the
                -- prompt's buttons are ordered by who holds the initiative,
                -- see H.blue_first).
                id = "round_ends",
                title = "The round ends",
                caption = "The Knight cannot reach a fight this round.",
                camera = function()
                    return H.overview(38, 63)
                end,
                claims = { "action_select_unit@player1", "action_choose_action@player1", "action_first_activator" },
                watch = {
                    {
                        caption = "Your Knight is far from the fight. This turn the lesson\n"
                            .. "activates it and ends its turn for you.",
                        say = "Your Knight is far from the fight. This turn the lesson activates it and ends its "
                            .. "turn for you.",
                        pace = 2.0,
                        ready = function()
                            return H.pending("action_select_unit", L.SEAT) ~= nil and H.calm()
                        end,
                        act = function()
                            L.activate(H.knight())
                        end,
                        done = function()
                            return H.pending("action_choose_action", L.SEAT) ~= nil
                        end,
                    },
                    {
                        pace = 1.5,
                        act = function()
                            if H.pending("action_choose_action", L.SEAT) then
                                L.btn1() -- End Activation
                            end
                        end,
                        done = function()
                            return H.pending("action_choose_action", L.SEAT) == nil
                                and H.pending("action_select_unit", L.SEAT) == nil
                        end,
                    },
                    {
                        caption = "Every unit has acted: a new round. Both draw 2 cards and\n"
                            .. "gain 6 echo. Blue activates first; next, your Knight charges.",
                        say = "Every unit has acted, so a new round begins. Both players draw two cards and gain six "
                            .. "echo. Blue activates first, and then your Knight charges.",
                        pace = 2.0,
                        done = function()
                            H.blue_first()
                            return selecting(3, L.OPP)
                        end,
                        timeout = 90,
                    },
                },
                expect = {
                    check = function()
                        return selecting(3, L.OPP)
                    end,
                },
                do_it = function() end,
                timeout = 150,
            },
            {
                id = "opp_charge",
                title = "Watch a charge",
                caption = "Watch Blue charge.",
                camera = function()
                    return H.top_view({ H.mauler(), H.sigrith(), H.auric() }, 62)
                end,
                opp_die = L.CH4_MAULER_ROLL,
                claims = { "action_select_unit@player2", "action_choose_action@player2", "die_roll@player2" },
                watch = {
                    {
                        caption = "Blue activates the Cabra Mauler again.",
                        say = "Blue activates the Cabra Mauler again.",
                        ready = function()
                            return selecting(3, L.OPP)
                        end,
                        act = function()
                            L.activate(H.mauler())
                        end,
                        done = function()
                            return H.pending("action_choose_action", L.OPP) ~= nil
                        end,
                    },
                    {
                        caption = "Charge on Sigrith: a straight run, up to 2x Speed plus\n"
                            .. "melee reach, then an attack. A charge costs 2 points.",
                        say = "It charges Sigrith: a straight run of up to twice its Speed plus its melee reach, "
                            .. "then an attack. A charge costs two action points.",
                        pace = 2.5,
                        act = function(ctx)
                            ctx.landing = H.charge_landing(H.mauler(), H.sigrith())
                            if ctx.paced then
                                L._ptr("pop", H.guid(H.sigrith()), "Charge!", { r = 0.4, g = 1, b = 0.4 })
                            end
                        end,
                    },
                    {
                        caption = "It runs to Sigrith.",
                        say = "It runs to Sigrith.",
                        pace = 1.5,
                        act = function(ctx)
                            local dest = ctx.landing or H.charge_landing(H.mauler(), H.sigrith())
                            if dest and UI_Decision and UI_Decision.resolve then
                                L._drive(
                                    UI_Decision.resolve,
                                    { action = "charge", destination = dest, click_target = H.sigrith() }
                                )
                            end
                        end,
                        done = function()
                            return H.pending("die_roll", L.OPP) ~= nil and H.calm()
                        end,
                    },
                    {
                        caption = "It rolls 5 + Accuracy 3 = 8, short of Sigrith's Defense 15:\n"
                            .. "a graze, the smaller damage (2).",
                        say = "It rolls five plus Accuracy three, which makes eight, short of Sigrith's Defense of "
                            .. "fifteen. A graze, for the smaller damage, two.",
                        pace = 1.5,
                        act = function(ctx)
                            if ctx.paced then
                                H.die_beside(L.OPP, H.mauler())
                            end
                            L.roll(L.OPP, L.CH4_MAULER_ROLL, ctx.paced)
                        end,
                        done = function()
                            return H.pending("die_roll", L.OPP) == nil and H.calm()
                        end,
                        after = function(ctx)
                            if ctx.paced then
                                L._ptr("pop", H.guid(H.sigrith()), "-2", { r = 1, g = 0.35, b = 0.3 })
                            end
                        end,
                    },
                    {
                        caption = "The charge took both its points: its turn ends.",
                        say = "The charge took both its points, so its turn ends.",
                        pace = 2.0,
                        ready = function()
                            return H.pending("action_choose_action", L.OPP) ~= nil
                                or H.pending("action_select_unit", L.SEAT) ~= nil
                        end,
                        act = function()
                            if H.pending("action_choose_action", L.OPP) then
                                L.btn1()
                            end
                        end,
                        done = function()
                            return selecting(3, L.SEAT)
                        end,
                    },
                },
                expect = {
                    check = function()
                        return selecting(3, L.SEAT)
                    end,
                },
                do_it = function() end,
                timeout = 90,
            },
            {
                id = "activate_knight",
                title = "Activate the Knight",
                caption = "Your turn. Click Activate above your Knight.",
                say = "Your turn. Click Activate above your Knight.",
                point = function()
                    return { kind = "unit", unit = H.knight() }
                end,
                lock = true,
                allow = { { kind = "activate", test = H.guid_of(H.knight) } },
                -- Complete on the state too (round C): an activation answered
                -- a moment before this step opened is not missed.
                expect = {
                    any = {
                        { decision = "action_select_unit", seat = L.SEAT },
                        { check = knight_menu },
                    },
                },
                when = function()
                    return selecting(3, L.SEAT)
                end,
                do_it = function()
                    L.activate(H.knight())
                end,
            },
            {
                id = "charge_mode",
                title = "Charge mode",
                caption = "A charge is a run and an attack in one (2 points).\n" .. "Press Charge in the prompt row.",
                say = "A charge is a run and an attack in one, for two action points. Press Charge in the prompt row.",
                point = { kind = "hud", id = "enginePromptModeCharge" },
                allow = { { kind = "charge_mode" } },
                skip_if = function()
                    return Phases and Phases._action_mode == "charge"
                end,
                expect = {
                    check = function()
                        return Phases and Phases._action_mode == "charge"
                    end,
                },
                when = knight_menu,
                do_it = function()
                    L.call("onToggleChargeMode", nil)
                end,
            },
            {
                id = "charge_pick",
                title = "Pick the target",
                caption = "Green rings show who you can reach.\nClick the green Charge button on Auric.",
                say = "Green rings show who you can reach. Click the green Charge button on Auric.",
                camera = function()
                    return H.top_view({ H.knight(), H.auric(), H.sigrith() }, 66)
                end,
                point = function()
                    return { kind = "unit", unit = H.auric() }
                end,
                lock = true,
                allow = { { kind = "target", test = H.guid_of(H.auric) } },
                expect = {
                    check = function()
                        local a = Bridge and Bridge._charge_armed
                        return a ~= nil and a.target_id == H.auric()
                    end,
                },
                when = function()
                    return knight_menu() and Phases and Phases._action_mode == "charge"
                end,
                do_it = function()
                    L.click_unit_target(H.auric())
                end,
            },
            {
                id = "charge_confirm",
                title = "Confirm the charge",
                caption = "The lane shows the Knight's run. A charge cannot be undone.\n" .. "Click Confirm on Auric.",
                say = "The lane shows the Knight's run. A charge cannot be undone. Click Confirm on Auric.",
                camera = function()
                    return H.top_view({ H.knight(), H.auric(), H.sigrith() }, 66)
                end,
                point = function()
                    return { kind = "unit", unit = H.auric() }
                end,
                lock = true,
                allow = {
                    { kind = "target", test = H.guid_of(H.auric) },
                    { kind = "hud", test = L.btn1_on("action_choose_action", "charge_armed") },
                },
                expect = {
                    decision = "action_choose_action",
                    seat = L.SEAT,
                    value = function(choice)
                        return type(choice) == "table" and choice.action == "charge"
                    end,
                },
                when = function()
                    local a = Bridge and Bridge._charge_armed
                    return knight_menu() and a ~= nil and a.target_id == H.auric()
                end,
                do_it = function()
                    L.click_unit_target(H.auric())
                end,
            },
            {
                id = "charge_roll",
                title = "Roll the charge",
                caption = "Point at your die and press R.\nRoll + Accuracy 2 must reach Auric's Defense 13.",
                say = "Point at your die and press R. Your roll plus Accuracy two must reach Auric's Defense of "
                    .. "thirteen.",
                input = "key:R",
                die = L.CH4_KNIGHT_ROLL,
                roll_at = function()
                    return H.knight(), H.auric()
                end,
                point = { kind = "die", seat = L.SEAT },
                lock = true,
                allow = {
                    {
                        kind = "roll",
                        test = function(detail)
                            return detail.guid ~= nil and detail.guid == H.die_guid(L.SEAT)
                        end,
                    },
                    {
                        kind = "pickup",
                        test = function(detail)
                            return detail.guid ~= nil and detail.guid == H.die_guid(L.SEAT)
                        end,
                    },
                },
                expect = { decision = "die_roll", seat = L.SEAT },
                when = function()
                    return H.pending("die_roll", L.SEAT) ~= nil and H.calm()
                end,
                on_exit = function(ctx)
                    if ctx.mode ~= "ff" then
                        L._ptr("pop", H.guid(H.auric()), "-4", { r = 1, g = 0.35, b = 0.3 })
                    end
                end,
                do_it = function(ctx)
                    L.roll(L.SEAT, L.CH4_KNIGHT_ROLL, ctx.paced)
                end,
            },
            {
                id = "engaged",
                title = "Engaged",
                caption = "15 + 2 = 17: a hit for 4.",
                camera = function()
                    return H.top_view({ H.knight(), H.auric(), H.sigrith(), H.mauler() }, 62)
                end,
                claims = { "retaliation_offer@player2" },
                watch = {
                    {
                        caption = "15 + 2 = 17: a hit for 4. Auric has Counterattack\n"
                            .. "and may strike back; this time it does not.",
                        say = "Fifteen plus two makes seventeen: a hit, for four damage. Auric has Counterattack and "
                            .. "may strike back, but this time it does not.",
                        pace = 2.0,
                        timeout = 8,
                        ready = function()
                            return H.pending("retaliation_offer", L.OPP) ~= nil
                                or H.pending("action_choose_action", L.SEAT) ~= nil
                        end,
                        act = function()
                            if H.pending("retaliation_offer", L.OPP) then
                                L.call("onDecisionBtn2") -- no retaliation
                            end
                        end,
                        done = function()
                            return H.pending("retaliation_offer", L.OPP) == nil and H.calm()
                        end,
                    },
                    {
                        caption = "Within 1 inch of an enemy it can see, a unit is engaged.\n"
                            .. "Walking off gives a free strike; a Shift (2 points) is safe.",
                        say = "A unit within one inch of an enemy it can see is engaged. Walking away gives the "
                            .. "enemy a free strike. A Shift, for two action points, is safe.",
                        pace = 4.5,
                    },
                },
                expect = {
                    check = function()
                        return H.pending("retaliation_offer") == nil and H.pending("die_roll") == nil and H.calm()
                    end,
                },
                do_it = function() end,
                timeout = 60,
            },
            {
                id = "end",
                title = "End the activation",
                caption = "The charge used both action points.\nPress End Activation.",
                say = "The charge used both action points. Press End Activation.",
                point = PROMPT_BTN1,
                skip_if = function()
                    return H.pending("action_choose_action", L.SEAT) == nil
                end,
                allow = { { kind = "hud", test = L.btn1_on("action_choose_action", false) } },
                expect = {
                    decision = "action_choose_action",
                    seat = L.SEAT,
                    value = function(choice)
                        return choice == "end"
                    end,
                },
                when = function()
                    return H.pending("action_choose_action", L.SEAT) ~= nil and H.calm()
                end,
                do_it = L.btn1,
            },
        },
    })
end
