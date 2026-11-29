--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html

Videoclip - mp4/webm clips creator for mpv.
]]

local mp = require('mp')
local ui = require('ui')
local p = require('platform')
local h = require('helpers')
local make_encoder = require('encoder.encoder')
local Timings = require('timings_mgr')
local cfg_mgr = require("config.config")

------------------------------------------------------------
-- System-dependent variables

-- Options can be changed in the config file.
-- Config path: ~/.config/mpv/script-opts/videoclip.conf
local config = cfg_mgr.read_config_file()
local encoder = make_encoder.new()
local main_menu
local pref_menu
local active_menu

local MB = 1024 * 1024
local UPLOAD_HOSTS = {
    catbox = { name = 'catbox.moe', label = 'Catbox', max_bytes = 200 * MB, limit = '200 MB',
               endpoint = 'https://catbox.moe/user/api.php' },
    litterbox = { name = 'litterbox.catbox.moe', label = 'Litterbox', max_bytes = 1024 * MB, limit = '1 GB',
                  endpoint = 'https://litterbox.catbox.moe/resources/internals/api.php' },
}
local utils = require('mp.utils')

------------------------------------------------------------
-- Utility functions

local function force_resolution(width, height, clip_fn, ...)
    if config.copy_streams then
        h.notify_error('Switch to re-encode mode with k to resize a clip.', 'warn', 3)
        return
    end
    local cached_prefs = {
        video_width = config.video_width,
        video_height = config.video_height,
    }
    config.video_width = width
    config.video_height = height
    local ok, err = pcall(clip_fn, ...)
    config.video_width = cached_prefs.video_width
    config.video_height = cached_prefs.video_height
    if not ok then error(err) end
end

local function upload_host()
    return config.litterbox and UPLOAD_HOSTS.litterbox or UPLOAD_HOSTS.catbox
end

--- Return the curl arguments for a catbox or litterbox upload.
local function catbox_upload_args(outfile)
    local host = upload_host()
    -- -f makes HTTP errors fail with exit code 22 instead of passing an error page off as the URL.
    local args = { p.curl_exe, '-sS', '-f', '-F', 'reqtype=fileupload' }
    if config.litterbox then
        table.insert(args, '-F')
        table.insert(args, 'time=' .. config.litterbox_expire)
    end
    table.insert(args, '-F')
    table.insert(args, h.curl_form_file('fileToUpload', outfile))
    table.insert(args, host.endpoint)
    return args
end

local function upload_to_catbox(outfile)
    local host = upload_host()
    local info = utils.file_info(outfile)
    if info and info.size and info.size > host.max_bytes then
        h.notify_error(string.format("Error: the file is larger than %s's %s limit.", host.name, host.limit), "error", 4)
        return
    end

    h.notify("Uploading to " .. host.name .. "…", "info", 9999)

    h.subprocess_async(catbox_upload_args(outfile), function(_, r, _)
        if not r or r.status < 0 or r.status > 99 then
            h.notify_error("Error: Failed to upload. Make sure cURL is installed and in your PATH.", "error", 3)
            return
        elseif r.status ~= 0 then
            mp.msg.error("curl: " .. h.strip(r.stderr or ""))
            h.notify_error(string.format("Error: Failed to upload to %s (curl exit code %d).", host.name, r.status), "error", 4)
            return
        end

        local url = h.strip(r.stdout or "")
        mp.msg.info("Upload response: " .. url)
        p.copy_or_open_url(url)
    end)
end

local function upload_to_custom(outfile)
    h.notify("Uploading with custom_upload_command…", "info", 9999)

    local exec_args = h.build_upload_command(config.custom_upload_command, outfile)
    if #exec_args == 0 then
        h.notify_error("Error: custom_upload_command is empty.", "error", 2)
        return
    end

    h.subprocess_async(exec_args, function(_, r, _)
        if not r or r.status ~= 0 then
            h.notify_error("Error: Upload failed with exit code " .. tostring(r and r.status or "?"), "error", 2)
            mp.msg.error("Upload stderr: " .. ((r and r.stderr) or ""))
            return
        end

        local url = h.strip(r.stdout or "")
        mp.msg.info("Upload URL: " .. url)
        p.copy_or_open_url(url)
    end)
