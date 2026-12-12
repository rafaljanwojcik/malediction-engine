-- Events: event bus for the Malediction engine.
-- Handlers register on named events and fire in priority order.
-- Phase 2A uses on_phase_change only; more events added in later phases.

Events = {}
Events._handlers = {}
Events._handlers_by_source = {}
-- S66 (G3): a registration sequence. Never reset -- not by Events.reset, not
-- by restore -- so two handlers can always be told apart by the order they
-- were registered in, which is what makes the sort below a TOTAL order.
Events._seq = 0

-- =========================================================
-- Registration
-- =========================================================

---Register an event handler.
---@param event_name string
---@param handler_fn function
---@param opts? table {source_id?, priority?, owner?, description?, unit_id?}
---  `owner` is the SEAT that owns the ability ("player1" / "player2"); nil or
---  "" is unowned (terrain, bookkeeping) and resolves last (section 14.4).
---  `description` / `unit_id` label the handler in the concurrent-trigger
---  prompts (S66 / G3).
function Events.on(event_name, handler_fn, opts)
    opts = opts or {}
    if not Events._handlers[event_name] then
        Events._handlers[event_name] = {}
    end

    Events._seq = Events._seq + 1
    local entry = {
        fn = handler_fn,
        source_id = opts.source_id,
        priority = opts.priority or 3,
        owner = opts.owner,
        description = opts.description or "",
        unit_id = opts.unit_id,
        seq = Events._seq,
        -- S178 round 3 (group 3): a handler made from a named body and data arguments (Events.on_recipe)
        recipe = opts.recipe,
        rargs = opts.rargs,
        -- Owner's ruling 2026-12-10 (Relentless): an on_damage_about_to_be_dealt handler that
        -- skips on `payload.relentless` (a prevent / absorb / reduce effect). Combat.relentless_lost
        -- runs exactly these again when a hit stops being Relentless mid-pipeline.
        relentless_beaten = opts.relentless_beaten,
    }

    table.insert(Events._handlers[event_name], entry)

    -- Track source for fast deregistration
    if opts.source_id then
        if not Events._handlers_by_source[opts.source_id] then
            Events._handlers_by_source[opts.source_id] = {}
        end
        Events._handlers_by_source[opts.source_id][event_name] = true
    end
end

