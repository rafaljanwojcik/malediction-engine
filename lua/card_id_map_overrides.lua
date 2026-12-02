-- Manual CARD_ID_MAP overrides for the 10 seeker deck boxes.
--
-- Each seeker bag ships its own CustomDeck sprite sheet, so the cards inside
-- use CardIDs that are distinct from the main deckbuilder's CardIDs even
-- when they represent the same card. scripts/build_card_id_map.py matches
-- these by perceptual hash against external reference images; for the
-- seeker + seeker-legacy tiles the best Hamming distance exceeded the safe
-- threshold of 16, so they were left unmapped.
--
-- Rather than loosen the threshold globally (and risk mismatching unrelated
-- cards), this file hand-maps the 13 entries the unpack flow actually needs:
-- one Seeker card and (where missing) one Legacy card per seeker bag.
--
-- Verified via live Setup.unpack_deck_box inspection: every CardID below was
-- observed in the named seeker's bag deck at tile 24 (Seeker) or tile 25
-- (Legacy).

local SEEKER_OVERRIDES = {
    -- Seekers (each bag's tile 24)
    [17024] = "Sigrith Andravos",
    [17224] = "Auric Evenhand",
    [17324] = "In'Gor, the Spiritbound",
    [17424] = "Polinore, Prime Archivist",
    [17524] = "Thundersteps",
    [17624] = "Vorendal, the Dreadheart",
    [17724] = "Countess Morrida Umberland",
    [17924] = "Griza, Lingering Wound",
    [18024] = "Londriel, Spellwarden",
    -- Legacies (each bag's tile 25) not already mapped by build_card_id_map.py
    [17225] = "Will of the Forge",
    [17325] = "Effigy of Chaos",
    [17425] = "Runefold Gauntlet",
    [18025] = "Ark of Lamentation",
}

if CARD_ID_MAP then
    for cid, name in pairs(SEEKER_OVERRIDES) do
        CARD_ID_MAP[cid] = name
    end
end