end

local function upload_video(outfile)
    if config.custom_upload_command ~= '' then
        upload_to_custom(outfile)
    else
        upload_to_catbox(outfile)
    end
end

local function clear_preview_loop()
    mp.set_property("ab-loop-a", "no")
    mp.set_property("ab-loop-b", "no")
end

local function preview_loop_active()
    local a = mp.get_property("ab-loop-a")
    return a ~= nil and a ~= "no"
end

------------------------------------------------------------
-- Menu interface

local Menu = {}
Menu.__index = Menu

function Menu:new(parent)
    local o = {
        parent = parent,
        overlay = parent and parent.overlay or mp.create_osd_overlay('ass-events'),
        keybindings = { },
        binding_prefix = parent and 'videoclip-pref-' or 'videoclip-main-',
    }
    return setmetatable(o, self)
end

function Menu:binding_name(key)
    return self.binding_prefix .. key
end

function Menu:draw(panel)
    local screen_w, screen_h
    if mp.get_osd_size then screen_w, screen_h = mp.get_osd_size() end
    local data, res_x, res_y = panel:render({
        font_size = config.font_size,
        align = config.osd_align,
        screen_w = screen_w,
        screen_h = screen_h,
    })
    self.overlay.res_x, self.overlay.res_y = res_x, res_y
    self.overlay.data = data
    self.overlay:update()
end

function Menu:open()
    if active_menu and active_menu ~= self then active_menu:close(true) end
    active_menu = self
    self.open_state = true
    for _, val in pairs(self.keybindings) do
        local binding = val
        mp.add_forced_key_binding(binding.key, self:binding_name(binding.key), function()
            if self.open_state and (not self.visible_keys or self.visible_keys[binding.key]) then binding.fn() end
        end)
    end
    if self.refresh and not self.refresh_timer then
        -- Only an open menu refreshes (playhead, encode progress); a closed one costs nothing.
        self.refresh_timer = mp.add_periodic_timer(0.25, function() self:refresh() end)
    end
    self:update()
end

function Menu:close(switching)
    self.open_state = false
    if self.refresh_timer then
        self.refresh_timer:kill()
        self.refresh_timer = nil
    end
    for _, val in pairs(self.keybindings) do
        mp.remove_key_binding(self:binding_name(val.key))
    end
    if active_menu == self then active_menu = nil end
    if self.parent and not switching then
        self.parent:open()
    else
        self.overlay:remove()
    end
end

------------------------------------------------------------
-- Main menu

main_menu = Menu:new()
main_menu.timings = Timings:new()

main_menu.keybindings = {
    { key = 's', fn = function()
        main_menu:set_time('start')
    end },
    { key = 'e', fn = function()
        main_menu:set_time('end')
    end },
    { key = 'S', fn = function()
        main_menu:set_time_sub('start')
    end },
    { key = 'E', fn = function()
        main_menu:set_time_sub('end')
    end },
    { key = '[', fn = function()
        main_menu:seek_to('start')
    end },
    { key = ']', fn = function()
        main_menu:seek_to('end')
    end },
    { key = 'l', fn = function()
        main_menu:toggle_preview()
    end },
    { key = 'r', fn = function()
        main_menu:reset_timings()
    end },
    { key = 'k', fn = function()
        config.copy_streams = not config.copy_streams
        main_menu:update()
    end },
    { key = 'c', fn = function()
        main_menu:create_clip('video')
    end },
    { key = 'C', fn = function()
        force_resolution(-2, 1080, main_menu.create_clip, main_menu, 'video')
    end },
    { key = 'a', fn = function()
        main_menu:create_clip('audio')
    end },
    { key = 'x', fn = function()
        main_menu:create_clip('video', upload_video)
    end },
    { key = 'X', fn = function()
        force_resolution(-2, 1080, main_menu.create_clip, main_menu, 'video', upload_video)
    end },
    { key = 'p', fn = function()
        pref_menu:open()
    end },
    { key = 'ESC', fn = function()
        main_menu:close()
    end },
}

