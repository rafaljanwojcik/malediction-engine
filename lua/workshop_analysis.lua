-- WorkshopAnalysis: the Deck Workshop's deterministic deck analysis (S397, stage B of the Workshop build).
--
-- WorkshopAnalysis.analyse(seeker_key, cards) reads a deck ({ [card name] = copies }) with the frozen facts of
-- lua/data/workshop_data.lua (WORKSHOP_DATA) and the card data (CARD_DB): cards per type and the echo curve (the same
-- numbers as AnalyserUI.stats over DeckBuild.entries), the rank spread, the unit count and average cost, the copies per
-- effect class, the deck tags (scripts/gen_workshop_data.py frozen_deck_tags, the Seeker and Legacy of the Seeker's box
-- read as `extra`), the measures the counter rules' selectors read, two "well" and two "open" notes and the panel's
-- summary lines. Without an agent this is the whole analysis; lua/workshop_counter.lua scores counter decks with it.
--
-- Measures (WORKSHOP_DATA.counter_rules `_about`): class:<c> = copies of deck cards carrying class c; tag:<t> = copies
-- of deck cards carrying card tag t, except the deck tags swarm, ranged_units and push_pull, which read 1 when the tag
-- holds and 0 when not; type:<t> = copies of cards of card type t. A "deck card" is one WORKSHOP_DATA.card_rank knows
-- (a Seeker or Legacy name in `cards` is counted in the totals, as AnalyserUI.stats does, but carries no class).
--
-- Every function is a field of this one table (the built script shares one budget of top-level locals). Nothing runs
-- at load time. Text for the player is ASCII, plain and short: notes <= 90 characters, lines <= 60.

WorkshopAnalysis = WorkshopAnalysis or {}

