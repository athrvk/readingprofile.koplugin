-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The recorder when something goes wrong: KOReader must not notice, and what
-- can still be recorded is recorded.
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")
local SQ3 = require("lua-ljsqlite3/init")
local logger = require("logger")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")
local UIManager = require("ui/uimanager")

local DIR = DataStorage:getDataDir()

local made = {}
local function open(name)
    if not made[name] then
        made[name] = DIR .. "/" .. name .. ".epub"
        books[name](made[name])
    end
    return reader.open_new(made[name])
end

-- Back and forth, so that every turn leads to another page.
local direction = "west"
local function read(n, seconds)
    for _ = 1, n do
        local ui = require("apps/reader/readerui").instance
        local page = ui.rolling.current_page
        if page <= 1 then direction = "west" end
        if page >= 15 then direction = "east" end
        reader.wait(seconds or 30)
        reader.swipe(direction)
        assert(ui.rolling.current_page ~= page, "the page didn't turn")
    end
end

local function pick(rows, column, value)
    local found = {}
    for _, row in ipairs(rows) do
        if row[column] == value then found[#found + 1] = row end
    end
    return found
end

-- What our plugin logs while fn runs.
local function log_of(fn)
    local lines = {}
    local real = logger.warn
    logger.warn = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        local line = table.concat(parts, " ")
        if line:find("ReadingProfile", 1, true) then lines[#lines + 1] = line else real(...) end
    end
    local ok, err = pcall(fn)
    logger.warn = real
    if not ok then error(err, 0) end
    return lines
end

local function sql(statement)
    local conn = SQ3.open(reader.db_path, "rw")
    local result = conn:exec(statement)
    conn:close()
    return result and result[1]
end

local function count(table_name)
    return tonumber(sql("SELECT count(*) FROM " .. table_name)[1])
end

-- Lets a test change every handle that is opened, and counts them.
local function watch_store(change)
    local store = require("readingprofile_store")
    local real, seen = store.open, { opened = 0 }
    store.open = function(...)
        seen.opened = seen.opened + 1
        local s, err = real(...)
        if s and change then change(s, seen.opened) end
        seen.handle = s
        return s, err
    end
    return seen
end

-- A small model that keeps to the contract and shows what it was given.
local function use_model(model)
    package.loaded["readingprofile_speedmodel"] = model
end

local function stand_in()
    local model = { NAME = "speed", VERSION = "speed-test" }
    function model.new(state)
        local discarded = state ~= nil and state.model_version ~= model.VERSION
        local m = { seen = {}, languages = {} }
        model.last = m
        if state and not discarded then m.count = state.count else m.count = 0 end
        function m:set_language(book_id, lang) self.languages[book_id] = lang or "none" end
        function m:expected_page_s(book_id, words)
            assert(self.languages[book_id], "set_language comes first")
            assert(words > 0)
            return 30
        end
        function m:learning() return self.count < 3 end
        function m:clean_wpm() return 250, 230, 270 end
        function m:predict() return { mid_s = 600, low_s = 500, high_s = 700 } end
        function m:update(obs)
            self.count = self.count + 1
            self.seen[self.count] = obs.words
        end
        function m:state() return { model_version = model.VERSION, count = self.count } end
        return m, discarded
    end
    return model
end

local function saved_state()
    local s = require("readingprofile_store").open(reader.db_path, SQ3, {})
    local state = s:get_state("speed")
    s:close()
    return state
end

-- What happened between two input rounds, for work that comes in slices.
local function let_it_work()
    for _ = 1, 40 do reader.run_timers(0.2) end
end

return {
    ["a history that can't be written: it is said, reading goes on, it is tried again"] = function()
        -- A history that can't be written: reading goes on, one line in the log.
        do
            local ui
            local lines = log_of(function()
                reader.start_plugin(false, function()
                    watch_store(function(s) s.flush = function() return false, "disk I/O error" end end)
                end)
                ui = open("stories")
                read(45)
                assert_eq(ui.rolling.current_page > 1, true)
            end)
            assert_eq(#lines, 1, table.concat(lines, "\n"))
            assert_eq(lines[1]:find("/", 1, true), nil, "no path in the log")
            local rows = reader.stop_plugin()
            assert_eq(#rows.page_view, 46, "written when closing worked again")
            assert_eq(#pick(rows.coverage, "value", "flush"), 1)
        end
        -- A locked history is tried again, less and less often.
        do
            local tries = 0
            reader.start_plugin(false, function()
                local store = require("readingprofile_store")
                local real = store.open
                store.open = function(...)
                    tries = tries + 1
                    if tries <= 3 then return nil, "busy" end
                    return real(...)
                end
            end)
            open("stories")
            assert_eq(tries, 1)
            local at = {}
            for i = 1, 12 do
                local before = tries
                read(1)
                if tries > before then at[#at + 1] = i end
            end
            -- KOReader may draw the first page twice, which counts as a page.
            assert_eq({ #at, at[1] <= 2, at[2] - at[1], at[3] - at[2] }, { 3, true, 3, 5 })
            local rows = reader.stop_plugin()
            assert_eq(#rows.page_view, 12 - at[3] + 1)
            assert_eq({ rows.page_view[1].entered_by, #pick(rows.coverage, "kind", "app_start") },
                { "open", 1 }, "the first page we know counts as the opening")
        end
        -- A history of a newer version is left alone.
        do
            local tries = 0
            local lines = log_of(function()
                reader.start_plugin(false, function()
                    require("readingprofile_store").open = function()
                        tries = tries + 1
                        return nil, "newer_version"
                    end
                end)
                open("stories")
                read(30)
                local ok, err = reader.recorder.export(DIR .. "/x.jsonl")
                assert_eq({ ok, err }, { false, "newer_version" })
                assert_eq({ reader.recorder.is_running() }, { false, "newer_version" })
                reader.close()
                reader.recorder.stop()
            end)
            assert_eq({ tries, #lines }, { 1, 1 })
        end
        -- The menu says when nothing can be saved, and only then.
        do
            local broken, tries = "readonly", 0
            local lines = log_of(function()
                reader.start_plugin(false, function()
                    local store = require("readingprofile_store")
                    local real = store.open
                    store.open = function(...)
                        tries = tries + 1
                        if broken then return nil, broken end
                        local s, err = real(...)
                        local flush = s.flush
                        s.flush = function(...)
                            if broken then return false, broken end
                            return flush(...)
                        end
                        return s, err
                    end
                end)
                local ui = open("stories")
                local items = {}
                ui.readingprofile:addToMainMenu(items)
                local item = items.readingprofile.sub_item_table[5].sub_item_table_func()[1]
                local asked
                local function shows()
                    local real, message = UIManager.show, nil
                    asked = nil
                    if not item.checked_func() then
                        UIManager.show = function(_, widget) message, asked = widget.text, widget end
                        item.callback()
                        UIManager.show = real
                    end
                    return { item.checked_func(), item.text_func(), message }
                end
                local GOOD = { true, "Record my reading" }
                local BAD = { false, "Record my reading: can't save right now",
                    "Can't save your reading right now. It is tried again while you read."
                    .. "\n\nStop recording? The chapter time and your profile stop too. What was recorded so far is kept." }
                assert_eq({ tries, shows() }, { 1, GOOD }, "once may be bad luck")
                repeat read(1) until tries == 2
                assert_eq(shows(), BAD)
                asked.ok_callback()
                assert_eq(reader.recorder.is_on(), false, "it can be stopped all the same")
                assert_eq({ item.checked_func(), item.text_func() }, { false, "Record my reading" }, "off is off")
                reader.recorder.set_on(true, ui.readingprofile.recorder)
                assert_eq(shows(), BAD)
                broken = nil
                local before = tries
                repeat read(1) until tries > before
                assert_eq(shows(), GOOD)

                -- Now it opens, but can't be written.
                broken = "disk I/O error"
                local r = reader.recorder
                local failed = 0
                local handle = ui.readingprofile.recorder:now().store
                local flush = handle.flush
                handle.flush = function(...)
                    failed = failed + 1
                    return flush(...)
                end
                repeat read(1) until failed == 1
                assert_eq(shows(), GOOD)
                repeat read(1) until failed == 2
                assert_eq(shows(), BAD)
                broken = nil
                repeat read(1) until failed == 3
                assert_eq(shows(), GOOD)
                assert_eq({ r.is_running() }, { true, nil })
            end)
            assert_eq(#lines, 2, table.concat(lines, "\n"))
            reader.stop_plugin()
        end
    end,

    ["one handle for two books, the export and the end"] = function()
        local seen
        reader.start_plugin(false, function() seen = watch_store() end)
        local first = open("main")
        read(3)
        -- KOReader makes the next reader before the plugin of the last one is gone.
        assert_eq(reader.recorder.export(DIR .. "/one.jsonl", false), true)
        first:switchDocument(made.main)
        for _ = 1, 5 do reader.run_timers(0.5) end
        read(2)
        assert_eq(reader.recorder.export(DIR .. "/two.jsonl", true), true)
        reader.close()
        open("hidden")
        read(2)
        assert_eq(seen.opened, 1)
        local rows = reader.stop_plugin()
        assert_eq({ #rows.book, #rows.page_view }, { 2, 4 + 3 + 3 })
        assert_eq(seen.handle:close(), true, "it was closed and written")
    end,

    ["recovery after out_of_step"] = function()
        local seen
        local lines = log_of(function()
            reader.start_plugin(false, function() seen = watch_store() end)
            open("poems")
            read(3)
            reader.close()
            -- Another program takes the next ids of books and layouts.
            sql("INSERT INTO book (id, md5, title) VALUES (2, 'x', 'Taken')")
            sql("INSERT INTO book (id, md5, title) VALUES (3, 'y', 'Taken too')")
            local ui = open("hidden")
            read(20) -- the flush after this finds out
            assert_eq(seen.opened, 2, "closed and opened again")
            reader.input(function() ui.menu:onShowMenu() end)
            reader.wait(3)
            reader.input(function() ui.menu:onCloseReaderMenu() end)
            read(25)
            assert_eq(seen.opened, 2, "and then it was good")
            assert_eq(reader.recorder.export(DIR .. "/after.jsonl", false), true)
        end)
        assert_eq(#lines, 1, table.concat(lines, "\n"))
        local rows = reader.stop_plugin()
        local hidden = pick(rows.book, "title", "The Hidden Boats")
        assert_eq({ #hidden, hidden[1].id }, { 1, 4 })
        assert_eq(#pick(rows.page_view, "book_id", 1), 4, "the first book is untouched")
        assert_eq(#pick(rows.page_view, "book_id", 4), 26, "from the open page on")
        assert_eq(#rows.page_view, 30, "and none to the wrong book")
        assert_eq(#pick(rows.coverage, "value", "rows_dropped"), 1)
        local layouts, views = {}, {}
        for _, row in ipairs(rows.layout) do layouts[row.id] = true end
        for _, row in ipairs(rows.page_view) do
            views[row.id] = true
            assert_eq(layouts[row.layout_id], true, "layout of view " .. row.id)
        end
        local menu = pick(rows.reader_event, "kind", "menu_top")
        assert_eq({ #menu, menu[1].book_id, views[menu[1].page_view_id] }, { 1, 4, true })
        assert_eq(#pick(rows.toc_snapshot, "book_id", 4), 1)
    end,

    ["recovery after another file took the place of ours"] = function()
        -- A second history, made earlier.
        reader.start_plugin()
        open("main")
        read(5)
        reader.stop_plugin()
        os.rename(reader.db_path, DIR .. "/other.sqlite3")

        local seen
        reader.start_plugin(false, function() seen = watch_store() end)
        open("hidden")
        read(5)
        os.rename(DIR .. "/other.sqlite3", reader.db_path)
        log_of(function() read(40) end)
        assert_eq(seen.opened, 2)
        local rows = reader.stop_plugin()
        assert_eq({ rows.book[1].title, rows.book[2].title }, { "The Paper Boats", "The Hidden Boats" })
        assert_eq(#pick(rows.page_view, "book_id", 1), 6)
        assert_eq(#pick(rows.page_view, "book_id", 2) >= 25, true)
    end,

    ["sleep and the end: everything is on disk, and nothing comes after it"] = function()
        -- Everything is on disk before the device sleeps.
        do
            local durable = {}
            reader.start_plugin(false, function()
                watch_store(function(s)
                    local flush = s.flush
                    s.flush = function(self, safe) durable[#durable + 1] = safe or false return flush(self, safe) end
                end)
            end)
            open("nested")
            read(4)
            assert_eq(count("page_view"), 0)
            UIManager:broadcastEvent(Event:new("Suspend"))
            assert_eq(count("page_view"), 0, "the sleep picture comes first")
            reader.pump()
            assert_eq({ count("page_view"), durable }, { 4, { true } })
            assert_eq(tonumber(sql("SELECT count(*) FROM reader_event WHERE kind = 'sleep'")[1]), 1)
            UIManager:broadcastEvent(Event:new("Suspend")) -- some devices say it twice
            reader.wait(50)
            UIManager:broadcastEvent(Event:new("Resume"))
            UIManager:broadcastEvent(Event:new("Resume"))
            local rows = reader.stop_plugin()
            assert_eq({ #pick(rows.reader_event, "kind", "sleep"), #pick(rows.reader_event, "kind", "wake") },
                { 1, 1 })
        end
        -- Asleep before the page was drawn again: written on waking.
        do
            reader.start_plugin()
            open("nested")
            read(4)
            UIManager:broadcastEvent(Event:new("Suspend"))
            reader.wait(50)
            assert_eq(count("page_view"), 0)
            UIManager:broadcastEvent(Event:new("Resume"))
            assert_eq(count("page_view"), 4)
            reader.stop_plugin()
        end
        -- Closed while asleep.
        do
            reader.start_plugin()
            open("nested")
            reader.wait(10)
            UIManager:broadcastEvent(Event:new("Suspend"))
            reader.wait(1000)
            local rows = reader.stop_plugin()
            local v = rows.page_view[1]
            assert_eq({ v.left_by, v.awake_s, v.asleep_s, v.wake_cause }, { "sleep", 10, 1000, nil })
        end
        -- Nothing is written after the end.
        do
            reader.start_plugin()
            local ui = open("nested")
            read(2)
            reader.recorder.stop()
            ui:handleEvent(Event:new("GotoPage", 9))
            reader.pump()
            ui:handleEvent(Event:new("GotoPage", 3))
            reader.pump()
            local rows = reader.stop_plugin()
            assert_eq({ #rows.page_view, rows.coverage[#rows.coverage].kind, #pick(rows.book_event, "kind", "open") },
                { 3, "app_stop", 1 })
        end
    end,

    ["while reading nothing waits for the disk, at the end it does"] = function()
        local durable, options = {}, nil
        reader.start_plugin(false, function()
            local store = require("readingprofile_store")
            local real = store.open
            store.open = function(path, sqlite, opts)
                options = opts
                local s, err = real(path, sqlite, opts)
                local flush = s.flush
                s.flush = function(self, safe) durable[#durable + 1] = safe or false return flush(self, safe) end
                return s, err
            end
        end)
        open("long_title")
        read(45)
        reader.close()
        assert_eq(durable, { false, false, true })
        assert_eq(options.wal, Device:canUseWAL())
        reader.stop_plugin()
    end,

    ["someone who flips pages doesn't wait for the disk, but not for ever"] = function()
        reader.start_plugin()
        open("main")
        read(25, 1)
        assert_eq(count("page_view"), 0)
        read(1, 5)
        assert_eq(count("page_view"), 26)
        read(39, 1)
        assert_eq(count("page_view"), 26)
        read(1, 1)
        assert_eq(count("page_view"), 66)
        reader.stop_plugin()
    end,

    ["a document whose text can't be read loses its counts, and nothing else"] = function()
        local class = require("document/pdfdocument")
        local own, tries = rawget(class, "getPageTextBoxes"), 0
        local path = DIR .. "/failing.pdf"
        books.pdf(path)
        G_reader_settings:saveSetting("kopt_page_scroll", 0)
        reader.start_plugin()
        -- Asking a DjVu for broken text makes KOReader fail with a later page: it isn't asked.
        assert_eq(log_of(function()
            reader.open_new(books.path(DIR, "djvu"))
            reader.run_timers(5)
            reader.close()
        end), {})
        reader.stop_plugin()
        reader.start_plugin()
        -- Only the recorder here; the chapter line reads the same text.
        G_reader_settings:saveSetting("readingprofile", { line = "off" })
        class.getPageTextBoxes = function() tries = tries + 1 error("no such method") end
        local ui, running
        local lines = log_of(function()
            ui = reader.open_new(path)
            for i = 1, 12 do
                reader.wait(10)
                ui:handleEvent(Event:new("GotoPage", i % 5 + 1))
                reader.pump()
            end
            running = reader.recorder.is_running()
        end)
        assert_eq({ tries, #lines, running }, { 5, 1, true })
        reader.close()
        -- A picture has no such function at all.
        class.getPageTextBoxes = false
        lines = log_of(function()
            ui = reader.open_new(path)
            for i = 1, 8 do ui:handleEvent(Event:new("GotoPage", i % 5 + 1)) reader.pump() end
            reader.close()
        end)
        class.getPageTextBoxes = own
        assert_eq(lines, {})
        open("main")
        read(6)
        local rows = reader.stop_plugin()
        local book = pick(rows.book, "title", "The Paper Boats")[1]
        local views = pick(rows.page_view, "book_id", book.id)
        assert_eq({ #views, #pick(views, "counted", 1) }, { 7, 7 }, "the next book has everything")
        local others = #rows.page_view - #views
        assert_eq({ others >= 20, #pick(rows.page_view, "counted", 0) }, { true, others })
        assert_eq({ #pick(rows.coverage, "value", "count_page"), #pick(rows.coverage, "value", "turned_off"),
            #pick(rows.coverage, "kind", "app_stop") }, { 1, 0, 1 })
    end,

    ["a book without a checksum"] = function()
        local util = require("util")
        local real, opened = util.partialMD5, 0
        local seen
        reader.start_plugin(false, function() seen = watch_store() end)
        local new = reader.recorder.new
        reader.recorder.new = function(ui)
            local r = new(ui)
            r.ui = setmetatable({ doc_settings = { readSetting = function(_, key)
                if key ~= "partial_md5_checksum" then return ui.doc_settings:readSetting(key) end
            end } }, { __index = ui })
            return r
        end
        -- KOReader didn't save one, but it can be worked out.
        open("main")
        read(3)
        reader.close()
        local lines = log_of(function()
            open("hidden")
            reader.close()
            util.partialMD5 = function() opened = opened + 1 return nil end
            reader.open(made.hidden)
            local before = opened
            read(4)
            assert_eq(opened, before, "asked once")
        end)
        util.partialMD5 = real
        assert_eq(#lines, 1)
        assert_eq(seen.opened, 1)
        local rows = reader.stop_plugin()
        assert_eq({ #rows.book, #pick(rows.page_view, "book_id", 1) }, { 2, 4 })
        assert_eq(#pick(rows.coverage, "value", "checksum"), 1)
    end,

    ["errors of ours: logged once, a part goes off for this book, five in a row stop us"] = function()
        -- Errors in our code: logged once, and after five in a row we stop until the next book.
        do
            local suspend, on_input = UIManager.suspend, UIManager.event_handlers.__default__
            reader.start_plugin()
            local ui = open("no_title")
            read(2)
            local r = ui.readingprofile.recorder
            local calls = 0
            local items = {}
            ui.readingprofile:addToMainMenu(items)
            local tick = items.readingprofile.sub_item_table[5].sub_item_table_func()[1]
            assert_eq(tick.checked_func(), true)
            local lines = log_of(function()
                r.arrive = function() calls = calls + 1 error("secret title /mnt/secret/path") end
                read(3)
                assert_eq({ calls, UIManager.suspend == suspend }, { 3, false })
                read(6)
            end)
            assert_eq(calls, 5)
            assert_eq(#lines, 2, table.concat(lines, "\n"))
            assert_eq(table.concat(lines):find("secret"), nil)
            assert_eq(UIManager.suspend == suspend, true, "nothing of KOReader stays wrapped")
            assert_eq(UIManager.event_handlers.__default__ == on_input, true)
            assert_eq(tick.checked_func(), false, "the menu shows what is true")
            -- The reader can switch it on again at once,
            r.arrive = nil
            tick.callback()
            reader.pump()
            assert_eq(tick.checked_func(), true)
            read(2)
            log_of(function()
                r.arrive = function() error("x") end
                read(6)
            end)
            assert_eq(tick.checked_func(), false)
            -- and with the next book it goes on by itself.
            reader.close()
            open("hidden")
            read(3)
            local rows = reader.stop_plugin()
            assert_eq({ #pick(rows.page_view, "book_id", 1), #pick(rows.page_view, "book_id", 2) }, { 4, 4 })
            assert_eq({ #pick(rows.coverage, "value", "PageUpdate"), #pick(rows.coverage, "value", "turned_off"),
                #pick(rows.coverage, "kind", "app_stop") }, { 1, 1, 1 })
        end
        -- An error now and then doesn't stop anything.
        do
            reader.start_plugin()
            local ui = open("no_title")
            local r = ui.readingprofile.recorder
            local real, n = r.count_page, 0
            log_of(function()
                r.count_page = function(self)
                    n = n + 1
                    if n % 5 ~= 0 then error("x") end
                    return real(self)
                end
                read(25)
            end)
            assert_eq(#reader.stop_plugin().page_view, 26)
        end
        -- A part that fails is off for this document only.
        do
            reader.start_plugin()
            local ui = open("no_title")
            local r = ui.readingprofile.recorder
            local calls = 0
            log_of(function()
                r.look_around = function() calls = calls + 1 error("x") end
                read(12)
            end)
            assert_eq({ calls, reader.recorder.is_running() }, { 5, true })
            reader.close()
            ui = open("hidden")
            ui:handleEvent(Event:new("ToggleNightMode"))
            ui:handleEvent(Event:new("ToggleNightMode"))
            local rows = reader.stop_plugin()
            assert_eq(#pick(rows.page_view, "book_id", 1), 13)
            assert_eq(#pick(pick(rows.reader_event, "book_id", 2), "kind", "night_mode"), 3)
        end
    end,

    ["KOReader and other plugins get what is theirs"] = function()
        -- Errors and results of KOReader's own functions go where they went before.
        do
            reader.start_plugin()
            local ui = open("hindi")
            reader.close()
            local real = ui.link.onGotoLink
            reader.stop_plugin()
            assert_eq(rawget(ui.link, "onGotoLink"), nil, "wrapped for the open book only")

            local link = { broken = function() error("theirs", 0) end }
            reader.start_plugin()
            ui = open("hindi")
            reader.close()
            ui.link.showAsFootnotePopup = link.broken
            assert_eq({ pcall(ui.link.showAsFootnotePopup, ui.link, {}) }, { false, "theirs" })
            assert_eq(type(real), "function")
            reader.stop_plugin()

            -- And while it is wrapped.
            local class = require("apps/reader/modules/readerlink")
            local original = class.showAsFootnotePopup
            class.showAsFootnotePopup = link.broken
            reader.start_plugin()
            ui = open("hindi")
            assert_eq(rawget(ui.link, "showAsFootnotePopup") ~= nil, true)
            assert_eq({ pcall(ui.link.showAsFootnotePopup, ui.link, {}) }, { false, "theirs" })
            reader.stop_plugin()

            -- Results, too: all of them, with the gaps.
            class.showAsFootnotePopup = function(_, link_, callback) return nil, link_, nil, callback, nil end
            reader.start_plugin()
            ui = open("hindi")
            local n = select("#", ui.link:showAsFootnotePopup("a", "b"))
            local results = { ui.link:showAsFootnotePopup("a", "b") }
            class.showAsFootnotePopup = original
            assert_eq({ n, results[1] == nil, results[2], results[4] }, { 5, true, "a", "b" })
            reader.stop_plugin()
        end
        -- Modules after us get every event, and our handlers return nothing.
        do
            reader.start_plugin()
            local ui = open("hindi")
            local heard, names = {}, reader.recorder.events
            local after = { handleEvent = function(_, event) heard[event.handler:sub(3)] = true end }
            ui[#ui + 1] = after
            local plugin = ui.readingprofile
            for _, name in ipairs(names) do
                if name ~= "CloseDocument" and name ~= "ReaderReady" and name ~= "PreserveCurrentSession" then
                    assert_eq(select("#", plugin["on" .. name](plugin, 1, 1)), 0, name)
                end
            end
            ui:handleEvent(Event:new("Gesture", { ges = "unknown" }))
            ui:handleEvent(Event:new("GotoPage", 5))
            UIManager:broadcastEvent(Event:new("Suspend"))
            UIManager:broadcastEvent(Event:new("Resume"))
            ui:handleEvent(Event:new("AnnotationsModified", { {}, index_modified = 1 }))
            table.remove(ui)
            for _, name in ipairs({ "Gesture", "PageUpdate", "Suspend", "Resume", "AnnotationsModified" }) do
                assert_eq(heard[name], true, name)
            end
            reader.stop_plugin()
        end
        -- Switching off at an input doesn't cost KOReader the input.
        do
            reader.start_plugin()
            local ui = open("hindi")
            local before, after = 0, 0
            ui.onKeyRelease = function() after = after + 1 end
            log_of(function()
                ui.readingprofile.recorder.input = function() before = before + 1 error("x") end
                for _ = 1, 8 do reader.input() end
            end)
            assert_eq({ before, after }, { 5, 8 })
            reader.stop_plugin()
        end
        -- Other plugins wrap UIManager.show, too, and leave in any order.
        do
            local Widget = require("ui/widget/widget")
            local original = UIManager.show
            local real = original
            local shown, passed = 0, {}
            local function counting(...) shown = shown + 1 return original(...) end
            UIManager.show = counting
            -- A plugin as they are written: it keeps what it found, and puts that back.
            local function plugin(name)
                local found = UIManager.show
                UIManager.show = function(...)
                    passed[name] = (passed[name] or 0) + 1
                    return found(...)
                end
                return function() UIManager.show = found end
            end
            -- One window opened by a timer goes through everyone once, and is recorded
            -- if somebody reads and nobody has cut us off.
            local function check(what, names, recorded)
                local r = require("apps/reader/readerui").instance.readingprofile.recorder
                passed, shown = {}, 0
                local window = Widget:new{ covers_fullscreen = true }
                UIManager:show(window)
                assert_eq({ shown, passed }, { 1, names }, what)
                assert_eq(r.windows[window] ~= nil, recorded ~= false, what .. ": recorded")
                UIManager:close(window)
                reader.pump()
            end
            -- The functions around KOReader's own, from the outside in. Ours have a
            -- layer, and it must be idle when no book is open.
            local function chain()
                local list, fn = {}, UIManager.show
                while fn and fn ~= counting do
                    list[#list + 1] = fn
                    local inner
                    for i = 1, 20 do
                        local name, value = debug.getupvalue(fn, i)
                        if name == "original" or name == "found" then inner = value end
                        if name == "layer" then assert_eq({ value.before, value.after }, {}, "still listening") end
                    end
                    fn = inner
                end
                return list
            end
            reader.start_plugin()

            local leave_a = plugin("a")
            open("hindi")
            check("one before us", { a = 1 })
            local leave_b = plugin("b")
            check("and one after us", { a = 1, b = 1 })
            reader.close()
            open("hidden")
            check("the next book", { a = 1, b = 1 })
            reader.close()
            assert_eq(#chain(), 3, "a, ours at rest, b")
            leave_b() -- puts back our old function
            open("hindi")
            check("the later one left between two books", { a = 1 })
            leave_a() -- takes us out as well: that is its bug, not ours
            check("the earlier one left while we listen", {}, false)
            reader.close()
            open("hidden")
            check("with the next book we are back", {})
            reader.close()
            assert_eq(UIManager.show == counting, true, "nothing of ours is left")

            -- Wrapping after us and leaving after us, with every book: no pile.
            for i = 1, 16 do
                open(i % 2 == 0 and "main" or "hidden")
                local leave = plugin("c")
                if i == 16 then check("the 16th book", { c = 1 }) end
                reader.close()
                leave()
            end
            assert_eq(#chain() <= 2, true, "functions around KOReader's own: " .. #chain())
            UIManager.show = real
            reader.stop_plugin()
        end
    end,

    ["an older KOReader without some functions: less is recorded"] = function()
        local ReaderUI = require("apps/reader/readerui")
        local ReaderView = require("apps/reader/modules/readerview")
        local ReaderAnnotation = require("apps/reader/modules/readerannotation")
        local CreDocument = require("document/credocument")
        local missing = { { ReaderUI, "registerPostReaderReadyCallback" }, { ReaderView, "registerViewModule" },
            { ReaderAnnotation, "getNumberOfHighlightsAndNotes" }, { CreDocument, "getDrawnImagesStatistics" },
            { Device, "getPowerDevice" } }
        local kept = {}
        reader.start_plugin()
        local lines = log_of(function()
            -- Only our plugin sees them gone.
            local real_new = reader.recorder.new
            reader.recorder.new = function(ui)
                for i, item in ipairs(missing) do kept[i] = item[1][item[2]] end
                missing[1][1][missing[1][2]] = nil
                local r = real_new(ui)
                missing[1][1][missing[1][2]] = kept[1]
                local hook = r.hook
                r.hook = function(self)
                    self.ui.view.registerViewModule = false
                    hook(self)
                    self.ui.view.registerViewModule = nil
                end
                return r
            end
            local ui = open("arabic")
            assert_eq(ui.view.view_modules.readingprofile, nil)
            for i = 2, 4 do missing[i][1][missing[i][2]] = nil end
            local ok, err = pcall(read, 5)
            reader.close()
            for i = 2, 4 do missing[i][1][missing[i][2]] = kept[i] end
            assert_eq({ ok, err }, { true })
        end)
        assert_eq(lines, {})
        local rows = reader.stop_plugin()
        assert_eq(#rows.page_view, 6)
        assert_eq(#pick(rows.book_event, "kind", "close"), 1)
    end,

    ["counting that is too slow is skipped, and tried again"] = function()
        local C = require("readingprofile_constants").defaults
        reader.start_plugin()
        local ui = open("mixed")
        local textstats = require("readingprofile_textstats")
        local time = require("ui/time")
        local real, counted = textstats.count, 0
        textstats.count = function(...)
            counted = counted + 1
            reader.spend(C.COUNT_BUDGET_MS + 5)
            return real(...)
        end
        assert_eq(ui.readingprofile.recorder ~= nil, true)
        read(28)
        textstats.count = real
        local rows = reader.stop_plugin()
        local v = rows.page_view
        for i = 1, 5 do assert_eq(v[i].counted, 1, "a finished count is kept") end
        assert_eq(#pick(v, "counted", 0) >= 15, true)
        assert_eq(counted >= 6 and counted <= 8, true, "tried " .. counted)
        local skipped = pick(v, "counted", 0)[1]
        assert_eq({ skipped.words, skipped.start_xp ~= nil, skipped.end_xp ~= nil }, { nil, true, true })
    end,

    ["the saved speeds: never overwritten by a failure, relearned from the pages"] = function()
        -- A model that fails is left out, and its saved state stays.
        do
            local model = stand_in()
            reader.start_plugin(false, function() use_model(model) end)
            open("stories")
            read(5)
            reader.stop_plugin()
            for _, name in ipairs({ "update", "state", "new" }) do
                local lines = log_of(function()
                    reader.start_plugin(true, function()
                        local broken = stand_in()
                        local real = broken.new
                        broken.new = function(...)
                            if name == "new" then error("x") end
                            local m, discarded = real(...)
                            m[name] = function() error("x") end
                            return m, discarded
                        end
                        use_model(broken)
                    end)
                    open("stories")
                    read(25)
                end)
                assert_eq(#lines, 1, name)
                local before = 0
                local rows = reader.stop_plugin()
                for _, row in ipairs(rows.page_view) do
                    if row.left_by == "close" then before = before + 1 end
                end
                assert_eq(rows.page_view[#rows.page_view].left_by, "close", name)
                assert_eq(saved_state(), { model_version = "speed-test", count = 5 }, name)
            end
        end
        -- One page that breaks the model costs that page, not the model at every start. What
        -- was read after it is learned at the next start.
        do
            local function fragile()
                local model = stand_in()
                local real = model.new
                model.new = function(...)
                    local m, discarded = real(...)
                    local update = m.update
                    m.update = function(self, obs)
                        if obs.clean_s and obs.clean_s > 100 then error("x") end
                        return update(self, obs)
                    end
                    return m, discarded
                end
                return model
            end
            log_of(function()
                reader.start_plugin(false, function() use_model(fragile()) end)
                open("stories")
                read(4)
                reader.wait(111)
                reader.swipe("west")
                reader.pump()
                read(5)
            end)
            reader.stop_plugin()
            assert_eq(saved_state(), nil, "it was broken before anything was saved")
            reader.start_plugin(true, function() use_model(fragile()) end)
            local ui = open("stories")
            read(1)
            let_it_work()
            assert_eq(ui.readingprofile.recorder:now().model ~= nil, true, "it works again")
            local learned = 0
            for _, row in ipairs(reader.stop_plugin().page_view) do
                if row.left_by == "forward" and row.awake_s < 100 then learned = learned + 1 end
            end
            assert_eq({ saved_state().count, learned }, { 4 + 5 + 1, 4 + 5 + 1 }, "all but the one")
        end
        -- A state that can't be read is never overwritten.
        do
            reader.start_plugin(false, function() use_model(stand_in()) end)
            open("stories")
            read(5)
            reader.stop_plugin()
            reader.start_plugin(true, function()
                use_model(stand_in())
                watch_store(function(s, n)
                    if n == 1 then s.get_state = function() return nil, "disk I/O error" end end
                end)
            end)
            log_of(function()
                open("stories")
                read(25)
            end)
            local rows = reader.stop_plugin()
            assert_eq(#rows.page_view, 6 + 26)
            assert_eq(saved_state(), { model_version = "speed-test", count = 5 })
        end
        -- A new model learns from the saved pages first.
        do
            local old = stand_in()
            old.VERSION = "speed-old"
            reader.start_plugin(false, function() use_model(old) end)
            open("stories")
            read(14)
            reader.close()
            open("hidden")
            read(14)
            reader.stop_plugin()

            -- So slow that a slice holds only a few pages.
            local model, slow = stand_in(), true
            local real_new, time = model.new, require("ui/time")
            model.new = function(...)
                local m, discarded = real_new(...)
                local update = m.update
                m.update = function(...)
                    reader.spend(slow and 20 or 0)
                    return update(...)
                end
                return m, discarded
            end
            reader.start_plugin(true, function() use_model(model) end)
            local ui = open("stories")
            local r = ui.readingprofile.recorder
            assert_eq(r:now().model, nil, "nothing is shown from it yet")
            read(3)
            reader.close()
            assert_eq(tonumber(sql("SELECT count(*) FROM model_state WHERE model_version = 'speed-old'")[1]), 1,
                "the old state stays until the new one is complete")
            slow = false
            ui = open("stories")
            r = ui.readingprofile.recorder
            -- It goes on after each flush, until the next page is turned.
            for _ = 1, 45 do
                read(1)
                let_it_work()
                if r:now().model then break end
            end
            assert_eq(r:now().model.speed == model.last, true, "done")
            local seen = #model.last.seen
            read(20) -- there and back: turning back isn't learned from
            assert_eq(#model.last.seen > seen, true, "from now on page by page")
            reader.stop_plugin()

            -- The same pages in the same order as someone who starts from nothing.
            local fresh, constants = stand_in(), require("readingprofile_constants")
            local classify = require("readingprofile_classify")
            local m = fresh.new()
            for _, row in ipairs(reader.rows().page_view) do
                m:set_language(row.book_id, "en")
                local units = classify.units(row)
                local obs = classify.observation(row, units and units > 0 and m:expected_page_s(row.book_id, units)
                    or nil, constants.defaults, m:learning())
                if obs then m:update(obs) end
            end
            assert_eq(model.last.seen, m.seen)
            assert_eq(saved_state().count, m.count)
        end
        -- Relearning writes nothing extra and goes in slices.
        do
            local old = stand_in()
            old.VERSION = "speed-old"
            reader.start_plugin(false, function() use_model(old) end)
            open("stories")
            read(60)
            reader.stop_plugin()
            local calls, flushes = 0, 0
            reader.start_plugin(true, function()
                use_model(stand_in())
                watch_store(function(s)
                    local rows, flush = s.rows, s.flush
                    s.rows = function(self, name, ...)
                        if name == "page_view" then calls = calls + 1 end
                        return rows(self, name, ...)
                    end
                    s.flush = function(self) flushes = flushes + 1 return flush(self) end
                end)
            end)
            open("stories")
            read(18)
            assert_eq(flushes, 1, "one at the start, then as always")
            read(3)
            let_it_work()
            assert_eq(flushes, 2)
            assert_eq(calls >= 3, true, "in slices")
            reader.stop_plugin()
        end
    end,
}
