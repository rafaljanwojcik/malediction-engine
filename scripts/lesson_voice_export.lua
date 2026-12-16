-- S251: print the Lessons' narration lines (Lesson.voice_lines), one per
-- output line: key <TAB> chapter <TAB> step <TAB> beat <TAB> text (an empty
-- field for none). Loads the runner and every lesson chapter of
-- lua/_build_order.txt under spec/tts_mock.lua, with the plain Lua busted runs
-- on. Run from the repository root; scripts/lesson_voice_manifest.py runs it
-- and writes the JSON manifest.

-- luacheck: globals Lesson

package.path = "./?.lua;./lua/?.lua;" .. package.path
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.lesson")

local order = assert(io.open("lua/_build_order.txt", "r"), "run from the repository root")
for line in order:lines() do
    local mod = line:match("^%s*(lessons/[%w_]+)%.lua%s*$")
    if mod then
        require("lua." .. mod:gsub("/", "."))
    end
end
order:close()

local function field(v)
    if v == nil then
        return ""
    end
    return (tostring(v):gsub("[\t\r\n]", " "))
end

for _, r in ipairs(Lesson.voice_lines()) do
    io.write(field(r.key), "\t", field(r.chapter), "\t", field(r.step), "\t", field(r.beat), "\t", field(r.text), "\n")
end
