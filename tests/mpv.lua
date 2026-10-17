-- Runs the standalone suites with mpv's built-in Lua when no lua/luajit is installed.
-- From the repository root: mpv --no-config --idle=once --script=tests/mpv.lua
-- Pick suites with VIDEOCLIP_TESTS="tests/run.lua tests/hardware_encoding.lua".
local mp = require('mp')
local suites = os.getenv('VIDEOCLIP_TESTS') or 'tests/run.lua tests/hardware_encoding.lua'
package.path = './?.lua;' .. package.path

local failed = false
for suite in suites:gmatch('%S+') do
    local ok, err = pcall(dofile, suite)
    io.stdout:write((ok and 'PASS ' or 'FAIL ') .. suite .. (ok and '' or ': ' .. tostring(err)) .. '\n')
    failed = failed or not ok
end
io.stdout:flush()
mp.commandv('quit', failed and 1 or 0)
