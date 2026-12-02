-- A composite model (scripts/policy/composite.py): heads, then the ranker.
return {
    kind = "composite",
    ranker = "ranker.lua",
    heads = {
        { label = "u_died", file = "head_u_died.lua" },
        { label = "u_dealt_value", file = "head_u_dealt_value.lua" },
    },
}