function main_menu:set_time(property)
    self.timings[property] = math.max(0, mp.get_property_number('time-pos') or 0)
    if self.timings:normalize() then
        h.notify("Start/end swapped.", "info", 1)
    end
    self:update()
end

function main_menu:set_time_sub(property)
    local sub_delay = mp.get_property_native("sub-delay")
    local time_pos = mp.get_property_number(string.format("sub-%s", property))

    if time_pos == nil then
        h.notify_error("Warning: No subtitles visible.", "warn", 2)
        return
    end

    self.timings[property] = math.max(0, time_pos + (sub_delay or 0))
    if self.timings:normalize() then
        h.notify("Start/end swapped.", "info", 1)
    end
    self:update()
end

function main_menu:seek_to(property)
    local time_pos = self.timings[property]
    if type(time_pos) ~= 'number' or time_pos < 0 then
        h.notify_error("No " .. property .. " time set.", "warn", 1)
        return
    end
    mp.set_property_number("time-pos", time_pos)
end

function main_menu:toggle_preview()
    if not self.timings:validate() then
        h.notify_error("Set start and end first.", "warn", 2)
        return
    end
    local current_a = mp.get_property_number("ab-loop-a")
    if preview_loop_active() and current_a == self.timings['start'] then
        clear_preview_loop()
        h.notify("Preview loop cleared.", "info", 1)
    else
        mp.set_property_number("ab-loop-a", self.timings['start'])
        mp.set_property_number("ab-loop-b", self.timings['end'])
        mp.set_property_number("time-pos", self.timings['start'])
        mp.set_property_native("pause", false)
        h.notify("Looping selection.", "info", 1)
    end
    self:update()
end

function main_menu:reset_timings()
    self.timings:reset()
    clear_preview_loop()
    self:update()
end

main_menu.open = function()
    Menu.open(main_menu)
end

local function finite(seconds)
    return type(seconds) == 'number' and seconds == seconds and seconds ~= math.huge and seconds ~= -math.huge
end

local function menu_time(seconds)
    if not finite(seconds) or seconds < 0 then return '—' end
    local ms = math.floor(seconds * 1000 + 0.5)
    local hours = math.floor(ms / 3600000)
    if hours > 0 then
        return string.format('%d:%02d:%02d.%03d', hours, math.floor(ms / 60000) % 60, math.floor(ms / 1000) % 60, ms % 1000)
    end
    return string.format('%02d:%02d.%03d', math.floor(ms / 60000), math.floor(ms / 1000) % 60, ms % 1000)
end

local function resolution_label()
    if config.video_width == -2 and config.video_height == -2 then return 'Source size' end
    if config.video_width < 0 then return config.video_height .. 'p' end
    if config.video_height < 0 then return config.video_width .. ' wide' end
    return string.format('%s × %s', config.video_width, config.video_height)
end

local function video_format_label()
    return config.video_format == 'mp4' and 'MP4 (H.264)' or 'WebM (' .. config.video_format:upper() .. ')'
end

local function upload_label()
    if config.custom_upload_command ~= '' then return 'Custom command' end
    if config.litterbox then return 'Litterbox · ' .. config.litterbox_expire end
    return 'Catbox'
end

function main_menu:status_line(ready)
    --- One plain line under the title describing the range, or what to do next.
    local start, stop = self.timings['start'], self.timings['end']
    if encoder.is_busy() then
        return string.format('Encoding… %ds', encoder.elapsed() or 0), 'amber'
    elseif ready then
        return string.format('%s – %s   (%.3f s)', menu_time(start), menu_time(stop), self.timings:duration())
    elseif start < 0 then
        return 'Press s to set the start'
    elseif stop < 0 then
        return string.format('From %s · press e to set the end', menu_time(start))
    end
    return 'The end must be after the start', 'amber'
end

