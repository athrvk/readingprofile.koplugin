-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
How the profile looks: fonts, sizes, spacing, and how a text is broken into lines.
Used by readingprofile_screen.lua; nothing here knows what a screen says.

    style.em(w, h)                 the unit all sizes are given in, in pixels
    style.family(big, small)       which fonts a page uses, decided once for the
                                   whole page: a key of style.families
    style.face(family, voice, px)  voice = "big" or "small"
    style.lines(text, face, width, options)
    style.set_folder(dir)          where the fonts are; nil = the plugin's folder

Fonts. Fraunces for what is big, Figtree for the rest. Both are variable fonts
whose default instance is not the regular one, so that one is asked for by number.
If a file can't be used, or a page is in a script the two don't have, the page is
set in KOReader's own fonts, whole: half a headline in another font looks broken.
Where only the headline is foreign, a book's title, only the headline changes.
]]

local Device = require("device")
local Font = require("ui/font")
local FontList = require("fontlist")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local lfs = require("libs/libkoreader-lfs")
local utf8charcode = require("ffi/util").utf8charcode
local util = require("util")

local Screen = Device.screen
local floor = math.floor

local NBSP = "\u{00A0}"

local style = {}

-- Sizes, in em. The shorter side of a screen is 41.2 em, so that small and large
-- ones look alike. On a 6.8 inch screen that makes an em a tenth of an inch. On the
-- largest it grows to 1.15 times that and no more; the rest is margin.
style.SHORT_SIDE = 41.2
style.MOST_INCHES = .115
-- Known for e-readers, not for every phone or computer. Tests set it.
style.dpi = Device.display_dpi

function style.em(w, h)
    local em = math.min(w, h) / style.SHORT_SIDE
    if not style.dpi then return em end
    -- Some devices report nonsense; then the page would be tiny.
    return math.max(em * .7, math.min(em, style.MOST_INCHES * style.dpi))
end

style.size = {
    -- Headlines: each may go down two steps when the text is long.
    big = { 5.1, 4.3, 3.6 },
    mid = { 5.1, 4.3, 3.6 },
    num = { 9, 7.6, 6.4 },
    title = { 3, 2.6 },
    band = { 2.6, 2.2 },
    say = 1.7,
    row = 1.5,
    -- The smallest text there is.
    note = 1.4,
    close = 2.2,
}

style.mark = { height = .7, radius = .2, gap = .62 }

-- Fonts -----------------------------------------------------------------------

local OWN = {
    big = { file = "fraunces/Fraunces.ttf", instance = 3 * 65536 },
    small = { file = "figtree/Figtree.ttf", instance = 2 * 65536 },
}
local SERIF, SANS = "NotoSerif-Regular.ttf", "cfont"

style.families = {
    own = { big = "own", small = "own" },
    own_serif = { big = SERIF, small = "own" },
    own_plain = { big = SANS, small = "own" },
    serif = { big = SERIF, small = SANS },
    plain = { big = SANS, small = SANS },
}

local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
local folder
local usable = {}

function style.set_folder(dir)
    folder = dir
    usable = {}
end

-- Font:getFace() looks in KOReader's own font folder. This is the way from there
-- to a file anywhere: up to the root, then down. More steps up than there are
-- folders do no harm.
function style.path_from_fonts(path, cwd)
    if path:sub(1, 1) ~= "/" then path = (cwd or lfs.currentdir()) .. "/" .. path end
    return ("../"):rep(32) .. path:sub(2)
end

-- Pixels in, not KOReader's size for a 600-pixel screen. It rounds up, so half a
-- pixel less gives exactly `px`.
local function get_face(name, px, instance)
    local scale = Screen:scaleBySize(1000000) / 1000000
    return Font:getFace(name, (px - .5) / scale, instance)
end

-- Tried once. A missing file never gets as far as KOReader, which would search
-- all its fonts for it and write to the log.
local function own_font(voice)
    local font = usable[voice]
    if font == nil then
        font = false
        local path = (folder or here .. "/fonts") .. "/" .. OWN[voice].file
        if lfs.attributes(path, "mode") == "file" then
            local name = style.path_from_fonts(path)
            if lfs.attributes(FontList.fontdir .. "/" .. name, "mode") == "file"
                    and get_face(name, 40, OWN[voice].instance) then
                font = name
            end
        end
        usable[voice] = font
    end
    return font
end

function style.face(family, voice, px)
    px = math.max(1, floor(px + .5))
    local name = style.families[family][voice]
    if name == "own" then
        return get_face(own_font(voice), px, OWN[voice].instance)
    end
    return get_face(name, px) or get_face(SANS, px)
end

