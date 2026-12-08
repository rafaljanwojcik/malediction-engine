-- Convoke Fallen (Mashr, basic, Legion of the Fallen, subtype Human). S77,
-- D-3 batch 3.
--
--   "When this unit is defeated, you may search your deck for a Fallen unit of
--   its rank or lower and play it exhausted without spending echo. If you do,
--   deploy it in this unit's place equipped with any attachments this unit
--   had. Shuffle your deck."
--
-- Delegated rulings (S77):
--   CF-a  the trigger is every defeat that reaches Combat.process_defeat's
--         ASYNC arm (an on_complete was passed: attack, skill, spell,
--         Hazardous, self-damage, sacrifice). The owner asked is the bearer's
--         owner AT DEFEAT (`data.owner`, the same `owner` process_defeat sends
--         the card home to) -- Necrophage's reading of an Entrapped unit. A
--         damage defeat of an Entrapped unit restores its true owner first
--         (Entrap's on_lethal_damage listener), so the true owner is asked; a
--         non-damage defeat while controlled asks the controller.
--         A route with no continuations table cannot pause the defeat for a
--         choice -- Gift of Flesh (it fires on_unit_defeated itself, off
--         process_defeat: register R-30) and the sync process_defeat arms
--         (templates / terrain / Trapjaw fallbacks with no done) -- so Convoke
--         is NOT offered there: one chat line says so.
--   CF-b  "a Fallen unit" = a card_type "unit" card in the owner's DECK with
--         SUBTYPE Fallen (G5 -- never the faction). "Of its rank or lower":
--         Config.RANK_ORDER against the DEFEATED unit's printed rank. No
--         eligible card -> no prompt, no shuffle (and no queued trigger, so no
--         section 14.4 order prompt names a no-op -- the S66 m9 rule).
--   CF-c  played without echo, deployed EXHAUSTED at the defeated unit's
--         centre if the new base fits there (Movement.place_point_ok, the
--         defeated unit excluded -- it is leaving), else the nearest point
--         within 1" (rings of 0.25"), else not deployed: the card stays in the
--         deck (one chat line). The deploy is Duplicate's: Spells._deploy_unit
--         with card_source "deck" + Phases.shuffle_deck_after_take. S209: the
--         point, take, deploy and kit are ConvokeFallen.deploy_in_place, shared
--         with Triumph Over Weakness (from the hand, refreshed).
--   CF-d  every attachment the defeated unit had (relics included) moves onto
--         the new unit through EffectRegistry.equip_attachment (reason
--         `transfer`, so the G24 / G42 gates apply), EQUIP FIRST AND UNEQUIP
--         ONLY ON SUCCESS (Back for More's shape): a refused attachment stays
--         on the defeated unit and the defeat sweep sends it where it normally
--         goes (an item to the discard, a relic through section 11 -- its husk
--         nudged off the new unit's centre). The mastery award is computed
--         BEFORE the move and is unchanged (G19). A relic that moved was never
--         dropped, so section 11 does not run for it (no husk, no -10 -- the
--         Back for More owner ruling of 2026-08-17).
--   CF-e  the deck is shuffled iff the seat chose a card (the search
--         happened): after the take when it deploys, a guarded shuffle when it
--         cannot (no room / no longer in the deck). Decline = no search = no
--         shuffle.
--   CF-f  the offer is an on_unit_defeated CONTINUATION in the G35 ordered
--         block (an owned priority-3 handler per seat); the pick only records
--         the choice. The deploy runs inside process_defeat's
--         `_after_defeat_window`, after the mastery award and before the relic
--         / discard sweep, the activation teardown and the removal -- so every
--         killer follow-up that waits for the defeat (on_complete) waits for
--         it. The new unit is exhausted and does not activate.
--   BOT   S92 (M5-ctl-3): a bot seat is asked like any seat.
--   RELOAD `convoke_fallen` is Flow class B: a reload at the prompt declines;
--         the defeat settles through the reload sweep, which fires no
--         on_unit_defeated, so nothing is searched or moved.
--
-- Two engine-wide on_unit_defeated listeners, one OWNED per seat
-- (`skill:Convoke Fallen:<pk>`, priority 3) -- Necrophage's shape: a
-- per-seat owner puts the trigger in its controller's bucket for the section
-- 14.4 order prompt without a per-unit registration a defeat or a reload
-- would have to clean up. Registered at module load and re-armed by
-- EffectRegistry.reset() / rehydrate_after_load. Idempotent.

ConvokeFallen = {}

ConvokeFallen.SKILL = "Convoke Fallen"
ConvokeFallen.DECISION = "convoke_fallen"
-- "the nearest legal point within 1 inch of that centre" (CF-c).
ConvokeFallen.NEAREST_INCHES = 1
ConvokeFallen.RING_STEP_INCHES = 0.25
ConvokeFallen.RING_POINTS = 24

local SEATS = { "player1", "player2" }
local AMBER = { r = 1, g = 0.7, b = 0.4 }
local VIOLET = { r = 0.75, g = 0.6, b = 1 }

local function _say(msg, color)
    if printToAll then
        printToAll(msg, color or VIOLET)
    end
end

---The rank cap of a printed rank, or nil when the rank is unknown.
---@param rank any
---@return number|nil
local function _rank_value(rank)
    return Config and Config.RANK_ORDER and Config.RANK_ORDER[rank] or nil
end

---Is `card_name` a Fallen UNIT card of rank <= `cap`? (CF-b)
---@param card_name any
---@param cap number|nil
---@return boolean
function ConvokeFallen.is_eligible(card_name, cap)
    if type(cap) ~= "number" or type(card_name) ~= "string" then
        return false
    end
    local card = CARD_DB and CARD_DB[card_name]
    if type(card) ~= "table" or card.card_type ~= "unit" then
        return false
    end
    local rv = _rank_value(card.rank)
    if rv == nil or rv > cap then
        return false
    end
    return EffectRegistry.card_has_subtype(card, "Fallen")
end

---Every eligible card NAME in `owner`'s deck, once each, in deck order (the
---pick list must not reorder between renders; copies are interchangeable).
---@param owner string
---@param rank any the defeated unit's printed rank
---@return string[]
function ConvokeFallen.eligible(owner, rank)
    local out = {}
    local cap = _rank_value(rank)
    local p = State.players and State.players[owner]
    if cap == nil or not p or type(p.deck) ~= "table" then
        return out
    end
    local seen = {}
    for _, name in ipairs(p.deck) do
        if not seen[name] and ConvokeFallen.is_eligible(name, cap) then
            seen[name] = true
            table.insert(out, name)
        end
    end
    return out
end

---Card-pick entries: "<card> (<rank>)" -- never a seat colour (the badge
---names the seat).
---@param names string[]
---@return table[] { label, name }
function ConvokeFallen.entries(names)
    local out = {}
    for _, name in ipairs(names or {}) do
        local card = CARD_DB and CARD_DB[name]
        table.insert(out, { label = name .. " (" .. tostring(card and card.rank or "?") .. ")", name = name })
    end
    return out
end

---The deploy point for a base of `radius` inches: `center` itself when it is
---legal (Movement.place_point_ok, `exclude` skipped), else the nearest legal
---point on rings of RING_STEP_INCHES out to NEAREST_INCHES, else nil. (CF-c)
---@param center table {x, y, z}
---@param radius number inches
---@param exclude table<string, boolean>|nil
---@return table|nil point
function ConvokeFallen.find_point(center, radius, exclude)
    local cx, cy, cz = Movement.xyz(center)
    if type(cx) ~= "number" or type(cz) ~= "number" then
        return nil
    end
    local opts = { radius = radius, exclude = exclude }
    local probe = "__convoke_fallen_probe__"
    if Movement.place_point_ok(probe, { cx, cy, cz }, opts) then
        return { cx, cy, cz }
    end
    local step = ConvokeFallen.RING_STEP_INCHES
    local rings = math.floor(ConvokeFallen.NEAREST_INCHES / step + 0.5)
    for ring = 1, rings do
        local d = Movement.to_tts(ring * step)
        for k = 0, ConvokeFallen.RING_POINTS - 1 do
            local a = (2 * math.pi * k) / ConvokeFallen.RING_POINTS
            local p = { cx + d * math.cos(a), cy, cz + d * math.sin(a) }
            if Movement.place_point_ok(probe, p, opts) then
                return p
            end
        end
    end
    return nil
end

---Move the defeated unit's kit onto `new_id`: equip first (reason
---`transfer`, the binding carried), unequip from the defeated unit only on
---success. A refused entry stays on the defeated unit for the defeat sweep.
---@param dead_id string
---@param dead_unit table
---@param new_id string
---@return table[] moved { name, guid }
---@return string[] refused names
local function _move_kit(dead_id, dead_unit, new_id)
    local moved, refused = {}, {}
    local snapshot = Spells._snapshot_attachments(dead_unit)
    for _, att in ipairs(snapshot) do
        local ok = EffectRegistry.equip_attachment(new_id, att.name, att.guid, { reason = "transfer" })
        if ok then
            -- The live index of THIS entry on the defeated unit: its bound card
            -- if it has one, else the first unbound copy of the name.
            local index = nil
            local live = State.units[dead_id] or dead_unit
            for i, n in ipairs(live.attachments or {}) do
                if n == att.name then
                    local g = EffectRegistry.attachment_guid(live, i)
                    if att.guid == nil or att.guid == "" or g == att.guid then
                        index = i
                        break
                    end
                end
            end
            if index then
                EffectRegistry.unequip_attachment_at(dead_id, index, att.name, { reason = "transfer" })
            end
            table.insert(moved, att)
        else
            table.insert(refused, att.name)
        end
    end
    return moved, refused