function main_menu:update()
    if not self.open_state then return end
    local ready = self.timings:validate()
    self.last_state = self:refresh_state()
    local panel = ui.panel()
    panel:title('Videoclip')
    panel:line(self:status_line(ready))
    panel:timeline(self.timings['start'], self.timings['end'],
            mp.get_property_number('time-pos'), mp.get_property_number('duration'))
    local backend = (config.use_ffmpeg or config.copy_streams) and 'ffmpeg' or 'mpv'
    if not encoder.is_alive(backend) then panel:line(backend .. ' is unavailable', 'red') end

    panel:separator()
    panel:row('s', 'Set start')
    panel:row('e', 'Set end')
    panel:row('S', 'Start from subtitle')
    panel:row('E', 'End from subtitle')
    panel:row('[', 'Go to start')
    panel:row(']', 'Go to end')
    panel:row('l', preview_loop_active() and 'Stop preview loop' or 'Preview loop')
    panel:row('r', 'Reset')

    panel:separator()
    panel:row('c', 'Save video', config.copy_streams and 'Original streams'
            or (config.video_format == 'mp4' and 'MP4' or 'WebM') .. ', ' .. resolution_label())
    panel:row('a', 'Save audio', config.copy_streams and 'Original codec' or config.audio_format:upper())
    panel:row('x', 'Upload', upload_label())
    if not config.copy_streams then
        panel:row('C', 'Save at 1080p')
        panel:row('X', 'Upload at 1080p')
    end
    panel:row('k', 'Mode', config.copy_streams and 'Stream copy' or 'Re-encode')

    panel:separator()
    panel:row('p', 'Preferences')
    panel:row('ESC', 'Close')
    self:draw(panel)
end

function main_menu:refresh_state()
    --- A summary of what the open menu shows that changes on its own.
    local pos = mp.get_property_number('time-pos')
    return string.format('%s|%s|%s', tostring(encoder.is_busy()), tostring(encoder.elapsed()),
            pos and string.format('%.1f', pos) or '')
end

function main_menu:refresh()
    if self.open_state and self:refresh_state() ~= self.last_state then
        self:update()
    end
end

function main_menu:create_clip(clip_type, on_complete_fn)
    if encoder.create_clip(clip_type, on_complete_fn) then self:close() end
end

------------------------------------------------------------
-- Preferences

pref_menu = Menu:new(main_menu)
pref_menu.page = 'Video'

pref_menu.keybindings = {
    { key = '1', fn = function() pref_menu.page = 'Video'; pref_menu:update() end },
    { key = '2', fn = function() pref_menu.page = 'Audio'; pref_menu:update() end },
    { key = '3', fn = function() pref_menu.page = 'Upload'; pref_menu:update() end },
    { key = 'f', fn = function()
        pref_menu:cycle_video_formats()
    end },
    { key = 'a', fn = function()
        pref_menu:cycle_audio_formats()
    end },
    { key = 'm', fn = function()
        pref_menu:toggle_mute_audio()
    end },
    { key = 'r', fn = function()
        pref_menu:cycle_resolutions()
    end },
    { key = 'b', fn = function()
        pref_menu:cycle_video_bitrates()
    end },
    { key = 'B', fn = function()
        pref_menu:cycle_audio_bitrates()
    end },
    { key = 'e', fn = function()
        pref_menu:toggle_embed_subtitles()
    end },
    { key = 'g', fn = function()
        pref_menu:toggle_use_ffmpeg()
    end },
    { key = 'C', fn = function()
        pref_menu:toggle_copy_streams()
    end },
    { key = 'N', fn = function()
        pref_menu:cycle_video_encoders()
    end },
    { key = 'P', fn = function()
        pref_menu:cycle_preset()
    end },
    { key = 'Q', fn = function()
        pref_menu:cycle_video_quality()
    end },
    { key = 'F', fn = function()
        pref_menu:cycle_fps()
    end },
    { key = 'h', fn = function()
        pref_menu:toggle_hdr()
    end },
    { key = 'x', fn = function()
        pref_menu:toggle_catbox()
    end },
    { key = 'z', fn = function()
        pref_menu:cycle_litterbox_expiration()
    end },
    { key = 's', fn = function()
        pref_menu:save()
    end },
    { key = 'ESC', fn = function()
        pref_menu:close()
    end },
    { key = 'q', fn = function()
        pref_menu:close()
    end },
}

