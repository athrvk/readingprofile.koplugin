-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The profile page in KOReader's own windows: turning, tapping, turning the device,
-- the lists against the snapshot, pictures, and deleting.
local DataStorage = require("datastorage")
local Event = require("ui/event")
local Key = require("device/key")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()
local FIXTURES = { "day0", "day1", "day3", "week1", "week2", "week4", "quiet", "full", "done" }

local made = {}
local function open(name)
    if not made[name] then
        made[name] = DIR .. "/page_" .. name .. ".epub"
        books[name](made[name])
    end
    return reader.open_new(made[name])
end

local function read(n, seconds)
    for _ = 1, n do
        reader.wait(seconds or 30)
        reader.swipe("west")
    end
end

local function start(keep, prepare)
    local recorder = reader.start_plugin(keep, prepare)
    G_reader_settings:saveSetting("readingprofile", { line_hint = true, installed = true, opening = false })
    return recorder
end

local function fixture(name) return dofile(TEST_ROOT .. "/tests/fixtures/profile/" .. name .. ".lua") end

local function page()
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == "readingprofile_page" then return widget end
    end
end

local function top() return UIManager:getTopmostVisibleWidget() end

local function key(name)
    reader.input(Event:new("KeyPress", Key:new(name, {})))
end

local function touch(area) reader.tap(area.x + area.w / 2, area.y + area.h / 2) end

-- The middle of the screen, a little to the right: nothing to tap there but the page.
local function tap_side(is_back) reader.tap(Screen:getWidth() * (is_back and .1 or .9), Screen:getHeight() * .72) end

-- Every text on the sheet, in one string.
local function texts_of(rows)
    local list = {}
    for i, row in ipairs(rows) do
        list[i] = row == "gap" and "-" or row[1] .. (row.value and " = " .. row.value or "")
            .. (row.sub and " (" .. row.sub .. ")" or "")
    end
    return (table.concat(list, "\n"):gsub("\194\160", " "):gsub("\226\129[\166-\169]", ""))
end

local function rows_now() return texts_of(page():view().spec.rows) end

local function tap_row(label)
    for _, item in ipairs(page().sheet.areas.rows) do
        if item.row and item.row ~= "gap" and item.row[1] == label then
            touch(item.dimen)
            return
        end
    end
    error("no row " .. label .. " in\n" .. rows_now(), 2)
end

-- Opens the page on a fixture, as if the book in it was open.
local function show_fixture(name, ui)
    local f = fixture(name)
    local profile = require("readingprofile_profile")
    local recorder = reader.recorder
    local kept_now
    recorder.keep = function(kept) kept_now = kept return true end
    local real = profile.load
    profile.load = function()
        local ts = f.snap.today * 86400 + 22 * 3600
        return profile.add_texts({ snap = f.snap, kept = f.kept, parts = f.parts, live = f.live, book_id = f.live
            and f.live.book_id, now_ts = ts, offset = 0, env = { gettext = function(text) return text end,
            is_24h = true, today = f.snap.today } })
    end
    local window = profile.open(ui, {})
    profile.load = real
    reader.pump()
    return window, f, function() return kept_now end
end

local function menu_of(ui)
    local items = {}
    ui.readingprofile:addToMainMenu(items)
    return items.readingprofile.sub_item_table
end

local function item_of(menu, text)
    local function find(items)
        for _, item in ipairs(items) do
            if (item.text or item.text_func()) == text then return item end
            local list = item.sub_item_table_func and item.sub_item_table_func() or item.sub_item_table
            local inside = list and find(list)
            if inside then return inside end
        end
    end
    return find(menu) or error("no menu item " .. text, 2)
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
    return lines
end

local function close_messages()
    for _ = 1, 5 do
        local widget = top()
        if not widget or widget.name or not widget.text or widget.ok_callback then return end
        UIManager:close(widget)
    end
    reader.pump()
end

local function views_in_file()
    local rows = reader.rows()
    return #rows.page_view, #rows.book
end

