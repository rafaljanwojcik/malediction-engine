-- A kind-model composite (scripts/policy/study4.py): heads -> per-kind summaries -> kind.lua.
return {
    kind = "composite_kind",
    kind_model = "kind.lua",
    heads = {
        { label = "u_died", file = "head_u_died.lua" },
        { label = "u_dealt_value", file = "head_u_dealt_value.lua" },
    },
    kinds = { "move", "charge", "shift", "end", "attack", "skill", "spell", "other" },
}
