-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
A made-up month in KOReader: real books, real page turns, the real recorder, and a
clock that the test sets. The page is opened on days 1, 3, 8, 15 and 29.

Everything is checked twice:
  - The sums against the diary this test keeps of what its reader did.
  - Every screen, and every word drawn, against a second calculation: the exported
    history, fed at once into new sums and a new speed model. The plugin itself has
    fed them page by page, through saving, sleeping and restarts.
]]
local DataStorage = require("datastorage")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()
local OFFSET = 330
-- Monday, 2 March 2026.
local FIRST_DAY = 20514

-- From the shelf: short stories, a long novel, and a textbook with figures, tables and
-- code. Three books with one depth of chapters, in one language, as live_of and
-- calculate need it.
local STORIES = { name = "stories", title = "Nine Small Harbours" }
local NOVEL = { name = "novel", title = "The Estuary" }
-- Its first page is only a picture: time that counts, but no page that was read.
local TEXTBOOK = { name = "textbook", title = "Statics for Beginners", pictures = { [1] = true } }
local BOOKS = { STORIES, NOVEL, TEXTBOOK }

local function write_book(book)
    book.path = DIR .. "/e2e_" .. book.name .. ".epub"
    books[book.name](book.path)
    -- Copied to the device a few days before.
    lfs.touch(book.path, (FIRST_DAY - 4) * 86400, (FIRST_DAY - 4) * 86400)
end

-- The reader --------------------------------------------------------------------------

local diary, ui, book_now, turns, is_recording
local sittings, last_read_ts, is_mid_page, has_slept_long, deleted
-- Counted here, not asked: { [day] = { read_s, pages, books = { [name] = { read_s, pages } } } }

local function today() return math.floor((reader.wall + 60 * OFFSET - 4 * 3600) / 86400) end

local function set_clock(day_no, hour, minute)
    local wall = (FIRST_DAY + day_no - 1) * 86400 + hour * 3600 + (minute or 0) * 60 - 60 * OFFSET
    assert(wall >= reader.wall, "the clock never goes back")
    reader.wait(wall - reader.wall)
end

