-- Lesson drivers for the scripted game (S244): the readers and the drivers
-- that chapters 1 (Setup, lua/lessons/ch1_setup.lua) and 2 (Deploy,
-- lua/lessons/ch2_deploy.lua) teach with, and that their fast-forward runs.
-- Every driver performs what a player does through the SAME global handler
-- the button, the drop or the zone click reaches (the report of S244 lists
-- what a real player does differently at each).
--
-- THE SCRIPTED GAME (one continuous game; Red = Sigrith, the human; Blue =
-- Auric, the scripted opponent; both hands fixed by Lesson.DECK_TOPS):
--   setup    TERRAIN ORDER Red 20 / Blue 1. Red places its largest terrain
--            piece at TERRAIN_SPOTS.player1, Blue its own at .player2, then
--            both Skip rest. Husks (Blue first): Blue HUSK_PLAN[1], Red [2],
--            Blue [3], Red [4]. Both keep. Bid: Red Answer the Call (cost 2)
--            beats Blue Barter (cost 1); Red takes the corner (zone 4, lower
--            left), Blue gets the initiative and zone 1.
--   round 1  Deploy, Red first: Sigrith + Knight of Astaris, Great Shield on
--            the Knight; Blue: Auric + Cabra Mauler. Blue activates first.
--            Seekers walk twice toward each other on the diagonal, the second
--            units once toward the centre (L.drive_round1).
--   round 2  Draw 2, echo +4, nobody buys; Blue activates first: chapter 3.
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    ---Each seat's terrain piece: off the corner-to-corner lane.
    L.TERRAIN_SPOTS = { player1 = { -6, 6 }, player2 = { 6, -6 } }

    ---The four husks in placing order (Blue places first: it lost the terrain
    ---roll): 7 inches off the lane, at least 14 inches apart, clear of every
    ---corner. [2] is the human's.
    L.HUSK_PLAN = {
        { seat = "player2", at = { 11, 1 } },
        { seat = "player1", at = { -11, -1 } },
        { seat = "player2", at = { 1, 11 } },
        { seat = "player1", at = { -1, -11 } },
    }

    ---The cards the script relies on (asserted by spec/s244_lesson_runner_spec).
    L.CARDS = {
        red_bid = "Answer the Call",
        blue_bid = "Barter",
        red_unit = "Knight of Astaris",
        blue_unit = "Cabra Mauler",
        red_item = "Great Shield",
    }

    ---Deploy points: the angle (degrees) off the corner-to-centre line, at
    ---the zone's rim (the zone is a quarter circle of radius 6 at the mat's
    ---corner: past about 30 degrees a base would leave the mat). The second
    ---unit stands to the seeker's right as each seat sees it, 35 degrees
    ---apart (about 2.9 inches between centres at the rim).
    L.DEPLOY_ANGLE = { seeker = 15, unit = -20 }

    ---A round-1 walk: a hair under Speed 5 (the engine's tolerance is 0.001).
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

    ---Is a placement drop waiting for its Confirm?
    function H.placement_pending()
        return (UI_Decision and UI_Decision._placement_pending) and true or false
    end

    ---The terrain piece `pk` may place now (its largest left), or nil.
    function H.terrain_piece(pk)
        local placed = {}
        for _, e in ipairs(State.terrain_pieces or {}) do
            if e.guid then
                placed[e.guid] = true
            end
        end
        local list = {}
        for _, e in pairs((State.terrain_trays and State.terrain_trays[pk]) or {}) do
            if e.guid and not placed[e.guid] then
                list[#list + 1] = e
            end
        end
        table.sort(list, function(a, b)
            local sa, sb = a.size_area or -1, b.size_area or -1
            if sa ~= sb then
                return sa > sb
            end
            return tostring(a.guid) < tostring(b.guid)
        end)
        return list[1] and list[1].guid or nil
    end

    ---How many terrain pieces of `pk` are on the battlefield.
    function H.terrain_placed(pk)
        local mine = {}
        for _, e in pairs((State.terrain_trays and State.terrain_trays[pk]) or {}) do
            if e.guid then
                mine[e.guid] = true
            end
        end
        local n = 0
        for _, e in ipairs(State.terrain_pieces or {}) do
            if e.guid and mine[e.guid] then
                n = n + 1
            end
        end
        return n
    end

    ---The placement stage, or nil.
    function H.stage()
        return State.placement and State.placement.stage or nil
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

    ---A card's GUID (H.card_obj), or nil.
    function H.card_guid(pk, name)
        local o = H.card_obj(pk, name)
        if o == nil then
            return nil
        end
        local ok, g = pcall(function()
            return o.getGUID()
        end)
        return ok and g or nil
    end

    ---The bid zone object (both seats share one), or nil.
    function H.bid_zone()
        local g = Bridge and Bridge._bid_zone_guids and Bridge._bid_zone_guids.player1
        return g and getObjectFromGUID and getObjectFromGUID(g) or nil
    end

    ---Where `pk`'s bid card lands {x, y, z} (Bot.bid_spot: clear of units and
    ---husks), or nil without a bid zone.
    function H.bid_spot(pk)
        local zone = H.bid_zone()
        if zone == nil then
            return nil
        end
        local zx, zy, zz = 0, 1.5, 0
        pcall(function()
            local p = zone.getPosition()
            zx, zy, zz = p.x or p[1], p.y or p[2], p.z or p[3]
        end)
        local spot = { zx + ((pk == "player1") and -3 or 3), (zy or 1.5) + 0.5, zz }
        if Bot and Bot.bid_spot then
            local ok, sp = pcall(Bot.bid_spot, pk, { zx, zy, zz })
            if ok and type(sp) == "table" and sp[1] then
                spot = { sp[1], Bot.BID_LAND_Y or 1.2, sp[2] }
            end
        end
        return spot
    end

    ---The deployment corner {x, z} of `pk`, or nil.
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

    ---A deploy point {x, y, z} of `pk`: `deg` degrees off the line from its
    ---corner to the table centre, as far forward as the whole base stays in
    ---the zone (Bridge.validate_placement; stepped back until it passes).
    function H.arc_point(pk, deg, name, radius)
        local c = H.corner(pk)
        if not c then
            return nil
        end
        local len = math.sqrt(c[1] * c[1] + c[2] * c[2])
        local ux, uz = -c[1] / len, -c[2] / len
        local a = math.rad(deg or 0)
        local dx = ux * math.cos(a) - uz * math.sin(a)
        local dz = ux * math.sin(a) + uz * math.cos(a)
        local r = radius or 1.15
        local d = (Config.DEPLOYMENT_ZONE_RADIUS or 6) - r - 0.05
        while d > 0 do
            local p = { c[1] + dx * d, 1.1, c[2] + dz * d }
            local ok = true
            if Bridge and Bridge.validate_placement then
                local okv, legal = pcall(Bridge.validate_placement, pk, p, nil, name)
                ok = okv and legal and true or false
            end
            if ok then
                return p
            end
            d = d - 0.2
        end
        return nil
    end

    ---The seeker's deploy point (kept for the older callers).
    function H.forward_point(pk, _obj, name)
        return H.arc_point(pk, L.DEPLOY_ANGLE.seeker, name)
    end

    ---The deploy point of card `name` for `pk` (seeker or the second unit).
    function H.deploy_point(pk, name)
        local seeker = State.players[pk] and State.players[pk].seeker_card
        local deg = (name == seeker) and L.DEPLOY_ANGLE.seeker or L.DEPLOY_ANGLE.unit
        return H.arc_point(pk, deg, name)
    end

    ---Is `pk`'s seeker on the battlefield (a unit with a standee)?
    function H.seeker_down(pk)
        local uid = H.seeker_uid(pk)
        return uid ~= nil and H.guid(uid) ~= nil
    end

    ---The unit id of `pk`'s unit named `name`, or nil.
    function H.unit_named(pk, name)
        for uid, u in pairs(State.units or {}) do
            if u.owner == pk and u.card_name == name then
                return uid
            end
        end
        return nil
    end

    ---Is a unit of `pk` named `name` on the battlefield?
    function H.unit_down(pk, name)
        local uid = H.unit_named(pk, name)
        return uid ~= nil and H.guid(uid) ~= nil
    end

    ---`pk`'s staged cards (deploy), a list.
    function H.staged(pk)
        local ds = State.deploy_state
        return (ds and ds.staged and ds.staged[pk]) or {}
    end

    ---Is `name` staged for `pk`?
    function H.is_staged(pk, name)
        for _, e in ipairs(H.staged(pk)) do
            if e.card_name == name then
                return true
            end
        end
        return false
    end

    ---Does unit `uid` carry the attachment `name`?
    function H.has_item(uid, name)
        local u = uid and State.units and State.units[uid]
        for _, a in ipairs((u and u.attachments) or {}) do
            if a == name or (type(a) == "table" and (a.name == name or a.card_name == name)) then
                return true
            end
        end
        return false
    end

    ---An idle model of `name` in `pk`'s tray (its GUID), or nil.
    function H.tray_model(pk, name)
        if Bridge and Bridge.idle_standee_for then
            local ok, g = pcall(Bridge.idle_standee_for, name, pk)
            if ok then
                return g
            end
        end
        return nil
    end

    ---Is the first activation of round `round` up (seat `pk` selecting)?
    function H.activation_up(round, pk)
        return State.current_phase == "action"
            and (State.round or 1) == round
            and H.pending("action_select_unit", pk) ~= nil
    end

    ---The UI-local confirms.
    function H.deploy_confirm_up()
        return UI_Decision and UI_Decision.is_deploy_confirm_active and UI_Decision.is_deploy_confirm_active() or false
    end
    function H.place_confirm_up()
        return UI_Decision and UI_Decision.is_place_confirm_active and UI_Decision.is_place_confirm_active() or false
    end
    function H.bid_confirm_up()
        return UI_Decision and UI_Decision.is_bid_confirm_active and UI_Decision.is_bid_confirm_active() or false
    end
    function H.equip_confirm_up()
        return UI_Decision and UI_Decision.is_equip_confirm_active and UI_Decision.is_equip_confirm_active() or false
    end

    -- =====================================================================
    -- Drivers (each one action; a chapter's do_it or a watched beat's act)
    -- =====================================================================

    ---Press the HUD's first prompt button. A player clicks it.
    function L.btn1()
        L.call("onDecisionBtn1")
    end

    ---Put the GUID's object down at {x, z} through the drop handler (a player
    ---drags it there). `paced`: it glides first.
    function L.carry(guid, at, y, paced, after)
        local obj = guid and getObjectFromGUID and getObjectFromGUID(guid)
        if not (obj and at) then
            return false
        end
        return H.drop_at(obj, at[1], at[2], y or 1.2, nil, paced, after)
    end

    ---Place `pk`'s largest terrain piece at its spot (Placement nudges a drop
    ---that is near legal).
    function L.place_terrain(pk, paced)
        if H.placement_pending() then
            return
        end
        L.carry(H.terrain_piece(pk), L.TERRAIN_SPOTS[pk], 1.2, paced)
    end

    ---Place the next husk of HUSK_PLAN (the seat whose turn it is).
    function L.place_husk(paced)
        if H.placement_pending() then
            return
        end
        local plan = L.HUSK_PLAN[H.husks_placed() + 1]
        if plan then
            L.carry(H.free_husk(), plan.at, 1.2, paced)
        end
    end

    ---Confirm a pending placement drop.
    function L.confirm_placement()
        if H.placement_pending() then
            L.btn1()
        end
    end

    ---Skip rest, for the seat whose placement turn it is.
    function L.skip_terrain()
        if UI_Decision and UI_Decision.on_skip_terrain_click then
            L._drive(UI_Decision.on_skip_terrain_click, H.placement_seat())
        end
    end

    ---Bid card `name` of `pk`: onto the shared bid zone; the zone event fires
    ---(TTS fires it as the card lands; here a separate call, a moment later).
    ---The Confirm is its own action (L.btn1).
    function L.bid(pk, name)
        if H.bid_confirm_up() then
            return
        end
        local card = H.card_obj(pk, name)
        local zone = H.bid_zone()
        if not (card and zone) then
            -- No object to carry (a headless table): the decision by name --
            -- said aloud, it is not the drag.
            L._say("[Lesson] bid by name (no card object): " .. tostring(name))
            L._drive(State.resolve_decision, name)
            return
        end
        local spot = H.bid_spot(pk)
        pcall(function()
            card.setPosition(spot)
            card.setRotation({ 0, 180, 180 })
        end)
        local d = State.pending_decision
        L._after(0.3, function()
            if State.pending_decision == d then
                L.call("onObjectEnterZone", zone, card)
            end
        end)
    end

    ---Stage card `name` of `pk` (a unit card or the seeker card): dropped on
    ---the table at its deploy point. The Confirm is its own action.
    ---Where a card `pk` pays for is put down: the next free place of its card
    ---row below the battlefield ({x, y, z}); the deploy point when the row
    ---cannot be read.
    function H.stage_spot(pk, card_guid, name)
        local t = nil
        if Bridge and Bridge._deployed_card_target then
            local ok, r = pcall(Bridge._deployed_card_target, pk, card_guid)
            t = ok and r or nil
        end
        if type(t) == "table" and t.x and t.z then
            return { t.x, t.y or 1.1, t.z }
        end
        return name and H.deploy_point(pk, name) or nil
    end

    function L.stage(pk, name, paced)
        if H.deploy_confirm_up() then
            return
        end
        local card = H.card_obj(pk, name)
        local guid = nil
        pcall(function()
            guid = card.getGUID()
        end)
        local at = card and H.stage_spot(pk, guid, name)
        if not (card and at) then
            return
        end
        H.drop_at(card, at[1], at[3], 1.5, nil, paced)
    end

    ---Place the model of staged card `name`: an idle model from `pk`'s tray
    ---dragged to the deploy point (the claim path when the tray has none).
    function L.place_model(pk, name, paced)
        if H.place_confirm_up() or L._claiming then
            return
        end
        local at = H.deploy_point(pk, name)
        if not at then
            return
        end
        local g = H.tray_model(pk, name)
        if g then
            L.carry(g, { at[1], at[3] }, 1.1, paced)
            return
        end
        if not (Bridge and Bridge.claim_standee_for_card) then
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
                L._claiming = false
                H.drop_at(obj, at[1], at[3], at[2])
            end, 10)
        end)
    end

    ---Equip: the item card dropped on the table beside the bearer.
    function L.drop_item(pk, name, bearer_uid)
        local card = H.card_obj(pk, name)
        local p = H.xz(bearer_uid)
        if not (card and p) then
            return
        end
        local f = H.forward_vec()
        H.drop_at(card, p[1] - f[1] * 3, p[2] - f[2] * 3, 1.5)
    end

    ---Click the Equip button over unit `uid`.
    function L.click_unit_target(uid)
        local o = H.obj(uid)
        if o then
            L.call("onUnitTargetClick", o, nil)
        end
    end

    ---One deploy action for `pk` (the scripted opponent's whole deployment,
    ---and a fast-forward's): stage the seeker, then `unit`, Done; place each;
    ---Done equipping. Called again until `pk` is done.
    function L.deploy_step(pk, unit, paced)
        local d = State.pending_decision
        if type(d) ~= "table" or d.player_key ~= pk or not H.calm() then
            return
        end
        local seeker = State.players[pk] and State.players[pk].seeker_card
        if d.type == "deploy_select" then
            if H.deploy_confirm_up() then
                L.btn1()
            elseif (State.round or 1) >= 2 then
                L.btn1() -- Done: nothing bought from round 2
            elseif not H.is_staged(pk, seeker) and not H.seeker_down(pk) then
                L.stage(pk, seeker, paced)
            elseif unit and not H.is_staged(pk, unit) and not H.unit_down(pk, unit) then
                L.stage(pk, unit, paced)
            else
                L.btn1() -- Done staging
            end
        elseif d.type == "deploy_place" then
            if H.place_confirm_up() then
                L.btn1()
                return
            end
            local staged = H.staged(pk)
            local name = staged[1] and staged[1].card_name
            if name then
                L.place_model(pk, name, paced)
            else
                L.btn1()
            end
        elseif d.type == "deploy_equip_select" then
            L.btn1() -- Done
        elseif d.type == "deploy_equip_target" then
            L.btn1() -- Cancel
        end
    end

    ---The round-1 walks: seekers walk twice toward the enemy seeker, the
    ---second units once toward the table centre.
    function L.round1_walk_to(uid)
        local u = State.units[uid]
        if not u then
            return nil
        end
        local act = State.current_activation
        local ap = act and act.ap or 0
        local seeker = State.players[u.owner] and State.players[u.owner].seeker_card
        if u.card_name == seeker then
            if ap < 1 then
                return nil
            end
            local foe = H.seeker_uid((u.owner == "player1") and "player2" or "player1")
            return H.toward(uid, foe, L.WALK)
        end
        if ap < 2 then
            return nil
        end
        local p = H.xz(uid)
        local len = math.sqrt(p[1] * p[1] + p[2] * p[2])
        if len < 1e-6 then
            return nil
        end
        return { p[1] - p[1] / len * L.WALK, p[2] - p[2] / len * L.WALK }
    end

    ---The order a seat activates its units in round 1: the seeker, then the
    ---second unit.
    function L.next_to_activate(pk)
        local seeker = H.seeker_uid(pk)
        local other = nil
        for uid, u in pairs(State.units or {}) do
            if u.owner == pk and uid ~= seeker and (other == nil or tostring(uid) < tostring(other)) then
                if not u.exhausted then
                    other = uid
                end
            end
        end
        local su = seeker and State.units[seeker]
        if su and not su.exhausted then
            return seeker
        end
        return other
    end

    ---One round-1 action of the seat whose prompt is up: Activate the next
    ---unit (a player clicks its Activate button), walk it (a player drags
    ---it), End Activation.
    function L.round1_step(paced)
        local d = State.pending_decision
        if type(d) ~= "table" or not H.calm() then
            return
        end
        local pk = d.player_key
        if d.type == "action_select_unit" then
            local uid = L.next_to_activate(pk)
            local obj = uid and H.obj(uid)
            if obj then
                L.call("onUnitActivateClick", obj, nil)
            end
        elseif d.type == "action_choose_action" then
            local act = State.current_activation
            local uid = act and act.unit_id
            local to = uid and L.round1_walk_to(uid)
            local obj = uid and H.obj(uid)
            if to and obj then
                H.drop_at(obj, to[1], to[2], 1.1, nil, paced)
                return
            end
            L.btn1() -- End Activation
        end
    end

    ---A self-repeating driver for a watched beat: `fn(paced)` every `every`
    ---seconds while `cur` is the step and `until_fn()` is false.
    function L.keep_driving(cur, fn, until_fn, every)
        local function go()
            if L._cur ~= cur then
                return
            end
            local ok, stop = pcall(until_fn)
            if ok and stop then
                return
            end
            -- A piece still gliding to its drop, or a model being claimed:
            -- the next action waits for it.
            if (L._carrying or 0) == 0 and not L._claiming then
                L._drive(fn, cur.ctx.paced)
            end
            L._after(cur.ctx.paced and (every or 0.8) or L.FF_STEP_S * 2, go)
        end
        go()
    end
end