-- Spaces, joiners and marks for the writing direction need no letter.
local function needs_glyph(code)
    return code > 0x20 and code ~= 0xA0 and code ~= 0x202F and code ~= 0xFEFF
        and not (code >= 0x2000 and code <= 0x200F) and not (code >= 0x2028 and code <= 0x202E)
        and not (code >= 0x2060 and code <= 0x206F)
end

local function lacks_one(face, texts)
    for _, text in ipairs(texts) do
        for _, char in ipairs(util.splitToChars(text)) do
            local code = #char == 1 and char:byte() or utf8charcode(char)
            if code and needs_glyph(code) and not face.ftsize:hasGlyph(code) then return true end
        end
    end
    return false
end

-- Whether the font is made for the language of small texts. A book title in another
-- script is normal there and falls back by itself. But not when most letters are
-- missing, nor when many words would be set in two fonts, as in Vietnamese.
local function suits(face, texts)
    local lacks, all, mixed, words = 0, 0, 0, 0
    for _, text in ipairs(texts) do
        for word in text:gsub(NBSP, " "):gmatch("%S+") do
            local has, has_not = 0, 0
            for _, char in ipairs(util.splitToChars(word)) do
                local code = #char == 1 and char:byte() or utf8charcode(char)
                -- Digits and signs are in every font and say nothing of the language.
                if code and needs_glyph(code) and (code > 0x7F or char:find("%a")) then
                    if face.ftsize:hasGlyph(code) then has = has + 1 else has_not = has_not + 1 end
                end
            end
            lacks, all = lacks + has_not, all + has + has_not
            if has + has_not > 0 then words = words + 1 end
            if has > 0 and has_not > 0 then mixed = mixed + 1 end
        end
    end
    return lacks * 2 <= all and mixed * 4 <= words
end

-- One missing letter in a big text is enough to set it in another font.
function style.family(big, small)
    local own = false
    if own_font("big") and own_font("small") then
        own = suits(style.face("own", "small", 40), small)
        if own and not lacks_one(style.face("own", "big", 40), big) then return "own" end
    end
    local serif = get_face(SERIF, 40)
    if serif and not lacks_one(serif, big) then
        if own then return "own_serif" end
        if suits(serif, small) then return "serif" end
    end
    return own and "own_plain" or "plain"
end

-- Lines -----------------------------------------------------------------------

-- "2 minutes", "10 January", "55 %" as many languages write it: a number stays with
-- what comes after it.
-- French has a space before some signs.
local function glue(text)
    return (text:gsub("(%d) ([%a%%\128-\255])", "%1" .. NBSP .. "%2")
        :gsub(" ([:;?!])", NBSP .. "%1"):gsub(" (\194\187)", NBSP .. "%1"):gsub("(\194\171) ", "%1" .. NBSP))
end

-- KOReader breaks Chinese, Japanese and Korean between any two signs. A joiner, which has
-- no width, keeps two of them together: "48分", a Korean word, and in a headline with places
-- to break (BREAK, from phrases) everything but these. No line has one of them in the end.
local JOINER, BREAK = "\u{2060}", "\u{200B}"

local function script(char)
    local first = char:byte()
    if first < 0xE1 then return first >= 0x30 and first <= 0x39 and "digit" or (char == " " or char == NBSP) and "space" or nil end
    local code = #char > 1 and utf8charcode(char) or 0
    if code >= 0xAC00 and code <= 0xD7A3 or code >= 0x1100 and code <= 0x11FF then return "korean" end
    if code >= 0x2E80 and code <= 0x9FFF or code >= 0xF900 and code <= 0xFAFF or code >= 0xFF00 and code <= 0xFFEF
        or code >= 0x20000 and code <= 0x3FFFF then return "han" end
end

local function plain(text) return (text:gsub(JOINER, ""):gsub(BREAK, "")) end