-- What was done in the read_s seconds until now. pages: read to their end; is_picture:
-- one that was turned, but had nothing to read.
local function note(read_s, pages, is_picture)
    if not is_recording then return end
    local start_ts = reader.wall - read_s
    -- A page belongs whole to the sitting it was opened in, also when the device
    -- slept on it for long: the next page then begins a new sitting.
    has_slept_long = has_slept_long or not last_read_ts or start_ts - last_read_ts > 600
    if has_slept_long and not is_mid_page then
        sittings[#sittings + 1] = { book = book_now.name, read_s = 0 }
        has_slept_long = false
    end
    is_mid_page = pages == 0 and not is_picture
    sittings[#sittings].read_s = sittings[#sittings].read_s + read_s
    last_read_ts = reader.wall
    local day = today()
    local entry = diary[day] or { read_s = 0, pages = 0, books = {} }
    diary[day] = entry
    local in_book = entry.books[book_now.name] or { read_s = 0, pages = 0 }
    entry.books[book_now.name] = in_book
    for _, sum in ipairs({ entry, in_book }) do sum.read_s, sum.pages = sum.read_s + read_s, sum.pages + pages end
end

-- Turns n pages. Nobody takes the same time for each.
local function read(n)
    for _ = 1, n do
        turns = turns + 1
        local seconds = 34 + turns * 7 % 11
        reader.wait(seconds)
        local is_picture = (book_now.pictures or {})[ui:getCurrentPage()]
        note(seconds, is_picture and 0 or 1, is_picture)
        reader.tap()
    end
end

-- Turning past the last page is KOReader's sign that a book ends.
local function read_to_end()
    read(ui.document:getPageCount() - ui:getCurrentPage())
    reader.wait(20)
    note(20, 0)
    reader.tap()
end

-- Stays on the last page a little.
local function stop_reading()
    reader.wait(12)
    note(12, 0)
    reader.close()
    ui, is_mid_page = nil, false
end

local function sleep(seconds)
    reader.wait(5)
    note(5, 0)
    reader.device(Event:new("Suspend"))
    reader.wait(seconds)
    reader.device(Event:new("Resume"))
end

local function restart()
    reader.stop_plugin()
    reader.start_plugin(true)
end

-- The second calculation ---------------------------------------------------------------

local kept -- what the page remembers from one time to the next, as we work it out

local function exported()
    local jsonl = require("readingprofile_jsonl")
    local path = DIR .. "/e2e.jsonl"
    assert(reader.recorder.export(path, false))
    local rows = setmetatable({}, { __index = function(t, k) t[k] = {} return t[k] end })
    for line in io.lines(path) do
        local row = assert(jsonl.decode(line))
        table.insert(rows[row.type], row)
    end
    os.remove(path)
    return rows
end

-- The open book as this test sees it: one depth of chapters, one page on screen. The story
-- of the novel ends before its notes, as long as that is where the reader is.
local function live_of(book_id)
    if not ui then return nil end
    local page, count, starts = ui:getCurrentPage(), ui.document:getPageCount(), {}
    for i, item in ipairs(ui.toc.toc) do starts[i] = item.page end
    local sizes, no, chapters, last = {}, 0, {}, count
    local known, ahead = ui.readingprofile.display.predictor.units, { units = 0, screens = 0 }
    for i, start in ipairs(starts) do
        sizes[i] = (starts[i + 1] or count + 1) - start
        if start <= page then no = i end
        if ui.toc.toc[i].title == "Notes" and page < start then last = start - 1 end
        if last == count then chapters[i] = sizes[i] end
    end
    for at = page, last do
        if known[at] then ahead = { units = ahead.units + known[at], screens = ahead.screens + 1 } end
    end
    return { book_id = book_id, ahead = ahead, page = page, page_count = count, chapter_pages = chapters, chapter_no = no,
        chapter_share = no > 0 and (page - starts[no]) / sizes[no] or 0, pages_left = last - page + 1,
        screens_left = last - page + 1, is_scrolling = false, part_pages = sizes, part_no = no }
end

local function calculate()
    local C = require("readingprofile_constants").defaults
    local classify = require("readingprofile_classify")
    local finish = require("readingprofile_finish")
    local rows = exported()
    local sums = require("readingprofile_tally").new(nil, C)
    local model = require("readingprofile_speedmodel").new(nil, nil, C)
    local open_id
    for _, name in ipairs({ "book", "layout", "coverage", "toc_snapshot", "book_event", "reader_event" }) do
        for _, row in ipairs(rows[name]) do
            sums:add(name, row)
            if name == "book" then
                model:set_language(row.id, row.text_language)
                if ui and row.title == book_now.title then open_id = row.id end
            end
        end
    end
    local at, newest = 1, nil
    for _, view in ipairs(rows.page_view) do
        while rows.prediction[at] and rows.prediction[at].page_view_id <= view.id do
            sums:add("prediction", rows.prediction[at])
            at = at + 1
        end
        sums:add("page_view", view)
        newest = view.book_id
        local units, id = classify.units(view), view.book_id
        local expected = units and units > 0 and model:expected_page_s(id, units) or nil
        local seen = classify.observation(view, expected, C, model:learning(id))
        if seen then model:update(seen) end
    end
    while rows.prediction[at] do
        sums:add("prediction", rows.prediction[at])
        at = at + 1
    end

    local snap = sums:snapshot(reader.wall, OFFSET)
    local speeds, live = {}, live_of(open_id)
    if newest and snap.langs.en and snap.langs.en.units > 0 then
        local id = open_id or newest
        local wpm, low, high = model:clean_wpm(id)
        speeds[1] = { lang = "en", wpm = wpm, low = low, high = high, learning = model:learning(id) }
    end
    local parts = { recording = true }
    if live and speeds[1] and finish.settled(snap, speeds[1], C) then
        parts.left = finish.left(live, snap, function(units, count) return model:predict(open_id, units, count).mid_s end)
        if parts.left then
            parts.day, parts.day_why = finish.day(snap, open_id, parts.left.units_left, C)
        end
    end
    return { snap = snap, parts = parts, live = live, speeds = speeds, book_id = open_id, rows = rows, C = C }
end

local function calculate_page()
    local all = calculate()
    local snap, parts, C = all.snap, all.parts, all.C
    parts.form = require("readingprofile_form").of(snap, C)
    parts.type, kept = require("readingprofile_types").of(snap, kept, C)
    if parts.day_why == "far" then parts.weeks = require("readingprofile_finish").weeks(parts.left, parts.form) end
    parts.tells = require("readingprofile_tells").of(snap, { book_id = all.book_id, speeds = all.speeds,
        adjective = parts.type and parts.type.adjective, noun = parts.type and parts.type.noun }, C)
    all.screens, kept = require("readingprofile_story").screens(snap, parts, all.live, kept, C)
    return all
end

-- The page on screen -------------------------------------------------------------------

local function window(name)
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == name then return widget end
    end
end

local function env()
    return { is_24h = not G_reader_settings:isTrue("twelve_hour_clock"),
        today = math.floor((reader.wall + 60 * OFFSET) / 86400) }
end

local function words(item, with)
    return item and require("readingprofile_phrases").text(item[1], item[2], with or env(), item[3])
end

local function expected_words(screen)
    local out = { words(screen.label) or "-", words(screen.big) }
    for _, item in ipairs(screen.says) do out[#out + 1] = words(item) end
    for _, row in ipairs(screen.rows or {}) do
        out[#out + 1] = words(row[1])
        if row[2] then out[#out + 1] = words(row[2]) end
    end
    if screen.cap then out[#out + 1] = words(screen.cap) end
    if screen.foot then out[#out + 1] = words(screen.foot) end
    return table.concat(out, "\n")
end

local function drawn_words(spec)
    local out = { spec.label or "-", spec.big or spec.title }
    for _, text in ipairs(spec.says or {}) do out[#out + 1] = text end
    for _, row in ipairs(spec.rows or {}) do
        out[#out + 1] = row[1]
        if row[2] then out[#out + 1] = row[2] end
    end
    if spec.caption then out[#out + 1] = spec.caption end
    if spec.say then out[#out + 1] = spec.say end
    return table.concat(out, "\n")
end

local opened, is_opening_on, early_day

-- The screens of each day. Both calculations use the same rules, so these are here as
-- a third look: a day without them would agree with itself, and say nothing.
local SCREENS = {
    [1] = "week more last",
    [3] = "week tell tell2 more last",
    [8] = "week tell tell2 best close more last",
    [15] = "week book tell tell2 best more last",
    [29] = "type week book tell tell2 close last",
    -- Only 23 days are left, too few for a type.
    deleted = "week book tell best close more last",
}

-- Opens the page, turns through it and compares. pictures: for docs/screenshots.
local function check_page(day_no)
    local expected = calculate_page()
    local screen = require("readingprofile_screen")
    local drawn, dropped = {}, {}
    local real = { story = screen.story, list = screen.list }
    for name, fn in pairs(real) do
        screen[name] = function(spec, ...)
            local sheet = fn(spec, ...)
            drawn[#drawn + 1] = drawn_words(spec)
            for what in pairs(sheet.dropped or {}) do dropped[#dropped + 1] = what end
            return sheet
        end
    end
    local where = "day " .. day_no
    local ok, err = pcall(function()
        if ui then
            ui:handleEvent(Event:new("ShowReadingProfile"))
        else
            require("readingprofile_profile").open({ menu = {} }, {})
        end
        reader.pump()
        local page = window("readingprofile_page")
        assert(page and page.data, where .. ": the page is open")
        local data = page.data
        assert_eq(data.snap, expected.snap, where .. ": the snapshot")
        assert_eq(data.live, expected.live, where .. ": the open book")
        assert_eq(data.parts.left, expected.parts.left, where .. ": time left")
        assert_eq(data.parts.tells, expected.parts.tells, where .. ": the tellings")
        assert_eq(data.screens, expected.screens, where .. ": the screens")
        for _ = 2, #data.screens do reader.swipe("west") end
        assert_eq(#drawn, #expected.screens, where)
        for i, item in ipairs(expected.screens) do
            assert_eq(drawn[i], expected_words(item), where .. ", screen " .. i)
            assert_eq(drawn[i]:find("[{}]"), nil, drawn[i])
            if deleted then assert_eq(drawn[i]:find(deleted.title, 1, true), nil, drawn[i]) end
        end
        assert_eq(dropped, {}, where .. ": all of it fits")
        reader.swipe("south")
        assert_eq(window("readingprofile_page"), nil)
        reader.pump()
    end)
    screen.story, screen.list = real.story, real.list
    if not ok then error(err, 0) end
    if os.getenv("E2E_PRINT") then print("== " .. where .. "\n" .. table.concat(drawn, "\n\n")) end

    -- The sums against the diary.
    local ids, sum = {}, { read_s = 0, pages = 0 }
    for i, item in ipairs(expected.screens) do ids[i] = item.id end
    assert_eq(table.concat(ids, " "), SCREENS[deleted and "deleted" or day_no], where)
    for day = FIRST_DAY, FIRST_DAY + day_no - 1 do
        local mine, entry = diary[day] or { read_s = 0, pages = 0 }, expected.snap.days[day] or { read_s = 0, pages = 0 }
        assert_near(entry.read_s, mine.read_s, 0.5, where .. ": time on day " .. day - FIRST_DAY + 1)
        assert_eq(entry.pages, mine.pages, where .. ": pages on day " .. day - FIRST_DAY + 1)
        sum.read_s, sum.pages = sum.read_s + mine.read_s, sum.pages + mine.pages
    end
    assert_near(expected.snap.totals.read_s, sum.read_s, 1, where)
    assert_eq(expected.snap.totals.pages, sum.pages, where)
    -- Nobody touched the size of the letters, so all pages of a book have the same.
    for _, book in pairs(expected.snap.books) do
        local pages, size = 0, nil
        for _, mine in ipairs(BOOKS) do
            if mine.title == book.title then size = mine.font_size end
            for _, entry in pairs(diary) do
                if mine.title == book.title and entry.books[mine.name] then pages = pages + entry.books[mine.name].pages end
            end
        end
        assert_eq(book.sizes, { { size = size, pages = pages } }, where .. ": font size of " .. book.title)
    end
    local long_enough = {}
    for _, sitting in ipairs(sittings) do
        if sitting.read_s >= 120 then long_enough[#long_enough + 1] = sitting.read_s end
    end
    assert_eq(#expected.snap.sittings, #long_enough, where .. ": sittings")
    for i, length_s in ipairs(long_enough) do
        assert_near(expected.snap.sittings[i].read_s, length_s, 0.5, where .. ": sitting " .. i)
    end
    return expected
end

-- Opens the book. The line that shows, or none, has to be the one calculated here.
-- key: which one it is on this day; false: none.
local function open(book, key)
    book_now = book
    local screen, shown = require("readingprofile_screen"), nil
    local real = screen.band
    screen.band = function(spec, ...)
        shown = spec
        return real(spec, ...)
    end
    local ok, err = pcall(function()
        local opened_ui = reader.open(book.path)
        -- After KOReader's start the line waits until the reader rests.
        if not window("readingprofile_opening") then
            reader.run_timers(2.5)
            -- After some days without the book, the text before the page is read first.
            for _ = 1, 40 do
                if not window("readingprofile_opening") then reader.run_timers(0.1) end
            end
        end
        return opened_ui
    end)
    screen.band = real
    if not ok then error(err, 0) end
    ui = err
    book.count, book.font_size = ui.document:getPageCount(), ui.document.configurable.font_size
    local where = "opening " .. book.name .. " on day " .. today() - FIRST_DAY + 1
    local line, all
    if is_recording and is_opening_on and opened[book.name] ~= today() then
        all = calculate()
        local own = all.snap.books[all.book_id]
        if shown and shown.big:find(" began ", 1, true) then
            assert_eq(own.last_day and all.snap.today - own.last_day >= 3 and not own.finished_day, true, where)
            assert_eq(key or false, false, where)
            return
        end
        if all.parts.left and not all.snap.books[all.book_id].finished_day then
            line = require("readingprofile_finish").opening(all.live, all.snap, all.parts.left, all.parts.day,
                { ts = reader.wall, utc_offset_min = OFFSET })
        end
    end
    -- The end of the book isn't known, but the line on the page has that of the chapter.
    local text = ui.readingprofile.display.page_line.text or ""
    local minutes = 60 * tonumber(text:match("(%d+) h") or 0) + tonumber(text:match("(%d+) min left in") or 0)
    -- Not a chapter that is nearly over: under five minutes.
    if all and not line and (minutes > 5 or minutes == 5 and shown and shown.big:find("^You’ll finish"))
            and not (all.snap.books[all.book_id] or {}).finished_day then
        assert_eq(shown and shown.big:gsub("\u{00A0}", " "):find("^You’ll [%a%s]+ around %d") ~= nil, true, where .. ": " .. text)
        assert_eq(window("readingprofile_opening") ~= nil, true, where)
        assert_eq(key or false, false, where)
        opened[book.name] = today()
        return
    end
    -- Before any line has come: once a day, that it is too early.
    if all and not line and not next(opened) and early_day ~= today() then
        local lang = all.snap.langs.en
        assert_eq(lang == nil or lang.reading_days < 2 or lang.units < 10000 or all.parts.left == nil, true, where)
        early_day, kept.early = today(), today()
        assert_eq(shown and { shown.big, shown.say }, { words({ "open.early" }), words({ "open.early_s" }) }, where)
        assert_eq(window("readingprofile_opening") ~= nil, true, where)
        assert_eq(key or false, false, where)
        return
    end
    if key ~= nil then assert_eq(line and line.key or false, key, where) end
    assert_eq(shown ~= nil, line ~= nil, where .. ": whether there is a line")
    assert_eq(window("readingprofile_opening") ~= nil, line ~= nil, where)
    if not line then return end

    opened[book.name] = today()
    local snap, phrases = all.snap, require("readingprofile_phrases")
    local lengths = {}
    for _, sitting in ipairs(snap.sittings) do
        if sitting.day >= snap.today - 28 and sitting.day < snap.today then lengths[#lengths + 1] = sitting.read_s end
    end
    table.sort(lengths)
    local values = { title = book.title, left_s = all.parts.left.left_s, todo = all.parts.left.chapters_left,
        percent = math.floor(100 * (all.live.page - 1) / all.live.page_count),
        usual_s = lengths[math.floor((#lengths + 1) / 2)] }
    for name, value in pairs(line.values) do values[name] = value end
    values.soon = values.day ~= nil and values.day <= snap.today + 1
    local variant
    variant, kept.said = phrases.choose("open." .. line.key, values, snap.today, kept.said)
    assert_eq(shown.big, words({ "open." .. line.key, values, variant }), where)
    local second = line.key == "left" and "open.where" or "open.s1"
    variant, kept.said = phrases.choose(second, values, snap.today, kept.said)
    assert_eq(shown.say, variant and words({ second, values, variant }), where)
    if os.getenv("E2E_PRINT") then print("== " .. where .. ": " .. line.key, shown.big, shown.say) end
end

-- The menu -----------------------------------------------------------------------------

local function menu_item(text)
    local items = {}
    ui.readingprofile:addToMainMenu(items)
    local menu = items.readingprofile.sub_item_table
    for _, list in ipairs({ menu, menu[#menu].sub_item_table_func() }) do
        for _, item in ipairs(list) do
            if (item.text or item.text_func()) == text then return item end
        end
    end
    error("no menu item " .. text, 2)
end

local function agree()
    local box
    -- The opening line may still lie over it.
    for widget in UIManager:topdown_widgets_iter() do box = box or widget.ok_callback and widget end
    assert(box, "a question")
    UIManager:close(box)
    box.ok_callback()
    reader.pump()
end

local function switch_recording(on)
    menu_item("Record my reading").callback()
    if not on then agree() end
    reader.pump()
    is_recording = on
    assert_eq(reader.recorder.is_running(), on)
end

local function switch_opening(on)
    menu_item("Show when I’ll finish, when I open a book").callback()
    is_opening_on = on
end

-- Another book than the open one, from the list.
local function delete(book)
    menu_item("Delete another book’s history…").callback()
    reader.pump()
    local page, row = window("readingprofile_page"), nil
    for _, item in ipairs(page.sheet.areas.rows) do
        if item.row and tostring(item.row[1]):find(book.title, 1, true) then row = item.dimen end
    end
    reader.tap(row.x + row.w / 2, row.y + row.h / 2)
    agree()
    -- The speed is learned again, from what is left. All this time lies over the book.
    for _ = 1, 40 do
        if reader.recorder.profile() then break end
        reader.run_timers(1)
    end
    reader.swipe("south")
    reader.pump()
    assert_eq(window("readingprofile_page"), nil)

    deleted = book
    for _, entry in pairs(diary) do
        local gone = entry.books[book.name]
        if gone then entry.read_s, entry.pages = entry.read_s - gone.read_s, entry.pages - gone.pages end
        entry.books[book.name] = nil
    end
    for i = #sittings, 1, -1 do
        if sittings[i].book == book.name then table.remove(sittings, i) end
    end
    -- What the page remembers about it goes, too; and the longest sitting, as it may
    -- have been in that book.
    kept.still = nil
    for _, rows in pairs(exported()) do
        for _, row in ipairs(rows) do assert(row.title ~= book.title, "the title is gone") end
    end
end

local function log_of(fn)
    local lines, real = {}, logger.warn
    logger.warn = function(...)
        local line = table.concat({ ... }, " ")
        if line:find("ReadingProfile", 1, true) then lines[#lines + 1] = line else real(...) end
    end
    local ok, err = pcall(fn)
    logger.warn = real
    if not ok then error(err, 0) end
    assert_eq(#lines, 0, table.concat(lines, "\n"))
end

local function month()
    for _, book in ipairs(BOOKS) do
        write_book(book)
        require("docsettings"):open(book.path):purge()
    end
    diary, kept, turns, sittings, opened = {}, {}, 0, {}, {}
    early_day = nil
    last_read_ts, is_mid_page, has_slept_long = nil, false, false
    is_recording, is_opening_on, deleted = true, true, nil
    reader.utc_offset_min = OFFSET
    reader.wall = (FIRST_DAY - 1) * 86400
    G_reader_settings:saveSetting("end_document_action", "nothing")
    G_reader_settings:delSetting("twelve_hour_clock")
    reader.start_plugin()
    G_reader_settings:saveSetting("readingprofile", { line_hint = true, installed = true })

    -- Day 1: two sittings, the page opened in the second.
    set_clock(1, 20, 40)
    open(STORIES)
    read(8)
    stop_reading()
    set_clock(1, 21, 30)
    open(STORIES)
    read(6)
    check_page(1)
    stop_reading()

    -- Day 2: asleep for eight minutes on a page, then further on.
    restart()
    set_clock(2, 21, 15)
    open(STORIES)
    read(9)
    sleep(8 * 60)
    read(5)
    stop_reading()

    -- Day 3: opened after reading.
    restart()
    set_clock(3, 21, 40)
    open(STORIES)
    read(12)
    check_page(3)
    stop_reading()

    -- Day 4: off. Day 5: past midnight, which still is day 5.
    restart()
    set_clock(5, 23, 50)
    open(STORIES)
    read(16)
    stop_reading()

    -- Day 6: to the end of the book.
    set_clock(6, 21, 20)
    open(STORIES)
    read_to_end()
    stop_reading()

    -- Day 7: the next book, on the same evening after a pause and on a quiet day.
    restart()
    set_clock(7, 22, 10)
    open(NOVEL)
    read(12)
    stop_reading()

    -- Day 8: opened from the file browser, after reading.
    set_clock(8, 21, 0)
    open(NOVEL)
    read(15)
    stop_reading()
    reader.wait(60)
    check_page(8)

    -- Days 9 to 14. On day 10 the line goes to the top, on day 11 nothing is recorded,
    -- on day 12 there are 40 minutes of sleep between two sittings.
    local LINES = { [9] = "left", [10] = false, [14] = "left" }
    for day = 9, 14 do
        restart()
        set_clock(day, 21, 5 * (day % 4))
        open(NOVEL, LINES[day])
        if day == 10 then menu_item("Time left in the chapter: left").sub_item_table[2].callback() end
        if day == 11 then switch_recording(false) end
        read(day == 12 and 8 or 13 + day % 3)
        if day == 11 then switch_recording(true) end
        if day == 12 then
            sleep(40 * 60)
            read(7)
        end
        if day == 9 then switch_opening(false) end
        if day == 10 then switch_opening(true) end
        if day == 13 then G_reader_settings:saveSetting("twelve_hour_clock", true) end
        stop_reading()
    end

    restart()
    set_clock(15, 21, 10)
    open(NOVEL)
    read(14)
    check_page(15)
    stop_reading()

    -- Day 16: off.
    for day = 17, 28 do
        restart()
        set_clock(day, 21, 5 * (day % 4))
        -- Every third evening is for the textbook.
        open(day % 3 == 0 and TEXTBOOK or NOVEL)
        read(14 + day % 3)
        stop_reading()
    end

    restart()
    set_clock(29, 21, 0)
    open(NOVEL, "around")
    read(3)
    check_page(29)

    -- The first book is deleted. What is left is what the others alone give.
    delete(STORIES)
    check_page(29)
    stop_reading()
end

return {
    ["a month of reading"] = function()
        -- The other tests go on in the same KOReader.
        local before, names = {}, { "end_document_action", "twelve_hour_clock" }
        for _, name in ipairs(names) do before[name] = G_reader_settings:readSetting(name) end
        local offset = reader.utc_offset_min
        local ok, err = pcall(log_of, month)
        for _, name in ipairs(names) do
            if before[name] == nil then
                G_reader_settings:delSetting(name)
            else
                G_reader_settings:saveSetting(name, before[name])
            end
        end
        local is_closed, close_err = pcall(reader.stop_plugin)
        reader.utc_offset_min = offset
        for _, book in ipairs(BOOKS) do os.remove(book.path) end
        if not ok then error(err, 0) end
        if not is_closed then error(close_err, 0) end
    end,
}