return {
    ["every made-up moment turns to its end and back, by touch and by key"] = function()
        start()
        local ui = open("stories")
        for _, name in ipairs(FIXTURES) do
            local window, f, kept = show_fixture(name, ui)
            local count = #f.screens
            assert_eq(#window.data.screens, count, name)
            assert_eq(kept() ~= nil, true, "what was said is kept once the page is drawn")
            local ways = { { function() tap_side() end, function() tap_side(true) end },
                { function() reader.swipe("west") end, function() reader.swipe("east") end },
                { function() key("RPgFwd") end, function() key("RPgBack") end } }
            -- All three with the first one; then a swipe is enough.
            if name ~= FIXTURES[1] then ways = { ways[2] } end
            for _, way in ipairs(ways) do
                way[2]()
                assert_eq(window:view().at, 1, "nothing before the first")
                for at = 2, count do
                    way[1]()
                    assert_eq({ window:view().at, window.data.screens[at].id }, { at, f.screens[at][1] }, name)
                end
                if window.data.screens[count].id == "last" then reader.swipe("west") else way[1]() end
                assert_eq(window:view().at, count, "nothing after the last")
                for _ = 2, count do reader.swipe("east") end
            end
            -- The arrows beside "1 of 7".
            touch(window.sheet.areas.next)
            assert_eq(window:view().at, 2)
            touch(window.sheet.areas.prev)
            assert_eq(window:view().at, 1)
            reader.swipe("south")
            assert_eq(page(), nil)
        end
        reader.stop_plugin()
    end,

    ["right to left, taps and swipes are mirrored"] = function()
        start()
        local ui = open("poems")
        local Bidi = require("ui/bidi")
        local mirrored, flip = Bidi.mirroredUILayout, Bidi.flipDirectionIfMirroredUILayout
        Bidi.mirroredUILayout = function() return true end
        Bidi.flipDirectionIfMirroredUILayout = function(way)
            return ({ west = "east", east = "west" })[way] or way
        end
        local ok, err = pcall(function()
            local window = show_fixture("week4", ui)
            tap_side(true)
            assert_eq(window:view().at, 2)
            reader.swipe("east")
            assert_eq(window:view().at, 3)
            tap_side()
            reader.swipe("west")
            assert_eq(window:view().at, 1)
            key("RPgFwd")
            assert_eq(window:view().at, 2, "a key means what is printed on it")
        end)
        Bidi.mirroredUILayout, Bidi.flipDirectionIfMirroredUILayout = mirrored, flip
        if not ok then error(err, 0) end
        reader.stop_plugin()
    end,

    ["ways out: the cross, Back and a swipe down, one list at a time"] = function()
        start()
        local ui = open("nested")
        local outs = { function() touch(page().sheet.areas.close) end, function() key("Back") end,
            function() reader.swipe("south") end }
        for _, out in ipairs(outs) do
            local window = show_fixture("week4", ui)
            for _ = 2, #window.data.screens do reader.swipe("west") end
            tap_row("All details")
            tap_row("Every book")
            assert_eq(#window.views, 3)
            out()
            assert_eq({ #window.views, window:view().spec.title }, { 2, "All details" })
            out()
            assert_eq(window:view().at, #window.data.screens)
            out()
            assert_eq({ page() == nil, window.sheet == nil, window.data == nil }, { true, true, true }, "all is free")
            assert_eq(top() == ui, true, "the book is there again")
        end
        reader.stop_plugin()
    end,

    ["the book below keeps its page, and turns with the device"] = function()
        start()
        local ui = open("hindi")
        read(3)
        local at = ui:getCurrentPage()
        local window = show_fixture("week4", ui)
        local before = Screen:getRotationMode()
        for i = 1, #window.data.screens do
            for _, mode in ipairs({ 1, 2, 3, 0 }) do
                reader.device(Event:new("SetRotationMode", mode))
                assert_eq({ Screen:getRotationMode(), window:view().at }, { mode, i })
                assert_eq({ window.dimen.w, window.dimen.h }, { Screen:getWidth(), Screen:getHeight() })
                assert_eq({ ui.view.dimen.w, ui.view.dimen.h }, { Screen:getWidth(), Screen:getHeight() })
            end
            reader.swipe("west")
        end
        reader.device(Event:new("SetRotationMode", 1))
        touch(window.sheet.areas.close)
        assert_eq(page(), nil, "the cross is where it is drawn")
        reader.device(Event:new("SetRotationMode", before))
        assert_eq(ui:getCurrentPage(), at, "the taps were ours")
        reader.stop_plugin()
    end,

    ["the lists say what the snapshot says"] = function()
        start()
        local ui = open("arabic")
        local window, f = show_fixture("week4", ui)
        local snap = f.snap
        for _ = 2, #window.data.screens do reader.swipe("west") end
        tap_row("All details")
        assert_eq(rows_now(), "This book\nEvery book\nMonth by month\nDay by day\nIn total")

        tap_row("In total")
        local totals = snap.totals
        local short = function(s) return (require("readingprofile_phrases").short(s, {}):gsub("\194\160", " ")) end
        assert_eq(rows_now(), ("Time = %s\nPages = %d\nDays read = %d\n-\nBooks = %d\nBooks finished = %d\n-\nStarted = 24 November")
            :format(short(totals.read_s), totals.pages, totals.reading_days, totals.books, totals.finished))
        key("Back")

        tap_row("This book")
        local book = snap.books[1]
        assert_eq(rows_now(), ("This sitting = 24 min, 11 pages\nToday = %s, %d pages\nIn total = %s, %d pages\n-\nDays read = %d\nA day = %s\nA page = %s\n-\n"
            .. "Started = 24 November\nLast read = 22 December\nTime left = about %s\n-\n"
            .. "Highlights and notes = 0\nWords looked up = 0"):format("24 min", 11, short(book.read_s), book.pages,
            book.reading_days, short(book.read_s / book.reading_days), short(book.read_s / book.pages),
            (require("readingprofile_phrases").rough(f.parts.left.left_s, {}):gsub("\194\160", " "))))
        key("Back")

        tap_row("Every book")
        assert_eq(rows_now(), "Made-up Book 1 = " .. short(book.read_s))
        tap_row("Made-up Book 1")
        assert_eq(#window.views, 4)
        key("Back")
        key("Back")

        tap_row("Day by day")
        local days, sum = 0, 0
        for _, entry in pairs(snap.days) do
            if entry.read_s > 0 then days, sum = days + 1, sum + entry.read_s end
        end
        local spec = window:view().spec
        assert_eq({ #spec.rows, sum }, { days, totals.read_s })
        assert_eq(texts_of({ spec.rows[1] }), "Tue, 22 December = 24 min")
        tap_row(spec.rows[1][1])
        assert_eq(rows_now(), "21:30 = 24 min, 11 pages (Made-up Book 1)\n-\nIn total = 24 min, 11 pages")
        key("Back")
        -- More days than fit: the list turns its own pages.
        local pages = window:view().pages
        assert_eq(pages > 1, true)
        for _ = 1, pages + 1 do key("RPgFwd") end
        assert_eq(window:view().page, pages)
        key("Back")

        tap_row("Month by month")
        assert_eq(rows_now(), "December 2026 = " .. short(snap.months["2026-12"].read_s)
            .. "\nNovember 2026 = " .. short(snap.months["2026-11"].read_s))
        tap_row("December 2026")
        local view = window:view()
        assert_eq(rows_now(), ("Days read = %d\nIn total = %s"):format(snap.months["2026-12"].reading_days,
            short(snap.months["2026-12"].read_s)))
        assert_eq({ view.spec.month.first, view.spec.month.days, view.spec.month.marks[22] }, { 2, 31, 24 * 60 },
            "1 December 2026 is a Tuesday")
        key("RPgBack")
        assert_eq(window:view().spec.title, "November 2026")
        key("RPgFwd")
        key("RPgFwd")
        assert_eq({ window:view().spec.title, #window.views }, { "December 2026", 4 })
        touch(window.sheet.areas.days[11])
        assert_eq(rows_now():match("^[^\n]*"):find("Book 1") ~= nil, true, "a day opens its sittings")
        reader.stop_plugin()
    end,

    ["a cursor reaches everything without touch"] = function()
        start()
        local ui = open("main")
        local window = show_fixture("week4", ui)
        for _ = 2, #window.data.screens do window:onTurn(1) end
        window:onMoveFocus(1)
        reader.pump()
        window:onUseFocus()
        assert_eq(window:view().spec.title, "All details")
        window:onMoveFocus(-1)
        assert_eq(window.focus, 5, "from the bottom")
        window:onMoveFocus(1)
        window:onUseFocus()
        assert_eq(window:view().spec.title, "In total")
        reader.stop_plugin()
    end,

    ["pictures: every screen but the last ones, without titles, also at night"] = function()
        start()
        local ui = open("long_title")
        local folder = DIR .. "/pictures"
        G_reader_settings:saveSetting("screenshot_dir", folder)
        local screen = require("readingprofile_screen")
        local window, f = show_fixture("week4", ui)
        for _ = 2, #window.data.screens do reader.swipe("west") end
        local texts, story, signs = {}, screen.story, 0
        screen.story = function(spec, ...)
            texts[#texts + 1] = table.concat({ spec.big, unpack(spec.says) }, "\n")
            local sheet = story(spec, ...)
            if sheet.areas.close or sheet.areas.next then signs = signs + 1 end
            return sheet
        end
        Screen:toggleNightMode()
        tap_row("Save these pages as pictures")
        reader.run_timers(1)
        for _ = 1, 10 do reader.run_timers(1) end
        Screen:toggleNightMode()
        screen.story = story
        local files = {}
        for name in lfs.dir(folder) do
            if name:match("%.png$") then files[#files + 1] = folder .. "/" .. name end
        end
        assert_eq({ #files, #texts, signs }, { #f.screens - 1, #f.screens - 1, 0 })
        assert_eq(table.concat(texts, "\n"):find("Made%-up"), nil, "no title")
        local said = top().text:gsub("\226\129[\166-\169]", "")
        assert_eq(said:find(folder, 1, true) ~= nil, true, said)
        local picture = require("ui/renderimage"):renderImageFile(files[1])
        assert_eq(picture:getPixel(2, 2):getColor8().a, 255, "white paper, though it is night")
        picture:free()
        close_messages()

        -- A folder that can't be written to.
        G_reader_settings:saveSetting("screenshot_dir", "/proc")
        tap_row("Save these pages as pictures")
        for _ = 1, 10 do reader.run_timers(1) end
        assert_eq(top().text:find("couldn't be saved") ~= nil, true, top().text)
        G_reader_settings:delSetting("screenshot_dir")
        reader.stop_plugin()
    end,

    ["opened from the menu, by gesture, and without a book"] = function()
        -- From the menu and by gesture, with the real recorder.
        do
            start()
            local ui = open("no_title")
            read(12, 40)
            item_of(menu_of(ui), "Open my profile").callback()
            reader.pump()
            assert_eq(page().data.screens[1].big[1], "first.big")
            assert_eq(page().data.snap.totals.pages > 5, true)
            reader.swipe("south")
            ui:handleEvent(Event:new("ShowReadingProfile"))
            reader.pump()
            assert_eq(page() ~= nil, true)
            reader.swipe("south")
            item_of(menu_of(ui), "What is recorded").callback()
            reader.pump()
            assert_eq(rows_now():find("Never sent\nThe plugin does not use the network.", 1, true) ~= nil, true)
            key("Back")
            assert_eq(page(), nil)
            reader.stop_plugin()
        end
        -- Nothing recorded yet, and without a book.
        do
            start()
            local profile = require("readingprofile_profile")
            local ui = { menu = {} }
            profile.open(ui, {})
            reader.pump()
            assert_eq(page().data.screens[1].id, "day0")
            while page():view().at < #page().data.screens do reader.swipe("west") end
            tap_row("All details")
            assert_eq(rows_now(), "In total")
            key("Back")
            key("Back")
            assert_eq(page(), nil)
            reader.stop_plugin()
        end
    end,

    ["busy: it says so, asks again, and stops asking when it is closed"] = function()
        local recorder = start()
        local ui = open("mixed")
        local real, asked = recorder.profile, 0
        recorder.profile = function() asked = asked + 1 return nil, "busy" end
        local lines = log_of(function()
            require("readingprofile_profile").open(ui, {})
            reader.pump()
            assert_eq(page():view().spec.say, "One moment. Your history is being read again.")
            tap_side()
            reader.run_timers(2)
            assert_eq(asked, 2)
            reader.swipe("south")
            reader.run_timers(5)
            assert_eq({ asked, page() }, { 2, nil })
            require("readingprofile_profile").open(ui, {})
            reader.pump()
            recorder.profile = real
            reader.run_timers(2)
            assert_eq(page():view().at, 1)
        end)
        assert_eq(#lines, 0, table.concat(lines, "\n"))
        reader.stop_plugin()
    end,

    ["a failure closes the page and is one line in the log, without titles"] = function()
        local recorder = start()
        local ui = open("stories")
        local profile = require("readingprofile_profile")
        local screen = require("readingprofile_screen")
        local function fails(what, fn)
            local lines = log_of(function()
                fn()
                reader.pump()
                reader.run_timers(1)
            end)
            assert_eq(page(), nil, what)
            assert_eq(#lines, 1, what .. ": " .. table.concat(lines, "\n"))
            assert_eq(lines[1]:find("secret"), nil, lines[1])
        end
        local function broken() error("secret title /mnt/secret") end
        local real = recorder.profile
        recorder.profile = function() return nil, "error" end
        fails("no history", function() profile.open(ui, {}) end)
        recorder.profile = broken
        fails("profile() raises", function() profile.open(ui, {}) end)
        recorder.profile = real
        local story = screen.story
        fails("a screen can't be made", function()
            show_fixture("week4", ui)
            screen.story = broken
            reader.swipe("west")
        end)
        screen.story = story
        fails("a screen can't be drawn", function()
            local window = show_fixture("week4", ui)
            window.sheet.paintTo = broken
            UIManager:setDirty(window, "full")
        end)
        assert_eq(top() == ui, true)
        read(1)
        reader.stop_plugin()
    end,

    ["deleting asks first and names the book; this one, another one, everything"] = function()
        -- Deleting asks first; this book, another one, everything.
        do
            start()
            open("poems")
            read(6, 60)
            reader.close()
            local ui = open("many")
            read(6, 60)
            local menu = menu_of(ui)
            local function box() return top() end
            -- As ConfirmBox does it.
            local function agree()
                local question = box()
                question.ok_callback()
                if not question.keep_dialog_open then UIManager:close(question) end
                reader.pump()
            end
            local function cancel()
                box().cancel_callback()
                UIManager:close(box())
                reader.pump()
            end

            reader.recorder.profile()
            local before = { views_in_file() }
            assert_eq(before[1] > 6, true)
            item_of(menu, "Delete this book’s history…").callback()
            reader.pump()
            assert_eq(box().text:find("can’t be undone") ~= nil, true, box().text)
            cancel()
            assert_eq({ views_in_file() }, before, "Cancel deletes nothing")

            item_of(menu, "Delete this book’s history…").callback()
            agree()
            close_messages()
            local _, left = views_in_file()
            assert_eq(left <= 2, true)
            local snap
            for _ = 1, 20 do
                local history = reader.recorder.profile()
                if history then snap = history.snap break end
                reader.run_timers(1)
            end
            local with_time = 0
            for _, book in pairs(snap.books) do
                if book.read_s > 0 then with_time = with_time + 1 end
            end
            assert_eq(with_time, 1, "only the other one is left")

            item_of(menu, "Delete another book’s history…").callback()
            reader.pump()
            assert_eq(page():view().spec.title, "Delete a book’s history")
            touch(page().sheet.areas.rows[1].dimen)
            assert_eq(box().ok_callback ~= nil, true, "a question")
            agree()
            for _ = 1, 5 do reader.run_timers(1.5) end
            assert_eq(#page():view().spec.rows <= 1, true, "the list is made again")
            reader.swipe("south")

            item_of(menu, "Delete all history…").callback()
            reader.pump()
            cancel()
            item_of(menu, "Delete all history…").callback()
            reader.pump()
            agree()
            close_messages()
            assert_eq({ (views_in_file()) }, { 0 })
            item_of(menu_of(ui), "Open my profile").callback()
            for _ = 1, 5 do reader.run_timers(1.5) end
            assert_eq(page().data.screens[1].id, "day0")
            reader.stop_plugin()
        end
        -- The question names the book, also one without a title.
        do
            start()
            local ui = open("poems")
            read(2)
            local plugin = ui.readingprofile
            local function question(id, title)
                plugin:askDeleteBook(id, { title = title, read_s = 600, reading_days = 1 }, function() end)
                local text = top().text
                UIManager:close(top())
                return text:match("about (.-)%?")
            end
            local mine = plugin.recorder.book_id
            assert_eq(question(mine + 1, "Eight Tides"), "“Eight Tides”")
            for _, title in ipairs({ false, "" }) do
                assert_eq(question(mine, title or nil), "this book")
                assert_eq(question(mine + 1, title or nil), "a book without a title")
            end
            reader.stop_plugin()
        end
    end,

    ["Copy first comes back to the question, also when it can't be saved"] = function()
        local recorder = start()
        local ui = open("nested")
        read(4)
        G_reader_settings:saveSetting("home_dir", DIR)
        local menu = menu_of(ui)
        local real, asked = recorder.export, {}
        recorder.export = function(path, share_safe)
            asked[#asked + 1] = share_safe
            return false, "write_failed"
        end
        item_of(menu, "Delete all history…").callback()
        reader.pump()
        local question = top()
        local copy = question.other_buttons[1][1]
        copy.callback()
        assert_eq(top().text, "The file couldn't be saved. Is there enough free space?")
        close_messages()
        assert_eq({ asked, UIManager:isWidgetShown(question) }, { { false }, true })
        UIManager:close(question)
        recorder.export = real
        reader.pump()
        assert_eq(views_in_file() > 0, true, "nothing was deleted")
        G_reader_settings:delSetting("home_dir")
        reader.stop_plugin()
    end,

    ["after installing it says once what it notes"] = function()
        start()
        G_reader_settings:delSetting("readingprofile")
        open("hindi")
        assert_eq(top().text:find("^Reading profile is on%. It notes") ~= nil, true)
        reader.tap()
        assert_eq(top().text ~= nil, true, "a stray tap doesn't answer it")
        local box = top()
        box.cancel_callback()
        UIManager:close(box)
        reader.pump()
        assert_eq(page():view().spec.title, "What is recorded")
        reader.close()
        local ui = open("hindi")
        assert_eq(top() == ui, true)
        reader.stop_plugin()
    end,

    ["after installing it says nothing while nothing can be recorded"] = function()
        start()
        reader.stop_plugin()
        os.remove(reader.db_path)
        os.remove(reader.db_path .. "-wal")
        os.remove(reader.db_path .. "-shm")
        -- A database, but somebody else's.
        local conn = require("lua-ljsqlite3/init").open(reader.db_path)
        conn:exec("CREATE TABLE notes (text TEXT)")
        conn:close()
        local real = logger.warn
        logger.warn = function() end
        local ok, err = pcall(function()
            reader.start_plugin(true)
            G_reader_settings:delSetting("readingprofile")
            local ui = open("arabic")
            assert_eq(top() == ui, true, "no box: " .. tostring(top().text or top().name))

            -- The page says why it can't open, and so does deleting.
            item_of(menu_of(ui), "Open my profile").callback()
            reader.pump()
            assert_eq(page(), nil)
            assert_eq(top().text:find("isn't one this plugin can read", 1, true) ~= nil, true, tostring(top().text))
            close_messages()
            assert_eq(top() == ui, true, "one message")
            for _, name in ipairs({ "Delete this book’s history…", "Delete another book’s history…" }) do
                item_of(menu_of(ui), name).callback()
                reader.pump()
                assert_eq({ page(), top().text:find("isn't one this plugin can read", 1, true) ~= nil }, { nil, true }, name)
                close_messages()
            end
        end)
        logger.warn = real
        reader.close()
        os.remove(reader.db_path)
        reader.stop_plugin()
        if ok then
            reader.start_plugin(true)
            open("arabic")
            ok, err = pcall(assert_eq, tostring(top().text):find("^Reading profile is on") ~= nil, true, "once it is mended")
            reader.stop_plugin()
        end
        if not ok then error(err, 0) end
    end,

    ["deleting: a message while it works, one afterwards, and the reason if it fails"] = function()
        local recorder = start()
        local ui = open("long_title")
        read(4, 60)
        local menu = menu_of(ui)
        local real, painted = recorder.forget, nil
        local function delete(name, ...)
            local answer = { ... }
            recorder.forget = function()
                painted = top().text
                return unpack(answer)
            end
            item_of(menu, name).callback()
            reader.pump()
            local question = top()
            question.ok_callback()
            UIManager:close(question)
            reader.pump()
            assert_eq(painted, "Deleting…")
            local said = {}
            for widget in UIManager:topdown_widgets_iter() do
                if widget.text and widget ~= question and widget.name ~= "ReaderUI" then said[#said + 1] = widget.text end
            end
            close_messages()
            return said
        end
        local left = "It was deleted, but an old file couldn't be cleaned up. Please delete once more after restarting KOReader."
        local full = "There isn't enough free space on this device. Nothing was changed."
        for name, done in pairs({ ["Delete this book’s history…"] = "What was recorded about this book was deleted.",
            ["Delete all history…"] = "Your reading history was deleted. Copies you saved yourself are still there." }) do
            assert_eq(delete(name, true), { done })
            assert_eq(delete(name, true, "files_left"), { left }, name)
            assert_eq(delete(name, false, "full"), { full }, name)
        end

        -- Other plugins must not go on showing a title that is gone.
        local api, cleared = require("readingprofile_api"), 0
        local clear = api.clear
        api.clear = function() cleared = cleared + 1 end
        delete("Delete all history…", true)
        delete("Delete all history…", true, "files_left")
        delete("Delete all history…", false, "full")
        api.clear, recorder.forget = clear, real
        assert_eq(cleared, 2)
        reader.stop_plugin()
    end,

    ["a missing text or an unknown problem doesn't break the menu"] = function()
        local recorder = start()
        local ui = open("no_title")
        local phrases = require("readingprofile_phrases")
        local text, is_running = phrases.text, recorder.is_running
        phrases.text = function() end
        recorder.is_running = function() return false, "something new" end
        local ok, err = pcall(function()
            local function check(menu)
                for _, item in ipairs(menu) do
                    assert_eq(type(item.text or item.text_func()), "string")
                    if item.sub_item_table then check(item.sub_item_table) end
                    if item.sub_item_table_func then check(item.sub_item_table_func()) end
                end
                return menu
            end
            check(menu_of(ui))
            item_of(menu_of(ui), "menu.record").callback()
            assert_eq(type(top().text), "string")
            UIManager:close(top())
        end)
        phrases.text, recorder.is_running = text, is_running
        reader.stop_plugin()
        if not ok then error(err, 0) end
    end,

    ["in Tools, below the reading statistics; the reader's own order wins"] = function()
        start()
        local ui = open("mixed")
        local plugin, sorter = ui.readingprofile, require("ui/menusorter")
        local order = require("ui/elements/reader_menu_order")
        local real, own = order.tools, sorter.readMSSettings
        local function place(tools, users)
            order.tools = tools
            sorter.readMSSettings = function() return users or {} end
            plugin:findPlace()
            plugin:findPlace()
            return tools and table.concat(tools, " ")
        end
        local line = "----------------------------"
        local ok, err = pcall(function()
            assert_eq(table.concat(real, " "):find("statistics readingprofile", 1, true) ~= nil, true)
            assert_eq(place({ "a", "statistics", "b", line, "more_tools" }),
                "a statistics readingprofile b " .. line .. " more_tools")
            assert_eq(place({ "a", line, "more_tools" }), "a readingprofile " .. line .. " more_tools")
            assert_eq(place({ "a" }), "a readingprofile")
            assert_eq(place(nil), nil)
            for name, users in pairs({ main = { main = { "readingprofile" } },
                off = { ["KOMenu:disabled"] = { "readingprofile" } } }) do
                assert_eq(place({ "statistics" }, users), "statistics", name)
            end
        end)
        order.tools, sorter.readMSSettings = real, own
        if not ok then error(err, 0) end

        -- KOReader's own sorting: nobody is lost and nothing is new.
        local function sorted(users)
            local warn = logger.warn
            logger.warn = function() end -- about all the menus that aren't here
            local items = { ["KOMenu:menu_buttons"] = {}, tools = { text = "Tools" }, more_tools = { text = "More tools" },
                main = { text = "Main" },
                statistics = { text = "Reading statistics" }, profiles = { text = "Profiles" },
                other = { text = "Other", sorting_hint = "tools" } }
            plugin:addToMainMenu(items)
            local list = {}
            for key, value in pairs(order) do list[key] = value end
            for key, value in pairs(users or {}) do list[key] = value end
            local names = {}
            local function walk(menu, name)
                for _, item in ipairs(menu) do
                    if item.id == "readingprofile" or item.id == "other" or item.id == "statistics" then
                        names[#names + 1] = name .. ">" .. item.text
                    end
                    if item.sub_item_table and item.id ~= "readingprofile" then walk(item.sub_item_table, item.id) end
                end
            end
            local tabs = sorter:sort(items, list)
            logger.warn = warn
            for _, tab in ipairs(tabs) do walk(tab, tab.id) end
            return names
        end
        assert_eq(sorted(), { "tools>Reading statistics", "tools>Reading profile", "tools>Other" })
        assert_eq(sorted({ tools = { "other", "statistics", "more_tools" } }),
            { "tools>Other", "tools>Reading statistics", "tools>Reading profile" }, "a list without us: at its end")
        reader.stop_plugin()
    end,

    ["actions for gestures: the page, the time left, the chapter's end on and off"] = function()
        start()
        local ui = open("stories")
        read(4)
        local Dispatcher = require("dispatcher")
        local function run(name)
            Dispatcher:execute({ [name] = true })
            reader.pump()
        end
        run("readingprofile_left")
        assert_eq(top().text, "It’s too early to say how long this book will take. Read on for a few days.")
        close_messages()

        local display = require("readingprofile_display")
        local seen = {}
        for _, from in ipairs({ "page", "bar" }) do
            ui.readingprofile:setPlace(from)
            for _ = 1, 2 do
                run("readingprofile_bar")
                seen[#seen + 1] = display.place()
            end
        end
        assert_eq(seen, { "off", "page", "off", "bar" })
        reader.run_timers(5)
        ui.readingprofile:setPlace("page")

        run("readingprofile_open")
        assert_eq(page() ~= nil, true)
        reader.swipe("south")
        reader.stop_plugin()
    end,

    ["the menu, in the order of the contract"] = function()
        start()
        local ui = open("poems")
        local names = {}
        for i, item in ipairs(menu_of(ui)) do names[i] = item.text or item.text_func() end
        assert_eq(names, { "Open my profile", "Time left in this book", "Time left in the chapter: left",
            "Show when I’ll finish, when I open a book", "Show my time on a long press on a book",
            "My reading history" })
        local outside = {}
        ui.readingprofile.addToMainMenu(setmetatable({ ui = {} }, { __index = ui.readingprofile }), outside)
        names = {}
        for i, item in ipairs(outside.readingprofile.sub_item_table) do
            names[i] = { item.text or item.text_func(), item.separator }
        end
        assert_eq(names, { { "Open my profile", true }, { "Time left in the chapter: left" },
            { "Show when I’ll finish, when I open a book" },
            { "Show my time on a long press on a book", true }, { "My reading history" } }, "in the file browser")
        local opening = item_of(menu_of(ui), "Show when I’ll finish, when I open a book")
        assert_eq(opening.checked_func(), false)
        opening.callback()
        assert_eq(opening.checked_func(), true)
        opening.callback()
        assert_eq(opening.checked_func(), false)
        reader.stop_plugin()
    end,
}
