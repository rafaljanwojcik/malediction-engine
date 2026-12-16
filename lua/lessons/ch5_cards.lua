-- Lesson chapter 5: Cards (S244 round B). Round 3 of the scripted game,
-- after chapter 4: Sigrith (13 health) beside Auric (11) with the Knight of
-- Astaris and the Cabra Mauler in contact too; Blue's Auric and Red's
-- Sigrith have not acted this round. Red holds (Lesson.DECK_TOPS) Ward of
-- Valcaris, Shield of Andravos and two Healing Light among others.
--
--   1. watch: Blue activates Auric, which attacks Sigrith: a forced 15 + 4 =
--      19 against her Defense, a hit for 5; the human's reaction prompts are
--      on for this chapter, so the damage window opens on the human's seat;
--   2. click Ward of Valcaris in the reaction panel (engineSwiftReaction,
--      3 echo): all 5 damage prevented (Shield of Andravos's second offer is
--      the scripted pass);
--   3. Divine Retribution (Andravon): all the damage was prevented, so
--      Sigrith may attack Auric: press Yes;
--   4. press R: forced 12 + 5 = 17 against Defense 13, a hit for 5 (Auric
--      11 -> 6; its Counterattack offer is the scripted decline);
--   5. watch: Auric ends its turn;
--   6. click Activate on Sigrith;
--   7. drag Healing Light (the glowing card, 2 echo) onto the table;
--   8. click the purple Target on Sigrith: +5 (13 -> 18);
--   9. open the Skills panel (engineSkillsToggle);
--  10. click Smite (2 action points);
--  11. click Target on the Cabra Mauler;
--  12. press R: forced 12 + 5 + 2 = 19 against Defense 11, a hit for 5 + 5
--      (Mauler 12 -> 2);
--  13. End Activation (when the engine has not ended it).
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    L.CH5_CARDS = { spell = "Healing Light", swift = "Ward of Valcaris", skill = "Smite" }
    L.CH5_AURIC_ROLL = 15 -- 15 + Accuracy 4 = 19: a hit (Sigrith's Defense 15, 17 with Shield Wall)
    L.CH5_RETRIBUTION_ROLL = 12 -- 12 + Accuracy 5 = 17 >= Defense 13: a hit (5)
    L.CH5_SMITE_ROLL = 12 -- 12 + Accuracy 5 + 2 = 19 >= Defense 11: a hit (5 + 5)

    local PROMPT_BTN1 = { kind = "hud", id = "enginePromptBtn1" }

    ---The human seat's reaction prompts on or off (the HUD toggle's engine
    ---entry point). The lesson keeps them off (Lesson._swift_prompts_off)
    ---except for this chapter's reaction.
    function H.swift_prompts(on)
        if not (State.swift_prompts_on and UI_Engine and UI_Engine.toggle_swift_prompts) then
            return
        end
        if State.swift_prompts_on(L.SEAT) ~= (on and true or false) then
            pcall(UI_Engine.toggle_swift_prompts, L.SEAT)
        end
    end

    ---The card name of the object `guid` (as the engine's drop reads it), or nil.
    function H.card_name_of(guid)
        local o = guid and getObjectFromGUID and getObjectFromGUID(guid)
        if not o then
            return nil
        end
        if Bridge and Bridge.detect_zone_card then
            local ok, name = pcall(Bridge.detect_zone_card, nil, o)
            if ok and name then
                return name
            end
        end
        local ok, n = pcall(function()
            return o.getName()
        end)
        return ok and n or nil
    end

    ---The reaction panel's slot showing `name`, or nil.
    function H.swift_slot(name)
        if not (UI_Decision and UI_Decision._swift_reaction_slot) then
            return nil
        end
        for i = 1, 6 do
            if UI_Decision._swift_reaction_slot(i) == name then
                return i
            end
        end
        return nil
    end

    ---The Skills panel's slot of skill `name`, or nil.
    function H.skill_slot(name)
        if not (UI_Decision and UI_Decision._skill_slot) then
            return nil
        end
        for i = 1, 6 do
            if UI_Decision._skill_slot(i) == name then
                return i
            end
        end
        return nil
    end

    ---Is the damage window up on the human's seat, offering `card`?
    local function ward_window()
        local d = H.pending("swift_reaction", L.SEAT)
        if not d or d.player_key ~= L.SEAT then
            return false
        end
        local ctx = d.context or {}
        if ctx.window_type ~= nil and ctx.window_type ~= "damage_about_to_be_dealt" then
            return false
        end
        for _, n in ipairs(ctx.available_swifts or {}) do
            local nm = type(n) == "table" and (n.name or n.card_name) or n
            if nm == L.CH5_CARDS.swift then
                return true
            end
        end
        return false
    end

    ---Any other reaction window on the human's seat in chapter 5's watch:
    ---passed (once per window), as a player with nothing to cast there would.
    local function pass_other_window(ctx)
        local d = H.pending("swift_reaction", L.SEAT)
        if d and d.player_key == L.SEAT and not ward_window() and ctx.passed ~= d then
            ctx.passed = d
            L.call("onDecisionBtn2")
        end
    end

    local function sig_menu()
        local act = State.current_activation
        return H.pending("action_choose_action", L.SEAT) ~= nil
            and act ~= nil
            and act.unit_id == H.sigrith()
            and H.calm()
    end

    local function spell_card()
        return H.card_guid(L.SEAT, L.CH5_CARDS.spell)
    end

    ---Where the spell card is dropped: on the table, 3 inches in front of
    ---Sigrith as the human sees it.
    local function spell_spot()
        local p = H.xz(H.sigrith())
        if not p then
            return nil
        end
        local f = H.forward_vec()
        return { p[1] - f[1] * 3, p[2] - f[2] * 3 }
    end

    local function roll_allow()
        return {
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
        }
    end

    L.define_chapter({
        index = 5,
        written = true,
        expects = {
            "action_select_unit",
            "action_choose_action",
            "swift_reaction",
            "divine_retribution",
            "die_roll",
            "andravons_protection",
            "action_select_spell_target",
            "action_select_skill_target",
        },
        steps = {
            {
                id = "opp_attacks",
                title = "Blue attacks",
                caption = "Blue's turn: Auric attacks Sigrith.",
                camera = function()
                    return H.top_view({ H.auric(), H.sigrith(), H.knight() }, 62)
                end,
                opp_die = L.CH5_AURIC_ROLL,
                claims = {
                    "action_select_unit@player2",
                    "action_choose_action@player2",
                    "die_roll@player2",
                    "swift_reaction@player1",
                },
                on_enter = function()
                    H.swift_prompts(true)
                end,
                watch = {
                    {
                        caption = "Blue activates Auric. It stands next to Sigrith.",
                        say = "Blue activates Auric. It stands next to Sigrith.",
                        ready = function()
                            return H.pending("action_select_unit", L.OPP) ~= nil and H.calm()
                        end,
                        act = function()
                            L.activate(H.auric())
                        end,
                        done = function()
                            return H.pending("action_choose_action", L.OPP) ~= nil
                        end,
                    },
                    {
                        caption = "It attacks Sigrith.",
                        say = "It attacks Sigrith.",
                        pace = 1.5,
                        act = function()
                            L.click_unit_target(H.sigrith())
                        end,
                        done = function(ctx)
                            pass_other_window(ctx)
                            return H.pending("die_roll", L.OPP) ~= nil
                        end,
                    },
                    {
                        caption = "It rolls 15 + Accuracy 4 = 19, enough to beat\n"
                            .. "Sigrith's Defense: a hit for 5. Unless you react...",
                        say = "It rolls fifteen plus Accuracy four, which makes nineteen, enough to beat Sigrith's "
                            .. "Defense. That is a hit for five, unless you react.",
                        pace = 1.5,
                        act = function(ctx)
                            if ctx.paced then
                                H.die_beside(L.OPP, H.auric())
                            end
                            L.roll(L.OPP, L.CH5_AURIC_ROLL, ctx.paced)
                        end,
                        done = function(ctx)
                            pass_other_window(ctx)
                            return ward_window() and H.calm()
                        end,
                    },
                },
                expect = {
                    check = function()
                        return ward_window()
                    end,
                },
                do_it = function() end,
                timeout = 60,
            },
            {
                id = "ward",
                title = "React with a card",
                caption = "Swift cards: any time in the Action phase, even Blue's turn.\n"
                    .. "Click Ward of Valcaris (3 echo): it stops 5 damage.",
                say = "Swift cards can be played any time in the Action phase, even in Blue's turn. Click Ward of "
                    .. "Valcaris, for three echo. It stops five damage.",
                point = function()
                    local i = H.swift_slot(L.CH5_CARDS.swift) or 1
                    return { kind = "hud", id = "engineSwiftReactionBtn" .. i }
                end,
                allow = { { kind = "hud", test = H.hud_click("swift_reaction", nil) } },
                expect = {
                    decision = "swift_reaction",
                    seat = L.SEAT,
                    value = function(choice)
                        return type(choice) == "table" and choice.card_name ~= nil
                    end,
                },
                when = ward_window,
                on_exit = function(ctx)
                    if ctx.mode ~= "ff" then
                        L._ptr("pop", H.guid(H.sigrith()), "5 prevented", { r = 0.5, g = 0.8, b = 1 })
                        L.hud_flash("enginePlayerInfo")
                    end
                end,
                do_it = function()
                    local i = H.swift_slot(L.CH5_CARDS.swift)
                    if i then
                        L.call("onSwiftReactionBtn" .. i .. "Click", nil)
                    end
                end,
            },
            {
                id = "retribution",
                title = "Divine Retribution",
                caption = "You stopped all of it, so your legacy lets Sigrith\n" .. "strike back at Auric. Press Yes.",
                say = "You stopped all of the damage, so your legacy lets Sigrith strike back at Auric. Press Yes.",
                point = PROMPT_BTN1,
                on_enter = function()
                    H.swift_prompts(false)
                end,
                allow = { { kind = "hud", test = L.btn1_on("divine_retribution", nil) } },
                expect = {
                    decision = "divine_retribution",
                    seat = L.SEAT,
                    value = function(choice)
                        return type(choice) == "table" and choice.attack == true
                    end,
                },
                when = function()
                    return H.pending("divine_retribution", L.SEAT) ~= nil and H.calm()
                end,
                do_it = L.btn1,
                timeout = 40,
            },
            {
                id = "retribution_roll",
                title = "Strike back",
                caption = "Point at your die and press R.\nRoll + Accuracy 5 must reach Auric's Defense 13.",
                say = "Point at your die and press R. Your roll plus Accuracy five must reach Auric's Defense of "
                    .. "thirteen.",
                input = "key:R",
                die = L.CH5_RETRIBUTION_ROLL,
                roll_at = function()
                    return H.sigrith(), H.auric()
                end,
                point = { kind = "die", seat = L.SEAT },
                lock = true,
                allow = roll_allow(),
                expect = { decision = "die_roll", seat = L.SEAT },
                when = function()
                    return H.pending("die_roll", L.SEAT) ~= nil and H.calm()
                end,
                on_exit = function(ctx)
                    if ctx.mode ~= "ff" then
                        L._ptr("pop", H.guid(H.auric()), "-5", { r = 1, g = 0.35, b = 0.3 })
                    end
                end,
                do_it = function(ctx)
                    L.roll(L.SEAT, L.CH5_RETRIBUTION_ROLL, ctx.paced)
                end,
            },
            {
                id = "opp_ends",
                title = "Blue's turn ends",
                caption = "12 + 5 = 17: a hit for 5.",
                camera = function()
                    return H.top_view({ H.auric(), H.sigrith(), H.knight() }, 62)
                end,
                claims = { "retaliation_offer@player2", "action_choose_action@player2" },
                watch = {
                    {
                        caption = "12 + 5 = 17: a hit for 5. Auric may strike back again\n"
                            .. "(Counterattack); this time it does not.",
                        say = "Twelve plus five makes seventeen: a hit for five. Auric may strike back again with "
                            .. "Counterattack, but this time it does not.",
                        pace = 2.0,
                        timeout = 10,
                        ready = function()
                            return H.pending("retaliation_offer", L.OPP) ~= nil
                                or H.pending("action_choose_action", L.OPP) ~= nil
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
                        caption = "Auric ends its turn. Now Sigrith acts.",
                        say = "Auric ends its turn. Now Sigrith acts.",
                        pace = 1.5,
                        act = function()
                            if H.pending("action_choose_action", L.OPP) then
                                L.btn1()
                            end
                        end,
                        done = function()
                            return H.pending("action_select_unit", L.SEAT) ~= nil and H.calm()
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
                id = "activate_sig",
                title = "Activate Sigrith",
                caption = "Click Activate above Sigrith.",
                say = "Click Activate above Sigrith.",
                point = function()
                    return { kind = "unit", unit = H.sigrith() }
                end,
                lock = true,
                allow = { { kind = "activate", test = H.guid_of(H.sigrith) } },
                -- Complete on the state too (round C): an activation answered
                -- a moment before this step opened is not missed.
                expect = {
                    any = {
                        { decision = "action_select_unit", seat = L.SEAT },
                        { check = sig_menu },
                    },
                },
                when = function()
                    return H.pending("action_select_unit", L.SEAT) ~= nil and H.calm()
                end,
                do_it = function()
                    L.activate(H.sigrith())
                end,
            },
            {
                id = "spell",
                title = "Cast a spell",
                caption = "Spells cost echo, not action points. Healing Light (2 echo)\n"
                    .. "heals an ally 5. Drag the glowing card onto the ring.",
                say = "Spells cost echo, not action points. Healing Light costs two echo and heals an ally for five. "
                    .. "Drag the glowing card onto the ring.",
                input = "ldrag",
                highlight = spell_card,
                -- The arrow marks the card, the ring the drop spot (as the
                -- deploy chapter's hand cards).
                drag = function()
                    local p = spell_spot()
                    return { piece = spell_card(), to = p }
                end,
                point = function()
                    local p = spell_spot()
                    return p and { kind = "point", at = p } or nil
                end,
                allow = {
                    {
                        kind = "pickup",
                        test = function(detail)
                            return H.card_name_of(detail.guid) == L.CH5_CARDS.spell
                        end,
                    },
                },
                expect = {
                    check = function()
                        return H.pending("action_select_spell_target", L.SEAT) ~= nil
                    end,
                },
                when = sig_menu,
                do_it = function()
                    local o = H.card_obj(L.SEAT, L.CH5_CARDS.spell)
                    local p = spell_spot()
                    if o and p then
                        H.drop_at(o, p[1], p[2], 1.5)
                        return
                    end
                    -- No card object (a headless table): the cast by name --
                    -- what the drop resolves (main.lua _handle_action_card_drop).
                    L._say("[Lesson] cast by name (no card object): " .. L.CH5_CARDS.spell)
                    L._drive(UI_Decision.resolve, { action = "spell", card_name = L.CH5_CARDS.spell })
                end,
                again = 3,
                timeout = 60,
            },
            {
                id = "spell_target",
                title = "Heal Sigrith",
                caption = "Click the purple Target above Sigrith.",
                say = "Click the purple Target above Sigrith.",
                point = function()
                    return { kind = "unit", unit = H.sigrith() }
                end,
                lock = true,
                allow = { { kind = "spell_target", test = H.guid_of(H.sigrith) } },
                expect = { decision = "action_select_spell_target", seat = L.SEAT },
                when = function()
                    return H.pending("action_select_spell_target", L.SEAT) ~= nil
                end,
                on_exit = function(ctx)
                    if ctx.mode ~= "ff" then
                        L._ptr("pop", H.guid(H.sigrith()), "+5", { r = 0.4, g = 1, b = 0.4 })
                        L.hud_flash("enginePlayerInfo")
                    end
                end,
                do_it = function()
                    local o = H.obj(H.sigrith())
                    if o then
                        L.call("onSpellTargetClick", o, nil)
                    end
                end,
            },
            {
                id = "skills_open",
                title = "Skills",
                caption = "Units also have skills that cost action points.\n" .. "Open Sigrith's Skills panel.",
                say = "Units also have skills that cost action points. Open Sigrith's Skills panel.",
                point = { kind = "hud", id = "engineSkillsToggle" },
                allow = { { kind = "hud", test = H.hud_click("action_choose_action", nil) } },
                skip_if = function()
                    return UI_Decision
                        and UI_Decision._is_skill_panel_expanded
                        and UI_Decision._is_skill_panel_expanded()
                end,
                expect = {
                    check = function()
                        return UI_Decision
                            and UI_Decision._is_skill_panel_expanded
                            and UI_Decision._is_skill_panel_expanded()
                    end,
                },
                when = sig_menu,
                do_it = function()
                    L.call("onSkillsToggle", nil)
                end,
            },
            {
                id = "smite",
                title = "Smite",
                caption = "Smite (2 points): an attack with +2 Accuracy\nthat deals 5 extra damage. Click Smite.",
                say = "Smite costs two action points. It is an attack with two extra Accuracy that deals five extra "
                    .. "damage. Click Smite.",
                point = function()
                    local i = H.skill_slot(L.CH5_CARDS.skill) or 1
                    return { kind = "hud", id = "engineSkillBtn" .. i }
                end,
                allow = { { kind = "hud", test = H.hud_click("action_choose_action", nil) } },
                expect = {
                    decision = "action_choose_action",
                    seat = L.SEAT,
                    value = function(choice)
                        return type(choice) == "table" and choice.action == "skill"
                    end,
                },
                when = sig_menu,
                do_it = function()
                    local i = H.skill_slot(L.CH5_CARDS.skill)
                    if i then
                        L.call("onSkillBtn" .. i .. "Click", nil)
                    end
                end,
            },
            {
                id = "smite_target",
                title = "Smite the Mauler",
                caption = "Click Target above the Cabra Mauler.",
                say = "Click Target above the Cabra Mauler.",
                camera = function()
                    return H.top_view({ H.sigrith(), H.mauler(), H.auric() }, 74)
                end,
                point = function()
                    return { kind = "unit", unit = H.mauler() }
                end,
                lock = true,
                allow = { { kind = "target", test = H.guid_of(H.mauler) } },
                expect = { decision = "action_select_skill_target", seat = L.SEAT },
                when = function()
                    return H.pending("action_select_skill_target", L.SEAT) ~= nil
                end,
                do_it = function()
                    L.click_unit_target(H.mauler())
                end,
            },
            {
                id = "smite_roll",
                title = "Roll the Smite",
                caption = "Point at your die and press R. Roll + Accuracy 5 + 2\nmust reach the Mauler's Defense 11.",
                say = "Point at your die and press R. Your roll plus Accuracy five, plus two, must reach the "
                    .. "Mauler's Defense of eleven.",
                input = "key:R",
                die = L.CH5_SMITE_ROLL,
                roll_at = function()
                    return H.sigrith(), H.mauler()
                end,
                point = { kind = "die", seat = L.SEAT },
                lock = true,
                allow = roll_allow(),
                expect = { decision = "die_roll", seat = L.SEAT },
                when = function()
                    return H.pending("die_roll", L.SEAT) ~= nil and H.calm()
                end,
                on_exit = function(ctx)
                    if ctx.mode ~= "ff" then
                        L._ptr("pop", H.guid(H.mauler()), "-10", { r = 1, g = 0.35, b = 0.3 })
                    end
                end,
                do_it = function(ctx)
                    L.roll(L.SEAT, L.CH5_SMITE_ROLL, ctx.paced)
                end,
            },
            {
                id = "end",
                title = "End the activation",
                caption = "12 + 7 = 19: a hit for 10. Both points are spent.\nPress End Activation.",
                say = "Twelve plus seven makes nineteen: a hit for ten. Both points are spent. Press End Activation.",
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

    -- =====================================================================
    -- Chapters 6-7: planned, not written (data only; nothing reads it yet).
    -- Chapters 4 and 5 are written (above and lua/lessons/ch4_charge.lua).
    -- =====================================================================

    ---After chapter 5 (Red's view, from the headless run of
    ---spec/s244_lesson_round_b_spec.lua): Sigrith 18 about (-5.0, -1.2);
    ---Auric 6 about (-3.3, -1.2); Knight of Astaris 12 about (-4.0, -2.6);
    ---Cabra Mauler 2 about (-4.3, 0.1). Every unit has acted in round 3, so
    ---the round ends with Sigrith's End Activation.
    L.PLAN = L.PLAN or {}
    L.PLAN[4] = nil
    L.PLAN[5] = nil
    L.PLAN[6] = {
        title = "End of round",
        round = 3,
        beats = {
            "end phase of round 3: husk claims (no unit stands by a husk yet: the Knight walks to the husk",
            "  at (-1, -11) in a round-4 chapter, or the claim is taught at the end of round 4)",
            "the relic pick (onRelicDisplayClick), mastery (the score), the initiative bid of round 4",
            "  (initiative_bid_challenger: the human bids or passes)",
            "round-4 reinforcement: Valcarist Priest (cost 4) from the hand, deployed in the corner",
        },
        expects = {
            "end_phase_claim_order",
            "relic_claim",
            "initiative_bid_challenger",
            "deploy_select",
            "deploy_place",
            "deploy_equip_select",
        },
    }
    L.PLAN[7] = { title = "Your first game", beats = { "the lesson ends; the Easy bot plays on (Lesson.stop)" } }
end
