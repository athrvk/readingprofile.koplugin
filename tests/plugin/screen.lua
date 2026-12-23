-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The look of the profile, with every screen of the approved design as a fixture.
Checked is the ink: each piece is painted alone, and what is black or grey there
must be on the screen and not on another piece's ink.

    SCREEN_PICTURES=<folder>    also writes the screens there as PNG, 1236 x 1648
]]
require("document/canvascontext"):init(require("device"))
local Bidi = require("ui/bidi")
Bidi.setup("en")
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")
local screen = require("readingprofile_screen")
local style = require("readingprofile_style")
pcall(ffi.cdef, "int memcmp(const void *a, const void *b, size_t n);")

local PICTURES = os.getenv("SCREEN_PICTURES")

-- Fixtures ----------------------------------------------------------------------

local CHAPTERS = { 13, 8, 16, 15, 24, 10, 16, 12, 10, 14, 24, 17, 18, 20, 16, 14, 33, 24, 18, 22, 27, 9, 17, 26,
    17, 16, 42, 37, 18, 16, 9, 17, 21, 40, 20, 19, 29, 8 }
local SITTING, CHAPTER = "Each mark is a sitting.", "Each mark is a chapter."

local function week(...)
    local rows = {}
    for i, row in ipairs({ ... }) do
        rows[i] = { label = row[1], gap = row[1] == "Today" or nil, unpack(row, 2) }
    end
    return { kind = "rows", full = 113, rows = rows }
end

local function book(done, part) return { kind = "book", marks = CHAPTERS, done = done, part = part } end

local STORY = {
    form = { size = "num", label = "Your week", big = "71", folio = { 1, 7 },
        pic = week({ "Tue" }, { "Wed", 52 }, { "Thu", 12, 29 }, { "Fri", 24 }, { "Sat", 21, 54 }, { "Sun", 66 },
            { "Mon", 38 }, { "Today", 24 }),
        caption = "Each mark is a sitting. Today counts from tomorrow.",
        says = { "A fuller week than usual. 50 is your normal.",
            "You read for about 5 hours. Usually it’s 3 and a half." } },
    book = { size = "mid", big = "Done around 10 January", folio = { 2, 7 }, pic = book(21, .4), caption = CHAPTER,
        says = { "Ivy Lane. 21 chapters read, 17 to go: about 11 hours." } },
    how = { big = "Chapter by\u{00A0}chapter", folio = { 3, 7 },
        says = { "14 of your last 20 sittings ended at the end of a chapter." } },
    type = { big = "The Patient Night Owl", folio = { 4, 7 }, caption = "Where your reading time falls.",
        pic = { kind = "rows", full = 71, rows = { { label = "Morning", 6 }, { label = "Midday", 9 },
            { label = "Evening", 15 }, { label = "Night", 70 } } },
        says = { "70% of your reading happens after 9 pm. Your usual sitting lasts 41 minutes." } },
    best = { big = "1 hour 48 minutes", folio = { 5, 7 },
        pic = { kind = "line", from = "9:40 pm", to = "11:28 pm" },
        says = { "Your longest sitting so far: Sunday, 6 December. 49 pages of Ivy Lane." } },
    close = { big = "Within 2 minutes", folio = { 6, 7 },
        says = { "For 14 of your last 21 chapters, the time in the bar was that close when the chapter began." } },
    finished = { big = "You finished Ivy\u{00A0}Lane", folio = { 1, 7 }, pic = book(38), caption = CHAPTER,
        says = { "22 hours 40 minutes, on 34 days." } },
    quiet = { label = "Your week", big = "A quiet week", folio = { 1, 7 }, caption = SITTING,
        pic = week({ "Tue" }, { "Wed", 8 }, { "Thu" }, { "Fri" }, { "Sat" }, { "Sun", 14 }, { "Mon" }),
        says = { "You read for 22 minutes, on 2 days.", "Your book is where you left it." } },
    day0 = { big = "It starts with a\u{00A0}page", folio = { 1, 3 },
        says = { "Read as you always do. Your first sitting will be here when you come back." } },
    day1 = { big = "41 minutes", folio = { 1, 3 }, pic = week({ "Today", 19, 22 }), caption = SITTING,
        says = { "Your first day with Ivy Lane: 19 pages, in 2 sittings.", "This page fills up as you read." } },
    day1_more = { big = "More to come", folio = { 2, 3 }, rows = { { "In a week", "When you’ll finish this book" },
        { "In two weeks", "How your week compares" }, { "In four weeks", "What kind of reader you are" } } },
    day3 = { big = "1 hour 43 minutes", folio = { 1, 4 }, caption = SITTING,
        pic = week({ "Tue", 19, 22 }, { "Wed", 34 }, { "Thu", 28 }),
        says = { "With Ivy Lane so far, over your first three days." } },
    day3_book = { size = "mid", big = "About 20 hours left", folio = { 2, 4 }, pic = book(4, .3), caption = CHAPTER,
        says = { "Ivy Lane. 4 chapters read, 34 to go.", "The finish date comes after your first week." } },
    week1 = { big = "Your first week", folio = { 1, 5 }, caption = SITTING,
        pic = week({ "Tue", 19, 22 }, { "Wed", 34 }, { "Thu", 28 }, { "Fri" }, { "Sat", 45 }, { "Sun", 58 }, { "Mon", 12 }),
        says = { "3 hours 38 minutes, on 6 days. Sunday was the longest." } },
    week1_book = { size = "mid", big = "Done around 7 January", folio = { 2, 5 }, pic = book(8, .5), caption = CHAPTER,
        says = { "Ivy Lane. 8 chapters read, 30 to go: about 19 hours.", "A first guess, from your first week." } },
    week2 = { size = "num", label = "Your week", big = "57", folio = { 1, 5 }, caption = SITTING,
        pic = week({ "Tue" }, { "Wed", 20 }, { "Thu", 45 }, { "Fri" }, { "Sat", 22, 40 }, { "Sun", 108 }, { "Mon" }),
        says = { "A normal week for you. 50 is your normal.", "This number is still getting to know you." } },
}