do
    local W = WorkshopAnalysis

    W.CURVE = 7
    W.TYPES = { "unit", "attachment", "channel", "swift" }
    W.RANKS = { "basic", "elite", "unique" }
    -- threats.CLASSES order
    W.CLASS_ORDER = { "removal", "no_roll", "forced", "exhaust", "extra", "cancel", "reach", "heal", "recover" }
    W.DECK_TAGS = { "swarm", "ranged_units", "push_pull" }
    -- What the player reads for a class or a card tag ("<n> <label> cards").
    W.CLASS_LABEL = {
        removal = "removal",
        no_roll = "no-roll damage",
        forced = "push and pull",
        exhaust = "exhaust",
        extra = "extra-attack",
        cancel = "cancel",
        reach = "move-then-strike",
        heal = "healing",
        recover = "come-back",
    }
    W.TAG_LABEL = {
        area_damage = "area-damage",
        damage_absorb = "absorb",
        damage_prevent = "damage-prevention",
        hand_discard = "forced-discard",
        unpreventable_damage = "unpreventable-damage",
        no_roll_damage_spell = "no-roll damage spell",
        spell_cancel = "spell-cancel",
        echo_drain = "echo-drain",
        graze_proof = "graze-proof",
        own_unit_sacrifice = "sacrifice",
        spell_immunity = "spell-immunity",
        spell_tax = "spell-tax",
        survive_lethal = "survive-lethal",
        ability_strip = "ability-strip",
        fast_draw = "fast-draw",
        forced_charge = "forced-charge",
        mill = "mill",
    }
    W.TYPE_LABEL = {
        unit = { "unit", "units" },
        attachment = { "attachment", "attachments" },
        channel = { "channel spell", "channel spells" },
        swift = { "swift spell", "swift spells" },
    }
    W.TRAIT_LABEL = { swarm = "swarm", ranged_units = "ranged line", push_pull = "push and pull" }

    W._shipped = nil -- lazily built: every shipped list with its core analysis
    W._class_stats = nil -- lazily built: per class { min, max, median } of copies across the shipped lists

    ---Forget the lazily built tables (a spec that changes the data calls it).
    function W.reset_cache()
        W._shipped = nil
        W._class_stats = nil
    end

    function W.data()
        return type(WORKSHOP_DATA) == "table" and WORKSHOP_DATA or {}
    end

    -- ------------------------------------------------------------------------------------------------------- text
    -- Latin-1 code points 192..255 folded to ASCII (index = code point - 191).
    -- stylua: ignore
    W._FOLD = {
        "A", "A", "A", "A", "A", "A", "AE", "C", "E", "E", "E", "E", "I", "I", "I", "I",
        "D", "N", "O", "O", "O", "O", "O", "x", "O", "U", "U", "U", "U", "Y", "Th", "ss",
        "a", "a", "a", "a", "a", "a", "ae", "c", "e", "e", "e", "e", "i", "i", "i", "i",
        "d", "n", "o", "o", "o", "o", "o", "", "o", "u", "u", "u", "u", "y", "th", "y",
    }
    W._FOLD_WIDE = { [8216] = "'", [8217] = "'", [8220] = '"', [8221] = '"', [8211] = "-", [8212] = "-" }

    function W._fold_point(cp)
        if cp >= 192 and cp <= 255 then
            return W._FOLD[cp - 191]
        end
        return W._FOLD_WIDE[cp] or ""
    end

    ---A text as ASCII: accents folded ("MUIE") whether the text is UTF-8 bytes (busted) or one code unit per
    ---character (MoonSharp), typographic quotes and dashes made plain, anything else dropped.
    ---@param s any
    ---@return string
    function W.ascii(s)
        local str = tostring(s == nil and "" or s)
        if not str:find("[^\1-\127]") then
            return str
        end
        local out = {}
        local i, n = 1, #str
        while i <= n do
            local b = str:byte(i)
            local step = 1
            if b == 0 then
                step = 1
            elseif b < 128 then
                out[#out + 1] = string.char(b)
            elseif b > 255 then
                out[#out + 1] = W._fold_point(b)
            else
                local b2 = str:byte(i + 1) or 0
                local b3 = str:byte(i + 2) or 0
                local cont2 = b2 >= 128 and b2 < 192
                local cont3 = b3 >= 128 and b3 < 192
                if b >= 194 and b < 224 and cont2 then
                    out[#out + 1] = W._fold_point((b - 192) * 64 + (b2 - 128))
                    step = 2
                elseif b >= 224 and b < 240 and cont2 and cont3 then
                    out[#out + 1] = W._fold_point((b - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128))
                    step = 3
                elseif b >= 240 and cont2 and cont3 then
                    step = 4
                else
                    out[#out + 1] = W._fold_point(b) -- a lone Latin-1 character
                end
            end
            i = i + step
        end
        return table.concat(out)
    end

    ---A text cut to `max` characters (made ASCII first), ending "..." when cut.
    function W.fit(s, max)
        local str = W.ascii(s)
        if #str <= max then
            return str
        end
        return str:sub(1, max - 3) .. "..."
    end

    function W._plural(n, one, many)
        return (n == 1) and one or many
    end

    ---A Seeker's short name ("Polinore" for "Polinore, Prime Archivist"), ASCII; the key when DECK_LISTS lacks it.
    function W.seeker_name(key)
        local box = type(DECK_LISTS) == "table" and key ~= nil and DECK_LISTS[key] or nil
        local name = type(box) == "table" and box.seeker or nil
        if type(name) ~= "string" then
            return W.ascii(key or "?")
        end
        return W.ascii(name:match("^(.-),") or name)
    end

    -- ----------------------------------------------------------------------------------------------- selectors
    ---A selector's kind ("class" | "tag" | "type"), value and measure key ("class:heal").
    function W.selector_key(sel)
        if type(sel) ~= "table" then
            return nil, nil, nil
        end
        for _, kind in ipairs({ "class", "tag", "type" }) do
            if sel[kind] ~= nil then
                return kind, sel[kind], kind .. ":" .. tostring(sel[kind])
            end
        end
        return nil, nil, nil
    end

    ---One counter-rule selector against a deck: the deck's measure (0 for a measure it does not carry).
    ---@param analysis table WorkshopAnalysis.analyse's result (or WorkshopAnalysis.core's)
    ---@param selector table { class | tag | type = name, min =, max = }
    ---@return number
    function W.measure(analysis, selector)
        local _, _, key = W.selector_key(selector)
        local m = nil
        if type(analysis) == "table" and type(analysis.measures) == "table" and key then
            m = analysis.measures[key]
        end
        return type(m) == "number" and m or 0
    end

    ---Does the deck meet the selector's bounds (inclusive)?
    function W.meets(analysis, selector)
        if type(selector) ~= "table" or W.selector_key(selector) == nil then
            return false
        end
        local m = W.measure(analysis, selector)
        if type(selector.min) == "number" and m < selector.min then
            return false
        end
        if type(selector.max) == "number" and m > selector.max then
            return false
        end
        return true
    end

    ---A selector as the player reads it about a deck, with the deck's measure: "9 healing cards", "swarm of cheap
    ---units", "only 9 units". Second value: the phrase is singular.
    function W.describe(selector, n)
        local kind, value = W.selector_key(selector)
        n = n or 0
        if kind == "tag" and value == "swarm" then
            return "swarm of cheap units", true
        elseif kind == "tag" and value == "ranged_units" then
            return "line of ranged units", true
        elseif kind == "tag" and value == "push_pull" then
            return "push and pull", true
        elseif kind == "type" then
            local lab = W.TYPE_LABEL[value] or { tostring(value), tostring(value) }
            local only = (selector.max ~= nil and selector.min == nil) and "only " or ""
            return only .. n .. " " .. W._plural(n, lab[1], lab[2]), n == 1
        end
        local label = (kind == "class" and W.CLASS_LABEL[value]) or W.TAG_LABEL[value]
        if label == nil then
            label = (tostring(value):gsub("_", " "))
        end
        return n .. " " .. label .. " " .. W._plural(n, "card", "cards"), n == 1
    end

    ---What answers a selector, without a count: "area-damage cards", "a swarm of cheap units", "many units".
    function W.answer_noun(selector)
        local kind, value = W.selector_key(selector)
        if kind == "tag" and (value == "swarm" or value == "ranged_units" or value == "push_pull") then
            return "a " .. W.describe(selector, 0)
        elseif kind == "type" then
            local lab = W.TYPE_LABEL[value] or { tostring(value), tostring(value) }
            return ((selector.min ~= nil) and "many " or "few ") .. lab[2]
        end
        local label = (kind == "class" and W.CLASS_LABEL[value]) or W.TAG_LABEL[value]
        if label == nil then
            label = (tostring(value):gsub("_", " "))
        end
        return label .. " cards"
    end

    -- ------------------------------------------------------------------------------------------------- the core
    ---A card's type and printed echo cost (an X cost reads 0), as DeckBuild.entries reads them.
    function W.card_info(name)
        local cd = type(CARD_DB) == "table" and CARD_DB[name] or nil
        local cost = 0
        if Config and Config.printed_echo_cost then
            cost = Config.printed_echo_cost(name)
        elseif type(cd) == "table" and type(cd.echo_cost) == "number" then
            cost = cd.echo_cost
        end
        return type(cd) == "table" and cd.card_type or nil, cost
    end

    ---scripts/gen_workshop_data.py frozen_deck_tags: the deck tags from the frozen facts only.
    ---@param cards table { [name] = copies }
    ---@param extra table|nil names read for text tags and push_pull only (the Seeker and Legacy)
    ---@return table set { [tag] = true }
    function W.deck_tags(cards, extra)
        local d = W.data()
        local card_tags, classes = d.card_tags or {}, d.classes or {}
        local out = {}
        local function read(name)
            for _, t in ipairs(card_tags[name] or {}) do
                out[t] = true
            end
            for _, c in ipairs(classes[name] or {}) do
                if c == "forced" then
                    out.push_pull = true
                end
            end
        end
        for name, c in pairs(cards or {}) do
            if c and c ~= 0 then
                read(name)
            end
        end
        for _, x in ipairs(extra or {}) do
            if x then
                read(tostring(x))
            end
        end
        local rules = d.tag_rules or {}
        local units = d.units or {}
        local swarm, ranged = 0, 0
        for name, c in pairs(cards or {}) do
            local u = units[name]
            if u ~= nil and type(c) == "number" and c == math.floor(c) then
                if u.cost ~= nil and rules.swarm_cost ~= nil and u.cost <= rules.swarm_cost then
                    swarm = swarm + c
                end
                if rules.ranged_rng ~= nil and (u.rng or 0) >= rules.ranged_rng then
                    ranged = ranged + c
                end
            end
        end
        if rules.swarm_copies ~= nil and swarm >= rules.swarm_copies then
            out.swarm = true
        end
        if rules.ranged_copies ~= nil and ranged >= rules.ranged_copies then
            out.ranged_units = true
        end
        return out
    end

    ---The Seeker's Seeker and Legacy card names (DECK_LISTS), read as frozen_deck_tags' `extra`.
    function W.extra_of(seeker_key)
        local box = type(DECK_LISTS) == "table" and seeker_key ~= nil and DECK_LISTS[seeker_key] or nil
        if type(box) ~= "table" then
            return {}
        end
        local out = {}
        out[#out + 1] = box.seeker
        out[#out + 1] = box.legacy
        return out
    end

    ---The numbers of a deck without its texts: what the counter scoring reads for every shipped list.
    ---@return table { seeker, total, types, curve, ranks, units, unit_avg_cost, classes, tags, measures, cards }
    function W.core(seeker_key, cards)
        local d = W.data()
        local card_rank, classes_of, card_tags = d.card_rank or {}, d.classes or {}, d.card_tags or {}
        local own = {}
        for name, c in pairs(type(cards) == "table" and cards or {}) do
            if type(name) == "string" and type(c) == "number" and c > 0 then
                own[name] = c
            end
        end
        local a = {
            seeker = seeker_key,
            total = 0,
            types = { unit = 0, attachment = 0, channel = 0, swift = 0 },
            curve = {},
            ranks = { basic = 0, elite = 0, unique = 0 },
            units = 0,
            unit_avg_cost = 0,
            classes = {},
            cards = own,
        }
        for i = 1, W.CURVE do
            a.curve[i] = 0
        end
        local unit_cost = 0
        local tag_copies = {}
        for name, n in pairs(own) do
            local ct, cost = W.card_info(name)
            a.total = a.total + n
            if a.types[ct] then
                a.types[ct] = a.types[ct] + n
            end
            local b = math.min(math.max(math.floor(tonumber(cost) or 0), 0), W.CURVE - 1) + 1
            a.curve[b] = a.curve[b] + n
            if ct == "unit" then
                unit_cost = unit_cost + (tonumber(cost) or 0) * n
            end
            local rank = card_rank[name]
            if rank ~= nil then
                if a.ranks[rank] then
                    a.ranks[rank] = a.ranks[rank] + n
                end
                for _, cl in ipairs(classes_of[name] or {}) do
                    local row = a.classes[cl]
                    if row == nil then
                        row = { copies = 0, cards = {} }
                        a.classes[cl] = row
                    end
                    row.copies = row.copies + n
                    row.cards[#row.cards + 1] = { name, n, name = name, n = n }
                end
                for _, t in ipairs(card_tags[name] or {}) do
                    tag_copies[t] = (tag_copies[t] or 0) + n
                end
            end
        end
        for _, row in pairs(a.classes) do
            table.sort(row.cards, function(x, y)
                if x.n ~= y.n then
                    return x.n > y.n
                end
                return x.name < y.name
            end)
        end
        a.units = a.types.unit
        if a.units > 0 then
            a.unit_avg_cost = math.floor(unit_cost / a.units * 10 + 0.5) / 10
        end
        local set = W.deck_tags(own, W.extra_of(seeker_key))
        a.tags = {}
        for t in pairs(set) do
            a.tags[t] = true
        end
        for _, t in ipairs(W.DECK_TAGS) do
            a.tags[t] = a.tags[t] == true
        end
        local m = {}
        for _, cl in ipairs(W.CLASS_ORDER) do
            m["class:" .. cl] = a.classes[cl] and a.classes[cl].copies or 0
        end
        for t, n in pairs(tag_copies) do
            m["tag:" .. t] = n
        end
        for _, t in ipairs(W.DECK_TAGS) do
            m["tag:" .. t] = a.tags[t] and 1 or 0
        end
        for _, t in ipairs(W.TYPES) do
            m["type:" .. t] = a.types[t]
        end
        a.measures = m
        return a
    end

    -- -------------------------------------------------------------------------------------------- the shipped lists
    function W._sorted_keys(t)
        local out = {}
        for k in pairs(t or {}) do
            out[#out + 1] = k
        end
        table.sort(out)
        return out
    end

    ---Every shipped list (DECK_LISTS: per Seeker in key order, the box list, then its community lists, then its
    ---ranked lists, in their order) with its core analysis. Built once.
    ---@return table[] { seeker, kind, name, title, source, cards, core }
    function W.shipped()
        if W._shipped then
            return W._shipped
        end
        local out = {}
        local lists = type(DECK_LISTS) == "table" and DECK_LISTS or {}
        for _, key in ipairs(W._sorted_keys(lists)) do
            local box = lists[key]
            if type(box) == "table" then
                if type(box.official) == "table" and type(box.official.cards) == "table" then
                    out[#out + 1] = {
                        seeker = key,
                        kind = "official",
                        name = "Official",
                        cards = box.official.cards,
                        core = W.core(key, box.official.cards),
                    }
                end
                for _, kind in ipairs({ "community", "ranked" }) do
                    for _, l in ipairs(box[kind] or {}) do
                        if type(l) == "table" and type(l.cards) == "table" then
                            out[#out + 1] = {
                                seeker = key,
                                kind = kind,
                                name = l.name,
                                title = l.title,
                                source = l.source,
                                cards = l.cards,
                                core = W.core(key, l.cards),
                            }
                        end
                    end
                end
            end
        end
        W._shipped = out
        return out
    end

    ---Per class, the copies the shipped lists hold: { [class] = { min, max, median } }. Built once.
    function W.class_stats()
        if W._class_stats then
            return W._class_stats
        end
        local out = {}
        local lists = W.shipped()
        for _, cl in ipairs(W.CLASS_ORDER) do
            local vals = {}
            for _, l in ipairs(lists) do
                vals[#vals + 1] = l.core.measures["class:" .. cl] or 0
            end
            table.sort(vals)
            local row = { min = 0, max = 0, median = 0 }
            if #vals > 0 then
                row.min, row.max = vals[1], vals[#vals]
                local mid = math.floor((#vals + 1) / 2)
                row.median = (#vals % 2 == 1) and vals[mid] or (vals[mid] + vals[mid + 1]) / 2
            end
            out[cl] = row
        end
        W._class_stats = out
        return out
    end

    -- ------------------------------------------------------------------------------------------------- the notes
    ---The counter rules a deck meets with `when` whose `counter` some other Seeker's community or ranked list meets,
    ---heaviest first (ties: the rules' order).
    ---@return table[] { rule, index }
    function W.open_rules(a)
        local out = {}
        local lists = W.shipped()
        for i, r in ipairs(W.data().counter_rules or {}) do
            if W.meets(a, r.when) then
                local answered = false
                for _, l in ipairs(lists) do
                    if l.kind ~= "official" and l.seeker ~= a.seeker and W.meets(l.core, r.counter) then
                        answered = true
                        break
                    end
                end
                if answered then
                    out[#out + 1] = { rule = r, index = i }
                end
            end
        end
        table.sort(out, function(x, y)
            if x.rule.weight ~= y.rule.weight then
                return x.rule.weight > y.rule.weight
            end
            return x.index < y.index
        end)
        return out
    end

    ---The classes the deck holds clearly more copies of than the middle shipped list, by the lead over it relative to
    ---the shipped lists' range, then copies, then the classes' order. S400: "clearly" = at least STRONG_MIN copies and
    ---a lead of at least STRONG_LEAD over the median (one card where a typical list has none is no strength).
    W.STRONG_MIN, W.STRONG_LEAD = 2, 2
    function W.strong_classes(a)
        local stats = W.class_stats()
        local strong = {}
        for i, cl in ipairs(W.CLASS_ORDER) do
            local c = a.measures["class:" .. cl] or 0
            local s = stats[cl]
            if s and c >= W.STRONG_MIN and c - s.median >= W.STRONG_LEAD then
                local span = (s.max > s.min) and (s.max - s.min) or 1
                strong[#strong + 1] = { cl = cl, c = c, s = s, lead = (c - s.median) / span, i = i }
            end
        end
        table.sort(strong, function(x, y)
            if x.lead ~= y.lead then
                return x.lead > y.lead
            end
            if x.c ~= y.c then
                return x.c > y.c
            end
            return x.i < y.i
        end)
        return strong
    end

    ---"well": the (up to) two strongest classes (W.strong_classes). "open": the two heaviest met counter rules some
    ---other Seeker's list answers (W.open_rules), with what kind of card answers. Neither: one plain line saying so.
    function W.notes(a, strong, rules)
        local well, open = {}, {}
        for k = 1, math.min(2, #strong) do
            local x = strong[k]
            local mid = (x.s.median == math.floor(x.s.median)) and string.format("%d", x.s.median)
                or string.format("%.1f", x.s.median)
            well[#well + 1] = W.fit(
                string.format(
                    "Heavy on %s: %d %s, where a typical list has %s.",
                    W.CLASS_LABEL[x.cl],
                    x.c,
                    W._plural(x.c, "card", "cards"),
                    mid
                ),
                90
            )
        end
        if #well == 0 then
            well[1] = "No effect stands out against the shipped lists."
        end
        for k = 1, math.min(2, #rules) do
            local r = rules[k].rule
            local their = W.describe(r.when, W.measure(a, r.when))
            open[#open + 1] = W.fit("Your " .. their .. " may be open to " .. W.answer_noun(r.counter) .. ".", 90)
        end
        if #open == 0 then
            open[1] = "No known counter plan targets this deck."
        end
        return { well = well, open = open }
    end

    ---The panel's summary lines: at most 8, each <= 60 characters.
    function W.lines(a, strong, rules)
        local out = {}
        local function add(s)
            if #out < 8 then
                out[#out + 1] = W.fit(s, 60)
            end
        end
        local P = W._plural
        add(
            string.format(
                "%d %s: %d basic, %d elite, %d unique",
                a.total,
                P(a.total, "card", "cards"),
                a.ranks.basic,
                a.ranks.elite,
                a.ranks.unique
            )
        )
        add(
            string.format(
                "%d %s, %d %s, %d channel, %d swift",
                a.types.unit,
                P(a.types.unit, "unit", "units"),
                a.types.attachment,
                P(a.types.attachment, "attachment", "attachments"),
                a.types.channel,
                a.types.swift
            )
        )
        if a.units > 0 then
            add(string.format("Units cost %.1f echo on average", a.unit_avg_cost))
        end
        add("Echo curve 0 to 6+: " .. table.concat(a.curve, " "))
        local most = {}
        for i, cl in ipairs(W.CLASS_ORDER) do
            if a.classes[cl] then
                most[#most + 1] = { cl = cl, c = a.classes[cl].copies, i = i }
            end
        end
        table.sort(most, function(x, y)
            if x.c ~= y.c then
                return x.c > y.c
            end
            return x.i < y.i
        end)
        if #most > 0 then
            local parts = {}
            for k = 1, math.min(2, #most) do
                parts[#parts + 1] = W.CLASS_LABEL[most[k].cl] .. " " .. most[k].c
            end
            add("Most copies: " .. table.concat(parts, ", "))
        end
        local traits = {}
        for _, t in ipairs(W.DECK_TAGS) do
            if a.tags[t] then
                traits[#traits + 1] = W.TRAIT_LABEL[t]
            end
        end
        add("Traits: " .. (#traits > 0 and table.concat(traits, ", ") or "no swarm, no ranged line"))
        if #strong > 0 then
            local parts = {}
            for k = 1, math.min(2, #strong) do
                parts[#parts + 1] = W.CLASS_LABEL[strong[k].cl]
            end
            add("Strong in: " .. table.concat(parts, ", "))
        end
        if #rules > 0 then
            local parts = {}
            for k = 1, math.min(2, #rules) do
                parts[#parts + 1] = W.answer_noun(rules[k].rule.counter)
            end
            add("Open to: " .. table.concat(parts, ", "))
        end
        return out
    end

    ---S414: the Deck Workshop's FINDINGS row, read from an analysis (W.analyse's result) without changing it: per
    ---strength (W.strong_classes) and per opening (W.open_rules), at most two of each, its label ("healing",
    ---"area-damage cards": W.CLASS_LABEL, W.answer_noun) and its sentence (the very line W.notes makes for it). An
    ---analysis with no measures (a spec's stub) has none.
    ---@return table { strong = { { key, label, line } }, open = { { key, label, line } } }
    function W.findings(a)
        local out = { strong = {}, open = {} }
        if type(a) ~= "table" or type(a.measures) ~= "table" then
            return out
        end
        local strong, rules = W.strong_classes(a), W.open_rules(a)
        local notes = W.notes(a, strong, rules)
        for k = 1, math.min(2, #strong) do
            local cl = strong[k].cl
            out.strong[k] = { key = cl, label = W.CLASS_LABEL[cl] or cl, line = notes.well[k] }
        end
        for k = 1, math.min(2, #rules) do
            local r = rules[k].rule
            out.open[k] = { key = r.id or rules[k].index, label = W.answer_noun(r.counter), line = notes.open[k] }
        end
        return out
    end

    ---S414: every label a finding can carry, in a fixed order (the Workshop declares one hover text per label: a
    ---tooltip written at run time never shows): the classes in W.CLASS_ORDER, the counter rules' answers in the rules'
    ---order, each once.
    ---@return table { strong = { label... }, open = { label... } }
    function W.finding_labels()
        local out = { strong = {}, open = {} }
        for _, cl in ipairs(W.CLASS_ORDER) do
            out.strong[#out.strong + 1] = W.CLASS_LABEL[cl] or cl
        end
        local seen = {}
        for _, r in ipairs(W.data().counter_rules or {}) do
            local label = W.answer_noun(r.counter)
            if not seen[label] then
                seen[label] = true
                out.open[#out.open + 1] = label
            end
        end
        return out
    end

    ---The deck analysis (see the file header). Never errors: an empty, a one-card or an unknown deck reads zeros.
    ---@param seeker_key string|nil a SEEKER_LIST key
    ---@param cards table|nil { [card name] = copies }
    ---@return table
    function W.analyse(seeker_key, cards)
        local a = W.core(seeker_key, cards)
        local strong = W.strong_classes(a)
        local rules = W.open_rules(a)
        a.notes = W.notes(a, strong, rules)
        a.lines = W.lines(a, strong, rules)
        return a
    end
end
