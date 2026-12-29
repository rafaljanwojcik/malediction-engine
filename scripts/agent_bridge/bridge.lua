-- luacheck: globals C GAME_REF pick send go p
-- Agent bridge, game side for the play console (scripts/agent_bridge/adapter.py ConsoleAdapter): loaded once
-- into a running console (scripts/play_console/console.lua) by the first chunk; then every chunk is
--   p(AB.call_file("<the adapter's numbered request file>"))
-- and prints exactly one JSON line. A request is DATA read from that file, never Lua source.
-- Ops: decision | answer | fallback | view | result | toward | reach_point | reach | card | orders | helpers.
-- A request may name its piloted `seat` (two piloted seats: it must); everything it gets is built for that seat.
--
-- The piloted seat's PUBLIC information only: the opponent's hand is read as a size (#hand, never an index),
-- its deck as a size, a face-down bid never (the console's helpers hold the bot's bid line back).
--
-- S154 (stage 2 S-C): the view, the decision text, the option list, the event lines and the queries are the
-- shared module lua/agent_view.lua (the mod runs the same file); this file loads a fresh copy of it and adds the
-- console's plumbing: the request file, the answer loop, the console's seat hooks and damage log, the fallback.

local Game = GAME_REF

local JSON = Game.Intent.json_decode

-- this file's directory (the deck guide and the module are found from it, wherever the console's cwd is)
local HERE = (function()
    local src = debug and debug.getinfo and debug.getinfo(1, "S").source or ""
    return src:gsub("^@", ""):match("^(.*)[/\\][^/\\]+$") or "scripts/agent_bridge"
end)()

---A fresh copy of the shared module (each load of this file starts a fresh bridge, as before the move).
local function load_view()
    local path = HERE .. "/../../lua/agent_view.lua"
    local f = io.open(path, "r")
    if not f then
        path = "lua/agent_view.lua"
        f = assert(io.open(path, "r"), "lua/agent_view.lua not found")
    end
    local text = f:read("a")
    f:close()
    -- the mod concatenates the file into one chunk (it sets the global AgentView and returns nothing)
    local chunk = assert(load(text .. "\nreturn AgentView", "@" .. path))
    return chunk()
end

local AB = load_view()

-- The console is the module's host: its global C (the pending item, the chat log and its seat tags, the piloted
-- seats, the held bids, the dead-answer filter), read when the module reads it, as the code read C before.
AB.C = setmetatable({}, {
    __index = function(_, k)
        local c = rawget(_G, "C")
        if type(c) == "table" then
            return c[k]
        end
        return nil
    end,
    __newindex = function(_, k, v)
        local c = rawget(_G, "C")
        if type(c) == "table" then
            c[k] = v
        end
    end,
})
AB.json = Game.json
AB.equip_fn = function(card, uid)
    _G.equip(card, uid)
