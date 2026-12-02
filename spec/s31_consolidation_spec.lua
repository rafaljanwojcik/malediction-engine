-- S31 consolidation: the two defects the final verifier found, both of which
-- turn a *recoverable* prompt into an *unrecoverable* one.
--
-- 1. A COMPELLED UNIT SLOT WITH NOTHING PAINTED IS A FREEZE. `mandatory`
--    suppresses the Cancel button, so on a unit slot the purple Target buttons
--    are the entire answer surface. `Bridge.show_spell_target_buttons` SKIPS a
--    unit whose GUID resolves to no live object -- silently, by design, without
--    throwing -- so a scan that painted nothing still returns cleanly. Reading
--    only `pcall`'s success flag therefore left the slot compelled with no live
--    control at all. The function now returns the COUNT and the walk un-compels
--    on zero.
--
-- 2. A `swift_reaction` ANSWERED WITH A NAME-LESS ENVELOPE LIVELOCKED. Indexing
--    a string in Lua yields nil rather than throwing, so the bare string "pass"
--    -- a legal answer shape for this type, since DECISION_BTN_CHOICES lists it
--    -- produced `chosen_swift = nil`. A nil-guard downstream stopped the throw
--    and left 24 re-raises with the caller's continuation never firing: a caught
--    throw traded for a bounded livelock. Unreachable from a seat; reachable by
--    a driver, a replay and Stage 3's bot.
--
-- Both are fenced here rather than in the wave specs because neither is about a
-- card: they are properties of the prompt machinery that any future mandatory
-- slot and any future reaction window inherit.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("actions")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("effects.legacies")
require("effects.active_relics")
require("phases")
require("terrain")
require("endgame")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S31 consolidation", function()
    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        State.current_phase = "action"
        State.active_player = "player1"
        State.players.player1.echo = 30
        State.players.player2.echo = 30
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- =========================================================
    -- 1. Bridge.show_spell_target_buttons reports what it painted
    -- =========================================================

    describe("show_spell_target_buttons returns the number painted", function()
        ---Resolve only the GUIDs named, and nil for everything else. That nil is
        ---the production case the count exists for -- a logical-only unit, a
        ---standee never bound, or a GUID gone stale across a Global re-push.
        ---`_tts_mock` restores the global afterwards.
        ---@param live table<string, boolean>
        local function only_these_guids_exist(live)
            _G.getObjectFromGUID = function(guid)
                if not live[guid] then
                    return nil
                end
                return {
                    createButton = function() end,
                    getGUID = function()
                        return guid
                    end,
                }
            end
        end

        it("counts only the units whose GUID resolves to a live object", function()
            State.units["live"] = { guid = "guid_live", card_name = "Arcane Sentinel", owner = "player1" }
            State.units["dead"] = { guid = "guid_missing", card_name = "Arcane Sentinel", owner = "player1" }
            only_these_guids_exist({ guid_live = true })

            local painted = Bridge.show_spell_target_buttons({
                { unit_id = "live", card_name = "Arcane Sentinel" },
                { unit_id = "dead", card_name = "Arcane Sentinel" },
            })

            assert.are.equal(
                "number",
                type(painted),
                "the count is load-bearing: _prompt_spell_target un-compels on zero, and a nil reads as 'not zero'"
            )
            assert.are.equal(1, painted, "a unit with no live object must not be counted as painted")
        end)

        it("returns 0 when nothing could be painted, rather than failing", function()
            State.units["dead"] = { guid = "guid_missing", card_name = "Arcane Sentinel", owner = "player1" }
            only_these_guids_exist({})

            local ok, painted = pcall(Bridge.show_spell_target_buttons, {
                { unit_id = "dead", card_name = "Arcane Sentinel" },
            })

            assert.is_true(ok, "it must not throw -- the pcall flag is what used to be the ONLY signal")
            assert.are.equal(0, painted, "and 0 is the signal that replaces it")
        end)
    end)

    -- =========================================================
    -- 2. A name-less swift_reaction answer closes the window
    -- =========================================================

    describe("a swift_reaction answer naming no swift closes the window", function()
        ---Drive a timing window with a responder holding one playable swift, and
        ---answer it with `answer`. Returns the delivered result and how many
        ---times the window was raised.
        ---@param answer any
        ---@return table|nil result
        ---@return number raises
        local function drive(answer)
            State.units["u1"] = {
                guid = "guid_u1",
                card_name = "Arcane Sentinel",
                owner = "player1",
                position = { 0, 1, 0 },
            }
            State.players.player2.hand = { "Runefold Ward" }
            local raises = 0
            State._decision_auto_resolver = function(d)
                if d.type ~= "swift_reaction" then
                    return nil
                end
                raises = raises + 1
                return answer
            end
            local delivered = nil
            SpellsSwift.check_timing_window("spell_play", {
                player_key = "player1",
                card_name = "Twin Flames",
            }, function(result)
                delivered = result
            end)
            return delivered, raises
        end

        it("delivers responded=false for the bare string 'pass' instead of re-raising", function()
            local delivered, raises = drive("pass")

            assert.is_not_nil(delivered, "the caller's continuation must fire -- a livelock never delivers")
            assert.is_false(delivered.responded, "no reaction was offered, and that is what must be reported")
            assert.is_true(
                raises <= 2,
                "the window must close, not spin: the measured defect was 24 raises and no delivery, got " .. raises
            )
        end)

        it("delivers responded=false for an envelope with no card_name", function()
            -- The same hole with a different key. `{ targets = {...} }` is a
            -- shape a bot composes naturally, and it names no swift either.
            local delivered, raises = drive({ targets = {} })

            assert.is_not_nil(delivered, "the caller's continuation must fire")
            assert.is_false(delivered.responded)
            assert.is_true(raises <= 2, "got " .. raises .. " raises")
        end)

        it("still plays a swift that IS named", function()
            -- The control that keeps the two above honest: a guard that closed
            -- the window on EVERY answer would satisfy both of them.
            local delivered, raises = drive({ card_name = "Runefold Ward" })

            assert.is_not_nil(delivered)
            assert.is_true(delivered.responded, "a named swift must still be played")
            assert.is_true(raises >= 1)
        end)
    end)
end)
