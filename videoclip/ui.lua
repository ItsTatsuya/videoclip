--[[
Copyright: Ajatt-Tools and contributors; https://github.com/Ajatt-Tools
License: GNU GPL, version 3 or later; http://www.gnu.org/licenses/gpl.html

Menu panel renderer.
Laid out like a desktop menu: the label on the left, the current value after it,
and the shortcut right-aligned in a muted column. Groups are split by separators.
Text is positioned with alignment anchors, so estimated glyph widths only affect the panel width.
]]

local this = {}

-- Colors are written as RRGGBB and converted to ASS's BGR order.
this.theme = {
    panel = '1c1c1c',
    separator = '3a3a3a',
    stripe = 'ffffff',
    text = 'eeeeee',
    value = 'ffffff',
    key = '8a8a8a',
    keycap = '2c2c2c',
    keycap_edge = '5a5a5a',
    keycap_text = 'e0e0e0',
    muted = '8a8a8a',
    amber = 'e8b45a',
    red = 'e8707a',
    track = '4a4a4a',
    selection = 'd8d8d8',
}

local function color(name)
    local rgb = this.theme[name] or name
    return string.format('&H%s%s%s&', rgb:sub(5, 6), rgb:sub(3, 4), rgb:sub(1, 2))
end

--- Escape text for ASS. See helpers.ass_escape; duplicated so the renderer has no dependencies.
local function esc(text)
    text = tostring(text or '')
    text = text:gsub('\\', '\\\239\187\191')
    text = text:gsub('{', '\\{')
    text = text:gsub('}', '\\}')
    text = text:gsub('\r?\n', ' ')
    return text
end
this.escape = esc

--- Estimate the rendered width of text in em units for a typical sans-serif UI font.
local NARROW = "[iljtfrI1!|.,:;'%[%]%(%) ]"
local function text_width(text)
    local width = 0
    for char in tostring(text or ''):gmatch('[%z\1-\127\194-\244][\128-\191]*') do
        if #char >= 3 then
            width = width + 1.0
        elseif #char == 2 then
            width = width + 0.6
        elseif char:match(NARROW) then
            width = width + 0.3
        elseif char:match('[mwMW@]') then
            width = width + 0.86
        elseif char:match('%u') then
            width = width + 0.66
        elseif char:match('%d') then
            width = width + 0.57
        else
            width = width + 0.52
        end
    end
    return width
end
this.text_width = text_width

------------------------------------------------------------
-- Drawing primitives (canvas pixels)

local function rect(w, h)
    return string.format('m 0 0 l %.2f 0 l %.2f %.2f l 0 %.2f', w, w, h, h)
end

local function rounded_rect(w, h, r)
    r = math.max(0, math.min(r, w / 2, h / 2))
    local k = r * 0.5523
    return string.format(
            'm %.2f 0 l %.2f 0 b %.2f 0 %.2f %.2f %.2f %.2f l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f '
                    .. 'l %.2f %.2f b %.2f %.2f %.2f %.2f %.2f %.2f l 0 %.2f b 0 %.2f %.2f 0 %.2f 0',
            r, w - r, w - r + k, w, r - k, w, r, w, h - r,
            w, h - r + k, w - r + k, h, w - r, h, r, h,
            r - k, h, 0, h - r + k, 0, h - r, r, r - k, r - k, r
    )
end

local function shape(events, x, y, path, fill, alpha, border)
    table.insert(events, string.format('{\\an7\\pos(%.2f,%.2f)\\bord%s\\shad0\\3c%s\\1c%s\\1a&H%s&\\p1}%s{\\p0}',
            x, y, border and border.size or 0, color(border and border.color or fill), color(fill), alpha or '00', path))
end

local function text(events, x, y, align, size, fill, content, bold)
    table.insert(events, string.format('{\\an%d\\pos(%.2f,%.2f)\\fs%.2f\\bord0\\shad0\\1c%s%s}%s',
            align, x, y, size, color(fill), bold and '\\b1' or '', content))
end