end
-- round 13 (delegated ruling 24): every console seat plays a standard Seeker box (Game.DECKS, seeded by
-- Game.resolve_deck): its printed list is public; found by the seat's Seeker card
AB.standard_deck = function(pk)
    local sc = (State.players[pk] or {}).seeker_card
    -- S292 (G56: the boxes are named "Countess Morrida" and "Liena, Who Dreams", their Seeker cards "Countess Morrida
    -- Umberland" and "Kar-Mamok", so those two lists read "imported, hidden"): the box whose resolved deck's Seeker is
    -- the seat's Seeker card, keys in order
    local keys = {}
    for key, d in pairs(Game.DECKS or {}) do
        if type(d) == "table" then
            keys[#keys + 1] = key
        end
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local ok, r = pcall(Game.resolve_deck, key)
        if ok and type(r) == "table" and type(r.deck) == "table" and (r.seeker == sc or Game.DECKS[key].name == sc) then
            return r.deck, key
        end
    end
    return nil, "its Seeker (" .. tostring(sc) .. ") is not one of the standard boxes"
end
AB.read_decks = function()
    local f = io.open(HERE .. "/DECKS.md", "r") or io.open("scripts/agent_bridge/DECKS.md", "r")
    if not f then
        return nil
    end
    local text = f:read("a")
    f:close()
    return text
end

local me, opp_of, engaged, xz, r1 = AB._l.me, AB._l.opp_of, AB._l.engaged, AB._l.xz, AB._l.r1
local coded, line_seat, ap_left, describe, piloted =
    AB._l.coded, AB._l.line_seat, AB._l.ap_left, AB._l.describe, AB._l.piloted

local function current()
    if C.result or State.game_result then
        local r = C.result or {}
        local g = State.game_result or {}
        return {
            status = "over",
            outcome = r.outcome or g.outcome,
            winner = r.winner or g.winner,
            reason = r.reason or g.reason,
            round = r.round or State.round,
            mastery = r.mastery,
        }
    end
    local item = C.pending
    if not item then
        return { status = "waiting" }
    end
    if item.pk ~= me() then
        -- the other piloted seat is deciding: who decides is public, what it decides on is not
        return { status = "waiting", who = "opponent" }
    end
    return describe(item)
end

---A signature of what an action changes: if a delivered move / attack / cast / skill leaves it as it was and
---the same menu comes back, the engine did not carry it out.
local function signature()
    local act = State.current_activation
    local pl = State.players[me()] or {}
    local parts = { tostring(act and act.unit_id), tostring(ap_left()), tostring(#(pl.hand or {})), tostring(pl.echo) }
    local ids = {}
    for uid in pairs(State.units or {}) do
        ids[#ids + 1] = uid
    end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local u = State.units[uid]
        local x, z = xz(u.position)
        parts[#parts + 1] = uid .. ":" .. tostring(u.health) .. ":" .. tostring(r1(x)) .. "," .. tostring(r1(z))
    end
    parts[#parts + 1] = tostring(act and act.spell_played)
    return table.concat(parts, "|")
end

-- the prompts whose point answer moves the prompt's own unit (a granted move: Hit and Run, Relentless Surge ...)
local GRANTED_MOVE = { action_granted_move = true }

-- (fix round 12b, review9 B16 (12): "No valid targets" read "nothing changed"; S1: the Frenzied gate's "must charge")
local REASON_WORDS = {
    "Invalid",
    "invalid",
    "cannot",
    "can't",
    "refused",
    "blocked",
    "exceeds",
    "overlap",
    "not ",
    "No valid",
    "must charge",
    "may only",
    "locked into",
}

---Deliver option `code` of the current decision (or a raw `value`); the console runs the game on to the
---piloted seat's next decision. Returns { delivered, refused, reason, events, next, landed }.
local function answer(req)
    local item = C.pending
    if not item then
        return { error = "no decision pending" }
    end
    if item.pk ~= me() then
        return { error = "no decision of yours is pending (the opponent is deciding)" }
    end
    if req.id and req.id ~= AB.cur.id then
        -- S180 fix round (REVIEW180B M2): a decision of this seat is pending (above) and it is not the one answered;
        -- the agent side names the answered one by the number it was shown (core.py Core._shown_ids)
        return { error = "stale decision id " .. tostring(req.id) .. " (a newer decision is pending)" }
    end
    local d0 = item.decision
    local ty = d0 and d0.type
    local before = #C.log
    if AB.cur.full_item ~= item then
        AB.cur.full = AB.options(item)
        AB.cur.full_item = item
    end
    local sig0 = signature()
    local units0 = {}
    local own0 = {}
    for uid, u in pairs(State.units or {}) do
        units0[uid] = true
        if u.owner == me() and u.position then
            own0[uid] = { hp = u.health, engaged = engaged(uid), self = AB.self_lost_of(uid) }
        end
    end
    local opp_m0 = tonumber((State.players[opp_of(me())] or {}).mastery) or 0
    local staged0 = State.deploy_state and State.deploy_state.staged and #(State.deploy_state.staged[me()] or {})
    local label, kind
    local pilot0 = C.pilots and C.pilots[me()]
    if req.auto and C.pilots then
        C.pilots[me()] = (req.auto == "order") and "standing_order" or "auto"
    end
    local function restore_pilot()
        if C.pilots then
            C.pilots[me()] = pilot0
        end
    end
    -- the unit this answer may move: a granted / position prompt's unit, else the active unit
    local ctx0 = d0 and type(d0.context) == "table" and d0.context or {}
    local act0 = State.current_activation
    local mover = (ctx0.unit_id and State.units[ctx0.unit_id] and ctx0.unit_id) or (act0 and act0.unit_id)
    local mpos0 = mover and State.units[mover] and State.units[mover].position
    local mx0, mz0 = xz(mpos0)
    local moving = false
    -- fix round 12b (review9 B7): `own_move` -- the answer moves the unit itself (a move / shift / charge step, a
    -- granted move); a spell's point (a blast centre, a deploy point, a landing) only perhaps moves the prompt's unit
    local own_move = false
    local dest0 = nil
    if req.value ~= nil then
        local v = AB.clean_value(req.value)
        if v == nil then
            restore_pilot()
            return { error = "the answer value has a shape no answer has; nothing was sent" }
        end
        if type(v) == "table" then
            -- a point prompt reads `destination`; the agent may send `position`
            if v.position and not v.destination and ty ~= "deploy_place" then
                v.destination, v.position = v.position, nil
            end
            -- a raw deploy point goes to the staged unit the prompt is about (describe's staged_idx)
            if ty == "deploy_place" and v.position and not v.staged_idx then
                v.staged_idx = AB.cur.staged_idx or 1
            end
            -- fix round 12b (review9 B7): a point that moves the unit itself (a move / shift / charge step, a
            -- granted move); a spell's point (a blast centre, a deploy point, Telekinesis' landing for ANOTHER unit)
            -- is not this unit's move
            local act_v = v.action
            moving = v.destination ~= nil
            own_move = moving
                and (act_v == "move" or act_v == "shift" or act_v == "charge" or GRANTED_MOVE[ty or ""] == true)
            dest0 = v.destination
        end
        label = "value"
        kind = type(v) == "table" and v.action or nil
        local pp = (not d0 and item.kind == "placement" and type(v) == "table") and (v.destination or v.position) or nil
        if pp then
            -- round 12c (review9b N19): a free placement point, judged by the engine's own placement check and carried
            -- as the bot carries its own (AB.placement_answer); a refused point sends nothing
            local a, why = AB.placement_answer(item, pp[1], pp[3] or pp[2], v.yaw)
            if not a then
                restore_pilot()
                return {
                    refused = true,
                    -- round 12d: the point as the module prints one (AB.num: "999", never "999.0" under Lua 5.4)
                    reason = "the engine's placement check refuses ("
                        .. AB.num(pp[1])
                        .. ","
                        .. AB.num(pp[3] or pp[2])
                        .. "): "
                        .. tostring(why)
                        .. "; nothing was sent",
                    events = AB.events(),
                    next = current(),
                }
            end
            local list = AB.cur.list or {}
            list[#list + 1] = a
            C.answers = list
            label = a.label
            pick(#list)
        else
            send(v)
        end
    else
        local o = nil
        for _, x in ipairs(AB.cur.full) do
            if x.code == tostring(req.code) then
                o = x
            end
        end
        if not o then
            restore_pilot()
            return { error = "no option " .. tostring(req.code) }
        end
        label, kind = o.label, o.kind
        -- fix round 12b (review9 B7): a spell's "point" option moves nothing of this unit's (a granted move's point
        -- does: its prompt type says so)
        moving = o.kind == "move" or o.kind == "shift" or o.kind == "charge" or o.kind == "point"
        own_move = o.kind ~= "point" or GRANTED_MOVE[ty or ""] == true
        dest0 = type(o.send) == "table" and o.send.destination or nil
        if o.i then
            -- the bot's own answer (AB.options set C.answers to the list it numbered)
            C.answers = AB.cur.list
            pick(o.i)
        elseif o.call then
            o.call()
        elseif o.send ~= nil then
            send(o.send)
        else
            restore_pilot()
            return { error = "option " .. tostring(req.code) .. " cannot be delivered" }
        end
        -- review5 item 8: a skill option that names its target ("skill Heal on M9") answers the skill's target
        -- prompt with it, when that prompt follows for this seat and the engine lists the target
        if o.then_target then
            local p2 = C.pending
            local d2 = p2 and p2.decision
            if p2 and p2.pk == me() and d2 and d2.type == "action_select_skill_target" then
                local listed = false
                local vt = type(d2.context) == "table" and d2.context.valid_targets or {}
                for _, x in ipairs(type(vt) == "table" and vt or {}) do
                    local id = type(x) == "table" and (x.unit_id or x.id or x.target_id) or x
                    listed = listed or id == o.then_target
                end
                local c2 = type(d2.context) == "table" and d2.context or {}
                local mx = tonumber(c2.max_targets) or 1
                if listed and mx > 1 and not c2.distinct then
                    -- round 10 (review7 c1): a repeat-allowed multi-target skill (Onslaught: "up to three separate
                    -- melee attacks") named with ONE target makes every attack at it, as the seat's picker does when
                    -- that target is clicked max_targets times; a single target_id made one attack for the full AP
                    local rep = {}
                    for k = 1, mx do
                        rep[k] = o.then_target
                    end
                    send({ targets = rep })
                    label = label .. " (target " .. AB.code(o.then_target) .. " x" .. mx .. ")"
                elseif listed and mx <= 1 then
                    send({ target_id = o.then_target })
                    label = label .. " (target " .. AB.code(o.then_target) .. ")"
                end
            end
        end
    end
    restore_pilot()
    local fresh = {}
    for i = before + 1, #C.log do
        fresh[#fresh + 1] = tostring(C.log[i])
    end
    local refused, reason = false, nil
    if ty and C.shapes.refused(ty, fresh) then
        refused = true
        local rp = nil
        for i, s in ipairs(fresh) do
            if s:find("re-prompting", 1, true) then
                reason = s
                rp = i
            end
        end
        -- fix round 12b (review9 B14): the engine's own reason (the line its check printed before the re-prompt),
        -- not the re-prompt line's dump of the answer ("(table {destination=<table>})")
        for i = (rp or #fresh + 1) - 1, 1, -1 do
            local s = fresh[i]
            if not s:find("[OPP]", 1, true) and not s:find("re-prompting", 1, true) then
                for _, w in ipairs(REASON_WORDS) do
                    if rp and s:find(w, 1, true) and not reason:find(s, 1, true) then
                        reason = s .. " (the engine asks again)"
                        rp = nil
                    end
                end
            end
        end
        if reason then
            reason = reason:gsub(" ?%(table %b{}%)", "")
        end
    end
    local nxt = current()
    -- an action the engine did not carry out: the same menu again, nothing changed
    local acting = kind == "move" or kind == "shift" or kind == "charge" or kind == "attack" or kind == "skill"
    acting = acting or kind == "spell" or kind == "target"
    if
        not refused
        and acting
        and nxt.status == "decision"
        and C.pending
        and C.pending.decision
        and C.pending.decision.type == "action_choose_action"
        and ty == "action_choose_action"
        and signature() == sig0
    then
        refused = true
        for i = #fresh, 1, -1 do
            for _, w in ipairs(REASON_WORDS) do
                if not reason and fresh[i]:find(w, 1, true) and not fresh[i]:find("[OPP]", 1, true) then
                    reason = fresh[i]
                end
            end
        end
        reason = reason or "the engine did not carry it out (nothing changed)"
    end
    -- round 10 (review7 c3): a Reforge target the engine did not take re-opens the ITEM picker (phases.lua: a target
    -- not offered, or one without the confirm dialog's `confirmed`): refused, with the engine's line or the rule it
    -- checks
    if
        not refused
        and ty == "action_select_skill_reforge_target"
        and not tostring(label):lower():find("cancel", 1, true)
        and req.value ~= "cancel"
        and C.pending
        and C.pending.pk == me()
        and C.pending.decision
        and C.pending.decision.type == "action_select_skill_reforge_item"
    then
        refused = true
        for i = #fresh, 1, -1 do
            local s = fresh[i]
            if not reason and not s:find("[OPP]", 1, true) and (s:find("valid", 1, true) or s:find("No ", 1, true)) then
                reason = s
            end
        end
        reason = reason
            or (
                "the engine did not equip it there and re-opened the item picker (Reforge: an ally you own within "
                .. tostring((APSkills and APSkills.DEFINITIONS and (APSkills.DEFINITIONS.Reforge or {}).range) or 6)
                .. "\", unengaged, with a free item slot and a rank at least the item's; the targets listed were the "
                .. "ones it accepts)"
            )
    end
    -- a place the engine refused: the same prompt again with the same unit staged
    local staged1 = State.deploy_state and State.deploy_state.staged and #(State.deploy_state.staged[me()] or {})
    if not refused and ty == "deploy_place" and C.pending and C.pending.decision and C.pending.decision.type == ty then
        if staged1 == staged0 then
            refused = true
            for i = #fresh, 1, -1 do
                for _, w in ipairs(REASON_WORDS) do
                    if not reason and fresh[i]:find(w, 1, true) then
                        reason = fresh[i]
                    end
                end
            end
            reason = reason or "the engine did not place the unit there"
        end
    end
    -- the enemy acted since this answer and hurt the seat: damage, a new engagement, a defeat, a husk claim
    local opp_acted = false
    for k, s in ipairs(fresh) do
        local by = line_seat(before + k)
        if s:find("[OPP]", 1, true) and (by == nil or by ~= me()) then
            opp_acted = true
        end
    end
    local alarm = {}
    if opp_acted then
        for uid, o in pairs(own0) do
            local u = State.units[uid]
            if not u or not u.position or (u.health ~= nil and u.health <= 0) then
                alarm[#alarm + 1] = AB.code(uid) .. " defeated"
            else
                -- round 17b: the damage the enemy dealt, not all the hp lost: the seat's own move into Hazardous
                -- terrain, its activation-start tick, its own Decaying, Recoil or Death Throes are no enemy act (their
                -- `[damage]` event lines say what they were)
                local took = (o.hp and u.health) and (o.hp - u.health - (AB.self_lost_of(uid) - (o.self or 0))) or 0
                if took > 0 then
                    alarm[#alarm + 1] = AB.code(uid) .. " took " .. took .. " damage"
                end
                if not o.engaged and engaged(uid) then
                    alarm[#alarm + 1] = AB.code(uid) .. " engaged"
                end
            end
        end
        local opp_m1 = tonumber((State.players[opp_of(me())] or {}).mastery) or 0
        if opp_m1 >= opp_m0 + 10 then
            alarm[#alarm + 1] = "the enemy gained " .. (opp_m1 - opp_m0) .. " mastery (a claim?)"
        end
    end
    if reason then
        -- round 11 (review8 B10): "off the battlefield" with its rule (the whole base inside the board)
        local dest = type(req.value) == "table" and req.value.destination or dest0
        reason = coded(AB.explain_reason(reason, mover, type(dest) == "table" and dest or nil))
    end
    -- where a deployed unit landed
    local landed = {}
    for uid, u in pairs(State.units or {}) do
        if not units0[uid] and u.position and u.owner == me() then
            local x, z = xz(u.position)
            landed[#landed + 1] = AB.code(uid)
                .. " ("
                .. tostring(u.card_name)
                .. ") at ("
                .. r1(x)
                .. ","
                .. r1(z)
                .. ")"
        end
    end
    -- where a move / shift / charge / granted move left the unit it moved
    local moved_to, move_waiting = nil, nil
    if kind == "move" or kind == "shift" or kind == "charge" then
        moving, own_move = true, true
    end
    if moving and mover and mx0 then
        local mu = State.units[mover]
        local mx1, mz1 = xz(mu and mu.position)
        if mx1 then
            local dd = Movement.to_inches(math.sqrt((mx1 - mx0) ^ 2 + (mz1 - mz0) ^ 2))
            if dd > 0.05 or (refused and own_move) then
                -- a refused move: the unit's position now (where it stayed), flagged
                moved_to = { unit = AB.code(mover), x = r1(mx1), z = r1(mz1), moved = r1(dd), stayed = refused or nil }
            elseif
                own_move
                and not refused
                and C.pending
                and (
                    C.pending.pk ~= me()
                    or not (C.pending.decision and C.pending.decision.type == "action_choose_action")
                )
            then
                -- fix round 12b (review9 B7): delivered, and the unit has not moved yet: the engine holds the move
                -- on a prompt first (an enemy's free hit as it leaves an engagement, a reaction window). Its position
                -- now, from the engine, and the point it was sent to; never "moved to" its own start
                local wx, wz = xz(dest0)
                move_waiting = {
                    unit = AB.code(mover),
                    x = r1(mx1),
                    z = r1(mz1),
                    to_x = wx and r1(wx) or nil,
                    to_z = wz and r1(wz) or nil,
                    text = AB.code(mover) .. " has not moved yet (still at (" .. tostring(r1(mx1)) .. "," .. tostring(
                        r1(mz1)
                    ) .. "))" .. (wx and (": its move to (" .. tostring(r1(wx)) .. "," .. tostring(
                        r1(wz)
                    ) .. ")") or "") .. " waits on a prompt the engine raised first",
                }
            end
        elseif own_move then
            moved_to = { unit = AB.code(mover), gone = true }
        end
    end
    return {
        delivered = label,
        refused = refused or nil,
        reason = reason,
        moved_to = moved_to,
        move_waiting = move_waiting,
        events = AB.events(),
        landed = (#landed > 0) and landed or nil,
        alarm = (#alarm > 0) and alarm or nil,
        next = nxt,
    }
end

---A request from a file the adapter wrote: the chunk that calls this names only that file, so a request is
---data, never Lua source.
function AB.call_file(path)
    local f = io.open(path, "r")
    if not f then
        return Game.json({ error = "no request file" })
    end
    local text = f:read("a")
    f:close()
    return AB.call(text)
end
-- ---------------------------------------------------------------------------
-- Round 4: the agent's seat decides everything a human seat decides. The console plays it as a bot seat (so
-- the engine's dice, carries and drops run headless); these hooks hand back what a bot seat decides silently.
-- ---------------------------------------------------------------------------

-- Round 17b: the damage each unit took that its OWN side caused (AB.enemy_caused false), for the answer's alarm
-- ("the enemy acted against you") and the view's `self_lost`: settled instances add up in AB._self_lost; one still
-- open (a lethal window waits on a prompt) counts what it has taken so far.
AB._self_lost = AB._self_lost or {}
AB._self_open = AB._self_open or {}
AB._forcing = AB._forcing or 0

---The hp `uid` has lost so far to damage its own side caused (0 when none).
function AB.self_lost_of(uid)
    local n = AB._self_lost[uid] or 0
    for inst in pairs(AB._self_open) do
        if inst.tid == uid then
            local u = State.units[uid]
            n = n + math.max(0, inst.hp0 - math.max(0, tonumber(u and u.health) or 0))
        end
    end
    return n
end

---Round 17b: was this damage to `tid` dealt by the other side? false only when its source is the unit's own side:
---Hazardous terrain entered by its own move or ticking at its own activation start (a forced move's tick is the
---forcer's: an own spell's, else the enemy's), a source unit of its own side (Penance), an own spell, the Death
---Throes of a unit of its side, its own Recoil, its own Decaying. Anything else (an attack, an enemy's unit or spell,
---Noxious Fumes, Dire, a damage of no known source) is the enemy's, as every hp loss was before.
function AB.enemy_caused(tid, context, amount)
    local j = AB._judged and AB._judged[tid]
    if j and not j.read then
        -- S350 (M44 review round): the judgement of the damage now entering (Combat.apply_damage above), read once
        j.read = true
        return false
    end
    local u = State.units[tid]
    local owner = u and u.owner
    if owner == nil then
        return true
    end
    local c = type(context) == "table" and context or {}
    local function frame_seat()
        local okf, f = pcall(AB.spell_frame)
        return okf and type(f) == "table" and f.seat or nil
    end
    if c.source == "terrain" then
        if AB._forcing > 0 then
            local seat = frame_seat()
            return seat == nil or seat ~= owner
        end
        return false
    end
    local su = type(c.source_unit_id) == "string" and State.units[c.source_unit_id] or nil
    if su and su.owner ~= nil then
        return su.owner ~= owner
    end
    if c.source == "spell" then
        local seat = frame_seat()
        return seat == nil or seat ~= owner
    end
    if c.source ~= nil then
        return true
    end
    local dy = AB._dying and AB._dying[#AB._dying]
    if dy then
        return dy.owner == nil or dy.owner ~= owner
    end
    local act = State.current_activation
    local active = act and act.unit_id == tid
    local okr, recoil = pcall(EffectRegistry.has_skill, tid, "Recoil")
    if active and okr and recoil and tonumber(amount) == 1 then
        return false
    end
    -- S270 (item 3): Fang of the Damned's 3, a cost the bearer pays (AB.relic_source, read, not spent)
    local okf, relic = pcall(AB.relic_source, tid, "cost")
    if okf and relic then
        return false
    end
    local oka, au = pcall(AB.aura_sources, tid, amount)
    if oka and type(au) == "table" and #au > 0 then
        for _, s in ipairs(au) do
            if not s:find("^its own ") then
                return true
            end
        end
        return false
    end
    return true
end

function AB.install_damage_log()
    if AB._damage_hooked or not (Combat and Combat.apply_damage) then
        return
    end
    AB._damage_hooked = true
    AB._dying = {}
    -- S333 step 11 (F27): the damage that landed on each unit, after every reduction (lua/combat.lua hands it to
    -- GameLog.damage at the one place damage lands), so the damage line can say a blow dealt more than the health
    AB._landed = {}
    -- S350 (step 13 M55, 017 p2 / 018 p2: a unit's "[damage]" line came after its own Last Wail action, which the
    -- defeat pipeline runs before apply_damage's on_complete): the line of a damage is written where it lands
    AB._at_landing = {}
    local real_gd = GameLog and GameLog.damage
    if type(real_gd) == "function" then
        AB._landing_hooked = true
        GameLog.damage = function(tid, amount, ...)
            if tid ~= nil then
                AB._landed[tid] = tonumber(amount)
                local f = AB._at_landing[tid]
                if f then
                    AB._at_landing[tid] = nil
                    pcall(f)
                end
            end
            return real_gd(tid, amount, ...)
        end
    end
    -- round 17b: a forced move under way (its Hazardous tick runs inline, the sync forced shape: movement.lua)
    for _, name in ipairs({ "force_push", "force_pull", "teleport_unit", "fire_swap_moves" }) do
        local real = Movement and Movement[name]
        if type(real) == "function" then
            Movement[name] = function(...)
                AB._forcing = AB._forcing + 1
                local r = table.pack(pcall(real, ...))
                AB._forcing = AB._forcing - 1
                if not r[1] then
                    error(r[2], 0)
                end
                return table.unpack(r, 2, r.n)
            end
        end
    end
    local real_pd = Combat.process_defeat
    if real_pd then
        Combat.process_defeat = function(uid, killer, cb, ...)
            local u = State.units[uid]
            local okd, dt = pcall(EffectRegistry.has_skill, uid, "Death Throes")
            local mark = nil
            if u and okd and dt then
                -- the unit by id between \1 marks: each seat's events name it by that seat's own code
                mark = { code = "\1" .. tostring(uid) .. "\1", card = u.card_name, owner = u.owner }
                AB._dying[#AB._dying + 1] = mark
            end
            local function unmark()
                for i = #AB._dying, 1, -1 do
                    if AB._dying[i] == mark then
                        table.remove(AB._dying, i)
                    end
                end
            end
            if mark and type(cb) == "function" then
                return real_pd(uid, killer, function(...)
                    unmark()
                    return cb(...)
                end, ...)
            end
            local r = { real_pd(uid, killer, cb, ...) }
            if mark then
                unmark()
            end
            return table.unpack(r)
        end
    end
    local real_ad = Combat.apply_damage
    local logged_ad
    -- round 17b: damage the unit's own side caused (AB.enemy_caused, judged as it enters) is kept in AB._self_lost
    Combat.apply_damage = function(tid, amount, context, on_complete, ...)
        local u = State.units[tid]
        local oke, enemy = pcall(AB.enemy_caused, tid, context, amount)
        if not (u and oke and enemy == false) then
            return logged_ad(tid, amount, context, on_complete, ...)
        end
        local inst = { tid = tid, hp0 = tonumber(u.health) or 0 }
        AB._self_open[inst] = true
        -- S350 (step 13 M44, review round): the judgement made here, before the damage log spends a relic's cost
        -- (AB.relic_source, Fang of the Damned's 3), is the one the view's hit record reads once as the damage is
        -- announced (AB.note_hit_source -> AB.enemy_caused): asked again there, the spent cost no longer says "own"
        AB._judged = AB._judged or {}
        AB._judged[tid] = inst
        local function settle()
            if AB._judged[tid] == inst then
                AB._judged[tid] = nil
            end
            if AB._self_open[inst] then
                AB._self_open[inst] = nil
                local u1 = State.units[tid]
                local n = math.max(0, inst.hp0 - math.max(0, tonumber(u1 and u1.health) or 0))
                AB._self_lost[tid] = (AB._self_lost[tid] or 0) + n
            end
        end
        if type(on_complete) == "function" then
            return logged_ad(tid, amount, context, function(...)
                settle()
                return on_complete(...)
            end, ...)
        end
        local r = table.pack(logged_ad(tid, amount, context, on_complete, ...))
        settle()
        return table.unpack(r, 1, r.n)
    end
    logged_ad = function(tid, amount, context, on_complete, ...)
        local u = State.units[tid]
        -- round 11 (review8 B4): the source of this damage, for a damage prompt that names no attacker (AT STAKE)
        local rec = nil
        if u and AB.note_damage then
            AB.note_damage(tid, context)
            rec = AB._dsrc[tid]
        end
        local function forget()
            if rec and AB._dsrc[tid] == rec then
                AB._dsrc[tid] = nil
            end
        end
        local src = u and AB.damage_source(context, tid, amount)
        if src and src == AB.relic_source(tid, "cost") then
            -- S270 (item 3): Fang's 3 is named once per activation (spent now, before any damage it sets off)
            AB.relic_source(tid, "cost", nil, true)
        end
        if not src then
            local said = AB.attack_damage_note(tid, amount, context)
            if type(on_complete) == "function" then
                return real_ad(tid, amount, context, function(...)
                    forget()
                    said()
                    return on_complete(...)
                end, ...)
            end
            local r0 = { real_ad(tid, amount, context, on_complete, ...) }
            forget()
            said()
            return table.unpack(r0)
        end
        -- the unit by id between \1 marks (AB.seat_line names it by the reading seat's code)
        local hp0, code, card = tonumber(u.health) or 0, "\1" .. tostring(tid) .. "\1", u.card_name
        AB._landed[tid] = nil
        -- S392 (check games item 2, planeval14 008 p1: Recoil's 1 on Athan reduced to 0 by the Aegis aura, no line):
        -- the unit's own damage modifiers as it is dealt (AB.damage_mod_words), read before the damage changes them
        local okm0, mods0 = pcall(AB.damage_mod_words, tid)
        mods0 = (okm0 and type(mods0) == "string") and mods0 or ""
        -- and what its own reductions alone leave of it (Templates.reduced_for, the pipeline's reduction handlers)
        local oke0, own0 = false, nil
        if Templates and Templates.reduced_for and tonumber(amount) then
            oke0, own0 = pcall(Templates.reduced_for, tid, tonumber(amount))
        end
        own0 = (oke0 and tonumber(own0)) or nil
        local noted = false
        local function note()
            if noted then
                return
            end
            noted = true
            forget()
            local u1 = State.units[tid]
            local lost = hp0 - math.max(0, tonumber(u1 and u1.health) or 0)
            -- S392: what landed (GameLog.damage's figure; nothing landed with the landing hooked: 0) when the unit's
            -- own reductions or increases made it differ from the damage dealt: its own line, after the "lost" line
            -- (that line is read whole by core.py and mine_games.py and keeps its shape)
            local asked = tonumber(amount)
            local got = AB._landed[tid]
            if got == nil and AB._landing_hooked then
                got = 0
            end
            local function suffered_line()
                if mods0 ~= "" and asked and got and got ~= asked and C and type(C.log) == "table" then
                    local before = " before its reductions and other effects: an absorb, a ward or a prevention"
                    if got > asked then
                        before = " before its increases"
                    elseif own0 == nil or own0 == got then
                        before = " before its reductions"
                    end
                    C.log[#C.log + 1] = "[damage] "
                        .. code
                        .. " ("
                        .. tostring(card)
                        .. ") suffered "
                        .. got
                        .. " from "
                        .. src
                        .. " ("
                        .. asked
                        .. before
                        .. "; it has "
                        .. mods0
                        .. ")"
                end
            end
            if lost > 0 and C and type(C.log) == "table" then
                C.log[#C.log + 1] = "[damage] "
                    .. code
                    .. " ("
                    .. tostring(card)
                    .. ") lost "
                    .. lost
                    .. " health to "
                    .. src
                -- S333 step 11 (F27, r019: "lost 1 health to a spell" from a spell that dealt 3): the damage dealt
                -- past the health, on its own line (the line above is read whole to its end by core.py and
                -- mine_games.py, so it keeps its shape)
                local dealt = AB._landed[tid]
                if dealt and dealt > lost then
                    C.log[#C.log + 1] = "[damage] "
                        .. code
                        .. " ("
                        .. tostring(card)
                        .. ") was dealt "
                        .. dealt
                        .. ", more than the "
                        .. hp0
                        .. " health it had"
                end
            end
            suffered_line()
            AB._landed[tid] = nil
        end
        local unhook = AB.at_landing(tid, note) -- S350 (M55): said where it lands, before the defeat pipeline runs
        local function settled()
            unhook()
            note()
        end
        if type(on_complete) == "function" then
            return real_ad(tid, amount, context, function(...)
                settled()
                return on_complete(...)
            end, ...)
        end
        local r = { real_ad(tid, amount, context, on_complete, ...) }
        settled()
        return table.unpack(r)
    end
    -- S270 (item 3): health recovered, one line per heal that raised it (the damage line's shape): who, old -> new,
    -- the amount, the source (AB.heal_source: the skill, the spell resolving, the relic use), and the healer
    local real_rh = Combat.recover_health
    if real_rh then
        Combat.recover_health = function(uid, amount, context, ...)
            local u = State.units[uid]
            local hp0 = u and tonumber(u.health)
            local r = { real_rh(uid, amount, context, ...) }
            local u1 = State.units[uid]
            local hp1 = u1 and tonumber(u1.health)
            if hp0 and hp1 and hp1 > hp0 and C and type(C.log) == "table" then
                local c = type(context) == "table" and context or {}
                local okw, what = pcall(AB.heal_source, {
                    unit_id = uid,
                    amount = hp1 - hp0,
                    requested = tonumber(amount), -- S270 fix round: what the caller asked for (a relic asks 5)
                    source = c.source,
                    skill_name = c.skill_name,
                    source_unit_id = c.source_unit_id,
                })
                what = okw and type(what) == "string" and what or nil
                local by = type(c.source_unit_id) == "string"
                    and c.source_unit_id ~= uid
                    and State.units[c.source_unit_id]
                C.log[#C.log + 1] = "[heal] \1"
                    .. tostring(uid)
                    .. "\1 ("
                    .. tostring(u1.card_name)
                    .. ") "
                    .. hp0
                    .. " -> "
                    .. hp1
                    .. " (healed "
                    .. (hp1 - hp0)
                    .. (what and (", " .. what) or "")
                    .. ")"
                    .. (by and (" from \1" .. c.source_unit_id .. "\1 (" .. tostring(by.card_name) .. ")") or "")
            end
            return table.unpack(r)
        end
    end
end

---The damage modifiers `tid` has now, as the damage lines name them: its live Frailty, Resistance and Shielded
---levels (AB.live_level: the handlers' own condition read), and, where its own Resistance is 0, a Resistance the
---engine gives it from an aura (S392, check games item 2: AB.resistance_words, the reduction pipeline's own rows:
---"Resistance 1 (Guardian's Aegis aura of <unit> (<card>))"). "" when none.
---@param tid string
---@return string
function AB.damage_mod_words(tid)
    local out = {}
    local function namer(id)
        local su = State.units[id]
        return "\1" .. tostring(id) .. "\1" .. (su and (" (" .. tostring(su.card_name) .. ")") or "")
    end
    for _, name in ipairs({ "Frailty", "Resistance", "Shielded" }) do
        local ok, lv = pcall(AB.live_level, tid, name)
        if ok and tonumber(lv) and lv > 0 then
            out[#out + 1] = name .. " " .. lv
        elseif name == "Resistance" and AB.resistance_words then
            local okw, rw = pcall(AB.resistance_words, tid, namer)
            local aura = okw
                and type(rw) == "string"
                and rw:find(" aura of ", 1, true)
                and rw:match("^Resistance %d+ %b()")
            if aura then
                out[#out + 1] = aura
            end
        end
    end
    return table.concat(out, ", ")
end

---S350 (step 13 M35, 002 p1 / 020 p1: "rolled damage 3" under Frailty 2 and no line for the 5 suffered; C23, 021 p2:
---"rolled damage 1; Resistance 1 applies" with the 0 dealt unsaid): an attack's damage on `tid` gets a line only when
---what landed (after every reduction and extra: the figure GameLog.damage gets) differs from the damage rolled, written
---where it lands; nothing landed at all (a reduction to 0) reads "suffered 0". The unit's Frailty / Resistance /
---Shielded levels are named beside it (what may have changed it; the engine's own figure is the one given). Returns
---the function the damage's end calls (it writes the line if the landing did not).
---@return fun()
function AB.attack_damage_note(tid, amount, context)
    local u = State.units[tid]
    local asked = tonumber(amount)
    local c = type(context) == "table" and context or {}
    if not (u and asked and asked > 0 and (c.source == "attack" or c.source == "reactive_charge")) then
        return function() end
    end
    local code, card = "\1" .. tostring(tid) .. "\1", u.card_name
    local done = false
    AB._landed[tid] = nil
    local function mods()
        local okw, w = pcall(AB.damage_mod_words, tid)
        w = (okw and type(w) == "string") and w or ""
        return (w ~= "") and ("; it has " .. w) or ""
    end
    local function line(dealt)
        if done then
            return
        end
        done = true
        if dealt ~= asked and C and type(C.log) == "table" then
            C.log[#C.log + 1] = "[damage] "
                .. code
                .. " ("
                .. tostring(card)
                .. ") suffered "
                .. dealt
                .. " from the attack (rolled "
                .. asked
                .. mods()
                .. ")"
        end
    end
    local function landed()
        local dealt = AB._landed[tid]
        if dealt ~= nil then
            line(dealt)
        end
    end
    local unhook = AB.at_landing(tid, landed)
    return function()
        unhook()
        if not done and (AB._landed[tid] ~= nil or AB._landing_hooked) then
            -- (with the landing hooked, nothing landed means a reduction or Phasing took it all: 0 suffered)
            line(AB._landed[tid] or 0)
        end
    end
end

---S350 (M55): `f` runs once, where the next damage on `tid` lands (GameLog.damage); a damage on the same unit
---inside it (its own pipeline) takes the slot for itself and gives it back when it ends. The returned function takes
---`f` off (the damage ended, landed or not).
function AB.at_landing(tid, f)
    AB._at_landing = AB._at_landing or {}
    local prev = AB._at_landing[tid]
    AB._at_landing[tid] = f
    return function()
        if AB._at_landing[tid] == f then
            AB._at_landing[tid] = prev
        elseif AB._at_landing[tid] == nil and prev then
            AB._at_landing[tid] = prev -- (f ran at its landing: the outer damage waits on)
        end
    end
end

AB.seat_hooks = AB.seat_hooks or false
function AB.install_seat_hooks()
    if AB.seat_hooks or not C then
        return
    end
    AB.seat_hooks = true
    -- terrain / husk placement and retaliation offers reach the seat (helpers.lua answers them for a console pilot)
    if C.auto then
        C.auto.placement = nil
        C.auto.retaliation_offer = nil
    end
    -- S158 (review9b N1): the source-line seat hook that used to sit here (State.is_bot answering "not a bot" for
    -- spells_swift.lua's responder_is_bot line only) is gone. The console marks every piloted seat REMOTE
    -- (scripts/play_console/console.lua C.mark_remote), so the engine raises every choice of the seat as its own
    -- prompt -- the reaction window AND the S152 audit's other choice reads, which the hook never reached.
    -- damage the chat does not explain (Death Throes and other on-defeat effects, terrain, splash, spells): one event
    -- line per unit that lost health, naming the source; an attack's own roll line already says its damage
    AB.install_damage_log()
    -- who claimed each husk, and every spell cast (public), from the engine's own claim and cast
    AB.install_claim_log()
    -- fix round 12b (review9 E1): a hand a card lets this seat look at (Mind Harvest), for that seat alone
    AB.install_reveal_hook()
    -- S158: a proactive swift at a quiet point is the seat's own proactive_swift_window prompt now (a remote seat is
    -- never asked through SpellsSwift.bot_proactive_chooser), so the old chooser override for the standing order
    -- `orders proactive` is gone with it: the bot never casts with the agent's echo.
end

---A stalled pilot's decision answered by the Hard bot: the bot's first answer for the requesting seat (its own
---list as the console offers it), delivered with the seat's pilot recorded as "hard_fallback". Returns the
---decision type, the answer's label and who decides next; the seat's events stay for its next request.
function AB.fallback()
    local item = C.pending
    if not item or item.pk ~= me() then
        return { error = "no decision of this seat is pending" }
    end
    local ok, list = pcall(Bot.answers, item)
    list = C.offered(item, ok and list or {})
    local first = list[1]
    if not first then
        return { error = "the bot has no answer" }
    end
    local ty = item.decision and item.decision.type or ("turn:" .. tostring(item.kind) .. ":" .. tostring(item.stage))
    local pilot0 = C.pilots and C.pilots[me()]
    if C.pilots then
        C.pilots[me()] = "hard_fallback"
    end
    C.answers = list
    -- the seat's shown decision is gone: an answer to its old id is stale from here on
    AB.cur.item = nil
    AB.cur.full_item = nil
    AB.cur.id = AB.cur.id + 1
    local okp, err = pcall(pick, 1)
    if C.pilots then
        C.pilots[me()] = pilot0
    end
    if not okp then
        error(err, 0)
    end
    local nxt = C.pending
    return {
        delivered = tostring(first.label),
        type = ty,
        pending = nxt and nxt.pk or nil,
        over = (C.result or State.game_result) and true or nil,
    }
end

function AB.call(text)
    -- S186 cover round (verify m2): an outside entry -- a quiet section left open by an aborted call is closed
    if Engagement and Engagement.quiet_heal then
        Engagement.quiet_heal()
    end
    -- a unit an aborted trial-point probe left is put back first (fix round 11b A6; the module's entry points do it)
    AB.probe_recover()
    AB._ext_memo = {}
    AB._rc = {}
    local asking = nil
    -- S186 fix round (review M4c): only an op that plays the game on (decision, answer, fallback) may leave the
    -- engagement recomputed; a query leaves it as it found it
    local plays = false
    local ok, res = pcall(function()
        local req = JSON(text)
        plays = req.op == "decision" or req.op == "answer" or req.op == "fallback"
        AB.install_seat_hooks()
        -- the requesting seat: named by the request (the Python side sets it from the pilot's token) and one the
        -- console pilots; with two piloted seats a request without one is refused, never read as C.me
        local seat = req.seat
        if seat ~= nil then
            if not (type(seat) == "string" and piloted(seat)) then
                return { error = "not a piloted seat" }
            end
        elseif AB.two_seats() then
            return { error = "a request names its seat when both seats are piloted" }
        else
            seat = C.me
        end
        AB.enter_seat(seat)
        asking = seat
        if req.op == "answer" or req.op == "fallback" then
            AB._ext_memo = nil -- the game runs on inside an answer: nothing read before it may be reused
            AB._rc = nil
        end
        if req.op == "orders" then
            -- the standing orders core.py applies; the bridge reads only the proactive-swift switch
            AB.orders = { proactive = req.proactive == true }
            return { ok = true }
        end
        if req.op == "decision" then
            if not C.pending and not C.result then
                go() -- the console's game runs on to the piloted seat's next decision
                AB._rc = {}
            end
            local r = current()
            r.events = AB.events()
            return r
        elseif req.op == "answer" then
            return answer(req)
        elseif req.op == "fallback" then
            return AB.fallback()
        elseif req.op == "result" then
            return current()
        end
        -- the agent's queries (view, toward, reach, reach_point, place_near, check_move, check_place, card,
        -- odds, threats, combos, husks, kill_plan): the shared module's
        return AB.query(req)
    end)
    AB.leave_seat()
    AB._ext_memo = nil
    AB._rc = nil
    -- every probe of this call restored itself (plain Lua: pcall holds here): forget the records, never revert from
    -- them later -- an answer's move may land the unit on a table a probe used (the engine keeps the destination
    -- table it is given), and the next call would read that real move as a probe left behind
    AB._probes = {}
    -- the helpers put units on trial points for their checks, and the charge door recomputes engagement from where
    -- the units stand at that moment (Phases._charge_landing: Engagement.update); recompute it from the real board
    if plays and Engagement and Engagement.update then
        pcall(Engagement.update)
    end
    C.buf = {}
    if not ok then
        return Game.json({ error = tostring(res) })
    end
    -- round 18 (ruling 40): the asking seat's OWN open cast walks (helpers.lua C.walks_open), never the other seat's:
    -- core.py holds a "{walk=N}" line until "{walk=N played}" and drops one of a walk neither open nor played
    if type(res) == "table" and asking and type(C.walks_open) == "function" then
        local okw, w = pcall(C.walks_open, asking)
        if okw and type(w) == "table" and #w > 0 then
            res.walks_open = w
        end
    end
    return Game.json(res)
end

return AB