-- =========================================================
-- S178 round 3 (group 3): handlers made from a NAME and data arguments
--
-- A transient value handler (a skill's -2 ACC while its attack resolves) was a closure: the agent bridge's mirror,
-- a second Lua state that rebuilds handlers from the state, could not rebuild it, so the decision was built in TTS.
-- Made from a named body (Events.RECIPES[name](args, payload)) it is the same handler, and the mirror registers it
-- again from the name and the arguments (AgentSnapshot ships them; mirror_host.lua re-registers them).
-- =========================================================

Events.RECIPES = {}

---Register the handler `Events.RECIPES[name](args, payload)` on `event_name` (Events.on's `opts`, plus the name and
---the arguments on the entry). The arguments are plain data, read when the handler runs.
---@param event_name string
---@param name string a key of Events.RECIPES
---@param args table
---@param opts table|nil
function Events.on_recipe(event_name, name, args, opts)
    local body = Events.RECIPES[name]
    assert(type(body) == "function", "no handler recipe " .. tostring(name))
    local o = {}
    for k, v in pairs(opts or {}) do
        o[k] = v
    end
    o.recipe, o.rargs = name, args
    Events.on(event_name, function(payload)
        return body(args, payload)
    end, o)
end

-- (a module local, never an Events field: no snapshot walks it -- functions as keys)
-- (round 5, REVIEW5B H-I: MoonSharp keeps weak keys, so this map is pruned by hand: Events.named_prune, after each
-- capture's freeze, drops what that freeze did not meet and was made before the previous one)
local NAMED_OF = setmetatable({}, { __mode = "k" })
local NAMED_GEN = 1

---A function made from a name and data arguments (`Events.RECIPES[name](args, ...)` when called) that remembers
---what it was made from, so a snapshot ships it as its name and arguments and the agent bridge's mirror makes the
---same function again (a prompt's pure probe: a position slot's `check`).
---@param name string a key of Events.RECIPES
---@param args table
---@return function
function Events.named(name, args)
    local body = Events.RECIPES[name]
    assert(type(body) == "function", "no recipe " .. tostring(name))
    local fn = function(...)
        return body(args, ...)
    end
    NAMED_OF[fn] = { name = name, args = args, gen = NAMED_GEN }
    return fn
end

---What `fn` was made from ({ name, args }), or nil. (round 5) a lookup is a use: the entry stays.
function Events.named_of(fn)
    local e = NAMED_OF[fn]
    if e then
        e.gen = NAMED_GEN
    end
    return e
end

---(round 5, H-I) after a capture's freeze: drop the entries neither met by it nor made since the previous one.
function Events.named_prune()
    local cut = NAMED_GEN
    NAMED_GEN = NAMED_GEN + 1
    for fn, e in pairs(NAMED_OF) do
        if e.gen < cut then
            NAMED_OF[fn] = nil
        end
    end
end

---(round 5, H-I) the live check: how many named functions are remembered.
function Events.named_count()
    local n = 0
    for _ in pairs(NAMED_OF) do
        n = n + 1
    end
    return n
end

---`payload.value + args[3]` when the payload is unit args[1]'s stat args[2] (a skill's or spell's temporary ACC or
---POW modifier).
Events.RECIPES.stat_add = function(A, payload)
    if payload.unit_id ~= A[1] or payload.stat_name ~= A[2] then
        return
    end
    payload.value = payload.value + A[3]
end

-- =========================================================
-- Deregistration
-- =========================================================

---Remove all handlers registered by a source.
---@param source_id string
function Events.off(source_id)
    local events = Events._handlers_by_source[source_id]
    if not events then
        return
    end

    for event_name, _ in pairs(events) do
        local handlers = Events._handlers[event_name]
        if handlers then
            local filtered = {}
            for _, entry in ipairs(handlers) do
                if entry.source_id ~= source_id then
                    table.insert(filtered, entry)
                end
            end
            Events._handlers[event_name] = filtered
        end
    end

    Events._handlers_by_source[source_id] = nil
end

---Re-seat every handler registered under `source_id`: its `owner` (the S66
---G3 resolution bucket, `_bucket` below) becomes `owner`. S69 (ADJ-12): the
---one writer of a live entry's owner, for Entrap the Mind's flip and restore
---(Legacies._reseat_unit_effects) -- before it, that function edited the
---entries in place from outside this file.
---
---COPY-ON-WRITE: each matching entry is REPLACED in its list by a shallow
---copy carrying the new owner (`seq`, `fn` and every other field kept, so
---the registration order does not move). The old table is never mutated, so
---Events.snapshot's invariant (entry tables are shared, never mutated) holds
---and a snapshot taken before this call restores the old owner. A fire in
---progress iterates its own sorted copy and keeps the entries it took.
---No-op for a source with nothing registered.
---@param source_id string
---@param owner string|nil the new seat ("" / nil = unowned)
function Events.set_owner(source_id, owner)
    local events = Events._handlers_by_source[source_id]
    if not events then
        return
    end
    for event_name, _ in pairs(events) do
        local handlers = Events._handlers[event_name]
        if handlers then
            for i, entry in ipairs(handlers) do
                if entry.source_id == source_id then
                    local copy = {}
                    for k, v in pairs(entry) do
                        copy[k] = v
                    end
                    copy.owner = owner
                    handlers[i] = copy
                end
            end
        end
    end
end

-- =========================================================
-- Firing
-- =========================================================

---Which section 14.4 bucket an entry resolves in at equal priority: 0 the
---initiative seat, 1 the other seat, 2 unowned (nil or "": terrain and
---bookkeeping -- "always resolved last").
---@param entry table
---@param init string the initiative seat
---@return integer
local function _bucket(entry, init)
    local o = entry.owner
    if type(o) ~= "string" or o == "" then
        return 2
    end
    if o == init then
        return 0
    end
    return 1
end

---A sorted COPY of an event's handlers -- the ONE order every fire uses
---(S66 / G3, game_rules.md section 14.4): priority first; within a priority
---the INITIATIVE seat's handlers, then the other seat's, then unowned ones;
---within a bucket the registration sequence. `seq` makes the comparator a
---strict total order, so Lua's unstable table.sort cannot permute equals and
---the order after a reload is deterministic (rehydrate_after_load
---registers in a sorted order for the same reason). Until S66 this sorted by
---the ACTIVE player and left equal keys undefined.
---
---S75 F2: `also` (optional) is a list of further event names whose handlers
---join the SAME sorted copy -- one order across several events that share a
---payload (Events.fire_ordered's `opts.also`).
---@param event_name string
---@param also? string[]
---@return table[] sorted entries
function Events._sorted_handlers(event_name, also)
    if Events.SORT_CACHE then
        local view = Events._sorted_view(event_name, also)
        local out = {}
        for i, h in ipairs(view) do
            out[i] = h
        end
        return out
    end
    return Events._sorted_handlers_uncached(event_name, also)
end

-- =========================================================
-- S101: the sorted-order memo (a PURE speedup, exact by construction)
-- =========================================================

---S101: switch for the memo below. ON: every fire reuses the last sorted
---order of an event while its INPUT is unchanged. OFF: the pre-S101 path
---(copy + table.sort on every call), kept callable for the differential.
Events.SORT_CACHE = true

---S101: event key -> { init, n, ent[], pri[], own[], seq[], sorted[] }.
---Session memory only, never saved. The memo is VALIDATED BY CONTENT on
---every read, not by a version counter, so no writer has to remember it:
---it is used only when the concatenated input list (the event's handlers,
---then each `also` list, in the order _sorted_handlers_uncached reads them)
---holds the SAME entry tables in the SAME order, each with the SAME
---priority, owner and seq it had when sorted, and State.initiative is the
---same. Those are every value the comparator reads, so table.sort over that
---input would produce the same permutation (seq makes the order total; with
---no ties table.sort's output is unique). `sorted` is never mutated after it
---is built (a miss builds a new record), so a fire iterating it has the same
---fixed snapshot a fresh copy gave it, even when a handler registers,
---unregisters or re-fires mid-pass.
Events._sort_cache = {}

---The memo key: the event name, or the name plus every `also` name; nil
---(do not memoise) for anything that is not a plain string list.
---@param event_name any
---@param also any
---@return string|nil
function Events._sort_key(event_name, also)
    if type(event_name) ~= "string" then
        return nil
    end
    if also == nil then
        return event_name
    end
    if type(also) ~= "table" then
        return event_name
    end
    local key = event_name
    for _, name in ipairs(also) do
        if type(name) ~= "string" then
            return nil
        end
        key = key .. "\1" .. name
    end
    -- a non-sequence `also` (holes) reads only its ipairs prefix, as the sort does
    return key .. "\2"
end

---Is the memo record `c` still the sort of the current input? See above.
---@param c table
---@param event_name string
---@param also table|nil
---@param init any
---@return boolean
function Events._sort_record_valid(c, event_name, also, init)
    if c.init ~= init then
        return false
    end
    local ent, pri, own, sq = c.ent, c.pri, c.own, c.seq
    local n = 0
    for _, h in ipairs(Events._handlers[event_name] or {}) do
        n = n + 1
        -- identity first: a cached entry is a table, so the field reads are safe
        if ent[n] ~= h or pri[n] ~= h.priority or own[n] ~= h.owner or sq[n] ~= h.seq then
            return false
        end
    end
    if type(also) == "table" then
        for _, name in ipairs(also) do
            for _, h in ipairs(Events._handlers[name] or {}) do
                n = n + 1
                if ent[n] ~= h or pri[n] ~= h.priority or own[n] ~= h.owner or sq[n] ~= h.seq then
                    return false
                end
            end
        end
    end
    return n == c.n
end

---The sorted order as a SHARED, never-mutated array (the fires' read).
---Callers must not mutate it; Events._sorted_handlers hands out a copy.
---@param event_name string
---@param also? string[]
---@return table[]
function Events._sorted_view(event_name, also)
    local key = Events._sort_key(event_name, also)
    if key == nil then
        return Events._sorted_handlers_uncached(event_name, also)
    end
    local init = State and State.initiative or "player1"
    local c = Events._sort_cache[key]
    if c and Events._sort_record_valid(c, event_name, also, init) then
        return c.sorted
    end
    -- Miss: record the input exactly as the uncached sort reads it, then sort.
    local rec = { init = init, ent = {}, pri = {}, own = {}, seq = {} }
    local n = 0
    local cacheable = true
    local function take(h)
        n = n + 1
        rec.ent[n] = h
        if type(h) == "table" then
            rec.pri[n], rec.own[n], rec.seq[n] = h.priority, h.owner, h.seq
            -- NaN never equals itself: such a record could never validate
            if h.priority ~= h.priority or h.seq ~= h.seq then
                cacheable = false
            end
        else
            cacheable = false
        end
    end
    for _, h in ipairs(Events._handlers[event_name] or {}) do
        take(h)
    end
    if type(also) == "table" then
        for _, name in ipairs(also) do
            for _, h in ipairs(Events._handlers[name] or {}) do
                take(h)
            end
        end
    end
    rec.n = n
    local sorted = Events._sorted_handlers_uncached(event_name, also)
    if cacheable then
        rec.sorted = sorted
        Events._sort_cache[key] = rec
    else
        Events._sort_cache[key] = nil
    end
    return sorted
end

---The fires' read: the memo when it is on and Events._sorted_handlers is
---the stock one (a replaced reader is always honoured), else a fresh sort.
---@param event_name string
---@param also? string[]
---@return table[]
function Events._fire_order(event_name, also)
    if Events.SORT_CACHE and Events._sorted_handlers == Events._stock_sorted_handlers then
        return Events._sorted_view(event_name, also)
    end
    return Events._sorted_handlers(event_name, also)
end

---The pre-S101 sort: a fresh copy of the input, sorted. Unchanged.
---@param event_name string
---@param also? string[]
---@return table[]
function Events._sorted_handlers_uncached(event_name, also)
    local handlers = Events._handlers[event_name]
    local sorted = {}
    for i, h in ipairs(handlers or {}) do
        sorted[i] = h
    end
    if type(also) == "table" then
        for _, name in ipairs(also) do
            for _, h in ipairs(Events._handlers[name] or {}) do
                sorted[#sorted + 1] = h
            end
        end
    end
    local init = State and State.initiative or "player1"
    table.sort(sorted, function(a, b)
        if a.priority ~= b.priority then
            return a.priority < b.priority
        end
        local ba, bb = _bucket(a, init), _bucket(b, init)
        if ba ~= bb then
            return ba < bb
        end
        return (a.seq or 0) < (b.seq or 0)
    end)
    return sorted
end

---S101: the stock reader, so Events._fire_order can tell a replaced one.
Events._stock_sorted_handlers = Events._sorted_handlers

---Fire an event. Handlers execute in priority order (1=replacement,
---2=prevention, 3=triggered, 4=cleanup). Within the same priority the
---INITIATIVE seat's handlers fire first, then the other seat's, then
---unowned ones, each in registration order (Events._sorted_handlers).
---@param event_name string
---@return table|nil result {cancelled=true} if a replacement handler cancelled
function Events.fire(event_name, ...)
    local handlers = Events._handlers[event_name]
    if not handlers or #handlers == 0 then
        return nil
    end

    -- Sort a COPY, never the live list. `handlers` IS Events._handlers[event_name],
    -- and this used to sort it IN PLACE and then iterate that same table -- while
    -- fire_pipeline (:123-126) had always correctly copied first. Three concrete
    -- failures, all silent:
    --
    --  1. REGISTRATION DURING FIRE. Events.on appends to this same array (:31), so
    --     a handler registered mid-fire was picked up by the ipairs loop in the
    --     SAME pass, positioned at the tail -- i.e. AFTER every priority tier
    --     already processed. A priority-1/2 (replacement/prevention) handler
    --     registered mid-fire therefore ran last, after priority-3/4 cleanup. The
    --     priority contract documented above was violated with no error. Reachable
    --     via EffectRegistry attachment/skill registration and
    --     Terrain._register_skill_handlers running from inside an on_unit_defeated
    --     or on_move_resolved handler.
    --  2. DEREGISTRATION DURING FIRE. Events.off REBINDS the table (:63), so the
    --     loop kept iterating the OLD one and a handler removed mid-fire still
    --     ran -- e.g. Combat.process_defeat calls Events.off(unit_id) while its own
    --     on_unit_defeated fire is on the stack and the unit is already out of
    --     State.units. Copying does not stop that handler running; it makes add
    --     and remove behave the SAME way (a consistent snapshot for this pass)
    --     instead of the current asymmetry.
    --  3. RE-ENTRANT FIRE. A handler that synchronously re-fires the same event
    --     re-ran table.sort on the same array under the outer ipairs, permuting it
    --     mid-iteration -- so handlers could be skipped or run twice. The
    --     comparator reads State.active_player, which the inner chain can
    --     legitimately change, so the two sorts need not even agree.
    --
    -- (3) is the load-bearing one for the on_move_resolved continuations channel:
    -- a continuation resumes on a click, on a fresh stack, and can re-fire
    -- on_move_resolved while an outer fire is still iterating.
    -- (The comparator used to read State.active_player, which an inner chain
    -- can change; since S66 it reads State.initiative and a sequence number.)
    local sorted = Events._fire_order(event_name)

    for _, entry in ipairs(sorted) do
        local result = entry.fn(...)
        if result ~= nil and type(result) == "table" and result.cancelled then
            return result
        end
    end

    return nil
end

-- =========================================================
-- Pipeline firing (accumulation mode for stat computation)
-- =========================================================

---Fire an event in pipeline mode. Every handler receives the SAME payload
---table and may mutate it (e.g. payload.value). All handlers always execute
---(no short-circuit). Returns the (mutated) payload.
---@param event_name string
---@param payload table Must include a .value field for accumulation
---@return table payload The same table, after all handlers have mutated it
function Events.fire_pipeline(event_name, payload)
    local handlers = Events._handlers[event_name]
    if not handlers or #handlers == 0 then
        return payload
    end

    -- Sort a COPY so we don't mutate the live list during iteration
    local sorted = Events._fire_order(event_name)

    for _, entry in ipairs(sorted) do
        entry.fn(payload)
    end

    return payload
end

-- =========================================================
-- Concurrent triggers (S66 / G3, game_rules.md section 14.4)
-- =========================================================

---The label a player sees for a handler in the order prompts: its
---`description` (the skill or card name), else its source id, plus the
---bearer's card name when the handler names a unit.
---@param entry table
---@return string
local function _trigger_label(entry)
    local label = entry.description
    if not label or label == "" then
        label = entry.source_id or "trigger"
    end
    local unit = entry.unit_id and State and State.units and State.units[entry.unit_id]
    if unit and unit.card_name then
        label = label .. " — " .. unit.card_name
    end
    return label
end

---S93 (Stage 3 M6, ruling M6-ctl-2): a BOT side's order hook,
---`fun(owner, event_name, entries): string[]|nil`, installed by bot.lua
---(nil-safe: this file never reads Bot). `entries[i]` = { key, label,
---description, source_id, unit_id } in the default (sorted) order; the answer
---is the keys in the order to resolve. Asked only for a seat the bot loop
---answers (State.bot_answers) with two or more triggers; an undriven bot
---seat, an absent / throwing hook or an answer that is not a permutation of
---the keys keeps the sorted order. Same frame, no prompt.
Events.bot_trigger_order = nil

---The bot side's order of `list`, or `list` itself (the default).
---@param owner string
---@param event_name string
---@param list table[] the side's triggers, sorted
---@return table[]
function Events._bot_side_order(owner, event_name, list)
    if #list < 2 or not (State and State.bot_answers and State.bot_answers(owner)) then
        return list
    end
    if type(Events.bot_trigger_order) ~= "function" then
        return list
    end
    local entries = {}
    local by_key = {}
    for i, t in ipairs(list) do
        entries[i] = {
            key = t.key,
            label = t.label,
            description = t.description,
            source_id = t.source_id,
            unit_id = t.unit_id,
        }
        by_key[t.key] = t
    end
    local ok, keys = pcall(Events.bot_trigger_order, owner, event_name, entries)
    if not ok or keys == nil or type(keys) ~= "table" or #keys ~= #list then
        return list
    end
    local out, used = {}, {}
    for i, k in ipairs(keys) do
        local t = by_key[k]
        if not t or used[k] then
            return list
        end
        used[k] = true
        out[i] = t
    end
    return out
end

---S236 (owner's ruling 2026-12-10): the triggers that are queued only when a
---HIDDEN card allows them -- a card in their owner's hand or deck -- keyed by the
---handler's description: Soul Tethering (a basic Fallen unit in hand), Liastrum
---Transmuter (a spell in hand), Call the Fallen (a basic / elite Fallen unit in
---the deck), Convoke Fallen (an eligible unit card). Their presence in a 14.4
---order tells that card, so the other side is never shown one: its label is not
---listed and a side whose only triggers are hidden raises no side question
---(agent_view.lua AB.HAND_GATED is the same set for the agent's journal).
Events.HIDDEN_TRIGGERS = {
    ["Soul Tethering"] = true,
    ["Liastrum Transmuter"] = true,
    ["Call the Fallen"] = true,
    ["Convoke Fallen"] = true,
}

---S236: is captured trigger `t` (or a handler entry) a hidden-gated one?
---@param t table { description = string }
---@return boolean
function Events.trigger_hidden(t)
    return type(t) == "table" and type(t.description) == "string" and Events.HIDDEN_TRIGGERS[t.description] == true
end

---Raise the section 14.4 prompts for a set of concurrent triggers and hand
---back their work in the chosen order. "Different owners -> the initiative
---player chooses WHICH PLAYER resolves all theirs first" is one
---`concurrent_trigger_side` decision at the initiative seat; "same owner ->
---the owner chooses the order" is a `concurrent_trigger_order` decision per
---pick, repeated until one trigger is left (n - 1 prompts for n triggers),
---asked of the side that goes first, then the other. Defaults -- a refused
---prompt, an answer that names nothing (the auto-resolver's `{}`), a bot
---seat, a side with one trigger -- keep Events._sorted_handlers' order (a
---bot seat is never prompted; since S93 a DRIVEN bot side may reorder its own
---triggers through Events.bot_trigger_order -- Events._bot_side_order).
---Both decisions carry `on_refused`: a continuation that never calls done()
---hangs the drain silently (see drain_continuations).
---@param event_name string
---@param triggers table[] {key, owner, source_id, label, items}
---@param on_ordered fun(items: function[]) called exactly once
function Events._choose_concurrent_order(event_name, triggers, on_ordered)
    local finished = false
    local function finish(ordered_sides)
        if finished then
            return
        end
        finished = true
        local items = {}
        for _, side in ipairs(ordered_sides) do
            for _, t in ipairs(side) do
                for _, it in ipairs(t.items) do
                    items[#items + 1] = it
                end
            end
        end
        on_ordered(items)
    end

    local init = State and State.initiative or "player1"
    local other = (init == "player1") and "player2" or "player1"
    local by = { [init] = {}, [other] = {} }
    for _, t in ipairs(triggers) do
        local list = by[t.owner] or by[other]
        table.insert(list, t)
    end
    -- S236: the labels any seat may see -- a hidden-gated trigger is never listed (Events.trigger_hidden)
    local function labels_of(list)
        local out = {}
        for _, t in ipairs(list) do
            if not Events.trigger_hidden(t) then
                out[#out + 1] = t.label
            end
        end
        return out
    end
    -- S152: the bot orders (or skips the side question) only for a bot seat
    -- that is not REMOTE; a remote seat is asked like a human.
    local function is_bot(pk)
        return State and State.bot_picks and State.bot_picks(pk) or false
    end

    local sides = { init, other }
    local ordered_sides = {}
    local function order_sides(i)
        if i > #sides then
            finish(ordered_sides)
            return
        end
        local owner = sides[i]
        local list = by[owner]
        if #list < 2 or is_bot(owner) then
            -- S93 (M6-ctl-2): a driven bot side may reorder through its hook.
            ordered_sides[#ordered_sides + 1] = is_bot(owner) and Events._bot_side_order(owner, event_name, list)
                or list
            order_sides(i + 1)
            return
        end
        local chosen, remaining = {}, {}
        for k, t in ipairs(list) do
            remaining[k] = t
        end
        local total_steps = #list - 1
        local function settle()
            for _, t in ipairs(remaining) do
                chosen[#chosen + 1] = t
            end
            ordered_sides[#ordered_sides + 1] = chosen
            order_sides(i + 1)
        end
        local function ask()
            if #remaining <= 1 then
                settle()
                return
            end
            local options = {}
            for _, t in ipairs(remaining) do
                options[#options + 1] = { value = t.key, label = t.label, source_id = t.source_id }
            end
            local answered = false
            local function answer(choice)
                if answered then
                    return
                end
                answered = true
                -- `~= nil` first: a resolver that returns nothing hands a
                -- MoonSharp void to type() (see fire_ordered)
                local key = choice ~= nil and type(choice) == "table" and choice.card_name or choice
                for k, t in ipairs(remaining) do
                    if t.key == key then
                        table.remove(remaining, k)
                        chosen[#chosen + 1] = t
                        ask()
                        return
                    end
                end
                settle()
            end
            State.enqueue_decision({
                type = "concurrent_trigger_order",
                player_key = owner,
                context = {
                    event = event_name,
                    owner = owner,
                    step = #chosen + 1,
                    steps = total_steps,
                    options = options,
                },
                callback = answer,
                on_refused = function()
                    answer(nil)
                end,
            })
        end
        ask()
    end

    -- S236: the side question is asked only when BOTH sides hold a public trigger. A side whose only triggers are
    -- hidden-gated would be told by the question itself (its seat's prompt, the waiting line, the agent's journal),
    -- so the order is then the default one: the initiative side first.
    if #labels_of(by[init]) > 0 and #labels_of(by[other]) > 0 and not is_bot(init) then
        local answered = false
        local function answer(choice)
            if answered then
                return
            end
            answered = true
            local pick = choice ~= nil and type(choice) == "table" and choice.player_key or choice
            if pick == other then
                sides = { other, init }
            end
            order_sides(1)
        end
        State.enqueue_decision({
            type = "concurrent_trigger_side",
            player_key = init,
            context = {
                event = event_name,
                initiative_player = init,
                other_player = other,
                sides = {
                    -- S236: public labels only, on both sides -- the context rides the prompt the other seat's
                    -- chat line and agent see; the asking seat's own hidden ones are listed by its order prompt
                    { player_key = init, labels = labels_of(by[init]) },
                    { player_key = other, labels = labels_of(by[other]) },
                },
            },
            callback = answer,
            on_refused = function()
                answer(nil)
            end,
        })
    else
        order_sides(1)
    end
end

---Like Events.fire, for an emitter that drains `payload.continuations`
---afterwards (and `payload.retaliators` first, when `opts.retaliate` is
---given). Runs the handlers in Events._sorted_handlers' order and records
---which priority-3 OWNED handlers queued work -- those are the "triggered
---abilities that occur simultaneously" of section 14.4; a handler decides
---whether it fires, so the set is known only after the fire, and on these
---events the owned triggers that MATTER for order QUEUE rather than act
---(Devastate / Rend / Recoil / Pull / the retaliations / the on-defeat
---legacies; since S71, register D-22, also Energy Drain, Martyr's Blessing
---and Essence Binder, which used to act inline; and every on_activation_start
---trigger with a stake -- Regeneration, Decaying, Noxious Fumes / Dire,
---Bestow Regeneration, Martyr's Vexillum, Relentless Surge, Soul Tethering).
---(S130 / S132: Hit and Run, Cleave and Bombardment's splash queue too.)
---On activation start Dash / Single Minded /
---Draining Presence / Runefold Acquisition still act inline -- they only set
---an activation flag (or clamp its AP) and carry no order stake, so they are
---never captured and never offered. The unowned Hazardous tick queues but is never captured: it
---lands after the block ("terrain last"). With two or more such
---triggers their queued slices are taken out of the lists and ONE order step
---is put where the block began; when the drain reaches it, the step raises
---the 14.4 prompts (Events._choose_concurrent_order) and splices the chosen
---order back in right after itself, so the drain's live `#list` re-read
---carries on into it. Retaliators captured this way become `opts.retaliate(
---retaliator_id)` thunks and run in the chosen order instead of always
---first. Fewer than two triggers: the lists are exactly what the handlers
---queued (today's behaviour). No continuations table: a plain Events.fire.
---A `{cancelled=true}` return stops later handlers as in fire; the triggers
---already queued are still ordered; the result is returned.
---
---S75 F2: `opts.also` -- further event names fired IN THIS SAME PASS with
---the same payload: their handlers are merged into the one sorted order
---(priority, then the initiative seat, then registration), so their owned
---priority-3 triggers are captured and ordered together with this event's.
---The attack emitters pass `{ "on_attack_outcome" }` (Combat.OUTCOME_ALSO):
---Repelled's push and a Counterattack stay ONE section 14.4 choice.
---@param event_name string
---@param payload table
---@param opts? table { retaliate = fun(retaliator_id: string): fun(done: fun()), also = string[] }
---@return table|nil result as Events.fire
function Events.fire_ordered(event_name, payload, opts)
    local also = opts and opts.also
    if type(payload) ~= "table" or type(payload.continuations) ~= "table" then
        local res = Events.fire(event_name, payload)
        if type(also) == "table" then
            for _, name in ipairs(also) do
                Events.fire(name, payload)
            end
        end
        return res
    end
    local sorted_entries = Events._fire_order(event_name, also)
    if #sorted_entries == 0 then
        return nil
    end
    local conts = payload.continuations
    local rets = payload.retaliators
    local retaliate = opts and opts.retaliate
    local merge_rets = retaliate ~= nil and type(rets) == "table"

    local triggers = {}
    -- `= nil` explicitly: a bare `local x` is NOT reliably nil in MoonSharp (S66, registry.has_skill)
    local block_at, first_c, last_c, first_r, last_r = nil, nil, nil, nil, nil
    local result = nil
    for _, entry in ipairs(sorted_entries) do
        local capturable = entry.priority == 3 and type(entry.owner) == "string" and entry.owner ~= ""
        local c0 = #conts
        local r0 = merge_rets and #rets or 0
        local res = entry.fn(payload)
        if capturable then
            local items = {}
            for i = c0 + 1, #conts do
                items[#items + 1] = conts[i]
            end
            if merge_rets then
                for i = r0 + 1, #rets do
                    items[#items + 1] = retaliate(rets[i])
                end
            end
            if #items > 0 then
                triggers[#triggers + 1] = {
                    key = "k" .. (#triggers + 1),
                    owner = entry.owner,
                    source_id = entry.source_id,
                    label = _trigger_label(entry),
                    -- S93: for the bot's order hook (Events._bot_side_order)
                    description = entry.description,
                    unit_id = entry.unit_id,
                    items = items,
                }
                block_at = block_at or (c0 + 1)
                if #conts > c0 then
                    first_c = first_c or (c0 + 1)
                    last_c = #conts
                end
                if merge_rets and #rets > r0 then
                    first_r = first_r or (r0 + 1)
                    last_r = #rets
                end
            end
        end
        -- `res ~= nil` FIRST: in MoonSharp a handler that returns nothing yields
        -- a "void" value and `type(void)` throws "bad argument #1 to 'type'"
        -- (measured live in S66: every ordered fire died at its first silent
        -- handler and 18 in-TTS scenarios went red). Events.fire has the same
        -- guard for the same reason.
        if res ~= nil and type(res) == "table" and res.cancelled then
            result = res
            break
        end
    end

    -- S126: an order the FAQ FIXES is not the initiative player's to choose.
    -- July 2026 FAQ p20, EFFIGY OF CHAOS: "If a unit is defeated within 6" of a
    -- unit with Death's Whisper (such as In'Gor), do I resolve this ability
    -- before or after resolving Chaotic Impulse? A: Before." The later trigger
    -- leaves the choice and its continuations are re-placed right after the
    -- earlier one's (place_held below). Only that named pair.
    local held = nil
    local function trig_at(desc)
        for i, t in ipairs(triggers) do
            if t.description == desc then
                return i
            end
        end
        return nil
    end
    local early_i, late_i = trig_at("Death's Whisper"), trig_at("Chaotic Impulse")
    if early_i and late_i then
        held = { late = table.remove(triggers, late_i), early = triggers[trig_at("Death's Whisper")] }
        for _, it in ipairs(held.late.items) do
            for i, c in ipairs(conts) do
                if c == it then
                    table.remove(conts, i)
                    break
                end
            end
        end
        -- The block shrank; re-read its continuation bounds from what is left.
        first_c, last_c = nil, nil
        for _, t in ipairs(triggers) do
            for _, it in ipairs(t.items) do
                for i, c in ipairs(conts) do
                    if c == it then
                        first_c = (first_c == nil or i < first_c) and i or first_c
                        last_c = (last_c == nil or i > last_c) and i or last_c
                    end
                end
            end
        end
        block_at = first_c or block_at
    end
    local function place_held()
        if not held then
            return
        end
        local after = nil
        for _, it in ipairs(held.early.items) do
            for i, c in ipairs(conts) do
                if c == it and (after == nil or i > after) then
                    after = i
                end
            end
        end
        after = after or #conts
        for n, it in ipairs(held.late.items) do
            table.insert(conts, after + n, it)
        end
        held = nil
    end

    if #triggers < 2 then
        place_held()
    end

    if #triggers >= 2 then
        -- The captured slices are contiguous: the owned priority-3 handlers run
        -- as one block of the sorted order, and nothing else appends inside it.
        if first_c then
            for _ = first_c, last_c do
                table.remove(conts, first_c)
            end
        end
        if first_r then
            for _ = first_r, last_r do
                table.remove(rets, first_r)
            end
        end
        local step = nil
        step = function(done)
            Events._choose_concurrent_order(event_name, triggers, function(items)
                local at = nil
                for i, c in ipairs(conts) do
                    if c == step then
                        at = i
                        break
                    end
                end
                at = at or #conts
                for n, it in ipairs(items) do
                    table.insert(conts, at + n, it)
                end
                place_held() -- S126: the FAQ-fixed later trigger, after its pair
                done()
            end)
        end
        table.insert(conts, math.min(block_at, #conts + 1), step)
    end
    return result
end

-- =========================================================
-- Continuations (the opt-in async reaction channel)
-- =========================================================

---Drain an opt-in `continuations` list, then run a terminal exactly once.
---
---This is the generic form of the drain idiom Combat.apply_damage
---(combat.lua:559), its lethal branch (:534) and Combat.process_defeat (:1082)
---already run inline. A handler that wants to interpose an asynchronous
---reaction (a Persist / Protection prompt) pushes `function(done) ... end` onto
---the payload's `continuations` table; the emitter drains it here and only then
---runs its own tail.
---
---Two properties are load-bearing, both inherited from combat.lua:
---
---  * ADVANCE-ON-FAILURE. A continuation that throws is beaconed and the drain
---    STILL steps forward. A broken reaction skips itself; it never stalls the
---    chain (engine_contracts G1).
---  * ONE-SHOT TERMINAL. Because a continuation that resolves inline reaches the
---    terminal from INSIDE this function's own `pcall`, the caller's whole tail
---    runs under that pcall. A throw anywhere in the tail is swallowed and the
---    drain advances -- re-entering the terminal. The `done_ran` guard below is
---    what stops the tail running twice (double prompt / double handoff /
---    double clear_undo: the S19 shape). Mirrors combat.lua's `applied` (:435),
---    `tail_ran` (:493) and `finalized` (:797).
---
---Callers still owe a one-shot guard on any logic they wrap AROUND this call --
---the guard here covers `on_done` itself, nothing more.
---
---Beacon attribution caveat (inherited from combat.lua): when the THROW happens
---in the terminal rather than in a continuation, the nearest pcall is the one
---belonging to the continuation that called `done()`, so the beacon names that
---continuation. Read "#N failed" as "the chain starting at #N failed".
---
---⚠️ DEBUGGING TRAP -- error visibility is now CONDITIONAL, and for
---`on_move_resolved` that means it is effectively TERRAIN-DEPENDENT. When the
---list is EMPTY the terminal runs OUTSIDE any pcall, so a throw in the caller's
---tail escapes to the caller and surfaces in TTS as normal. When the list has at
---least one entry that resolved inline, the same throw runs INSIDE this drain's
---pcall and is swallowed into a beacon instead. Measured in the S24 Stage 5
---adversarial pass with one unit, one bug and one tile of difference:
---  * mover on a Hazardous tile  -> `pcall(Phases._action_move, ...)` returns TRUE,
---    and the only trace is "[on_move_resolved continuation #1 failed] BOOM in
---    the action prompt" -- blaming the hazard for a fault in `_prompt_action`.
---  * mover on plain ground      -> the identical throw propagates normally.
---So "it only crashes off the lava" is a symptom of this, not of the terrain
---handler. Check the beacon before believing the attribution.
---
---FAILURE MODE, DOCUMENTED LOUDLY: a continuation that never calls `done()`
---hangs the drain forever with NO error printed -- `pcall` catches throws, not
---silence. Every decision raised as a continuation therefore needs `on_refused`
---(state.lua) so `done()` fires even when the prompt cannot be rendered.
---
---A queued continuation may legitimately NEVER run (the list can be dropped
---wholesale, e.g. an on_move_resolved drain stashed in Phases._move_continuation
---and then discarded because the mover died to an Overwatch shot). Nothing may
---hold state that only `done()` releases.
---
---The list is LIVE, not a snapshot: `#list` is re-read on every step, so an
---entry appended during the drain is picked up (combat.lua's drains behave the
---same way and callers rely on it).
---@param list table|nil Array of fun(done:fun()) continuations.
---@param on_done fun()|nil Terminal, invoked at most once after the last continuation resolves.
---@param label? string Beacon label used when a continuation throws (default "continuation").
function Events.drain_continuations(list, on_done, label)
    list = list or {}
    label = label or "continuation"

    local done_ran = false
    local function terminal()
        if done_ran then
            return
        end
        done_ran = true
        if on_done then
            on_done()
        end
    end

    local function _drain(i)
        if i > #list then
            terminal()
            return
        end
        local ok, err = pcall(list[i], function()
            _drain(i + 1)
        end)
        if not ok then
            if printToAll then
                printToAll("[" .. label .. " continuation #" .. i .. " failed] " .. tostring(err), {
                    r = 1,
                    g = 0.4,
                    b = 0.4,
                })
            end
            _drain(i + 1)
        end
    end
    _drain(1)
end

---Fire an event with the continuations channel seeded, then drain it and call
---`on_complete`. The convenience pairing of Events.fire + drain_continuations.
---
---NOT FOR on_move_resolved. That event has an INLINE `resumes_flow` raiser
---(Overwatch, effects/templates.lua:1111) which takes the single
---State.pending_decision slot during the fire itself. Its emitters must keep the
---two halves separate so the drain can be stashed behind
---Phases._yield_after_move and run only after the Overwatch chain finishes --
---draining immediately, as this wrapper does, would raise a Persist prompt over
---a live Overwatch prompt. Use the explicit
---`Events.fire(...)` + `Events.drain_continuations(payload.continuations, tail)`
---pair there. This wrapper is for emitters with no `resumes_flow` raiser.
---
---CANCEL SEMANTICS (settled): Events.fire short-circuits on a handler returning
---`{cancelled = true}`, so later handlers never get to queue. Whatever was
---queued BEFORE the cancel is still drained -- those reactions already
---committed -- and the cancelled result is forwarded to `on_complete` (and
---returned) so the caller can branch on it.
---
---The return value is available as soon as the fire returns, i.e. possibly
---while the drain is still open on a player prompt. Post-drain work belongs in
---`on_complete`, never after the call.
---@param event_name string
---@param payload? table Mutated: `continuations` is seeded if absent.
---@param on_complete? fun(result: table|nil) Called once, after the drain. Receives Events.fire's result.
---@return table|nil result {cancelled=true} if a replacement handler cancelled
function Events.fire_async(event_name, payload, on_complete)
    payload = payload or {}
    payload.continuations = payload.continuations or {}

    local result = Events.fire(event_name, payload)

    Events.drain_continuations(payload.continuations, function()
        if on_complete then
            on_complete(result)
        end
    end, event_name)

    return result
end

-- =========================================================
-- Utilities
-- =========================================================

---Clear all handlers (for testing).
function Events.reset()
    Events._handlers = {}
    Events._handlers_by_source = {}
    Events._sort_cache = {}
end

---Snapshot the current handler tables. Decoupled from later mutations:
---list contents are shallow-copied so subsequent on/off/reset do not affect
---the snapshot. Handler entry tables themselves are shared (never mutated:
---Events.set_owner, the one owner writer, replaces an entry with a copy).
---@return table snap {handlers, handlers_by_source}
function Events.snapshot()
    local handlers = {}
    for event_name, list in pairs(Events._handlers) do
        local copy = {}
        for i, entry in ipairs(list) do
            copy[i] = entry
        end
        handlers[event_name] = copy
    end

    local by_source = {}
    for source_id, events in pairs(Events._handlers_by_source) do
        local copy = {}
        for k, v in pairs(events) do
            copy[k] = v
        end
        by_source[source_id] = copy
    end

    return { handlers = handlers, handlers_by_source = by_source }
end

---Restore handler tables from a snapshot. Mirrors State.restore_snapshot.
---@param snap table from Events.snapshot()
function Events.restore(snap)
    local handlers = {}
    for event_name, list in pairs(snap.handlers) do
        local copy = {}
        for i, entry in ipairs(list) do
            copy[i] = entry
        end
        handlers[event_name] = copy
    end

    local by_source = {}
    for source_id, events in pairs(snap.handlers_by_source) do
        local copy = {}
        for k, v in pairs(events) do
            copy[k] = v
        end
        by_source[source_id] = copy
    end

    Events._handlers = handlers
    Events._handlers_by_source = by_source
end