end

---Physically dock a moved attachment on `new_id` once its card is bound: an
---item under the unit card at its live slot, a relic through the relic attach.
---Skipped when the unit no longer holds that card.
---@param new_id string
---@param att table { name, guid }
local function _dock(new_id, att)
    if type(att.guid) ~= "string" or att.guid == "" or not Bridge then
        return
    end
    local unit = State.units[new_id]
    if not unit then
        return
    end
    local index = nil
    for i, n in ipairs(unit.attachments or {}) do
        if n == att.name and EffectRegistry.attachment_guid(unit, i) == att.guid then
            index = i
            break
        end
    end
    if not index then
        return
    end
    local card = CARD_DB and CARD_DB[att.name]
    if card and card.card_type == "relic" then
        if Bridge.attach_relic_to_unit then
            Bridge.attach_relic_to_unit(att.guid, new_id)
        end
    elseif Bridge.move_card_to_attachment_slot then
        Bridge.move_card_to_attachment_slot(new_id, att.guid, index)
    end
end

---S209 review fix (F4): the point a unit taking `dead_id`'s place deploys at --
---ConvokeFallen.find_point at the defeated unit's centre, the defeated unit
---excluded, the unclaimed base radius -- or nil (no room). Read by
---ConvokeFallen.deploy_in_place and by Triumph Over Weakness's probe
---(`can_take_place`).
---@param dead_id string
---@param dead_unit table|nil
---@return table|nil point
function ConvokeFallen.place_point(dead_id, dead_unit)
    local cx, cy, cz = Movement.xyz(dead_unit and dead_unit.position)
    if type(cx) ~= "number" or type(cz) ~= "number" then
        return nil
    end
    return ConvokeFallen.find_point({ cx, cy, cz }, Spells._unclaimed_base_radius(), { [dead_id] = true })
