-- luacheck: ignore
-- session helpers for the play console
local p = C.out
Bot.HARD.ANCHOR_PLACED_RADIUS = 0.95 -- headless: no standee object, so use a big-base radius (avoid overlapping deploys)
C.auto.placement = true
C.auto.setup_bid_tiebreak_roll = true
C.auto.retaliation_offer = true
C.auto.die_roll = true
C.flush_log = function()
    for i = C.log_seen + 1, #C.log do
        local s = C.log[i]
        if
            not (
                s:find("thresh=", 1, true)
                or s:find("No valid claims", 1, true)
                or s:find("relentless_surge -> generic decline", 1, true)
            )
        then
            p("  | " .. s)
        end
    end
    C.log_seen = #C.log
end
-- S117: a bid is face-down (rules 3.7 / 4.1) -- the OPP line for a bid card is
-- held back until the piloted seat has answered its own bid (or the game has
-- moved past the bids), and a placeholder is printed instead. A pass is public.
local BID_TYPES = { setup_bid = true, initiative_bid_challenger = true, initiative_bid_holder = true }
C.held_bids = {}
C.log_seat = C.log_seat or {}
-- an "[OPP]" line is tagged with the seat whose answer it reports (C.log_seat[i]): with two piloted seats every
-- answer gets a line and each seat's reader (scripts/agent_bridge/bridge.lua AB.seat_line) keeps only the other's
local function push(line, pk)
    C.log[#C.log + 1] = line
    C.log_seat = C.log_seat or {}
    C.log_seat[#C.log] = pk
end
local function release_bids()
    for _, h in ipairs(C.held_bids) do
        if type(h) == "table" then
            push(h.line .. "  [revealed]", h.pk)
            -- round 13 (review10a T1): a seat's later mulligan answers, held with its first
            for _, more in ipairs(h.more or {}) do
                push(more .. "  [revealed]", h.pk)
            end
        else
            push(h .. "  [revealed]", nil)
        end
    end
    C.held_bids = {}
end
local function is_pass(ans)
    local v = ans.value
    -- the holder's no-bid answer is the engine's "forfeit" (the agent reads it "pass the bid"): a pass like the other
    return tostring(ans.label):find("pass", 1, true) ~= nil
        or v == "pass"
        or v == "forfeit"
        or (type(v) == "table" and v.pass == true)
end
---True when the answer's label or value names a card the answering seat holds in hand right now (before the
---answer lands): the line then carries a card_name mark, so a reader redacts it unless the play is public
---(bridge.lua AB.seat_line). A raw value may be a bare card-name string, without its card_name field.
local function names_hand_card(pk, text)
    local pl = State.players and State.players[pk]
    for _, c in ipairs(pl and pl.hand or {}) do
        local n = type(c) == "table" and (c.name or c.card_name) or c
        if type(n) == "string" and n ~= "" and text:find(n, 1, true) then
            return true
        end
    end
    return false
end
-- fix round 12b (review9 B1, B2, B13): an answer sent as a raw value (console.lua send(): label "me") or under the
-- bot's "generic" label is told by its public part (the shared module's AgentView.opp_answer_text: the step, its
-- target, its point, the spell a target prompt is for, a card the text reveals); a card from the hand outside a
-- public play stays a {card_name} mark, which the reader redacts. Without the module loaded (a plain console
-- session) the line is the label and the value, as before.
local function opp_line(item, ans)
    local d = item.decision
    local u = State.current_activation and State.current_activation.unit_id
    local where = ""
    if u and State.units[u] then
        local q = State.units[u].position
        where = string.format(" @(%.1f,%.1f) hp%s", q.x or q[1], q.z or q[3], tostring(State.units[u].health))
    end
    local what = tostring(ans.label) .. " " .. (ans.value ~= nil and C.ser(ans.value) or "")
    local av = rawget(_G, "AgentView")
    local ok, w = false, nil
    if not d and item.kind == "placement" then
        -- round 16 (review13a E13, review13c G10): a terrain piece or a husk placed on the board is public (TERRAIN
        -- and HUSKS show it): the point, never "(a hidden choice)"
        local lab = tostring(ans.label or ""):gsub(" %(spread%)$", "")
        ok, w = true, (lab == "skip terrain") and "skips placing terrain" or ("places " .. lab)
    elseif type(av) == "table" and type(av.opp_answer_text) == "function" then
        ok, w = pcall(av.opp_answer_text, d, ans.label, ans.value, what, function(text)
            return names_hand_card(item.pk, text)
        end)
    end
    if ok and type(w) == "string" then
        what = w
    elseif not what:find("card_name", 1, true) and names_hand_card(item.pk, what) then
        what = what .. " {card_name=?}"
    end
    return "[OPP] "
        .. tostring(d and d.type or item.kind)
        .. " -> "
        .. what
        .. " (act="
        .. tostring(u and u:gsub("^deployed_", ""))
        .. where
        .. ")"
