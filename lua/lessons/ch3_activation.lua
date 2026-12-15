-- Lesson chapter 3: Your activation (S244). Round 2 of the scripted game
-- (lua/lessons/drive_setup.lua): after round 1 the seekers stand about 13
-- inches apart (centre to centre), and Blue (Auric) activates first.
--
--   1. watch: the opponent activates Auric and walks it twice (2 action
--      points, 2 moves) to a spot to the front-right of Sigrith as the human
--      sees it, 2 inches rim to rim -- out of reach, so no attack; its turn
--      ends;
--   2. click Activate on Sigrith;
--   3. drag Sigrith straight ahead onto the marked spot BESIDE Auric (same
--      depth, on Auric's left: Sigrith's health bar never covers Auric's
--      Target button; a drop that ends out of reach is undone and asked
--      again);
--   4. click Target on Auric;
--   5. press R: the die has come next to Sigrith; forced 15 -- 15 +
--      Accuracy 5 = 20 against Defense 13, a hit for 5;
--   6. watch: Auric's Counterattack: the opponent takes the offer and rolls a
--      forced 3 beside Auric -- 3 + 4 = 7 against Defense 15, a graze for 3;
--   7. Andravon's Protection (Sigrith's legacy) offers to stop 3 damage for a
--      discarded card: the human presses Decline (one click on a button
--      already taught; a discard would cost a card chapter 5 relies on);
--      Sigrith takes 3;
--   8. press End Activation (skipped when the engine already ended it).
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    L.CH3_HIT_ROLL = 15
    L.CH3_COUNTER_ROLL = 3
    ---Auric ends its walk this far from Sigrith, rim to rim (out of the
    ---1-inch reach: no attack, no engagement).
    L.CH3_AURIC_GAP = 2.0

    local function sig()
        return H.seeker_uid(L.SEAT)
    end
    local function auric()
        return H.seeker_uid(L.OPP)
    end

    ---Where Auric's walk ends: beside-and-ahead of Sigrith as the human sees
    ---it -- to the right by a contact distance, ahead by enough to leave
    ---CH3_AURIC_GAP rim to rim. Sigrith then reaches Auric's left side by
    ---walking straight ahead.
    function H.ch3_auric_spot()
        local s = H.xz(sig())
        if not s then
            return nil
        end
        local rs, ra = H.radius(sig()), H.radius(auric())
        local off = rs + ra + 0.2
        local far = rs + ra + L.CH3_AURIC_GAP
        local h = math.sqrt(math.max(far * far - off * off, 0))
        local r, f = H.right_vec(), H.forward_vec()
        return { s[1] + r[1] * off + f[1] * h, s[2] + r[2] * off + f[2] * h }
    end

    ---Auric's next walk: halfway to its spot while that is over one move
    ---away, then the spot.
    local function auric_next(ctx)
        ctx.auric_to = ctx.auric_to or H.ch3_auric_spot()
        local a, to = H.xz(auric()), ctx.auric_to
        if not (a and to) then
            return nil
        end
        local d = H.dist(a, to)
        if d > 4.99 then
            return { (a[1] + to[1]) / 2, (a[2] + to[2]) / 2 }
        end
        return to
    end

    ---The marked spot: in base contact with Auric (0.2 inch apart), beside it
    ---as the human sees it.
    local function contact_spot()
        return H.contact_spot(sig(), auric(), 0.2, "side")
    end

    local function is_guid(uid_fn)
        return function(detail)
            return detail.guid ~= nil and detail.guid == H.guid(uid_fn())
        end
    end

    local function opp_walk_beat(caption, say)
        return {
            caption = caption,
            say = say,
            claims = { "action_choose_action" },
            pace = 1.5,
            act = function(ctx)
                ctx.start = H.xz(auric())
                local to = auric_next(ctx)
                local o = H.obj(auric())
                if to and o then
                    H.drop_at(o, to[1], to[2], 1.1, nil, ctx.paced)
                end
            end,
            done = function(ctx)
                return H.calm() and ctx.start ~= nil and H.dist(H.xz(auric()), ctx.start) > 1
            end,
            after = function(ctx)
                if ctx.paced and ctx.start then
                    local moved = H.dist(H.xz(auric()), ctx.start)
                    L._ptr("pop", H.guid(auric()), string.format('%.0f"', moved), { r = 1, g = 1, b = 1 })
                end
            end,
        }
    end

    L.define_chapter({
        index = 3,
        written = true,
        expects = { "action_select_unit", "action_choose_action", "die_roll", "andravons_protection" },
        on_start = function()
            local gap = H.rim_gap(sig(), auric())
            if gap ~= math.huge and gap > 18 then
                L._say(
                    "[Lesson] The seekers stand "
                        .. string.format("%.1f", gap)
                        .. " inches apart: too far for this chapter."
                )
            end
        end,
        steps = {
            {
                id = "watch_opponent",
                title = "Watch your opponent",
                caption = "Your opponent goes first this round.",
                camera = function()
                    return H.overview(34, 60)
                end,
                watch = {
                    {
                        caption = "It clicks Activate on Auric, its seeker.\n"
                            .. "A unit acts once a round, with 2 action points.",
                        say = "Blue clicks Activate on Auric, its seeker. A unit acts once a round, with two action "
                            .. "points.",
                        claims = { "action_select_unit", "action_choose_action" },
                        ready = function()
                            return H.pending("action_select_unit", L.OPP) ~= nil
                        end,
                        act = function()
                            local o = H.obj(auric())
                            if o then
                                L.call("onUnitActivateClick", o, nil)
                            end
                        end,
                        done = function()
                            return H.pending("action_choose_action", L.OPP) ~= nil
                        end,
                    },
                    opp_walk_beat(
                        "Auric walks up to its Speed, 5 inches.\nOne move costs one action point.",
                        "Auric walks up to its Speed, five inches. One move costs one action point."
                    ),
                    opp_walk_beat("It walks again with its second point.", "It walks again with its second point."),
                    {
                        caption = "No points left, and you are out of reach:\nits turn ends. Now it is yours.",
                        say = "No points are left, and you are out of reach, so its turn ends. Now it is yours.",
                        claims = { "action_choose_action" },
                        pace = 2.0,
                        act = function()
                            if H.pending("action_choose_action", L.OPP) then
                                L.call("onDecisionBtn1")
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
                timeout = 60,
            },
            {
                id = "activate",
                title = "Activate Sigrith",
                caption = "Click Activate above Sigrith, your seeker.",
                say = "Click Activate above Sigrith, your seeker.",
                point = function()
                    return { kind = "unit", unit = sig() }
                end,
                lock = true,
                allow = { { kind = "activate", test = is_guid(sig) } },
                expect = { decision = "action_select_unit", seat = L.SEAT },
                do_it = function()
                    local o = H.obj(sig())
                    if o then
                        L.call("onUnitActivateClick", o, nil)
                    end
                end,
            },
            {
                id = "move",
                title = "Move beside Auric",
                caption = "Drag Sigrith onto the marked spot beside Auric.\nA move costs 1 action point.",
                say = "Drag Sigrith onto the marked spot beside Auric. A move costs one action point.",
                point = function()
                    local at = contact_spot()
                    return at and { kind = "point", at = at } or nil
                end,
                drag = function()
                    return { piece = H.guid(sig()), to = contact_spot() }
                end,
                lock = true,
                movable = function()
                    return { sig() }
                end,
                allow = { { kind = "pickup", test = is_guid(sig) } },
                claims = { "action_choose_action" },
                on_event = function(ctx, event, data)
                    -- A move that ended out of reach: undone (the HUD's Undo,
                    -- btn2) and asked again.
                    if event == "decision_set" and type(data) == "table" and data.type == "action_choose_action" then
                        L._await(H.calm, function()
                            if L._cur == nil or L._cur.ctx ~= ctx then
                                return
                            end
                            local act = State.current_activation
                            if act and (act.ap or 2) < 2 and not H.in_reach(sig(), auric()) then
                                L._say(
                                    "Not quite: Sigrith must end beside Auric. Try again.",
                                    { r = 1, g = 0.8, b = 0.4 }
                                )
                                L.call("onDecisionBtn2")
                            end
                        end, 10)
                    end
                end,
                expect = {
                    check = function()
                        return H.calm()
                            and H.in_reach(sig(), auric())
                            and H.pending("action_choose_action", L.SEAT) ~= nil
                    end,
                },
                do_it = function()
                    local at = contact_spot()
                    local o = H.obj(sig())
                    if at and o then
                        H.drop_at(o, at[1], at[2], 1.1)
                    end
                end,
            },
            {
                id = "target",
                title = "Attack Auric",
                caption = "Click Target above Auric to attack it (1 action point).\n"
                    .. "The bar over a unit shows its Health.",
                say = "Click Target above Auric to attack it, for one action point. The bar over a unit shows its "
                    .. "Health.",
                point = function()
                    return { kind = "unit", unit = auric() }
                end,
                lock = true,
                allow = { { kind = "target", test = is_guid(auric) } },
                expect = {
                    decision = "action_choose_action",
                    seat = L.SEAT,
                    value = function(choice)
                        return type(choice) == "table" and choice.action == "attack"
                    end,
                },
                do_it = function()
                    local o = H.obj(auric())
                    if o then
                        L.call("onUnitTargetClick", o, nil)
                    end
                end,
            },
            {
                id = "roll",
                title = "Roll to hit",
                caption = "Point at your die and press R.\nRoll + Accuracy 5 must reach Auric's Defense 13.",
                say = "Point at your die and press R. Your roll plus Accuracy five must reach Auric's Defense of "
                    .. "thirteen.",
                input = "key:R",
                die = L.CH3_HIT_ROLL,
                roll_at = function()
                    return sig(), auric()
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
                on_exit = function(ctx)
                    if ctx.mode ~= "ff" then
                        L._ptr("pop", H.guid(auric()), "-5", { r = 1, g = 0.35, b = 0.3 })
                    end
                end,
                do_it = function(ctx)
                    L.roll(L.SEAT, L.CH3_HIT_ROLL, ctx.paced)
                end,
            },
            {
                id = "counterattack",
                title = "Auric strikes back",
                caption = "Auric has Counterattack: when hit, it may strike back.",
                opp_die = L.CH3_COUNTER_ROLL,
                claims = { "andravons_protection@player1" },
                watch = {
                    {
                        caption = "15 + 5 = 20: a hit deals Sigrith's Power, 5 damage.\n"
                            .. "Auric has Counterattack: when hit, it may strike back.",
                        say = "Fifteen plus five makes twenty: a hit, which deals Sigrith's Power, five damage. "
                            .. "Auric has Counterattack: when it is hit, it may strike back.",
                        claims = { "retaliation_offer", "die_roll" },
                        pace = 2.5,
                        timeout = 8,
                        ready = function()
                            return H.pending("retaliation_offer", L.OPP) ~= nil
                        end,
                        act = function()
                            L.call("onDecisionBtn1") -- Retaliate
                        end,
                        done = function()
                            return H.pending("die_roll", L.OPP) ~= nil
                        end,
                    },
                    {
                        caption = "It rolls 3 + Accuracy 4 = 7, short of Defense 15:\na graze, the smaller damage (3).",
                        say = "It rolls three plus Accuracy four, which makes seven, short of Defense fifteen. That "
                            .. "is a graze, which deals the smaller damage, three.",
                        claims = { "die_roll" },
                        pace = 1.5,
                        act = function(ctx)
                            if ctx.paced then
                                H.die_beside(L.OPP, auric())
                            end
                            L.roll(L.OPP, L.CH3_COUNTER_ROLL, ctx.paced)
                        end,
                        done = function()
                            return H.pending("die_roll", L.OPP) == nil
                                and H.calm()
                                and (
                                    H.pending("andravons_protection", L.SEAT) ~= nil
                                    or H.pending("action_choose_action", L.SEAT) ~= nil
                                    or H.pending("action_select_unit") ~= nil
                                )
                        end,
                    },
                },
                expect = {
                    check = function()
                        return H.pending("retaliation_offer") == nil and H.pending("die_roll") == nil
                    end,
                },
                do_it = function() end,
            },
            {
                id = "protect",
                title = "Sigrith's legacy",
                caption = "Your legacy card, always active, can stop 3 damage if you\n"
                    .. "discard a card. Keep your cards: press Decline.",
                say = "Your legacy card is always active. It can stop three damage if you discard a card. Keep your "
                    .. "cards this time: press Decline.",
                point = { kind = "hud", id = "enginePromptBtn1" },
                skip_if = function()
                    return H.pending("andravons_protection", L.SEAT) == nil
                end,
                allow = {
                    {
                        kind = "hud",
                        test = function(detail)
                            return detail.button == "btn1" and detail.type == "andravons_protection"
                        end,
                    },
                },
                expect = { decision = "andravons_protection", seat = L.SEAT },
                on_exit = function(ctx)
                    if ctx.mode ~= "ff" then
                        L._ptr("pop", H.guid(sig()), "-3", { r = 1, g = 0.35, b = 0.3 })
                    end
                end,
                do_it = function()
                    L.call("onDecisionBtn1") -- Decline
                end,
            },
            {
                id = "end",
                title = "End the activation",
                caption = "Both action points are spent.\nPress End Activation.",
                say = "Both action points are spent. Press End Activation.",
                point = { kind = "hud", id = "enginePromptBtn1" },
                skip_if = function()
                    return H.pending("action_choose_action", L.SEAT) == nil
                end,
                allow = {
                    {
                        kind = "hud",
                        test = function(detail)
                            return detail.button == "btn1" and detail.type == "action_choose_action"
                        end,
                    },
                },
                expect = {
                    decision = "action_choose_action",
                    seat = L.SEAT,
                    value = function(choice)
                        return choice == "end"
                    end,
                },
                do_it = function()
                    L.call("onDecisionBtn1")
                end,
            },
        },
    })

    -- =====================================================================
    -- Chapters 4-7: planned, not written (data only; nothing reads it yet).
    -- =====================================================================

    ---Where the scripted game goes next. Positions after chapter 3 (Red's
    ---view, yaw 0; computed from the round-1 walks, see drive_setup.lua):
    ---Sigrith about (-5.0, -0.8) beside Auric (-2.5, -0.8); Knight of Astaris
    ---(Great Shield) about (-7.5, -9.1); Cabra Mauler about (7.5, 9.1).
    ---Config.CHARGE_SPEED_MULTIPLIER is 2: the Knight (Speed 5) charges up to
    ---10 inches; Auric is about 9.7 away, centre to centre.
    L.PLAN = {
        [4] = {
            title = "Charge and position",
            round = 2,
            beats = {
                "watch: Blue activates Cabra Mauler, walks toward the centre, ends (out of reach)",
                "Activate the Knight; press Charge (enginePromptModeCharge); drag into contact with Auric",
                "the charge attack: R (forced hit); Auric is now engaged by two units",
                "Shift: Sigrith Shifts 1 inch around Auric (enginePromptModeShift), no disengage attack",
            },
            expects = { "action_select_unit", "action_choose_action", "die_roll", "action_charge_pick_target" },
        },
        [5] = {
            title = "Cards",
            round = 3,
            cards = { "Healing Light", "Ward of Valcaris", "Shield of Andravos" },
            beats = {
                "reaction prompts back ON for the human (Lesson._swift_prompts_off undone for the chapter)",
                "Activate Sigrith; drag Healing Light (channel) onto the table; target Sigrith (heal 5)",
                "watch: Auric attacks Sigrith; the swift window: drag Ward of Valcaris; prevent 5",
                "Skills panel: open engineSkills; use one of Sigrith's skills",
            },
            expects = { "action_select_unit", "action_choose_action", "action_select_spell_target", "swift_reaction" },
        },
        [6] = {
            title = "End of round",
            round = 3,
            beats = {
                "the Knight ends round 3 beside the husk at (-1, -11) (it walks there in round 3)",
                "end phase: the claim (relic_claim), the relic pick (onRelicDisplayClick), the score",
            },
            expects = { "end_phase_claim_order", "relic_claim" },
        },
        [7] = { title = "Your first game", beats = { "the lesson ends; the Easy bot plays on (Lesson.stop)" } },
    }
end
