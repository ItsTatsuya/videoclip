--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html

OS-related constants and functions.
]]

local h = require('helpers')
local mp = require('mp')
local utils = require('mp.utils')
local this = {}

local function get_fallback_video_dir()
    return utils.join_path(
            h.query_user_home_dir(),
            (this.platform == this.Platform.macos and "Movies" or "Videos")
    )
end

local function get_fallback_music_dir()
    return utils.join_path(h.query_user_home_dir(), "Music")
end

this.Platform = {
    gnu_linux = "gnu_linux",
    macos = "macos",
    windows = "windows",
}
this.platform = (
        h.is_win() and this.Platform.windows
                or h.is_mac() and this.Platform.macos
                or this.Platform.gnu_linux
)
this.default_video_folder = (function()
    if this.platform == this.Platform.gnu_linux then
        return h.query_xdg_user_dir("VIDEOS") or get_fallback_video_dir()
    else
        return get_fallback_video_dir()
    end
end)()
this.default_audio_folder = (function()
    if this.platform == this.Platform.gnu_linux then
        return h.query_xdg_user_dir("MUSIC") or get_fallback_music_dir()
    else
        return get_fallback_music_dir()
    end
end)()

-- Windows tools are launched by absolute path so a same-named file in the current folder is never run.
if this.platform == this.Platform.windows then
    this.curl_exe = h.windows_system_tool("System32\\curl.exe", "curl.exe")
    this.open_utility = h.windows_system_tool("explorer.exe", "explorer.exe")
else
    this.curl_exe = 'curl'
    this.open_utility = this.platform == this.Platform.macos and 'open' or 'xdg-open'
end

this.open = function(file_or_url)
    return mp.commandv('run', this.open_utility, file_or_url)
end

--- Return true when text is a single http(s) URL and nothing else.
this.is_web_url = function(text)
    return type(text) == 'string' and text:match('^https?://[^%s]+$') ~= nil
end

local function copy_via_mpv(text)
    local ok, result = pcall(mp.set_property, "clipboard/text", text)
    return ok and result == true
end

this.clipboard = (function()
    local self = {}
    if this.platform == this.Platform.windows then
        self.clip_exe = h.powershell_exe()
        -- mpv's stdin_data does not reach PowerShell on Windows, so the text goes through the environment.
        -- It is never interpolated into the command string.
        self.copy = function(text)
            local env = utils.get_env_list()
            table.insert(env, "VIDEOCLIP_CLIP=" .. text)
            return mp.command_native({
                name = "subprocess",
                playback_only = false,
                capture_stdout = true,
                capture_stderr = true,
                env = env,
                args = {
                    self.clip_exe,
                    '-NoProfile',
                    '-NonInteractive',
                    '-Command',
                    'Set-Clipboard -Value $env:VIDEOCLIP_CLIP',
                },
            })
        end
    else
        if this.platform == this.Platform.macos then
            self.clip_exe = "pbcopy"
            self.copy = function(text)
                return h.subprocess({ "pbcopy" }, text)
            end
        elseif h.is_wayland() then
            self.clip_exe = "wl-copy"
            self.copy = function(text)
                return h.subprocess({ "wl-copy" }, text)
            end
        else
            self.clip_exe = "xclip"
            self.copy = function(text)
                return h.subprocess({ "xclip", "-i", "-selection", "clipboard" }, text)
            end
        end
    end
    return self
end)()

--- Copy an upload URL to the clipboard, or open it in the browser if copying fails.
--- Anything that is not a single web URL (an error page, an empty body) is reported, never copied.
this.copy_or_open_url = function(url)
    if not this.is_web_url(url) then
        h.notify_error("Upload did not return a URL. See the console for the response.", "error", 4)
        mp.msg.error("Upload response: " .. tostring(url))
        return { status = 1 }
    end

    if copy_via_mpv(url) then
        h.notify("Done! Copied URL to clipboard.", "info", 2)
        return { status = 0 }
    end

    local cb = this.clipboard.copy(url)
    if not cb or cb.status ~= 0 then
        local msg = string.format(
                "Failed to copy URL to clipboard, opening it in the browser instead. Make sure %s is installed.",
                this.clipboard.clip_exe
        )
        h.notify_error(msg, "warn", 4)
        this.open(url)
        return cb or { status = 1 }
    end

    h.notify("Done! Copied URL to clipboard.", "info", 2)
    return cb
end

return this
