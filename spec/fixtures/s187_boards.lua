-- S187 fixture: reduced boards written by hand from the pilot02 live game (Red = the Normal bot,
-- Thundersteps; Blue = Sigrith). Positions, health, exhaustion, relics and mastery follow the live
-- game at the start of the named Red activation. BOTH HANDS ARE INVENTED: each hand is its size only,
-- filled with unit cards (Red: Tarok Beast, Blue: Citadel Crossbowman) -- the bot reads only the
-- opponent's hand size and echo. Initiative and last player as in the game.
--
-- Terrain: the seven pieces of that game, as { seeker, index into scripts/bot_match/terrain_fixture.lua,
-- x, z, yaw } (the harness's own records of the shipped terrain cards).
--
-- Unit rows: { id, card, owner ("R" / "B"), x, z, hp (nil = full), exhausted, deployed this round,
-- carries = { attachment.. } }.
local R, B = "player1", "player2"

local T3 = "deployed_thundersteps_3"
local CMD5 = "deployed_warfront_commander_5"
local SIG6 = "deployed_sigrith_andravos_6"
local CMD7 = "deployed_warfront_commander_7"
local TOTEM8 = "deployed_primal_totem_8"
local KNIGHT9 = "deployed_knight_of_astaris_9"
local BERS10 = "deployed_bloodfrenzy_berserker_10"
local XBOW11 = "deployed_citadel_crossbowman_11"
local PRIEST12 = "deployed_valcarist_priest_12"
local CABRA13 = "deployed_cabra_mauler_13"
local REV14 = "deployed_armored_revenant_14"
local CABRA15 = "deployed_cabra_mauler_15"
local BERS16 = "deployed_bloodfrenzy_berserker_16"

local function u(id, card, owner, x, z, hp, exhausted, deployed, carries)
    return {
        id = id,
        card = card,
        owner = owner,
        x = x,
        z = z,
        hp = hp,
        exhausted = exhausted or false,
        deployed = deployed or false,
        carries = carries or {},
    }
end

local boards = {}

-- R4, Thundersteps' activation (Blue 30, Red 20; Red has the initiative).
boards.R4_thundersteps = {
    round = 4,
    active = T3,
    mastery = { [R] = 20, [B] = 30 },
    initiative = R,
    last_player = B,
    red_hand = 3,
    blue_hand = 1,
    red_echo = 13,
    blue_echo = 8,
    units = {
        u(T3, "Thundersteps", R, -2.8, 8.7, nil, false, false, { "Helm of Wrath" }),
        u(TOTEM8, "Primal Totem", R, -0.5, 5.5),
        u(BERS10, "Bloodfrenzy Berserker", R, 6.1, 14.1, 11, false, false, { "Guardian's Aegis" }),
        u(CABRA13, "Cabra Mauler", R, 5.6, 11.6, nil, false, true),
        u(CMD5, "Warfront Commander", B, -0.6, -7.6),
        u(SIG6, "Sigrith Andravos", B, 3.1, -5.7, nil, false, false, { "Spelleater Mask", "Great Shield" }),
        u(CMD7, "Warfront Commander", B, -8.2, -12.2, 8, false, false, { "Vengeance and Retribution", "Great Shield" }),
        u(KNIGHT9, "Knight of Astaris", B, 1.5, -4.5, 9),
        u(XBOW11, "Citadel Crossbowman", B, -0.1, -5.0),
        u(PRIEST12, "Valcarist Priest", B, 1.0, -7.6, nil, false, true),
    },
}

-- R5, Berserker #10's activation (every other Red unit has acted).
boards.R5_berserker10 = {
    round = 5,
    active = BERS10,
    mastery = { [R] = 20, [B] = 30 },
    initiative = R,
    last_player = B,
    red_hand = 2,
    blue_hand = 0,
    red_echo = 19,
    blue_echo = 7,
    units = {
        u(T3, "Thundersteps", R, -6.5, 8.6, nil, true, false, { "Helm of Wrath" }),
        u(TOTEM8, "Primal Totem", R, -0.5, 5.5, nil, true),
        u(BERS10, "Bloodfrenzy Berserker", R, 3.4, 8.0, 14, false, false, { "Guardian's Aegis" }),
        u(CABRA13, "Cabra Mauler", R, 3.4, 3.0, 4, true),
        u(CMD5, "Warfront Commander", B, 4.5, -2.5, nil, true),
        u(SIG6, "Sigrith Andravos", B, 6.5, -4.6, nil, false, false, { "Spelleater Mask", "Great Shield" }),
        u(CMD7, "Warfront Commander", B, 3.0, -6.5, 10, true, false, { "Vengeance and Retribution", "Great Shield" }),
        u(KNIGHT9, "Knight of Astaris", B, 5.1, 1.3, 9),
        u(XBOW11, "Citadel Crossbowman", B, 5.0, -4.0),
        u(PRIEST12, "Valcarist Priest", B, 4.5, -5.1),
        u(REV14, "Armored Revenant", B, 5.8, 2.7, nil, true, true),
    },
}

-- R6, Thundersteps' activation (Blue 36: every Red unit's death is Blue's winning kill).
boards.R6_thundersteps = {
    round = 6,
    active = T3,
    mastery = { [R] = 20, [B] = 36 },
    initiative = B,
    last_player = B,
    red_hand = 1,
    blue_hand = 1,
    red_echo = 24,
    blue_echo = 13,
    units = {
        u(T3, "Thundersteps", R, -6.5, 8.6, nil, false, false, { "Helm of Wrath" }),
        u(BERS10, "Bloodfrenzy Berserker", R, 2.3, 12.9, 14, false, false, { "Guardian's Aegis" }),
        u(CABRA15, "Cabra Mauler", R, -9.3, 8.0, nil, false, true),
        u(CMD5, "Warfront Commander", B, 4.5, -2.5),
        u(SIG6, "Sigrith Andravos", B, 6.6, -2.3, nil, false, false, { "Spelleater Mask", "Great Shield" }),
        u(CMD7, "Warfront Commander", B, 3.0, -6.5, 12, false, false, { "Vengeance and Retribution", "Great Shield" }),
        u(KNIGHT9, "Knight of Astaris", B, 5.1, 1.3, 11),
        u(XBOW11, "Citadel Crossbowman", B, 5.7, -1.1, nil, true),
        u(PRIEST12, "Valcarist Priest", B, 4.5, -5.1),
        u(REV14, "Armored Revenant", B, 5.8, 2.7),
    },
}

-- R7, Berserker #16's activation (fresh; Thundersteps still to act).
boards.R7_berserker16 = {
    round = 7,
    active = BERS16,
    mastery = { [R] = 20, [B] = 36 },
    initiative = B,
    last_player = B,
    red_hand = 1,
    blue_hand = 0,
    red_echo = 27,
    blue_echo = 26,
    units = {
        u(T3, "Thundersteps", R, -9.9, 5.2, nil, false, false, { "Helm of Wrath" }),
        u(BERS10, "Bloodfrenzy Berserker", R, -7.7, 12.9, 5, true, false, { "Guardian's Aegis" }),
        u(CABRA15, "Cabra Mauler", R, -9.2, 7.8, nil, true),
        u(BERS16, "Bloodfrenzy Berserker", R, -7.5, 3.6, nil, false, true),
        u(CMD5, "Warfront Commander", B, 6.0, 6.8, nil, true),
        u(SIG6, "Sigrith Andravos", B, 7.5, 6.5, nil, false, false, { "Spelleater Mask", "Great Shield" }),
        u(CMD7, "Warfront Commander", B, 6.5, 8.0, 12, true, false, { "Vengeance and Retribution", "Great Shield" }),
        u(KNIGHT9, "Knight of Astaris", B, 3.7, 12.1, 11),
        u(XBOW11, "Citadel Crossbowman", B, 5.7, -1.1),
        u(PRIEST12, "Valcarist Priest", B, 7.2, -0.5, nil, true),
        u(REV14, "Armored Revenant", B, 3.3, 10.4, 12),
    },
}

-- R7, Thundersteps' activation: the Revenant stands alone and exhausted at (-0.9, 8.6).
boards.R7_thundersteps = {
    round = 7,
    active = T3,
    mastery = { [R] = 20, [B] = 36 },
    initiative = B,
    last_player = B,
    red_hand = 1,
    blue_hand = 0,
    red_echo = 27,
    blue_echo = 26,
    units = {
        u(T3, "Thundersteps", R, -9.9, 5.2, nil, false, false, { "Helm of Wrath" }),
        u(BERS10, "Bloodfrenzy Berserker", R, -7.7, 12.9, 5, true, false, { "Guardian's Aegis" }),
        u(CABRA15, "Cabra Mauler", R, -9.2, 7.8, nil, true),
        u(BERS16, "Bloodfrenzy Berserker", R, -7.5, 3.6, nil, true, true),
        u(CMD5, "Warfront Commander", B, 6.0, 6.8, nil, true),
        u(SIG6, "Sigrith Andravos", B, 7.5, 6.5, nil, false, false, { "Spelleater Mask", "Great Shield" }),
        u(CMD7, "Warfront Commander", B, 6.5, 8.0, 12, true, false, { "Vengeance and Retribution", "Great Shield" }),
        u(KNIGHT9, "Knight of Astaris", B, 3.7, 12.1, 11),
        u(XBOW11, "Citadel Crossbowman", B, 5.7, -1.1),
        u(PRIEST12, "Valcarist Priest", B, 7.2, -0.5, nil, true),
        u(REV14, "Armored Revenant", B, -0.9, 8.6, 12, true),
    },
}

return {
    R = R,
    B = B,
    ids = {
        T3 = T3,
        CMD5 = CMD5,
        SIG6 = SIG6,
        CMD7 = CMD7,
        TOTEM8 = TOTEM8,
        KNIGHT9 = KNIGHT9,
        BERS10 = BERS10,
        XBOW11 = XBOW11,
        PRIEST12 = PRIEST12,
        CABRA13 = CABRA13,
        REV14 = REV14,
        CABRA15 = CABRA15,
        BERS16 = BERS16,
    },
    terrain = {
        { "thundersteps", 5, 0, 0, 0 },
        { "sigrith", 1, -2, 11, 0 },
        { "thundersteps", 1, -4, -12, 90 },
        { "sigrith", 5, 11, 2, 0 },
        { "thundersteps", 4, 8, -10, 0 },
        { "sigrith", 2, -11, 0, 0 },
        { "thundersteps", 2, -12, -7, 0 },
    },
    boards = boards,
}