end

---S209: deploy `spec.card_name` for `spec.pk` in the defeated unit's place --
---Convoke Fallen's rules (CF-c / CF-d), shared with Triumph Over Weakness
---(effects/nartak_spells.lua): the point (ConvokeFallen.find_point, the
---defeated unit excluded), the card out of `spec.source` ("deck" or "hand"),
---Spells._deploy_unit (`spec.exhausted`; never echo), `spec.after_deploy(new_id)`
---(the deck's shuffle), then the kit (`_move_kit`: equip first, unequip on
---success) and its physical dock once the card is bound. Runs inside
---Combat.process_defeat's `_after_defeat_window`, the defeated unit still in
---State.units. Returns new_id, or nil and why: "no_room" (nothing taken),
---"gone" (the card is not in that pile), "deploy_failed" (the card is put back:
---the deck's bottom, or the hand); plus the moved kit and the refused names.
---@param spec table { pk, card_name, source, dead_id, dead_unit, exhausted, after_deploy }
---@return string|nil new_id
---@return string|nil why
---@return table[] moved { name, guid }
---@return string[] refused
function ConvokeFallen.deploy_in_place(spec)
    local pk, card_name, dead_id, dead_unit = spec.pk, spec.card_name, spec.dead_id, spec.dead_unit
    local point = ConvokeFallen.place_point(dead_id, dead_unit)
    if not point then
        return nil, "no_room", {}, {}
    end
    local from_hand = spec.source == "hand"
    if from_hand then
        local hand = State.players[pk] and State.players[pk].hand or {}
        local found = nil
        for i, c in ipairs(hand) do
            if c == card_name then
                found = i
                break
            end
        end
        if not found then
            return nil, "gone", {}, {}
        end
        table.remove(hand, found)
    elseif not Phases._remove_from_deck(pk, card_name) then
        return nil, "gone", {}, {}
    end

    -- The physical dock waits for the card bind (a deck take lands a frame
    -- late -- Back for More's S51 / CA-45 shape); the LOGICAL equip below
    -- is synchronous.
    local new_id = nil
    local bind = { done = false }
    local moved = {}
    local function on_card_bound()
        if bind.done then
            return
        end
        bind.done = true
        if new_id then
            for _, att in ipairs(moved) do
                _dock(new_id, att)
            end
        end
    end
    -- "without spending echo": Spells._deploy_unit never charges echo (the
    -- caller does), so there is nothing to waive -- S77 F1 dropped a
    -- `free = true` option here that it never read.
    new_id = Spells._deploy_unit(pk, card_name, point, {
        exhausted = spec.exhausted == true,
        card_source = from_hand and "hand" or "deck",
        on_card_bound = on_card_bound,
    })
    if not new_id then
        if from_hand then
            table.insert(State.players[pk].hand, card_name)
        else
            Phases._put_on_bottom(pk, { card_name })
        end
        return nil, "deploy_failed", {}, {}
    end
    if type(spec.after_deploy) == "function" then
        spec.after_deploy(new_id)
    end

    local refused
    moved, refused = _move_kit(dead_id, dead_unit, new_id)
    if bind.done then
        for _, att in ipairs(moved) do
            _dock(new_id, att)
        end
    end
    return new_id, nil, moved, refused
end

---"Mashr is replaced by X (exhausted, no echo), equipped with A; B could not be equipped." -- the kit part of the
---replacement line, shared by the two callers of ConvokeFallen.deploy_in_place.
---@param moved table[]
---@param refused string[]
---@return string
function ConvokeFallen.kit_words(moved, refused)
    local names = {}
    for _, att in ipairs(moved or {}) do
        table.insert(names, att.name)
    end
    return ((#names > 0) and (", equipped with " .. table.concat(names, ", ")) or "")
        .. ((#(refused or {}) > 0) and ("; " .. table.concat(refused, ", ") .. " could not be equipped") or "")
end

---The successor a pick registers on the defeat payload (`data.in_place`):
---Combat.process_defeat runs `run(dead_id, dead_unit)` inside
---`_after_defeat_window`, after the mastery award and before the relic /
---discard sweep, while the defeated unit is still in State.units. Returns
---the new unit id, or nil when nothing was deployed.
---@param pk string the seat that chose
---@param card_name string the chosen card
---@param rank any the defeated unit's printed rank
---@return table successor { run = fun(dead_id, dead_unit): string|nil }
function ConvokeFallen.successor(pk, card_name, rank)
    local s = { owner = pk, card_name = card_name, source = ConvokeFallen.SKILL }
    function s.run(dead_id, dead_unit)
        local dead_name = tostring(dead_unit and dead_unit.card_name or dead_id)
        local cap = _rank_value(rank)
        local in_deck = false
        for _, c in ipairs((State.players[pk] and State.players[pk].deck) or {}) do
            if c == card_name then
                in_deck = true
                break
            end
        end
        if not in_deck or not ConvokeFallen.is_eligible(card_name, cap) then
            _say("[Convoke Fallen] " .. card_name .. " is no longer in the deck -- nothing is deployed.", AMBER)
            Phases.shuffle_deck_if_synced(pk, "[Convoke Fallen] the deck was searched")
            return nil
        end
        local new_id, why, moved, refused = ConvokeFallen.deploy_in_place({
            pk = pk,
            card_name = card_name,
            source = "deck",
            dead_id = dead_id,
            dead_unit = dead_unit,
            exhausted = true,
            after_deploy = function()
                Phases.shuffle_deck_after_take(
                    pk,
                    card_name,
                    "[Convoke Fallen] " .. card_name .. " is on the battlefield"
                )
            end,
        })
        if why == "no_room" then
            _say(
                "[Convoke Fallen] there is no room for "
                    .. card_name
                    .. ' within 1" of '
                    .. dead_name
                    .. "'s position -- it stays in the deck.",
                AMBER
            )
            Phases.shuffle_deck_if_synced(pk, "[Convoke Fallen] the deck was searched")
            return nil
        end
        if why == "deploy_failed" then
            Phases.shuffle_deck_if_synced(pk, "[Convoke Fallen] the deck was searched")
            return nil
        end
        if not new_id then
            return nil
        end
        _say(
            "[Convoke Fallen] "
                .. dead_name
                .. " is replaced by "
                .. card_name
                .. " (exhausted, no echo)"
                .. ConvokeFallen.kit_words(moved, refused)
                .. "."
        )
        return new_id
    end
    return s
end

---S209 review fix (F4): the successor the defeat's caller seeded into
---`data.in_place` (Triumph Over Weakness) that will take `uid`'s place: one
---whose `can_take_place(uid, unit)` probe says yes (a seeded successor without
---a probe is read as taking it). Convoke Fallen's own entries are skipped. Nil
---when none will.
---@param data table the on_unit_defeated payload
---@param uid string
---@param unit table
---@return table|nil successor
function ConvokeFallen._seeded_taker(data, uid, unit)
    for _, s in ipairs(type(data.in_place) == "table" and data.in_place or {}) do
        if type(s) == "table" and s.source ~= ConvokeFallen.SKILL then
            if type(s.can_take_place) ~= "function" then
                return s
            end
            local ok, yes = pcall(s.can_take_place, uid, unit)
            if ok and yes then
                return s
            end
        end
    end
    return nil
end

---"Mashr's place is already taken by Triumph Over Weakness -- Convoke Fallen is not offered."
---@param s table|nil the seeded successor (ConvokeFallen._seeded_taker)
---@param uid string
---@param unit table
function ConvokeFallen._say_place_taken(s, uid, unit)
    _say(
        "[Convoke Fallen] "
            .. tostring(unit.card_name or uid)
            .. "'s place is already taken by "
            .. tostring(s and s.source or "another unit")
            .. " -- Convoke Fallen is not offered.",
        AMBER
    )
end

---The listener body for the seat `pk`.
---@param pk string
---@param data table the on_unit_defeated payload
function ConvokeFallen._on_unit_defeated(pk, data)
    if type(data) ~= "table" or data.owner ~= pk then
        return
    end
    local uid = data.unit_id
    local unit = uid and State.units[uid]
    if not unit or not EffectRegistry.has_skill(uid, ConvokeFallen.SKILL) then
        return
    end
    local card = CARD_DB and CARD_DB[unit.card_name]
    local rank = card and card.rank
    -- CF-b / S66 m9: no eligible card -> no trigger at all.
    if #ConvokeFallen.eligible(pk, rank) == 0 then
        return
    end
    -- M5-ctl-3 (S92): a bot seat is asked like any seat (Bot.SPECIFIC.convoke_fallen).
    -- M5-ctl-10: an undriven bot declines, as before S92. S92 fix round (m-5):
    -- a driven bot's trigger is queued only when its policy would pick a card
    -- (ConvokeFallen.bot_would_pick, set by the bot; nil-safe), so a bot's
    -- decline never costs the human a concurrent_trigger_side question.
    -- S152: a REMOTE seat's trigger is queued like a human's (State.bot_picks).
    if State.bot_picks and State.bot_picks(pk) then
        if State.bot_undriven and State.bot_undriven(pk) then
            return
        end
        if type(ConvokeFallen.bot_would_pick) == "function" then
            local okp, want = pcall(ConvokeFallen.bot_would_pick, pk, uid, ConvokeFallen.eligible(pk, rank))
            if okp and want == false then
                return
            end
        end
    end
    -- CF-a: a route that cannot pause the defeat for a choice.
    if type(data.continuations) ~= "table" or type(data.in_place) ~= "table" then
        _say(
            "[Convoke Fallen] "
                .. tostring(unit.card_name or uid)
                .. " was defeated by an effect that resolves without pausing -- Convoke Fallen is not offered.",
            AMBER
        )
        return
    end
    -- S209: a successor the defeat's own caller seeded (Triumph Over Weakness,
    -- Combat.process_defeat's opts.successor) that WILL take this unit's place:
    -- there is no place left to deploy into, so nothing is searched. Review
    -- fix F4 (builder's ruling): only when it will -- the seeded successor's
    -- `can_take_place` probe (its card still in hand, room at the centre). When
    -- it will not, Convoke Fallen is offered as on any defeat and its successor
    -- goes after the seeded one (process_defeat runs a later successor only when
    -- the earlier ones deployed nothing). Read here and again when the offer is
    -- raised (a trigger drained before it may have changed the hand or the board).
    local taker = ConvokeFallen._seeded_taker(data, uid, unit)
    if taker then
        ConvokeFallen._say_place_taken(taker, uid, unit)
        return
    end
    local card_name = unit.card_name

    local function run(done)
        local closed = false
        local function finish()
            if closed then
                return
            end
            closed = true
            done()
        end
        local function live()
            return State.units[uid] ~= nil
        end
        local names = ConvokeFallen.eligible(pk, rank)
        if not live() or #names == 0 then
            finish()
            return
        end
        -- Review fix F4: the seeded successor's probe again, now.
        local now_taker = ConvokeFallen._seeded_taker(data, uid, unit)
        if now_taker then
            ConvokeFallen._say_place_taken(now_taker, uid, unit)
            finish()
            return
        end
        State.enqueue_decision({
            type = "convoke_fallen",
            player_key = pk,
            context = {
                unit_id = uid,
                card_name = card_name,
                rank = rank,
                entries = ConvokeFallen.entries(names),
            },
            revalidate = function(entry)
                names = ConvokeFallen.eligible(pk, rank)
                if not live() or #names == 0 then
                    finish()
                    return false
                end
                entry.context.entries = ConvokeFallen.entries(names)
                return true
            end,
            on_refused = function()
                finish()
            end,
            callback = function(choice)
                -- "decline", junk, nil, a name not on offer: decline.
                local want = type(choice) == "table" and choice.card_name or nil
                local offered = false
                for _, n in ipairs(names) do
                    if n == want then
                        offered = true
                        break
                    end
                end
                if offered and live() and type(data.in_place) == "table" then
                    table.insert(data.in_place, ConvokeFallen.successor(pk, want, rank))
                end
                finish()
            end,
        })
    end

    table.insert(data.continuations, run)
end

---(Re-)register the two per-seat listeners. Idempotent.
function ConvokeFallen.register()
    if not (Events and Events.on and Events.off) then
        return
    end
    for _, pk in ipairs(SEATS) do
        local sid = "skill:Convoke Fallen:" .. pk
        Events.off(sid)
        Events.on("on_unit_defeated", function(data)
            ConvokeFallen._on_unit_defeated(pk, data)
        end, {
            source_id = sid,
            owner = pk,
            priority = 3,
            description = ConvokeFallen.SKILL,
        })
    end
end

ConvokeFallen.register()
