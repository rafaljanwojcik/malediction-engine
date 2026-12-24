-- ActiveRelics: enumerate currently-usable active-relic buttons for the
-- activated unit. Surfaced by Phases._prompt_action via the engineActiveRelics
-- HUD panel (Phase 2H-36).
--
-- Active relics covered:
--   * Fang of the Damned — emits two buttons (melee, ranged); each only if
--     at least one valid target exists for that attack type.
--   * Spelleater Mask — emits one button when the owner has a channel/swift
--     spell in hand.
--   * Everkeep Reliquary — emits one button when there's at least one relic
--     in State.relic_display to swap to. Phase 2H-37 reclassification: was
--     formerly an on_activation_start auto-fire; the auto-prompt clobbered
--     itself against action_choose_action and never made it to the seat.
--
-- Tempest Scepter is purely event-driven (free LoS shots in on_attack_resolved)
-- so it does not need a button.
--
-- Depends on: State, Combat, CARD_DB.

ActiveRelics = {}

-- Maximum buttons the engineActiveRelics panel can render. Matches the slot
-- count in lua/ui.lua. Raising this requires bumping the panel XML + handlers.
local MAX_BUTTONS = 4

---@param unit table Unit record from State.units
---@param relic_name string
---@return boolean
local function _has_attachment(unit, relic_name)
    if not unit or not unit.attachments then
        return false
    end
    for _, att in ipairs(unit.attachments) do
        if att == relic_name then
            return true
        end
    end
    return false
end

---@param unit_id string
---@return boolean has_melee
---@return boolean has_ranged
local function _fang_target_availability(unit_id)
    local has_melee, has_ranged = false, false
    if not Combat then
        return has_melee, has_ranged
    end
    local attacker = State.units[unit_id]
    if not attacker then
        return has_melee, has_ranged
    end
    for tid, target in pairs(State.units) do
        if target.owner ~= attacker.owner then
            if not has_melee and Combat.validate_melee_attack then
                local ok = Combat.validate_melee_attack(unit_id, tid)
                if ok and ok.valid then
                    has_melee = true
                end
            end
            if not has_ranged and Combat.validate_ranged_attack then
                local ok = Combat.validate_ranged_attack(unit_id, tid)
                if ok and ok.valid then
                    has_ranged = true
                end
            end
            if has_melee and has_ranged then
                break
            end
        end
    end
    return has_melee, has_ranged
end

---@param owner string Player key
---@return boolean
local function _hand_has_spell(owner)
    local player = State.players and State.players[owner]
    if not player or not player.hand then
        return false
    end
    for _, name in ipairs(player.hand) do
        local card = CARD_DB and CARD_DB[name]
        if card and (card.card_type == "channel" or card.card_type == "swift") then
            return true
        end
    end
    return false
end

---Return active-relic buttons currently usable by the activated unit.
---Caps the list at MAX_BUTTONS (4) to match the HUD panel slot count.
---@param unit_id string
---@return table[] Array of { button_id, label, relic_name, kind, attack_type? }
function ActiveRelics.get_available(unit_id)
    local result = {}
    local act = State.current_activation
    if not act or act.unit_id ~= unit_id then
        return result
    end
    local unit = State.units[unit_id]
    if not unit then
        return result
    end

    -- Fang of the Damned: melee + ranged variants. Suppress entirely when
    -- bearer health is at or below the 3 self-damage cost — using it would
    -- defeat the bearer (and the engine refuses anyway for the same reason).
    -- S292 (ring C4): not under Dreadheart's Presence ("cannot perform
    -- attacks"): the Fang's use IS an attack (Actions.use_fang refuses it).
    if
        _has_attachment(unit, "Fang of the Damned")
        and not act.fang_used
        and not (Actions and Actions.attack_banned and Actions.attack_banned(unit_id))
        and (unit.health or 0) > 3
    then
        local has_melee, has_ranged = _fang_target_availability(unit_id)
        if has_melee then
            table.insert(result, {
                button_id = "fang_melee",
                label = "Fang (melee)",
                relic_name = "Fang of the Damned",
                kind = "attack",
                attack_type = "melee",
            })
        end
        if has_ranged then
            table.insert(result, {
                button_id = "fang_ranged",
                label = "Fang (ranged)",
                relic_name = "Fang of the Damned",
                kind = "attack",
                attack_type = "ranged",
            })
        end
    end

    -- Spelleater Mask: needs at least one channel/swift card in hand
    if _has_attachment(unit, "Spelleater Mask") and not act.spelleater_used then
        if _hand_has_spell(unit.owner) then
            table.insert(result, {
                button_id = "spelleater",
                label = "Spelleater",
                relic_name = "Spelleater Mask",
                kind = "spell_pick",
            })
        end
    end

    -- Everkeep Reliquary: needs at least one relic still in the display to
    -- swap to. Once per activation. The swap is symmetric — Everkeep ends
    -- up in the display slot the chosen relic just vacated.
    if _has_attachment(unit, "Everkeep Reliquary") and not act.everkeep_used then
        if State.relic_display and #State.relic_display > 0 then
            table.insert(result, {
                button_id = "everkeep",
                label = "Everkeep",
                relic_name = "Everkeep Reliquary",
                kind = "relic_swap",
            })
        end
    end

    -- Cap to MAX_BUTTONS — preserves first-N ordering.
    while #result > MAX_BUTTONS do
        table.remove(result)
    end

    return result
end

function ActiveRelics.reset()
    -- No persistent state; per-activation usage lives in State.current_activation.
end