end
local raw_act = Bot._act
-- round 10 (agent bridge, review7 (e)): an engine line about a play that did not happen ("Target no longer valid for
-- Horned Helmet.") names a card still in the answering seat's hand. Such a line printed while a seat's answer is
-- delivered is tagged with that seat (C.log_private[i]); bridge.lua AB.seat_line shows it to that seat only.
local FAILED_PLAY = {
    "no longer valid",
    "No valid",
    "not a valid",
    "Not enough",
    "No attachments",
    "No usable",
    "cannot",
    "can't",
    "refused",
    "Invalid",
}
local function tag_failed(pk, n0, hand0)
    C.log_private = C.log_private or {}
    for i = n0 + 1, #C.log do
        local s = tostring(C.log[i])
        if s:sub(1, 5) ~= "[OPP]" then
            local failed = false
            for _, w in ipairs(FAILED_PLAY) do
                failed = failed or s:find(w, 1, true) ~= nil
            end
            local names = false
            for _, c in ipairs(hand0) do
                names = names or (c ~= "" and s:find(c, 1, true) ~= nil)
            end
            -- round 15 (review12a A8, review12c/d Y10): a refused step of the answering seat (a placement or a move the
            -- engine turned down) changed nothing on the table: its line is that seat's alone
            local refused = s:find("^Place failed") ~= nil
                or s:find("^Invalid ") ~= nil
                or s:find("^Move pulled onto the battlefield") ~= nil
            if (failed and names) or refused then
                C.log_private[i] = pk
            end
        end
    end
end
local function real_act(item, ans)
    local n0 = #C.log
    local hand0 = {}
    local pl = State.players and State.players[item.pk]
    for _, c in ipairs(pl and pl.hand or {}) do
        local n = type(c) == "table" and (c.name or c.card_name) or c
        if type(n) == "string" then
            hand0[#hand0 + 1] = n
        end
    end
    local r = table.pack(raw_act(item, ans))
    pcall(tag_failed, item.pk, n0, hand0)
    return table.unpack(r, 1, r.n)
end
-- round 18 (ruling 40; review15b R1, review15d R1 on Chaotic Impulse): NOTHING of a cast reaches the other seat until
-- it resolves, whatever door the cast came through. The hold is keyed on the ENGINE's state, not on the wording of the
-- first step: a seat's answer that leaves the SAME seat with a further prompt of the same step (not its menu, not a
-- unit pick) opens a "walk" for that seat; its [OPP] lines wait in it. While the walk is open, a spell prompt of the
-- seat (action_select_spell_*, for a spell card: a skill's slot walk is no cast) makes it a CAST walk: from then on
-- the engine lines its answers print (refusals, re-prompts) are the seat's alone, and so are the lines of the steps
-- that led into it (the menu's "runefold X", the runefold_pick, Chaotic Impulse's "play", a swift window's pick, Echo
-- of Sarstan's pick, a recall pick ...). When the engine plays the cast (on_spell_played: AB.spell_cast_line /
-- swift_cast_line call C.walk_played) the held lines are pushed after the played line, each ending " {walk=N}" (the
-- played line ends " {walk=N played}"); a cast walk that ends without being played (a cancel, a "No valid targets"
-- abort) is dropped, and only the engine's public outcome lines (WALK_PUBLIC: "was not played", a replay's
-- "repeated on" ...) reach the other seat. A walk that never meets a spell prompt is no cast: its lines are pushed
-- unmarked when it ends. What a card's text reveals BEFORE the choice to play (Chaotic Impulse's top card, Echo of
-- Sarstan's searched spell) is pushed at once as the reveal alone (REVEAL_FIRST), never the choice.
C.walks = C.walks or {}
C.walk_seq = C.walk_seq or 0
C.walk_played_card = C.walk_played_card or {}
-- the prompts that start a new step of the seat: a walk ends when one of these is the seat's pending prompt
local WALK_END = {
    action_choose_action = true,
    action_select_unit = true,
    setup_bid = true,
    initiative_bid_challenger = true,
    initiative_bid_holder = true,
    mulligan = true,
    deploy_select = true,
    deploy_place = true,
}
-- engine lines that are public even inside a cast walk: the outcome a card's text makes public, and the bridge's
-- own result lines
local WALK_PUBLIC = {
    "was not played",
    "was not cast",
    "repeated on",
    "cannot be reverberated",
    "^%[spell%]",
    "^%[swift%]",
    "^%[moved%]",
    "^%[damage%]",
    "^%[prevent%]",
}
local function walk_public(s)
    for _, w in ipairs(WALK_PUBLIC) do
        if s:find(w) then
            return true
        end
    end
    return false
end
-- what the card text reveals before the seat chooses to play it (the choice itself is held with the walk)
local REVEAL_FIRST = {
    chaotic_impulse = function(d)
        local c = type(d.context) == "table" and d.context.card
        return type(c) == "string" and ("reveals " .. c .. " (the top card of its deck)") or nil
    end,
    echo_of_sarstan = function(_, ans)
        local v = ans and ans.value
        local c = type(v) == "table" and v.card_name or v
        return (type(c) == "string" and CARD_DB and CARD_DB[c]) and ("reveals " .. c .. " (searched from its deck)")
            or nil
    end,
}
C.REVEAL_FIRST, C.WALK_END = REVEAL_FIRST, WALK_END
local function is_spell_card(name)
    if type(name) ~= "string" then
        return true -- no card named: held (the safe side)
    end
    local c = CARD_DB and CARD_DB[name]
    if c then
        return c.card_type == "channel" or c.card_type == "swift"
    end
    -- a skill's own slot walk (Phases._prompt_skill_slots) names the skill
    return not (SKILL_DB and SKILL_DB[name])
end
---Is a spell walk of `pk` open in the engine now (its spell prompt pending, for a spell card)?
local function spell_walk_open(pk)
    local p = State.pending_decision
    if not (type(p) == "table" and p.player_key == pk and tostring(p.type):find("^action_select_spell_")) then
        return false
    end
    local ctx = type(p.context) == "table" and p.context or {}
    return is_spell_card(ctx.card_name)
end
C.spell_walk_open = spell_walk_open
-- round 18c (review16d X2, ruling 40): the pickers through which a menu verb (a skill, the legacy) chooses the card it
-- then CASTS, before any spell prompt: Spell Recall's discard pick (phases.lua _prompt_skill_discard_spell) and
-- Runefold Acquisition's pick (_prompt_runefold_pick). A walk that reaches one is a cast walk from its first step, so a
-- cancel at the picker leaves no trace. (The other doors' first prompt is the pick itself, or a spell prompt.)
local CAST_PICKERS = { action_select_skill_discard_spell = true, runefold_pick = true }
C.CAST_PICKERS = CAST_PICKERS
local function cast_picker_open(pk)
    local p = State.pending_decision
    return type(p) == "table" and p.player_key == pk and CAST_PICKERS[tostring(p.type)] == true
end
local function waits_pending()
    local m = rawget(_G, "_tts_mock")
    local ok, n = false, 0
    if type(m) == "table" and type(m.wait_pending) == "function" then
        ok, n = pcall(m.wait_pending)
    end
    return ok and (tonumber(n) or 0) > 0
end
---Does `pk`'s step go on (its next prompt is part of the same step)?
local function walk_goes_on(pk)
    local p = State.pending_decision
    if p == nil then
        -- an engine take still in flight (a deck take's report raises the next prompt a frame later)
        return waits_pending()
    end
    if type(p) ~= "table" then
        return false
    end
    if p.player_key == pk then
        return not WALK_END[tostring(p.type)]
    end
    -- the other seat answers a slot of this seat's cast (an opponent's choice the card gives it): the cast goes on
    local W = C.walks[pk]
    local ctx = type(p.context) == "table" and p.context or {}
    return W ~= nil
        and W.cast == true
        and tostring(p.type):find("^action_select_spell_") ~= nil
        and ctx.card_name ~= nil
        and ctx.card_name == W.card
end
local function privatize(W, pk)
    C.log_private = C.log_private or {}
    W.priv = W.priv or {}
    for _, r in ipairs(W.ranges) do
        for i = r[1], r[2] do
            local s = tostring(C.log[i])
            if (C.log_seat == nil or C.log_seat[i] == nil) and not walk_public(s) then
                if C.log_private[i] == nil then
                    -- S343: an engine line this walk made private (not a refusal tag_failed set before)
                    W.priv[#W.priv + 1] = i
                end
                C.log_private[i] = pk
            end
        end
    end
    W.ranges = {}
end
-- S343 (step 12 R9, r008p1: Expropriate's "[Expropriate] Blue plays Twin Flames without spending echo." was printed
-- by the answer that opened the replay's cast walk, held private, and never reached the other seat after the cast was
-- played): once a cast walk is PLAYED the cast is public, so the engine lines the walk held for its seat are told to
-- the other seat too (a copy after the played line, with the walk's marker; the reader's cursor is past the
-- originals). Kept private still: a refused step's lines (the FAILED_PLAY words, "Place failed", "Invalid ...", a
-- re-prompt) and any line that names a card still in the seat's hand (hidden information).
local function walk_releasable(pk, s)
    if s:find("^%[decision%]") or s:find("^Place failed") or s:find("^Invalid ") or s:find("re%-prompting") then
        return false
    end
    for _, w in ipairs(FAILED_PLAY) do
        if s:find(w, 1, true) then
            return false
        end
    end
    return not names_hand_card(pk, s)
end
local function walk_release(W, pk)
    local other = pk == "player1" and "player2" or "player1"
    local tag = " {walk=" .. tostring(W.id) .. "}"
    for _, i in ipairs(W.priv or {}) do
        local s = tostring(C.log[i])
        if C.log_private[i] == pk and walk_releasable(pk, s) then
            C.log[#C.log + 1] = s .. tag
            C.log_private[#C.log] = other
        end
    end
    W.priv = {}
end
local function walk_flush(W, pk)
    local tag = (W.cast and W.id) and (" {walk=" .. W.id .. "}") or ""
    for _, l in ipairs(W.lines) do
        push(l .. tag, pk)
    end
    W.lines = {}
    if W.cast and W.id and W.played then
        walk_release(W, pk)
    end
end
---Look at `pk`'s open walk once the engine has moved on. `final`: an undetermined state (no prompt yet) ends it.
local function walk_settle(pk, final)
    local W = C.walks[pk]
    if not W then
        return
    end
    if cast_picker_open(pk) and not W.cast and not W.played then
        W.cast = true
        C.walk_seq = (C.walk_seq or 0) + 1
        W.id = C.walk_seq
        privatize(W, pk)
        return
    end
    if spell_walk_open(pk) and not W.played then
        local p = State.pending_decision
        local card = type(p.context) == "table" and p.context.card_name or nil
        W.card = W.card or (W.cast and card) or nil
        if not W.cast and card and C.walk_played_card[pk] == card then
            -- a choice inside a cast already played (its resolution asks the caster again): the cast is public,
            -- and this is no cast walk of its own
            W.played = true
        elseif not W.cast then
            W.cast = true
            C.walk_seq = (C.walk_seq or 0) + 1
            W.id = C.walk_seq
            W.card = card
        end
        if not W.played then
            privatize(W, pk)
            return
        end
    end
    if W.played then
        walk_flush(W, pk)
        C.walks[pk] = nil
        return
    end
    if not final and walk_goes_on(pk) then
        if W.cast then
            privatize(W, pk) -- (a cast walk back at its picker: a re-prompt's lines are the seat's alone too)
        end
        return
    end
    if W.cast then
        -- never played: a cancel, or a cast the engine refused -- no trace but the public outcome lines
        privatize(W, pk)
    else
        walk_flush(W, pk)
    end
    C.walks[pk] = nil
end
C.walk_settle = walk_settle
---Every open walk, looked at again (a reader asks: the game has settled).
function C.walk_settle_all(final)
    for _, pk in ipairs({ "player1", "player2" }) do
        walk_settle(pk, final)
    end
end
---The engine played `pk`'s spell (AB.spell_cast_line / swift_cast_line, on_spell_played): the marker for its
---played line (" {walk=N played}", "" when no cast walk of the seat is open), and the walk is flushed at its settle.
function C.walk_played(pk, card_name)
    C.walk_played_card[pk] = card_name
    local W = C.walks[pk]
    if not (W and W.cast and W.id) then
        return ""
    end
    W.played = true
    return " {walk=" .. W.id .. " played}"
end
---The seat's own open cast walks (ids), for its replies' `walks_open`; never the other seat's.
function C.walks_open(pk)
    local W = C.walks[pk]
    if W and W.cast and W.id and not W.played then
        return { W.id }
    end
    return {}
end
---Deliver an answer of `item.pk`; `line` is its [OPP] line (nil: no line); `act` runs the answer.
local function walk_act(item, ans, line, act)
    local pk = item.pk
    local d = item.decision
    local other = pk == "player1" and "player2" or "player1"
    -- the other seat is answering: its walk (if any) has ended or waits on this seat (a counter window) -- looked at
    walk_settle(other, false)
    if type(d) == "table" and (d.type == "action_choose_action" or d.type == "action_select_unit") then
        C.walk_played_card[pk] = nil
        walk_settle(pk, true)
    end
    local W = C.walks[pk]
    local k = nil
    if line then
        if W then
            local ty = type(d) == "table" and tostring(d.type) or tostring(item.kind)
            local i = W.by_type[ty]
            if i then
                W.lines[i] = line
            else
                W.lines[#W.lines + 1] = line
                W.by_type[ty] = #W.lines
            end
        else
            push(line, pk)
            k = #C.log
        end
    end
    local n0 = #C.log
    local r = table.pack(act())
    local n1 = #C.log
    if not W and k and walk_goes_on(pk) then
        -- the answer opened a walk: its line waits in it (nothing was read since it was pushed: one request)
        C.log_private = C.log_private or {}
        C.log_private[k] = pk
        local ty = type(d) == "table" and tostring(d.type) or tostring(item.kind)
        W = { lines = { line }, by_type = { [ty] = 1 }, ranges = {} }
        C.walks[pk] = W
        local rf = type(d) == "table" and REVEAL_FIRST[d.type]
        if rf then
            local okr, words = pcall(rf, d, ans)
            if okr and type(words) == "string" then
                push("[OPP] " .. d.type .. " -> " .. words .. "  [revealed]", pk)
            end
        end
    end
    if W then
        W.ranges[#W.ranges + 1] = { n0 + 1, n1 }
    end
    walk_settle(pk, false)
    return table.unpack(r, 1, r.n)
end
C.walk_act = walk_act
local function two_seats()
    local ps = C.piloted_seats
    return type(ps) == "table" and ps.player1 == true and ps.player2 == true
end
-- two piloted seats: the prompts both seats answer without seeing the other's answer. A bid card is face-down
-- (a pass is public); a mulligan choice, keep or redraw, is held too, and so are the hand and deck sizes it changes
-- (bridge.lua AB._view reads the sizes from the held entry until it is shown)
local HELD_TYPES = {
    setup_bid = "bid",
    initiative_bid_challenger = "bid",
    initiative_bid_holder = "bid",
    mulligan = "mulligan",
}
local function other_held(pk, kind)
    for _, h in ipairs(C.held_bids) do
        if type(h) == "table" and h.pk ~= pk and (kind == nil or h.kind == kind) then
            return true
        end
    end
    return false
end
local function held_of(pk, kind)
    for _, h in ipairs(C.held_bids) do
        if type(h) == "table" and h.pk == pk and h.kind == kind then
            return h
        end
    end
    return nil
end
local function has_kind(kind)
    for _, h in ipairs(C.held_bids) do
        if type(h) == "table" and h.kind == kind then
            return true
        end
    end
    return false
end
---round 13 (review10a T1): is this mulligan answer the seat's LAST? A keep ends the seat's sequence, and the engine
---keeps for it when no further mulligan is possible (lua/bidding.lua Bidding._mulligan_round: N >= MAX_MULLIGANS, or
---a redraw of 7 - (N + 1) <= 0 cards).
local function mulligan_final(d0, ans)
    if ans.value == "keep" then
        return true
    end
    local n = tonumber(d0 and d0.context and d0.context.mulligan_count) or 0
    local cap = (Config and Config.MAX_MULLIGANS) or 5
    local size = (Config and Config.STARTING_HAND_SIZE) or 7
    return (n + 1) >= cap or (size - (n + 2)) <= 0
end
---round 13 (review10a T1): the mulligan phase, two piloted seats. The rulebook (3.6) does not make a mulligan public,
---and the bridge keeps a seat's choice hidden until the other seat has answered its own; with one placeholder per
---held ANSWER the other seat could count them ("[OPP] mulligan" twice = the first answer was a redraw: p2 #17, v17).
---Now ONE placeholder per seat for the whole phase, and every answer of a seat stays held until BOTH seats have
---finished (keep, or no further mulligan possible), or the game moves past the mulligans.
local function act_mulligan(item, ans, line)
    local d0 = item.decision
    local mine = held_of(item.pk, "mulligan")
    if mine then
        mine.more = mine.more or {}
        mine.more[#mine.more + 1] = line
    else
        local pl = State.players[item.pk] or {}
        mine = {
            line = line,
            pk = item.pk,
            kind = "mulligan",
            hand_n = #(pl.hand or {}),
            deck_n = #(pl.deck or {}),
        }
        C.held_bids[#C.held_bids + 1] = mine
        push("[OPP] mulligan -> its choices (shown once you have answered yours and both mulligans are done)", item.pk)
    end
    mine.final = mine.final or mulligan_final(d0, ans)
    local r = table.pack(real_act(item, ans))
    local done = 0
    for _, h in ipairs(C.held_bids) do
        if type(h) == "table" and h.kind == "mulligan" and h.final then
            done = done + 1
        end
    end
    if done >= 2 then
        release_bids()
    end
    return table.unpack(r, 1, r.n)
end
---Two piloted seats: every answer is a line tagged with its seat. A held answer (HELD_TYPES) waits until the other
---seat has answered its own prompt of the kind (then both are shown), and a placeholder stands in for it meanwhile.
local function act_two(item, ans)
    local d0 = item.decision
    local kind = d0 and HELD_TYPES[d0.type]
    if (not kind and #C.held_bids > 0) or (kind ~= "mulligan" and has_kind("mulligan")) then
        release_bids()
    end
    if item.pk == C.me then
        C._last_ans = ans
    end
    local line = opp_line(item, ans)
    if kind == "mulligan" then
        return act_mulligan(item, ans, line)
    end
    local hold = kind == "bid" and not is_pass(ans)
    if hold then
        if other_held(item.pk, kind) then
            -- both seats have answered: this answer and the held one are shown
            push(line .. "  [revealed]", item.pk)
            local r = real_act(item, ans)
            release_bids()
            return r
        end
        local pl = State.players[item.pk] or {}
        C.held_bids[#C.held_bids + 1] = {
            line = line,
            pk = item.pk,
            kind = kind,
            hand_n = #(pl.hand or {}),
            deck_n = #(pl.deck or {}),
        }
        push(
            "[OPP] "
                .. tostring(d0.type)
                .. " -> "
                .. (kind == "bid" and "a face-down bid" or "its choice")
                .. " (shown once you have answered yours)",
            item.pk
        )
        return real_act(item, ans)
    end
    local r = walk_act(item, ans, line, function()
        return real_act(item, ans)
    end)
    if kind and other_held(item.pk, kind) then
        -- a pass is public; the other seat's held answer is shown once this seat has answered
        release_bids()
    end
    return r
end
Bot._act = function(item, ans)
    if two_seats() then
        return act_two(item, ans)
    end
    local d0 = item.decision
    local bid = d0 and BID_TYPES[d0.type]
    if not bid and #C.held_bids > 0 then
        release_bids()
    end
    if item.pk == C.me then
        C._last_ans = ans
        if bid then
            -- answered: anything the opponent bid face-down is shown after it
            local r = real_act(item, ans)
            release_bids()
            return r
        end
    end
    if item.pk ~= C.me then
        local d = item.decision
        local line = opp_line(item, ans)
        if bid and not is_pass(ans) then
            C.held_bids[#C.held_bids + 1] = { line = line, pk = item.pk }
            line = "[OPP] " .. tostring(d.type) .. " -> a face-down bid (shown once you have answered yours)"
            push(line, item.pk)
            return real_act(item, ans)
        end
        return walk_act(item, ans, line, function()
            return real_act(item, ans)
        end)
    end
    return walk_act(item, ans, nil, function()
        return real_act(item, ans)
    end)
end

-- S117 (play-test O): a plan answer's delivery re-plans at the claimed
-- standee's REAL base and may place at a different point than the one listed
-- (Bot PP.dp_place_answer) -- say where it went when it moved. The engine
-- places exactly the position it is sent (Bridge.place_unit).
local real_resolve = Bot._resolve
Bot._resolve = function(v, ...)
    local d = State.pending_decision
    if d and d.type == "deploy_place" and d.player_key == C.me and C._last_ans then
        pcall(C.note_placement, C._last_ans, v)
    end
    return real_resolve(v, ...)
end
function C.note_placement(ans, got)
    local want = type(ans.value) == "table" and ans.value.position
    local at = type(got) == "table" and got.position
    if not (want and at) then
        return
    end
    local wx, wz = want.x or want[1], want.z or want[3]
    local ax, az = at.x or at[1], at.z or at[3]
    if wx and ax and math.sqrt((wx - ax) ^ 2 + (wz - az) ^ 2) > 0.01 then
        C.log[#C.log + 1] = string.format(
            "[console] the answer listed (%.2f,%.2f); its delivery re-planned at the standee's real base and placed at (%.2f,%.2f)",
            wx,
            wz,
            ax,
            az
        )
    end
end
function sk(n)
    p(n .. ": " .. C.ser(SKILL_DB[n], -2))
end
function pl(s)
    for i, a in ipairs(C.answers or {}) do
        if tostring(a.label):find(s, 1, true) then
            return pick(i)
        end
    end
    p("no label " .. s)
end
function wh(ty)
    local n = 0
    while C.pending and C.pending.decision and C.pending.decision.type == ty and n < 20 do
        n = n + 1
        C.buf = {}
        pick(1)
    end
end
function mv(x, z, force)
    local uid = State.current_activation.unit_id
    local ok, r = pcall(Movement.validate_move, uid, { x, 1.1, z })
    if not (ok and r and r.valid) then
        local msg = "INVALID move (" .. x .. "," .. z .. "): " .. C.ser(r)
        p(msg)
        C.sticky[#C.sticky + 1] = msg
        return false, msg
    end
    local okh, h, st = pcall(Bot.hazard_cost, uid, State.units[uid].position, r.path, { x, 1.1, z })
    if (not okh or (tonumber(h) or 0) > 0 or (tonumber(st) or 0) > 0) and not force then
        local msg = "HAZARD move (" .. x .. "," .. z .. ") move=" .. tostring(h) .. " stay=" .. tostring(st)
        p(msg .. " path " .. C.ser(r.path))
        C.sticky[#C.sticky + 1] = msg
        return false, msg
    end
    send({ action = "move", destination = { x, 1.1, z } })
    return true
end
function act_(name)
    for i, a in ipairs(C.answers or {}) do
        if type(a.value) == "table" and a.value.unit_id and a.value.unit_id:find(name, 1, true) then
            return pick(i)
        end
    end
    p("no unit " .. name)
end
-- activate, do moves, end; stops (and shows the prompt) when anything unexpected is pending
function turn(name, pts)
    act_(name)
    for _, q in ipairs(pts) do
        if not (C.pending and C.pending.decision.type == "action_choose_action") then
            return
        end
        C.buf = {}
        if not mv(q[1], q[2], q[3]) then
            return
        end
    end
    if C.pending and C.pending.decision.type == "action_choose_action" then
        C.buf = {}
        pl("end activation")
    end
end
function fin()
    if C.pending and C.pending.decision.type == "action_choose_action" then
        pl("end activation")
    end
end
function atk(name)
    for i, a in ipairs(C.answers or {}) do
        if
            type(a.value) == "table"
            and a.value.action == "attack"
            and tostring(a.value.target_id):find(name, 1, true)
        then
            return pick(i)
        end
    end
    p("no attack on " .. name)
end
function reachable(name)
    local uid, u = U(name)
    local x0, z0 = u.position.x or u.position[1], u.position.z or u.position[3]
    local n, v = 0, 0
    local why = {}
    for _, d in ipairs({ 2, 5, 9 }) do
        for k = 0, 15 do
            local a = k * math.pi / 8
            local x, z = x0 + d * math.cos(a), z0 + d * math.sin(a)
            if math.abs(x) < 14.3 and math.abs(z) < 14.3 then
                n = n + 1
                local ok, r = pcall(Movement.validate_move, uid, { x, 1.1, z })
                if ok and r and r.valid then
                    v = v + 1
                else
                    why[tostring(r and r.reason)] = (why[tostring(r and r.reason)] or 0) + 1
                end
            end
        end
    end
    p(name .. " valid " .. v .. "/" .. n .. " " .. C.ser(why))
end
function try(list)
    local uid = State.current_activation.unit_id
    for _, q in ipairs(list) do
        local ok, r = pcall(Movement.validate_move, uid, { q[1], 1.1, q[2] })
        local okh, h, st = pcall(Bot.hazard_cost, uid, State.units[uid].position, r and r.path, { q[1], 1.1, q[2] })
        p(
            q[1],
            q[2],
            r and r.valid and ("ok " .. tostring(r.path_inches)) or C.ser(r),
            "haz",
            tostring(h),
            tostring(st)
        )
    end
end

-- decline Relentless Surge (the seat's own policy would discard a card for a 3" hop)
function dec()
    if C.pending and C.pending.decision and C.pending.decision.type == "relentless_surge" then
        C.buf = {}
        send("decline")
    end
end
-- activate a unit and end at once
function hold(name)
    if C.pending and C.pending.decision.type == "action_select_unit" then
        act_(name)
        dec()
        fin()
    end
end
-- pick the charge answer whose label names `name`
function chg(name)
    for i, a in ipairs(C.answers or {}) do
        if type(a.value) == "table" and a.value.action == "charge" and tostring(a.label):find(name, 1, true) then
            return pick(i)
        end
    end
    p("no charge on " .. name)
end
-- equip an item in the deploy equip step, through the human's door: DROP the
-- card (onObjectDrop -> Phases._deploy_equip_drop raises deploy_equip_target),
-- then the bearer's Target click + Equip (the decision's {target_id, confirmed}).
-- `unit` is a unit id or its short name. The world hands the seat's attachment
-- cards out as objects only while its equip prompt is up (world.lua S93).
function equip(card_name, unit)
    local d = C.pending and C.pending.decision
    if not (d and d.type == "deploy_equip_select") then
        p("equip: no deploy_equip_select pending")
        return
    end
    local uid = U(unit)
    if not uid then
        p("equip: no unit " .. tostring(unit))
        return
    end
    local obj = nil
    for _, o in ipairs(C.world.hand_objects(State.players[C.me].color) or {}) do
        if o.getName() == card_name then
            obj = o
            break
        end
    end
    if not obj then
        p("equip: no " .. tostring(card_name) .. " card in hand (attachments only)")
        return
    end
    C.buf = {}
    -- nil colour, as the bot drops it: with the seat's colour main.lua's S99 F1
    -- rule reads a card still listed in getHandObjects() as "let go over the
    -- hand strip" and ignores the drop silently.
    onObjectDrop(nil, obj)
    local t = State.pending_decision
    if not (t and t.type == "deploy_equip_target") then
        p("equip: the drop was refused (see the chat)")
        go()
        return
    end
    send({ target_id = uid, confirmed = true })
end
dofile((...) .. "/map.lua")
-- (S103: the validate_placement real-radius wrapper that stood here is gone --
-- the harness world now parks each box's standee models in the trays, so the
-- placement door and the bot claim a real model and read its real base.)
