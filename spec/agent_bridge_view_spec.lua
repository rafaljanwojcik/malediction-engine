-- Agent bridge (scripts/agent_bridge/bridge.lua): the view the agent's seat gets holds only its public
-- information. The opponent's hand and deck are replaced by tables that raise on any read of a card (only
-- their size may be read); the view and the event lines are built from a real game stopped at an action menu.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

-- S192: the seed-7 boards the round 4 / 9 / 10 cases were written against come from the OLD setup play (setup v2,
-- the Normal bot's default since S192, places the terrain and husks elsewhere); those cases test mid-game agent text
-- on a fixed board, not setup. play_one hands these to Bot.seat_flags and clears them when the game ends.
local OLD_SETUP = { player1 = { setup_v2 = false }, player2 = { setup_v2 = false } }

local function hidden(cards, what)
    return setmetatable({}, {
        __len = function()
            return #cards
        end,
        __index = function()
            error("the opponent's " .. what .. " was read", 2)
        end,
        __pairs = function()
            error("the opponent's " .. what .. " was walked", 2)
        end,
    })
end

describe("agent bridge: the seat's view", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        if State then
            State.bot_players = {}
            State.pending_decision = nil
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    it("never reads the opponent's hand or deck, and names none of its cards", function()
        Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 3,
            -- round 2: the opponent then holds cards it has not played (round 1's single secret card was also in its
            -- face-up discard once the view showed the played swifts)
            freeze = function()
                local d = State.pending_decision
                return d ~= nil
                    and d.type == "action_choose_action"
                    and d.player_key == "player1"
                    and (State.round or 1) >= 2
            end,
        })
        local d = State.pending_decision
        assert(d and d.type == "action_choose_action", "the game reached player1's action menu")
        local opp = State.players.player2
        local secret = {}
        for _, c in ipairs(opp.hand) do
            secret[c] = true
        end
        -- names the view may show for another reason: the seat's own hand, the cards on the board
        local own = {}
        for _, c in ipairs(State.players.player1.hand) do
            own[c] = true
        end
        for _, u in pairs(State.units) do
            own[u.card_name] = true
            for _, a in ipairs(u.attachments or {}) do
                own[type(a) == "table" and (a.name or a.card_name) or a] = true
            end
        end
        -- the opponent's discard and banish piles are face up (rules 2.4): a card there is public even if a copy of
        -- it is also in its hand (the view names its played swifts)
        for _, pile in ipairs({ "discard", "banish" }) do
            for _, c in ipairs(State.players.player2[pile] or {}) do
                own[c] = true
            end
        end
        local leak = false
        for card in pairs(secret) do
            leak = leak or not own[card]
        end
        assert.is_true(leak, "precondition: the opponent holds a card the view has no other reason to name")
        local n_hand, n_deck = #opp.hand, #opp.deck
        assert.is_true(n_hand >= 1, "precondition: the opponent holds cards")
        opp.hand = hidden({ table.unpack(opp.hand) }, "hand")
        opp.deck = hidden({ table.unpack(opp.deck) }, "deck")
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", { me = "player1", log = { "[OPP] mulligan -> keep {card_name=Secret Card} (act=nil)" } })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        local v = AB.view(d.context and d.context.unit_id or State.current_activation.unit_id)
        local text = Game.json(v) .. Game.json(AB.events())
        assert.are.equal(n_hand, v.opp.hand_size)
        assert.are.equal(n_deck, v.opp.deck)
        assert.is_nil(v.opp.hand)
        for card in pairs(secret) do
            if not own[card] then
                assert.is_nil(text:find(card, 1, true), "the view names the opponent's card " .. card)
            end
        end
        -- an opponent's hidden choice in the chat is redacted
        assert.is_nil(text:find("Secret Card", 1, true))
        assert.is_table(v.active)
        assert.is_true(#v.active.reach >= 1)
        assert.is_true(#v.units >= 2)
    end)

    it("two piloted seats: every request is built for the seat it names, never the other one", function()
        Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 3,
            freeze = function()
                local d = State.pending_decision
                return d ~= nil
                    and d.type == "action_choose_action"
                    and d.player_key == "player1"
                    and (State.round or 1) >= 2
            end,
        })
        local d = State.pending_decision
        assert(d and d.type == "action_choose_action", "the game reached player1's action menu")
        local p1, p2 = State.players.player1, State.players.player2
        -- names player2 may see for another reason: its own hand, the board, both face-up piles
        local public = {}
        for _, c in ipairs(p2.hand) do
            public[c] = true
        end
        for _, u in pairs(State.units) do
            public[u.card_name] = true
            for _, a in ipairs(u.attachments or {}) do
                public[type(a) == "table" and (a.name or a.card_name) or a] = true
            end
        end
        for _, pk in ipairs({ "player1", "player2" }) do
            for _, pile in ipairs({ "discard", "banish" }) do
                for _, c in ipairs(State.players[pk][pile] or {}) do
                    public[c] = true
                end
            end
        end
        local secret = nil
        for _, c in ipairs(p1.hand) do
            if not public[c] then
                secret = secret or c
            end
        end
        assert.is_string(secret, "precondition: player1 holds a card player2 has no other reason to see")
        local hand1, deck1, n1 = p1.hand, p1.deck, #p1.hand
        local item = { pk = "player1", kind = "decision", decision = d }
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", {
            me = "player1",
            piloted_seats = { player1 = true, player2 = true },
            pending = item,
            pilots = { player1 = "a", player2 = "b" },
            offered = function(_, list)
                return list
            end,
            -- answer lines tagged with the seat that gave them (helpers.lua)
            log = {
                "[OPP] action_choose_action -> cast Healing Light (act=x)",
                -- amended round 12c (review9b N5): a paid Andravon's Protection is public by delegated ruling 21
                -- (scripts/cache/bridge_games/RULINGS_LOG.md), so the hidden choice here is a face-down bid instead
                "[OPP] setup_bid -> bid " .. secret .. " {card_name=?} (act=x)",
                "[OPP] mulligan -> keep (act=nil)",
                "Reaction prompts are OFF for your seat: you could have played " .. secret .. ".",
            },
            log_seat = { "player1", "player1", "player2" },
        })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        AB.seat_hooks = true -- the engine's own functions stay as they are in this spec
        local decode = Game.Intent.json_decode
        -- player2's requests never read player1's hand or deck (they raise on any read of a card)
        p1.hand = hidden({ table.unpack(hand1) }, "hand")
        p1.deck = hidden({ table.unpack(deck1) }, "deck")
        local vtext = AB.call('{"op":"view","seat":"player2"}')
        local dtext = AB.call('{"op":"decision","seat":"player2"}')
        local atext = AB.call('{"op":"answer","seat":"player2","id":1,"code":"1"}')
        local v = decode(vtext).view
        assert.is_table(v, vtext)
        assert.are.equal("player2", v.me.seat)
        assert.are.equal(#p2.hand, #v.me.hand)
        assert.are.equal(n1, v.opp.hand_size)
        local dec = decode(dtext)
        assert.are.equal("waiting", dec.status, dtext)
        assert.are.equal("opponent", dec.who)
        assert.truthy(tostring(decode(atext).error):find("opponent is deciding", 1, true), atext)
        for _, text in ipairs({ vtext, dtext, atext }) do
            assert.is_nil(text:find(secret, 1, true), "player2 is shown player1's card " .. secret)
        end
        -- player2's events: player1's public play, its hidden choice redacted; player2's own answer is not news to it
        local ev = table.concat(dec.events or {}, "\n")
        assert.truthy(ev:find("cast Healing Light", 1, true), ev)
        assert.truthy(ev:find("(a hidden choice)", 1, true), ev)
        assert.is_nil(ev:find("mulligan", 1, true), ev)
        -- the unit codes are each seat's own: player1's units are E to player2
        for _, u in ipairs(v.units) do
            assert.are.equal(u.mine and "M" or "E", u.id:sub(1, 1), Game.json(u))
        end
        -- a request without a seat, or for a seat nobody pilots, is refused (never read as C.me)
        assert.truthy(decode(AB.call('{"op":"view"}')).error)
        assert.truthy(decode(AB.call('{"op":"view","seat":"player3"}')).error)
        -- player1 (its own hand back): its decision, its codes, player2's line only
        p1.hand, p1.deck = hand1, deck1
        local mine = decode(AB.call('{"op":"decision","seat":"player1"}'))
        assert.are.equal("decision", mine.status)
        assert.are.equal("action_choose_action", mine.type)
        local ev1 = table.concat(mine.events or {}, "\n")
        assert.truthy(ev1:find("mulligan", 1, true), ev1)
        assert.is_nil(ev1:find("Healing Light", 1, true), ev1)
        local v1 = decode(AB.call('{"op":"view","seat":"player1"}')).view
        assert.are.equal("player1", v1.me.seat)
        for _, u in ipairs(v1.units) do
            assert.are.equal(u.mine and "M" or "E", u.id:sub(1, 1))
        end
    end)

    it("names a unit by its whole id: deployed_priest_1 never rewrites deployed_priest_11", function()
        State.units = {
            deployed_priest_11 = { owner = "player1", card_name = "Valcarist Priest", position = { 1, 1.1, 1 } },
            deployed_priest_1 = { owner = "player1", card_name = "Valcarist Priest", position = { 2, 1.1, 2 } },
        }
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", { me = "player1", log = {} })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        -- both orders of first sight, so the table walk cannot hide it
        local c11 = AB.code("deployed_priest_11")
        local c1 = AB.code("deployed_priest_1")
        assert.are_not.equal(c1, c11)
        assert.are.equal("activate " .. c11 .. " (Valcarist Priest)", AB.coded("activate deployed_priest_11"))
        assert.are.equal("activate " .. c1 .. " (Valcarist Priest)", AB.coded("activate deployed_priest_1"))
        assert.are.equal(
            c1 .. " (Valcarist Priest) and " .. c11 .. " (Valcarist Priest)",
            AB.coded("deployed_priest_1 and deployed_priest_11")
        )
    end)

    it("hides a spell no unit chain fits, walking its slots with the earlier answers", function()
        State.units = {
            a = { owner = "player1", card_name = "Valcarist Priest", position = { 1, 1.1, 1 }, health = 8 },
            b = { owner = "player1", card_name = "Valcarist Priest", position = { 2, 1.1, 2 }, health = 8 },
            e = { owner = "player2", card_name = "Cabra Mauler", position = { 3, 1.1, 3 }, health = 8 },
        }
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", { me = "player1", log = {} })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        local function def(thrower)
            return {
                target_slots = {
                    {
                        kind = "unit",
                        filter = "allies",
                        candidate_filter = function(uid)
                            return uid == "a"
                        end,
                    },
                    {
                        kind = "unit",
                        filter = "enemies",
                        candidate_filter = function(uid, answers)
                            return answers[1] == thrower and uid == "e"
                        end,
                    },
                    { kind = "item" },
                },
            }
        end
        assert.is_true(AB.spell_has_targets("player1", def("a")))
        -- only b could throw at e, and b is no slot-1 candidate: nothing fits
        assert.is_false(AB.spell_has_targets("player1", def("b")))
    end)

    it("offers every relic on display at a claim, each with its text", function()
        State.units = {
            a = { owner = "player1", card_name = "Valcarist Priest", position = { 1, 1.1, 1 }, health = 8 },
        }
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", {
            me = "player1",
            log = {},
            offered = function(_, list)
                return list
            end,
        })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        local item = {
            pk = "player1",
            decision = {
                type = "relic_claim",
                player_key = "player1",
                context = {
                    claimable = { { unit_id = "a", husk_id = "husk_1" } },
                    available_relics = { "Tempest Scepter", "Helm of Wrath" },
                    deck_has_cards = true,
                },
            },
        }
        local opts = AB.options(item)
        local by, n = {}, {}
        for _, o in ipairs(opts) do
            by[o.card or o.label] = o
            n[o.card or o.label] = (n[o.card or o.label] or 0) + 1
        end
        assert.are.equal(1, n["Tempest Scepter"], "one option per relic and unit")
        assert.are.equal(1, n["Helm of Wrath"], "one option per relic and unit")
        for _, relic in ipairs({ "Tempest Scepter", "Helm of Wrath" }) do
            assert.is_table(by[relic], "an option claims " .. relic)
            assert.truthy(by[relic].text and #by[relic].text > 10, relic .. " has its text")
        end
        assert.truthy(by["Tempest Scepter"].text:find("hits your own units too", 1, true))
    end)

    it("deploy points: each passes the door for the staged unit it places, and its label names that unit", function()
        Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 1,
            freeze = function()
                local x = State.pending_decision
                return x ~= nil
                    and x.type == "deploy_place"
                    and x.player_key == "player1"
                    and #((State.deploy_state.staged or {}).player1 or {}) >= 2
            end,
        })
        local d = State.pending_decision
        assert(d and d.type == "deploy_place", "precondition: player1 places with two or more units staged")
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", {
            me = "player1",
            log = {},
            offered = function(_, list)
                return list
            end,
        })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        local staged = State.deploy_state.staged.player1
        local item = { pk = "player1", decision = d }
        local opts = AB.options(item)
        local idxs, n, seen = {}, 0, {}
        for _, o in ipairs(opts) do
            if o.kind == "place" then
                n = n + 1
                local e = staged[o.send.staged_idx]
                assert.is_table(e, "the option names a staged entry")
                assert.truthy(o.label:find("place " .. e.card_name, 1, true), o.label .. " names " .. e.card_name)
                local r = Bridge.modelless_place_radius(e)
                assert.is_true(Bridge.validate_placement("player1", o.send.position, nil, e.card_name, r), o.label)
                local key = o.send.staged_idx .. ":" .. o.x .. "," .. o.z
                assert.is_nil(seen[key], "listed once")
                seen[key] = true
                idxs[o.send.staged_idx] = true
            end
        end
        assert.is_true(n >= 2)
        -- every staged unit has a point of its own
        for i = 1, #staged do
            assert.is_true(idxs[i] == true, "a point for staged unit " .. i .. " (" .. staged[i].card_name .. ")")
        end
        -- delivered: the unit the label names lands at the point (a point for the LAST staged unit)
        local pick = nil
        for _, o in ipairs(opts) do
            if o.kind == "place" and o.send.staged_idx == #staged then
                pick = o
            end
        end
        local before = {}
        for uid in pairs(State.units) do
            before[uid] = true
        end
        State.resolve_decision(pick.send)
        local landed = nil
        for uid, u in pairs(State.units) do
            if not before[uid] and u.owner == "player1" then
                landed = u
            end
        end
        assert.is_table(landed, "a unit was placed")
        assert.are.equal(pick.card, landed.card_name)
        assert.is_true(math.abs(landed.position[1] - pick.send.position[1]) < 0.01)
    end)

    it("says when a card's effect also hits the owner's units, and names a yes / no answer", function()
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", { me = "player1", log = {} })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        assert.truthy(AB.card_text("Tempest Scepter"):find("hits your own units too", 1, true))
        assert.is_nil(AB.card_text("Healing Light"):find("hits your own units too", 1, true))
        assert.are.equal("play", AB.generic_label({ label = "generic", value = { play = true } }))
        assert.are.equal("do not play", AB.generic_label({ label = "generic", value = { play = false } }))
    end)

    -- One source of truth (round 6, item 1): every attack threats and the view's dangers name is one AB.reach
    -- confirms (as if activated for a unit not active), and every one reach confirms for a unit that can act this
    -- round is named; every claim the husks name passes Endgame.can_claim_relic. Real positions from three seeds.
    for _, g in ipairs({
        { seed = 7, p1 = "sigrith", p2 = "thundersteps" },
        { seed = 11, p1 = "morrida", p2 = "vorendal" },
        -- S194: seed 23 on the old setup's board (OLD_SETUP): with the default setup (the target follows the pick)
        -- its round-2 menu had no attack to check
        { seed = 23, p1 = "auric", p2 = "griza", flags = OLD_SETUP },
    }) do
        it("threats, dangers and husks agree with reach and the claim check (seed " .. g.seed .. ")", function()
            Game.play_one({
                seed = g.seed,
                p1 = { seeker = g.p1, level = "hard" },
                p2 = { seeker = g.p2, level = "hard" },
                flags = g.flags,
                max_rounds = 4,
                freeze = function()
                    local x = State.pending_decision
                    return x ~= nil
                        and x.type == "action_choose_action"
                        and x.player_key == "player1"
                        and (State.round or 1) >= 2
                end,
            })
            assert(State.pending_decision, "precondition: player1's action menu in round 2+")
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player1",
                log = {},
                offered = function(_, list)
                    return list
                end,
            })
            local AB = dofile("scripts/agent_bridge/bridge.lua")
            -- every side close to 40, so the dangers list has entries to check
            State.players.player1.mastery = 35
            State.players.player2.mastery = 35
            for _, u in pairs(State.units) do
                if u.health then
                    u.health = math.min(u.health, 6)
                end
            end
            AB._threat_log = {}
            AB._rc = {}
            AB.threats(nil)
            local v = AB.view(nil, false)
            AB._rc = nil
            local log = AB._threat_log
            AB._threat_log = nil
            local function reach_of(a, t)
                for _, x in ipairs(AB.reach(a, true)) do
                    if x.id == AB.code(t) then
                        return x
                    end
                end
            end
            local act = State.current_activation
            local named = {}
            for _, e in ipairs(log) do
                local a = State.units[e.attacker]
                assert.is_false(
                    a.exhausted == true and not (act and act.unit_id == e.attacker),
                    "an exhausted unit is never named: " .. AB.code(e.attacker)
                )
                local x = reach_of(e.attacker, e.target)
                assert(x, "reach lists " .. AB.code(e.target) .. " for " .. AB.code(e.attacker))
                local ok = (e.via == "now" and x.now ~= nil)
                    -- (round 8, H3) a free move and then a charge is a charge threat: reach names it in charge_dash
                    or (e.via == "charge" and (x.charge == true or x.charge_dash ~= nil))
                    or (e.via == "move" and x.after_move ~= nil)
                assert.is_true(
                    ok,
                    AB.code(e.attacker) .. " " .. e.via .. " on " .. AB.code(e.target) .. ": " .. Game.json(x)
                )
                named[e.attacker .. ">" .. e.target] = true
            end
            -- completeness: every attack reach confirms for a unit that can act this round is in threats
            local n = 0
            for aid, a in pairs(State.units) do
                if a.position and (a.health or 1) > 0 and not (a.exhausted and not (act and act.unit_id == aid)) then
                    local ap = (act and act.unit_id == aid) and (act.ap_remaining or act.ap or 0) or 2
                    for _, x in ipairs(ap >= 1 and AB.reach(aid, true) or {}) do
                        local tid = AB.uid_of(x.id)
                        if x.now or x.charge or x.after_move then
                            n = n + 1
                            assert.is_true(
                                named[aid .. ">" .. tid] == true,
                                AB.code(aid) .. " can attack " .. x.id .. " by reach but threats leaves it out"
                            )
                        end
                    end
                end
            end
            assert.is_true(#log >= 1 and n >= 1, "precondition: an attack to check (" .. #log .. ", " .. n .. ")")
            -- an attacker that is exhausted (not the active unit) attacks no more this round
            local gone = nil
            for _, e in ipairs(log) do
                if not gone and not (act and act.unit_id == e.attacker) then
                    gone = e.attacker
                end
            end
            if gone then
                State.units[gone].exhausted = true
                AB._threat_log = {}
                AB._rc = {}
                AB.threats(nil)
                AB._rc = nil
                for _, e in ipairs(AB._threat_log) do
                    assert.are_not.equal(gone, e.attacker, "an exhausted unit is never named")
                end
                AB._threat_log = nil
                State.units[gone].exhausted = false
            end
            for _, dg in ipairs(v.dangers or {}) do
                assert.is_true(dg.until_end_phase == true)
                for _, code in ipairs(dg.by) do
                    local x = reach_of(AB.uid_of(code), AB.uid_of(dg.unit))
                    assert.truthy(x and (x.now or x.charge or x.after_move), code .. " on " .. dg.unit)
                end
            end
            for _, h in ipairs(v.husks or {}) do
                for _, code in ipairs(h.mine or {}) do
                    assert.is_true(Endgame.can_claim_relic(AB.uid_of(code), h.id).valid, code .. " claims " .. h.id)
                end
                for _, code in ipairs(h.theirs or {}) do
                    assert.is_true(Endgame.can_claim_relic(AB.uid_of(code), h.id).valid, code .. " claims " .. h.id)
                end
                for _, s in ipairs((h.deny_mine or {})) do
                    local who, target = s:match("^(E%d+) %(charge on (M%d+)%)")
                    if who then
                        local x = reach_of(AB.uid_of(who), AB.uid_of(target))
                        assert.is_true(x and x.charge == true, s)
                    end
                end
            end
        end)
    end

    describe("round 4", function()
        local AB, d
        -- S177: the board these cases were written against is the seed-7 game WITHOUT the S177 play keys (the
        -- opening and the deploy rules move the units; "an open line for the buffed unit" and the dry point beside
        -- Hazardous are properties of that board, not of the bridge).
        local S177_OFF = {}
        for _, k in ipairs(Bot.S177_KEYS or {}) do
            S177_OFF[k] = true
        end
        -- S185 (amended on purpose): the same board -- the game is PLAYED on the old engine's chords across
        -- Hazardous terrain (the harness key "s185_route"), then every case below runs on the routing engine
        S177_OFF.s185_route = true
        -- S186 (amended): the S186 play keys off too -- they move the units of this seed-7 game as well, and the
        -- "dry point beside Hazardous" below is a property of the board the cases were written against
        for _, k in ipairs(Bot.S186_KEYS or {}) do
            S177_OFF[k] = true
        end
        -- S187 (amended): and the S187 play keys
        for _, k in ipairs(Bot.S187_KEYS or {}) do
            S177_OFF[k] = true
        end
        before_each(function()
            Game.play_one({
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard", off = S177_OFF },
                p2 = { seeker = "thundersteps", level = "hard", off = S177_OFF },
                flags = OLD_SETUP,
                max_rounds = 4,
                freeze = function()
                    local x = State.pending_decision
                    return x ~= nil
                        and x.type == "action_choose_action"
                        and x.player_key == "player1"
                        and (State.round or 1) >= 2
                end,
            })
            assert.is_nil(Movement.HAZARD_ROUTE_SEATS, "S185: the harness ends the old-engine switch with the game")
            assert.is_nil(Bot.seat_flags, "S192: the harness ends the seat flags with the game")
            d = State.pending_decision
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player1",
                log = {},
                offered = function(_, list)
                    return list
                end,
            })
            AB = dofile("scripts/agent_bridge/bridge.lua")
        end)

        local function pair()
            local mine, theirs
            local ids = {}
            for uid in pairs(State.units) do
                ids[#ids + 1] = uid
            end
            table.sort(ids)
            for _, uid in ipairs(ids) do
                local u = State.units[uid]
                if u.position and (u.health or 1) > 0 then
                    if u.owner == "player1" then
                        mine = mine or uid
                    else
                        theirs = theirs or uid
                    end
                end
            end
            return mine, theirs
        end

        it("odds quotes the bot's own attack model for the same attack", function()
            assert(d and d.type == "action_choose_action", "precondition: player1's action menu in round 2+")
            local a, t = pair()
            local res = AB.odds(a, t)
            assert.is_string(res.text)
            local kind = res.text:match("%((%a+),")
            Bot.eval_reset()
            local pr = Bot.attack_profile(a, t, kind)
            assert.is_table(pr)
            -- round 9: one attack's own numbers, said as what they count ("this one attack")
            local want = string.format("kills %d%%", math.floor(pr.p_kill * 100 + 0.5))
            assert.truthy(res.text:find(want, 1, true), res.text .. " | wanted " .. want)
            assert.truthy(res.text:find(string.format("this one attack: mean dmg %.1f", pr.e_dealt), 1, true), res.text)
            assert.truthy(res.text:find("acc " .. tostring(pr.acc) .. " vs def " .. tostring(pr.def), 1, true))
        end)

        it("husks says who claims now by the engine's own claim check", function()
            local res = AB.husk_race()
            for hid in pairs(State.husks or {}) do
                local who = {}
                for uid, u in pairs(State.units) do
                    local c = Endgame.can_claim_relic(uid, hid)
                    if c.valid and u.owner == "player1" then
                        who[#who + 1] = AB.code(uid)
                    end
                end
                local line = res.text:match(hid .. "@[^\n]*")
                assert.is_string(line)
                local now = line:match("end%-phase claims as things stand you ([^/]*)/") -- amended S181 fix round T-E
                if #who == 0 then
                    assert.are.equal("- ", now)
                else
                    for _, c in ipairs(who) do
                        assert.truthy(now:find(c, 1, true))
                    end
                end
            end
        end)

        it("the husk rim is rim to rim: the husk's own base is taken off", function()
            local hid, h = next(State.husks)
            local v = AB.view(nil, false)
            -- the nearest own unit's rim to rim distance, computed here from the engine's own radii
            local want = nil
            for uid, u in pairs(State.units) do
                if u.owner == "player1" and u.position and (u.health or 1) > 0 then
                    local dd = Movement.to_inches(
                        math.sqrt((u.position[1] - h.position[1]) ^ 2 + (u.position[3] - h.position[3]) ^ 2)
                    ) - Movement.base_radius_of(uid) - Endgame.husk_radius(h)
                    want = (want == nil or dd < want) and dd or want
                end
            end
            local got = nil
            for _, x in ipairs(v.husks) do
                if x.id == hid then
                    got = x.mine_rim
                end
            end
            assert.is_number(got)
            assert.is_true(math.abs(got - want) < 0.06, "nearest own rim " .. got .. " vs " .. want)
        end)

        it("a unit whose defeat alone gives the enemy the points it needs is in the race's facts", function()
            local mine, theirs = pair()
            local u = State.units[mine]
            -- the enemy unit next to it, the enemy one defeat from 40, the unit low
            local e = State.units[theirs]
            e.position = { u.position[1] + Movement.to_tts(1.8), u.position[2], u.position[3] }
            u.health = 1
            local worth = Combat.defeat_mastery(u.card_name)
            State.players.player2.mastery = 40 - worth
            local v = AB.view(nil, false)
            assert.are.equal(worth, v.race.opp.need)
            local hit = nil
            for _, x in ipairs(v.race.opp.defeats or {}) do
                if x.target == AB.code(mine) then
                    hit = x
                end
            end
            assert.is_table(hit, Game.json(v.race))
            assert.are.equal(worth, hit.worth)
            -- worth only: no chance, no expected value anywhere in the race (review6: cut, not patched)
            assert.is_nil(Game.json(v.race):find("expected", 1, true), Game.json(v.race))
            assert.is_nil(hit.p)
            assert.is_nil(v.dangers)
        end)

        it("lists every legal answer of a prompt the bot trims to its own choice", function()
            local mine, theirs = pair()
            local function opts(ty, ctx)
                return AB.full_options({
                    pk = "player1",
                    decision = { type = ty, player_key = "player1", context = ctx },
                })
            end
            local ab = opts("damage_absorb", { source_label = "Protection Lv 2", target_id = mine, damage = 3 })
            assert.are.equal(2, #ab)
            assert.are.same({ absorb = true }, ab[1].send)
            local kb = opts("knockback_decision", { max_inches = 3, target_id = theirs })
            -- amended S166 (round 16, review13b F17 / D11): "no push" listed last, the distances first
            assert.are.equal(4, #kb)
            assert.are.same({ distance = 3 }, kb[3].send)
            assert.are.same({ distance = 0 }, kb[4].send)
            local n = 0
            local seen = {}
            for _, c in ipairs(State.players.player1.hand) do
                if not seen[c] then
                    seen[c], n = true, n + 1
                end
            end
            local bids = opts("initiative_bid_challenger", {})
            assert.are.equal(n + 1, #bids)
            assert.are.equal("pass", bids[#bids].send)
            local mul = opts("mulligan", {})
            assert.are.equal(2, #mul)
            local sw = opts("swift_reaction", { available_swifts = { "Shield of Andravos" } })
            assert.are.same({ card_name = "Shield of Andravos" }, sw[1].send)
            assert.are.equal("decline", sw[2].send)
        end)

        -- ------------------------------------------------------------------ round 5
        local function inch(u, p)
            return Movement.to_inches(math.sqrt((u.position[1] - p[1]) ^ 2 + (u.position[3] - p[3]) ^ 2))
        end

        ---Put enemy `eid` `rim` inches (rim to rim) from husk `h` on a line where two straight moves of `step` inches
        ---each are legal by the engine's own move check (the precondition is independent of the bridge). nil if no
        ---such line.
        local function park_near_husk(eid, h, rim, step)
            local e = State.units[eid]
            local hr = Endgame.husk_radius(h)
            local er = Movement.base_radius_of(eid)
            local home = e.position
            for k = 0, 23 do
                local a = 2 * math.pi * k / 24
                local cdist = rim + er + hr
                local p = {
                    h.position[1] + math.cos(a) * Movement.to_tts(cdist),
                    home[2] or 1.1,
                    h.position[3] + math.sin(a) * Movement.to_tts(cdist),
                }
                local b = Config.BATTLEFIELD_BOUNDS
                if p[1] > b.min_x + 1 and p[1] < b.max_x - 1 and p[3] > b.min_z + 1 and p[3] < b.max_z - 1 then
                    e.position = p
                    local ok = true
                    local cur = p
                    -- two moves toward the husk, ending 0.5" (rim) from it
                    local legs = { step, math.max(0, rim - 0.5 - step) }
                    for _, leg in ipairs(legs) do
                        if leg > 0.01 then
                            local q = {
                                cur[1] - math.cos(a) * Movement.to_tts(leg),
                                cur[2],
                                cur[3] - math.sin(a) * Movement.to_tts(leg),
                            }
                            local v = Movement.validate_move(eid, q)
                            ok = ok and v.valid
                            e.position = q
                            cur = q
                        end
                    end
                    e.position = p
                    if ok then
                        return p
                    end
                end
            end
            e.position = home
            return nil
        end

        ---The first enemy (by id) that is no Clumsy unit and a husk (by id) with an open line at `rimf` x its speed.
        local function park_any(rimf, stepf)
            local ens, hs = {}, {}
            for id, u in pairs(State.units) do
                if
                    u.owner == "player2"
                    and u.position
                    and (u.health or 1) > 0
                    and not EffectRegistry.has_skill(id, "Clumsy")
                then
                    ens[#ens + 1] = id
                end
            end
            for hid in pairs(State.husks) do
                hs[#hs + 1] = hid
            end
            table.sort(ens)
            table.sort(hs)
            for _, eid in ipairs(ens) do
                for _, hid in ipairs(hs) do
                    local e = State.units[eid]
                    e.exhausted, e.attachments = false, {}
                    local spd = Combat.effective_stat(eid, "spd")
                    if park_near_husk(eid, State.husks[hid], rimf * spd, stepf * spd) then
                        return eid, hid, State.husks[hid], spd
                    end
                end
            end
        end

        local function husk_entry(v, hid)
            for _, x in ipairs(v.husks) do
                if x.id == hid then
                    return x
                end
            end
        end

        local function has(list, code)
            for _, c in ipairs(list or {}) do
                if c == code or tostring(c):find("^" .. code .. " ") then
                    return true
                end
            end
            return false
        end

        it(
            "husks: two moves this round at the unit's effective speed; never a carrier; never an exhausted unit",
            function()
                -- b10: 1.6 x speed away -- one move falls short, two reach claim range
                local theirs, hid, h, spd = park_any(1.6, 0.95)
                assert(theirs, "precondition: an open line to a husk")
                local e = State.units[theirs]
                local code = AB.code(theirs)
                local x = husk_entry(AB.view(nil, false), hid)
                assert.is_true(has(x.could, code), "two moves reach the husk: " .. Game.json(x))
                assert.truthy(AB.husk_race().text:match(hid .. "@[^\n]*this round[^|]*" .. code))
                -- exhausted: no move left this round
                e.exhausted = true
                assert.is_false(has(husk_entry(AB.view(nil, false), hid).could, code))
                e.exhausted = false
                -- a relic carrier can never claim, however near
                e.attachments = { "Tempest Scepter" }
                x = husk_entry(AB.view(nil, false), hid)
                assert.is_false(has(x.could, code))
                assert.is_false(has(x.theirs, code))
                assert.truthy(
                    AB.husk_race().text:find("can never claim: " .. code .. " (unit already has a relic)", 1, true)
                )
                e.attachments = {}
                -- a Clumsy unit can never claim either (Endgame.can_claim_relic step 7)
                local real_has = EffectRegistry.has_skill
                EffectRegistry.has_skill = function(id, name, ...)
                    if id == theirs and name == "Clumsy" then
                        return 1
                    end
                    return real_has(id, name, ...)
                end
                local okc, xc = pcall(function()
                    return husk_entry(AB.view(nil, false), hid)
                end)
                local okr, race = pcall(AB.husk_race)
                EffectRegistry.has_skill = real_has
                assert.is_true(okc and okr, tostring(xc) .. tostring(race))
                assert.is_false(has(xc.could, code))
                assert.truthy(race.text:find("can never claim: " .. code .. " (unit has Clumsy)", 1, true), race.text)
                -- the speed is the engine's effective one: under a +3 SPD buff it reaches from twice the printed speed
                -- + 2 (the open line checked under the buff), and without it not
                local real = Combat.effective_stat
                Combat.effective_stat = function(uid, name, ...)
                    local v = real(uid, name, ...)
                    if uid == theirs and name == "spd" then
                        return v + 3
                    end
                    return v
                end
                local okb, pb = pcall(park_near_husk, theirs, h, 2 * spd + 2, (spd + 3) * 0.95)
                local ok, xb = pcall(function()
                    return husk_entry(AB.view(nil, false), hid)
                end)
                Combat.effective_stat = real
                assert(okb and pb, "precondition: an open line for the buffed unit")
                assert.is_true(ok, tostring(xb))
                assert.is_true(has(xb.could, code), "a +3 SPD buff reaches: " .. Game.json(xb))
                assert.is_false(has(husk_entry(AB.view(nil, false), hid).could, code), "no buff: out of reach")
            end
        )

        it("husks: a public granted move is a separate COULD; a card in the enemy's hand is never read", function()
            local theirs, hid = park_any(0.7, 0.5)
            assert(theirs, "precondition: an open line to a husk")
            local e = State.units[theirs]
            e.exhausted = true
            local code = AB.code(theirs)
            local opp = State.players.player2
            opp.discard = {}
            -- in the hand only (hidden): nothing
            local x = husk_entry(AB.view(nil, false), hid)
            assert.is_false(has(x.could, code))
            for _, s in ipairs(x.could_with or {}) do
                assert.is_nil(s:find("Adrenaline Rush", 1, true))
            end
            -- played before (its discard is face up): a public possibility, marked apart from `could`
            opp.discard = { "Adrenaline Rush" }
            x = husk_entry(AB.view(nil, false), hid)
            assert.is_false(has(x.could, code))
            local hit = false
            for _, s in ipairs(x.could_with or {}) do
                hit = hit or (s:find(code, 1, true) and s:find("Adrenaline Rush", 1, true)) ~= nil
            end
            assert.is_true(hit, Game.json(x))
            assert.truthy(AB.husk_race().text:find("COULD with a public effect: " .. code, 1, true))
        end)

        it("reach: a charge the menu offers is named, never 'out of range' alone", function()
            local act = State.current_activation
            local uid = act.unit_id
            local u = State.units[uid]
            local okr, r = pcall(Bot._PP.reach, uid)
            assert(okr and r.can_melee and (r.melee_charge or 0) > (r.melee_walk or 0) + 1.5, "precondition: a charger")
            local _, theirs = pair()
            local e = State.units[theirs]
            local want = ((r.melee_walk or 0) + r.melee_charge) / 2
            local placed = false
            for k = 0, 23 do
                local a = 2 * math.pi * k / 24
                local cd = want + Movement.base_radius_of(uid) + Movement.base_radius_of(theirs)
                e.position = {
                    u.position[1] + math.cos(a) * Movement.to_tts(cd),
                    u.position[2],
                    u.position[3] + math.sin(a) * Movement.to_tts(cd),
                }
                if Movement.charge_door_landing(uid, theirs) then
                    placed = true
                    break
                end
            end
            assert(placed, "precondition: a chargeable spot beyond a move and an attack")
            Engagement.update()
            local x = nil
            for _, y in ipairs(AB.reach(uid, false)) do
                if y.id == AB.code(theirs) then
                    x = y
                end
            end
            assert.is_true(x.charge == true, Game.json(x))
            assert.truthy(x.why and x.why:find("a charge reaches it", 1, true), tostring(x.why))
            -- as if activated (another unit): the same charge door
            local mine
            for id, v in pairs(State.units) do
                if v.owner == "player1" and id ~= uid and v.position and (v.health or 1) > 0 then
                    mine = id
                end
            end
            -- the same unit asked as if activated (another unit is active): the charge door from where it stands
            local act_uid = State.current_activation.unit_id
            State.current_activation.unit_id = "nobody"
            local okn, rn = pcall(AB.reach, uid, false)
            State.current_activation.unit_id = act_uid
            assert.is_true(okn, tostring(rn))
            local xn = nil
            for _, y in ipairs(rn) do
                if y.id == AB.code(theirs) then
                    xn = y
                end
            end
            assert.is_true(xn.charge == true, Game.json(xn))
            if mine then
                for _, y in ipairs(AB.reach(mine, false)) do
                    local eid = AB.uid_of(y.id)
                    local can = Movement.charge_door_landing(mine, eid) ~= nil
                    if y.charge_flank then
                        -- not straight in: a flank landing the drop door itself accepts (AB.charge_landing)
                        assert.is_false(can, y.id)
                        local dest = AB.charge_landing(mine, eid)
                        assert.is_true(Phases._charge_landing(mine, eid, dest).valid, y.id .. " " .. Game.json(y))
                    else
                        assert.are.equal(can, y.charge == true, y.id .. " " .. Game.json(y))
                    end
                end
            end
        end)

        it("move toward: the dense search's best legal point, dry before Hazardous", function()
            local uid = State.current_activation.unit_id
            local u = State.units[uid]
            local spd = Combat.effective_stat(uid, "spd")
            local goal = { -u.position[1], u.position[3] > 0 and -12 or 12 }
            local res = AB.toward(uid, goal[1], goal[2], nil, 0)
            assert.is_number(res.x, Game.json(res))
            assert.is_true(Movement.validate_move(uid, { res.x, u.position[2], res.z }).valid)
            -- the reference: every point of a 0.25" grid over the reach disk, by the engine's move check; toward
            -- each of eight goals 1.5 x speed away (several behind units or terrain) and toward each husk
            local ox, oz = u.position[1], u.position[3]
            local grid = {}
            for gx = -spd, spd, 0.25 do
                for gz = -spd, spd, 0.25 do
                    if gx * gx + gz * gz <= spd * spd then
                        local p = { ox + Movement.to_tts(gx), u.position[2], oz + Movement.to_tts(gz) }
                        local v = Movement.validate_move(uid, p)
                        if v.valid and AB.hazard_of(uid, p, v.path) <= 0 then
                            grid[#grid + 1] = p
                        end
                    end
                end
            end
            local function ref(gx, gz, stop)
                local best, at = math.huge, nil
                for _, p in ipairs(grid) do
                    local dd = math.abs(inch({ position = p }, { gx, 0, gz }) - stop)
                    if dd < best then
                        best, at = dd, p
                    end
                end
                return best, at
            end
            -- S185 (amended on purpose): since S185 the engine walks round Hazardous terrain, so the reference grid
            -- holds dry points that used to be wet -- some nearer the goal in a STRAIGHT line but farther by PATH
            -- (behind the seat's own units). AB.toward ranks by path, so a point the straight measure beats must be
            -- at least as near by path as the reference's point (AB.route from there).
            local function ref_path_left(p, gx, gz, stop)
                local u0 = State.units[uid]
                local old = u0.position
                u0.position = { p[1], old[2], p[3] }
                local okr, r2 = pcall(AB.route, uid, gx, gz, stop)
                u0.position = old
                return (okr and r2) and r2.len or math.huge
            end
            local goals = { { goal[1], goal[2], 0 } }
            for k = 0, 7 do
                local a = 2 * math.pi * k / 8
                goals[#goals + 1] = {
                    ox + math.cos(a) * Movement.to_tts(1.5 * spd),
                    oz + math.sin(a) * Movement.to_tts(1.5 * spd),
                    0,
                }
            end
            local hids = {}
            for hid in pairs(State.husks) do
                hids[#hids + 1] = hid
            end
            table.sort(hids)
            for _, hid in ipairs(hids) do
                local h = State.husks[hid]
                -- claim range is 1" rim: stop 0.6" rim short of the husk's base (a husk is an obstacle)
                goals[#goals + 1] =
                    { h.position[1], h.position[3], Movement.base_radius_of(uid) + Endgame.husk_radius(h) + 0.6, hid }
            end
            for _, g in ipairs(goals) do
                local t = AB.toward(uid, g[1], g[2], nil, g[4] and AB.goal_stop(uid, g[4]) or g[3])
                if t.x then
                    local r, rat = ref(g[1], g[2], g[3])
                    local left = math.abs(inch({ position = { t.x, 0, t.z } }, { g[1], 0, g[2] }) - g[3])
                    local by_path = left > r + 0.2 and rat and ref_path_left(rat, g[1], g[2], g[3]) or nil
                    assert.is_true(
                        left <= r + 0.2 or (by_path ~= nil and (t.left or math.huge) <= by_path + 0.2),
                        Game.json(g)
                            .. " toward "
                            .. Game.json(t)
                            .. " vs the reference "
                            .. r
                            .. " (by path "
                            .. tostring(by_path)
                            .. ")"
                    )
                    if g[4] and r <= 0.1 then
                        -- a husk goal ends in claim range, not on the husk
                        local h = State.husks[g[4]]
                        local rimd = inch({ position = { t.x, 0, t.z } }, h.position)
                            - Movement.base_radius_of(uid)
                            - Endgame.husk_radius(h)
                        assert.is_true(rimd > 0 and rimd <= 1.0, g[4] .. " rim " .. rimd)
                    end
                end
            end
            -- Hazardous on the far side of the unit's own x: a dry point is chosen, the wet one only offered
            local real = Bot.hazard_cost
            Bot.hazard_cost = function(_, _, _, dest)
                return (dest and (dest[1] - ox) * (goal[1] - ox) > 0 and math.abs(dest[1] - ox) > Movement.to_tts(1))
                        and 4
                    or 0
            end
            local ok, wet = pcall(AB.toward, uid, goal[1], goal[2], nil, 0)
            Bot.hazard_cost = real
            assert.is_true(ok, tostring(wet))
            assert.is_nil(wet.hazard, Game.json(wet))
            -- the unstubbed answer stood in the (now) wet half: it is offered as hazard_alt unless the dry one is as
            -- near
            if (res.x - ox) * (goal[1] - ox) > 0 and math.abs(res.x - ox) > Movement.to_tts(1) then
                assert.is_true(wet.hazard_alt ~= nil or wet.left <= res.left + 0.75, Game.json(wet))
            end
        end)

        it(
            "granted actions: every attack, legal moves by the grant's own check, skills, and why part is missing",
            function()
                local uid = State.current_activation.unit_id
                local _, theirs = pair()
                local function g(ctx)
                    local dd = { type = "action_granted_ap_choose", player_key = "player1", context = ctx }
                    return AB.full_options({ pk = "player1", decision = dd }), dd
                end
                local list, dd = g({ unit_id = uid, ap_budget = 2, targets = {}, available_skills = {} })
                local moves = 0
                for _, o in ipairs(list) do
                    if o.kind == "move" then
                        moves = moves + 1
                        local dest = o.send.destination
                        assert.is_true(Movement.validate_move(uid, dest, Movement.grant_move_opts(uid, nil)).valid)
                    end
                end
                assert.is_true(moves >= 1, Game.json(list))
                assert.are.equal("end_granted", list[#list].send)
                assert.is_nil(AB.cur.forced)
                local info = AB.prompt_info({ pk = "player1", kind = "decision", decision = dd }, dd, dd.context, list)
                assert.truthy(info:find("no attack offered", 1, true), info)
                -- S151 (amended on purpose): the grant line says which grants may charge or shift, not "no charge"
                assert.truthy(info:find("may charge or shift", 1, true), info)
                assert.is_nil(info:find("also takes", 1, true), info)
                for _, o in ipairs(list) do
                    assert.is_true(
                        o.kind ~= "charge" and o.kind ~= "shift",
                        "nothing offered without the engine's offer"
                    )
                end
                -- S151: the engine's charge_targets and can_shift become a charge option per target (the engine
                -- landing in the send) and one shift option that takes a value
                local tp = State.units[theirs].position
                local land = { tp[1] or tp.x, 1.1, (tp[3] or tp.z) - 1.6 }
                local cl, cdd = g({
                    unit_id = uid,
                    ap_budget = 2,
                    targets = {},
                    available_skills = {},
                    charge_targets = { { target_id = theirs, dest = land } },
                    can_shift = true,
                })
                local ch, sh = nil, nil
                for _, o in ipairs(cl) do
                    if o.kind == "charge" then
                        ch = o
                    elseif o.kind == "shift" then
                        sh = o
                    end
                end
                assert.is_table(ch, Game.json(cl))
                assert.are.equal("charge", ch.send.action)
                assert.are.equal(theirs, ch.send.target_id)
                assert.are.equal(AB.code(theirs), ch.target)
                assert.truthy(ch.label:find("landing at", 1, true), ch.label)
                assert.is_table(sh, Game.json(cl))
                assert.is_nil(sh.send, "the shift takes a value")
                assert.are.equal("shift", sh.value.action)
                local cinfo =
                    AB.prompt_info({ pk = "player1", kind = "decision", decision = cdd }, cdd, cdd.context, cl)
                assert.truthy(cinfo:find("also takes a charge", 1, true), cinfo)
                assert.truthy(cinfo:find("a shift", 1, true), cinfo)
                -- S151 review U1: a one-action grant says so; a balance (Entrap the Mind) says it spends across
                assert.truthy(cinfo:find("ONE action costing up to 2 AP; the grant ends after it", 1, true), cinfo)
                local _, edd =
                    g({ unit_id = uid, ap_budget = 2, ap_balance = true, targets = {}, available_skills = {} })
                local einfo = AB.prompt_info(
                    { pk = "player1", kind = "decision", decision = edd },
                    edd,
                    edd.context,
                    {}
                )
                assert.truthy(einfo:find("2 AP to spend across actions, as if its own activation", 1, true), einfo)
                -- S151 review U4 (d): the granted charge pick is the active pick's list. S165 (amended, round 15b item
                -- 1): both list only the candidates the charge's own landing check accepts (Phases._charge_landing);
                -- on this board the target is out of charge range (Movement.validate_charge refuses it), so the pick
                -- the old example pinned was a dead row the engine refuses every time. The listed case is
                -- spec/s165_round15b_view_spec.lua example 1.
                assert.is_false(Phases._charge_landing(uid, theirs, land).valid)
                local pick = AB.full_options({
                    pk = "player1",
                    decision = {
                        type = "action_granted_charge_pick",
                        player_key = "player1",
                        context = { unit_id = uid, candidates = { theirs }, destination = land },
                    },
                })
                assert.are.equal(1, #pick, Game.json(pick))
                assert.are.equal("cancel", pick[#pick].send)
                list = g({
                    unit_id = uid,
                    ap_budget = 1,
                    targets = { { unit_id = theirs, attack_type = "ranged" } },
                    available_skills = { { skill_name = "Heal" } },
                })
                assert.are.same({ target_id = theirs, attack_type = "ranged" }, list[1].send)
                local sk = false
                for _, o in ipairs(list) do
                    sk = sk or (o.kind == "skill" and o.send.skill_name == "Heal")
                end
                assert.is_true(sk)
            end
        )

        it("slot, position and pick prompts list every answer the engine takes", function()
            local mine, theirs = pair()
            local function full(ty, ctx)
                return AB.full_options({
                    pk = "player1",
                    decision = { type = ty, player_key = "player1", context = ctx },
                })
            end
            local nums = {}
            for k = 1, 10 do
                nums[k] = { label = tostring(k), value = k }
            end
            local am = full("action_select_spell_slot_number", { card_name = "Somber Surrender", options = nums })
            assert.are.equal(11, #am)
            assert.are.same({ card_name = 7 }, am[7].send)
            assert.are.equal("decline", am[11].send)
            -- an Everkeep trade: every relic on display, and what the trade costs (owner ruling: no mastery)
            local ek =
                full("everkeep_reliquary", { relic_name = "Everkeep Reliquary", available_relics = { "Veilpiercer" } })
            assert.are.same({ relic_name = "Veilpiercer" }, ek[1].send)
            assert.truthy(ek[1].label:find("gives no mastery", 1, true), ek[1].label)
            assert.truthy(ek[1].label:find("+2 Accuracy / +2 Defense", 1, true), ek[1].label)
            assert.are.equal("pass", ek[2].send)
            -- a position slot: points the prompt's own check accepts
            local anchor = State.units[mine].position
            local pos = full("action_select_spell_slot_position", {
                card_name = "Rush of Salvation",
                unit_id = mine,
                check = function(dest)
                    return Movement.to_inches(math.sqrt((dest[1] - anchor[1]) ^ 2 + (dest[3] - anchor[3]) ^ 2)) < 3
                end,
            })
            local pts = 0
            for _, o in ipairs(pos) do
                if o.kind == "point" then
                    pts = pts + 1
                    local dd = o.send.destination
                    assert.is_true(Movement.to_inches(math.sqrt((dd[1] - anchor[1]) ^ 2 + (dd[3] - anchor[3]) ^ 2)) < 3)
                end
            end
            assert.is_true(pts >= 2)
            -- a raw point of two numbers is read as [x, z]
            assert.are.same({ destination = { 1, 1.1, 2 } }, AB.clean_value({ destination = { 1, 2 } }))
            -- the bot's list holds one side of a yes / no, or none of the engine's matches: both are listed
            _G.C.offered = function(_, l)
                return l
            end
            local real = Bot.answers
            Bot.answers = function(it)
                return {
                    {
                        label = "generic",
                        value = (it.decision.type == "distract") and { distract = false } or "decline",
                    },
                }
            end
            local okd, dis = pcall(AB.options, {
                pk = "player1",
                decision = { type = "distract", player_key = "player1", context = { damage = 5, target_id = mine } },
            })
            local oke, eos = pcall(AB.options, {
                pk = "player1",
                decision = {
                    type = "echo_of_sarstan",
                    player_key = "player1",
                    context = { card_name = "Echo of Sarstan", matches = { "Somber Surrender" } },
                },
            })
            Bot.answers = real
            assert.is_true(okd and oke)
            local got = {}
            for _, o in ipairs(dis) do
                got[Game.json(o.send or o.label)] = true
            end
            assert.is_true(got[Game.json({ distract = true })] == true, Game.json(dis))
            local fetch = false
            for _, o in ipairs(eos) do
                fetch = fetch or (type(o.send) == "table" and o.send.card_name == "Somber Surrender")
            end
            assert.is_true(fetch, Game.json(eos))
            local _ = theirs
        end)

        it("traits, own units an area spell hits, the bid tie rule, a multi-target pick, noise left out", function()
            local mine = pair()
            local tr = AB.traits(mine)
            assert.is_true(#tr >= 1)
            local want = {}
            for uid, u in pairs(State.units) do
                if u.owner == "player1" and u.position and (u.health or 1) > 0 then
                    if not EffectRegistry.card_has_subtype(u.card_name, "Fallen") then
                        want[#want + 1] = AB.code(uid)
                    end
                end
            end
            table.sort(want)
            assert.are.same(want, AB.own_hits("player1", "Death's Call"))
            local function info(ty, ctx)
                local dd = { type = ty, player_key = "player1", context = ctx or {} }
                return AB.prompt_info({ pk = "player1", kind = "decision", decision = dd }, dd, dd.context, {}) or ""
            end
            assert.truthy(info("initiative_bid_challenger"):find("Tie -> the player without initiative wins", 1, true))
            assert.truthy(info("initiative_bid_challenger"):find("a tie goes to YOU", 1, true))
            assert.truthy(info("initiative_bid_holder"):find("a tie goes to the CHALLENGER", 1, true))
            assert.truthy(info("setup_bid"):find("roll a die", 1, true))
            assert.truthy(info("action_select_spell_target", { max_targets = 3 }):find("pick 1 to 3", 1, true))
            assert.truthy(
                info("deployment_zone_choice"):find("corner 1 at (15,15), the enemy then deploys at corner 4", 1, true)
            )
            _G.C.log = { "Carrier left play but no card GUID recorded — neither ...", "a real line" }
            AB.log_mark = 0
            assert.are.same({ "a real line" }, AB.events())
        end)

        it("odds: Onslaught's three attacks add up; threats: one line per attacker, never a combined chance", function()
            local mine, theirs = pair()
            -- round 17 (review14c L6): a multi-attack skill's kill figure is given only where it is legal: the pair
            -- stands 9.8" apart, so the attacker is put in contact first
            local mu0, tu0 = State.units[mine], State.units[theirs]
            local cd0 = Movement.base_radius_of(mine) + Movement.base_radius_of(theirs) + 0.2
            tu0.position = { mu0.position[1] + Movement.to_tts(cd0), mu0.position[2], mu0.position[3] }
            Engagement.update()
            AB._rc = {}
            local res = AB.odds(theirs, mine, "Onslaught")
            assert.truthy(res.text:find("(3 attacks", 1, true), res.text)
            Bot.eval_reset()
            local pk3 = Bot.attacks_p_kill(theirs, mine, "melee", 3, "Onslaught")
            assert.truthy(
                res.text:find(
                    "all 3 in turn %(a kill ends them%): mean dmg [%d%.]+, kills "
                        .. math.floor(pk3 * 100 + 0.5)
                        .. "%%"
                ),
                res.text
            )
            -- three enemies in contact, none of whose single attacks can kill: together they can
            local u = State.units[mine]
            u.health = 9
            local n = 0
            local placed = {}
            for eid, e in pairs(State.units) do
                if e.owner == "player2" and e.position and (e.health or 1) > 0 and n < 3 then
                    local a = 2 * math.pi * n / 3
                    local cd = Movement.base_radius_of(mine) + Movement.base_radius_of(eid) + 0.2
                    e.position = {
                        u.position[1] + math.cos(a) * Movement.to_tts(cd),
                        u.position[2],
                        u.position[3] + math.sin(a) * Movement.to_tts(cd),
                    }
                    e.exhausted = false
                    n = n + 1
                    placed[#placed + 1] = eid
                end
            end
            assert(n >= 2, "precondition: two enemies")
            Bot.eval_reset()
            local single = 0
            for _, eid in ipairs(placed) do
                local pr = Bot.attack_profile(eid, mine, "melee")
                single = math.max(single, pr and pr.p_kill or 0)
            end
            -- round 9 (review6 (d) 3): each attacker the reach check confirms has its own line with the odds of
            -- ONE attack; no "dies this round" ceiling and no bare "none"
            local text = AB.threats(mine).text
            assert.is_nil(text:find("dies this round", 1, true), text)
            assert.truthy(text:find("NOT COUNTED: spells in the enemy's hand", 1, true), text)
            AB._rc = {}
            for _, eid in ipairs(placed) do
                if AB.attack_plan(eid, mine) then
                    assert.truthy(text:find("\n    " .. AB.code(eid) .. " melee %(", 1), AB.code(eid) .. " | " .. text)
                end
            end
            local _ = single
        end)

        it("combos names the deck guide's combos for the unit's card", function()
            local lines = AB.deck_combos("Warfront Commander", "player1")
            assert.truthy(lines[1] and lines[1]:find("Battle Cry", 1, true), Game.json(lines))
        end)

        -- round 6 ------------------------------------------------------------------------------------------------

        local function own_ids(pk)
            local out = {}
            for uid, u in pairs(State.units) do
                if u.owner == pk and u.position and (u.health or 1) > 0 then
                    out[#out + 1] = uid
                end
            end
            table.sort(out)
            return out
        end

        local function far_away(pk, from)
            -- every unit of `pk` parked in the far corner from `from`, out of its reach
            local u = State.units[from]
            local cx = (u.position[1] > 0) and -13 or 13
            local cz = (u.position[3] > 0) and -13 or 13
            for i, uid in ipairs(own_ids(pk)) do
                State.units[uid].position = {
                    cx + (i % 4) * 1.6 * (cx > 0 and -1 or 1),
                    1.1,
                    cz + math.floor(i / 4) * 1.6 * (cz > 0 and -1 or 1),
                }
            end
            Engagement.update()
        end

        it("husks: an enemy that can charge my claimer can deny the claim; an exhausted one cannot", function()
            local hid, h = next(State.husks)
            local mine = own_ids("player1")[1]
            local m = State.units[mine]
            local hr = Endgame.husk_radius(h)
            far_away("player2", mine)
            -- my unit next to the husk, claiming
            local placed = false
            for k = 0, 23 do
                local a = 2 * math.pi * k / 24
                local cd = Movement.base_radius_of(mine) + hr + 0.4
                m.position = {
                    h.position[1] + math.cos(a) * Movement.to_tts(cd),
                    1.1,
                    h.position[3] + math.sin(a) * Movement.to_tts(cd),
                }
                Engagement.update()
                if Endgame.can_claim_relic(mine, hid).valid then
                    placed = true
                    break
                end
            end
            assert(placed, "precondition: my unit claims")
            -- an enemy that can charge it from beyond a move, not within 1" of the husk
            local charger
            for _, eid in ipairs(own_ids("player2")) do
                local r = Bot._PP.reach(eid)
                if not charger and r.can_melee and (r.melee_charge or 0) > (r.melee_walk or 0) + 1.5 then
                    charger = eid
                end
            end
            assert(charger, "precondition: an enemy charger")
            local e = State.units[charger]
            local r = Bot._PP.reach(charger)
            local ok = false
            for k = 0, 47 * 5 + 4 do
                local a = 2 * math.pi * (k % 48) / 48
                local f = 0.2 + 0.15 * math.floor(k / 48)
                local want = (r.melee_walk or 0) + 0.5 + f * (r.melee_charge - (r.melee_walk or 0) - 1)
                local cd = want + Movement.base_radius_of(mine) + Movement.base_radius_of(charger)
                e.position = {
                    m.position[1] + math.cos(a) * Movement.to_tts(cd),
                    1.1,
                    m.position[3] + math.sin(a) * Movement.to_tts(cd),
                }
                e.exhausted = false
                local b = Config.BATTLEFIELD_BOUNDS
                local inside = e.position[1] > b.min_x + 1
                    and e.position[1] < b.max_x - 1
                    and e.position[3] > b.min_z + 1
                    and e.position[3] < b.max_z - 1
                if inside and Movement.charge_door_landing(charger, mine) then
                    ok = true
                    break
                end
            end
            assert(ok, "precondition: a chargeable spot")
            Engagement.update()
            local want_s = AB.code(charger) .. " (charge on " .. AB.code(mine) .. ")"
            AB._rc = {}
            local dn = AB.husk_deny(hid, { mine })
            AB._rc = nil
            local hit = false
            for _, x in ipairs(dn) do
                hit = hit or x == want_s
            end
            assert.is_true(hit, Game.json(dn))
            assert.truthy(AB.husk_race().text:find("can deny your claim: [^|]*" .. AB.code(charger)), "race line")
            local hx = nil
            for _, x in ipairs(AB.view(nil, false).husks) do
                if x.id == hid then
                    hx = x
                end
            end
            assert.is_table(hx.deny_mine, Game.json(hx))
            e.exhausted = true
            for _, x in ipairs(AB.husk_deny(hid, { mine })) do
                assert.is_nil(x:find(AB.code(charger) .. " ", 1, true), "an exhausted unit denies nothing: " .. x)
            end
        end)

        it("every hand card at a Jinx discard; a card pick's own labels; no flip of an automatic pick", function()
            State.players.player1.hand = { "Healing Light", "Ward of Valcaris" }
            local o = AB.full_options({
                pk = "player1",
                decision = {
                    type = "jinx_discard",
                    player_key = "player1",
                    context = { hand = State.players.player1.hand, source_label = "Tragedy of Greed" },
                },
            })
            assert.are.equal(2, #o)
            assert.are.same({ card_name = "Healing Light" }, o[1].send)
            assert.are.same({ card_name = "Ward of Valcaris" }, o[2].send)
            local item = {
                pk = "player1",
                decision = {
                    type = "calderas_fist",
                    player_key = "player1",
                    context = {
                        options = {
                            { label = "Feral Gauntlets (+2 dmg)", name = "cf1" },
                            { label = "Feral Gauntlets (-2 dmg)", name = "cf2" },
                        },
                    },
                },
            }
            local real = Bot.answers
            Bot.answers = function()
                return {
                    { label = "first option", value = { card_name = "cf1" } },
                    { label = "generic", value = "decline" },
                }
            end
            local ok, opts = pcall(AB.options, item)
            Bot.answers = real
            assert.is_true(ok, tostring(opts))
            local labels = {}
            for _, x in ipairs(opts) do
                labels[#labels + 1] = x.label
            end
            local all = table.concat(labels, " | ")
            assert.truthy(all:find("(+2 dmg)", 1, true), all)
            assert.truthy(all:find("(-2 dmg)", 1, true), all)
            assert.is_nil(all:find("first option", 1, true), all)
            Bot.answers = function()
                return { { label = "generic", value = { auto = true } } }
            end
            item.decision.type = "demand_confession_discard"
            item.decision.context = {}
            ok, opts = pcall(AB.options, item)
            Bot.answers = real
            assert.is_true(ok, tostring(opts))
            for _, x in ipairs(opts) do
                assert.is_nil(tostring(x.label):find("do not auto", 1, true))
            end
            -- a unit pick says what it gives (Mind Harvest)
            local g = AB.pick_gain("Cabra Mauler", { card_name = "Mind Harvest" })
            assert.truthy(g:find("you gain " .. CARD_DB["Cabra Mauler"].echo_cost .. " echo", 1, true), g)
        end)

        it("Frenzied and Reload are in the unit's traits and on its activation option", function()
            local mine = own_ids("player1")[1]
            local real = EffectRegistry.has_skill
            EffectRegistry.has_skill = function(id, name, ...)
                if id == mine and (name == "Frenzied" or name == "Reload") then
                    return 1
                end
                return real(id, name, ...)
            end
            local okt, tr = pcall(AB.traits, mine)
            local okl, lab = pcall(function()
                local item = {
                    pk = "player1",
                    decision = { type = "action_select_unit", player_key = "player1", context = {} },
                }
                local ra = Bot.answers
                Bot.answers = function()
                    return { { label = "activate " .. mine, value = { unit_id = mine } } }
                end
                local o = AB.options(item)
                Bot.answers = ra
                return o[1].label
            end)
            EffectRegistry.has_skill = real
            assert.is_true(okt and okl, tostring(tr) .. tostring(lab))
            local t = table.concat(tr, "; ")
            assert.truthy(t:find("Frenzied (activates before", 1, true), t)
            assert.truthy(t:find("Reload (one ranged attack per activation)", 1, true), t)
            assert.truthy(lab:find("[Frenzied:", 1, true), lab)
        end)

        it("a cast whose payoff needs an attack warns when the active unit can attack nobody", function()
            local uid = State.current_activation.unit_id
            far_away("player2", uid)
            AB._rc = {}
            local w = AB.cast_warning(uid, "Writhing Pain")
            assert.truthy(w and w:find("can attack no enemy", 1, true), tostring(w))
            assert.truthy(AB.cast_warning(uid, "Rites of Might"))
            assert.is_nil(AB.cast_warning(uid, "Healing Light"))
            -- an enemy next to it that it can attack: no warning
            local u = State.units[uid]
            local eid = own_ids("player2")[1]
            State.units[eid].position = {
                u.position[1] + Movement.to_tts(Movement.base_radius_of(uid) + Movement.base_radius_of(eid) + 0.3),
                1.1,
                u.position[3],
            }
            Engagement.update()
            AB._rc = {}
            local can = AB.attack_plan(uid, eid)
            local w2 = AB.cast_warning(uid, "Writhing Pain")
            AB._rc = nil
            if can then
                assert.is_nil(w2)
            end
        end)

        it("a shooter's landing next to an enemy, and Hazardous damage, are warned", function()
            local uid = State.current_activation.unit_id
            local real = Combat.ranged_eligibility
            Combat.ranged_eligibility = function(id, ...)
                if id == uid then
                    return { valid = true, rng = 8 }
                end
                return real(id, ...)
            end
            local eid = own_ids("player2")[1]
            local e = State.units[eid]
            local cd = Movement.base_radius_of(uid) + Movement.base_radius_of(eid) + 0.4
            local dest = { e.position[1] + Movement.to_tts(cd), 1.1, e.position[3] }
            local okw, w = pcall(AB.landing_warning, uid, dest, nil, false)
            local realh = Bot.hazard_cost
            Bot.hazard_cost = function()
                return 3, 2
            end
            local okh, wh = pcall(AB.landing_warning, uid, dest, nil, true)
            Bot.hazard_cost = realh
            local eng = AB.engaged_at(uid, dest)
            Combat.ranged_eligibility = real
            assert.is_true(okw and okh, tostring(w) .. tostring(wh))
            local has_e = false
            for _, c in ipairs(eng) do
                has_e = has_e or c == AB.code(eid)
            end
            if has_e then
                assert.truthy(w and w:find("engaged with " .. AB.code(eid), 1, true), tostring(w))
            end
            assert.truthy(wh:find("the charge path crosses Hazardous 3", 1, true), wh)
            -- round 9: ending in Hazardous terrain is a STOP before the step (AB.move_stops), no longer a warning
            assert.is_nil(wh:find("next activation start", 1, true), wh)
            Bot.hazard_cost = function()
                return 3, 2
            end
            -- round 18 (review15d T1, review15b R2): a stop may be {text, kind}; AB.stop_texts reads the texts
            local okst, st = pcall(AB.move_stops, uid, dest, { kind = "charge", target = eid })
            Bot.hazard_cost = realh
            assert.is_true(okst, tostring(st))
            -- amended in round 13 (review10c W7): the stop names both of Bot.hazard_cost's parts, the damage on
            -- entering (after the move) and the one at the next activation start (it said the second only)
            assert.truthy(
                AB.stop_texts(st):find(
                    "ends in Hazardous terrain: 3 damage as it enters (after the move), and 2 at its next "
                        .. "activation start",
                    1,
                    true
                )
            )
        end)

        it("a reaction window says how many attacks the attacker still has", function()
            local act = State.current_activation
            local uid = act.unit_id
            local theirs = own_ids("player2")[1]
            local ap0, apr0 = act.ap, act.ap_remaining
            act.ap, act.ap_remaining = 1, nil
            local n, note = AB.more_attacks(uid, theirs)
            act.ap = 0
            local n0 = AB.more_attacks(uid, theirs)
            act.ap, act.ap_remaining = ap0, apr0
            assert.are.equal(1, n)
            assert.truthy(note:find("has 1 more attack after this one", 1, true), note)
            assert.are.equal(0, n0)
            local nx, nn = AB.more_attacks(theirs, uid)
            assert.are.equal(0, nx)
            assert.truthy(nn:find("not the active unit", 1, true))
        end)

        it("odds names the defender's damage modifiers; a spell's damage after the engine's reductions", function()
            local a = own_ids("player1")[1]
            local t = own_ids("player2")[1]
            local real = EffectRegistry.has_skill
            EffectRegistry.has_skill = function(id, name, ...)
                if id == t and name == "Persist" then
                    return 1
                end
                return real(id, name, ...)
            end
            local ok, o = pcall(AB.odds, a, t)
            EffectRegistry.has_skill = real
            assert.is_true(ok, tostring(o))
            assert.truthy(o.text:find("Persist (NOT applied", 1, true), o.text)
            local got = AB.spell_damage_on(t, 10)
            assert.are.equal(Templates.reduced_for(t, 10), got)
            -- Bombardment: the splash names the units within 3" of the defender
            local line = AB.splash_line(a, t, "Bombardment", { p = { hit = 0.5, crit_hit = 0.05 } })
            assert.truthy(line:find("splash on a hit", 1, true), line)
            assert.are.equal("", AB.splash_line(a, t, "Smite", {}))
        end)

        it("kill_plan orders the units that can attack, each confirmed by attack_plan, the chance rising", function()
            local uid = State.current_activation.unit_id
            local u = State.units[uid]
            local theirs = own_ids("player2")[1]
            State.units[theirs].position = {
                u.position[1] + Movement.to_tts(Movement.base_radius_of(uid) + Movement.base_radius_of(theirs) + 0.3),
                1.1,
                u.position[3],
            }
            Engagement.update()
            local res = AB.kill_plan(theirs)
            assert.is_string(res.text)
            assert.truthy(res.text:find("kill plan on " .. AB.code(theirs), 1, true), res.text)
            local last = -1
            for _, step in ipairs(res.plan) do
                AB._rc = {}
                assert.truthy(AB.attack_plan(AB.uid_of(step.unit), theirs), step.unit)
                assert.is_true(step.kill >= last - 1e-9, res.text)
                last = step.kill
            end
            AB._rc = nil
            AB._rc = {}
            if AB.attack_plan(uid, theirs) then
                assert.are.equal(AB.code(uid), res.plan[1].unit, "the active unit first")
            end
            AB._rc = nil
            assert.is_string(AB.kill_plan(own_ids("player1")[1]).error, "an own unit is refused")
        end)

        it("damage without a roll line is logged with its source: terrain, a dying unit's Death Throes", function()
            local C = rawget(_G, "C")
            local t = own_ids("player1")[1]
            AB.install_damage_log()
            C.log = {}
            local hp = State.units[t].health
            Combat.apply_damage(t, 1, { source = "terrain" })
            assert.truthy(C.log[1] and C.log[1]:find("lost 1 health to Hazardous terrain", 1, true), Game.json(C.log))
            AB._dying[#AB._dying + 1] = { code = "E9", card = "Fleshripper" }
            Combat.apply_damage(t, 1, nil)
            table.remove(AB._dying)
            assert.truthy(C.log[2] and C.log[2]:find("Death Throes of E9 (Fleshripper)", 1, true), Game.json(C.log))
            State.units[t].health = hp
            -- the physical-card layer's headless message is noise
            C.log = { "Feral Gauntlets was destroyed, but its card could not be moved to player1's discard pile" }
            AB.log_mark = 0
            assert.are.equal(0, #AB.events())
        end)

        it("attacks this activation: one per AP, a charge its own, a move one less; the active unit's AP", function()
            assert.are.equal(1, AB.attacks_n({ ap = 2, r = {} }, "charge", "melee"))
            assert.are.equal(2, AB.attacks_n({ ap = 3, r = {} }, "charge", "melee"))
            assert.are.equal(2, AB.attacks_n({ ap = 2, r = {} }, "now", "melee"))
            assert.are.equal(1, AB.attacks_n({ ap = 2, r = {} }, "move", "melee"))
            assert.are.equal(2, AB.attacks_n({ ap = 2, free = true, r = {} }, "move", "melee"))
            assert.are.equal(1, AB.attacks_n({ ap = 2, r = { reload = true } }, "now", "ranged"))
            local act = State.current_activation
            local ap0, apr0 = act.ap, act.ap_remaining
            act.ap, act.ap_remaining = 1, nil
            AB._rc = {}
            local c = AB.reach_ctx(act.unit_id)
            AB._rc = nil
            act.ap, act.ap_remaining = ap0, apr0
            assert.are.equal(1, c.ap)
            assert.is_true(c.active)
        end)

        it("deny by moves: the husk's claim range is the goal, 1 inch rim to rim", function()
            local hid, h = next(State.husks)
            local mine = own_ids("player1")[1]
            -- an enemy a move and a half from the husk, the claimer out of its charge
            far_away("player1", own_ids("player2")[1])
            local eid = own_ids("player2")[1]
            local e = State.units[eid]
            local cd = Movement.base_radius_of(eid) + Endgame.husk_radius(h) + 1.5 * AB.spd_of(eid)
            e.position = { h.position[1] + (h.position[1] > 0 and -1 or 1) * Movement.to_tts(cd), 1.1, h.position[3] }
            e.exhausted = false
            Engagement.update()
            local seen = {}
            local real = AB.reach_spot
            AB.reach_spot = function(uid, tx, tz, stop, moves, step)
                seen[uid] = stop
                return real(uid, tx, tz, stop, moves, step)
            end
            AB._rc = {}
            local ok, err = pcall(AB.husk_deny, hid, { mine })
            AB._rc = nil
            AB.reach_spot = real
            assert.is_true(ok, tostring(err))
            local n = 0
            for uid, stop in pairs(seen) do
                n = n + 1
                assert.is_true(math.abs(stop - (Movement.base_radius_of(uid) + Endgame.husk_radius(h) + 0.6)) < 1e-6)
            end
            assert.is_true(n >= 1, "precondition: an enemy asked to reach the husk")
        end)
    end)
    describe("round 9: the pilots' findings", function()
        local AB, d
        -- S187 (amended): this seed-7 game is played with the S187 play keys off -- they move its units, and
        -- the pockets, flanks and edge points below are properties of the board the cases were written against
        local S187_OFF = {}
        for _, k in ipairs(Bot.S187_KEYS or {}) do
            S187_OFF[k] = true
        end
        before_each(function()
            -- AMENDED S250: the replay runs with the bots' side-landing charges off (Bot.SIDE_CHARGES): with them
            -- the seed-7 game reaches round 2 on another board (the active unit at the table's edge), and the
            -- cases below are built on the board they were written against. The cases themselves run with it on.
            Bot.SIDE_CHARGES = false
            local okp, errp = pcall(Game.play_one, {
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard", off = S187_OFF },
                p2 = { seeker = "thundersteps", level = "hard", off = S187_OFF },
                flags = OLD_SETUP, -- S192: the old setup's board (OLD_SETUP)
                max_rounds = 4,
                freeze = function()
                    local x = State.pending_decision
                    return x ~= nil
                        and x.type == "action_choose_action"
                        and x.player_key == "player1"
                        and (State.round or 1) >= 2
                end,
            })
            Bot.SIDE_CHARGES = true
            assert(okp, tostring(errp))
            d = State.pending_decision
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player1",
                log = {},
                offered = function(_, list)
                    return list
                end,
            })
            AB = dofile("scripts/agent_bridge/bridge.lua")
            AB._rc = {}
        end)
        after_each(function()
            if AB then
                AB._rc = nil
            end
        end)

        local function ids_of(pk)
            local out = {}
            for uid, u in pairs(State.units) do
                if u.owner == pk and u.position and (u.health or 1) > 0 then
                    out[#out + 1] = uid
                end
            end
            table.sort(out)
            return out
        end

        local function park(pk, cx, cz)
            for i, uid in ipairs(ids_of(pk)) do
                State.units[uid].position = {
                    cx + (i % 4) * 1.8 * (cx > 0 and -1 or 1),
                    1.1,
                    cz + math.floor(i / 4) * 1.8 * (cz > 0 and -1 or 1),
                }
            end
            Engagement.update()
        end

        local function as_seat(seat, fn)
            AB.enter_seat(seat)
            local ok, r = pcall(fn)
            AB.leave_seat()
            assert(ok, tostring(r))
            return r
        end

        local function used_husk(v, hid)
            for _, h in ipairs(v.husks or {}) do
                if h.id == hid and h.used then
                    return h
                end
            end
            return nil
        end

        it(
            "item 1: a claimed husk is the claimer's seat, 'you' for it and 'enemy' for the other, either order",
            function()
                assert(d and d.type == "action_choose_action", "precondition: player1's action menu")
                AB.install_claim_log()
                local hid, h = next(State.husks)
                assert(hid, "precondition: a husk on the board")
                -- every player1 unit far from the husk, one player2 unit (no relic) next to it
                park("player1", h.position[1] > 0 and -13 or 13, h.position[3] > 0 and -13 or 13)
                local claimer
                for _, uid in ipairs(ids_of("player2")) do
                    if not claimer and AB.claim_barrier(uid) == nil then
                        claimer = uid
                    end
                end
                assert(claimer, "precondition: a player2 unit that may claim")
                local cu = State.units[claimer]
                local placed = false
                for k = 0, 23 do
                    local a = 2 * math.pi * k / 24
                    local cd = Movement.base_radius_of(claimer) + Endgame.husk_radius(h) + 0.3
                    cu.position = {
                        h.position[1] + math.cos(a) * Movement.to_tts(cd),
                        1.1,
                        h.position[3] + math.sin(a) * Movement.to_tts(cd),
                    }
                    Engagement.update()
                    if Endgame.can_claim_relic(claimer, hid).valid then
                        placed = true
                        break
                    end
                end
                assert(placed, "precondition: the claim is legal")
                -- both seats have seen the husk on the board
                as_seat("player2", function()
                    return AB.view(nil)
                end)
                AB.view(nil)
                local relic = State.relic_display and State.relic_display[1]
                local src = relic and { type = "display", relic_name = relic } or { type = "deck" }
                local ok = Endgame.claim_relic(claimer, hid, src)
                assert(ok == true, "precondition: the engine carried out the claim")
                assert.are.equal("player2", AB.husk_claims[hid].seat)
                -- player2 first, then player1: each reads it relative to itself
                local v2 = as_seat("player2", function()
                    return AB.view(nil)
                end)
                local v1 = AB.view(nil)
                assert.are.equal("you", used_husk(v2, hid).by)
                assert.are.equal("enemy", used_husk(v1, hid).by)
                assert.are.equal("player2", used_husk(v1, hid).by_seat)
                -- and again in the other order
                v1 = AB.view(nil)
                v2 = as_seat("player2", function()
                    return AB.view(nil)
                end)
                assert.are.equal("enemy", used_husk(v1, hid).by)
                assert.are.equal("you", used_husk(v2, hid).by)
            end
        )

        it("item 3: a shift costs Config.AP_COST_SHIFT, a free move does not discount it; a move does", function()
            local real = Actions.has_free_move
            Actions.has_free_move = function()
                return true
            end
            local shift, move = AB.ap_cost("shift", {}), AB.ap_cost("move", {})
            Actions.has_free_move = function()
                return false
            end
            local shift2, move2 = AB.ap_cost("shift", {}), AB.ap_cost("move", {})
            Actions.has_free_move = real
            assert.are.equal(Config.AP_COST_SHIFT, shift)
            assert.are.equal(2, shift)
            assert.are.equal(Config.AP_COST_SHIFT, shift2)
            assert.are.equal(0, move)
            assert.are.equal(Config.AP_COST_MOVE, move2)
            assert.are.equal(Config.AP_COST_ATTACK, AB.ap_cost("attack", {}))
            assert.are.equal(Config.AP_COST_CHARGE, AB.ap_cost("charge", {}))
        end)

        it("item 4: Death Undone with no ally defeated this activation is not castable, and says why", function()
            local def = Spells.DEFINITIONS["Death Undone"]
            assert.is_table(def)
            assert.is_false(Phases._slot_has_candidates("player1", def, def.target_slots[1], nil), "precondition")
            assert.is_false(AB.spell_has_targets("player1", def))
            local pl = State.players.player1
            pl.hand[#pl.hand + 1] = "Death Undone"
            pl.echo = 20
            local chk = Spells.can_play_spell("player1", "Death Undone")
            if chk.valid then
                assert.are.equal("no valid target for it now", AB.cast_block("player1", "Death Undone"))
            end
            local item = { decision = d, pk = "player1" }
            for _, o in ipairs(AB.options(item)) do
                assert.is_nil(tostring(o.label):find("cast Death Undone", 1, true), o.label)
            end
            local v = AB.view(State.current_activation.unit_id)
            local row = v.me.hand[#v.me.hand]
            assert.are.equal("Death Undone", row.card)
            assert.is_string(row.why)
            assert.truthy(row.text:find("^%[not now: "), row.text)
        end)

        it("item 4: a grant whose target can only move is a legal use: a note, never a stop", function()
            local uid = State.current_activation.unit_id
            local u = State.units[uid]
            park("player2", u.position[1] > 0 and -13 or 13, u.position[3] > 0 and -13 or 13)
            local def = Spells.DEFINITIONS["Adrenaline Rush"]
            assert.is_table(def)
            local w, note = AB.grant_use(uid, def)
            assert.is_nil(w)
            assert.truthy(note and note:find("only a move", 1, true), tostring(note))
            local pl = State.players.player1
            pl.hand[#pl.hand + 1] = "Adrenaline Rush"
            pl.echo = 20
            local stop, per, notes = AB.grant_warnings("player1")
            assert.is_nil(stop and stop["Adrenaline Rush"], "a cast that can move is never stopped")
            assert.is_nil(per and per["Adrenaline Rush"])
            if Spells.can_play_spell("player1", "Adrenaline Rush").valid then
                assert.is_string(notes and notes["Adrenaline Rush"])
            end
            -- S151 review U4 (b): Unstoppable Rush's grant may also shift (and charge): the note names it
            local ur = Spells.DEFINITIONS["Unstoppable Rush"]
            local w2, note2 = AB.grant_use(uid, ur)
            assert.is_nil(w2)
            assert.truthy(note2 and note2:find("a shift", 1, true), tostring(note2))
        end)

        it(
            "S151 verifier: grant_use names a charge only on a grant that allows one; check_move checks a shift",
            function()
                local uid = State.current_activation.unit_id
                local u = State.units[uid]
                park("player2", u.position[1] > 0 and -13 or 13, u.position[3] > 0 and -13 or 13)
                -- one enemy 6" away, where the charge door accepts a landing and nothing is attackable
                local eid = nil
                for id, e in pairs(State.units) do
                    if e.owner == "player2" and not eid then
                        eid = id
                    end
                end
                local placed = false
                for dist = 3, 13 do
                    for k = 0, 23 do
                        if not placed then
                            local a = 2 * math.pi * k / 24
                            State.units[eid].position = {
                                u.position[1] + math.cos(a) * Movement.to_tts(dist),
                                u.position[2],
                                u.position[3] + math.sin(a) * Movement.to_tts(dist),
                            }
                            Engagement.update()
                            local okt, ts = pcall(Phases._get_granted_attack_targets, uid)
                            placed = Movement.charge_door_landing(uid, eid) ~= nil and okt and #ts == 0
                        end
                    end
                end
                assert.is_true(placed, "fixture: a chargeable, unattackable enemy")
                local ur = Spells.DEFINITIONS["Unstoppable Rush"]
                local _, note = AB.grant_use(uid, ur)
                assert.truthy(note and note:find("a charge", 1, true), tostring(note))
                local no_charge = {}
                for k, v in pairs(ur) do
                    no_charge[k] = v
                end
                no_charge.allow_charge = nil
                local _, note2 = AB.grant_use(uid, no_charge)
                assert.is_nil(tostring(note2):find("a charge", 1, true), tostring(note2))
                -- the check_move query with `shift`: Movement.validate_shift, not the move check
                local code = AB.code(uid)
                local near = string.format(
                    '{"op":"check_move","unit":"%s","target":[%.3f,%.3f],"shift":true}',
                    code,
                    u.position[1] + Movement.to_tts(1),
                    u.position[3]
                )
                local ok_near = Game.Intent.json_decode(AB.call(near))
                assert.is_true(ok_near.valid == true and ok_near.shift == true, AB.call(near))
                local far = string.format(
                    '{"op":"check_move","unit":"%s","target":[%.3f,%.3f],"shift":true}',
                    code,
                    u.position[1] + Movement.to_tts((Combat.effective_stat(uid, "spd") or u.stats.spd) + 0.6),
                    u.position[3]
                )
                local r_far = Game.Intent.json_decode(AB.call(far))
                assert.is_false(r_far.valid)
                assert.truthy(tostring(r_far.reason):find("exceeds speed", 1, true), AB.call(far))
            end
        )

        it(
            "item 4: a public effect is 'in your hand' for its own card; the other side shows only what it played",
            function()
                local p1, p2 = State.players.player1, State.players.player2
                p1.hand[#p1.hand + 1] = "Liastrum Stride"
                p1.banish = p1.banish or {}
                p1.banish[#p1.banish + 1] = "Liastrum Stride"
                p2.banish = p2.banish or {}
                p2.banish[#p2.banish + 1] = "Liastrum Stride"
                p2.hand = hidden({ table.unpack(p2.hand) }, "hand")
                p2.deck = hidden({ table.unpack(p2.deck) }, "deck")
                local mine = AB.public_extenders("player1")
                local theirs = AB.public_extenders("player2")
                local got_mine, got_theirs = nil, nil
                for _, e in ipairs(mine) do
                    if e.name == "Liastrum Stride" then
                        got_mine = e.from
                    end
                    assert.is_nil(e.from:find("played", 1, true), e.from)
                end
                for _, e in ipairs(theirs) do
                    if e.name == "Liastrum Stride" then
                        got_theirs = e.from
                    end
                end
                assert.are.equal("in your hand", got_mine)
                -- (round 14, efficiency: the pile only, "seen played: banish", no repeated "a copy may be" tail)
                -- round 16b (review13b F12, amended on purpose): a banished card never seen cast (a bid, an effect's
                -- banish) is no longer "seen played"
                -- round 18 (review15b R6(b), amended on purpose): a banished card cannot be cast again: no extender
                assert.is_nil(got_theirs, tostring(got_theirs))
            end
        )

        it(
            "item 5: the unit acting now reads active, not exhausted (the engine exhausts it at activation start)",
            function()
                local uid = State.current_activation.unit_id
                assert.is_true(State.units[uid].exhausted == true, "precondition: the engine's flag")
                local v = AB.view(uid)
                local n = 0
                for _, row in ipairs(v.units) do
                    if row.id == AB.code(uid) then
                        n = n + 1
                        assert.is_false(row.exhausted)
                        assert.is_true(row.active)
                    end
                end
                assert.are.equal(1, n)
            end
        )

        it("item 6a/6c/6e: threats names the enemy's shown spells and grants, one line per effect", function()
            local p2 = State.players.player2
            p2.discard = p2.discard or {}
            p2.discard[#p2.discard + 1] = "Twin Flames"
            p2.discard[#p2.discard + 1] = "Valorous Command"
            p2.echo = 30
            p2.hand = hidden({ table.unpack(p2.hand) }, "hand")
            p2.deck = hidden({ table.unpack(p2.deck) }, "deck")
            local mine = ids_of("player1")[1]
            local m = State.units[mine]
            m.health = 1
            -- an exhausted enemy in contact with it: its own reach counts it not, a public grant does
            local eid = ids_of("player2")[1]
            local e = State.units[eid]
            local placed = false
            for k = 0, 23 do
                local a = 2 * math.pi * k / 24
                local cd = Movement.base_radius_of(mine) + Movement.base_radius_of(eid) + 0.2
                e.position = {
                    m.position[1] + math.cos(a) * Movement.to_tts(cd),
                    1.1,
                    m.position[3] + math.sin(a) * Movement.to_tts(cd),
                }
                if
                    not Movement.position_blocked_by_model(e.position, Movement.base_radius_of(eid), { [eid] = true })
                then
                    local okm = AB.attack_ok_from(eid, mine, nil, "melee")
                        or AB.attack_ok_from(eid, mine, nil, "ranged")
                    if okm then
                        placed = true
                        break
                    end
                end
            end
            assert(placed, "precondition: the enemy can attack it from where it stands")
            e.exhausted = true
            Engagement.update()
            local text = AB.threats(nil).text
            assert.truthy(text:find("ALSO EXPOSED TO", 1, true), text)
            assert.truthy(text:find("Twin Flames (2 echo)", 1, true), text)
            assert.truthy(text:find("LETHAL on " .. AB.code(mine), 1, true), text)
            assert.truthy(text:find("spells in the enemy's hand", 1, true), text)
            assert.truthy(text:find("GRANTED ATTACK with Valorous Command (seen played: discard)", 1, true), text)
            assert.truthy(text:find(AB.code(eid) .. " (exhausted) -> " .. AB.code(mine), 1, true), text)
            -- one line per public effect (per side), never the effect's name repeated per unit
            local per = {}
            for name in text:gmatch("\n  COULD with ([^\n]-): ") do
                per[name] = (per[name] or 0) + 1
            end
            for name, k in pairs(per) do
                assert.is_true(k <= 2, name)
            end
            assert.is_nil(text:find("COULD also reach with a public effect", 1, true))
        end)

        it("item 6b: a charge blocked straight in by a unit on the landing still lands on a flank", function()
            local uid = State.current_activation.unit_id
            local u = State.units[uid]
            local okr, r = pcall(Bot._PP.reach, uid)
            assert(okr and r.can_melee and (r.melee_charge or 0) > (r.melee_walk or 0) + 1.5, "precondition: a charger")
            local theirs = ids_of("player2")[1]
            local e = State.units[theirs]
            local blocker
            for _, id in ipairs(ids_of("player1")) do
                if id ~= uid then
                    blocker = blocker or id
                end
            end
            assert(blocker, "precondition: a second own unit")
            local want = ((r.melee_walk or 0) + r.melee_charge) / 2
            local found = false
            for k = 0, 23 do
                local a = 2 * math.pi * k / 24
                local cd = want + Movement.base_radius_of(uid) + Movement.base_radius_of(theirs)
                e.position = {
                    u.position[1] + math.cos(a) * Movement.to_tts(cd),
                    u.position[2],
                    u.position[3] + math.sin(a) * Movement.to_tts(cd),
                }
                local land = Movement.charge_door_landing(uid, theirs)
                if land then
                    -- the blocker on the straight-in landing, pushed to one side by a part of a base: the lane on
                    -- the other side stays open
                    local px, pz = -math.sin(a), math.cos(a)
                    local rb = Movement.base_radius_of(blocker) + Movement.base_radius_of(uid)
                    for _, f in ipairs({ 0.3, 0.5, 0.7, 0.85, -0.3, -0.5, -0.7, -0.85 }) do
                        State.units[blocker].position =
                            { land[1] + px * Movement.to_tts(rb * f), land[2], land[3] + pz * Movement.to_tts(rb * f) }
                        Engagement.update()
                        if not Movement.charge_door_landing(uid, theirs) then
                            local dest, flank = AB.charge_landing(uid, theirs)
                            if dest and flank then
                                found = true
                                assert.is_true(Phases._charge_landing(uid, theirs, dest).valid)
                                break
                            end
                        end
                    end
                    if found then
                        break
                    end
                end
            end
            assert(found, "precondition: a flank landing exists with the straight one occupied")
            AB._rc = {}
            local x = nil
            for _, y in ipairs(AB.reach(uid, false)) do
                if y.id == AB.code(theirs) then
                    x = y
                end
            end
            assert.is_true(x.charge == true, Game.json(x))
            assert.is_true(x.charge_flank == true, Game.json(x))
            local item = { decision = d, pk = "player1" }
            local hit = false
            for _, o in ipairs(AB.options(item)) do
                if o.kind == "charge" and o.target == AB.code(theirs) then
                    hit = true
                    assert.truthy(o.label:find("flank", 1, true), o.label)
                end
            end
            assert.is_true(hit, "the menu offers the flank charge")
        end)

        it(
            "item 6d: kill_plan judges each step from the board after the earlier steps, and puts every unit back",
            function()
                local uid = State.current_activation.unit_id
                local u = State.units[uid]
                local theirs = ids_of("player2")[1]
                local e = State.units[theirs]
                -- the target a move away from the active unit (no attack from where it stands)
                local okr, r = pcall(Bot._PP.reach, uid)
                assert(okr, "precondition")
                local placed = false
                for k = 0, 23 do
                    local a = 2 * math.pi * k / 24
                    local cd = Movement.base_radius_of(uid) + Movement.base_radius_of(theirs) + (r.melee or 1) + 2
                    e.position = {
                        u.position[1] + math.cos(a) * Movement.to_tts(cd),
                        1.1,
                        u.position[3] + math.sin(a) * Movement.to_tts(cd),
                    }
                    Engagement.update()
                    AB._rc = {}
                    local p = AB.attack_plan(uid, theirs)
                    if p and p.via ~= "now" and p.x then
                        placed = true
                        break
                    end
                end
                assert(placed, "precondition: the active unit attacks after a move or a charge")
                local home = {}
                for id, v in pairs(State.units) do
                    home[id] = v.position
                end
                local seen = {}
                local real = AB.attack_plan
                AB.attack_plan = function(a, t)
                    if a ~= uid and t == theirs then
                        seen[#seen + 1] = { State.units[uid].position[1], State.units[uid].position[3] }
                    end
                    return real(a, t)
                end
                local ok, res = pcall(AB.kill_plan, theirs)
                AB.attack_plan = real
                assert.is_true(ok, tostring(res))
                assert.are.equal(AB.code(uid), res.plan[1].unit, res.text)
                local first = res.plan[1]
                local after = false
                for _, q in ipairs(seen) do
                    if math.abs(q[1] - first.x) < 0.11 and math.abs(q[2] - first.z) < 0.11 then
                        after = true
                    end
                end
                assert.is_true(after, "a later unit was judged with the first step's unit where that step ends")
                for id, v in pairs(State.units) do
                    assert.are.equal(home[id], v.position, id .. " put back")
                end
            end
        )

        it("item 7a: move toward never returns a point no nearer the goal; it says why", function()
            local uid = State.current_activation.unit_id
            local u = State.units[uid]
            park("player2", u.position[1] > 0 and -13 or 13, u.position[3] > 0 and -13 or 13)
            local other
            for _, id in ipairs(ids_of("player1")) do
                if id ~= uid then
                    other = other or id
                end
            end
            assert(other, "precondition: a second own unit")
            -- the goal is the centre of an own unit in base contact: every nearer point is on its base
            local cd = Movement.base_radius_of(uid) + Movement.base_radius_of(other) + 0.01
            State.units[other].position = { u.position[1] + Movement.to_tts(cd), 1.1, u.position[3] }
            Engagement.update()
            local o = State.units[other].position
            local res = AB.toward(uid, o[1], o[3], nil, 0)
            assert.is_true(res.no_closer == true, Game.json(res))
            assert.is_nil(res.x)
            assert.is_string(res.error)
        end)

        it("item 7b: move toward all: one leg per move left, each legal from where the last ended", function()
            local uid = State.current_activation.unit_id
            local u = State.units[uid]
            park("player2", u.position[1] > 0 and -13 or 13, u.position[3] > 0 and -13 or 13)
            local gx, gz = -u.position[1], -u.position[3]
            local res = AB.toward_all(uid, gx, gz, 0)
            assert.is_table(res.legs, Game.json(res))
            local moves = AB.moves_left(uid)
            assert.is_true(#res.legs >= 1 and #res.legs <= moves, Game.json(res))
            assert.are.equal(moves - #res.legs, res.moves_left)
            local old = u.position
            local left0 = math.huge
            for _, leg in ipairs(res.legs) do
                local v = Movement.validate_move(uid, { leg.x, old[2] or 1.1, leg.z })
                assert.is_true(v.valid, Game.json(leg))
                assert.is_true(leg.left < left0)
                left0 = leg.left
                u.position = { leg.x, old[2] or 1.1, leg.z }
            end
            u.position = old
        end)

        it("item 7c: move to reach searches the whole move disk, never one spot only", function()
            local uid = State.current_activation.unit_id
            local u = State.units[uid]
            local theirs = ids_of("player2")[1]
            local okr, r = pcall(Bot._PP.reach, uid)
            assert(okr and r.can_melee, "precondition")
            local e = State.units[theirs]
            local spd = AB.spd_of(uid)
            local cd = Movement.base_radius_of(uid) + Movement.base_radius_of(theirs) + spd * 0.6
            e.position = { u.position[1] + Movement.to_tts(cd), 1.1, u.position[3] }
            Engagement.update()
            local tried = 0
            local real = Movement.validate_move
            Movement.validate_move = function(...)
                tried = tried + 1
                return real(...)
            end
            local ok, p = pcall(AB.reach_point, uid, theirs)
            Movement.validate_move = real
            assert.is_true(ok, tostring(p))
            assert.is_number(p.x, Game.json(p))
            assert.is_true(AB.attack_ok_from(uid, theirs, { p.x, 1.1, p.z }, p.attack_type))
            assert.is_true(tried >= 1)
        end)

        it("item 12: a granted move lists retreat points too, each legal under the grant's cap", function()
            local uid = State.current_activation.unit_id
            local moves = AB.grant_moves(uid, 4)
            local mopts = Movement.grant_move_opts and Movement.grant_move_opts(uid, 4) or nil
            local n = 0
            for _, m in ipairs(moves) do
                local v = Movement.validate_move(uid, { m.x, 1.1, m.z }, mopts)
                assert.is_true(v.valid, m.label)
                if m.retreat then
                    n = n + 1
                    assert.truthy(m.label:find("^move away from E%d"), m.label)
                end
            end
            assert.is_true(n >= 1, Game.json(moves))
        end)

        it(
            "item 13: the deck clock, both seats, a both-short refresh flagged; the other deck by its size only",
            function()
                local p1, p2 = State.players.player1, State.players.player2
                local function cards(n)
                    local t = {}
                    for i = 1, n do
                        t[i] = "Card " .. i
                    end
                    return t
                end
                p2.hand = hidden({ table.unpack(p2.hand) }, "hand")
                local round = State.round
                p1.deck = cards(3)
                p2.deck = hidden(cards(3), "deck")
                local c = AB.clock("player1")
                assert.are.equal(3, c.me.deck)
                assert.are.equal(3, c.opp.deck)
                assert.are.equal(Config.CARDS_DRAWN_PER_REFRESH, c.me.need)
                assert.are.equal(round + 2, c.me.short_round)
                assert.are.equal("both", c.first_short)
                assert.are.equal(round + 2, c.both_short_round)
                assert.are.equal(State.initiative, c.initiative)
                p1.deck = cards(1)
                p2.deck = hidden(cards(5), "deck")
                c = AB.clock("player1")
                assert.are.equal(round + 1, c.me.short_round)
                assert.are.equal(round + 3, c.opp.short_round)
                assert.are.equal("me", c.first_short)
                assert.are.equal(2, c.margin_rounds)
                assert.is_nil(c.both_short_round)
                local v = AB.view(nil)
                assert.are.equal("me", v.clock.first_short)
            end
        )

        it(
            "item 10: swift windows name the spell being cast; legacy prompts say why they fired; labelled answers",
            function()
                local mine = ids_of("player1")[1]
                local info = AB.prompt_info({ pk = "player1" }, { type = "swift_reaction" }, {
                    window_type = "spell_play",
                    trigger_context = { card_name = "Twin Flames", player_key = "player2" },
                }, {})
                -- S289 (December 2026 FAQ pp27-29): the counter window carries no declared targets
                assert.truthy(
                    info:find(
                        "THE ENEMY IS CASTING Twin Flames (channel, 2); its targets are not shown in this window",
                        1,
                        true
                    ),
                    info
                )
                assert.is_nil(info:find(AB.code(mine), 1, true), info)
                local ci = AB.legacy_prompt_info("player1", "chaotic_impulse", { card = "Twin Flames" })
                assert.truthy(ci:find("It fired because a defeated unit entered your discard pile", 1, true), ci)
                assert.truthy(ci:find("Twin Flames", 1, true), ci)
                local hh = AB.legacy_prompt_info("player1", "hammerhafts_heritage_draw", {})
                assert.truthy(hh:find("your deck: " .. #State.players.player1.deck .. " cards", 1, true), hh)
                local wi =
                    AB.full_options({ decision = { type = "warding_insight", context = { card = "Twin Flames" } } })
                assert.are.equal("keep it on top of your deck", wi[1].label)
                assert.are.equal("bottom", wi[2].send.place)
                for _, o in ipairs(wi) do
                    assert.is_nil(o.label:find("Twin Flames", 1, true), "a label never names the deck's card")
                end
                local holder =
                    AB.full_options({ decision = { type = "initiative_bid_holder", player_key = "player1" } })
                assert.are.equal("pass the bid", holder[#holder].label)
                assert.are.equal("forfeit", holder[#holder].send)
            end
        )
    end)

    -- Round 8 (review5.md): path search for move toward, one after-move test, finality, useful options, the
    -- defender's modifiers, labels, the race.
    describe("round 10: review5's findings", function()
        local AB, d
        -- S187 (amended): this seed-7 game is played with the S187 play keys off -- they move its units, and
        -- the pockets, flanks and edge points below are properties of the board the cases were written against
        local S187_OFF = {}
        for _, k in ipairs(Bot.S187_KEYS or {}) do
            S187_OFF[k] = true
        end
        -- S192: `flags` nil plays the bot's default setup (v2 for `hard`); OLD_SETUP the board the pocket cases were
        -- written against
        local function play(flags)
            -- AMENDED S250: the replay runs with the bots' side-landing charges off (Bot.SIDE_CHARGES): with them
            -- the seed-7 game reaches round 2 on another board (the active unit at the table's edge), and the
            -- cases below are built on the board they were written against. The cases themselves run with it on.
            Bot.SIDE_CHARGES = false
            local okp, errp = pcall(Game.play_one, {
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard", off = S187_OFF },
                p2 = { seeker = "thundersteps", level = "hard", off = S187_OFF },
                flags = flags,
                max_rounds = 4,
                freeze = function()
                    local x = State.pending_decision
                    return x ~= nil
                        and x.type == "action_choose_action"
                        and x.player_key == "player1"
                        and (State.round or 1) >= 2
                end,
            })
            Bot.SIDE_CHARGES = true
            assert(okp, tostring(errp))
            assert.is_nil(Bot.seat_flags, "S192: the harness ends the seat flags with the game")
            d = State.pending_decision
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player1",
                log = {},
                offered = function(_, list)
                    return list
                end,
            })
            AB = dofile("scripts/agent_bridge/bridge.lua")
            AB._rc = {}
        end
        before_each(function()
            play(OLD_SETUP)
        end)
        after_each(function()
            if AB then
                AB._rc = nil
            end
        end)

        local function ids_of(pk)
            local out = {}
            for uid, u in pairs(State.units) do
                if u.owner == pk and u.position and (u.health or 1) > 0 then
                    out[#out + 1] = uid
                end
            end
            table.sort(out)
            return out
        end

        -- every unit but `keep` moved to the far corners (enemies to one, own units to another), so a scenario
        -- built in the middle has the board to itself
        local function clear_board(keep)
            local n1, n2 = 0, 0
            for uid, u in pairs(State.units) do
                if not keep[uid] and u.position then
                    if u.owner == "player1" then
                        n1 = n1 + 1
                        u.position = { -13.5 + (n1 % 3) * 1.9, 1.1, -13.5 + math.floor(n1 / 3) * 1.9 }
                    else
                        n2 = n2 + 1
                        u.position = { 13.5 - (n2 % 3) * 1.9, 1.1, 13.5 - math.floor(n2 / 3) * 1.9 }
                    end
                end
            end
        end

        -- a spot where a base of radius r and every point of `offs` (inches) round it is a legal waypoint
        local function open_spot(r, offs, extra)
            for cx = -6, 6, 1 do
                for cz = -6, 6, 1 do
                    local fine = true
                    for _, o in ipairs(offs) do
                        local p = { cx + Movement.to_tts(o[1]), 1.1, cz + Movement.to_tts(o[2]) }
                        fine = fine
                            and Movement.base_in_bounds(p, r)
                            and not Terrain.circle_overlaps_region(p, r + 0.3, { tall = true, short = true })
                            and not Movement.position_blocked_by_model(p, r + 0.2, extra or {})
                    end
                    if fine then
                        return cx, cz
                    end
                end
            end
            return nil
        end

        -- a mover boxed on three sides by own units (front and both flanks), open at its back, the goal 9" in front
        local function pocket(open_back)
            local mover = d.context and d.context.unit_id or State.current_activation.unit_id
            local own = {}
            for _, uid in ipairs(ids_of("player1")) do
                if uid ~= mover and not Movement.is_flying(uid) then
                    own[#own + 1] = uid
                end
            end
            -- the front and the first flanks are own units; enemies fill the rest when the seat has too few
            local n_need = open_back and 5 or 7
            for _, eid in ipairs(ids_of("player2")) do
                if #own < n_need and not Movement.is_flying(eid) then
                    own[#own + 1] = eid
                end
            end
            assert(#own >= n_need, "precondition: units to build a pocket (" .. #own .. ")")
            assert(not Movement.is_flying(mover) and AB.spd_of(mover) >= 4, "precondition: a walking mover")
            local ru = Movement.base_radius_of(mover)
            local rb = 0
            for _, uid in ipairs(own) do
                rb = math.max(rb, Movement.base_radius_of(uid))
            end
            -- the front unit in base contact ahead; the flanks off the straight line ahead (their bases do not touch
            -- the mover's straight sweep) but too close to the front and to each other to pass between; the back
            -- open by a hair more than the mover's base (or shut by two more units)
            local s = ru + rb + 0.05
            local w = s + 0.1
            local slots = {
                { 0, s },
                { -w, s * 0.45 },
                { w, s * 0.45 },
                { -w, -s * 0.55 },
                { w, -s * 0.55 },
            }
            if not open_back then
                slots[#slots + 1] = { -w * 0.5, -s }
                slots[#slots + 1] = { w * 0.5, -s }
            end
            local keep = { [mover] = true }
            for i = 1, #slots do
                keep[own[i]] = true
            end
            clear_board(keep)
            local offs = { { 0, 0 }, { 0, 9 }, { 0, -2 * s - 3 } }
            for _, o in ipairs(slots) do
                offs[#offs + 1] = o
            end
            local cx, cz = open_spot(math.max(ru, rb), offs, keep)
            assert(cx, "precondition: an open spot for the pocket")
            State.units[mover].position = { cx, 1.1, cz }
            for i, o in ipairs(slots) do
                State.units[own[i]].position = { cx + Movement.to_tts(o[1]), 1.1, cz + Movement.to_tts(o[2]) }
            end
            Engagement.update()
            return mover, { cx, 1.1, cz + Movement.to_tts(9) }, own[1]
        end

        it("item 1: move toward finds the way out of a pocket of own units by path, never by straight line", function()
            local mover, goal, front = pocket(true)
            local u = State.units[mover]
            local start = AB.route(mover, goal[1], goal[3], 0)
            assert(start, "precondition: a route out of the pocket")
            -- the straight-line search finds no point nearer the goal in a straight line (all are inside the pocket)
            local old = AB.toward_straight(mover, goal[1], goal[3], nil, 0)
            assert.is_true(old.no_closer == true or old.x == nil, Game.json(old))
            local res = AB.toward(mover, goal[1], goal[3], nil, 0)
            assert.is_number(res.x, Game.json(res))
            assert.is_true(Movement.validate_move(mover, { res.x, 1.1, res.z }).valid, Game.json(res))
            -- nearer by PATH: the route from where it ends is shorter than the route from where it stood
            local p0 = u.position
            u.position = { res.x, 1.1, res.z }
            local after = AB.route(mover, goal[1], goal[3], 0)
            u.position = p0
            assert.is_true(after.len < start.len - 0.5, start.len .. " -> " .. after.len)
            assert.is_true(math.abs(res.left - after.len) <= 0.5, Game.json(res) .. " vs " .. after.len)
            -- the own unit in front is the one to move first
            assert.is_table(res.own_blockers, Game.json(res))
            assert.are.equal(AB.code(front), res.own_blockers[1])
            assert.truthy(tostring(res.stopped):find("move " .. AB.code(front) .. " first", 1, true), res.stopped)
            -- move toward all: each leg legal from where the last ended, each nearer by path
            local all = AB.toward_all(mover, goal[1], goal[3], 0)
            assert.is_table(all.legs, Game.json(all))
            local left0 = start.len
            for _, leg in ipairs(all.legs) do
                assert.is_true(Movement.validate_move(mover, { leg.x, 1.1, leg.z }).valid, Game.json(leg))
                assert.is_true(leg.left < left0, Game.json(all))
                left0 = leg.left
                u.position = { leg.x, 1.1, leg.z }
            end
            u.position = p0
        end)

        it("item 1: boxed in on every side by own units, it says which own unit to move first", function()
            local mover, goal = pocket(false)
            local res = AB.toward(mover, goal[1], goal[3], nil, 0)
            assert.is_nil(res.x, Game.json(res))
            assert.is_table(res.own_blockers, Game.json(res))
            assert.truthy(tostring(res.error):find("move " .. res.own_blockers[1] .. " first", 1, true), res.error)
        end)

        -- merge of main into setup play: a point along a bending route was told 12.4" still to go where the search
        -- from it (a lattice laid from that point misses a gap the first one threaded) finds 18.7", farther than the
        -- 15.9" it started from. AB.route is made to answer longer from anywhere but the start, as that search did.
        it(
            "item 1: the way left is the search's own from where the move ends; no nearer there is passed over",
            function()
                local mover, goal = pocket(true)
                local u = State.units[mover]
                local p0 = u.position
                local real, real_ts = AB.route, AB.toward_straight
                local start = real(mover, goal[1], goal[3], 0)
                assert(start and start.len > 0.5, "precondition: a route out of the pocket")
                local function moved()
                    return Movement.to_inches(math.sqrt((u.position[1] - p0[1]) ^ 2 + (u.position[3] - p0[3]) ^ 2))
                end
                local pad = nil
                AB.route = function(id, tx, tz, stop, o)
                    local r, why = real(id, tx, tz, stop, o)
                    if r and id == mover then
                        r.len = pad(r.len, moved())
                    end
                    return r, why
                end
                local ok, err = pcall(function()
                    -- 2" longer from wherever it ends, still nearer than the start: told the longer way
                    pad = function(len, m)
                        return (m > 0.01) and (len + 2) or len
                    end
                    local res = AB.toward(mover, goal[1], goal[3], nil, 0)
                    assert.is_number(res.x, Game.json(res))
                    u.position = { res.x, 1.1, res.z }
                    local after = AB.route(mover, goal[1], goal[3], 0)
                    u.position = p0
                    assert.is_true(after.len < start.len - 0.05, start.len .. " -> " .. after.len)
                    assert.is_true(math.abs(res.left - after.len) <= 0.05, Game.json(res) .. " vs " .. after.len)
                    -- the farthest point along the route alone (the straight-line search's point, which might
                    -- stand in for it, taken away); then no nearer from anywhere farther than it less a cut-off:
                    -- a shorter point is the move
                    AB.toward_straight = function()
                        return { error = "spec: no straight-line point", no_closer = true }
                    end
                    res = AB.toward(mover, goal[1], goal[3], nil, 0)
                    assert.is_number(res.x, Game.json(res))
                    u.position = { res.x, 1.1, res.z }
                    local far = moved()
                    u.position = p0
                    -- (several cut-offs: the points past one may be Hazardous ones the move would not take anyway)
                    for _, cut in ipairs({ 0.2, 0.5, 0.8 }) do
                        local th = far - cut
                        pad = function(len, m)
                            return (m > th) and (start.len + 1) or len
                        end
                        res = AB.toward(mover, goal[1], goal[3], nil, 0)
                        assert.is_number(res.x, Game.json(res))
                        u.position = { res.x, 1.1, res.z }
                        local dm = moved()
                        after = AB.route(mover, goal[1], goal[3], 0)
                        u.position = p0
                        assert.is_true(dm <= th, dm .. " > " .. th .. " " .. Game.json(res))
                        assert.is_true(after.len < start.len - 0.05, start.len .. " -> " .. after.len)
                    end
                    AB.toward_straight = real_ts
                end)
                AB.route, AB.toward_straight = real, real_ts
                u.position = p0
                assert(ok, tostring(err))
            end
        )

        it("item 1: on the real board no move toward ends farther by path than it started", function()
            -- S192: a sweep of a general invariant, not a board fixture: it runs on the board the bot's default
            -- setup makes (setup v2), not the pinned old one
            play(nil)
            local n = 0
            for _, uid in ipairs(ids_of("player1")) do
                local u = State.units[uid]
                if not Movement.is_flying(uid) and AB.spd_of(uid) > 0 then
                    local goals = {}
                    for _, eid in ipairs(ids_of("player2")) do
                        goals[#goals + 1] = eid
                    end
                    for hid in pairs(State.husks or {}) do
                        goals[#goals + 1] = hid
                    end
                    table.sort(goals)
                    for _, g in ipairs(goals) do
                        local gu = State.units[g] or State.husks[g]
                        local gx, gz = gu.position[1], gu.position[3]
                        local stop = AB.goal_stop(uid, g)
                        local r0 = AB.route(uid, gx, gz, stop)
                        local res = AB.toward(uid, gx, gz, nil, stop)
                        if r0 and r0.len > 0.05 and res.x then
                            n = n + 1
                            local p0 = u.position
                            u.position = { res.x, p0[2] or 1.1, res.z }
                            local r1 = AB.route(uid, gx, gz, stop)
                            u.position = p0
                            assert.is_true(
                                r1 ~= nil and r1.len < r0.len - 0.05,
                                AB.code(uid) .. " -> " .. g .. ": " .. r0.len .. " -> " .. tostring(r1 and r1.len)
                            )
                            assert.is_true(Movement.validate_move(uid, { res.x, p0[2] or 1.1, res.z }).valid)
                            -- the way still to go it tells is the way the next move starts from (merge of main into
                            -- setup play: a point along a bending route was told 12.4" left where the search from it
                            -- finds 18.7")
                            assert.is_true(
                                math.abs(res.left - r1.len) <= 0.5,
                                AB.code(uid) .. " -> " .. g .. ": told " .. res.left .. ", by path " .. r1.len
                            )
                        end
                    end
                end
            end
            assert.is_true(n >= 5, "precondition: moves to check (" .. n .. ")")
        end)

        -- kill_plan's own logic on a scripted board: AB.attack_plan stubbed so a step's legality depends on where an
        -- earlier step's unit stands
        local function stub_plans(fn)
            local real_ap, real_pa, real_ex = AB.attack_plan, AB.profile_at, AB.exposed_at
            AB.attack_plan = fn
            AB.profile_at = function()
                return {
                    p = { crit_hit = 0.05, hit = 0.55, graze = 0.35, crit_graze = 0.05 },
                    dmg = { crit_hit = 6, hit = 4, graze = 2, crit_graze = 1 },
                    e_dealt = 3.2,
                    p_kill = 0.1,
                }
            end
            AB.exposed_at = function()
                return {}
            end
            return function()
                AB.attack_plan, AB.profile_at, AB.exposed_at = real_ap, real_pa, real_ex
            end
        end

        it("item 2: a kill_plan step that only an earlier step makes possible says ONLY AFTER that step", function()
            local mine = {}
            for _, id in ipairs(ids_of("player1")) do
                if id ~= State.current_activation.unit_id then
                    mine[#mine + 1] = id
                end
            end
            local t = ids_of("player2")[1]
            local a, b = mine[1], mine[2]
            assert(a and b and t, "precondition")
            local spot = { State.units[a].position[1] + 2, State.units[a].position[3] }
            local home_a = State.units[a].position
            local restore = stub_plans(function(uid, tid)
                if tid ~= t then
                    return nil
                end
                if uid == a then
                    return { via = "move", kind = "melee", n = 1, x = spot[1], z = spot[2] }
                end
                -- b's way opens only once a has moved off its spot
                if uid == b and State.units[a].position ~= home_a then
                    return { via = "now", kind = "ranged", n = 2 }
                end
                return nil, "blocked by " .. AB.code(a)
            end)
            local ok, kp = pcall(AB.kill_plan, t)
            restore()
            assert(ok, tostring(kp))
            assert.are.equal(AB.code(a), kp.plan[1].unit)
            assert.are.equal(AB.code(b), kp.plan[2].unit)
            assert.is_nil(kp.plan[1].after)
            assert.are.same({ AB.code(a) }, kp.plan[2].after)
            assert.truthy(kp.text:find("ONLY AFTER step 1 (" .. AB.code(a) .. " moved)", 1, true), kp.text)
            assert.are.same(home_a, State.units[a].position, "the board is put back")
        end)

        it("item 2: a step that would block a better one goes after it (weighed with what stays possible)", function()
            local mine = {}
            for _, id in ipairs(ids_of("player1")) do
                if id ~= State.current_activation.unit_id then
                    mine[#mine + 1] = id
                end
            end
            local t = ids_of("player2")[1]
            local a, b = mine[1], mine[2]
            assert(a and b and t, "precondition")
            local home_a = State.units[a].position
            local spot = { home_a[1] + 2, home_a[3] }
            local restore = stub_plans(function(uid, tid)
                if tid ~= t then
                    return nil
                end
                if uid == a then
                    -- a's move: its better single chance (it attacks twice after the move)
                    return { via = "move", kind = "melee", n = 2, x = spot[1], z = spot[2] }
                end
                -- b's shot is blocked once a stands on its spot
                if uid == b and State.units[a].position == home_a then
                    return { via = "now", kind = "ranged", n = 1 }
                end
                return nil, "blocked"
            end)
            local ok, kp = pcall(AB.kill_plan, t)
            restore()
            assert(ok, tostring(kp))
            assert.are.equal(2, #kp.plan, kp.text)
            assert.are.equal(AB.code(b), kp.plan[1].unit, kp.text)
            assert.are.equal(AB.code(a), kp.plan[2].unit, kp.text)
        end)

        for _, g in ipairs({
            { seed = 7403, p1 = "sigrith", p2 = "morrida", round = 4 },
            { seed = 7404, p1 = "thundersteps", p2 = "vorendal", round = 3 },
        }) do
            it("item 2: every kill_plan step is one reach confirms, both seats (seed " .. g.seed .. ")", function()
                Game.play_one({
                    seed = g.seed,
                    p1 = { seeker = g.p1, level = "hard" },
                    p2 = { seeker = g.p2, level = "hard" },
                    max_rounds = g.round + 1,
                    freeze = function()
                        local x = State.pending_decision
                        return x ~= nil and x.type == "action_choose_action" and (State.round or 1) >= g.round
                    end,
                })
                assert(State.pending_decision, "precondition: an action menu")
                AB = dofile("scripts/agent_bridge/bridge.lua")
                local checked = 0
                for _, seat in ipairs({ "player1", "player2" }) do
                    AB.enter_seat(seat)
                    local ok, err = pcall(function()
                        local other = (seat == "player1") and "player2" or "player1"
                        local targets = ids_of(other)
                        for ti = 1, math.min(#targets, 5) do
                            local t = targets[ti]
                            local kp = AB.kill_plan(t)
                            local moved, moved_list = {}, {}
                            for _, st in ipairs(kp.plan or {}) do
                                local uid = AB.uid_of(st.unit)
                                -- the board this step is judged on: its own `after` steps' units where they ended
                                local back = {}
                                for _, code in ipairs(st.after or {}) do
                                    local m = moved[code]
                                    assert(m, "an ONLY AFTER names an earlier moving step: " .. code)
                                    local mu = State.units[m.uid]
                                    back[m.uid] = mu.position
                                    mu.position = { m.x, 1.1, m.z }
                                end
                                AB._rc = {}
                                local x = nil
                                for _, r in ipairs(AB.reach(uid, true)) do
                                    if r.id == AB.code(t) then
                                        x = r
                                    end
                                end
                                for id, p in pairs(back) do
                                    State.units[id].position = p
                                end
                                assert(x, st.unit .. " lists " .. AB.code(t))
                                -- with no earlier step it depends on, the same way of attacking; after one, an attack
                                local fine
                                if not st.after then
                                    fine = (st.via == "now" and x.now ~= nil)
                                        or (st.via == "charge" and x.charge == true)
                                        or (st.via == "move" and x.after_move ~= nil)
                                        or (#moved_list > 0 and (x.now or x.charge or x.after_move) ~= nil)
                                else
                                    fine = (x.now or x.charge or x.after_move) ~= nil
                                end
                                assert.is_true(
                                    fine,
                                    seat
                                        .. " "
                                        .. st.unit
                                        .. " "
                                        .. st.via
                                        .. " on "
                                        .. AB.code(t)
                                        .. ": "
                                        .. Game.json(x)
                                )
                                checked = checked + 1
                                if st.via ~= "now" and st.x then
                                    moved[st.unit] = { uid = uid, x = st.x, z = st.z }
                                    moved_list[#moved_list + 1] = st.unit
                                end
                            end
                        end
                    end)
                    AB.leave_seat()
                    assert(ok, tostring(err))
                end
                assert.is_true(checked >= 2, "precondition: steps to check (" .. checked .. ")")
            end)
        end

        it(
            "item 4: 'decides the game' only when the defeat changes who wins at the end phase, by both totals",
            function()
                local mine = ids_of("player1")[1]
                local theirs = ids_of("player2")[1]
                local p1, p2 = State.players.player1, State.players.player2
                local u = State.units[mine]
                local worth = Combat.defeat_mastery(u.card_name)
                u.health = 1
                u.attachments = {}
                -- the pilot on 43, the enemy on 39: the enemy reaching 39 + worth (< 43) wins nothing
                p1.mastery, p2.mastery = 43, 40 - worth
                local st = AB.stakes(mine, 5)
                assert.is_true(st.lethal)
                assert.is_nil(st.decides, Game.json(st))
                assert.are.equal("you", st.winner_after)
                assert.are.same({ me = 43, opp = 40 }, st.after)
                -- 38 against 39: the enemy at 39 + worth leads at 40+: decided
                p1.mastery, p2.mastery = 38, 39
                st = AB.stakes(mine, 5)
                assert.is_true(st.decides == true, Game.json(st))
                assert.are.equal("none", st.winner_before)
                assert.are.equal("enemy", st.winner_after)
                -- a lethal hit on a relic carrier at 20-20 decides nothing
                p1.mastery, p2.mastery = 20, 20
                u.attachments = { "Guardian's Aegis" }
                st = AB.stakes(mine, 5)
                assert.is_true(st.carrier == true and st.lethal)
                assert.is_nil(st.decides, Game.json(st))
                -- the carrier's 10 keeps its owner from the win: 41 - 10 against 35 + worth
                p1.mastery, p2.mastery = 41, 35
                st = AB.stakes(mine, 5)
                assert.are.equal("you", st.winner_before)
                assert.is_true(st.decides == true, Game.json(st))
                assert.are.equal(31, st.after.me)
                -- round 9: the view's race says the same as facts (worth, who can attack it), no verdict
                local real_ap = AB.attack_plan
                AB.attack_plan = function(a, t)
                    if a == theirs and t == mine then
                        return { via = "now", kind = "melee", n = 2 }
                    end
                    return nil
                end
                p1.mastery, p2.mastery = 41, 40 - worth
                local okv, v = pcall(AB.view, nil, false)
                AB.attack_plan = real_ap
                assert(okv, tostring(v))
                local dg = nil
                for _, x in ipairs(v.race.opp.defeats or {}) do
                    if x.target == AB.code(mine) then
                        dg = x
                    end
                end
                assert.is_table(dg, Game.json(v.race))
                assert.are.same({ AB.code(theirs) }, dg.by)
                assert.is_true(dg.carrier == true)
                assert.is_nil(dg.winner_after)
                -- a unit worth less than the points the enemy needs is not listed
                p2.mastery = 39 - worth
                u.attachments = {}
                okv, v = pcall(AB.view, nil, false)
                assert(okv, tostring(v))
                for _, x in ipairs(v.race.opp.defeats or {}) do
                    assert.are_not.equal(AB.code(mine), x.target, Game.json(x))
                end
            end
        )

        it(
            "item 9 (round 9): the race is facts: claims the engine allows now, units worth the points needed",
            function()
                State.players.player1.mastery, State.players.player2.mastery = 34, 35
                local v = AB.view(nil, false)
                assert.is_table(v.race)
                for _, side in ipairs({ "me", "opp" }) do
                    local r = v.race[side]
                    assert.is_table(r, side)
                    assert.are.equal(40 - r.mastery, r.need)
                    assert.is_nil(r.expected)
                    assert.is_nil(r.best)
                    for _, k in ipairs(r.defeats) do
                        local tid = AB.uid_of(k.target)
                        -- amended S166 (round 16, review13d H2): at a shared short Refresh a defeat that puts the
                        -- side ahead there is listed too (`at_refresh`, against `decided_at.need`)
                        local need_k = (k.at_refresh and r.decided_at) and r.decided_at.need or r.need
                        assert.is_true(Combat.defeat_mastery(State.units[tid].card_name) >= need_k, Game.json(k))
                        AB._rc = {}
                        for _, code in ipairs(k.by) do
                            assert.truthy(AB.attack_plan(AB.uid_of(code), tid), code .. " on " .. k.target)
                        end
                        assert.are.equal((side == "me") and "player2" or "player1", State.units[tid].owner)
                    end
                    for _, c in ipairs(r.claims) do
                        assert.is_true(#c.by > 0)
                        for _, code in ipairs(c.by) do
                            assert.is_true(Endgame.can_claim_relic(AB.uid_of(code), c.husk).valid)
                        end
                    end
                end
            end
        )

        it(
            "item 6: Heal with every ally at full health and Pray with nobody near are flagged as doing nothing",
            function()
                local priest = nil
                for _, uid in ipairs(ids_of("player1")) do
                    if EffectRegistry.has_skill(uid, "Heal") and EffectRegistry.has_skill(uid, "Pray") then
                        priest = priest or uid
                    end
                end
                assert(priest, "precondition: a unit with Heal and Pray")
                for _, uid in ipairs(ids_of("player1")) do
                    local u = State.units[uid]
                    u.health = u.max_health or u.health
                end
                assert.truthy(AB.skill_useless(priest, "Heal"), "every ally at full health")
                local pu = State.units[priest]
                local near = nil
                for _, uid in ipairs(ids_of("player1")) do
                    if uid ~= priest and APSkills.is_valid_target(priest, "Heal", uid) then
                        near = near or uid
                    end
                end
                near = near or priest
                State.units[near].health = State.units[near].health - 1
                assert.is_nil(AB.skill_useless(priest, "Heal"))
                -- Pray: no other own ally within 6"
                clear_board({ [priest] = true })
                pu.position = { 0, 1.1, 0 }
                assert.truthy(AB.skill_useless(priest, "Pray"))
                local other = ids_of("player1")[1] == priest and ids_of("player1")[2] or ids_of("player1")[1]
                State.units[other].position = { Movement.to_tts(3), 1.1, 0 }
                assert.is_nil(AB.skill_useless(priest, "Pray"))
            end
        )

        it("item 6: a menu lists moves when the bot lists none; a SPD bonus spell warns per own target only", function()
            local uid = State.current_activation.unit_id
            local item = { pk = "player1", decision = d }
            local real = Bot.answers
            Bot.answers = function()
                return { { value = "end", label = "end activation" } }
            end
            local pl = State.players.player1
            local hand0, echo0 = pl.hand, pl.echo
            pl.hand = { "Forced March" }
            pl.echo = 20
            local ok, out = pcall(AB.options, item)
            Bot.answers = real
            assert(ok, tostring(out))
            local moves = 0
            for _, o in ipairs(out) do
                if o.kind == "move" then
                    moves = moves + 1
                    if o.send and o.send.destination then
                        assert.is_true(Movement.validate_move(uid, o.send.destination).valid, o.label)
                    end
                end
            end
            assert.is_true(moves >= 2, Game.json(out))
            local cast = false
            for _, o in ipairs(out) do
                cast = cast or (o.kind == "spell" and o.card == "Forced March")
            end
            if cast then
                assert.is_nil((AB.cur.cast_warning or {})["Forced March"], "no card-level warning: it may hit an enemy")
                for code in pairs((AB.cur.cast_target_warn or {})["Forced March"] or {}) do
                    assert.are.equal("M", code:sub(1, 1), "a warning names an own target only")
                end
            end
            pl.hand, pl.echo = hand0, echo0
            local per = AB.cast_target_warnings(uid, "Forced March") or {}
            for code in pairs(per) do
                assert.are.equal("M", code:sub(1, 1))
            end
            for _, eid in ipairs(ids_of("player2")) do
                assert.is_nil(per[AB.code(eid)])
            end
        end)

        it("item 6: a spell aimed into the opponent's face-up discard is probed (Spell Plunder)", function()
            local def = Spells.DEFINITIONS["Spell Plunder"]
            local p2 = State.players.player2
            local d0 = p2.discard
            p2.discard = {}
            assert.is_false(AB.spell_has_targets("player1", def))
            p2.discard = { "Forced March" }
            assert.is_true(AB.spell_has_targets("player1", def))
            p2.discard = d0
        end)

        it("item 7: Protection absorbers lower the kill chance; Tempest's line names own units on it", function()
            -- absorbers take the first hits of each step while their health lasts
            local sw = {}
            for i = 1, 6 do
                sw[i] = {
                    p = { crit_hit = 0, hit = 1, graze = 0, crit_graze = 0 },
                    dmg = { crit_hit = 0, hit = 3, graze = 0, crit_graze = 0 },
                    step = math.ceil(i / 2),
                }
            end
            assert.are.equal(1, AB.swings_kill(sw, 1))
            assert.are.equal(0, AB.swings_kill_absorbed(sw, 1, 2, 30))
            -- a pool of 5 health: the second absorbed hit overflows 1 onto the target
            assert.are.equal(1, AB.swings_kill_absorbed(sw, 1, 2, 5))
            -- one absorb per step: the second swing of each step lands
            assert.are.equal(1, AB.swings_kill_absorbed(sw, 1, 1, 30))
            -- Tempest Scepter: a unit on the line between the shooter and its target
            local a = ids_of("player2")[1]
            local mine = ids_of("player1")
            local t, mid = mine[1], mine[2]
            clear_board({ [a] = true, [t] = true, [mid] = true })
            State.units[a].position = { -6, 1.1, 0 }
            State.units[t].position = { 6, 1.1, 0 }
            State.units[mid].position = { 0, 1.1, 0.2 }
            assert.are.same({}, AB.tempest_line(a, t))
            State.units[a].attachments = { "Tempest Scepter" }
            assert.are.same({ mid }, AB.tempest_line(a, t))
            AB.enter_seat("player2")
            local note = AB.tempest_note(a, t)
            AB.leave_seat()
            assert.truthy(note and note:find(AB.code(mid), 1, true), tostring(note))
            -- a Protection holder next to the target is named by odds and kill_plan
            local knight = nil
            for _, uid in ipairs(ids_of("player1")) do
                if EffectRegistry.has_skill(uid, "Protection") and uid ~= t then
                    knight = knight or uid
                end
            end
            if knight then
                local tr = Movement.base_radius_of(t) + Movement.base_radius_of(knight) + 0.2
                State.units[knight].position = { 6 + Movement.to_tts(tr), 1.1, 0 }
                Engagement.update()
                local abs = AB.protection_absorbers(t)
                assert.are.equal(knight, abs[1] and abs[1].uid)
            end
        end)

        it(
            "item 8: own Seeker / Legacy read 'your', rank in traits, Death Throes names the units it would hit",
            function()
                for _, e in ipairs(AB.public_extenders("player1")) do
                    assert.is_nil(e.from:find("their", 1, true), e.from)
                end
                for _, e in ipairs(AB.public_extenders("player2")) do
                    assert.is_nil(e.from:find("your", 1, true), e.from)
                end
                local uid = ids_of("player1")[1]
                local rank = CARD_DB[State.units[uid].card_name].rank
                if rank then
                    assert.are.equal(rank, AB.traits(uid)[1])
                end
                -- Death Throes on an enemy next to one of mine
                local e = ids_of("player2")[1]
                local m = ids_of("player1")[1]
                local real = EffectRegistry.has_skill
                EffectRegistry.has_skill = function(id, name)
                    if id == e and name == "Death Throes" then
                        return 3
                    end
                    return real(id, name)
                end
                local ep = State.units[e].position
                local gap = Movement.base_radius_of(e) + Movement.base_radius_of(m) + 1
                State.units[m].position = { ep[1] + Movement.to_tts(gap), 1.1, ep[3] }
                State.units[m].health = 2
                local ok, dt = pcall(AB.death_throes, e)
                EffectRegistry.has_skill = real
                assert(ok, tostring(dt))
                assert.are.equal(3, dt.level)
                assert.truthy(dt.text:find("YOURS ", 1, true), dt.text)
                assert.truthy(dt.text:find(AB.code(m) .. " LETHAL", 1, true), dt.text)
                local found = false
                for _, x in ipairs(dt.mine) do
                    found = found or x == AB.code(m) .. " LETHAL"
                end
                assert.is_true(found, Game.json(dt))
            end
        )

        it("item 8: a skill the bot labels with its target is one option per target, plus the plain skill", function()
            local uid = State.current_activation.unit_id
            local mine = ids_of("player1")
            local real = Bot.answers
            Bot.answers = function()
                return {
                    { value = { action = "skill", skill_name = "Heal" }, label = "skill Heal " .. mine[1] },
                    { value = { action = "skill", skill_name = "Heal" }, label = "skill Heal " .. mine[2] },
                    { value = "end", label = "end activation" },
                }
            end
            local ok, out = pcall(AB.options, { pk = "player1", decision = d })
            Bot.answers = real
            assert(ok, tostring(out))
            local named = {}
            for _, o in ipairs(out) do
                if o.kind == "skill" and o.then_target then
                    named[#named + 1] = o.target
                    assert.truthy(o.label:find("^skill Heal on " .. o.target), o.label)
                end
            end
            assert.are.same({ AB.code(mine[1]), AB.code(mine[2]) }, named)
            local _ = uid
        end)
    end)

    describe("round 11: the agent bridge's round 9 (review6: cut the forecasts, stop flagged moves)", function()
        local AB
        before_each(function()
            Game.play_one({
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard" },
                p2 = { seeker = "thundersteps", level = "hard" },
                max_rounds = 4,
                freeze = function()
                    local x = State.pending_decision
                    return x ~= nil
                        and x.type == "action_choose_action"
                        and x.player_key == "player1"
                        and (State.round or 1) >= 2
                end,
            })
            assert(State.pending_decision, "the game reached player1's action menu")
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player1",
                log = {},
                offered = function(_, list)
                    return list
                end,
            })
            AB = dofile("scripts/agent_bridge/bridge.lua")
            AB._rc = {}
        end)
        after_each(function()
            if AB then
                AB._rc = nil
            end
        end)

        local function ids_of(pk)
            local out = {}
            for uid, u in pairs(State.units) do
                if u.owner == pk and u.position and (u.health or 1) > 0 then
                    out[#out + 1] = uid
                end
            end
            table.sort(out)
            return out
        end

        local function clear_board(keep)
            local n1, n2 = 0, 0
            for uid, u in pairs(State.units) do
                if not keep[uid] and u.position then
                    if u.owner == "player1" then
                        n1 = n1 + 1
                        u.position = { -13.5 + (n1 % 3) * 1.9, 1.1, -13.5 + math.floor(n1 / 3) * 1.9 }
                    else
                        n2 = n2 + 1
                        u.position = { 13.5 - (n2 % 3) * 1.9, 1.1, 13.5 - math.floor(n2 / 3) * 1.9 }
                    end
                end
            end
            Engagement.update()
        end

        -- merge of main into setup play: the bot's default setup now stands a husk in the middle of the board
        -- (husk_1 at (1, 0) on this seed), across the line the scenarios below were laid on (the move and the pull
        -- were stopped by it). A scenario is laid where its base of `r` inches at every point of `offs` (table units,
        -- from the scenario's origin) and along the lines between them is clear of terrain, husks and every unit but
        -- `keep`: the origin itself first, then nearby. Returns the origin's x, z.
        local function open_lane(r, offs, keep)
            local step = Movement.to_tts(0.25)
            local function clear(x, z)
                local p = { x, 1.1, z }
                return Movement.base_in_bounds(p, r)
                    and not Terrain.circle_overlaps_region(p, r + 0.3, { tall = true, short = true })
                    and not Movement.position_blocked_by_model(p, r + 0.2, keep)
            end
            for _, cz in ipairs({ 0, -2, 2, -4, 4, -6, 6 }) do
                for _, cx in ipairs({ 0, -2, 2, -4, 4, -6, 6 }) do
                    local fine = true
                    for i = 1, #offs do
                        local a, b = offs[i], offs[math.min(i + 1, #offs)]
                        local len = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2)
                        local n = math.max(1, math.ceil(len / step))
                        for k = 0, n do
                            local t = k / n
                            fine = fine and clear(cx + a[1] + (b[1] - a[1]) * t, cz + a[2] + (b[2] - a[2]) * t)
                        end
                    end
                    if fine then
                        return cx, cz
                    end
                end
            end
            return nil
        end

        ---The engine's own draw rule, run: `extra` effect draws now (Phases._draw_card), then one Refresh draw of
        ---Config.CARDS_DRAWN_PER_REFRESH per round from `first` on, until a draw fails. The round whose Refresh comes
        ---up short (nil: an extra draw already lost), measured on the engine's deck, never on a formula.
        local function simulate(pk, n, extra, first)
            local pl = State.players[pk]
            local saved_deck, saved_hand, saved_flag = pl.deck, pl.hand, pl.deck_empty_loss
            local real_loss = Endgame.check_immediate_loss
            Endgame.check_immediate_loss = function() end
            local deck = {}
            for i = 1, n do
                deck[i] = "Knight of Astaris"
            end
            pl.deck, pl.hand, pl.deck_empty_loss = deck, {}, nil
            local short, lost = nil, false
            local ok, err = pcall(function()
                for _ = 1, extra do
                    if not Phases._draw_card(pk) then
                        lost = true
                        return
                    end
                end
                for r = first, first + 40 do
                    -- the refresh's own pre-check for one seat: fewer than the draw needs is short
                    if #pl.deck < Config.CARDS_DRAWN_PER_REFRESH then
                        short = r
                        return
                    end
                    for _ = 1, Config.CARDS_DRAWN_PER_REFRESH do
                        assert(Phases._draw_card(pk), "a refresh draw failed on a deck the pre-check passed")
                    end
                end
            end)
            Endgame.check_immediate_loss = real_loss
            pl.deck, pl.hand, pl.deck_empty_loss = saved_deck, saved_hand, saved_flag
            assert(ok, tostring(err))
            return short, lost
        end

        it("item 6: one deck-clock formula for both seats, the engine's draw rule, decks 0 to 30", function()
            local round = 4
            for _, phase in ipairs({ "action", "setup" }) do
                -- fix round 12b (review9 B16 (10)): amended. The next Refresh is the next round's in setup too:
                -- round 1 has no Refresh (game_sequence.md, "Round 1 skips the refresh phase"), so the old setup arm
                -- (first = round) asserted the off-by-one the review measured (R12 in setup, R13 at deploy)
                local first = round + 1
                for n = 0, 30 do
                    for extra = 0, 3 do
                        for _, pk in ipairs({ "player1", "player2" }) do
                            local want, lost = simulate(pk, n, extra, first)
                            local got, earlier, on_draw = AB.short_round(n, extra, round, phase)
                            if lost then
                                assert.is_true(on_draw == true, n .. "/" .. extra)
                            else
                                assert.are.equal(want, got, pk .. " deck " .. n .. " extra " .. extra .. " " .. phase)
                                -- `earlier` extra draws bring it one Refresh earlier (or lose on the draw itself, a
                                -- deck that runs out before the next Refresh), one fewer does not
                                local w2, l2 = simulate(pk, n, extra + earlier, first)
                                local w1 = simulate(pk, n, extra + earlier - 1, first)
                                if not l2 then
                                    assert.are.equal(want - 1, w2, "deck " .. n .. " + " .. earlier)
                                end
                                assert.are.equal(want, w1, "deck " .. n .. " + " .. (earlier - 1))
                            end
                        end
                    end
                end
            end
            -- review6 c1: an even deck of 12 in round 6 is short at R13 (the R7..R12 Refreshes draw all 12), for the
            -- seat's own clock and the other seat's alike
            State.round, State.current_phase = 6, "action"
            local p1, p2 = State.players.player1, State.players.player2
            local d1, d2 = p1.deck, p2.deck
            p1.deck, p2.deck = {}, {}
            for i = 1, 12 do
                p1.deck[i], p2.deck[i] = "Knight of Astaris", "Knight of Astaris"
            end
            local c1, c2 = AB.clock("player1"), AB.clock("player2")
            p1.deck, p2.deck = d1, d2
            assert.are.equal(13, c1.me.short_round)
            assert.are.equal(13, c1.opp.short_round)
            assert.are.equal(13, c2.me.short_round)
            assert.are.equal(13, c2.opp.short_round)
            assert.are.equal("both", c1.first_short)
            assert.is_nil(c1.me.short_round_with_extra)
        end)

        it("item 8: Overwatch at a landing is the engine's own reaction, exactly, and a move into it stops", function()
            local mover = State.current_activation.unit_id
            local holder = ids_of("player2")[1]
            clear_board({ [mover] = true, [holder] = true })
            local m, h = State.units[mover], State.units[holder]
            h.exhausted = false
            EffectRegistry.grant_skill(holder, { skill_name = "Overwatch", source_id = "spec_r9_ow", level = 2 })
            local rm, rh = Movement.base_radius_of(mover), Movement.base_radius_of(holder)
            local mx = Movement.to_tts(rm + rh + 4.5)
            local ox, oz = open_lane(math.max(rm, rh), { { 0, 0 }, { mx, 0 }, { mx, Movement.to_tts(3) } }, {
                [mover] = true,
                [holder] = true,
            })
            assert(ox, "precondition: an open lane for the move")
            h.position = { ox, 1.1, oz }
            m.position = { ox + mx, 1.1, oz }
            -- the landing 0.6" from the holder's rim: inside "nearby" whatever its RNG
            local dest = { ox + Movement.to_tts(rm + rh + 0.6), 1.1, oz }
            local far = { ox + mx, 1.1, oz + Movement.to_tts(3) }
            Engagement.update()
            local v = Movement.validate_move(mover, dest)
            assert(v.valid, "precondition: the move is legal: " .. tostring(v.reason))
            local ow = AB.overwatch_at(mover, dest)
            assert.are.equal(1, #ow)
            assert.are.equal(holder, ow[1].holder)
            local lines = AB.overwatch_lines(ow)
            assert.truthy(lines[1]:find(AB.code(holder) .. " Overwatch, 1 reaction shot", 1, true), lines[1])
            -- the shot's odds: the holder's own attack profile on the mover AT the landing, +2 POW on every damaging
            -- class (the handler's pow_mod)
            local m0 = m.position
            m.position = dest
            Bot.eval_reset()
            local base = Bot.attack_profile(holder, mover, ow[1].kind)
            m.position = m0
            assert.is_table(base)
            for _, cls in ipairs({ "hit", "graze", "crit_hit" }) do
                local b = base.dmg[cls] or 0
                assert.are.equal((b > 0) and (b + 2) or 0, ow[1].pr.dmg[cls], cls)
            end
            -- what is said is what the engine does: the real move raises the holder's overwatch prompt
            local seen = nil
            local real = State.enqueue_decision
            State.enqueue_decision = function(x)
                if type(x) == "table" and x.type == "overwatch" then
                    seen = x.unit_id
                end
                return real(x)
            end
            local stops = AB.move_stops(mover, dest, { kind = "move", moved = 3.9 })
            assert.truthy(AB.stop_texts(stops):find("Overwatch reach of " .. AB.code(holder), 1, true))
            State.resolve_decision({ action = "move", destination = dest })
            State.enqueue_decision = real
            assert.are.equal(holder, seen)
            -- an exhausted holder never reacts (the shot exhausts it): neither said nor raised
            h.exhausted = true
            assert.are.equal(0, #AB.overwatch_at(mover, far))
            assert.are.equal(0, #AB.overwatch_at(mover, dest))
        end)

        it("item 8: a landing outside every refreshed holder's band raises no Overwatch, said and done", function()
            local mover = State.current_activation.unit_id
            local holder = ids_of("player2")[1]
            clear_board({ [mover] = true, [holder] = true })
            local m, h = State.units[mover], State.units[holder]
            h.exhausted = false
            EffectRegistry.grant_skill(holder, { skill_name = "Overwatch", source_id = "spec_r9_ow2", level = 2 })
            h.position = { 0, 1.1, 0 }
            local okr, rng = pcall(Combat.effective_stat, holder, "rng")
            rng = (okr and tonumber(rng)) or 0
            local rm, rh = Movement.base_radius_of(mover), Movement.base_radius_of(holder)
            local out = math.max(1, rng) + 1.5
            h.position = { -12, 1.1, 0 }
            m.position = { -12 + Movement.to_tts(rm + rh + out + 2), 1.1, 0 }
            local dest = { -12 + Movement.to_tts(rm + rh + out), 1.1, 0 }
            Engagement.update()
            local vm = Movement.validate_move(mover, dest)
            assert(vm.valid, "precondition: the move is legal: " .. tostring(vm.reason) .. " rng " .. rng)
            assert.are.equal(0, #AB.overwatch_at(mover, dest))
            local seen = nil
            local real = State.enqueue_decision
            State.enqueue_decision = function(x)
                if type(x) == "table" and x.type == "overwatch" then
                    seen = x.unit_id
                end
                return real(x)
            end
            State.resolve_decision({ action = "move", destination = dest })
            State.enqueue_decision = real
            assert.is_nil(seen)
        end)

        it("item 7: the move stops, each by its own fact, and none where it does not apply", function()
            local mover = State.current_activation.unit_id
            local enemy = ids_of("player2")[1]
            clear_board({ [mover] = true, [enemy] = true })
            local m, e = State.units[mover], State.units[enemy]
            m.position = { -6, 1.1, 0 }
            e.position = { 6, 1.1, 0 }
            Engagement.update()
            local function stay(p)
                local ok, _, st = pcall(Bot.hazard_cost, mover, m.position, nil, p)
                return ok and (tonumber(st) or 0) or 0
            end
            -- an open point (no Hazardous terrain there) and, when the board has one, a Hazardous one
            local open, wet = nil, nil
            for gx = -12, 0, 2 do
                for gz = -12, 12, 2 do
                    local p = { gx, 1.1, gz }
                    if stay(p) > 0 then
                        wet = wet or p
                    else
                        open = open or p
                    end
                end
            end
            assert(open, "precondition: an open point")
            local function has(st, what)
                return AB.stop_texts(st):find(what, 1, true) ~= nil
            end
            if wet then
                assert.is_true(has(AB.move_stops(mover, wet, { kind = "move", moved = 2 }), "ends in Hazardous"))
            end
            -- the detour: more than 1.5x the straight line AND at least 2" longer
            assert.is_true(has(AB.move_stops(mover, open, { kind = "move", route = 20.6, straight = 4 }), "by path"))
            assert.is_true(has(AB.move_stops(mover, open, { kind = "move", route = 6.5, straight = 4 }), "by path"))
            assert.is_false(has(AB.move_stops(mover, open, { kind = "move", route = 5.9, straight = 4 }), "by path"))
            assert.is_false(has(AB.move_stops(mover, open, { kind = "move", route = 3, straight = 1.5 }), "by path"))
            -- a paid move under half an inch; a free one never
            assert.is_true(has(AB.move_stops(mover, open, { kind = "move", moved = 0.2 }), "moves only 0.2"))
            assert.is_false(has(AB.move_stops(mover, open, { kind = "move", moved = 0.6 }), "moves only"))
            assert.is_false(has(AB.move_stops(mover, open, { kind = "move", moved = 0.2, free = true }), "moves only"))
            -- ending engaged: the enemy's free hit, unless it is the enemy the move is made to fight in melee
            local rm, re = Movement.base_radius_of(mover), Movement.base_radius_of(enemy)
            local adj = { 6 - Movement.to_tts(rm + re + 0.4), 1.1, 0 }
            local st = AB.move_stops(mover, adj, { kind = "move", moved = 3 })
            assert.is_true(has(st, "ends engaged with " .. AB.code(enemy)), AB.stop_texts(st))
            assert.is_false(has(AB.move_stops(mover, adj, { kind = "move", moved = 3, target = enemy }), "engaged"))
            -- the engine's own list: what the engine would offer as a free hit when it moves away from there
            local old = m.position
            m.position = adj
            Engagement.update()
            local rets = Engagement.get_retaliators(mover, "move")
            local rr = Engagement.get_retaliators(mover, "ranged_attack")
            m.position = old
            Engagement.update()
            assert.is_true(#rets + #rr >= 1, "the engine offers it a free hit there")
            -- and the stop says when: on a move away only when the engine's move list has it (Nimble has none)
            assert.are.equal(
                #rets > 0,
                has(st, "moves away"),
                AB.stop_texts(st) .. " | move " .. #rets .. " ranged " .. #rr
            )
            -- a charge ends engaged by design: no adjacency stop for it
            assert.is_false(has(AB.move_stops(mover, adj, { kind = "charge", target = enemy }), "engaged"))
            -- nothing at an open point
            local none = AB.move_stops(mover, open, { kind = "move", moved = 2 })
            assert.are.equal(0, #none, table.concat(none, " | "))
        end)

        it("item 9: a spell preview reads the card's rider from its definition and names Spell Immunity", function()
            local target = ids_of("player2")[1]
            local def = Spells.DEFINITIONS["Liastrum Discharge"]
            local act = State.current_activation
            act.hits_scored_against = act.hits_scored_against or {}
            act.hits_scored_against[target] = nil
            local dmg, rider = AB.spell_dmg_for(def, target)
            assert.are.equal(def.base_damage, dmg)
            assert.truthy(rider:find("no hit scored against it this activation yet", 1, true), rider)
            act.hits_scored_against[target] = 1
            dmg = AB.spell_dmg_for(def, target)
            assert.are.equal(def.enhanced_damage, dmg)
            -- the menu text says the same, and a Spell Immunity target is named
            EffectRegistry.grant_skill(target, { skill_name = "Spell Immunity", source_id = "spec_r9_si" })
            local out = { { target = AB.code(target), label = "target" } }
            AB.spell_target_damage({
                pk = "player1",
                decision = { type = "action_select_spell_target", context = { card_name = "Liastrum Discharge" } },
            }, out)
            assert.truthy(out[1].text:find("of " .. def.enhanced_damage, 1, true), out[1].text)
            assert.truthy(out[1].text:find("SPELL IMMUNITY", 1, true), out[1].text)
            act.hits_scored_against[target] = nil
        end)

        it("item 11: a swift window says what opened it and what Arcane Mirroring would copy there", function()
            local enemy = ids_of("player2")[1]
            local w = AB.swift_window({ pk = "player1" }, {
                window_type = "action_resolved",
                available_swifts = { "Arcane Mirroring" },
                trigger_context = { actor_id = enemy, action_type = "move", destination = { 1, 1.1, 2 }, ap_cost = 1 },
            })
            assert.are.equal("move", w.kind)
            assert.truthy(w.text:find("a plain move", 1, true), w.text)
            assert.truthy(w.text:find(AB.code(enemy) .. " moved", 1, true), w.text)
            local mine = ids_of("player1")[1]
            local w2 = AB.swift_window({ pk = "player1" }, {
                window_type = "attack_declared",
                trigger_context = { target_id = mine },
            })
            assert.are.equal("attack", w2.kind)
            assert.is_true(w2.mine == true)
        end)

        it("item 10: every pull distance is listed, each with where the engine stops it", function()
            local mover = State.current_activation.unit_id
            local enemy = ids_of("player2")[1]
            clear_board({ [mover] = true, [enemy] = true })
            local r = math.max(Movement.base_radius_of(mover), Movement.base_radius_of(enemy))
            local ox, oz = open_lane(r, { { -3, 0 }, { 3, 0 } }, { [mover] = true, [enemy] = true })
            assert(ox, "precondition: an open lane for the pull")
            State.units[mover].position = { ox - 3, 1.1, oz }
            State.units[enemy].position = { ox + 3, 1.1, oz }
            local opts = AB.full_options({
                pk = "player1",
                decision = {
                    type = "pull_decision",
                    player_key = "player1",
                    context = { bearer_id = mover, target_id = enemy, max_inches = 3, standoff = 0 },
                },
            })
            -- amended S166 (round 16, review13b F17 / D11): the giving-up row (no pull) is listed last
            assert.are.equal(4, #opts)
            assert.are.same({ distance = 0 }, opts[4].send)
            assert.are.same({ distance = 3 }, opts[3].send)
            assert.truthy(opts[4].label:find("no pull", 1, true))
            assert.truthy(opts[3].label:find('^pull 3"'), opts[3].label)
        end)

        it("item 10: Call Spellbound with nothing to find, Overwhelm with no target, are named useless", function()
            local uid = State.current_activation.unit_id
            local pl = State.players.player1
            local saved = pl.deck
            pl.deck = { "Knight of Astaris", "Knight of Astaris" }
            local why = AB.skill_useless(uid, "Call Spellbound")
            assert.truthy(why and why:find("no Spellbound unit", 1, true), tostring(why))
            pl.deck = { "Knight of Astaris", "Arcane Sentinel" }
            assert.is_nil(AB.skill_useless(uid, "Call Spellbound"))
            pl.deck = saved
            clear_board({ [uid] = true })
            -- the engine's attack check decides: from the far corner no enemy is in reach (then useless), and the
            -- verdict always agrees with that check
            State.units[uid].position = { -14, 1.1, -14 }
            Engagement.update()
            local any = false
            for _, eid in ipairs(AB.enemy_ids("player1")) do
                any = any or AB.attack_ok_from(uid, eid, nil, "ranged")
            end
            local w = AB.skill_useless(uid, "Overwhelm")
            if any then
                assert.is_nil(w)
            else
                assert.truthy(w and w:find("no enemy in ranged reach", 1, true), tostring(w))
            end
            assert(not any, "precondition: no enemy in ranged reach from the far corner")
        end)

        it(
            "item 10: Pact of Demise's targets are the engine's walk: no Seeker ally, the enemy's rank or lower",
            function()
                local def = Spells.DEFINITIONS["Pact of Demise"]
                local rank = Config.RANK_ORDER or {}
                local own, foe = {}, {}
                for _, uid in ipairs(ids_of("player1")) do
                    own[#own + 1] = uid
                end
                for _, uid in ipairs(ids_of("player2")) do
                    foe[#foe + 1] = uid
                end
                local function r(uid)
                    return rank[(CARD_DB[State.units[uid].card_name] or {}).rank] or 1
                end
                -- a pair the walk must refuse: an own unit engaged only with an enemy of a HIGHER rank (or a Seeker)
                -- the own Seeker first (review6 c16's case: the walk's old local filter let a Seeker ally
                -- through), then an ally of a lower rank than the enemy
                local ally, enemy = nil, nil
                for _, a in ipairs(own) do
                    if (CARD_DB[State.units[a].card_name] or {}).card_type == "seeker" and not ally then
                        ally, enemy = a, foe[1]
                    end
                end
                for _, a in ipairs(own) do
                    for _, e in ipairs(foe) do
                        if not ally and r(e) > r(a) then
                            ally, enemy = a, e
                        end
                    end
                end
                assert(ally, "precondition: an own unit with a higher-rank enemy, or the own Seeker")
                clear_board({ [ally] = true, [enemy] = true })
                local au, eu = State.units[ally], State.units[enemy]
                au.position = { 0, 1.1, 0 }
                eu.position =
                    { Movement.to_tts(Movement.base_radius_of(ally) + Movement.base_radius_of(enemy) + 0.3), 1.1, 0 }
                Engagement.update()
                assert(Engagement.is_engaged_with(ally, enemy), "precondition: engaged")
                assert.is_false(AB.spell_has_targets("player1", def))
            end
        )
    end)

    describe("round 12: the agent bridge's round 10 (review7)", function()
        local AB
        before_each(function()
            Game.play_one({
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard" },
                p2 = { seeker = "thundersteps", level = "hard" },
                max_rounds = 3,
                freeze = function()
                    local x = State.pending_decision
                    return x ~= nil
                        and x.type == "action_choose_action"
                        and x.player_key == "player1"
                        and (State.round or 1) >= 2
                end,
            })
            assert(State.pending_decision, "the game reached player1's action menu")
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player1",
                log = {},
                offered = function(_, list)
                    return list
                end,
            })
            AB = dofile("scripts/agent_bridge/bridge.lua")
            AB._rc = {}
        end)
        after_each(function()
            if AB then
                AB._rc = nil
            end
        end)

        local function ids_of(pk)
            local out = {}
            for uid, u in pairs(State.units) do
                if u.owner == pk and u.position and (u.health or 1) > 0 then
                    out[#out + 1] = uid
                end
            end
            table.sort(out)
            return out
        end

        ---Every other unit far off in the corners; `a` at the centre and `e` just engaged with it.
        local function pair(a, e)
            local n1, n2 = 0, 0
            for uid, u in pairs(State.units) do
                if uid ~= a and uid ~= e and u.position then
                    if u.owner == "player1" then
                        n1 = n1 + 1
                        u.position = { -13.5 + (n1 % 3) * 1.9, 1.1, -13.5 + math.floor(n1 / 3) * 1.9 }
                    else
                        n2 = n2 + 1
                        u.position = { 13.5 - (n2 % 3) * 1.9, 1.1, 13.5 - math.floor(n2 / 3) * 1.9 }
                    end
                end
            end
            State.units[a].position = { 0, 1.1, 0 }
            State.units[e].position =
                { Movement.to_tts(Movement.base_radius_of(a) + Movement.base_radius_of(e) + 0.3), 1.1, 0 }
            Engagement.update()
        end

        local function value_of(o)
            if o.send ~= nil then
                return o.send
            end
            local a = o.i and AB.cur.list and AB.cur.list[o.i]
            return a and a.value
        end

        it("item 1: Onslaught takes one target three times, Spirit Master refuses one alone", function()
            local uid = State.current_activation.unit_id
            local eid = ids_of("player2")[1]
            pair(uid, eid)
            EffectRegistry.grant_skill(uid, { skill_name = "Onslaught", source_id = "spec_r10_on", level = 1 })
            local def = APSkills.DEFINITIONS.Onslaught
            -- the menu says the picker's shape, for core.py's step
            local on = nil
            for _, o in ipairs(AB.options({ pk = "player1", decision = State.pending_decision })) do
                if o.kind == "skill" and o.skill == "Onslaught" then
                    on = o
                end
            end
            assert(on, "precondition: Onslaught is on the menu with an engaged enemy")
            assert.are.same({ max = 3, min = 1, distinct = false }, on.multi)
            -- the engine's picker: a target repeated three times is one answer, and it reaches the skill as three
            local picked = nil
            local real = Phases._action_skill
            Phases._action_skill = function(_, _, p)
                picked = p
            end
            Phases._prompt_skill_target(uid, "Onslaught", def)
            local d = State.pending_decision
            assert.are.equal("action_select_skill_target", d.type)
            assert.are.equal(3, d.context.max_targets)
            assert.is_false(d.context.distinct)
            local ok = pcall(State.resolve_decision, { targets = { eid, eid, eid } })
            Phases._action_skill = real
            assert.is_true(ok)
            assert.are.same({ eid, eid, eid }, picked)
            -- a different-targets picker (Spirit Master, Sweep) refuses one target alone (review7 c12's "wrong number
            -- of targets"); two different units pass, in either order
            local sm = APSkills.DEFINITIONS["Spirit Master"].multi_target
            local ctx = {
                valid_targets = { { unit_id = uid }, { unit_id = eid } },
                max_targets = sm.max,
                min_targets = sm.min,
                distinct = sm.distinct,
            }
            local _, why = Phases._skill_answer_refusal(ctx, { target_id = eid })
            assert.are.equal("wrong number of targets", why)
            local p2, why2 = Phases._skill_answer_refusal(ctx, { targets = { eid, uid } })
            assert.is_nil(why2)
            assert.are.same({ eid, uid }, p2)
        end)

        it("item 2: the bid prompt's facts are public ones: own highest card, the enemy's revealed bids", function()
            AB.install_claim_log()
            local p1, p2 = State.players.player1, State.players.player2
            local h1, h2, d1, d2 = p1.hand, p2.hand, p1.deck, p2.deck
            p1.hand = { "Knight of Astaris", "Feral Gauntlets" }
            local secret = "Thrice Murdered"
            p2.hand = { secret, secret }
            -- a revealed enemy bid, as the engine banishes it
            Events.fire("on_card_banished", { player_key = "player2", card_name = "Feral Gauntlets", source = "bid" })
            p1.deck = { "Knight of Astaris", "Knight of Astaris" }
            p2.deck = { "Knight of Astaris", "Knight of Astaris" }
            local text = AB.bid_facts("player1")
            local dd = { type = "initiative_bid_challenger", player_key = "player1", context = {} }
            local info = AB.prompt_info({ pk = "player1", kind = "decision", decision = dd }, dd, {}, {})
            p1.hand, p2.hand, p1.deck, p2.deck = h1, h2, d1, d2
            local hi, hc = nil, -1
            for _, c in ipairs({ "Feral Gauntlets", "Knight of Astaris" }) do
                local cost = CARD_DB[c].echo_cost
                if cost > hc then
                    hi, hc = c, cost
                end
            end
            assert.truthy(text:find("your highest bid card: " .. hi .. " (" .. hc .. ")", 1, true), text)
            -- S164 (amended, review12d D12): one revealed bid is said as one, never "1, highest"
            assert.truthy(text:find("the enemy's 1 revealed bid this game: Feral Gauntlets", 1, true), text)
            assert.truthy(text:find("enemy hand 2 cards (hidden)", 1, true), text)
            -- decks of 2: the next Refresh after this round's completes, the one after comes up short for both
            assert.truthy(text:find("initiative bids before it: R" .. State.round, 1, true), text)
            assert.truthy(text:find("more mastery wins, equal is a draw", 1, true), text)
            assert.falsy(text:find(secret, 1, true), "the enemy's hand is never named")
            assert.truthy(info:find("BID FACTS:", 1, true), info)
        end)

        it("item 3: the setup bid restates the corner stakes, the husks nearer each corner", function()
            local dd = { type = "setup_bid", player_key = "player1", context = {} }
            local info = AB.prompt_info({ pk = "player1", kind = "decision", decision = dd }, dd, {}, {})
            assert.truthy(info:find("AT STAKE: the winner picks the corner OR round-1 initiative", 1, true), info)
            local hs = 0
            for _, h in pairs(State.husks or {}) do
                hs = hs + ((h.active ~= false and h.position) and 1 or 0)
            end
            assert(hs > 0, "precondition: husks on the board")
            -- S192 B2 (amended): "nearer" by straight line became the husks a corner reaches first BY PATH
            assert.truthy(info:find("first vs corner", 1, true), info)
        end)

        it("item 5: Reforge lists the discard's items and sends its target confirmed; no generic junk", function()
            local uid = State.current_activation.unit_id
            local u = State.units[uid]
            -- an attachment the unit's rank may carry (Reforge's rank rule), into the discard
            local names = {}
            for n, cd in pairs(CARD_DB) do
                if cd.card_type == "attachment" and cd.rank == "basic" then
                    names[#names + 1] = n
                end
            end
            table.sort(names)
            local item_name = names[1]
            assert(item_name, "precondition: a basic attachment")
            local pl = State.players.player1
            pl.discard = pl.discard or {}
            pl.discard[#pl.discard + 1] = item_name
            for _, e in ipairs(ids_of("player2")) do
                State.units[e].position = { 13, 1.1, 13 }
            end
            u.position = { -2, 1.1, -2 }
            Engagement.update()
            EffectRegistry.grant_skill(uid, { skill_name = "Reforge", source_id = "spec_r10_rf", level = 1 })
            Phases._prompt_skill_reforge_item(uid, "Reforge", APSkills.DEFINITIONS.Reforge)
            local d = State.pending_decision
            assert.are.equal("action_select_skill_reforge_item", d.type)
            local pick = nil
            for _, o in ipairs(AB.options({ pk = "player1", decision = d })) do
                local v = value_of(o)
                if type(v) == "table" and v.choice == item_name then
                    pick = v
                end
            end
            assert(pick, "the item picker lists the discard's attachment " .. item_name)
            State.resolve_decision(pick)
            local d2 = State.pending_decision
            assert.are.equal("action_select_skill_reforge_target", d2 and d2.type, "precondition: a valid target")
            local target = nil
            for _, o in ipairs(AB.options({ pk = "player1", decision = d2 })) do
                local lab = tostring(o.label)
                assert.falsy(lab == "first target" or lab:find("^targets ") ~= nil, "junk option: " .. lab)
                local v = value_of(o)
                if o.kind == "target" then
                    assert.is_true(v.confirmed, lab)
                end
                if type(v) == "table" and v.target_id and not target then
                    target = v
                end
            end
            assert(target, "a target option")
            assert.is_true(target.confirmed == true, "the seat's confirm shape")
            State.resolve_decision(target)
            local tu = State.units[target.target_id]
            local has = false
            for _, a in ipairs(tu.attachments or {}) do
                has = has or (type(a) == "table" and (a.name or a.card_name) or a) == item_name
            end
            assert.is_true(has, "the engine equipped it")
        end)

        it("items 6, 7: Distract's damage after it; Draining Presence's cap; an aura's damage named", function()
            local uid = State.current_activation.unit_id
            local eid = ids_of("player2")[1]
            pair(uid, eid)
            local u = State.units[uid]
            local hp0 = u.health
            u.health = 1
            local st = AB.prompt_stakes({ type = "distract", context = { target_id = uid, damage = 4 } })
            assert.are.equal(1, st.after_reaction.damage)
            assert.is_true(st.after_reaction.lethal)
            u.health = 5
            st = AB.prompt_stakes({ type = "distract", context = { target_id = uid, damage = 4 } })
            assert.is_nil(st.after_reaction.lethal)
            u.health = hp0
            EffectRegistry.grant_skill(eid, { skill_name = "Draining Presence", source_id = "spec_r10_dp", level = 1 })
            assert(Engagement.is_engaged_with(uid, eid), "precondition: engaged")
            local caps = AB.ap_caps(uid)
            assert.are.equal(1, #caps)
            assert.truthy(caps[1]:find("Draining Presence of " .. AB.code(eid), 1, true), caps[1])
            EffectRegistry.grant_skill(eid, { skill_name = "Noxious Fumes", source_id = "spec_r10_nf", level = 2 })
            local src = AB.damage_source(nil, uid, 2)
            assert.truthy(src:find("Noxious Fumes of \1" .. eid .. "\1", 1, true), src)
            -- a level the aura does not have: not it
            assert.are.equal("an effect", AB.damage_source(nil, uid, 7))
        end)

        it("items 8, 9: a card's stats; a failed play's line reaches its owner only; a heal's full targets", function()
            local res = Game.Intent.json_decode(AB.call('{"op":"card","name":"Thrice Murdered"}'))
            -- amended S189 fix (review A F5b): the STATS row's one pow format, hit / graze / crit
            assert.are.equal("spd 8 rng 0 def 12 acc 4 pow h5/g3/c8 hp 15", res.stats)
            local CC = rawget(_G, "C")
            CC.log = { "Target no longer valid for Horned Helmet.", "player2 stages Knight" }
            CC.log_private = { [1] = "player2" }
            assert.is_nil(AB.seat_line(1), "not the other seat's")
            assert.truthy(AB.seat_line(2))
            CC.me = "player2"
            assert.truthy(AB.seat_line(1), "its owner reads it")
            CC.me = "player1"
            -- Heal: the targets at full health, by the skill's own target check
            local uid = State.current_activation.unit_id
            EffectRegistry.grant_skill(uid, { skill_name = "Heal", source_id = "spec_r10_heal", level = 2 })
            local u = State.units[uid]
            u.health = u.max_health
            local heal = nil
            for _, o in ipairs(AB.options({ pk = "player1", decision = State.pending_decision })) do
                if o.kind == "skill" and o.skill == "Heal" and not o.target then
                    heal = o
                end
            end
            assert(heal, "precondition: Heal on the menu")
            local listed = false
            for _, c in ipairs(heal.full_hp or {}) do
                listed = listed or c == AB.code(uid)
            end
            assert.is_true(listed, "the healer itself is a full-health target")
        end)
    end)

    describe("round 13: the agent bridge's round 11 (review8)", function()
        local AB
        before_each(function()
            Game.play_one({
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard" },
                p2 = { seeker = "thundersteps", level = "hard" },
                -- S194: the old setup's board (OLD_SETUP): B5's husk and approach are properties of it, and the
                -- default setup changed (the target follows the pick)
                flags = OLD_SETUP,
                max_rounds = 3,
                freeze = function()
                    local x = State.pending_decision
                    return x ~= nil
                        and x.type == "action_choose_action"
                        and x.player_key == "player1"
                        and (State.round or 1) >= 2
                end,
            })
            assert(State.pending_decision, "the game reached player1's action menu")
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player1",
                log = {},
                offered = function(_, list)
                    return list
                end,
            })
            AB = dofile("scripts/agent_bridge/bridge.lua")
            AB._rc = {}
        end)
        after_each(function()
            if AB then
                AB._rc = nil
            end
        end)

        local function ids_of(pk)
            local out = {}
            for uid, u in pairs(State.units) do
                if u.owner == pk and u.position and (u.health or 1) > 0 then
                    out[#out + 1] = uid
                end
            end
            table.sort(out)
            return out
        end

        ---Every unit but `keep` to its side's far corner (player1 south-west, player2 north-east).
        local function scatter(keep)
            local n1, n2 = 0, 0
            for uid, u in pairs(State.units) do
                if not keep[uid] and u.position then
                    if u.owner == "player1" then
                        n1 = n1 + 1
                        u.position = { -13.5 + (n1 % 3) * 1.9, 1.1, -13.5 + math.floor(n1 / 3) * 1.9 }
                    else
                        n2 = n2 + 1
                        u.position = { 13.5 - (n2 % 3) * 1.9, 1.1, 13.5 - math.floor(n2 / 3) * 1.9 }
                    end
                end
            end
        end

        local function r(uid)
            return Movement.base_radius_of(uid)
        end

        ---One open husk moved to the board's centre (its radius with it).
        local function centre_husk()
            local hid = nil
            for id, h in pairs(State.husks or {}) do
                if h.active ~= false and h.position and (hid == nil or id < hid) then
                    hid = id
                end
            end
            assert(hid, "precondition: an open husk")
            State.husks[hid].position = { 0, 1.1, 0 }
            return hid, Endgame.husk_radius(State.husks[hid])
        end

        it("B1: a pre-damage window's stakes subtract an armed Resonant Guard; the engine lands the same", function()
            local mine = ids_of("player1")
            local act = State.current_activation
            local tgt = nil
            for _, uid in ipairs(mine) do
                if uid ~= act.unit_id and Templates.reduced_for(uid, 9) == 9 and not tgt then
                    tgt = uid
                end
            end
            assert(tgt, "precondition: an own unit with no damage reduction")
            local eid = ids_of("player2")[1]
            local u = State.units[tgt]
            u.health = 6
            Spells.arm_activation_effect("resonant_guard", { target_id = tgt, spell_count = 4 })
            local d = {
                type = "swift_reaction",
                player_key = "player1",
                context = {
                    window_type = "damage_about_to_be_dealt",
                    trigger_context = { target_id = tgt, amount = 9, source = "attack", source_unit_id = eid },
                },
            }
            local st = AB.prompt_stakes(d)
            assert.are.equal(5, st.damage)
            assert.is_false(st.lethal)
            assert.is_true(st.pre_damage)
            assert.are.equal(9, st.pending)
            assert.truthy(
                st.attacks_note:find("pending: 9, Resonant Guard armed prevents 4 -> 5, not lethal", 1, true),
                st.attacks_note
            )
            assert.truthy(st.attacks_note:find("not applied yet", 1, true), st.attacks_note)
            assert.are.equal(AB.code(eid), st.attacker)
            -- the engine's own pipeline lands the same 5, and the prevention is an event line with its amount
            AB.install_prevent_log(AB.log_line)
            Combat.apply_damage(tgt, 9, { source = "attack", source_unit_id = eid })
            assert.are.equal(1, u.health)
            local line = nil
            for _, s in ipairs(rawget(_G, "C").log) do
                if tostring(s):find("[prevent]", 1, true) then
                    line = s
                end
            end
            assert.truthy(line, "a prevention line")
            assert.truthy(
                AB.seat_line(#rawget(_G, "C").log):find("Resonant Guard prevented 4 of 9 damage to M", 1, true)
            )
            -- no armed prevention left: the same window is lethal on 1 hp
            st = AB.prompt_stakes(d)
            assert.are.equal(9, st.damage)
            assert.is_true(st.lethal)
            assert.truthy(st.attacks_note:find("-> 9, LETHAL", 1, true), st.attacks_note)
        end)

        it("B3: a denier stops the claims it stops, per claimer; the other claimer is unopposed", function()
            local hid, hr = centre_husk()
            local theirs, mine = ids_of("player2"), ids_of("player1")
            local act = State.current_activation
            local c1, c2 = theirs[1], theirs[2]
            local m = nil
            for _, uid in ipairs(mine) do
                if uid ~= act.unit_id and not m then
                    m = uid
                end
            end
            assert(c1 and c2 and m, "precondition: two enemy units and an own non-active unit")
            scatter({ [c1] = true, [c2] = true, [m] = true })
            local x1 = hr + r(c1) + 0.5
            State.units[c1].position = { Movement.to_tts(x1), 1.1, 0 }
            State.units[m].position = { Movement.to_tts(x1 + r(c1) + r(m) + 0.3), 1.1, 0 }
            State.units[c2].position = { -Movement.to_tts(hr + r(c2) + 0.5), 1.1, 0 }
            State.units[m].exhausted = true
            Engagement.update()
            assert(Engagement.is_engaged_with(m, c1), "precondition: M engaged with the first claimer")
            assert(not Engagement.is_engaged_with(m, c2), "precondition: not with the second")
            local dn = AB.husk_deny(hid, { c1, c2 })
            local want1 = AB.code(m)
                .. " (engaged with "
                .. AB.code(c1)
                .. " now) denies "
                .. AB.code(c1)
                .. "'s claim only"
            local want2 = AB.code(c2) .. "'s claim unopposed"
            -- S341 (step 12 R6): the claimer, still to act, can shift (2 AP, no free hit) out of the engagement and
            -- stay in claim range: the engagement holds only if it does not
            local esc = "; held only if " .. AB.code(c1) .. " does not shift out (2 AP, no free hit)"
            assert.are.same({ want1 .. esc, want2 }, dn)
            -- one claimer: the denier stops the whole claim, said the old way
            assert.are.same(
                { AB.code(m) .. " (engaged with " .. AB.code(c1) .. " now" .. esc .. ")" },
                AB.husk_deny(hid, { c1 })
            )
            -- nobody denies the second alone: no line at all (never "unopposed" under a deny heading)
            assert.are.same({}, AB.husk_deny(hid, { c2 }))
        end)

        it("B4: AT STAKE names a spell with its caster, and a granted attacker with its grant", function()
            local act = State.current_activation
            local mine, theirs = ids_of("player1"), ids_of("player2")
            local tgt = theirs[1]
            -- a damage spell the active unit cast, resolving now (the engine's frame, as Spells.play_spell pushes it)
            ResolutionStack.push({ type = "spell", source_id = "Death's Call", context = { player_key = "player1" } })
            AB.note_damage(tgt, { source = "spell" })
            local src = AB.damage_source({ source = "spell" }, tgt, 3)
            ResolutionStack.pop()
            local absorb = { type = "damage_absorb", context = { target_id = tgt, damage = 3, bearer_id = theirs[2] } }
            local st = AB.prompt_stakes(absorb)
            assert.is_nil(st.attacker)
            assert.are.equal("Death's Call (spell, cast by " .. AB.code(act.unit_id) .. ")", st.source)
            assert.truthy(st.attacks_note:find("source: Death's Call (spell, cast by", 1, true), st.attacks_note)
            assert.falsy(st.attacks_note:find("more attack", 1, true), "a spell has no attacks after it")
            assert.are.equal("a spell (Death's Call)", src)
            -- Dreadful Command's granted attack: the ally attacks, not the active unit
            local ally = nil
            for _, uid in ipairs(mine) do
                if uid ~= act.unit_id and not ally then
                    ally = uid
                end
            end
            act.granted_actions = act.granted_actions or {}
            table.insert(act.granted_actions, { unit_id = ally, action = "attack", door = "dreadful_command" })
            AB.note_damage(tgt, { source = "attack", source_unit_id = ally })
            st = AB.prompt_stakes(absorb)
            assert.are.equal(
                AB.code(ally) .. " (" .. State.units[ally].card_name .. ", Dreadful Command grant)",
                st.attacker
            )
            assert.truthy(st.attacks_note:find(AB.code(ally) .. " is not the active unit", 1, true), st.attacks_note)
            table.remove(act.granted_actions)
        end)

        it(
            "B5: an end with AP left short of a husk is a fact; a prompt inside an attack says it is declared",
            function()
                local hid, hr = centre_husk()
                local act = State.current_activation
                local uid = act.unit_id
                scatter({ [uid] = true })
                State.units[uid].position = { Movement.to_tts(hr + r(uid) + 2.6), 1.1, 0 }
                Engagement.update()
                local item = { pk = "player1", kind = "decision", decision = State.pending_decision }
                local res = AB._l.describe(item)
                local ap = math.floor(tonumber(AB._l.ap_left()) or 0)
                assert(ap >= 1, "precondition: AP left")
                local hit = nil
                for _, x in ipairs(res.husk_short or {}) do
                    if x.husk == hid then
                        hit = x
                    end
                end
                assert(hit, "the fact for " .. hid .. ": " .. Game.json(res.husk_short))
                assert.are.equal(
                    AB.code(uid)
                        .. " has "
                        .. ap
                        .. " AP; "
                        .. hid
                        .. ' is 2.6" away: one more move reaches claim range',
                    hit.text
                )
                assert.are.equal(1, hit.moves)
                -- in claim range already: no fact
                State.units[uid].position = { Movement.to_tts(hr + r(uid) + 0.5), 1.1, 0 }
                res = AB._l.describe({ pk = "player1", kind = "decision", decision = State.pending_decision })
                for _, x in ipairs(res.husk_short or {}) do
                    assert.are_not.equal(hid, x.husk)
                end
                -- Everkeep's trade inside an attack (Actions.everkeep_attack_offers: step "attack")
                local ek = {
                    type = "everkeep_reliquary",
                    player_key = "player1",
                    context = {
                        unit_id = uid,
                        relic_name = "Everkeep Reliquary",
                        available_relics = {},
                        step = "attack",
                    },
                }
                res = AB._l.describe({ pk = "player1", kind = "decision", decision = ek })
                assert.is_true(res.mid_attack)
                assert.truthy(
                    res.info:find("ATTACK DECLARED: it resolves (the roll, the damage) after this answer", 1, true)
                )
                ek.context.step = nil
                res = AB._l.describe({ pk = "player1", kind = "decision", decision = ek })
                assert.is_nil(res.mid_attack)
            end
        )

        it(
            "B6, B7: a grant named by its own door; an enemy swift cast is an event line, a declined one is not",
            function()
                local act = State.current_activation
                local ally = nil
                for _, uid in ipairs(ids_of("player1")) do
                    if uid ~= act.unit_id and not ally then
                        ally = uid
                    end
                end
                local CC = rawget(_G, "C")
                CC.log = { "Red plays Adrenaline Rush.", "[OPP] action_choose_action -> cast Adrenaline Rush" }
                act.granted_actions = act.granted_actions or {}
                table.insert(
                    act.granted_actions,
                    { unit_id = ally, action = "move", max_inches = 3, door = "relentless_surge" }
                )
                local d = {
                    type = "action_granted_move",
                    player_key = "player1",
                    context = { unit_id = ally, max_inches = 3 },
                }
                local info = AB.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {})
                table.remove(act.granted_actions)
                assert.truthy(info:find('GRANT Relentless Surge: "Whenever you activate an ally', 1, true), info)
                assert.falsy(info:find("GRANT Adrenaline Rush", 1, true), info)
                -- the enemy's Resonant Guard as the engine plays it: a public line naming the card and its target
                AB.install_claim_log()
                local eid = ids_of("player2")[1]
                CC.log = { "[OPP] swift_reaction -> decline" }
                Events.fire("on_spell_played", {
                    player_key = "player2",
                    card_name = "Resonant Guard",
                    card_type = "swift",
                    targets = { eid },
                    reactive = true,
                })
                assert.are.equal(2, #CC.log)
                local s = AB.seat_line(2)
                assert.truthy(s:find("casts Resonant Guard on " .. AB.code(eid), 1, true), s)
                assert.falsy(AB.seat_line(1):find("Resonant", 1, true), "a declined window names no card")
                -- a counter the engine already announced is not said twice
                CC.log = { "Blue plays Neutralizing Ward in response to Unstoppable Rush." }
                Events.fire("on_spell_played", {
                    player_key = "player2",
                    card_name = "Neutralizing Ward",
                    card_type = "swift",
                    targets = {},
                    reactive = true,
                })
                assert.are.equal(1, #CC.log)
            end
        )

        it("B9: Dreadful Command lists each ally by code with what its one granted action reaches", function()
            local act = State.current_activation
            local mine, theirs = ids_of("player1"), ids_of("player2")
            local ally = nil
            for _, uid in ipairs(mine) do
                if uid ~= act.unit_id and not ally then
                    ally = uid
                end
            end
            local eid = theirs[1]
            scatter({ [ally] = true, [eid] = true })
            State.units[ally].position = { 0, 1.1, 0 }
            State.units[eid].position = { Movement.to_tts(r(ally) + r(eid) + 0.3), 1.1, 0 }
            Engagement.update()
            local d = {
                type = "dreadful_command",
                player_key = "player1",
                context = { eligible = { ally }, entries = { { label = State.units[ally].card_name, name = ally } } },
            }
            local got = nil
            for _, o in ipairs(AB.options({ pk = "player1", decision = d })) do
                if tostring(o.label):find("^" .. AB.code(ally) .. " ") then
                    got = o
                end
            end
            assert(got, "the ally by its code")
            local tl = Phases._get_granted_attack_targets(ally)
            assert(#tl > 0, "precondition: the engine paints the engaged enemy")
            assert.truthy(got.label:find("attack now: " .. AB.code(eid) .. " (", 1, true), got.label)
            assert.truthy(got.label:find("; or a move (spd ", 1, true), got.label)
            -- out of every enemy's reach: the move only
            State.units[eid].position = { 13, 1.1, 13 }
            Engagement.update()
            for _, o in ipairs(AB.options({ pk = "player1", decision = d })) do
                if tostring(o.label):find("^" .. AB.code(ally) .. " ") then
                    assert.truthy(o.label:find("no enemy in attack reach now", 1, true), o.label)
                end
            end
        end)

        it("small: staged numbers kept until placed; off the battlefield says why", function()
            State.deploy_state = State.deploy_state or {}
            State.deploy_state.staged = State.deploy_state.staged or {}
            local keep = State.deploy_state.staged.player1
            local a, b, c = { card_name = "Knight" }, { card_name = "Knight" }, { card_name = "Knight" }
            State.deploy_state.staged.player1 = { a, b, c }
            assert.are.equal(3, AB.stage_no("player1", 3))
            table.remove(State.deploy_state.staged.player1, 1)
            assert.are.equal(2, AB.stage_no("player1", 1))
            assert.are.equal(3, AB.stage_no("player1", 2), "the third keeps its number after the first is placed")
            State.deploy_state.staged.player1 = { { card_name = "Knight" } }
            assert.are.equal(1, AB.stage_no("player1", 1), "a new staging starts again at 1")
            State.deploy_state.staged.player1 = keep
            -- the engine's own refusal, with its rule
            local uid = State.current_activation.unit_id
            scatter({ [uid] = true })
            State.units[uid].position = { 12.5, 1.1, 0 }
            Engagement.update()
            local dest = { 14.9, 1.1, 0 }
            local v = Movement.validate_move(uid, dest)
            assert.is_false(v.valid)
            assert.are.equal("destination off the battlefield", v.reason)
            local why = AB.explain_reason(v.reason, uid, dest)
            assert.truthy(why:find("the whole base must end inside x -15..15, z -15..15", 1, true), why)
            assert.truthy(why:find("its base radius is ", 1, true), why)
            assert.are.equal("Invalid move: path blocked", AB.explain_reason("Invalid move: path blocked", uid))
        end)
    end)
end)
