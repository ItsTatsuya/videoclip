--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html

Encoder facade that routes clip creation to mpv or ffmpeg backends.
]]

local mp = require('mp')
local utils = require('mp.utils')
local h = require('helpers')
local mpv_encoder = require('encoder.mpv')
local ffmpeg_encoder = require('encoder.ffmpeg')
-- Test fixtures load on first use, so normal playback never loads test code.
local fixtures = setmetatable({}, { __index = function(_, key) return require('test_fixtures')[key] end })

--- Expand a filename template by substituting the available tags.
--- Available tags: %n = filename, %t = title, %s = start, %e = end, %d = duration,
---                 %Y = year, %M = month, %D = day, %H = hours (24), %I = hours (12),
---                 %P = am/pm, %N = minutes, %S = seconds.
--- Examples:
---    expand_filename_template('%n_%s-%e', 'video', 'video', {start=0, ['end']=1}, os.date('*t'))
local MAX_FILENAME_BYTES = 200

local function expand_filename_template(template, filename, title, timings, date)
    local twelve = h.twelve_hour(date.hour)
    -- Only the filename and title are shortened, so a long name never cuts off the timestamps.
    local _, name_tags = template:gsub('%%[nt]', '')
    if name_tags > 0 then
        local fixed = #template:gsub('%%[nt]', ''):gsub('%%.', '00h00m00s000ms')
        local budget = math.max(8, math.floor((MAX_FILENAME_BYTES - fixed) / name_tags))
        filename = h.truncate_utf8_bytes(filename, budget)
        title = h.truncate_utf8_bytes(title, budget)
    end
    -- Expand tags in one pass so tag-like text inside substituted values stays literal.
    local substitutions = {
        n = filename,
        t = title,
        s = h.human_readable_time(timings['start']),
        e = h.human_readable_time(timings['end']),
        d = h.human_readable_time(timings['end'] - timings['start']),
        Y = tostring(date.year),
        M = h.two_digit(date.month),
        D = h.two_digit(date.day),
        H = h.two_digit(date.hour),
        I = h.two_digit(twelve.hour),
        P = tostring(twelve.sign),
        N = h.two_digit(date.min),
        S = h.two_digit(date.sec),
    }
    return (template:gsub("%%(.)", substitutions))
end

local function clip_result_failed(ret)
    --- Return true when the encoder process did not produce a successful result.
    return ret == nil or ret.status ~= 0 or string.match(ret.stdout or "", "could not open") ~= nil
end

-- Messages FFmpeg and mpv print when a codec is missing or its device can't start.
local ENCODER_INIT_ERRORS = {
    "error while opening encoder",
    "could not open encoder",
    "could not initialize encoder",
    "encoder not found",
    "unknown encoder",
}

local function encoder_init_failed(ret)
    --- Return true when a failed run reports that the video encoder itself could not start.
    if ret == nil then
        return false
    end
    local output = string.lower((ret.stdout or "") .. "\n" .. (ret.stderr or ""))
    for _, message in ipairs(ENCODER_INIT_ERRORS) do
        if output:find(message, 1, true) then
            return true
        end
    end
    return false
end

local function handle_clip_result(output_file_path, on_complete, ret, err)
    --- Notify the user about encoder completion and run the success callback.
    if ret == nil then
        h.notify_error(string.format("Error: couldn't create clip %s.", output_file_path), "error", 5)
        mp.msg.error("Clip subprocess failed: " .. (err or "unknown error"))
        return
    end
    if clip_result_failed(ret) then
        local detail = h.first_line(ret.stderr or ret.stdout or "", 160)
        if detail ~= "" then
            mp.msg.error(ret.stderr or ret.stdout or "")
            h.notify_error(string.format("Couldn't create clip %s. %s", output_file_path, detail), "error", 6)
        else
            h.notify_error(string.format("Error: couldn't create clip %s.", output_file_path), "error", 5)
        end
    else
        h.notify(string.format("Clip saved to %s.", output_file_path), "info", 2)
        if on_complete then
            on_complete(output_file_path)
        end
    end
end

