-- =========================================================================
-- S30 Package B -- the drop paths that STRAND a physical card, and the one
-- overlay that lies about where a card's standee may land.
--
-- Five defects, all reachable from a seat with a mouse:
--
--  B1. `Bridge._on_spell_resolved_move_card` ignored its payload. The capture
--      armed by a proactive drag was consumed by ANY `on_spell_resolved`, and
--      four emitters fire that event (effects/spells.lua, effects/skills.lua's
--      Spell Recall, and BOTH swift emitters in effects/spells_swift.lua --
--      the reactive one tags its payload `reactive = true`). So an opponent's
--      reactive swift resolving mid-cast discarded the caster's dragged card
--      AND disarmed the capture, leaving the real resolution with nothing to
--      move.
--
--  B2. The three "Not your card" branches in main.lua printed a refusal and
--      returned, leaving the opponent's card on the battlefield. 🔴 The trap:
--      the two neighbouring snap-back closures target
--      DEPLOY_HAND_ZONE_GUIDS[d.player_key] -- the ACTIVE player's hand. On
--      this branch the card belongs to `card_owner`, who is by definition NOT
--      the active player, so reusing them would fly the opponent's card into
--      the active seat's hand. Every assertion below names the DESTINATION
--      SEAT, not merely "something moved", so that mistake goes red.
--
--  B3. Two unrecognised-card branches returned in silence, so the drop just
--      looked broken. Deliberately message-only: the dropped thing may not be
--      a game card at all, and nothing knows whose hand it belongs in.
--
--  B4. A card dropped while a position-pick / granted-action sub-flow owns the
--      decision slot got no message, no capture and no snap-back.
--
--  B5. The violet Ambush-deploy ring was eroded by FALLBACK_BASE_RADIUS_INCHES
--      (0.75") while `Bridge.ambush_deploy_ok` validates with the real
--      standee's radius (~1.15" on this table). The ring promised ground the
--      validator refuses -- the exact over-promise the ring block's own
--      comment says the rings exist to prevent.
-- =========================================================================

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("bidding")
require("bridge")
require("terrain")
require("placement")
require("ui")
-- Stub Setup before main loads (main.lua calls Setup.init_ui).
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S30 drop paths", function()
    ---Every Bridge.move_card_to_hand dispatch, in order.
    local returned
    ---Every Bridge.move_card_to_discard dispatch, in order.
    local discarded
    ---Every printToAll message, in order.
    local said

    ---A dropped TTS Card. `moves` records every setPositionSmooth the engine
    ---issues on it, so "did NOT move the object" is an assertable claim and not
    ---an absence of evidence.
    ---@param guid string
    ---@param name string
    ---@return table obj, table moves
    local function make_card(guid, name)
        local moves = {}
        local obj = _tts_mock.make_object({
            guid = guid,
            type = "Card",
            getName = function()
                return name
            end,
            getPosition = function()
                return { x = 1, y = 1, z = 1 }
            end,
            setPositionSmooth = function(pos)
                table.insert(moves, pos)
            end,
        })
        return obj, moves
    end

    ---Did any printed message contain this substring?
    ---@param needle string
    ---@return boolean
    local function said_anything_about(needle)
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Terrain.reset()
        Placement.reset()

        -- The placement state machine runs BEFORE the phase dispatch in
        -- onObjectDrop and swallows drops while it is live. Every scenario
        -- here is post-setup.
        State.placement.stage = "done"

        returned, discarded, said = {}, {}, {}
        -- Bridge is snapshot/restored by _tts_mock, so these cannot leak.
        Bridge.move_card_to_hand = function(pk, guid)
            table.insert(returned, { pk = pk, guid = guid })
            return true
        end
        Bridge.move_card_to_discard = function(pk, guid)
            table.insert(discarded, { pk = pk, guid = guid })
            return true
        end
        Bridge._pending_spell_drop = nil

        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
    end)

    -- ==================================================================
    -- B1. The capture must only be consumed by the cast that armed it.
    -- ==================================================================

    describe("B1 on_spell_resolved must match the capture it consumes", function()
        before_each(function()
            -- Events.reset() above drops Bridge's own listeners; the discard
            -- move IS one of them.
            Bridge.register_event_handlers()
            State.current_phase = "action"
            State.pending_decision = { type = "action_choose_action", player_key = "player1" }
            -- The drop handler ends in UI_Decision.resolve; the cast itself is
            -- not under test here, only the capture it arms.
            UI_Decision.resolve = function() end
        end)

        ---Drag a spell out of hand through the REAL seat path.
        ---@param guid string
        ---@param name string
        local function drag(guid, name)
            local card = make_card(guid, name)
            onObjectDrop("Red", card)
        end

        it("an opponent's reactive swift neither discards nor disarms the caster's card", function()
            State.players.player1.hand = { "Unmake" }
            State.players.player2.hand = { "Seize the Initiative" }

            drag("p1_unmake", "Unmake")
            assert.is_table(Bridge._pending_spell_drop, "fixture precondition: the drag must arm a capture")
            assert.are.equal("p1_unmake", Bridge._pending_spell_drop.guid)

            -- Exactly the payload effects/spells_swift.lua's REACTIVE emitter
            -- builds when the responder's swift closes out.
            Events.fire("on_spell_resolved", {
                player_key = "player2",
                card_name = "Seize the Initiative",
                card_type = "swift",
                targets = {},
                reactive = true,
            })

            assert.are.equal(0, #discarded, "the opponent's swift must not discard the caster's dragged card")
            assert.is_table(Bridge._pending_spell_drop, "and it must not disarm the capture either")

            -- ...and the caster's own resolution still works afterwards.
            Events.fire("on_spell_resolved", {
                player_key = "player1",
                card_name = "Unmake",
                card_type = "channel",
                targets = {},
            })

            assert.are.equal(1, #discarded)
            assert.are.equal("p1_unmake", discarded[1].guid)
            assert.are.equal("player1", discarded[1].pk)
            assert.is_nil(Bridge._pending_spell_drop)
        end)

        it("the SAME player's other spell resolving does not consume the capture", function()
            -- Spell Recall (effects/skills.lua) and Runefold replays both fire
            -- on_spell_resolved for the capturing player with a DIFFERENT card
            -- name while a drag is legitimately in flight.
            State.players.player1.hand = { "Unmake" }

            drag("p1_unmake2", "Unmake")

            Events.fire("on_spell_resolved", {
                player_key = "player1",
                card_name = "Pact of Demise",
                card_type = "channel",
                targets = {},
            })

            assert.are.equal(0, #discarded)
            assert.is_table(Bridge._pending_spell_drop)
        end)

        it("records the dragged card's NAME on the capture", function()
            State.players.player1.hand = { "Unmake" }
            drag("p1_unmake3", "Unmake")
            assert.are.equal("Unmake", Bridge._pending_spell_drop.card_name)
        end)

        -- --- non-regression -----------------------------------------------
        -- These two pin behaviour the fix must NOT change. They were green
        -- before it and must stay green: spec/bridge_spec.lua and
        -- spec/s29_stranded_spell_card_spec.lua both arm the capture with the
        -- two-argument call and then expect the very next resolution to
        -- consume it.

        it("a capture armed WITHOUT a card name stays permissive (2-arg callers)", function()
            Bridge.capture_spell_drop("legacy_guid", "player1")
            Bridge._on_spell_resolved_move_card({})
            assert.are.equal(1, #discarded)
            assert.are.equal("legacy_guid", discarded[1].guid)
            assert.is_nil(Bridge._pending_spell_drop)
        end)

        it("is still a no-op with nothing armed (Runefold / Liastrum replays)", function()
            Bridge._on_spell_resolved_move_card({ player_key = "player1", card_name = "Unmake" })
            assert.are.equal(0, #discarded)
        end)
    end)

    -- ==================================================================
    -- B2. "Not your card" must send the card to CARD_OWNER's hand.
    -- ==================================================================

    describe("B2 an opponent's card comes home to ITS OWNER", function()
        before_each(function()
            -- player1 is the seat being prompted; the card is player2's, which
            -- is the whole point: `d.player_key` and `card_owner` differ.
            State.players.player1.hand = {}
            State.players.player2.hand = { "Barrow Defiler", "Unmake" }
            UI_Decision.resolve = function() end
            -- The engine's own ownership tag. Written by
            -- Bridge._place_card_obj_in_hand and by the deal-time takeObject
            -- callback, and it is what authorises a move at all -- see the
            -- "moves only on evidence" block below.
            Bridge._card_owners = {}
        end)

        ---@param guid string
        ---@param player_key string
        local function tag(guid, player_key)
            Bridge._card_owners[guid] = player_key
        end

        ---The assertion that makes the trap visible: the destination seat is
        ---the OWNER's, never the active player's.
        ---@param guid string
        local function assert_went_home_to_player2(guid)
            assert.are.equal(
                1,
                #returned,
                "the opponent's card must be returned exactly once (saw "
                    .. #returned
                    .. " Bridge.move_card_to_hand calls)"
            )
            assert.are.equal(guid, returned[1].guid)
            assert.are.equal(
                "player2",
                returned[1].pk,
                "it must fly to the CARD OWNER's hand -- 'player1' here would be the active seat's, "
                    .. "which is the worse bug the neighbouring snap-back closures would have caused"
            )
        end

        it("(a) deploy_select refuses and returns it", function()
            State.current_phase = "deploy"
            State.pending_decision = { type = "deploy_select", player_key = "player1", callback = function() end }
            local card = make_card("p2_defiler", "Barrow Defiler")
            tag("p2_defiler", "player2")

            onObjectDrop("Red", card)

            assert.is_true(said_anything_about("Not your card"))
            assert_went_home_to_player2("p2_defiler")
        end)

        it("(b) deploy_equip_select refuses and returns it", function()
            State.current_phase = "deploy"
            State.pending_decision = { type = "deploy_equip_select", player_key = "player1", callback = function() end }
            local card = make_card("p2_defiler_eq", "Barrow Defiler")
            tag("p2_defiler_eq", "player2")

            onObjectDrop("Red", card)

            assert.is_true(said_anything_about("Not your card"))
            assert_went_home_to_player2("p2_defiler_eq")
        end)

        it("(c) action_choose_action refuses and returns it", function()
            State.current_phase = "action"
            State.pending_decision = { type = "action_choose_action", player_key = "player1" }
            local card = make_card("p2_unmake", "Unmake")
            tag("p2_unmake", "player2")

            onObjectDrop("Red", card)

            assert.is_true(said_anything_about("Not your card"))
            assert_went_home_to_player2("p2_unmake")
            assert.is_nil(Bridge._pending_spell_drop, "a refused drop must not arm a spell capture")
        end)

        -- ------------------------------------------------------------------
        -- 🔴 It moves ONLY ON EVIDENCE, and the message follows the outcome.
        --
        -- `Bridge._card_owners` is plain module state: not in State.serialize,
        -- not rehydrated by onLoad, and onLoad re-runs on every Global-script
        -- re-push mid-session. After a re-push every card already in a hand is
        -- UNTAGGED, so `Bridge.detect_zone_card` falls through to its no-tag
        -- search order {player1, player2} and returns the FIRST hand holding
        -- that NAME. Names are shared routinely -- 16 factionless attachments,
        -- and in the supported duplicate-seeker scenario every name.
        -- ------------------------------------------------------------------
        describe("moves only on evidence", function()
            it("a shared card name with NO ownership tag is refused but NOT moved", function()
                -- The measured scenario: re-push, deploy item_equip, player2's
                -- turn, player2 drags their OWN Great Shield out of hand.
                -- detect_zone_card answers ("Great Shield", "player1") because
                -- player1's hand is searched first and also holds one.
                State.players.player1.hand = { "Great Shield" }
                State.players.player2.hand = { "Great Shield" }
                State.current_phase = "deploy"
                State.pending_decision =
                    { type = "deploy_equip_select", player_key = "player2", callback = function() end }
                local card, moves = make_card("p2_shield", "Great Shield")
                -- deliberately NOT tagged

                onObjectDrop("Blue", card)

                assert.are.equal(
                    0,
                    #returned,
                    "an untagged shared name is a GUESS -- moving on it flies the dropper's own card "
                        .. "into the opponent's hidden hand, and _place_card_obj_in_hand then writes "
                        .. "the guessed tag so the misattribution sticks"
                )
                assert.are.equal(0, #moves, "and it must not be repositioned by any other path either")
            end)

            it("and says 'return it to your hand', never claims it returned one", function()
                State.players.player1.hand = { "Great Shield" }
                State.players.player2.hand = { "Great Shield" }
                State.current_phase = "deploy"
                State.pending_decision =
                    { type = "deploy_equip_select", player_key = "player2", callback = function() end }
                local card = make_card("p2_shield_msg", "Great Shield")

                onObjectDrop("Blue", card)

                assert.is_true(
                    said_anything_about("return it to your hand"),
                    "an INSTRUCTION cannot be false; saw: " .. table.concat(said, " | ")
                )
                assert.is_false(
                    said_anything_about("returned to its owner"),
                    "a confident denial over the S29 stranded-card symptom is worse than the symptom"
                )
            end)

            it("a tag that DISAGREES with the resolved owner is not evidence either", function()
                State.current_phase = "action"
                State.pending_decision = { type = "action_choose_action", player_key = "player1" }
                local card = make_card("p2_unmake_bad", "Unmake")
                -- Physically moved without the engine's knowledge: the tag says
                -- player1 but the name only appears in player2's hand.
                tag("p2_unmake_bad", "player1")

                onObjectDrop("Red", card)

                assert.are.equal(0, #returned)
                assert.is_true(said_anything_about("return it to your hand"))
            end)

            it("a real move DOES claim it, naming the owner's hand", function()
                State.current_phase = "action"
                State.pending_decision = { type = "action_choose_action", player_key = "player1" }
                local card = make_card("p2_unmake_ok", "Unmake")
                tag("p2_unmake_ok", "player2")

                onObjectDrop("Red", card)

                assert.is_true(said_anything_about("returned to its owner's hand"))
            end)

            it("a hand move that FAILS downgrades the claim to the instruction", function()
                -- move_card_to_hand returns false on real paths: a dead hand
                -- zone after a Workshop GUID change, a faulting
                -- setPositionSmooth. The message must not outrun it.
                Bridge.move_card_to_hand = function(pk, guid)
                    table.insert(returned, { pk = pk, guid = guid })
                    return false
                end
                State.current_phase = "action"
                State.pending_decision = { type = "action_choose_action", player_key = "player1" }
                local card = make_card("p2_unmake_fail", "Unmake")
                tag("p2_unmake_fail", "player2")

                onObjectDrop("Red", card)

                assert.are.equal(1, #returned, "fixture precondition: the move was attempted")
                assert.is_true(said_anything_about("return it to your hand"))
                assert.is_false(said_anything_about("returned to its owner"))
            end)
        end)

        -- ------------------------------------------------------------------
        -- 🔴 A SEEKER card goes to the SEEKER ZONE, not into a hidden hand.
        -- _handle_deploy_drop's own `return_to_origin` already branches this
        -- way; the shared helper has to as well, or a public-information card
        -- is unlocked and flown into a hand, the seeker slot is left empty and
        -- the physical/logical hands disagree by one.
        -- ------------------------------------------------------------------
        describe("a seeker card takes the other exit", function()
            local seeker_moves

            before_each(function()
                seeker_moves = {}
                Bridge.move_card_to_seeker_zone = function(pk, guid)
                    table.insert(seeker_moves, { pk = pk, guid = guid })
                end
                -- Seekers live at the zone slot, not in a hand:
                -- detect_zone_card resolves them through seeker_card.
                State.players.player2.seeker_card = "Auric Evenhand"
                State.current_phase = "deploy"
                State.pending_decision = { type = "deploy_select", player_key = "player1", callback = function() end }
            end)

            it("routes to move_card_to_seeker_zone and never to a hand", function()
                local card = make_card("p2_auric", "Auric Evenhand")
                tag("p2_auric", "player2")

                onObjectDrop("Red", card)

                assert.are.equal(1, #seeker_moves, "the seeker must go to its zone slot")
                assert.are.equal("player2", seeker_moves[1].pk)
                assert.are.equal("p2_auric", seeker_moves[1].guid)
                assert.are.equal(0, #returned, "and must NOT be flown into a hidden hand")
            end)

            it("says seeker zone, not hand", function()
                local card = make_card("p2_auric_msg", "Auric Evenhand")
                tag("p2_auric_msg", "player2")

                onObjectDrop("Red", card)

                assert.is_true(
                    said_anything_about("returned to its owner's seeker zone"),
                    "saw: " .. table.concat(said, " | ")
                )
            end)

            it("still obeys the evidence gate", function()
                local card = make_card("p2_auric_untagged", "Auric Evenhand")

                onObjectDrop("Red", card)

                assert.are.equal(0, #seeker_moves)
                assert.are.equal(0, #returned)
            end)
        end)
    end)

    -- ==================================================================
    -- B3. The unrecognised-card branches must SPEAK. They must not MOVE:
    --     the dropped thing may not be a game card at all (a die, a token,
    --     the player's own scenery) and nothing knows whose hand it belongs
    --     in. The defect is the silence, not the position.
    -- ==================================================================

    describe("B3 an unresolvable card drop is diagnosed, not moved", function()
        before_each(function()
            State.players.player1.hand = { "Unmake" }
            State.players.player2.hand = {}
            UI_Decision.resolve = function() end
        end)

        ---@param moves table setPositionSmooth calls recorded on the object
        local function assert_diagnosed_but_untouched(moves)
            assert.is_true(
                said_anything_about("card_id_map_overrides"),
                "the player must be told what failed and where the fix lives; saw " .. #said .. " messages"
            )
            -- 🔴 BOTH causes, not one. Bridge.detect_zone_card returns nil from
            -- two places: the name never resolved (the CARD_ID_MAP-override
            -- case) OR the name resolved fine and matched no entry of either
            -- hand and neither seeker_card -- a card already deployed or
            -- discarded, taken off the deck outside the engine, or a desynced
            -- hand. The second is the COMMONER one and an override file does
            -- nothing for it, so naming only the first sends the player to edit
            -- a data file over a state problem. This text now ships from FOUR
            -- call sites.
            assert.is_true(
                said_anything_about("not in either player's hand"),
                "the commoner cause must be named too; saw: " .. table.concat(said, " | ")
            )
            assert.are.equal(0, #returned, "an unidentifiable object must not be flown into anybody's hand")
            assert.are.equal(0, #moves, "and must not be repositioned at all")
        end

        it("deploy_equip_select prints the same diagnostic deploy_select already prints", function()
            State.current_phase = "deploy"
            State.pending_decision = { type = "deploy_equip_select", player_key = "player1", callback = function() end }
            local card, moves = make_card("mystery_eq", "Not A Card In Any Hand")

            onObjectDrop("Red", card)

            assert_diagnosed_but_untouched(moves)
        end)

        it("action_choose_action prints it too", function()
            State.current_phase = "action"
            State.pending_decision = { type = "action_choose_action", player_key = "player1" }
            local card, moves = make_card("mystery_act", "Not A Card In Any Hand")

            onObjectDrop("Red", card)

            assert_diagnosed_but_untouched(moves)
            assert.is_nil(Bridge._pending_spell_drop)
        end)

        it("deploy_select still prints it (non-regression -- this one was already right)", function()
            State.current_phase = "deploy"
            State.pending_decision = { type = "deploy_select", player_key = "player1", callback = function() end }
            local card, moves = make_card("mystery_dep", "Not A Card In Any Hand")

            onObjectDrop("Red", card)

            assert_diagnosed_but_untouched(moves)
        end)

        it("names a nickname-only object instead of an empty string", function()
            -- The getNickname fallback in the diagnostic was DEAD CODE: TTS
            -- returns the EMPTY STRING, not nil, from getName on an unnamed
            -- object, and `"" or x` is `""` in Lua -- so the fallback never once
            -- ran and every nickname-only drop reported name=''.
            State.current_phase = "deploy"
            State.pending_decision = { type = "deploy_select", player_key = "player1", callback = function() end }
            local card = _tts_mock.make_object({
                guid = "nickname_only",
                type = "Card",
                getNickname = function()
                    return "Nickname Only Prop"
                end,
            })

            onObjectDrop("Red", card)

            assert.is_true(said_anything_about("name='Nickname Only Prop'"), "saw: " .. table.concat(said, " | "))
        end)

        it("reports a missing CardID as '?' and never as the string 'nil'", function()
            -- 🔴 THE NEGATIVE HALF IS THE LOAD-BEARING ONE, and this test exists
            -- because the independent verifier found the fix for it UNFENCED.
            -- The diagnostic read `diag_id = (data and tostring(data.CardID)) or "?"`.
            -- `tostring(nil)` is the TRUTHY STRING "nil", so the `or "?"` could
            -- never fire and the shipped message literally read `CardID=nil` --
            -- which reads as a value rather than as an absence, and sends the
            -- player looking for a card whose id is the word "nil". Asserting
            -- only that "?" appears would stay green on the broken version if the
            -- text happened to contain a "?" elsewhere; asserting that "nil"
            -- does NOT appear is what separates the two.
            State.current_phase = "deploy"
            State.pending_decision = { type = "deploy_select", player_key = "player1", callback = function() end }
            local card = _tts_mock.make_object({
                guid = "no_cardid",
                type = "Card",
                getName = function()
                    return "Not A Card In Any Hand"
                end,
                getData = function()
                    return { Nickname = "x" }
                end,
            })

            onObjectDrop("Red", card)

            assert.is_true(said_anything_about("CardID=?"), "saw: " .. table.concat(said, " | "))
            assert.is_false(
                said_anything_about("CardID=nil"),
                "'nil' reads as a value, not an absence; saw: " .. table.concat(said, " | ")
            )
        end)
    end)

    -- ==================================================================
    -- B4. A card dropped while a sub-flow owns the decision slot.
    -- ==================================================================

    describe("B4 a card dropped while ANY sub-flow owns the decision slot", function()
        before_each(function()
            State.current_phase = "action"
            State.players.player1.hand = { "Unmake" }
            State.players.player2.hand = { "Seize the Initiative" }
            UI_Decision.resolve = function() end
            Bridge._card_owners = {}
        end)

        ---@param guid string
        ---@param player_key string
        local function tag(guid, player_key)
            Bridge._card_owners[guid] = player_key
        end

        it("during a granted move: refuses, names the prompt, and comes home", function()
            State.pending_decision = {
                type = "action_granted_move",
                player_key = "player1",
                context = { unit_id = "ally" },
            }
            local card = make_card("p1_unmake_g", "Unmake")
            tag("p1_unmake_g", "player1")

            onObjectDrop("Red", card)

            assert.is_true(
                said_anything_about("Finish"),
                "the refusal must name what to do first; saw: " .. table.concat(said, " | ")
            )
            assert.are.equal(1, #returned)
            assert.are.equal("p1_unmake_g", returned[1].guid)
            assert.are.equal("player1", returned[1].pk)
        end)

        it("during a position pick: same treatment", function()
            State.pending_decision = { type = "action_select_skill_position", player_key = "player1" }
            local card = make_card("p1_unmake_p", "Unmake")
            tag("p1_unmake_p", "player1")

            onObjectDrop("Red", card)

            assert.is_true(said_anything_about("Finish"))
            assert.are.equal(1, #returned)
            assert.are.equal("p1_unmake_p", returned[1].guid)
            assert.are.equal("player1", returned[1].pk)
        end)

        it("returns it to ITS OWNER, not to the seat holding the prompt", function()
            State.pending_decision = { type = "action_granted_move", player_key = "player1" }
            local card = make_card("p2_seize", "Seize the Initiative")
            tag("p2_seize", "player2")

            onObjectDrop("Red", card)

            assert.are.equal(1, #returned)
            assert.are.equal(
                "player2",
                returned[1].pk,
                "'player1' here is the active seat -- the same trap as B2, one handler further out"
            )
        end)

        it("falls back to the B3 treatment when the card cannot be identified", function()
            State.pending_decision = { type = "action_select_skill_position", player_key = "player1" }
            local card, moves = make_card("mystery_sub", "Not A Card In Any Hand")

            onObjectDrop("Red", card)

            assert.is_true(said_anything_about("card_id_map_overrides"))
            assert.are.equal(0, #returned)
            assert.are.equal(0, #moves)
        end)

        it("still never arms a spell capture from a sub-flow drop", function()
            State.pending_decision = { type = "action_granted_move", player_key = "player1" }
            local card = make_card("p1_unmake_c", "Unmake")
            tag("p1_unmake_c", "player1")

            onObjectDrop("Red", card)

            assert.is_nil(Bridge._pending_spell_drop)
        end)

        -- ------------------------------------------------------------------
        -- 🔴 The refusal must not PRINT THE CARD NAME. printToAll writes a
        -- permanent public chat-log entry, and the card is sitting in the
        -- opponent's HIDDEN hand -- the physical exposure lasted one drop, the
        -- log entry lasts the game. It must also name the destination the way
        -- the three B2 siblings do.
        -- ------------------------------------------------------------------
        describe("the refusal message", function()
            it("does not leak the card's name to the public log", function()
                State.pending_decision = { type = "action_granted_move", player_key = "player1" }
                local card = make_card("p2_seize_leak", "Seize the Initiative")
                tag("p2_seize_leak", "player2")

                onObjectDrop("Red", card)

                assert.is_false(
                    said_anything_about("Seize the Initiative"),
                    "the opponent's hidden-hand card was named in chat; saw: " .. table.concat(said, " | ")
                )
            end)

            it("names the destination seat's slot when it really moved", function()
                State.pending_decision = { type = "action_granted_move", player_key = "player1" }
                local card = make_card("p2_seize_dest", "Seize the Initiative")
                tag("p2_seize_dest", "player2")

                onObjectDrop("Red", card)

                assert.is_true(
                    said_anything_about("returned to its owner's hand"),
                    "saw: " .. table.concat(said, " | ")
                )
            end)

            it("downgrades to an instruction when the evidence gate blocked the move", function()
                State.pending_decision = { type = "action_granted_move", player_key = "player1" }
                local card = make_card("p2_seize_untagged", "Seize the Initiative")
                -- untagged: the resolved owner is a name-only guess

                onObjectDrop("Red", card)

                assert.are.equal(0, #returned)
                assert.is_true(said_anything_about("return the card to your hand"))
                assert.is_false(said_anything_about("returned to its owner"))
            end)
        end)

        -- ------------------------------------------------------------------
        -- 🔴 EVERY action-phase decision type, not the two B4 happened to
        -- teach. The original gate was
        --   `if d.type ~= "action_choose_action" and not is_pos_pick
        --       and not is_granted_drag then return end`
        -- so a Card dropped under any OTHER type hit a bare `return`: no
        -- message, no capture, no snap-back.
        --
        -- `swift_reaction` is the one that DESYNCS rather than merely
        -- stranding. The responder drags the swift out of hand (silence), then
        -- clicks the HUD slot for that same card; the swift resolves and
        -- `Bridge._on_card_discarded_reactive_swift` looks it up in
        -- getHandObjects(), does not find it, so the LOGICAL card discards
        -- while the PHYSICAL card stays face-up on the battlefield forever.
        -- ------------------------------------------------------------------
        describe("every other action-phase decision type", function()
            -- ⚠️ WHAT THIS LIST DOES AND DOES NOT MEASURE, MEASURED (S31 fence
            -- review T6). `main.lua`'s Card branch tests exactly ONE decision
            -- type -- `action_choose_action` -- and routes every other value,
            -- real or invented, through the same else-branch. So each row here
            -- passes for ANY string, and the thirteen rows together defend
            -- exactly one property: that the Card branch still sits ABOVE the
            -- decision-type gate. The first row already does that; rows two
            -- through thirteen add nothing, and adding a fourteenth measures
            -- nothing at all.
            --
            -- That is why the S31 row (`action_select_spell_slot_card_name`)
            -- is NOT the fence for the new slot kind. The real assertion is a
            -- SET RELATIONSHIP and it lives in the two tests after this loop:
            -- the kinds the walk implements must be exactly the kinds this
            -- block has a fixture for, and every decision type those fixtures
            -- actually raise must survive a dropped card. A new slot kind that
            -- forgets the drop path turns THOSE red; nothing turns this loop
            -- red except re-narrowing the gate.
            local STRANDING_TYPES = {
                "swift_reaction",
                "action_select_spell_target",
                "action_select_spell_slot_mode",
                "action_select_spell_slot_item",
                "action_select_spell_slot_card_name",
                -- S34: the position slot's prompt. Its ANSWER is a standee
                -- drag, but a dropped CARD during it is still a stray.
                "action_select_spell_slot_position",
                -- S34 Stage G: the number slot's shared-panel prompt. (The
                -- roll slot needs no row of its own -- it raises die_roll,
                -- already listed below.)
                "action_select_spell_slot_number",
                "action_select_skill_discard_spell",
                "action_select_skill_target",
                "runefold_pick",
                "liastrum_transmuter",
                "chaotic_impulse",
                "echo_of_sarstan",
                "die_roll",
            }

            for _, dtype in ipairs(STRANDING_TYPES) do
                it("speaks and returns the card during " .. dtype, function()
                    State.pending_decision = { type = dtype, player_key = "player1" }
                    local guid = "p1_unmake_" .. dtype
                    local card = make_card(guid, "Unmake")
                    tag(guid, "player1")

                    onObjectDrop("Red", card)

                    assert.is_true(
                        said_anything_about("Finish the current prompt"),
                        dtype .. " stranded the card in SILENCE; saw " .. #said .. " messages"
                    )
                    assert.are.equal(1, #returned, dtype .. " did not send the card home")
                    assert.are.equal(guid, returned[1].guid)
                    assert.are.equal("player1", returned[1].pk)
                    assert.is_nil(Bridge._pending_spell_drop, dtype .. " must not arm a spell capture")
                end)
            end

            -- --------------------------------------------------------------
            -- The load-bearing half. Two claims, and the second is only worth
            -- anything because the first bounds it:
            --
            --   1. `Phases._walk_target_slots` implements EXACTLY the slot
            --      kinds this block has a fixture for. Read out of the engine
            --      source, because the behaviour cannot answer it: an
            --      unimplemented kind aborts, so no amount of driving can tell
            --      you a FIFTH branch has appeared.
            --   2. Every decision type those fixtures actually raise survives a
            --      dropped card -- driven, not transcribed.
            --
            -- Together: add a slot kind to the walk and (1) goes red until its
            -- fixture is written, at which point (2) drives whatever type it
            -- raises through the real drop handler. That is the failure the
            -- twelve rows above cannot produce.
            -- --------------------------------------------------------------

            ---One authored slot per kind, plus the answers needed to REACH it.
            ---An item slot has no option list until an earlier slot names the
            ---unit carrying the items, so its fixture necessarily leads with a
            ---unit slot -- `on_slot` indexes `per_slot`, and there is no index
            ---a first slot could point at.
            local SLOT_KIND_FIXTURES = {
                unit = {
                    slots = { { kind = "unit", filter = "enemies", prompt = "Probe -- an enemy" } },
                    lead = {},
                },
                mode = {
                    slots = {
                        {
                            kind = "mode",
                            prompt = "Probe -- choose one",
                            options = { { value = "a", label = "A" } },
                        },
                    },
                    lead = {},
                },
                item = {
                    slots = {
                        { kind = "unit", filter = "enemies", prompt = "Probe -- an enemy" },
                        { kind = "item", on_slot = 1, prompt = "Probe -- which item?" },
                    },
                    lead = { { target_id = "victim" } },
                },
                card_name = {
                    slots = {
                        { kind = "card_name", source = "discard", prompt = "Probe -- name a card" },
                    },
                    lead = {},
                },
                -- S34: a position slot anchors on the unit an EARLIER slot
                -- named, so its fixture leads with a unit slot exactly as the
                -- item fixture does.
                position = {
                    slots = {
                        { kind = "unit", filter = "enemies", prompt = "Probe -- an enemy" },
                        { kind = "position", prompt = "Probe -- drag it to the destination" },
                    },
                    lead = { { target_id = "victim" } },
                },
                -- S34 Stage G: a roll slot raises the EXISTING die_roll type
                -- (Combat._die_override is clear here, so the prompt IS
                -- raised rather than short-circuited).
                roll = {
                    slots = { { kind = "roll", prompt = "Probe -- roll the extra die" } },
                    lead = {},
                },
                -- S34 Stage G: a number slot raises its own list-panel type.
                number = {
                    slots = { { kind = "number", min = 1, max = 3, prompt = "Probe -- how much?" } },
                    lead = {},
                },
            }

            ---🔴 S33 -- SLOT KINDS THAT RAISE NO DECISION AT ALL, and therefore have
            ---no drop path for this block to cover.
            ---
            ---`context` is engine-filled: the walk reads the field off the trigger
            ---context and steps straight to the next slot, so there is never a
            ---pending decision for a dropped card to collide with.
            ---
            ---⚠️ THE EXEMPTION IS PROVED, NOT ASSERTED. The test below drives each
            ---exempt kind through the REAL walk and fails if it raises anything --
            ---so a kind cannot be parked here to dodge writing a fixture, which is
            ---the only way this list could rot into a hole in the guard above.
            local NO_PROMPT_KINDS = { context = true }

            ---Where `require("phases")` actually found phases.lua. Resolved off
            ---`package.path` rather than hardcoded, so the scan below reads the
            ---SAME file the tests are running against -- including under
            ---`busted --lpath=...`, which is how the mutation runs that prove
            ---these two tests can go red were done.
            ---@return string|nil
            local function engine_source_path()
                for tmpl in package.path:gmatch("[^;]+") do
                    local candidate = (tmpl:gsub("%?", "phases"))
                    local fh = io.open(candidate, "r")
                    if fh then
                        fh:close()
                        return candidate
                    end
                end
                return nil
            end

            ---Every slot kind `Phases._walk_target_slots` branches on, read out
            ---of the engine source.
            ---
            ---⚠️ THE ONLY FILE-READING ASSERTION IN THIS SUITE, and it is
            ---deliberate. Everything else here is measured behaviourally, but
            ---"has a fifth branch appeared?" has no behavioural answer: an
            ---unknown kind and an unimplemented one both abort, identically --
            ---so the walk cannot be asked, only read. A file it cannot open
            ---fails loudly rather than quietly passing, because a guard that
            ---cannot go red is the exact thing this block exists to stop being.
            ---@return table<string, boolean>
            local function engine_slot_kinds()
                local path = engine_source_path()
                assert.is_not_nil(path, "could not locate phases.lua on package.path")
                local fh = io.open(path, "r")
                assert.is_not_nil(fh, "could not read " .. tostring(path))
                local src = fh:read("*a")
                fh:close()
                local kinds = {}
                for kind in src:gmatch('slot%.kind == "([%w_]+)"') do
                    kinds[kind] = true
                end
                return kinds
            end

            ---Drive one kind's fixture through the real walk and report the
            ---decision type it left on screen.
            ---@param kind string
            ---@return string|nil decision_type
            local function raise_slot_kind(kind)
                local fx = SLOT_KIND_FIXTURES[kind]
                State.current_phase = "action"
                State.add_test_unit({ unit_id = "caster", owner = "player1" })
                State.add_test_unit({ unit_id = "victim", owner = "player2", attachments = { "Scout's Boots" } })
                State.players.player1.discard = { "Unmake" }
                -- Logical-only units: the button painters would drop every
                -- entry anyway, and what is under test is the decision type.
                Bridge.show_spell_target_buttons = function() end
                Bridge.clear_unit_buttons = function() end
                -- A synthetic def, deliberately: this is about the WALK's slot
                -- vocabulary, not about any shipped card's slot list.
                Phases._walk_target_slots("player1", "Probe", { target_slots = fx.slots }, {
                    -- S276: a roll slot is asked after the payment (Phases.slot_commits_cast); this walk pins
                    -- the prompt the slot raises, so it asks it now.
                    no_defer = true,
                    on_targets = function() end,
                    on_cancel = function() end,
                    on_refused = function() end,
                })
                for _, ans in ipairs(fx.lead) do
                    State.resolve_decision(ans)
                end
                return State.pending_decision and State.pending_decision.type
            end

            it("the walk implements exactly the slot kinds this block has drop cover for", function()
                local implemented = engine_slot_kinds()
                for kind in pairs(implemented) do
                    if not NO_PROMPT_KINDS[kind] then
                        assert.is_not_nil(
                            SLOT_KIND_FIXTURES[kind],
                            "Phases._walk_target_slots grew a '"
                                .. kind
                                .. "' slot kind with no fixture here. Add one, and let the test below drive "
                                .. "whatever decision type it raises through the drop handler."
                        )
                    end
                end
                for kind in pairs(SLOT_KIND_FIXTURES) do
                    assert.is_true(
                        implemented[kind] == true,
                        "this block has a fixture for a '" .. kind .. "' slot kind the walk no longer implements"
                    )
                end
                for kind in pairs(NO_PROMPT_KINDS) do
                    assert.is_true(
                        implemented[kind] == true,
                        "this block exempts a '" .. kind .. "' slot kind the walk no longer implements"
                    )
                    assert.is_nil(SLOT_KIND_FIXTURES[kind], "'" .. kind .. "' is both exempt and fixtured -- pick one")
                    -- PROVE the exemption: drive the kind through the real walk
                    -- and require that it left nothing on screen.
                    State.current_phase = "action"
                    Phases._walk_target_slots("player1", "Probe", {
                        target_slots = { { kind = kind, field = "probe_field" } },
                    }, {
                        trigger_context = { probe_field = 7 },
                        on_targets = function() end,
                        on_cancel = function() end,
                        on_refused = function() end,
                    })
                    local raised = State.pending_decision and State.pending_decision.type
                    assert.is_nil(
                        raised,
                        "'"
                            .. kind
                            .. "' is exempt from drop cover but DID raise "
                            .. tostring(raised)
                            .. " -- it needs a fixture, not an exemption"
                    )
                end
            end)

            it("every decision type the walk can raise survives a dropped card", function()
                local covered = {}
                for _, t in ipairs(STRANDING_TYPES) do
                    covered[t] = true
                end

                for kind in pairs(SLOT_KIND_FIXTURES) do
                    -- One walk per kind, each on a clean board.
                    State.init()
                    State.placement.stage = "done"
                    returned, said = {}, {}
                    Bridge._card_owners = {}
                    Bridge._pending_spell_drop = nil
                    -- Bridge.detect_zone_card resolves a dropped Card by
                    -- searching the logical HANDS; a card in nobody's hand is
                    -- "unidentifiable" and takes the diagnose-only branch
                    -- instead, which would make this test measure the wrong
                    -- refusal.
                    State.players.player1.hand = { "Unmake" }

                    local dtype = raise_slot_kind(kind)
                    assert.is_not_nil(dtype, "the " .. kind .. " fixture raised no decision at all")
                    assert.is_true(
                        covered[dtype] == true,
                        "the " .. kind .. " slot raises '" .. dtype .. "', which the enumeration above does not list"
                    )

                    local guid = "p1_drop_" .. kind
                    local card = make_card(guid, "Unmake")
                    Bridge._card_owners[guid] = "player1"

                    onObjectDrop("Red", card)

                    assert.is_true(
                        said_anything_about("Finish the current prompt"),
                        "a card dropped under the " .. kind .. " slot's prompt (" .. dtype .. ") was swallowed"
                    )
                    assert.are.equal(1, #returned, "the " .. kind .. " slot's prompt did not send the card home")
                    assert.are.equal(guid, returned[1].guid)
                    assert.are.equal("player1", returned[1].pk)
                    assert.is_nil(Bridge._pending_spell_drop, "and must not arm a spell capture")
                end
            end)

            it("the swift_reaction drop answers through the HAND path, never the capture", function()
                -- S193 (online fix 6.10 + B17) amended this example: an OFFERED
                -- card dropped by the responder now answers the window, as the
                -- quiet-point window's drop does. The desync this example
                -- guarded stays closed: the card goes back to the hand first
                -- (the reaction's discard is by name out of the hand) and no
                -- spell-drop capture is armed. A card the window did not offer
                -- is still refused (the STRANDING_TYPES row above).
                local resolved = {}
                UI_Decision.resolve = function(payload)
                    table.insert(resolved, payload)
                end
                State.pending_decision = {
                    type = "swift_reaction",
                    player_key = "player1",
                    context = { window_type = "on_attack_declared", available_swifts = { "Unmake" } },
                }
                local card = make_card("p1_swift_desync", "Unmake")
                tag("p1_swift_desync", "player1")

                onObjectDrop("Red", card)

                assert.are.same({ { card_name = "Unmake" } }, resolved)
                assert.are.equal(1, #returned, "the card went back to the hand first")
                assert.is_nil(Bridge._pending_spell_drop, "no capture is armed")
            end)

            it("a STANDEE drop under those same types is still ignored", function()
                -- 🔴 The counterweight, and it has to be able to go red. The
                -- gate stays for non-Card drops: only the active-choice,
                -- position-pick and granted-drag decisions accept a standee.
                -- So this standee is the ACTIVATED unit -- the one case where
                -- dropping through the gate does real damage: it would commit a
                -- MOVE while a swift_reaction window owns the decision slot.
                -- An anonymous prop would prove nothing, because
                -- _handle_action_unit_drop bails on an unknown GUID anyway.
                local uid = State.add_test_unit({ guid = "active_standee", owner = "player1" })
                State.current_activation = { unit_id = uid, player_key = "player1", ap = 2 }
                local resolved = {}
                UI_Decision.resolve = function(payload)
                    table.insert(resolved, payload)
                end
                State.pending_decision = { type = "swift_reaction", player_key = "player1" }
                local standee = _tts_mock.make_object({
                    guid = "active_standee",
                    type = "Generic",
                    getPosition = function()
                        return { x = 9, y = 1, z = 9 }
                    end,
                })

                onObjectDrop("Red", standee)

                assert.are.equal(
                    0,
                    #resolved,
                    "a standee dropped during a swift window must not commit a move; got " .. #resolved
                )
                -- Owner fix 2026-12-08: the standee is put back where the
                -- engine has it (hot seat too) and the dropper is told why,
                -- once -- it used to stay silent and leave it where it fell.
                assert.are.equal(1, #said, "one line; saw: " .. table.concat(said, " | "))
                assert.is_truthy(said[1]:find("Finish the current prompt first", 1, true), said[1])
                assert.are.equal(0, #returned)
            end)
        end)
    end)

    -- ==================================================================
    -- B5. The Ambush affordance must erode by the radius of the standee
    --     that will ACTUALLY be dropped, i.e. the one the validator
    --     (`Bridge.ambush_deploy_ok` -> `_placed_standee_radius(standee_obj)`)
    --     will measure -- not the no-standee fallback.
    -- ==================================================================

    describe("B5 the Ambush deploy ring erodes by the real standee radius", function()
        local HALF = 8 -- the fixture piece is a 16-inch square
        local FALLBACK = 0.75 -- bridge.lua's FALLBACK_BASE_RADIUS_INCHES
        local BIG = 1.15 -- measured radius of a real standee on this table
        local vector_spy
        local original_svl

        local function square_fp(cx, cz, half)
            return Geometry.make_footprint({
                {
                    { cx - half, cz - half },
                    { cx + half, cz - half },
                    { cx + half, cz + half },
                    { cx - half, cz + half },
                },
            }, { cx, cz }, 0)
        end

        local function register_mire()
            Terrain.register_terrain({
                guid = "mire_1",
                card_name = "Deathshroud Mire",
                owner = "player1",
                position = { 0, 0, 0 },
                footprint = square_fp(0, 0, HALF),
                rotation_y = 0,
            })
        end

        local function stage(player_key, ...)
            local list = {}
            for _, card_name in ipairs({ ... }) do
                table.insert(list, { card_name = card_name })
            end
            State.deploy_state = {
                active_deployer = player_key,
                sub_phase = "placing",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            State.deploy_state.staged[player_key] = list
        end

        ---Put standees on the table for `getAllObjects` to enumerate, with
        ---their base radii seeded straight into Bridge._base_radius_cache so
        ---no real geometry is needed.
        ---@param specs table[] {{name=, guid=, radius=, type=}}
        local function put_standees(specs)
            local objs = {}
            for _, s in ipairs(specs) do
                local obj = _tts_mock.make_object({
                    guid = s.guid,
                    type = s.type or "Generic",
                    getName = function()
                        return s.name
                    end,
                })
                Bridge._base_radius_cache[s.guid] = s.radius
                table.insert(objs, obj)
            end
            _G.getAllObjects = function()
                return objs
            end
        end

        ---Half-extent of the drawn violet ring, or nil when NO violet ring was
        ---drawn at all. The fixture piece is a square centred on the origin, so
        ---an erosion by r must land at HALF - r.
        ---@return number|nil
        local function violet_half_extent()
            local call = vector_spy.calls[#vector_spy.calls]
            if not call then
                return nil
            end
            local last = call.vals[1] or {}
            local best = nil
            for _, ln in ipairs(last) do
                local c = ln.color
                local want = Bridge.AMBUSH_DEPLOY_OUTLINE_COLOR
                if c and c[1] == want[1] and c[2] == want[2] and c[3] == want[3] then
                    for _, pt in ipairs(ln.points or {}) do
                        local m = math.max(math.abs(pt[1]), math.abs(pt[3]))
                        if not best or m > best then
                            best = m
                        end
                    end
                end
            end
            return best
        end

        before_each(function()
            State.round = 1
            State.deployment_zone = { player1 = 1, player2 = 4 }
            Bridge._base_radius_cache = {}
            Bridge._reinforcement_anchors = { player_key = nil, list = {} }
            Bridge._movement_range = nil
            Bridge._bid_zone_highlighted = { player1 = false, player2 = false }
            Bridge._deployment_zones_visible = false
            original_svl = Global.setVectorLines
            vector_spy = spy.new(function() end)
            Global.setVectorLines = vector_spy -- luacheck: ignore 122
        end)

        after_each(function()
            Global.setVectorLines = original_svl -- luacheck: ignore 122
        end)

        it("erodes by the staged Ambush standee's radius, not the 0.75 fallback", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            put_standees({ { name = "Duskwood Prowler", guid = "prowler_1", radius = BIG } })

            Bridge._render_overlays()

            local extent = violet_half_extent()
            assert.is_not_nil(extent, "fixture precondition: a violet ring was drawn")
            assert.is_true(
                math.abs(extent - (HALF - BIG)) < 0.01,
                string.format(
                    "ring half-extent %.4f, expected %.4f (erosion by the real %.2f base)",
                    extent,
                    HALF - BIG,
                    BIG
                )
            )
            assert.is_true(
                math.abs(extent - (HALF - FALLBACK)) > 0.01,
                "the ring must NOT still be the 0.75-eroded polygon -- that is the over-promise"
            )
        end)

        it("takes the MAXIMUM radius when several Ambush standees are staged", function()
            -- Eroding by too much under-promises ground (safe -- the player
            -- just gets a smaller legal area); eroding by too little
            -- over-promises it, which is the bug. So max, never min.
            register_mire()
            stage("player1", "Duskwood Prowler", "Farsight Ambusher")
            put_standees({
                { name = "Farsight Ambusher", guid = "ambusher_1", radius = 0.9 },
                { name = "Duskwood Prowler", guid = "prowler_1", radius = BIG },
            })

            Bridge._render_overlays()

            local extent = violet_half_extent()
            assert.is_true(
                math.abs(extent - (HALF - BIG)) < 0.01,
                string.format("ring half-extent %.4f, expected the LARGEST base %.4f", extent, HALF - BIG)
            )
        end)

        it("ignores standees whose card is staged but carries no Ambush", function()
            register_mire()
            stage("player1", "Duskwood Prowler", "Barrow Defiler")
            put_standees({
                -- A huge non-Ambush base must not shrink the ring: it can never
                -- be the model dropped on Concealing ground.
                { name = "Barrow Defiler", guid = "defiler_1", radius = 3.0 },
                { name = "Duskwood Prowler", guid = "prowler_1", radius = BIG },
            })

            Bridge._render_overlays()

            local extent = violet_half_extent()
            assert.is_true(
                math.abs(extent - (HALF - BIG)) < 0.01,
                string.format("ring half-extent %.4f, expected %.4f", extent, HALF - BIG)
            )
        end)

        -- 🔴 NO MEASURABLE STANDEE => NO RING. Retargeted in the S30 review
        -- round (F8), coordinated with `Bridge._ambush_deploy_radius` now
        -- returning nil rather than the 0.75" fallback when it cannot measure a
        -- matching standee.
        --
        -- These two tests used to PIN the 0.75 fallback as intended behaviour.
        -- It is not: the ring is drawn as `Geometry.offset_polygon(poly, -r)`,
        -- so a SMALLER r leaves a LARGER polygon. Falling back to 0.75 while
        -- `Bridge.ambush_deploy_ok` validates against the real ~1.15" base
        -- re-promises the same ~0.4" band of refused ground that B5 was written
        -- to remove -- byte for byte the pre-S30 bug, and silently. Drawing
        -- nothing is the safe direction: it promises no ground at all, matching
        -- the choice already made beside the offset_polygon-nil case in the
        -- same block.
        it("draws NO ring when no standee on the table can be measured", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            _G.getAllObjects = function()
                return {}
            end

            Bridge._render_overlays()

            assert.is_nil(
                violet_half_extent(),
                "an unmeasurable base must draw nothing -- the 0.75 fallback re-promises the "
                    .. "band the validator refuses, which is the pre-S30 bug"
            )
        end)

        it("uses the alias-aware matcher, so a mod-side Nickname typo still counts", function()
            -- "Fasrsight Ambusher" is a real shipped Nickname typo, already in
            -- Bridge.STANDEE_NAME_ALIASES. A second name rule here would miss
            -- it and silently fall back to 0.75.
            register_mire()
            stage("player1", "Farsight Ambusher")
            put_standees({ { name = "Fasrsight Ambusher 2", guid = "ambusher_typo", radius = BIG } })

            Bridge._render_overlays()

            local extent = violet_half_extent()
            assert.is_true(
                math.abs(extent - (HALF - BIG)) < 0.01,
                string.format("ring half-extent %.4f, expected %.4f", extent, HALF - BIG)
            )
        end)

        it("ignores a CARD that happens to share the staged card's name", function()
            -- Bridge.place_unit renames a unit's physical card to the standee's
            -- name, so a name-only scan would measure a Card's bounds and erode
            -- by the wrong number entirely. With the card rejected there is
            -- nothing left to measure, so nothing is drawn (see above).
            register_mire()
            stage("player1", "Duskwood Prowler")
            put_standees({ { name = "Duskwood Prowler", guid = "prowler_card", radius = 3.0, type = "Card" } })

            Bridge._render_overlays()

            assert.is_nil(violet_half_extent(), "a Card is not a standee, so nothing was measurable")
        end)

        it(
            "still erodes by the MEASURED radius when a standee is there (the fallback is not silently everywhere)",
            function()
                -- The counterweight to the two no-ring tests above: proving that
                -- "no ring" is the unmeasurable case only, and that the measured
                -- case still erodes by the real base rather than by 0.75.
                register_mire()
                stage("player1", "Duskwood Prowler")
                put_standees({ { name = "Duskwood Prowler", guid = "prowler_measured", radius = BIG } })

                Bridge._render_overlays()

                local extent = violet_half_extent()
                assert.is_not_nil(extent, "a measurable standee must still produce a ring")
                assert.is_true(
                    math.abs(extent - (HALF - BIG)) < 0.01,
                    string.format("ring half-extent %.4f, expected %.4f", extent, HALF - BIG)
                )
                assert.is_true(
                    math.abs(extent - (HALF - FALLBACK)) > 0.01,
                    string.format("and NOT the %.2f fallback", FALLBACK)
                )
            end
        )
    end)
end)