local function join(text, by_marks)
    if not text:find("[\225-\240]") then return plain(text) end
    local has_marks = by_marks and text:find(BREAK, 1, true)
    local out, before, last = {}, nil, nil
    for _i, char in ipairs(util.splitToChars(text)) do
        if char == BREAK then
            before, last = has_marks and "break" or before, nil
        elseif char ~= JOINER then
            local now = script(char)
            if has_marks and now == "digit" and before == "space" and out[#out] == " " and script(out[#out - 1] or " ") == "han" then
                out[#out] = NBSP
            elseif last and before ~= "space" and now ~= "space" and (before == "digit" and now == "han"
                    or before == "korean" or now == "korean" or has_marks and (before == "han" or now == "han")) then
                out[#out + 1] = JOINER
            end
            out[#out + 1] = char
            before, last = now, char
        end
    end
    return table.concat(out)
end

local function width_of(text, face)
    local widget = TextWidget:new{ text = text, face = face, padding = 0 }
    local width = widget:getWidth()
    widget:free()
    return width
end

-- KOReader's own line breaking, which knows the rules of many scripts. Returns a
-- function that breaks the text for a width, and one to free it. A height of one
-- line keeps the box from drawing all of the text only to be measured.
local function breaker(text, face, first_width)
    local box = TextBoxWidget:new{ text = text, face = face, width = floor(first_width), height = 1 }
    return function(width)
        if box.width ~= floor(width) then
            box.width, box.has_split_inside_word = floor(width), nil
            box:_splitToLines()
        end
        local lines = { widest = 0, last = 0, split = box.has_split_inside_word or false }
        for i, line in ipairs(box.vertical_string_list) do
            local part = ""
            if line.end_offset and line.end_offset >= line.offset then
                part = box.use_xtext and box._xtext:getText(line.offset, line.end_offset)
                    or table.concat(box.charlist, "", line.offset, line.end_offset)
            end
            lines[i] = plain(part):gsub("%s+$", "")
            lines.last = line.width
            lines.widest = math.max(lines.widest, line.width)
        end
        return lines
    end, function() box:free() end
end

-- As few lines as before, but of about the same length.
local function balance(break_at, width, lines)
    local low, high, best = width / #lines * .5, lines.widest, lines
    while high - low > math.max(1, width * .02) do
        local try = floor((low + high) / 2)
        local other = break_at(try)
        if #other <= #lines and not other.split then best, high = other, try else low = try end
    end
    return best
end

-- No short last line, if a slightly narrower text avoids it.
local function no_orphan(break_at, width, lines)
    if lines.last >= width * .3 then return lines end
    for step = 1, 6 do
        local other = break_at(width * (1 - .05 * step))
        if #other > #lines or other.split then break end
        if other.last >= width * .3 then return other end
    end
    return lines
end

-- The last line allowed gets "…", at a word if there is one.
local function cut(lines, count, face, width)
    local last = lines[count]
    local short = { split = lines.split, widest = lines.widest, cut = true }
    for i = 1, count - 1 do short[i] = lines[i] end
    repeat
        local try = last:gsub("[%s%p]+$", "") .. "…"
        if width_of(try, face) <= width then break end
        local at_word = last:match("^(.*%S)%s+%S*$")
        if at_word then
            last = at_word
        else
            local chars = util.splitToChars(last)
            chars[#chars] = nil
            last = table.concat(chars)
        end
    until last == ""
    short[count] = last:gsub("[%s%p]+$", "") .. "…"
    return short
end

-- KOReader puts signs round a text that runs the other way than the interface: an
-- English sentence in Arabic, a title. Each line is drawn by itself, so a line that
-- ends inside such a text closes it, and the next opens it again.
local OPENS = { ["\u{2066}"] = true, ["\u{2067}"] = true, ["\u{2068}"] = true }
local CLOSES = "\u{2069}"

local function keep_directions(lines)
    local open = {}
    for i = 1, #lines do
        local before = table.concat(open)
        for sign in lines[i]:gmatch("\226\129[\166-\169]") do
            if OPENS[sign] then open[#open + 1] = sign elseif sign == CLOSES then open[#open] = nil end
        end
        lines[i] = before .. lines[i] .. CLOSES:rep(#open)
    end
end

--[[
options: max = most lines; how = "balance" or "avoid_orphan".
Returns the lines, with .cut (something was left out), .split (a word was broken
because it is wider than the line) and .loose (a number had to leave its word).
]]
function style.lines(text, face, width, options)
    options = options or {}
    width = floor(width)
    local glued = glue(text)
    local best = join(glued, true)
    local break_at, free = breaker(best, face, width)
    local lines = break_at(width)
    -- Too wide for a line: first without the places to break, then without anything.
    for _i, other in ipairs({ join(glued), plain(text) }) do
        if not lines.split then break end
        if other ~= best then
            free()
            best = other
            break_at, free = breaker(best, face, width)
            lines = break_at(width)
            lines.loose = true
        end
    end
    local loose = lines.loose
    if options.max and #lines > options.max then
        lines = cut(lines, options.max, face, width)
    elseif #lines > 1 and not lines.split and not text:find("\n", 1, true) then
        if options.how == "balance" then
            lines = balance(break_at, width, lines)
        elseif options.how == "avoid_orphan" then
            lines = no_orphan(break_at, width, lines)
        end
    end
    free()
    keep_directions(lines)
    lines.loose = loose
    return lines
end

return style