------------------------------------------------------------
-- Keycaps: each shortcut is drawn as a small key, the way keyboard shortcuts are usually shown.
-- A capital letter means Shift, drawn as an arrow inside the key so no special font glyph is needed.

local KEY_NAMES = { ESC = 'Esc', SPACE = 'Space', ENTER = 'Enter', TAB = 'Tab' }

local function key_face(key)
    if key:match('^%u$') then
        return true, key
    end
    return false, KEY_NAMES[key] or key
end

-- Keycap geometry in units of the font size.
local CAP_H, CAP_PAD, CAP_MIN, CAP_GAP, CAP_TEXT, SHIFT_W = 1.08, 0.36, 1.25, 0.24, 0.72, 0.6

local function cap_width(key)
    local shift, label = key_face(key)
    return math.max(CAP_MIN, text_width(label) * CAP_TEXT + CAP_PAD * 2 + (shift and SHIFT_W or 0))
end

local function caps_width(keys)
    local w = 0
    for i, key in ipairs(keys) do
        w = w + cap_width(key) + (i > 1 and CAP_GAP or 0)
    end
    return w
end

local function shift_arrow(u)
    return string.format('m %.2f 0 l %.2f %.2f l %.2f %.2f l %.2f %.2f l %.2f %.2f l %.2f %.2f l 0 %.2f',
            u * 0.5, u, u * 0.55, u * 0.72, u * 0.55, u * 0.72, u, u * 0.28, u, u * 0.28, u * 0.55, u * 0.55)
end

local function draw_caps(events, x, cy, s, keys)
    for _, key in ipairs(keys) do
        local w, h = cap_width(key) * s, CAP_H * s
        local shift, label = key_face(key)
        local top = cy - h / 2
        -- A slightly darker lower edge gives the key a little depth, like a physical keycap.
        shape(events, x, top + 0.08 * s, rounded_rect(w, h, 0.22 * s), 'keycap_edge')
        shape(events, x, top, rounded_rect(w, h, 0.22 * s), 'keycap', '00', { size = 1, color = 'keycap_edge' })
        if shift then
            local u = 0.46 * s
            local content_w = SHIFT_W * s + text_width(label) * CAP_TEXT * s
            local start = x + (w - content_w) / 2
            shape(events, start, cy - u / 2 - 0.03 * s, shift_arrow(u), 'muted')
            text(events, start + SHIFT_W * s, cy - 0.02 * s, 4, CAP_TEXT * s, 'keycap_text', esc(label), true)
        else
            text(events, x + w / 2, cy - 0.02 * s, 5, CAP_TEXT * s, 'keycap_text', esc(label), true)
        end
        x = x + w + CAP_GAP * s
    end
    return x
end

local function as_keys(keys)
    if type(keys) == 'table' then return keys end
    if keys == nil then return {} end
    return { keys }
end

------------------------------------------------------------
-- Panel builder

local Panel = {}
Panel.__index = Panel

function this.panel()
    return setmetatable({ rows = {}, keys = {} }, Panel)
end

function Panel:add(row)
    table.insert(self.rows, row)
    for _, key in ipairs(row.keys or {}) do self.keys[key] = true end
    return self
end

function Panel:title(label)
    return self:add({ kind = 'title', text = label })
end

--- A line of plain text under the title (status, range summary). tone is a theme color name.
function Panel:line(label, tone)
    return self:add({ kind = 'line', text = label, tone = tone or 'value' })
end

--- Page switcher. items = { { key = '1', label = 'Video' }, ... }
function Panel:tabs(items, selected)
    local keys = {}
    for _, item in ipairs(items) do table.insert(keys, item.key) end
    return self:add({ kind = 'tabs', items = items, selected = selected, keys = keys })
end

--- A thin seek bar showing the selected range and the playhead (seconds).
function Panel:timeline(start, stop, pos, duration)
    if type(duration) ~= 'number' or duration <= 0 or duration ~= duration or duration == math.huge then
        return self
    end
    return self:add({ kind = 'timeline', start = start, stop = stop, pos = pos, duration = duration })
end

