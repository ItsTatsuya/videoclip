--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html

Read/save config file.
]]

local mp = require('mp')
local mpopt = require('mp.options')
local defaults = require("config.defaults")
local h = require('helpers')
local msg = require('mp.msg')
local utils = require('mp.utils')

local this = {}
local NAME = 'videoclip'

local allowed_presets = {
    ultrafast = true,
    superfast = true,
    veryfast = true,
    faster = true,
    fast = true,
    medium = true,
    slow = true,
    slower = true,
    veryslow = true,
}

local allowed_video_encoders = {
    cpu = true,
    gpu = true,
    nvenc = true,
    amf = true,
    qsv = true,
}

local allowed_nvenc_presets = {
    p1 = true, p2 = true, p3 = true, p4 = true, p5 = true, p6 = true, p7 = true,
}

local allowed_nvenc_tunes = {
    hq = true, ll = true, ull = true, lossless = true,
}

local allowed_audio_formats = {
    aac = true,
    opus = true,
    mp3 = true,
}

local allowed_video_formats = {
    mp4 = true,
    vp9 = true,
    vp8 = true,
}

-- Values litterbox accepts. Anything else would also reach curl -F, where @file attaches a local file.
local allowed_litterbox_expirations = {
    ['1h'] = true,
    ['12h'] = true,
    ['24h'] = true,
    ['72h'] = true,
}

local config_key_order = {
    'video_folder_path',
    'audio_folder_path',
    'video_quality',
    'preset',
    'video_encoder',
    'nvenc_preset',
    'nvenc_tune',
    'video_format',
    'video_bitrate',
    'video_width',
    'video_height',
    'video_fps',
    'hdr_to_sdr',
    'use_ffmpeg',
    'copy_streams',
    'audio_format',
    'audio_bitrate',
    'font_size',
    'osd_align',
    'osd_outline',
    'clean_filename',
    'litterbox',
    'litterbox_expire',
    'sub_font',
    'custom_upload_command',
    'filename_template',
}

local FALLBACK_VIDEO_FPS = 30

local function lua_to_mpv(config_value)
    --- Convert a Lua config value into its mpv config file representation.
    --- Examples:
    ---    true → "yes"
    ---    false → "no"
    ---    "32k" → "32k"
    if type(config_value) == 'boolean' then
        return config_value and 'yes' or 'no'
    else
        return config_value
    end
end

local function normalize_video_fps(video_fps)
    --- Return a safe video_fps value. "auto" keeps the input video's source FPS.
    --- Positive finite numeric values retain fractional frame rates.
    --- Examples:
    ---    "auto" → "auto"
    ---    "60" → 60
    ---    60 → 60
    ---    "60.5" → 60.5
    ---    "23.976" → 23.976
    ---    "abc" → 30 (fallback)
    ---    "0" → 30 (fallback)
    if video_fps == 'auto' then
        return video_fps
    end

    local numeric_video_fps = tonumber(video_fps)
    if h.is_empty(numeric_video_fps) then
        return FALLBACK_VIDEO_FPS
    end

    if numeric_video_fps ~= numeric_video_fps or numeric_video_fps == math.huge or numeric_video_fps < 1 then
        return FALLBACK_VIDEO_FPS
    end
    return numeric_video_fps
end

local function normalize_number(value, fallback, min, max, integer)
    --- Return value as a number within [min, max], or fallback when it is not a usable number.
    --- Examples:
    ---    normalize_number("23", 23, 0, 63, true) → 23
    ---    normalize_number("abc", 23, 0, 63, true) → 23
    ---    normalize_number("99", 23, 0, 63, true) → 23
    local number = tonumber(value)
    if number == nil or number ~= number or number < min or number > max then
        return fallback
    end
    if integer and number ~= math.floor(number) then
        return fallback
    end
    return number
end

local function normalize_dimension(value, fallback)
    --- A width or height is -2 or -1 (keep aspect ratio) or a positive whole number of pixels.
    local number = normalize_number(value, fallback, -2, 16384, true)
    if number == 0 then
        return fallback
    end
    return number
end

function this.read_config_file()
    --- Reads the config file and returns a new, validated copy of the config dict.
    local config = defaults.get_default()
    mpopt.read_options(config, NAME)
    if config.video_encoder == 'nvenc' or config.video_encoder == 'amf' or config.video_encoder == 'qsv' then
        config.video_encoder = 'gpu'
    end
    this.validate_config(config)
    msg.info("Read config file: " .. NAME .. ".conf")
    return config
end