-- The longest sentences of docs/contracts-profile.md, with a long title.
local TITLE = "The Paper Boat and Other Stories from the Far Side of the River"
local BANDS = { kind = "rows", full = 1, rows = { { label = "Morning", .08 }, { label = "Midday", .13 },
    { label = "Evening", .41 }, { label = "Night", .38 } } }
-- The Weekend Wanderer's picture: a line per day of the week.
local WEEKDAYS = { kind = "rows", full = 1, rows = { { label = "Mon", .05 }, { label = "Tue", .06 }, { label = "Wed", .04 },
    { label = "Thu", .08 }, { label = "Fri", .07 }, { label = "Sat", .41 }, { label = "Sun", .29 } } }
local LONG = {
    long_bands = { big = "The Thoughtful Teatime Reader", folio = { 4, 7 }, pic = BANDS,
        caption = "Where your reading time fell in the last 28 days.",
        says = { "In a week with reading, you read about 3 different books.",
            "41% of your reading happens between 6 pm and 9 pm, more than at any other time." } },
    long_type = { big = "The Thoughtful Weekend Wanderer", folio = { 4, 7 }, pic = WEEKDAYS,
        caption = "Where your reading time fell in the last 28 days.",
        says = { "Half of the books you read from start to finish took you 12 days or less.",
            "41% of your reading happens between 6 pm and 9 pm, more than at any other time." } },
    long_book = { size = "mid", big = "Done around 28 September", folio = { 2, 7 }, pic = book(21, .4),
        caption = "Each mark is up to 10 chapters.",
        says = { TITLE .. ". 121 chapters read, 117 to go: about 111 hours." } },
    long_done = { big = "You finished " .. TITLE, folio = { 1, 7 }, pic = book(38), caption = CHAPTER,
        says = { "22 hours 40 minutes, on 34 days." } },
    long_lookups = { big = "Most long sittings begin at much the same time", folio = { 3, 7 },
        says = { TITLE .. ": about 24 lookups for every 10,000 words. In your other books, about 12." } },
    long_slept = { big = "The screen slept 12 times mid-page", folio = { 3, 7 },
        says = { "In the last 7 days. Each time you woke it within half a minute. "
            .. "A longer sleep timer might suit you." } },
    long_close = { big = "Within 12 minutes", folio = { 6, 7 },
        says = { "The first time the bar gave for a chapter was that close for 14 of the last 21 that could be checked.",
            "The furthest was 24 minutes early." } },
}

local MINUTES = { 0, 20, 45, 0, 62, 108, 0, 35, 0, 41, 22, 0, 55, 38, 0, 52, 41, 24, 75, 66, 38, 24 }
local DAYS = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }

local LIST = {
    last = { title = "That’s you, for now.", folio = { 7, 7 }, say = "Everything stays on this device.",
        rows = { { "All details", go = true }, { "Save these pages as pictures", go = true },
            { "Copy my history to a file", go = true } } },
    details = { title = "All details", rows = { { "This book", go = true }, { "Every book", go = true },
            { "Month by month", go = true }, { "Day by day", go = true }, { "In total", go = true } },
        foot = "Counted since 24 November. A page counts for at most 5 minutes, "
            .. "so KOReader’s own statistics differ a little." },
    this_book = { title = "Ivy Lane", rows = { { "Today", value = "24 min, 11 pages" },
        { "In total", value = "11 h 44 min" }, "gap", { "Days read", value = "17" }, { "A day", value = "41 min" },
        { "A page", value = "2 min 16 s" }, "gap", { "Started", value = "24 November" },
        { "Time left", value = "about 11 h" }, { "Done", value = "around 10 January" }, "gap",
        { "Highlights and notes", value = "12" }, { "Words looked up", value = "31" } } },
    books = { title = "Every book", foot = "Tap a book for its details.",
        rows = { { "Ivy Lane", value = "11 h 44 min" }, { "The Paper Boat", value = "2 h 35 min", sub = "Finished" },
            { "Lanterns", value = "1 h 45 min" } } },
    month = { title = "December", foot = "Tap a day to see its sittings.",
        month = { heads = DAYS, first = 2, days = 31, marks = MINUTES, full = 108 },
        rows = { { "Days read", value = "16" }, { "In total", value = "12 h 26 min" } } },
    six_weeks = { title = "August", foot = "Tap a day to see its sittings.",
        month = { heads = DAYS, first = 7, days = 31, marks = MINUTES, full = 108 },
        rows = { { "Days read", value = "16" }, { "In total", value = "12 h 26 min" } } },
}

local BAND = {
    band = { big = "Done around 10 January", say = "About 11 hours left.", bottom = 60 },
    band_tonight = { big = "You could finish tonight", bottom = 60 },
    band_back = { big = "Back after 12 days", say = "3 hours left.", bottom = 0 },
}

-- Every text of a spec changed by `change`; numbers and names of kinds stay.
local function with_texts(value, change, key)
    if type(value) == "string" then
        if key == "kind" or key == "size" or value == "gap" then return value end
        return change(value)
    elseif type(value) ~= "table" then
        return value
    end
    local copy = {}
    for k, v in pairs(value) do copy[k] = with_texts(v, change, k) end
    return copy
end

local function doubled(text) return tonumber(text) and text or text .. " " .. text end

