--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html

Encoder utilities shared between the mpv and ffmpeg backends.
]]

local mp = require('mp')
local h = require('helpers')
local utils = require('mp.utils')

local this = {}

-- Audio-only preferences must not select an unsupported codec for WebM video.
function this.video_audio_codec(config)
    return config.video_extension == '.webm' and 'libopus' or config.audio_codec
end

--- Trim timestamp down to milliseconds.
--- Examples:
---    1 → "1.000"
---    1.23456 → "1.235"
function this.toms(timestamp)
    return h.format_timestamp(timestamp)
end

--- Strip URL query and fragment suffixes from a source path.
--- Examples:
---    "file.txt?x=1" → "file.txt"
---    "file.txt#section" → "file.txt"
---    "file.txt?x=1#section" → "file.txt"
function this.strip_url_suffix(src_path)
    return (src_path or ''):gsub('[?#].*$', '')
end

--- Extract the file extension from a source path after stripping URL suffixes.
--- Returns default_ext if no extension can be determined.
--- Examples:
---    "file.txt?x=1" → ".txt"
---    "file.txt#section" → ".txt"
---    "file.txt?x=1#section" → ".txt"
function this.source_extension(src_path, default_ext)
    local cleaned = this.strip_url_suffix(src_path)
    local ext = cleaned:match('%.(%w+)$')
    if ext and #ext > 0 and #ext <= 5 then
        return "." .. string.lower(ext)
    end
    return "." .. default_ext
end

--- Return the ffmpeg stream index of the currently selected track of the given type.
--- Returns nil when the property is unavailable.
--- Examples:
---    current_track_ff_index("audio") → "1"
---    current_track_ff_index("video") → "0"
function this.current_track_ff_index(track_type)
    local value = mp.get_property_native(string.format("current-tracks/%s/ff-index", track_type))
    if h.is_empty(value) then
        return nil
    end
    return tostring(value)
end

--- Return the file of the selected track when it was loaded from a separate file
--- (e.g. --audio-file), or nil when the track lives in the main input.
function this.current_track_external_file(track_type)
    if mp.get_property_native(string.format("current-tracks/%s/external", track_type)) ~= true then
        return nil
    end
    local filename = mp.get_property_native(string.format("current-tracks/%s/external-filename", track_type))
    if h.is_empty(filename) then
        return nil
    end
    return filename
end

--- Build a `-map` argument for the selected track of the given type.
--- input_index is the ffmpeg input holding the track (0 for the main file).
--- Uses the fallback (e.g. "0:v:0") when the selected track is unknown.
--- Examples:
---    ffmpeg_stream_map("audio", "0:a:0?") → "0:1"   (when the audio ff-index is 1)
---    ffmpeg_stream_map("audio", "0:a:0?", 1) → "1:0" (external audio file, ff-index 0)
---    ffmpeg_stream_map("video", "0:v:0") → "0:v:0"  (when the video ff-index is unknown, fallback is returned)
function this.ffmpeg_stream_map(track_type, fallback, input_index)
    input_index = input_index or 0
    local ff_index = this.current_track_ff_index(track_type)
    if ff_index ~= nil then
        return string.format("%d:%s", input_index, ff_index)
    end
    if input_index ~= 0 then
        return string.format("%d:%s:0?", input_index, track_type:sub(1, 1))
    end
    return fallback
end

--- Map a codec name reported by mpv to a sensible audio container extension.
--- Examples:
---    "aac" → ".m4a"
---    "opus" → ".opus"
---    "unknown" → ".mka"
function this.audio_codec_to_extension(codec)
    codec = (codec or ''):lower()
    if codec == 'aac' then
        return '.m4a'
    elseif codec == 'opus' then
        return '.opus'
    elseif codec == 'mp3' then
        return '.mp3'
    elseif codec == 'vorbis' then
        return '.ogg'
    elseif codec == 'ac3' then
        return '.ac3'
    elseif codec == 'eac3' then
        return '.eac3'
    elseif codec == 'flac' then
        return '.flac'
    end
    return '.mka'
end