--- Create the encoder facade.
--- Routes clip creation to the mpv or ffmpeg backend based on the current config.
local function make_encoder()
    local this = {
        config = nil,
        timings = nil,
        mpv = nil,
        ffmpeg = nil,
        detected_encoders = {},
    }
    local pub = {}

    local function clean_filename(filename)
        --- Return a sanitized filename base according to the current config.
        filename = h.remove_extension(filename)
        if this.config.clean_filename then
            filename = h.remove_text_in_brackets(filename)
            filename = h.remove_special_characters(filename)
            -- remove_text_in_brackets might leave spaces at the start or the end, so trim those
            filename = h.strip(filename)
        end
        return filename
    end

    local function construct_output_filename_noext()
        --- Construct the configured output filename without extension.
        local filename = mp.get_property("filename") -- filename without path
        local title = mp.get_property("media-title") -- if the video doesn't have a title, it will fallback to filename
        local date = os.date("*t") -- get current date and time as table

        -- Apply the same operation when the video doesn't have a title
        -- thus it will be the same as filename
        if title == filename then
            filename = clean_filename(filename)
            title = filename
        else
            filename = clean_filename(filename)
            title = h.clean_forbidden_characters(title)
        end

        return h.sanitize_filename(expand_filename_template(this.config.filename_template, filename, title, this.timings, date))
    end

    local function uses_ffmpeg()
        --- Return true when the current config requires the ffmpeg backend.
        return this.config.use_ffmpeg or this.config.copy_streams
    end

    local function mk_output_path(backend, clip_type)
        --- Build a free output path for the given clip type.
        local clip_filename_noext = construct_output_filename_noext()
        if clip_type == 'video' then
            return h.unique_path(backend.mk_out_path_video(clip_filename_noext))
        end
        return h.unique_path(backend.mk_out_path_audio(clip_filename_noext))
    end

    ------------------------------------------------------------
    --- Public

    function pub.active_backend()
        --- Return the backend selected for the current config.
        if uses_ffmpeg() then
            return this.ffmpeg
        end
        return this.mpv
    end

    function pub.is_busy()
        return this.busy == true
    end

    function pub.elapsed()
        --- Return the whole seconds spent on the current encode, or nil when idle.
        if not this.busy or not this.encode_started_at then
            return nil
        end
        return os.time() - this.encode_started_at
    end

    function pub.on_busy_change(callback)
        --- Register a function called with true/false whenever an encode starts or ends.
        this.on_busy_change = callback
    end

    local function set_busy(busy)
        this.busy = busy
        if this.on_busy_change then
            this.on_busy_change(busy)
        end
    end

    local function stop_progress()
        if this.progress_timer then
            this.progress_timer:kill()
            this.progress_timer = nil
        end
        set_busy(false)
    end

    local function start_progress(output_file_path)
        this.encode_started_at = os.time()
        if this.progress_timer then
            this.progress_timer:kill()
        end
        set_busy(true)
        local _, output_name = utils.split_path(output_file_path)
        local function tick()
            local elapsed = os.time() - this.encode_started_at
            h.notify(string.format("Encoding %s  ·  %ds", output_name, elapsed), "info", 2)
        end
        tick()
        this.progress_timer = mp.add_periodic_timer(1, tick)
    end

    function pub.create_clip(clip_type, on_complete)
        --- Create a clip of the requested type using the selected backend.
        if clip_type == nil then
            return
        end

        if this.busy then
            h.notify_error("Already encoding.", "warn", 2)
            return
        end

        if not mp.get_property("path") then
            h.notify_error("No file is loaded.", "warn", 2)
            return
        end

        if not this.timings or not this.timings:validate() then
            h.notify_error("Wrong timings. Aborting.", "warn", 2)
            return
        end

        if clip_type == 'audio' and mp.get_property_native("mute") then
            h.notify_error("Audio is muted. Unmute or create a video clip.", "warn", 3)
            return
        end

        if uses_ffmpeg() and not pub.is_alive("ffmpeg") then
            h.notify_error("Error: ffmpeg is not found in the PATH.", "error", 5)
            return
        end

        if this.config.copy_streams and clip_type == 'video' and mp.get_property_native("sub-visibility") then
            h.notify("Stream copy cannot burn in subtitles. Subs will be omitted.", "warn", 3)
        end

        if this.config.use_ffmpeg and not this.config.copy_streams and clip_type == 'video' then
            local visible_subs = (mp.get_property_native('sub-visibility') and mp.get_property('sid', 'no') ~= 'no')
                    or (mp.get_property_native('secondary-sub-visibility') and mp.get_property('secondary-sid', 'no') ~= 'no')
            if visible_subs or this.config.hdr_to_sdr then
                h.notify_error('FFmpeg cannot burn subtitles or convert HDR here. Use the mpv backend or disable those options.', 'warn', 5)
                return
            end
        end

        local backend = pub.active_backend()
        local output_file_path = mk_output_path(backend, clip_type)
        local args
        if clip_type == 'video' then
            args = backend.mkargs_video(output_file_path)
        else
            args = backend.mkargs_audio(output_file_path)
        end

        -- Snapshot all retry arguments before playback or preferences can change.
        local attempts = { { args = args, encoder = this.config.video_encoder } }
        local selected_encoder = this.config.video_encoder
        if clip_type == 'video' and this.config.video_format == 'mp4'
                and selected_encoder ~= 'cpu' and not this.config.copy_streams then
            local cfg_mgr = require('config.config')
            local candidates = { 'cpu' }
            if selected_encoder == 'gpu' then
                candidates = {}
                local detected = this.detected_encoders[backend.name]
                if detected then table.insert(candidates, detected) end
                for _, vendor in ipairs({ 'nvenc', 'amf', 'qsv' }) do
                    if vendor ~= detected then table.insert(candidates, vendor) end
                end
                table.insert(candidates, 'cpu')
                attempts = {}
            end
            local ok, err = pcall(function()
                for _, candidate in ipairs(candidates) do
                    this.config.video_encoder = candidate
                    cfg_mgr.set_encoding_settings(this.config)
                    table.insert(attempts, { args = backend.mkargs_video(output_file_path), encoder = candidate })
                end
            end)
            this.config.video_encoder = selected_encoder
            cfg_mgr.set_encoding_settings(this.config)
            if not ok then error(err) end
        end

        local output_dir_path = utils.split_path(output_file_path)
        if not h.ensure_dir(output_dir_path) then
            h.notify_error(string.format("Error: could not create folder %s.", output_dir_path), "error", 5)
            return
        end

        local function run_with_args(index)
            local attempt = attempts[index]
            mp.msg.info("Executing: " .. table.concat(h.quote_if_necessary(attempt.args), " "))
            local process_result = function(_, ret, err)
                if clip_result_failed(ret) and attempts[index + 1] and encoder_init_failed(ret) then
                    if selected_encoder == 'gpu' then this.detected_encoders[backend.name] = nil end
                    local next_encoder = attempts[index + 1].encoder
                    h.notify(next_encoder == 'cpu' and "GPU encoding unavailable, retrying with CPU…"
                            or "Detecting available GPU encoder…", "warn", 3)
                    run_with_args(index + 1)
                    return
                end
                if not clip_result_failed(ret) and selected_encoder == 'gpu'
                        and clip_type == 'video' and not this.config.copy_streams
                        and attempt.encoder ~= 'cpu' then
                    this.detected_encoders[backend.name] = attempt.encoder
                    mp.msg.info("Detected GPU encoder: " .. attempt.encoder)
                end
                stop_progress()
                handle_clip_result(output_file_path, on_complete, ret, err)
            end
            h.subprocess_async(attempt.args, process_result)
        end

        start_progress(output_file_path)
        run_with_args(1)
        return true
    end

    function pub.is_alive(encoder_name)
        --- Return true when the named encoder ("mpv" or "ffmpeg") can be executed.
        if encoder_name == "mpv" then
            return this.mpv ~= nil and this.mpv.is_alive()
        elseif encoder_name == "ffmpeg" then
            return this.ffmpeg ~= nil and this.ffmpeg.is_alive()
        end
        error("unknown encoder name: " .. tostring(encoder_name))
    end

    function pub.init(config, timings_mgr, opts)
        --- Initialize encoder backends with shared config and timings state.
        --- Pass { check_alive = false } to skip executable availability checks.
        opts = opts or {}
        this.config = config
        this.timings = timings_mgr
        this.mpv = mpv_encoder.new(config, timings_mgr)
        this.ffmpeg = ffmpeg_encoder.new(config, timings_mgr)
        if opts.check_alive ~= false then
            this.mpv.set_alive()
            this.ffmpeg.set_alive()
        end
        return pub
    end

    return pub