pref_menu.resolutions = {
    { w = config.video_width, h = config.video_height, },
    { w = -2, h = -2, },
    { w = -2, h = 240, },
    { w = -2, h = 360, },
    { w = -2, h = 480, },
    { w = -2, h = 720, },
    { w = -2, h = 1080, },
    { w = -2, h = 1440, },
    { w = -2, h = 2160, },
    selected = 1,
}
pref_menu.audio_bitrates = {
    config.audio_bitrate,
    '32k',
    '64k',
    '128k',
    '192k',
    '256k',
    '384k',
    selected = 1,
}
pref_menu.video_bitrates = {
    config.video_bitrate,
    '500k',
    '1M',
    '2M',
    '4M',
    '8M',
    '16M',
    selected = 1,
}

pref_menu.vid_formats = { 'mp4', 'vp9', 'vp8', }
pref_menu.vid_encoders = { 'cpu', 'gpu' }
pref_menu.video_qualities = { 15, 18, 20, 23, 26, 28, 32, 35, selected = 1, }
pref_menu.aud_formats = { 'aac', 'opus', 'mp3', }
pref_menu.litterbox_expirations = { '1h', '12h', '24h', '72h', }
pref_menu.fps_values = { 'auto', '24', '25', '30', '50', '60', }
pref_menu.preset_list = {
    'ultrafast', 'superfast', 'veryfast', 'faster', 'fast',
    'medium', 'slow', 'slower', 'veryslow',
}

for i, quality in ipairs(pref_menu.video_qualities) do
    if config.video_quality == quality then
        pref_menu.video_qualities.selected = i
        break
    end
end

function pref_menu:cycle_resolutions()
    self.resolutions.selected = self.resolutions.selected + 1 > #self.resolutions and 1 or self.resolutions.selected + 1
    local res = self.resolutions[self.resolutions.selected]
    config.video_width = res.w
    config.video_height = res.h
    self:update()
end

--- Cycle through a list of bitrate presets and update the corresponding config value.
--- @param bitrates_key string key into self (e.g. 'audio_bitrates', 'video_bitrates')
--- @param config_key string key into config (e.g. 'audio_bitrate', 'video_bitrate')
function pref_menu:cycle_bitrates(bitrates_key, config_key)
    self[bitrates_key].selected = self[bitrates_key].selected + 1 > #self[bitrates_key] and 1 or self[bitrates_key].selected + 1
    config[config_key] = self[bitrates_key][self[bitrates_key].selected]
    self:update()
end

function pref_menu:cycle_audio_bitrates()
    self:cycle_bitrates('audio_bitrates', 'audio_bitrate')
end

function pref_menu:cycle_video_bitrates()
    self:cycle_bitrates('video_bitrates', 'video_bitrate')
end

function pref_menu:cycle_formats(config_type)
    local formats
    if config_type == 'video_format' then
        formats = pref_menu.vid_formats
    else
        formats = pref_menu.aud_formats
    end

    local selected = 1
    for i, format in ipairs(formats) do
        if config[config_type] == format then
            selected = i
            break
        end
    end
    config[config_type] = formats[selected + 1] or formats[1]
    cfg_mgr.set_encoding_settings(config)
    self:update()
end

function pref_menu:cycle_video_formats()
    pref_menu:cycle_formats('video_format')
end

function pref_menu:cycle_audio_formats()
    pref_menu:cycle_formats('audio_format')
end

function pref_menu:toggle_mute_audio()
    mp.commandv("cycle", "mute")
    self:update()
end

function pref_menu:toggle_embed_subtitles()
    local visible = mp.get_property('sub-visibility') == 'yes' or mp.get_property('secondary-sub-visibility') == 'yes'
    mp.set_property('sub-visibility', visible and 'no' or 'yes')
    mp.set_property('secondary-sub-visibility', visible and 'no' or 'yes')
    self:update()
end

function pref_menu:toggle_use_ffmpeg()
    config.use_ffmpeg = not config.use_ffmpeg
    self:update()
end