function Panel:separator()
    return self:add({ kind = 'separator' })
end

function Panel:heading(label)
    return self:add({ kind = 'heading', text = label })
end

--- A menu item: label, optional current value, and its shortcut(s) on the right.
function Panel:row(keys, label, value)
    return self:add({ kind = 'row', keys = as_keys(keys), text = label, value = value })
end

--- A read-only item without a shortcut.
function Panel:info(label, value)
    return self:add({ kind = 'row', keys = {}, text = label, value = value })
end

function Panel:hint(label)
    return self:add({ kind = 'hint', text = label })
end

------------------------------------------------------------
-- Layout (sizes in units of the base font size s)

local PAD_X, PAD_Y = 1.0, 0.7
local HEIGHTS = { title = 1.7, line = 1.25, tabs = 1.9, timeline = 1.1, separator = 0.8, heading = 1.35, row = 1.5, hint = 1.05 }
local TITLE, LABEL, VALUE, SMALL = 1.0, 0.92, 0.92, 0.78
local KEY_GAP = 0.7      -- space between the keycaps and the label
local VALUE_GAP = 2.0    -- minimum space between a label and its value
local MIN_WIDTH = 18

local function key_column(rows)
    local w = 0
    for _, row in ipairs(rows) do
        if row.kind == 'row' and #row.keys > 0 then
            w = math.max(w, caps_width(row.keys))
        end
    end
    return w
end

local function label_offset(key_col)
    return key_col > 0 and key_col + KEY_GAP or 0
end

local function row_width(row, key_col)
    if row.kind == 'title' then
        return text_width(row.text) * TITLE
    elseif row.kind == 'line' then
        return text_width(row.text) * LABEL
    elseif row.kind == 'tabs' then
        local w = 0
        for _, item in ipairs(row.items) do w = w + cap_width(item.key) + 0.45 + text_width(item.label) * LABEL + 1.5 end
        return w
    elseif row.kind == 'row' then
        local value = row.value ~= nil and (text_width(row.value) * VALUE + VALUE_GAP) or 0
        return label_offset(key_col) + text_width(row.text) * LABEL + value + 0.5
    elseif row.kind == 'heading' or row.kind == 'hint' then
        return label_offset(key_col) + text_width(row.text) * SMALL
    end
    return 0
end

local function measure(rows)
    local key_col = key_column(rows)
    local width, height = MIN_WIDTH, PAD_Y * 2
    for _, row in ipairs(rows) do
        width = math.max(width, row_width(row, key_col) + PAD_X * 2)
        height = height + (HEIGHTS[row.kind] or 1.4)
    end
    return width, height, key_col
end

local function draw_tabs(events, row, x, y, w, s)
    local cy = y + 0.75 * s
    local cx = x
    for _, item in ipairs(row.items) do
        local selected = item.label == row.selected
        local label_w = text_width(item.label) * LABEL * s
        local label_x = draw_caps(events, cx, cy, s, { item.key }) - CAP_GAP * s + 0.45 * s
        text(events, label_x, cy, 4, LABEL * s, selected and 'text' or 'muted', esc(item.label), selected)
        if selected then
            -- Underline the current page, as tab bars in desktop settings windows do.
            shape(events, label_x, cy + 0.72 * s, rect(label_w, 0.1 * s), 'text')
        end
        cx = label_x + label_w + 1.5 * s
    end
    shape(events, x, y + 1.7 * s, rect(w, math.max(1, 0.05 * s)), 'separator')
end

local function draw_timeline(events, row, x, y, w, s)
    local cy = y + HEIGHTS.timeline * s / 2
    local h = math.max(2, 0.14 * s)
    local function at(t) return x + math.max(0, math.min(1, t / row.duration)) * w end
    shape(events, x, cy - h / 2, rect(w, h), 'track')
    local start = type(row.start) == 'number' and row.start >= 0 and row.start or nil
    local stop = type(row.stop) == 'number' and row.stop >= 0 and row.stop or nil
    if start and stop and stop > start then
        shape(events, at(start), cy - h / 2, rect(math.max(at(stop) - at(start), 1), h), 'selection')
    elseif start then
        shape(events, at(start) - h / 2, cy - h * 2, rect(h, h * 4), 'selection')
    end
    if type(row.pos) == 'number' then
        local pw = math.max(1.5, 0.1 * s)
        shape(events, at(row.pos) - pw / 2, cy - h * 3, rect(pw, h * 6), 'text')
    end
