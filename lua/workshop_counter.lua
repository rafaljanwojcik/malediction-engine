-- WorkshopCounter: the Deck Workshop's deterministic counter pick (S398, stage C-lua of the Workshop build).
--
-- WorkshopCounter.candidates(seeker_key, cards, analysis) scores every community and ranked list of every Seeker
-- except the player's own (DECK_LISTS; a list holding the same cards as an earlier list of its Seeker is counted
-- once, the community one kept) against the player's deck and returns them best first:
--   score = 0.4 prior + 0.3 record + 0.3 fit
--   prior  = (wins + 10) / (games + 20): the candidate Seeker's record against the player's Seeker
--            (WORKSHOP_DATA.matchups[candidate][player], the first key's side; else the reverse entry's games less
--            its wins); 0.5 without a figure
--   record = the Wilson lower bound (z = 1.96) of the list's win rate over its games (WORKSHOP_DATA.list_scores);
--            a list with no record reads WorkshopCounter.NEUTRAL_RECORD (0.25): below a list that won 3 of 4 or 3 of 3,
--            above one that won 3 of 6 (Wilson bounds 0.30, 0.44 and 0.19)
--   fit    = the weights of the counter rules whose `when` the player's deck meets and whose `counter` the list meets,
--            over the weights of the rules whose `when` the player's deck meets (0 when it meets none)
-- Ties: more recorded games for the list, then the list's name, then the Seeker's key.
-- S400: the why-lines speak to the player ("your" deck, "its" = the counter's), and a recorded matchup is offered as
-- a reason only when the counter's Seeker won at least half of at least 10 recorded games (the score still uses it).
-- WorkshopCounter.pick(seeker_key, cards, analysis, skip) is the candidate after `skip` better ones, wrapping past
-- the end ("build another counter"). Fix round: WorkshopCounter.why_of gives the why-lines of any shipped list (the
-- counter column after a list icon switched away from the candidate), and a matchup recorded one way only is read
-- the other way as games less wins.
--
-- Every function is a field of this one table (the built script shares one budget of top-level locals). Nothing runs
-- at load time. The why-lines are ASCII, at most three, each <= 90 characters, and never claim more than the data.

WorkshopCounter = WorkshopCounter or {}

do
    local C = WorkshopCounter

    C.WEIGHTS = { prior = 0.4, record = 0.3, fit = 0.3 }
    C.Z = 1.96
    C.NEUTRAL_RECORD = 0.25
    C.PRIOR_WINS, C.PRIOR_GAMES = 10, 20

    function C.data()
        return type(WORKSHOP_DATA) == "table" and WORKSHOP_DATA or {}
    end

    ---The Wilson score interval's lower bound for `wins` of `games` (0 for no games).
    function C.wilson(wins, games)
        local n = tonumber(games) or 0
        if n <= 0 then
            return 0
        end
        local p = math.min(math.max((tonumber(wins) or 0) / n, 0), 1)
        local z = C.Z
        local z2 = z * z
        local lb = (p + z2 / (2 * n) - z * math.sqrt(p * (1 - p) / n + z2 / (4 * n * n))) / (1 + z2 / n)
        return math.max(lb, 0)
    end

    ---Is `e` a usable matchup figure (games > 0, wins a number)?
    function C._figure_ok(e)
        return type(e) == "table" and type(e.games) == "number" and e.games > 0 and type(e.wins) == "number"
    end

    ---The matchup figure of `cand` (a Seeker key) against `player`, or nil. (Fix round) a pair recorded the other way
    ---only (player against cand) reads that entry's games less its wins: { wins, games, source, read, mirrored =
    ---true }. Every pair the data holds both ways adds up so (the same games, from the two Seekers' pages).
    function C.matchup(cand, player)
        local m = C.data().matchups or {}
        local row = cand ~= nil and m[cand] or nil
        local e = type(row) == "table" and player ~= nil and row[player] or nil
        if C._figure_ok(e) then
            return e
        end
        local back = player ~= nil and m[player] or nil
        local r = type(back) == "table" and cand ~= nil and back[cand] or nil
        if C._figure_ok(r) and r.wins >= 0 and r.wins <= r.games then
            return { wins = r.games - r.wins, games = r.games, source = r.source, read = r.read, mirrored = true }
        end
        return nil
    end

    ---The prior: (wins + 10) / (games + 20) of the candidate Seeker against the player's; 0.5 without a figure.
    function C.prior(cand, player)
        local e = C.matchup(cand, player)
        if e == nil then
            return 0.5
        end
        return (e.wins + C.PRIOR_WINS) / (e.games + C.PRIOR_GAMES)
    end

    ---A list's score from its source credit (WORKSHOP_DATA.list_scores), or nil.
    function C.score_of(seeker, kind, name)
        local row = seeker ~= nil and (C.data().list_scores or {})[seeker] or nil
        local s = type(row) == "table" and row[tostring(kind) .. ":" .. tostring(name)] or nil
        if type(s) == "table" and type(s.games) == "number" and s.games > 0 then
            return s
        end
        return nil
    end

    ---The record part: the Wilson lower bound of the list's score; NEUTRAL_RECORD without one.
    function C.record(seeker, kind, name)
        local s = C.score_of(seeker, kind, name)
        if s == nil then
            return C.NEUTRAL_RECORD
        end
        return C.wilson(s.wins, s.games)
    end

    ---The fit part, and the matched rules heaviest first ({ rule, index }).
    ---@param mine table the player's analysis
    ---@param theirs table the candidate's analysis (WorkshopAnalysis.core)
    function C.fit(mine, theirs)
        local W = WorkshopAnalysis
        local met, matched = 0, 0
        local rules = {}
        for i, r in ipairs(C.data().counter_rules or {}) do
            if W.meets(mine, r.when) then
                met = met + (r.weight or 0)
                if W.meets(theirs, r.counter) then
                    matched = matched + (r.weight or 0)
                    rules[#rules + 1] = { rule = r, index = i }
                end
            end
        end
        table.sort(rules, function(x, y)
            if x.rule.weight ~= y.rule.weight then
                return x.rule.weight > y.rule.weight
            end
            return x.index < y.index
        end)
        if met <= 0 then
            return 0, rules
        end
        return matched / met, rules
    end

    ---A canonical text of a card list (sorted "name=copies;"), to find two lists holding the same cards.
    function C.cards_key(cards)
        local names = {}
        for name, n in pairs(cards or {}) do
            if type(n) == "number" and n > 0 then
                names[#names + 1] = name
            end
        end
        table.sort(names)
        local parts = {}
        for _, name in ipairs(names) do
            parts[#parts + 1] = name .. "=" .. cards[name] .. ";"
        end
        return table.concat(parts)
    end

    function C.copy(cards)
        local out = {}
        for k, v in pairs(cards or {}) do
            out[k] = v
        end
        return out
    end

    ---A list's title as the player reads it: a ranked list's own name; a community list's id in words
    ---("veloma-oct-2026" -> "Veloma oct 2026"). ASCII.
    function C.title_of(l)
        local W = WorkshopAnalysis
        if type(l.title) == "string" and l.title ~= "" then
            return W.ascii(l.title)
        end
        local s = tostring(l.name or "list"):gsub("[-_]+", " ")
        return W.ascii(s:sub(1, 1):upper() .. s:sub(2))
    end

    function C.pct(x)
        return math.floor(x * 100 + 0.5)
    end

    ---A rule's text with {mine} (the player's measure for `when`) and {its} (the counter deck's for `counter`) filled.
    ---S400: the reader is the player, so "your" is the player's deck and "its" the counter deck (COUNTER_RULES.json
    ---_about); the short form when the filled text would not fit 90 characters says the same: "Your ... meet its ...".
    function C.rule_line(rule, mine, its)
        local W = WorkshopAnalysis
        local text = tostring(rule.text or "")
        text = text:gsub("{mine}", tostring(mine)):gsub("{its}", tostring(its))
        text = W.ascii(text)
        if #text <= 90 then
            return text
        end
        local a, one = W.describe(rule.when, mine)
        local b = W.describe(rule.counter, its)
        return W.fit("Your " .. a .. (one and " meets" or " meet") .. " its " .. b .. ".", 90)
    end

    ---S400: is a recorded Seeker-vs-Seeker figure a reason to offer (the counter's Seeker won at least half of at
    ---least MATCHUP_MIN_GAMES)? The score uses the prior either way.
    C.MATCHUP_MIN_GAMES = 10
    function C.matchup_is_reason(e)
        return type(e) == "table" and e.games >= C.MATCHUP_MIN_GAMES and e.wins * 2 >= e.games
    end

    ---The why-lines of one candidate: its record, its Seeker's matchup when that is a reason (C.matchup_is_reason), its
    ---best matched rule.
    function C.why(cand, player, kind, name, mine, theirs, rules)
        local W = WorkshopAnalysis
        local out = {}
        local s = C.score_of(cand, kind, name)
        local label = (kind == "ranked") and "Top ranked list" or "Malediction Stats list"
        if s == nil then
            out[#out + 1] = label .. ": no recorded games"
        elseif kind == "ranked" then
            out[#out + 1] =
                string.format("%s: %d%% over %d games", label, C.pct(s.win_rate or s.wins / s.games), s.games)
        else
            out[#out + 1] = string.format("%s: won %d of %d recorded games", label, s.wins, s.games)
        end
        local e = C.matchup(cand, player)
        if C.matchup_is_reason(e) then
            local src = tostring(e.source or "")
            local from = (src:find("Malediction Stats", 1, true) or src:find("maledictionstats", 1, true))
                    and " (Malediction Stats)"
                or ""
            local line = string.format(
                "%s won %d%% of %d recorded games against %s",
                W.seeker_name(cand),
                C.pct(e.wins / e.games),
                e.games,
                W.seeker_name(player)
            )
            if #line + #from <= 90 then
                line = line .. from
            end
            out[#out + 1] = W.fit(line, 90)
        end
        local best = rules[1]
        if best ~= nil then
            local r = best.rule
            out[#out + 1] = C.rule_line(r, W.measure(mine, r.when), W.measure(theirs, r.counter))
        end
        for i = 1, #out do
            out[i] = W.fit(out[i], 90)
        end
        return out
    end

    ---(Fix round) the why-lines of one shipped list (`seeker`'s `kind` list `name`) against the player's deck, the way
    ---C.candidates writes a candidate's: for a list the counter column shows that is not the candidate (a list icon
    ---switched). nil when there is no such list (or it is the player's own Seeker's, or an official list).
    ---@return string[]|nil
    function C.why_of(seeker_key, cards, analysis, seeker, kind, name)
        local W = WorkshopAnalysis
        if seeker == nil or seeker == seeker_key or (kind ~= "community" and kind ~= "ranked") then
            return nil
        end
        for _, l in ipairs(W.shipped()) do
            if l.seeker == seeker and l.kind == kind and l.name == name then
                local mine = analysis
                if type(mine) ~= "table" or type(mine.measures) ~= "table" then
                    mine = W.analyse(seeker_key, cards)
                end
                local _, rules = C.fit(mine, l.core)
                return C.why(l.seeker, seeker_key, l.kind, l.name, mine, l.core, rules)
            end
        end
        return nil
    end

    ---Is candidate x better than y? Score, then more recorded games, then the list's name, then the Seeker's key.
    function C.better(x, y)
        if x.score ~= y.score then
            return x.score > y.score
        end
        if x.games ~= y.games then
            return x.games > y.games
        end
        if x.name ~= y.name then
            return x.name < y.name
        end
        return x.seeker < y.seeker
    end

    ---Every counter candidate, best first (see the file header).
    ---@param seeker_key string|nil the player's Seeker key
    ---@param cards table|nil the player's { [card name] = copies }
    ---@param analysis table|nil WorkshopAnalysis.analyse(seeker_key, cards), computed when nil
    ---@return table[] { seeker, seeker_name, kind, name, title, source, cards, score, parts = { prior, record, fit },
    ---  why, games (the list's recorded games, 0 for none), rule (the best matched rule's id or nil) }
    function C.candidates(seeker_key, cards, analysis)
        local W = WorkshopAnalysis
        local mine = analysis
        if type(mine) ~= "table" or type(mine.measures) ~= "table" then
            mine = W.analyse(seeker_key, cards)
        end
        local out = {}
        local seen = {}
        for _, l in ipairs(W.shipped()) do
            if l.kind ~= "official" and l.seeker ~= seeker_key then
                local key = l.seeker .. "|" .. C.cards_key(l.cards)
                if not seen[key] then
                    seen[key] = true
                    local prior = C.prior(l.seeker, seeker_key)
                    local record = C.record(l.seeker, l.kind, l.name)
                    local fit, rules = C.fit(mine, l.core)
                    local s = C.score_of(l.seeker, l.kind, l.name)
                    out[#out + 1] = {
                        seeker = l.seeker,
                        seeker_name = W.seeker_name(l.seeker),
                        kind = l.kind,
                        name = l.name,
                        title = C.title_of(l),
                        source = l.source,
                        cards = C.copy(l.cards),
                        score = C.WEIGHTS.prior * prior + C.WEIGHTS.record * record + C.WEIGHTS.fit * fit,
                        parts = { prior = prior, record = record, fit = fit },
                        why = C.why(l.seeker, seeker_key, l.kind, l.name, mine, l.core, rules),
                        games = s and s.games or 0,
                        rule = rules[1] and rules[1].rule.id or nil,
                    }
                end
            end
        end
        table.sort(out, C.better)
        return out
    end

    ---The candidate after `skip` better ones (0, nil or not a number: the best), wrapping past the end; nil only
    ---when there is no candidate at all.
    function C.pick(seeker_key, cards, analysis, skip)
        local list = C.candidates(seeker_key, cards, analysis)
        if #list == 0 then
            return nil
        end
        local k = tonumber(skip) or 0
        if k ~= k or k == math.huge or k == -math.huge then
            k = 0
        end
        k = math.floor(k)
        return list[(k % #list) + 1]
    end
end