function pref_menu:toggle_copy_streams()
    config.copy_streams = not config.copy_streams
    self:update()
end

function pref_menu:cycle_video_encoders()
    if config.video_format ~= 'mp4' then
        h.notify_error("Hardware encoding is only available for mp4 (H.264).", "warn", 2)
        return
    end
    config.video_encoder = config.video_encoder == 'cpu' and 'gpu' or 'cpu'
    cfg_mgr.set_encoding_settings(config)
    self:update()
end

function pref_menu:cycle_preset()
    if config.video_format ~= 'mp4' or config.video_encoder == 'cpu' then
        config.preset = h.next_in_list(self.preset_list, config.preset)
    end
    self:update()
end

function pref_menu:cycle_video_quality()
    self.video_qualities.selected = self.video_qualities.selected + 1 > #self.video_qualities
            and 1 or self.video_qualities.selected + 1
    config.video_quality = self.video_qualities[self.video_qualities.selected]
    self:update()
end

function pref_menu:cycle_fps()
    config.video_fps = h.next_in_list(self.fps_values, tostring(config.video_fps))
    self:update()
end

function pref_menu:toggle_hdr()
    config.hdr_to_sdr = not config.hdr_to_sdr
    self:update()
end

function pref_menu:toggle_catbox()
    config['litterbox'] = not config['litterbox']
    self:update()
end

function pref_menu:cycle_litterbox_expiration()
    if not config['litterbox'] then
        return
    end
    local expirations = pref_menu.litterbox_expirations

    local selected = 1
    for i, expiration in ipairs(expirations) do
        if config['litterbox_expire'] == expiration then
            selected = i
            break
        end
    end
    config['litterbox_expire'] = expirations[selected + 1] or expirations[1]
    self:update()
end

local function on_off(value)
    return value and 'On' or 'Off'
end

local function short_path(path)
    return h.ellipsize_middle((path or ''):gsub('\\', '/'), 40)
end

function pref_menu:update()
    local panel = ui.panel()
    panel:title('Preferences')
    panel:tabs({
        { key = '1', label = 'Video' },
        { key = '2', label = 'Audio' },
        { key = '3', label = 'Upload' },
    }, self.page)

    local function toggle_row(key, label, value)
        panel:row(key, label, on_off(value))
    end

    if self.page ~= 'Upload' then
        panel:row('C', 'Mode', config.copy_streams and 'Stream copy' or 'Re-encode')
    end
    if self.page == 'Video' then
        if config.copy_streams then
            panel:hint('Original streams · keyframe cuts · no subtitle burning')
        else
            panel:row('g', 'Backend', config.use_ffmpeg and 'FFmpeg' or 'mpv')
            panel:heading('Video')
            panel:row('f', 'Format', video_format_label())
            panel:row('r', 'Resolution', resolution_label())
            panel:row('F', 'Frame rate', config.video_fps == 'auto' and 'Source' or tostring(config.video_fps))
            if config.video_format == 'mp4' then
                panel:row('N', 'Encoder', config.video_encoder == 'cpu' and 'CPU' or 'GPU (Auto)')
            end
            panel:row('Q', 'Quality', tostring(config.video_quality))
            panel:hint('Lower values keep more detail.')
            if config.video_format ~= 'mp4' or config.video_encoder == 'cpu' then
                panel:row('b', 'Bitrate', config.video_bitrate)
                if config.video_format == 'mp4' then panel:row('P', 'Preset', config.preset) end
            end
            toggle_row('h', 'HDR to SDR', config.hdr_to_sdr)

            panel:heading('Subtitles')
            local visible = mp.get_property('sub-visibility') == 'yes' or mp.get_property('secondary-sub-visibility') == 'yes'
            toggle_row('e', 'Burn in subtitles', visible)
            panel:hint('Also changes subtitles during playback.')
            if config.use_ffmpeg then panel:hint('Subtitles and HDR need the mpv backend (g).') end
        end
    elseif self.page == 'Audio' then
        panel:heading('Audio')
        local muted = mp.get_property('mute') == 'yes'
        toggle_row('m', 'Mute audio', muted)
        if muted then panel:hint('Unmute to save an audio clip.') end
        if not config.copy_streams then
            panel:row('a', 'Audio format', config.audio_format:upper())
            panel:row('B', 'Audio bitrate', config.audio_bitrate)
            panel:hint('Applies to audio clips and MP4 video.')
            if config.video_format ~= 'mp4' then panel:hint('WebM video always uses Opus.') end
        else
            panel:hint('Copy mode keeps the original audio codec.')
        end
    else
        panel:heading('Upload')
        if config.custom_upload_command ~= '' then
            panel:info('Destination', 'Custom command')
        else
            panel:row('x', 'Destination', upload_host().label)
            if config.litterbox then panel:row('z', 'Expires after', config.litterbox_expire) end
            panel:hint('Size limit: ' .. upload_host().limit)
        end
        panel:heading('Folders')
        panel:info('Video', short_path(config.video_folder_path))
        panel:info('Audio', short_path(config.audio_folder_path))
    end
    panel:separator()
    panel:row('s', 'Save')
    panel:row('ESC', 'Back')

    -- Only shortcuts shown on this page work, so hidden settings can't change by accident.
    self.visible_keys = panel.keys
    self.visible_keys.q = true
    self:draw(panel)