--- Convert a subprocess result to combined stdout and stderr text on success.
--- Returns an empty string when the command failed.
--- Examples:
---    { status = 0, stdout = "ok", stderr = "" } → "ok"
---    { status = 1, stdout = "", stderr = "err" } → ""
function this.result_to_str(result)
    if result and result.status == 0 then
        return (result.stdout or "") .. (result.stderr or "")
    end
    return ""
end

--- Return the ordered list of video filters shared by both backends.
--- The fps filter is omitted when video_fps == 'auto' (keep source FPS).
--- Each element is a bare ffmpeg/mpv filter expression (e.g. "scale=-2:480").
--- Examples:
---    video_filter_chain({ video_width = -2, video_height = 480, video_fps = 'auto' })
---      → { "scale=-2:480", "format=yuv420p" }
---    video_filter_chain({ video_width = -2, video_height = 480, video_fps = 60 })
---      → { "scale=-2:480", "fps=60", "format=yuv420p" }
function this.video_filter_chain(config)
    local filters = {}
    if not (config.video_width == -2 and config.video_height == -2) then
        table.insert(filters, table.concat { 'scale=', config.video_width, ':', config.video_height })
    end
    if config.video_fps ~= 'auto' then
        table.insert(filters, table.concat { 'fps=', config.video_fps })
    end
    local pixel_format = (config.video_codec == 'h264_qsv' or config.video_codec == 'h264_amf')
            and 'nv12' or 'yuv420p'
    table.insert(filters, 'format=' .. pixel_format)
    return filters
end

function this.mk_out_path(clip_filename_noext, output_folder_path, file_extension)
    --- Return the output path for a re-encoded audio/video clip.
    return utils.join_path(h.expand_path(output_folder_path), clip_filename_noext .. file_extension)
end

function this.run_tests()
    --- Run unit tests for encoder utility functions.
    h.assert_equals(this.toms(1), "1.000")
    h.assert_equals(this.toms(1.23456), "1.235")
    h.assert_equals(this.video_filter_chain({ video_width = -2, video_height = -2, video_fps = 'auto' }), { 'format=yuv420p' })
    h.assert_equals(this.video_filter_chain({ video_width = -2, video_height = 480, video_fps = 'auto' }), { 'scale=-2:480', 'format=yuv420p' })

    h.assert_equals(this.strip_url_suffix("file.txt?x=1"), "file.txt")
    h.assert_equals(this.strip_url_suffix("file.txt#section"), "file.txt")
    h.assert_equals(this.strip_url_suffix("file.txt?x=1#section"), "file.txt")

    h.assert_equals(this.source_extension("file.txt?x=1", "mkv"), ".txt")
    h.assert_equals(this.source_extension("file.txt#section", "mkv"), ".txt")
    h.assert_equals(this.source_extension("file.txt?x=1#section", "mkv"), ".txt")
    h.assert_equals(this.source_extension("file", "mkv"), ".mkv")

    local audio_index = this.current_track_ff_index("audio")
    local video_index = this.current_track_ff_index("video")

    if not h.is_empty(audio_index) then
        h.assert_equals(this.ffmpeg_stream_map("audio", "0:a:0?"), "0:" .. audio_index)
    end
    if not h.is_empty(video_index) then
        h.assert_equals(this.ffmpeg_stream_map("video", "0:v:0"), "0:" .. video_index)
    end

    h.assert_equals(this.audio_codec_to_extension("aac"), ".m4a")
    h.assert_equals(this.audio_codec_to_extension("opus"), ".opus")
    h.assert_equals(this.audio_codec_to_extension("mp3"), ".mp3")
    h.assert_equals(this.audio_codec_to_extension("vorbis"), ".ogg")
    h.assert_equals(this.audio_codec_to_extension("ac3"), ".ac3")
    h.assert_equals(this.audio_codec_to_extension("eac3"), ".eac3")
    h.assert_equals(this.audio_codec_to_extension("flac"), ".flac")
    h.assert_equals(this.audio_codec_to_extension("unknown"), ".mka")

    h.assert_equals(this.result_to_str({ status = 0, stdout = "ok", stderr = "" }), "ok")
    h.assert_equals(this.result_to_str({ status = 0, stdout = "", stderr = "err" }), "err")
    h.assert_equals(this.result_to_str({ status = 1, stdout = "bad", stderr = "err" }), "")
end

return this