end

local function run_tests()
    --- Run tests for filename template expansion and backend routing.
    local fixed_date = { year = 2024, month = 3, day = 5, hour = 14, min = 7, sec = 9 }
    local timings = { ['start'] = 1.5, ['end'] = 4.25 }

    h.assert_equals(expand_filename_template('%n_%s-%e', 'video', 'video', timings, fixed_date), 'video_00m01s500ms-00m04s250ms')
    h.assert_equals(expand_filename_template('%d', 'video', 'video', timings, fixed_date), '00m02s750ms')
    h.assert_equals(expand_filename_template('%Y-%M-%D_%H-%I-%P-%N-%S', 'v', 't', timings, fixed_date), '2024-03-05_14-02-pm-07-09')
    h.assert_equals(expand_filename_template('clip_%t', 'file', 'My Title', timings, fixed_date), 'clip_My Title')
    h.assert_equals(expand_filename_template('%n_%t', '50% off', '100% Complete', timings, fixed_date), '50% off_100% Complete')
    h.assert_equals(expand_filename_template('%n', '100%d clip', 'title', timings, fixed_date), '100%d clip')
    h.assert_equals(expand_filename_template('%t', 'file', '100%d title', timings, fixed_date), '100%d title')
    h.assert_equals(expand_filename_template('%x_%%', 'file', 'title', timings, fixed_date), '%x_%%')
    -- A very long name is shortened so the timestamps survive the 200-byte limit.
    local long_name = string.rep('a', 400)
    local expanded = expand_filename_template('%n_%s-%e', long_name, long_name, timings, fixed_date)
    assert(#expanded <= MAX_FILENAME_BYTES, #expanded)
    assert(expanded:sub(-24) == '_00m01s500ms-00m04s250ms', expanded:sub(-24))
    expanded = expand_filename_template('%n %t %s', long_name, long_name, timings, fixed_date)
    assert(#expanded <= MAX_FILENAME_BYTES and expanded:sub(-12) == ' 00m01s500ms', expanded)

    local test_encoder = make_encoder()

    -- Backend routing depends only on config flags, so executable checks are skipped.
    local no_alive_checks = { check_alive = false }

    test_encoder.init(fixtures.make_config({ use_ffmpeg = false, copy_streams = false }), fixtures.make_timings(), no_alive_checks)
    h.assert_equals(test_encoder.active_backend().name, mpv_encoder.name)

    test_encoder.init(fixtures.make_config({ use_ffmpeg = true, copy_streams = false }), fixtures.make_timings(), no_alive_checks)
    h.assert_equals(test_encoder.active_backend().name, ffmpeg_encoder.name)

    test_encoder.init(fixtures.make_config({ use_ffmpeg = false, copy_streams = true }), fixtures.make_timings(), no_alive_checks)
    h.assert_equals(test_encoder.active_backend().name, ffmpeg_encoder.name)

    h.assert_equals(clip_result_failed(nil), true)
    h.assert_equals(clip_result_failed({ status = 1, stdout = '', stderr = 'error' }), true)
    h.assert_equals(clip_result_failed({ status = 0, stdout = 'could not open file', stderr = '' }), true)
    h.assert_equals(clip_result_failed({ status = 0, stdout = '', stderr = '' }), false)

    h.assert_equals(encoder_init_failed(nil), false)
    h.assert_equals(encoder_init_failed({ status = 171, stdout = '', stderr =
        '[enc:h264_amf @ 0] Error while opening encoder - maybe incorrect parameters' }), true)
    h.assert_equals(encoder_init_failed({ status = 2, stdout = '[vo/lavc] Could not initialize encoder.', stderr = '' }), true)
    h.assert_equals(encoder_init_failed({ status = 1, stdout = '', stderr = 'Error opening output files: Encoder not found' }), true)
    h.assert_equals(encoder_init_failed({ status = 1, stdout = '', stderr =
        'Error opening output Z:/x.mp4: No such file or directory' }), false)
    h.assert_equals(encoder_init_failed({ status = 1, stdout = '', stderr = 'No space left on device' }), false)
end

return {
    new = make_encoder,
    run_tests = run_tests,
}