end

local function draw_row(events, row, x, y, w, s, key_col, striped)
    local cy = y + HEIGHTS.row * s / 2
    if striped then
        -- Alternate rows are shaded so the eye can follow a setting across to its value.
        shape(events, x - 0.4 * s, y + 0.06 * s, rounded_rect(w + 0.8 * s, HEIGHTS.row * s - 0.12 * s, 0.2 * s), 'stripe', 'F2')
    end
    if #row.keys > 0 then draw_caps(events, x, cy, s, row.keys) end
    text(events, x + label_offset(key_col) * s, cy, 4, LABEL * s, 'text', esc(row.text))
    if row.value ~= nil then
        text(events, x + w - 0.2 * s, cy, 6, VALUE * s, 'value', esc(row.value), true)
    end
end

--- Lay out the panel and return the ASS event text plus the canvas size it was made for.
--- opts: font_size (base size at 720 lines), align (numpad position 1-9), screen_w, screen_h.
function Panel:render(opts)
    opts = opts or {}
    local screen_w, screen_h = opts.screen_w or 1280, opts.screen_h or 720
    if not screen_w or not screen_h or screen_w <= 0 or screen_h <= 0 then
        screen_w, screen_h = 1280, 720
    end
    local canvas_h = 720
    local canvas_w = canvas_h * screen_w / math.max(1, screen_h)
    local margin = 16

    local width_u, height_u, key_col = measure(self.rows)
    local s = math.max(4, math.min(
            (opts.font_size or 24) * 0.78,
            (canvas_h - margin * 2) / height_u,
            (canvas_w - margin * 2) / width_u
    ))
    local w, h = width_u * s, height_u * s

    local align = tonumber(opts.align) or 7
    local column, band = (align - 1) % 3, math.floor((align - 1) / 3)
    local px = column == 0 and margin or column == 1 and (canvas_w - w) / 2 or canvas_w - w - margin
    local py = band == 2 and margin or band == 1 and (canvas_h - h) / 2 or canvas_h - h - margin

    local events = {}
    shape(events, px, py, rounded_rect(w, h, 0.3 * s), 'panel', '0A')

    local x, y = px + PAD_X * s, py + PAD_Y * s
    local inner = w - PAD_X * 2 * s
    local stripe = false
    for _, row in ipairs(self.rows) do
        local rh = (HEIGHTS[row.kind] or 1.4) * s
        if row.kind == 'row' then stripe = not stripe else stripe = row.kind == 'hint' and stripe or false end
        if row.kind == 'title' then
            text(events, x, y + rh / 2, 4, TITLE * s, 'text', esc(row.text), true)
        elseif row.kind == 'line' then
            text(events, x, y + rh / 2, 4, LABEL * s, row.tone, esc(row.text))
        elseif row.kind == 'tabs' then
            draw_tabs(events, row, x, y, inner, s)
        elseif row.kind == 'timeline' then
            draw_timeline(events, row, x, y, inner, s)
        elseif row.kind == 'separator' then
            shape(events, x, y + rh / 2, rect(inner, math.max(1, 0.05 * s)), 'separator')
        elseif row.kind == 'heading' then
            text(events, x, y + rh * 0.62, 4, SMALL * s, 'muted', esc(row.text), true)
        elseif row.kind == 'row' then
            draw_row(events, row, x, y, inner, s, key_col, not stripe)
        elseif row.kind == 'hint' then
            text(events, x + label_offset(key_col) * s, y + rh / 2 - 0.1 * s, 4, SMALL * s, 'muted', esc(row.text))
        end
        y = y + rh
    end
    return table.concat(events, '\n'), canvas_w, canvas_h
end

return this