-- Not a translation: words of the right script and about the right length.
local function in_script(words)
    return function(text)
        if tonumber(text) then return text end
        local out, at = {}, 0
        for word in text:gsub("\u{00A0}", " "):gmatch("%S+") do
            at = at + 1
            out[#out + 1] = word:find("%d") and word or words[(at + #text) % #words + 1]
        end
        return table.concat(out, " ")
    end
end
local arabic = in_script({ "القراءة", "في", "هذا", "الأسبوع", "كتاب", "دقائق", "الفصل", "يوم", "ليلة" })
local russian = in_script({ "чтение", "на", "этой", "неделе", "книга", "минут", "глава", "день", "ночь" })
local hindi = in_script({ "पढ़ना", "इस", "सप्ताह", "किताब", "मिनट", "अध्याय", "दिन", "रात" })
local chinese = in_script({ "阅读", "这本书", "本周", "分钟", "章节", "晚上" })

-- Looking at the ink --------------------------------------------------------------

local MARGIN = 80

-- The box of everything that isn't white, or nil. Whole rows are compared at once.
local function ink(bb)
    local w, h, stride = bb:getWidth(), bb:getHeight(), tonumber(bb.stride)
    local data = ffi.cast("uint8_t *", bb.data)
    local white = ffi.new("uint8_t[?]", stride, 0xFF)
    local top, bottom, left, right = nil, 0, w, -1
    for y = 0, h - 1 do
        local row = data + y * stride
        if ffi.C.memcmp(row, white, w) ~= 0 then
            top, bottom = top or y, y
            local x = 0
            while x < left and row[x] == 0xFF do x = x + 1 end
            left = math.min(left, x)
            x = w - 1
            while x > right and row[x] == 0xFF do x = x - 1 end
            right = math.max(right, x)
        end
    end
    return top and { x = left, y = top, r = right, b = bottom }
end

local function check(name, widget, w, h)
    local bb = Blitbuffer.new(w + 2 * MARGIN, h + 2 * MARGIN, Blitbuffer.TYPE_BB8)
    local found = {}
    for _, item in ipairs(widget.items) do
        bb:fill(Blitbuffer.COLOR_WHITE)
        widget:paint_item(bb, item, MARGIN, MARGIN)
        local box = ink(bb)
        local what = name .. ": " .. (item.text and '"' .. item.text .. '"' or item.mark and "a mark" or "a rule")
        if box then
            box.what = what
            local area = widget.dimen
            if box.x < MARGIN + area.x or box.y < MARGIN + area.y or box.r >= MARGIN + area.x + area.w
                    or box.b >= MARGIN + area.y + area.h then
                error(what .. " leaves the screen")
            end
            for _, other in ipairs(found) do
                if box.x <= other.r and other.x <= box.r and box.y <= other.b and other.y <= box.b then
                    error(what .. " touches " .. other.what)
                end
            end
            found[#found + 1] = box
        end
    end
    bb:free()

    local areas = {}
    local function add(what, area)
        if area.x < 0 or area.y < 0 or area.x + area.w > w or area.y + area.h > h or area.w < 10 or area.h < 10 then
            error(name .. ": the area " .. what .. " is not on the screen")
        end
        for _, other in ipairs(areas) do
            if area:intersect(other.area).w > 0 and area:intersect(other.area).h > 0 then
                error(name .. ": the areas " .. what .. " and " .. other.what .. " overlap")
            end
        end
        areas[#areas + 1] = { what = what, area = area }
    end
    for _, corner in ipairs({ "close", "prev", "next" }) do
        if widget.areas[corner] then add(corner, widget.areas[corner]) end
    end
    for i, row in ipairs(widget.areas.rows or {}) do add("row " .. i, row.dimen) end
    for i, day in ipairs(widget.areas.days or {}) do add("day " .. i, day) end
end

local function picture(name, widget, w, h)
    if not PICTURES or math.min(w, h) ~= 1236 and not name:find("margin") then return end
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    widget:paintTo(bb, 0, 0)
    bb:writePNG(PICTURES .. "/" .. name .. ".png")
    bb:free()
end

local ALL = {}
for _, set in ipairs({ { "story", STORY }, { "story", LONG }, { "list", LIST }, { "band", BAND } }) do
    for name, spec in pairs(set[2]) do ALL[#ALL + 1] = { name = name, make = set[1], spec = spec } end
end
table.sort(ALL, function(a, b) return a.name < b.name end)

-- Every page of every fixture.
local function each(w, h, change, suffix, look)
    for _, one in ipairs(ALL) do
        local spec = change and with_texts(one.spec, change) or one.spec
        local page, pages = 1, 1
        repeat
            local copy = {}
            for k, v in pairs(spec) do copy[k] = v end
            copy.page = page
            local widget = screen[one.make](copy, w, h)
            pages = widget.pages or 1
            local name = one.name .. (suffix or "") .. (w > h and "-landscape" or "") .. (page > 1 and "-" .. page or "")
            picture(name .. "-" .. w, widget, w, h)
            if look then look(name, widget) end
            check(name .. " " .. w .. "x" .. h, widget, w, h)
            widget:free()
            page = page + 1
        until page > pages
    end
end

local tests = {}

tests["everything fits: on every kind of screen, and whole on the common ones"] = function()
    -- The longest sentences may cost the second one, never the picture.
    local function whole(name, widget)
        if not name:find("^long") then return assert_eq(widget.dropped, {}, name) end
        for _, what in ipairs(widget.dropped) do
            if what == "picture" then error(name .. ": no picture") end
            -- Only a long title may be cut.
            if what == "cut" and not name:find("^long_done") then error(name .. ": cut") end
        end
    end
    for _, size in ipairs({ { 1072, 1448 }, { 1448, 1072 }, { 1236, 1648 }, { 2480, 1860 } }) do
        each(size[1], size[2], nil, nil, whole)
    end
    for _, size in ipairs({ { 600, 800 }, { 720, 1440 }, { 1200, 1200 } }) do each(size[1], size[2]) end
end

tests["everything fits: texts twice as long, and other scripts"] = function()
    local function has_picture(name, widget)
        for _, what in ipairs(widget.dropped) do
            if what == "picture" or what == "month" then error(name .. ": no picture") end
        end
    end
    each(1072, 1448, doubled, "-double", has_picture)
    each(1648, 1236, doubled, "-double", has_picture)
    each(600, 800, doubled, "-double")
    each(1236, 1648, russian, "-russian")
    each(1648, 1236, hindi, "-hindi")
    each(1236, 1648, chinese, "-chinese")
    local ok, err = pcall(function()
        Bidi.setup("ar")
        each(1236, 1648, arabic, "-arabic")
        each(1648, 1236, arabic, "-arabic")
    end)
    Bidi.setup("en")
    if not ok then error(err, 0) end
end

-- KOReader marks a text it has no translation of as left-to-right.
tests["English in an interface that runs right to left"] = function()
    local function balanced(name, widget)
        for _, item in ipairs(widget.items) do
            if item.text then
                local depth = 0
                for sign in item.text:gmatch("\226\129[\166-\169]") do
                    depth = depth + (sign == "\u{2069}" and -1 or 1)
                    if depth < 0 then error(name .. ": closed too often: " .. item.text) end
                end
                assert_eq(depth, 0, name .. ": " .. item.text)
                if #item.text > 12 then
                    assert_eq(item.text:find("^\226\129[\166-\168]") ~= nil, true, name .. ": " .. item.text)
                end
            end
        end
    end
    local ok, err = pcall(function()
        Bidi.setup("ar")
        each(1236, 1648, Bidi.ltr, "-untranslated", balanced)
        local widget = screen.story({ big = "كتاب " .. Bidi.auto("The Paper Boat and Other Stories"), folio = { 1, 2 },
            says = { "القراءة في " .. Bidi.auto(TITLE .. ".") .. " هذا الأسبوع 21 دقائق." } }, 1236, 1648)
        picture("mixed", widget, 1236, 1648)
        check("mixed", widget, 1236, 1648)
    end)
    Bidi.setup("en")
    if not ok then error(err, 0) end
end

-- The screens of tests/fixtures/profile, and every wording there is, as they will come.
tests["the made-up reader's screens, and every wording"] = function()
    local phrases = require("readingprofile_phrases")
    local folder = TEST_ROOT .. "/tests/fixtures/profile/"
    local samples = dofile(folder .. "samples.lua")
    local env = { today = samples.common.day }
    local function text(key, variant, title)
        local values = { title = title }
        for _, from in ipairs({ samples.common, (samples.keys[key] or {})[variant] or {} }) do
            for name, value in pairs(from) do
                if name ~= "title" or not title then values[name] = value end
            end
        end
        return assert(phrases.text(key, values, env, variant), key .. " " .. tostring(variant))
    end
    local PICS = {
        week = { STORY.form.pic, "cap.today" }, book = { book(21, .4), "cap.chapter" }, done = { book(38), "cap.chapter" },
        type = { BANDS, "cap.band" }, best = { STORY.best.pic },
    }
    local ROWS = { { "more.week1", "more.book" }, { "more.week2", "more.form" }, { "more.week4", "more.type" } }
    local function try(name, spec)
        for _, size in ipairs({ { 1236, 1648 } }) do
            local widget = screen.story(spec, size[1], size[2])
            for _, what in ipairs(widget.dropped) do
                if what == "picture" then error(name .. ": no picture") end
            end
            if size[1] == 1236 then picture(name .. "-" .. size[1], widget, size[1], size[2]) end
            check(name .. " " .. size[1] .. "x" .. size[2], widget, size[1], size[2])
            widget:free()
        end
    end

    for _, name in ipairs({ "day0", "day1", "day3", "week1", "week2", "week4", "quiet", "done", "full" }) do
        local screens = dofile(folder .. name .. ".lua").screens
        for i, one in ipairs(screens) do
            local pic = PICS[one[1]] or {}
            local spec = { big = text(one[2]), folio = { i, #screens }, pic = pic[1], caption = pic[2] and text(pic[2]),
                says = { one[3] and text(one[3]), one[4] and text(one[4]) } }
            if one[1] == "week" or one[1] == "first" then spec.label = text("label.week") end
            if one[2] == "form.big" then spec.size = "num" elseif one[1] == "book" then spec.size = "mid" end
            if one[1] == "more" then
                spec.rows = {}
                for j, row in ipairs(ROWS) do spec.rows[j] = { text(row[1]), text(row[2]) } end
            end
            -- The last page is a list, drawn by its own fixture.
            if one[1] ~= "last" then try("p0-" .. name .. "-" .. i .. "-" .. one[1], spec) end
        end
    end

    local count = 0
    for _, entry in ipairs(phrases.list) do
        local part = entry.key:match("%.([^.]+)$")
        for variant = 1, #entry do
            local value = text(entry.key, variant, TITLE)
            local spec
            if entry.key == "form.big" then
                spec = nil
            elseif part == "big" or entry.key:find("^type%.") then
                spec = { big = value, says = { "You read for 22 minutes, on 2 days." }, pic = BANDS, caption = SITTING }
            elseif part == "s1" or part == "s2" or entry.key:find("^noun%.") or entry.key:find("^adjective%.")
                or entry.key:find("^form%.") then
                spec = { big = "The Night Owl", says = { value }, pic = BANDS, caption = SITTING }
            end
            if spec then
                count = count + 1
                spec.folio = { 2, 7 }
                for _, size in ipairs({ { 1236, 1648 }, { 1648, 1236 } }) do
                    local widget = screen.story(spec, size[1], size[2])
                    for _, what in ipairs(widget.dropped) do
                        if what == "picture" or what == "cut" and not value:find(TITLE:sub(1, 14), 1, true) then
                            error(entry.key .. " " .. variant .. ": " .. what)
                        end
                    end
                    check(entry.key .. " " .. variant .. " " .. size[1], widget, size[1], size[2])
                    widget:free()
                end
            end
        end
    end
    assert_eq(count > 100, true, "wordings drawn: " .. count)
end

-- The checks themselves -------------------------------------------------------------

tests["the check sees overlaps and what leaves the screen"] = function()
    local widget = screen.story(STORY.type, 1236, 1648)
    check("as it is", widget, 1236, 1648)
    local moved
    for _, item in ipairs(widget.items) do
        if item.text and item.text:find("Night Owl", 1, true) then moved = item end
    end
    moved.glyph_y = moved.glyph_y - 90
    assert_error(function() check("up", widget, 1236, 1648) end, "touches")
    moved.glyph_y, moved.x = moved.glyph_y + 90, 700
    assert_error(function() check("right", widget, 1236, 1648) end, "leaves the screen")
    widget:free()
end

-- Lines ---------------------------------------------------------------------------

local function texts(widget)
    local out = {}
    for _, item in ipairs(widget.items) do
        if item.text then out[#out + 1] = item.text end
    end
    return out
end

local function has(widget, text)
    for _, line in ipairs(texts(widget)) do
        if line:gsub("\u{00A0}", " ") == text then return true end
    end
    return false
end

tests["headlines: balanced, smaller for a long word, and what goes when the text is long"] = function()
    -- Headlines are balanced and keep number and unit together.
    do
        local widget = screen.story(STORY.close, 1236, 1648)
        assert_eq(has(widget, "Within") and has(widget, "2 minutes"), true)
        for _, size in ipairs({ { 1236, 1648 }, { 1648, 1236 } }) do
            widget = screen.story(STORY.best, size[1], size[2])
            assert_eq(has(widget, "1 hour") and has(widget, "48 minutes") or has(widget, "1 hour 48 minutes"), true)
            widget = screen.story(STORY.type, size[1], size[2])
            assert_eq(has(widget, "The Patient") and has(widget, "Night Owl"), true)
        end
        local face = style.face("own", "big", 100)
        local lines = style.lines("one two three four five six", face, 900, { how = "balance" })
        assert_eq(#lines, 2)
        assert_eq(lines[1], "one two three")
        -- As many languages write it: the sign isn't left alone on the next line.
        for _, text in ipairs({ "mmmmmmmm 55 %", "mmmmmmmm 55 Tage" }) do
            local room = style.lines(text:match("^%a+ %d+"), face, 9000, {}).widest + 5
            lines = style.lines(text, face, room, {})
            assert_eq(#lines, 2)
            assert_eq(lines[1], "mmmmmmmm")
        end
    end
    -- Signs that only stay together because nothing was put between them. No line shows a mark.
    do
        local face = style.face("plain", "big", 60)
        local BREAK = "\u{200B}"
        -- A little more, because kana move closer together where nothing is between them.
        local function room(text) return style.lines(text, face, 9000, {}).widest + 10 end
        -- { text, as wide as this, the lines }
        for _, row in ipairs({
            { "ティータイムの" .. BREAK .. "好奇心旺盛な" .. BREAK .. "読書家", "ティータイムの好", { "ティータイムの", "好奇心旺盛な", "読書家" } },
            { "ティータイムの" .. BREAK .. "読書家", "ティータイムの読書家", { "ティータイムの読書家" } },
            { "ティータイムの" .. BREAK .. "読書家", "ティータ", { "ティータ", "イムの読", "書家" } },
            { "1時間" .. BREAK .. "48分", "1時間48", { "1時間", "48分" } },
            { "1時間あ48分", "1時間あ48", { "1時間あ", "48分" } },
            { "호기심 많은 독서가", "호기심 많", { "호기심", "많은", "독서가" } },
            { "Lire encore ?", "Lire encore", { "Lire", "encore\u{00A0}?" } },
            { "Lire « tout »", "Lire « tout", { "Lire", "«\u{00A0}tout\u{00A0}»" } },
        }) do
            local lines = style.lines(row[1], face, room(row[2]), {})
            assert_eq({ unpack(lines) }, row[3])
        end
    end
    -- A long word makes the headline smaller, not broken.
    do
        local widget = screen.story({ big = "Der geduldige Wochenendwanderer", says = {} }, 1236, 1648)
        assert_eq(has(widget, "Wochenendwanderer"), true)
    end
    -- What goes when the text is long, in order.
    do
        -- Up to six lines stay if there is room: German and Russian are a third longer.
        local long = ("word and more "):rep(12) .. "end."
        local widget = screen.story({ big = "Short", says = { "First.", long }, pic = STORY.form.pic }, 1236, 1648)
        assert_eq(widget.dropped, {})
        widget = screen.story({ big = "Short", says = { "First.", long .. " " .. long }, pic = STORY.form.pic }, 1236, 1648)
        assert_eq(widget.dropped, { "second" })
        widget = screen.story({ big = "Short", says = { long .. " " .. long, "Second." } }, 1236, 1648)
        assert_eq(widget.dropped, { "second", "cut" })
    end
end

-- Marks ---------------------------------------------------------------------------

local function marks(widget)
    local out = {}
    for _, item in ipairs(widget.items) do
        if item.mark then out[#out + 1] = item end
    end
    return out
end

tests["pictures: one scale, a smallest length, any number of chapters"] = function()
    -- Marks have one scale, a smallest length, and keep the longest day on its line.
    do
        local function of(rows, full)
            return marks(screen.story({ big = "x", pic = { kind = "rows", full = full, rows = rows } }, 1236, 1648))
        end
        local found = of({ { label = "Mon", 60 }, { label = "Tue", 30 }, { label = "Wed", 1 } }, 120)
        assert_near(found[1].w, 2 * found[2].w, 2)
        assert_eq(found[3].w, found[3].h)
        -- The longest day, in five sittings: the gaps don't push it over the edge.
        found = of({ { label = "Mon", 30, 20, 25, 25, 20 } }, 120)
        assert_eq(#found, 5)
        assert_eq(found[5].y, found[1].y)
        -- Longer than the longest so far: goes on below.
        found = of({ { label = "Mon", 60, 60, 60 } }, 120)
        assert_eq(found[3].y > found[1].y, true)
        assert_eq(found[3].x, found[1].x)
    end
    -- A book of any number of chapters.
    do
        for _, count in ipairs({ 1, 20, 160 }) do
            local list = {}
            for i = 1, count do list[i] = 5 + i * 7 % 30 end
            for _, size in ipairs({ { 1236, 1648 }, { 1648, 1236 } }) do
                local widget = screen.story({ size = "mid", big = "Done around 10 January", caption = CHAPTER,
                    pic = { kind = "book", marks = list, done = math.floor(count / 2), part = .5 } }, size[1], size[2])
                assert_eq(#marks(widget), count)
                assert_eq(widget.dropped, {})
                check(count .. " chapters", widget, size[1], size[2])
            end
        end
    end
end

tests["on the largest screens the page has margins and stays in the middle"] = function()
    local before = style.dpi
    style.dpi = 300
    local ok, err = pcall(function()
        local widget = screen.story(STORY.type, 1236, 1648)
        assert_near(widget.em, 30, .1)
        widget = screen.story(STORY.type, 1860, 2480)
        assert_near(widget.em, 34.5, .1)
        assert_eq({ widget.dimen.w, widget.dimen.h }, { 1860, 2480 })
        assert_eq({ widget.areas.close.y, widget.areas.close.x + widget.areas.close.w }, { 0, 1860 })
        assert_eq({ widget.areas.prev.x, widget.areas.prev.y + widget.areas.prev.h }, { 0, 2480 })
        each(2480, 1860, nil, "-margin")
    end)
    style.dpi = before
    if not ok then error(err, 0) end
end

-- Areas ---------------------------------------------------------------------------

tests["lists: pages, rows of one height, areas to tap"] = function()
    -- A long list has pages, and every row is on one of them.
    do
        local rows = {}
        for i = 1, 40 do rows[i] = { "Book " .. i, value = i .. " min" } end
        local seen, page, pages = {}, 1, nil
        repeat
            local widget = screen.list({ title = "Every book", rows = rows, page = page }, 1236, 1648)
            pages = widget.pages
            for _, row in ipairs(widget.areas.rows) do seen[#seen + 1] = row.index end
            page = page + 1
        until page > pages
        assert_eq(#seen, 40)
        for i = 1, 40 do assert_eq(seen[i], i) end
    end
    -- Rows of one height are as high as the highest, in lists of any length.
    do
        local function heights(rows, even)
            local list = {}
            for i, item in ipairs(screen.list({ title = "x", rows = rows, even = even }, 1236, 1648).areas.rows) do
                list[i] = item.dimen.h
            end
            return list
        end
        local rows = { { "One", value = "1 h" }, { "Two", value = "2 h", sub = "Finished" }, { "Three", value = "3 h" } }
        local natural, even = heights(rows), heights(rows, true)
        assert_eq(natural[2] > natural[1], true)
        for i = 1, 3 do assert_near(even[i], natural[2], 1) end
        rows[2].sub = nil
        natural, even = heights(rows), heights(rows, true)
        for i = 1, 3 do assert_near(even[i], natural[i], 1) end
        -- Headings and paragraphs can't be tapped.
        assert_eq(screen.list({ title = "x", rows = { { "Kept", kind = "head" }, { "All", kind = "text" } } },
            1236, 1648).areas.rows, nil)
    end
    -- Areas to tap.
    do
        local widget = screen.list(LIST.last, 1236, 1648)
        assert_eq(#widget.areas.rows, 3)
        assert_eq(widget.areas.rows[2].row, LIST.last.rows[2])
        assert_eq(widget.areas.next, nil)
        assert_eq(widget.areas.prev ~= nil and widget.areas.close ~= nil, true)
        widget = screen.list(LIST.month, 1236, 1648)
        assert_eq(#widget.areas.days, 31)
        local plain = {}
        for k, v in pairs(STORY.type) do plain[k] = v end
        plain.no_close = true
        widget = screen.story(plain, 1236, 1648)
        assert_eq(widget.areas.close, nil)
        assert_eq(has(widget, "×") or has(widget, "›") or has(widget, "‹"), false)
    end
end

tests["the band covers only itself and stands on the status bar"] = function()
    local widget = screen.band(BAND.band, 1236, 1648)
    assert_eq(widget.dimen.y + widget.dimen.h, 1648 - 60)
    assert_eq({ widget.dimen.x, widget.dimen.w }, { 0, 1236 })
    local bb = Blitbuffer.new(1236, 1648, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_GRAY_5)
    widget:paintTo(bb, 0, 0)
    assert_eq(bb:getPixel(600, widget.dimen.y - 1):getColor8().a, 0x55)
    assert_eq(bb:getPixel(600, 1648 - 60):getColor8().a, 0x55)
    assert_eq(bb:getPixel(5, 1648 - 61):getColor8().a, 0xFF)
    bb:free()
end

-- Fonts ---------------------------------------------------------------------------

tests["fonts are chosen for the whole page"] = function()
    assert_eq(style.family({ "Done around 10\u{00A0}January" }, { "Ivy Lane" }), "own")
    assert_eq(style.family({ "\u{2068}Žluťoučký kůň\u{2069}" }, { "Größe" }), "own")
    -- One foreign title in a small text doesn't change the page; a language does.
    assert_eq(style.family({ "71" }, { "49 pages of Война и мир, your longest sitting" }), "own")
    assert_eq(style.family({ "71" }, { "Обычная неделя" }), "serif")
    assert_eq(style.family({ "You finished Война" }, { "On 34 days." }), "own_serif")
    -- Figtree has only some of the letters of Vietnamese.
    assert_eq(style.family({ "71" }, { "Một tuần đọc sách nhiều hơn bình thường" }), "serif")
    assert_eq(style.family({ "71" }, { "49 pages of Số đỏ, your longest sitting so far" }), "own")
    assert_eq(style.family({ "本周" }, { "On 34 days." }), "own_plain")
    assert_eq(style.family({ "本周" }, { "这本书" }), "plain")
end

tests["faces have the size asked for"] = function()
    for _, px in ipairs({ 33, 42, 51, 153, 270 }) do
        assert_eq(style.face("own", "big", px).size, px)
        assert_eq(style.face("own", "small", px).size, px)
    end
end

tests["the way from KOReader's fonts to the plugin's"] = function()
    local up = ("../"):rep(32)
    assert_eq(style.path_from_fonts("/mnt/x/a.ttf"), up .. "mnt/x/a.ttf")
    assert_eq(style.path_from_fonts("plugins/p/a.ttf", "/mnt/us/koreader"), up .. "mnt/us/koreader/plugins/p/a.ttf")
end

local function copy_file(from, to)
    local input = assert(io.open(from, "rb"))
    local output = assert(io.open(to, "wb"))
    output:write(input:read("*a"))
    input:close()
    output:close()
end

tests["fonts in any folder; a missing or broken one is replaced without a word"] = function()
    local dir = DataStorage:getDataDir() .. "/other place"
    for _, name in ipairs({ "", "/fraunces", "/figtree" }) do lfs.mkdir(dir .. name) end
    copy_file(TEST_ROOT .. "/fonts/fraunces/Fraunces.ttf", dir .. "/fraunces/Fraunces.ttf")
    copy_file(TEST_ROOT .. "/fonts/figtree/Figtree.ttf", dir .. "/figtree/Figtree.ttf")
    local logger = require("logger")
    local err, logged = logger.err, 0
    logger.err = function() logged = logged + 1 end
    local ok, problem = pcall(function()
        style.set_folder(dir)
        assert_eq(style.family({ "a" }, { "b" }), "own")
        for _, file in ipairs({ "/fraunces/Fraunces.ttf", "/figtree/Figtree.ttf" }) do
            os.rename(dir .. file, dir .. "/away")
            style.set_folder(dir)
            local widget = screen.story(STORY.form, 1236, 1648)
            assert_eq(widget.family, "serif")
            check("without " .. file, widget, 1236, 1648)
            os.rename(dir .. "/away", dir .. file)
        end
        assert_eq(logged, 0)
    end)
    logger.err = err
    style.set_folder(nil)
    if not ok then error(problem, 0) end
end

return tests