function this.save_config_file(config)
    --- Write the config table to ~/.config/mpv/script-opts/videoclip.conf.
    --- Derived values (codecs and extensions) are not written.
    --- Returns a success message, or nil plus an error message on failure.
    local ignore_list = {
        video_extension = true,
        audio_extension = true,
        video_codec = true,
        audio_codec = true,
    }
    local config_dir = mp.command_native({ "expand-path", "~~/script-opts" })
    if not h.ensure_dir(config_dir) then
        return nil, string.format("Couldn't create %s.", config_dir)
    end
    local config_filepath = utils.join_path(config_dir, string.format('%s.conf', NAME))
    local lines = { string.format("# Written by %s on %s.\n", NAME, os.date()) }
    local written = {}
    for _, key in ipairs(config_key_order) do
        local value = config[key]
        if value ~= nil and ignore_list[key] == nil then
            table.insert(lines, string.format('%s=%s\n', key, lua_to_mpv(value)))
            written[key] = true
        end
    end
    local extra_keys = {}
    for key in pairs(config) do
        if ignore_list[key] == nil and not written[key] then
            table.insert(extra_keys, key)
        end
    end
    table.sort(extra_keys)
    for _, key in ipairs(extra_keys) do
        table.insert(lines, string.format('%s=%s\n', key, lua_to_mpv(config[key])))
    end

    -- Write a temporary file first, so a failed write never leaves a truncated config behind.
    local temporary = config_filepath .. '.tmp'
    local handle = io.open(temporary, 'w')
    if handle == nil then
        return nil, string.format("Couldn't open %s.", temporary)
    end
    local ok = handle:write(table.concat(lines))
    ok = handle:close() and ok
    if not ok then
        os.remove(temporary)
        return nil, string.format("Couldn't write %s.", temporary)
    end
    -- Windows cannot rename onto an existing file, so the old config is moved aside first.
    local backup = config_filepath .. '.bak'
    local had_config = utils.file_info(config_filepath) ~= nil
    if had_config then
        os.remove(backup)
        if not os.rename(config_filepath, backup) then
            os.remove(temporary)
            return nil, string.format("Couldn't replace %s.", config_filepath)
        end
    end
    if not os.rename(temporary, config_filepath) then
        if had_config then os.rename(backup, config_filepath) end
        os.remove(temporary)
        return nil, string.format("Couldn't replace %s.", config_filepath)
    end
    if had_config then os.remove(backup) end
    return "Settings saved.", nil
end

function this.set_encoding_settings(config)
    --- Derive codec and extension fields from the configured video and audio formats.
    --- Examples:
    ---    video_format="mp4" → video_codec="libx264", video_extension=".mp4"
    ---    video_format="vp9" → video_codec="libvpx-vp9", video_extension=".webm"
    ---    audio_format="aac" → audio_codec="aac", audio_extension=".m4a"
    ---    audio_format="opus" → audio_codec="libopus", audio_extension=".opus"
    ---    audio_format="mp3" → audio_codec="libmp3lame", audio_extension=".mp3"
    if config.video_format == 'mp4' then
        if config.video_encoder == 'nvenc' or config.video_encoder == 'gpu' then
            config.video_codec = 'h264_nvenc'
        elseif config.video_encoder == 'amf' then
            config.video_codec = 'h264_amf'
        elseif config.video_encoder == 'qsv' then
            config.video_codec = 'h264_qsv'
        else
            config.video_codec = 'libx264'
        end
        config.video_extension = '.mp4'
    elseif config.video_format == 'vp9' then
        config.video_codec = 'libvpx-vp9'
        config.video_extension = '.webm'
    else
        config.video_codec = 'libvpx'
        config.video_extension = '.webm'
    end

    if config.audio_format == 'aac' then
        config.audio_codec = 'aac'
        config.audio_extension = '.m4a'
    elseif config.audio_format == 'mp3' then
        config.audio_codec = 'libmp3lame'
        config.audio_extension = '.mp3'
    else
        config.audio_codec = 'libopus'
        config.audio_extension = '.opus'
    end
end

function this.validate_config(config)
    --- Normalize invalid config values in place, then derive encoding settings.
    --- Runs before encoder argument construction so encoders never see bad input.
    if not tostring(config.audio_bitrate):match('^%d+[kK]$') then
        config.audio_bitrate = (tonumber(config.audio_bitrate) or 32) .. 'k'
    end

    if not tostring(config.video_bitrate):match('^%d+[kKmM]$') then
        config.video_bitrate = '1M'
    end

    if not allowed_presets[config.preset] then
        config.preset = 'faster'
    end

    if not allowed_video_encoders[config.video_encoder] then
        config.video_encoder = 'cpu'
    end

    if not allowed_nvenc_presets[config.nvenc_preset] then
        config.nvenc_preset = 'p5'
    end

    if not allowed_nvenc_tunes[config.nvenc_tune] then
        config.nvenc_tune = 'hq'
    end

    if not allowed_audio_formats[config.audio_format] then
        config.audio_format = 'opus'
    end

    if not allowed_video_formats[config.video_format] then
        config.video_format = 'mp4'
    end

    if not allowed_litterbox_expirations[config.litterbox_expire] then
        config.litterbox_expire = '72h'
    end

    config.video_quality = normalize_number(config.video_quality, 23, 0, 63, true)
    config.video_width = normalize_dimension(config.video_width, -2)
    config.video_height = normalize_dimension(config.video_height, 480)
    config.font_size = normalize_number(config.font_size, 24, 4, 200, false)
    config.osd_align = normalize_number(config.osd_align, 7, 1, 9, true)
    config.osd_outline = normalize_number(config.osd_outline, 1.5, 0, 20, false)

    if config.video_encoder ~= 'cpu' and config.video_format ~= 'mp4' then
        config.video_encoder = 'cpu'
    end

    config.video_fps = normalize_video_fps(config.video_fps)

    this.set_encoding_settings(config)
