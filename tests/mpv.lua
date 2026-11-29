-- Runs the standalone suites with mpv's built-in Lua when no lua/luajit is installed.
-- From the repository root: mpv --no-config --idle=once --script=tests/mpv.lua
-- Pick suites with VIDEOCLIP_TESTS="tests/run.lua tests/hardware_encoding.lua".
local mp = require('mp')
local suites = os.getenv('VIDEOCLIP_TESTS') or 'tests/run.lua tests/hardware_encoding.lua'
package.path = './?.lua;' .. package.path

-- Each suite installs its own stubs and loads the plugin modules fresh, as it does under
-- standalone Lua in CI, so module state from one suite never leaks into the next.
local pristine = {}
for name, module in pairs(package.loaded) do
    pristine[name] = module
end
local function reset_modules()
    for name in pairs(package.loaded) do
        if pristine[name] == nil then package.loaded[name] = nil end
    end
    for name, module in pairs(pristine) do
        package.loaded[name] = module
    end
end

local failed = false
for suite in suites:gmatch('%S+') do
    reset_modules()
    local ok, err = pcall(dofile, suite)
    io.stdout:write((ok and 'PASS ' or 'FAIL ') .. suite .. (ok and '' or ': ' .. tostring(err)) .. '\n')
    failed = failed or not ok
end
reset_modules()
io.stdout:flush()
mp.commandv('quit', failed and 1 or 0)