end

function pref_menu:save()
    local result, error = cfg_mgr.save_config_file(config)
    if h.is_empty(error) then
        h.notify(result, "info", 4)
    else
        h.notify(error, "error", 4)
    end
end

------------------------------------------------------------
-- Tests

local function run_tests()
    h.run_tests()
    cfg_mgr.run_tests()
    require('encoder.utils').run_tests()
    require('encoder.mpv').run_tests()
    require('encoder.ffmpeg').run_tests()
    make_encoder.run_tests()
end

local function pcall_tests()
    if os.getenv("VIDEOCLIP_TEST") == "TRUE" then
        mp.msg.warn("RUNNING TESTS")
        local success, err = pcall(run_tests)
        if success then
            mp.msg.warn("TESTS PASSED")
        else
            mp.msg.error("TESTS FAILED")
            mp.msg.error(err)
        end
        mp.commandv("quit")
    end
end

------------------------------------------------------------
-- Finally, set an 'entry point' in mpv

local main = (function()
    local main_executed = false
    return function()
        if main_executed then
            main_menu.timings:reset()
            return
        else
            main_executed = true
        end

        encoder.init(config, main_menu.timings)
        pcall_tests()
        mp.add_key_binding('c', 'videoclip-menu-open', main_menu.open)
        mp.msg.info("Press 'c' to open the videoclip menu.")
    end
end)()

local function message_set_time(property, value)
    if value ~= nil and value ~= "" then
        local n = tonumber(value)
        if not n or n ~= n or n == math.huge or n == -math.huge then
            h.notify_error("Invalid time: " .. tostring(value), "warn", 2)
            return
        end
        main_menu.timings[property] = math.max(0, n)
    else
        main_menu:set_time(property)
        return
    end
    if main_menu.timings:normalize() then
        h.notify("Start/end swapped.", "info", 1)
    end
    if main_menu.open_state then
        main_menu:update()
    end
end

mp.register_script_message("videoclip-menu-open", main_menu.open)
mp.register_script_message("videoclip-set-start", function(value)
    message_set_time('start', value)
end)
mp.register_script_message("videoclip-set-end", function(value)
    message_set_time('end', value)
end)
mp.register_script_message("videoclip-reset", function()
    main_menu:reset_timings()
end)
mp.register_script_message("videoclip-create-video", function()
    encoder.create_clip('video')
end)
mp.register_script_message("videoclip-create-audio", function()
    encoder.create_clip('audio')
end)
mp.register_script_message("videoclip-create-video-upload", function()
    encoder.create_clip('video', upload_video)
end)

mp.register_event("file-loaded", function()
    clear_preview_loop()
    main()
    if main_menu.open_state then
        main_menu:update()
    end
end)

-- Refresh an open menu as soon as an encode starts or finishes.
encoder.on_busy_change(function()
    if main_menu.open_state then main_menu:update() end
end)
