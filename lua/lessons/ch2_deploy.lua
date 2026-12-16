-- Lesson chapter 2: Deploy (S244). Round 1 of the scripted game
-- (lua/lessons/drive_setup.lua). Red deploys first (Blue, the initiative
-- holder, lets it):
--   echo: what units cost (Red has 25: Sigrith 10, Knight of Astaris 5,
--   Great Shield 1);
--   stage the seeker card, Confirm; stage the Knight (the glowing hand card),
--   Confirm; Done;
--   place each model from the tray onto its marked spot in the corner,
--   Confirm each;
--   equip Great Shield: drag the card out, click Equip on the Knight,
--   Confirm, Done;
--   watch Blue deploy Auric and Cabra Mauler;
--   watch round 1: the seekers walk twice toward each other, the second
--   units once toward the centre (the lesson moves Red's units too).
-- The chapter ends when round 2's first activation (Blue's) is up.
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    local btn1_on = L.btn1_on
    local PROMPT_BTN1 = { kind = "hud", id = "enginePromptBtn1" }

    local function seeker_name()
        return State.players[L.SEAT] and State.players[L.SEAT].seeker_card
    end
    local function seeker_card()
        return H.card_guid(L.SEAT, seeker_name())
    end
    local function knight_card()
        return H.card_guid(L.SEAT, L.CARDS.red_unit)
    end
    local function item_card()
        return H.card_guid(L.SEAT, L.CARDS.red_item)
    end
    local function knight()
        return H.unit_named(L.SEAT, L.CARDS.red_unit)
    end
    local function guid_is(fn)
        return function(detail)
            return detail.guid ~= nil and detail.guid == fn()
        end
    end
    local function point_at(p)
        return p and { kind = "point", at = { p[1], p[3] } } or nil
    end

    ---"-N echo" where the card was paid for, and a flash of the echo readout
    ---(teaching only). `at` {x, y, z} or a GUID.
    local function echo_pop(ctx, name, at)
        if ctx.mode ~= "teach" then
            return
        end
        local cd = CARD_DB and CARD_DB[name]
        if cd and at then
            L._ptr("pop", at, "-" .. tostring(cd.echo_cost or 0) .. " echo", { r = 1, g = 0.85, b = 0.3 })
        end
        L.hud_flash("enginePlayerInfo")
    end

    ---One view for the whole of paying and placing: the human's half of the
    ---table (the corner, the card row below the battlefield, the trays).
    local function deploy_cam()
        local yaw = H.seat_yaw() or 0
        local f = (yaw > 90 and yaw < 270) and 1 or -1
        return { position = { x = 0, y = 1, z = 10 * f }, pitch = 62, yaw = yaw, distance = 34 }
    end

    local function stage_step(id, title, caption, name_fn, card_fn, extra)
        local s = {
            id = id,
            title = title,
            caption = caption,
            input = "ldrag",
            camera = deploy_cam,
            -- The card goes on the card row BELOW the battlefield (owner,
            -- 2026-12-15); only the model goes into the deployment zone.
            point = function()
                return point_at(H.stage_spot(L.SEAT, card_fn()))
            end,
            allow = { { kind = "pickup", test = guid_is(card_fn) } },
            expect = { check = H.deploy_confirm_up },
            when = function()
                return H.pending("deploy_select", L.SEAT) ~= nil and not H.deploy_confirm_up()
            end,
            do_it = function()
                L.stage(L.SEAT, name_fn(), false)
            end,
            again = 2,
            timeout = 60,
        }
        for k, v in pairs(extra or {}) do
            s[k] = v
        end
        return s
    end

    local function confirm_stage_step(id, name_fn)
        return {
            id = id,
            title = "Confirm",
            caption = "Press Deploy to pay for it.",
            say = "Press Deploy to pay for it.",
            point = PROMPT_BTN1,
            allow = { { kind = "hud", test = btn1_on("deploy_select", "deploy_confirm") } },
            expect = {
                check = function()
                    return H.is_staged(L.SEAT, name_fn()) and not H.deploy_confirm_up()
                end,
            },
            on_exit = function(ctx)
                local p = H.deploy_point(L.SEAT, name_fn())
                echo_pop(ctx, name_fn(), p and { p[1], 1.2, p[3] })
            end,
            when = H.deploy_confirm_up,
            do_it = L.btn1,
        }
    end

    local function place_step(id, title, caption, name_fn, say)
        local function model()
            return H.tray_model(L.SEAT, name_fn())
        end
        return {
            id = id,
            title = title,
            caption = caption,
            say = say,
            camera = deploy_cam,
            point = function()
                return point_at(H.deploy_point(L.SEAT, name_fn()))
            end,
            drag = function()
                local p = H.deploy_point(L.SEAT, name_fn())
                return { piece = model(), to = p and { p[1], p[3] } }
            end,
            allow = { { kind = "pickup", test = guid_is(model) } },
            expect = { check = H.place_confirm_up },
            when = function()
                return H.pending("deploy_place", L.SEAT) ~= nil and not H.place_confirm_up()
            end,
            do_it = function()
                L.place_model(L.SEAT, name_fn(), false)
            end,
            again = 2,
            timeout = 60,
        }
    end

    local function confirm_place_step(id, name_fn)
        return {
            id = id,
            title = "Confirm",
            caption = "Press Confirm placement.",
            say = "Press Confirm placement.",
            point = PROMPT_BTN1,
            allow = { { kind = "hud", test = btn1_on("deploy_place", "place_confirm") } },
            expect = {
                check = function()
                    return H.unit_down(L.SEAT, name_fn()) and not H.place_confirm_up() and H.calm()
                end,
            },
            when = H.place_confirm_up,
            do_it = L.btn1,
        }
    end

    L.define_chapter({
        index = 2,
        written = true,
        expects = {
            "deploy_order",
            "deploy_select",
            "deploy_place",
            "deploy_equip_select",
            "deploy_equip_target",
            "action_select_unit",
            "action_choose_action",
        },
        steps = {
            stage_step(
                "stage_seeker",
                "Pay for your seeker",
                "Units cost echo, what you pay with. Drag your seeker's card\n"
                    .. "onto the marked spot below the battlefield.",
                seeker_name,
                seeker_card,
                {
                    say = "Units cost echo, which is what you pay with. "
                        .. "Drag your seeker's card onto the marked spot below the battlefield.",
                    on_enter = function(ctx)
                        if ctx.mode == "teach" then
                            L.hud_flash("enginePlayerInfo")
                        end
                    end,
                    -- The seeker card lies on the table (its Seeker zone): the
                    -- arrow marks it, the ring marks where it goes.
                    drag = function()
                        local p = H.stage_spot(L.SEAT, seeker_card())
                        return { piece = seeker_card(), to = p and { p[1], p[3] } }
                    end,
                }
            ),
            confirm_stage_step("confirm_seeker", seeker_name),
            stage_step(
                "stage_knight",
                "Pay for a unit",
                "Now a unit from your hand: Knight of Astaris, cost 5.\n"
                    .. "Drag the glowing card onto the marked spot below the battlefield.",
                function()
                    return L.CARDS.red_unit
                end,
                knight_card,
                {
                    highlight = knight_card,
                    say = "Now a unit from your hand: the Knight of Astaris, which costs five. "
                        .. "Drag the glowing card onto the marked spot below the battlefield.",
                }
            ),
            confirm_stage_step("confirm_knight", function()
                return L.CARDS.red_unit
            end),
            {
                id = "done_staging",
                title = "Done paying",
                caption = "That is all you buy this round.\nPress Done staging.",
                say = "That is all you buy this round. Press Done staging.",
                point = PROMPT_BTN1,
                allow = { { kind = "hud", test = btn1_on("deploy_select", false) } },
                expect = {
                    decision = "deploy_select",
                    seat = L.SEAT,
                    value = function(choice)
                        return choice == "done_staging"
                    end,
                },
                when = function()
                    return H.pending("deploy_select", L.SEAT) ~= nil and not H.deploy_confirm_up()
                end,
                do_it = L.btn1,
            },
            place_step(
                "place_seeker",
                "Place Sigrith",
                "Drag Sigrith's model from your tray\nonto the marked spot in your corner.",
                seeker_name,
                "Drag Sigrith's model from your tray onto the marked spot in your corner."
            ),
            confirm_place_step("confirm_place_seeker", seeker_name),
            place_step("place_knight", "Place the Knight", "Now the Knight's model, onto its marked spot.", function()
                return L.CARDS.red_unit
            end, "Now drag the Knight's model onto its marked spot."),
            confirm_place_step("confirm_place_knight", function()
                return L.CARDS.red_unit
            end),
            {
                id = "item",
                title = "Equip an item",
                caption = "Items go on a unit. Great Shield costs 1.\nDrag the glowing card onto the marked spot.",
                say = "Items go on a unit. The Great Shield costs one. Drag the glowing card onto the marked spot.",
                input = "ldrag",
                highlight = item_card,
                point = function()
                    local p = H.xz(knight())
                    if not p then
                        return nil
                    end
                    local f = H.forward_vec()
                    return { kind = "point", at = { p[1] - f[1] * 3, p[2] - f[2] * 3 } }
                end,
                allow = { { kind = "pickup", test = guid_is(item_card) } },
                expect = {
                    check = function()
                        return H.pending("deploy_equip_target", L.SEAT) ~= nil
                    end,
                },
                when = function()
                    return H.pending("deploy_equip_select", L.SEAT) ~= nil
                end,
                do_it = function()
                    L.drop_item(L.SEAT, L.CARDS.red_item, knight())
                end,
                again = 2,
                timeout = 60,
            },
            {
                id = "item_target",
                title = "Choose the Knight",
                caption = "Click Equip above the Knight.",
                say = "Click Equip above the Knight.",
                point = function()
                    return { kind = "unit", unit = knight() }
                end,
                lock = true,
                allow = {
                    {
                        kind = "target",
                        test = guid_is(function()
                            return H.guid(knight())
                        end),
                    },
                },
                expect = { check = H.equip_confirm_up },
                when = function()
                    return H.pending("deploy_equip_target", L.SEAT) ~= nil and not H.equip_confirm_up()
                end,
                do_it = function()
                    L.click_unit_target(knight())
                end,
            },
            {
                id = "item_confirm",
                title = "Confirm",
                caption = "Press Equip. The Knight now carries the shield.",
                say = "Press Equip. The Knight now carries the shield.",
                point = PROMPT_BTN1,
                allow = { { kind = "hud", test = btn1_on(nil, "equip_confirm") } },
                expect = {
                    check = function()
                        return not H.equip_confirm_up() and H.has_item(knight(), L.CARDS.red_item)
                    end,
                },
                on_exit = function(ctx)
                    echo_pop(ctx, L.CARDS.red_item, H.guid(knight()))
                end,
                when = H.equip_confirm_up,
                do_it = L.btn1,
            },
            {
                id = "deploy_done",
                title = "Done",
                caption = "Your deployment is complete.\nPress Done.",
                say = "Your deployment is complete. Press Done.",
                point = PROMPT_BTN1,
                allow = { { kind = "hud", test = btn1_on("deploy_equip_select", false) } },
                -- Complete on the STATE, not only on the answer event: live
                -- 2026-12-14 the Done was answered a moment before this step
                -- was entered (fast-forward), the event was missed, and the
                -- step waited for ever while Blue's prompts got default answers.
                expect = {
                    any = {
                        {
                            decision = "deploy_equip_select",
                            seat = L.SEAT,
                            value = function(choice)
                                return choice == "done"
                            end,
                        },
                        {
                            check = function()
                                local ds = State.deploy_state
                                return State.current_phase ~= "deploy"
                                    or (ds ~= nil and ds.done ~= nil and ds.done[L.SEAT] == true)
                            end,
                        },
                    },
                },
                when = function()
                    return H.pending("deploy_equip_select", L.SEAT) ~= nil
                end,
                do_it = function()
                    if H.pending("deploy_equip_select", L.SEAT) ~= nil then
                        L.btn1()
                    end
                end,
            },
            {
                id = "opp_deploy",
                title = "Blue deploys",
                caption = "Now Blue deploys.",
                camera = function()
                    return H.overview(38, 62)
                end,
                claims = {
                    "deploy_select@player2",
                    "deploy_place@player2",
                    "deploy_equip_select@player2",
                    "deploy_equip_target@player2",
                },
                watch = {
                    {
                        caption = "Blue pays for its seeker Auric and a Cabra Mauler,\nand places them in its corner.",
                        say = "Blue pays for its seeker, Auric, and a Cabra Mauler, and places them in its corner.",
                        act = function()
                            L.keep_driving(L._cur, function(paced)
                                L.deploy_step(L.OPP, L.CARDS.blue_unit, paced)
                            end, function()
                                local d = State.pending_decision
                                return State.current_phase ~= "deploy"
                                    or (d ~= nil and d.player_key ~= L.OPP)
                                    or (H.seeker_down(L.OPP) and H.unit_down(L.OPP, L.CARDS.blue_unit) and d == nil)
                            end, 0.8)
                        end,
                        done = function()
                            return State.current_phase == "action"
                        end,
                        timeout = 90,
                    },
                },
                expect = {
                    check = function()
                        return State.current_phase == "action"
                    end,
                },
                do_it = function() end,
                timeout = 120,
            },
            {
                id = "round1",
                -- The loading bar: this step plays a whole round (measured 16 s of a 46 s jump to chapter 4).
                load_weight = 16,
                title = "Round 1: moving up",
                caption = "Round 1 begins.",
                camera = function()
                    return H.overview(40, 65)
                end,
                claims = { "action_select_unit", "action_choose_action" },
                watch = {
                    {
                        caption = "Every round: Refresh (draw 2, gain echo), Deploy, Action\n"
                            .. "(each unit acts once), End (claim relics).",
                        say = "Every round has four phases. Refresh, where you draw two cards and gain echo. Deploy. "
                            .. "Action, where each unit acts once. And End, where relics are claimed.",
                        pace = 4.0,
                    },
                    {
                        caption = "Round 1. Each unit acts once a round. Blue goes first.\n"
                            .. "This time the lesson moves your units too.",
                        say = "Round one. Each unit acts once a round, and Blue goes first. This time the lesson "
                            .. "moves your units too.",
                        act = function()
                            L.keep_driving(L._cur, L.round1_step, function()
                                return (State.round or 1) >= 2
                            end, 1.2)
                        end,
                        done = function()
                            return H.activation_up(2, L.OPP) and H.calm()
                        end,
                        timeout = 150,
                    },
                },
                expect = {
                    check = function()
                        return H.activation_up(2, L.OPP)
                    end,
                },
                do_it = function() end,
                timeout = 180,
            },
        },
    })
end