end

local function test_video_fps(config_value, applied_value)
    --- Assert that validate_config normalizes config_value into applied_value.
    local test_config = defaults.get_default()
    test_config.video_fps = config_value
    this.validate_config(test_config)
    h.assert_equals(test_config.video_fps, applied_value)
end

local function test_config_field(field, config_value, applied_value)
    --- Assert that validate_config normalizes one config field into applied_value.
    local test_config = defaults.get_default()
    test_config[field] = config_value
    this.validate_config(test_config)
    h.assert_equals(test_config[field], applied_value)
end

local function test_encoding_settings(video_format, expected_video_codec, expected_video_extension)
    --- Assert codec/extension derivation for a video format and both audio formats.
    for audio_format, audio in pairs({ aac = { 'aac', '.m4a' }, opus = { 'libopus', '.opus' }, mp3 = { 'libmp3lame', '.mp3' } }) do
        local test_config = defaults.get_default()
        test_config.video_format = video_format
        test_config.audio_format = audio_format
        this.set_encoding_settings(test_config)
        h.assert_equals(test_config.video_codec, expected_video_codec)
        h.assert_equals(test_config.video_extension, expected_video_extension)
        h.assert_equals(test_config.audio_codec, audio[1])
        h.assert_equals(test_config.audio_extension, audio[2])
    end
end

function this.run_tests()
    --- Run tests for config validation.
    test_video_fps('60', 60)
    test_video_fps(60, 60)
    test_video_fps('auto', 'auto')
    -- Fractional values are preserved.
    test_video_fps('60.5', 60.5)
    test_video_fps('30.0', 30)
    test_video_fps('23.976', 23.976)
    -- Invalid values fall back to FALLBACK_VIDEO_FPS.
    for _, invalid_fps in ipairs({ '', 'abc', '0', '-1', '0.5' }) do
        test_video_fps(invalid_fps, FALLBACK_VIDEO_FPS)
    end
    test_video_fps(nil, FALLBACK_VIDEO_FPS)

    -- Audio bitrate normalization.
    test_config_field('audio_bitrate', '32', '32k')
    test_config_field('audio_bitrate', '64k', '64k')
    test_config_field('audio_bitrate', 32, '32k')
    test_config_field('audio_bitrate', 'junk', '32k')
    -- Video bitrate validation.
    test_config_field('video_bitrate', '1M', '1M')
    test_config_field('video_bitrate', '500k', '500k')
    test_config_field('video_bitrate', 'junk', '1M')
    -- Preset validation.
    test_config_field('preset', 'slow', 'slow')
    test_config_field('preset', 'insane', 'faster')
    -- Values that reach command lines are limited to known choices.
    test_config_field('litterbox_expire', '24h', '24h')
    test_config_field('litterbox_expire', '@/etc/passwd', '72h')
    test_config_field('video_format', 'vp9', 'vp9')
    test_config_field('video_format', 'mp5', 'mp4')
    test_config_field('video_quality', '18', 18)
    test_config_field('video_quality', '18.5', 23)
    test_config_field('video_quality', '9999', 23)
    test_config_field('video_quality', 'best', 23)
    test_config_field('video_width', '1280', 1280)
    test_config_field('video_width', '0', -2)
    test_config_field('video_width', 'wide', -2)
    test_config_field('video_height', '-1', -1)
    test_config_field('video_height', '-7', 480)
    test_config_field('osd_align', '5', 5)
    test_config_field('osd_align', '10', 7)
    test_config_field('font_size', 'big', 24)

    -- Codec/extension derivation for each supported format pair.
    test_encoding_settings('mp4', 'libx264', '.mp4')
    test_encoding_settings('vp9', 'libvpx-vp9', '.webm')
    test_encoding_settings('vp8', 'libvpx', '.webm')

    local nvenc_config = defaults.get_default()
    nvenc_config.video_format = 'mp4'
    nvenc_config.video_encoder = 'nvenc'
    this.set_encoding_settings(nvenc_config)
    h.assert_equals(nvenc_config.video_codec, 'h264_nvenc')
    h.assert_equals(nvenc_config.video_extension, '.mp4')
end

return this
