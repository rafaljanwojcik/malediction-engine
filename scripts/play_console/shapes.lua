-- Play console: the shapes of answers a decision accepts, and the engine's refusal lines.
--
-- The engine re-prompts an unrecognised answer at most S.MAX_REFUSALS times in a row for one decision type
-- (lua/phases.lua MAX_UNRECOGNISED_REPROMPTS) and then gives up -- no prompt is left up and the game is over
-- for the console. After that many refusals the console therefore delivers only an answer whose shape is one
-- the decision is known to accept (an offered answer's, or a relic / legacy button the menu lists), and
-- otherwise re-prints the accepted shapes and keeps waiting.

local S = {}

S.MAX_REFUSALS = 3

local function sorted_keys(t)
    local ks = {}
    for k in pairs(t) do
        if type(k) == "string" then
            ks[#ks + 1] = k
        end
    end
    table.sort(ks)
    return ks
end

---A value's shape: a table by its action (if any) and its sorted keys; anything else by its type (a string by
---its text: "end", "decline", a card name).
function S.shape(v)
    if type(v) == "table" then
        return "{" .. tostring(v.action or "") .. "|" .. table.concat(sorted_keys(v), ",") .. "}"
    elseif type(v) == "string" then
        return "str:" .. v
    end
    return type(v)
end

local function list(ctx, key)
    return type(ctx) == "table" and type(ctx[key]) == "table" and ctx[key] or {}
end

---The answers a decision is known to accept: { shape = string, example = value } per distinct shape.
function S.accepted(decision, answers)
    local out, seen = {}, {}
    local function add(v)
        local sh = S.shape(v)
        if not seen[sh] then
            seen[sh] = true
            out[#out + 1] = { shape = sh, example = v }
        end
    end
    for _, a in ipairs(answers or {}) do
        if a.value ~= nil then
            add(a.value)
        end
    end
    local ctx = decision and decision.context
    if decision and decision.type == "action_choose_action" then
        for _, e in ipairs(list(ctx, "available_active_relics")) do
            add({ action = "relic", relic_button = e.button_id })
        end
        for _, e in ipairs(list(ctx, "available_legacies")) do
            add({ action = "legacy", legacy_name = type(e) == "table" and (e.legacy_name or e.name) or e })
        end
    end
    return out
end

---Is `value` an answer of an accepted shape? A relic answer must name a listed button, a legacy answer a
---listed legacy.
function S.ok(decision, answers, value)
    local sh = S.shape(value)
    local ctx = decision and decision.context
    if type(value) == "table" and value.action == "relic" then
        for _, e in ipairs(list(ctx, "available_active_relics")) do
            if e.button_id == value.relic_button then
                return true
            end
        end
        return false
    end
    if type(value) == "table" and value.action == "legacy" then
        for _, e in ipairs(list(ctx, "available_legacies")) do
            local n = type(e) == "table" and (e.legacy_name or e.name) or e
            if n == value.legacy_name then
                return true
            end
        end
        return false
    end
    for _, a in ipairs(S.accepted(decision, answers)) do
        if a.shape == sh then
            return true
        end
    end
    return false
end

---Was an answer to `decision_type` refused (and re-prompted) in these chat lines?
function S.refused(decision_type, lines)
    local pat = "[decision] " .. tostring(decision_type) .. ":"
    for _, l in ipairs(lines or {}) do
        local s = tostring(l)
        if s:find(pat, 1, true) and s:find("re-prompting", 1, true) then
            return true
        end
    end
    return false
end

---The answers the console offers (ans() lists, pick(n) delivers) for `decision`: the bot's own list without
---its dead generic fallbacks at an action menu (`is_dead`: recorder.lua R.is_dead_answer -- "first target",
---"first target (list)", ...; the engine refuses every one of them there, and pick() would deliver them
---past the refusal guard). Other prompts keep their fallbacks (a target picker's "first target" is real).
---A compelled unit pick (Tremor's order, a mandatory spell target) lists no generic cancel while it has another
---answer (Bot.without_compelled_cancel, the same rule as the agent's rows; the bot's own list keeps it).
function S.offered(decision, answers, is_dead)
    local bot = rawget(_G, "Bot")
    if type(bot) == "table" and bot.without_compelled_cancel then
        answers = bot.without_compelled_cancel(decision, answers)
    end
    if not (decision and decision.type == "action_choose_action" and is_dead) then
        return answers
    end
    local out = {}
    for _, a in ipairs(answers or {}) do
        if not is_dead(a) then
            out[#out + 1] = a
        end
    end
    return out
end

return S
