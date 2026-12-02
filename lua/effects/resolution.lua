-- ResolutionStack: LIFO stack for tracking nested effect resolution.
-- Prevents infinite recursion in counter-spell chains and reactive swift nesting.
-- Phase 2F-1: foundational infrastructure for swift spell reactivity.

ResolutionStack = {}
ResolutionStack._stack = {}
ResolutionStack.MAX_DEPTH = 10

---Push an entry onto the resolution stack.
---@param entry table {type=string, source_id=string, context=table}
---@return boolean false if stack would exceed MAX_DEPTH
function ResolutionStack.push(entry)
    if #ResolutionStack._stack >= ResolutionStack.MAX_DEPTH then
        return false
    end
    table.insert(ResolutionStack._stack, entry)
    return true
end

---Pop and return the top entry from the stack.
---@return table|nil
function ResolutionStack.pop()
    if #ResolutionStack._stack == 0 then
        return nil
    end
    return table.remove(ResolutionStack._stack)
end

---Peek at the top entry without removing it.
---@return table|nil
function ResolutionStack.peek()
    if #ResolutionStack._stack == 0 then
        return nil
    end
    return ResolutionStack._stack[#ResolutionStack._stack]
end

---Return current stack depth.
---@return number
function ResolutionStack.depth()
    return #ResolutionStack._stack
end

---Check if any entry on the stack matches the given type.
---@param type_str string
---@return boolean
function ResolutionStack.is_resolving(type_str)
    for _, entry in ipairs(ResolutionStack._stack) do
        if entry.type == type_str then
            return true
        end
    end
    return false
end

---Clear the entire stack.
---
---TEST-ONLY as of S28 Stage F: the only callers are spec `before_each` blocks,
---`SpellsSwift.reset()` (itself test-only) and lua/test_harness.lua. Production
---recovery goes through `ResolutionStack.clear_stranded` below, which is loud.
---Do not add a silent production caller here.
function ResolutionStack.reset()
    ResolutionStack._stack = {}
end

---Drop every frame still on the stack at a boundary, loudly.
---
---THE LEAK THIS EXISTS FOR (found by the S28 Wave 1 review round). A frame is
---pushed by `Spells.play_spell` and by `SpellsSwift._play_reactive_swift`, and
---popped by that cast's own completion (`resolver_done` / `close_out`). Those
---completions are reached from inside `State.resolve_decision`'s pcall whenever
---a prompt suspends the cast, so a throw downstream is SWALLOWED and the pop
---never runs. The frame is then permanent.
---
---Ten of those and `ResolutionStack.depth() >= MAX_DEPTH` forever, at which
---point `SpellsSwift.check_timing_window` short-circuits at its depth guard and
---returns `{ responded = false }` for EVERY reactive window: no counter-spells,
---no Ward of Valcaris, no Retribution, for the rest of the session — with
---nothing whatsoever in the log to say why. S28 Wave 1 made the
---`damage_about_to_be_dealt` window prompt for the first time ever, so this is
---no longer a theoretical path.
---
---Called at the ACTIVATION boundary, from the listener in
---`Spells._register_cleanup`. That is a safe place to clear because
---`Actions.end_activation` is only ever called by the UI driver in phases.lua —
---never from inside a resolver — so a frame that is still open when an
---activation ends is stranded by definition.
---
---Deliberately NOT silent. A non-zero return means an engine bug upstream, and
---this chat line is the only breadcrumb that will ever exist for it.
---@param reason string|nil Boundary name, for the warning
---@return number cleared Frames dropped; 0 on the normal path
function ResolutionStack.clear_stranded(reason)
    local n = #ResolutionStack._stack
    if n == 0 then
        return 0
    end
    local kinds = {}
    for _, entry in ipairs(ResolutionStack._stack) do
        table.insert(kinds, tostring(entry.type) .. ":" .. tostring(entry.source_id))
    end
    ResolutionStack._stack = {}
    printToAll(
        "[Engine] cleared "
            .. n
            .. " stranded resolution frame(s) at "
            .. tostring(reason or "boundary")
            .. " -- "
            .. table.concat(kinds, ", "),
        "Orange"
    )
    return n
end
