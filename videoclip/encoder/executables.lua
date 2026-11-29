--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html
]]

local mp = require('mp')
local utils = require('mp.utils')

local this = {}

local function is_windows()
    local platform = mp.get_property("platform")
    if platform then
        return platform == "windows"
    end
    return package.config:sub(1, 1) == '\\'
end

local function is_file(path)
    local info = utils.file_info(path)
    return info ~= nil and info.is_file == true
end

local function unix_alt_dirs()
    --- Return common executable directories that GUI-launched mpv may not have on PATH.
    local dirs = { '/opt/homebrew/bin', '/usr/local/bin' }
    local home = os.getenv("HOME")
    if home then
        table.insert(dirs, utils.join_path(home, '.local/bin'))
    end
    return dirs
end

local function windows_path_dirs()
    --- Return the PATH directories in order. Relative entries are skipped: they resolve against
    --- the current folder, which is exactly what an absolute lookup is meant to avoid.
    local dirs = {}
    for dir in (os.getenv("PATH") or ""):gmatch('[^;]+') do
        dir = dir:gsub('^"(.*)"$', '%1')
        if dir:match('^%a:[/\\]') or dir:match('^\\\\') then
            table.insert(dirs, dir)
        end
    end
    return dirs
end

--- Find an executable and return its absolute path, or name unchanged to let the OS search.
--- On Windows the search covers PATH only, so a copy in the current folder is never chosen.
--- Examples:
---    find_exec("ffmpeg") → "/usr/local/bin/ffmpeg"
---    find_exec("ffmpeg") → "C:\Tools\ffmpeg\bin\ffmpeg.exe"
---    find_exec("ffmpeg") → "ffmpeg"
function this.find_exec(name)
    if is_windows() then
        local exe = name:lower():match('%.exe$') and name or name .. '.exe'
        for _, dir in ipairs(windows_path_dirs()) do
            local path = utils.join_path(dir, exe)
            if is_file(path) then
                return path
            end
        end
        return name
    end
    for _, dir in ipairs(unix_alt_dirs()) do
        local path = utils.join_path(dir, name)
        if is_file(path) then
            return path
        end
    end
    return name
end

-- On Windows a bare "mpv" resolves to the running mpv.exe first, because process creation
-- searches the parent's own folder before anything else. A PATH lookup could pick another copy.
this.mpv = is_windows() and "mpv" or this.find_exec("mpv")
this.mpvnet = this.find_exec("mpvnet")
this.ffmpeg = this.find_exec("ffmpeg")

return this
