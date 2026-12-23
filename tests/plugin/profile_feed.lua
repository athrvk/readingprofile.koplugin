-- SPDX-License-Identifier: AGPL-3.0-or-later
-- What the profile page gets: the chapter column, and sums that always agree
-- with the history, however they came about.
local DataStorage = require("datastorage")
local Event = require("ui/event")
local SQ3 = require("lua-ljsqlite3/init")
local logger = require("logger")
local time = require("ui/time")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()

local made = {}
local function open(name)
    if not made[name] then
        made[name] = DIR .. "/feed_" .. name .. (name == "pdf" and ".pdf" or name == "no_toc" and ".fb2" or ".epub")
        books[name](made[name])
    end
    return reader.open_new(made[name])
end

local direction = "west"
local function read(n, seconds)
    for _ = 1, n do
        local ui = require("apps/reader/readerui").instance
        local page = ui.rolling.current_page
        if page <= 1 then direction = "west" elseif page >= ui.document:getPageCount() then direction = "east" end
        reader.wait(seconds or 30)
        reader.swipe(direction)
    end
end

local function sleep(seconds)
    reader.device(Event:new("Suspend"))
    reader.wait(seconds)
    reader.device(Event:new("Resume"))
end

local function sql(statement)
    local conn = SQ3.open(reader.db_path, "rw")
    local result = conn:exec(statement)
    conn:close()
    return result and result[1]
end

local function state_of(key)
    local s = require("readingprofile_store").open(reader.db_path, SQ3, {})
    local state = s:get_state(key)
    s:close()
    return state
end

-- The whole history, from its rows, in the plainest way.
local function sums_of(rows)
    local t = require("readingprofile_tally").new(nil, require("readingprofile_constants").defaults)
    for _, name in ipairs({ "book", "layout", "coverage", "toc_snapshot", "book_event", "reader_event" }) do
        for _, row in ipairs(rows[name]) do t:add(name, row) end
    end
    local at = 1
    for _, view in ipairs(rows.page_view) do
        while rows.prediction[at] and rows.prediction[at].page_view_id <= view.id do
            t:add("prediction", rows.prediction[at])
            at = at + 1
        end
        t:add("page_view", view)
    end
    return t:snapshot(reader.wall, reader.utc_offset_min)
end

-- Asks as the page would, until the history has been read.
local function profile()
    local busy = 0
    for _ = 1, 500 do
        local answer, why = reader.recorder.profile()
        if answer then return answer, busy end
        assert_eq(why, "busy")
        busy = busy + 1
        reader.run_timers(0.2)
    end
    error("it is never ready")
end

-- As long as fn runs, every look at the clock takes this many milliseconds.
local function on_a_slow_device(ms, fn)
    local real, passed = time.monotonic, 0
    time.monotonic = function()
        passed = passed + ms
        return real() + time.ms(passed)
    end
    local ok, err = pcall(fn)
    time.monotonic = real
    if not ok then error(err, 0) end
end

local function quietly(fn)
    local lines, real = {}, logger.warn
    logger.warn = function(...) lines[#lines + 1] = table.concat({ ... }, " ") end
    local ok, err = pcall(fn)
    logger.warn = real
    if not ok then error(err, 0) end
    return lines
end

-- Turns the history into one from before the profile.
local function make_version_1()
    for _, column in ipairs({ "page_view DROP COLUMN chapter_pages_left", "page_view DROP COLUMN page_share", "prediction DROP COLUMN source",
        "prediction DROP COLUMN p_stop", "book DROP COLUMN imported",
        "page_view RENAME COLUMN ink_summary TO ink_grid" }) do
        sql("ALTER TABLE " .. column)
    end
    sql("UPDATE meta SET value = 1 WHERE key = 'schema_version'")
    sql("DELETE FROM model_state WHERE key LIKE 'profile%'")
end

-- It would ask for the profile as soon as the book is open.
local function no_opening_line()
    G_reader_settings:saveSetting("readingprofile", { line_hint = true, opening = false })
end

-- Counts what the store is asked for.
local function watch(seen)
    local store = require("readingprofile_store")
    local real = store.open
    seen.rows, seen.saved, seen.most, seen.loaded = {}, 0, 0, 0
    store.open = function(...)
        local s, err = real(...)
        if not s then return s, err end
        local rows, set_state = s.rows, s.set_state
        s.rows = function(self, name, after, limit)
            local list, why = rows(self, name, after, limit)
            seen.rows[name] = (seen.rows[name] or 0) + #(list or {})
            seen.most = math.max(seen.most, #(list or {}))
            return list, why
        end
        local get_state = s.get_state
        s.get_state = function(self, key)
            if key == "profile" then seen.loaded = seen.loaded + 1 end
            return get_state(self, key)
        end
        s.set_state = function(self, key, state)
            if key == "profile" then seen.saved = seen.saved + 1 end
            return set_state(self, key, state)
        end
        return s, err
    end
end

return {
    ["pages to the end of the chapter: 0 on its last, nothing where there is no chapter"] = function()
        -- Pages to the end of the chapter: 0 on its last page, nothing in the last chapter.
        do
            reader.start_plugin()
            local ui = open("stories")
            local ticks = {}
            for i, page in ipairs(ui.toc:getTocTicksFlattened(true)) do ticks[i] = page end
            for _ = 1, ui.document:getPageCount() - 1 do reader.wait(20) reader.swipe("west") end
            local views = reader.stop_plugin().page_view
            local zeros, none = 0, 0
            for _, view in ipairs(views) do
                local expected
                for i = #ticks, 1, -1 do
                    if ticks[i] > view.page then expected = ticks[i] - view.page - 1 end
                end
                assert_eq(view.chapter_pages_left, expected, "page " .. view.page)
                if expected == 0 then zeros = zeros + 1 end
                if not expected then none = none + 1 end
            end
            assert_eq({ zeros, none > 1 }, { #ticks - (ticks[1] == 1 and 1 or 0), true })
        end
        -- Two pages in view: 0 whenever the chapter ends in view.
        do
            reader.start_plugin()
            local ui = open("stories")
            local tick = ui.toc:getTocTicksFlattened(true)[4]
            ui.document.getVisiblePageNumberCount = function() return 2 end
            local function at(page)
                reader.wait(20)
                reader.input(function() ui:handleEvent(Event:new("GotoPage", page)) end)
            end
            at(tick - 4)
            at(tick - 3)
            at(tick - 2) -- ends on the right
            at(tick - 1) -- ends on the left, the next one begins on the right
            at(tick)
            local views, found = reader.stop_plugin().page_view, {}
            for i = 2, 5 do found[i - 1] = views[i].chapter_pages_left end
            assert_eq(found, { 2, 1, 0, 0 })
        end
        -- No chapters, scroll mode, a PDF or an error: nothing.
        do
            local function views_of(name, prepare, mode)
                reader.start_plugin()
                local ui = open(name)
                if prepare then prepare(ui) end
                for _ = 1, 3 do reader.wait(20) reader.tap() end
                local rows = reader.stop_plugin()
                local views, checked = rows.page_view, 0
                for i, view in ipairs(views) do
                    -- One was open before `prepare`.
                    if not prepare or i > 1 and (not mode or rows.layout[view.layout_id].view_mode == mode) then
                        assert_eq(view.chapter_pages_left, nil, name)
                        checked = checked + 1
                    end
                end
                assert_eq(checked > 2, true)
                return views
            end
            views_of("no_toc")
            views_of("pdf")
            views_of("stories", function(ui)
                ui.view:onSetViewMode("scroll")
                reader.pump()
            end, "scroll")
            local lines = quietly(function()
                local views = views_of("stories", function(ui)
                    local real = ui.toc.getChapterPagesLeft
                    ui.toc.getChapterPagesLeft = function(...)
                        if debug.getinfo(2, "S").source:find("readingprofile_recorder") then error("no") end
                        return real(...)
                    end
                end)
                assert_eq(views[#views - 1].words > 0, true, "all else is there")
            end)
            assert_eq(#lines, 1)
        end
    end,

    ["the sums agree with the history: turns, sleep, lookups, another book"] = function()
        reader.start_plugin()
        no_opening_line()
        local ui = open("many")
        profile()
        read(30)
        sleep(20)
        reader.wait(5)
        ui.dictionary:showDict("word", { { dict = "Made up", word = "word", definition = "a meaning" } })
        reader.pump()
        reader.input(function() require("ui/uimanager"):close(ui.dictionary.dict_window) end)
        read(12)
        sleep(4 * 3600)
        read(3)
        reader.close()
        open("main")
        read(20)
        local live = profile()
        assert_eq({ live.is_recording, live.book_id, live.kept }, { true, 2, {} })
        local during = sums_of(reader.rows())
        assert_eq(live.snap, during, "while the book is open")
        reader.close()
        local after = profile()
        assert_eq({ after.book_id, after.predict }, {})
        assert_eq(after.snap, sums_of(reader.stop_plugin()), "after it is closed")
        assert_eq({ after.snap.books[1].lookups, after.snap.books[1].title, after.snap.books[2].lang },
            { 1, "Eight Tides", "en" })
        assert_eq(#after.snap.sittings, 2)
    end,

    ["promises: live ones as those from the file, also one about the open page"] = function()
        -- As the line would write it: the chapter ends two pages from here, in a minute.
        local function promise()
            local r = require("apps/reader/readerui").instance.readingprofile.recorder
            r:add_prediction(r:stamp({ kind = "chapter_eta", visible = 1, shown_key = "ends_at", pages_left = 2,
                shown_value = reader.wall + 60, target_xp = "place" .. reader.wall }))
        end
        local function read_with_promises(n)
            for i = 1, n do
                if i % 4 == 1 then promise() end
                read(1)
                reader.run_timers(0.2)
            end
        end
        local function start(keep)
            reader.start_plugin(keep)
            -- The real line would make promises of its own.
            G_reader_settings:saveSetting("readingprofile", { line = "off", line_hint = true, opening = false })
        end
        start()
        open("poems")
        profile()
        read_with_promises(12)
        local live = profile().snap
        assert_eq(#live.promises, 3)
        assert_eq(live, sums_of(reader.rows()))
        reader.stop_plugin()

        sql("DELETE FROM model_state WHERE key = 'profile'")
        start(true)
        open("poems")
        promise()
        sleep(20) -- now it is in the file, but its page isn't
        assert_eq(#profile().snap.promises, 3, "from the file")
        read(3)
        live = profile().snap
        assert_eq(#live.promises, 4, "made on a page that wasn't in the file yet")
        assert_eq(live, sums_of(reader.rows()))
        reader.stop_plugin()
    end,

    ["the whole history is read again: from before the profile, after another version, after a crash"] = function()
        -- A history from before the profile: the new column, and all of it is read once.
        do
            reader.start_plugin()
            open("nested")
            read(40)
            reader.close()
            open("nested")
            read(20)
            local before = reader.stop_plugin()
            make_version_1()

            local seen = {}
            reader.start_plugin(true, function() watch(seen) end)
            no_opening_line()
            open("nested")
            read(4)
            assert_eq(seen.rows.page_view or 0, 0, "not at once")
            read(16)
            reader.run_timers(2.5)
            for _ = 1, 40 do reader.run_timers(0.2) end
            assert_eq(seen.rows.page_view >= #before.page_view, true)
            local answer, busy = profile()
            local all = seen.rows.page_view
            assert_eq(busy, 0)
            read(30)
            sleep(20)
            assert_eq(seen.rows.page_view, all, "each page once")
            assert_eq(seen.saved, 1)
            assert_eq({ answer.snap.first_day, answer.snap.totals.pages > 25 },
                { sums_of(before).first_day, true })
            read(2)
            local last = profile().snap
            assert_eq(last, sums_of(reader.rows()))
            local rows = reader.stop_plugin()
            assert_eq(#rows.page_view > #before.page_view + 50, true)
            for i, view in ipairs(before.page_view) do
                assert_eq({ rows.page_view[i].id, rows.page_view[i].words, rows.page_view[i].chapter_pages_left },
                    { view.id, view.words, nil })
            end
            assert_eq(rows.page_view[#before.page_view + 1].chapter_pages_left ~= nil, true)
            assert_eq(tonumber(sql("SELECT value FROM meta WHERE key = 'schema_version'")[1]), 4)

            seen = {}
            reader.start_plugin(true, function() watch(seen) end)
            assert_eq(profile().snap.totals, last.totals)
            assert_eq(seen.rows.page_view < 10, true, "not again")
            reader.stop_plugin()
        end
        -- Sums of another version are thrown away, and all is read once.
        do
            reader.start_plugin()
            open("nested")
            profile()
            read(60)
            local rows = reader.stop_plugin()
            assert_eq(state_of("profile") ~= nil, true)
            local s = require("readingprofile_store").open(reader.db_path, SQ3, {})
            local state = s:get_state("profile")
            state.version, state.model_version = "profile-0", state.model_version and "profile-0"
            s:set_state("profile", state)
            s:flush(true)
            s:close()
            local _, discarded = require("readingprofile_tally").new(state_of("profile"),
                require("readingprofile_constants").defaults)
            assert_eq(discarded and true, true, "the test made it an old one")
            local seen = {}
            reader.start_plugin(true, function() watch(seen) end)
            assert_eq(profile().snap, sums_of(rows))
            assert_eq(seen.rows.page_view, #rows.page_view)
            open("nested")
            read(55)
            reader.stop_plugin()
            assert_eq(seen.saved, 1)
            seen = {}
            reader.start_plugin(true, function() watch(seen) end)
            no_opening_line()
            open("nested")
            assert_eq(seen.loaded, 0, "someone may turn the page at once")
            for _ = 1, 45 do
                read(1)
                reader.run_timers(1.5)
            end
            assert_eq(seen.loaded, 0, "nor while pages are turned, however long")
            reader.run_timers(2.5)
            assert_eq(seen.loaded, 1, "after two seconds of rest")
            read(5)
            profile()
            assert_eq(seen.loaded, 1)
            assert_eq((seen.rows.page_view or 0) < 60, true, "not again")
            reader.stop_plugin()
        end
        -- After a crash the rest is read from the file.
        do
            local seen = {}
            reader.start_plugin()
            open("nested")
            profile()
            read(55)
            sleep(20) -- saves the sums
            read(45)  -- and two flushes without them
            reader.run_timers(1) -- the speeds go there a moment later
            -- The file as it is now, without what still waits.
            local files = {}
            for _, side in ipairs({ "", "-wal" }) do
                local file = io.open(reader.db_path .. side, "rb")
                files[side] = file and file:read("*a")
                if file then file:close() end
            end
            reader.stop_plugin()
            for side, bytes in pairs(files) do
                local file = io.open(reader.db_path .. side, "wb")
                file:write(bytes)
                file:close()
            end

            local views = tonumber(sql("SELECT count(*) FROM page_view")[1])
            local upto = tonumber(state_of("profile").upto.page_view)
            assert_eq(upto >= 55 and upto < views, true, upto .. " of " .. views)
            reader.start_plugin(true, function() watch(seen) end)
            local snap = profile().snap
            assert_eq(seen.rows.page_view, views - upto, "only what was missing")
            assert_eq(snap, sums_of(reader.rows()))
            assert_eq(snap.totals.pages > 20, true)
            reader.stop_plugin()
        end
    end,

    ["a slow device is busy for a while, in small slices, and also without a book"] = function()
        reader.start_plugin()
        open("hindi")
        read(90)
        reader.stop_plugin()
        sql("DELETE FROM model_state")
        local seen = {}
        reader.start_plugin(true, function() watch(seen) end)
        on_a_slow_device(400, function()
            assert_eq({ reader.recorder.profile() }, { nil, "busy" })
            for _ = 1, 10 do reader.run_timers(0.2) end
            assert_eq({ reader.recorder.profile() }, { nil, "busy" })
        end)
        assert_eq(seen.most <= 20, true, "rows at a time: " .. seen.most)
        for _ = 1, 200 do reader.run_timers(0.2) end
        local answer
        on_a_slow_device(400, function() answer = reader.recorder.profile() end)
        assert_eq(answer ~= nil, true, "it went on by itself")
        assert_eq(answer.snap, sums_of(reader.rows()))
        assert_eq(#answer.speeds, 1)
        reader.stop_plugin()
    end,

    ["new pages while it is catching up are neither lost nor counted twice"] = function()
        reader.start_plugin()
        open("arabic")
        read(90)
        reader.stop_plugin()
        make_version_1()
        reader.start_plugin(true)
        on_a_slow_device(30, function()
            open("arabic")
            assert_eq({ reader.recorder.profile() }, { nil, "busy" })
            for _ = 1, 45 do
                read(1)
                reader.run_timers(0.2)
            end
        end)
        assert_eq(profile().snap, sums_of(reader.rows()))
        reader.stop_plugin()
    end,

    ["asking writes nothing, and what still waits is in the answer"] = function()
        reader.start_plugin()
        open("long_title")
        read(30)
        reader.stop_plugin()
        for _, start_from in ipairs({ "sums", "nothing" }) do
            if start_from == "nothing" then sql("DELETE FROM model_state") end
            local written = 0
            reader.start_plugin(true, function()
                local store = require("readingprofile_store")
                local real = store.open
                store.open = function(...)
                    local s, err = real(...)
                    local flush = s.flush
                    s.flush = function(...)
                        written = written + 1
                        return flush(...)
                    end
                    return s, err
                end
            end)
            no_opening_line()
            open("long_title")
            read(7)
            local flushed, on_disk = written, tonumber(sql("SELECT count(*) FROM page_view")[1])
            local snap = profile().snap
            assert_eq({ written, tonumber(sql("SELECT count(*) FROM page_view")[1]) }, { flushed, on_disk }, start_from)
            local rows = reader.rows() -- this writes them
            assert_eq(#rows.page_view > on_disk, true, "some did wait")
            assert_eq(snap, sums_of(rows), start_from)
            reader.stop_plugin()
            assert_eq(state_of("speed") ~= nil, true)
        end
    end,

    ["relearning, too, takes what waits: the model is as if it had seen each page once"] = function()
        reader.start_plugin()
        open("many")
        read(30)
        reader.stop_plugin()
        sql("DELETE FROM model_state")
        local is_unreadable = true
        reader.start_plugin(true, function()
            local store = require("readingprofile_store")
            local real = store.open
            store.open = function(...)
                local s, err = real(...)
                local rows = s.rows
                s.rows = function(self, name, ...)
                    if is_unreadable and name == "page_view" then return nil, "busy" end
                    return rows(self, name, ...)
                end
                return s, err
            end
        end)
        no_opening_line()
        open("main") -- a new one: pages read again teach nothing
        read(9)
        sleep(20) -- these are in the file
        read(6)   -- and these aren't
        is_unreadable = false
        profile()
        read(5)
        reader.stop_plugin()
        local once = state_of("speed")
        sql("DELETE FROM model_state")
        reader.start_plugin(true)
        profile()
        reader.stop_plugin()
        local again = state_of("speed")
        assert_eq(once ~= nil and once.books["2"] ~= nil, true)
        assert_eq(again, once)
    end,

    ["when_ready: once, after a rest, never after the book is closed, also without a book"] = function()
        -- When_ready: once, after a rest, or at once; never after the book is closed.
        do
            local seen, calls = {}, 0
            local function called() calls = calls + 1 end
            reader.start_plugin(false, function() watch(seen) end)
            no_opening_line()
            open("no_title")
            assert_eq(reader.recorder.when_ready(called), true)
            for _ = 1, 3 do
                read(1)
                reader.run_timers(1.5)
            end
            assert_eq({ calls, seen.loaded }, { 0, 0 }, "it doesn't load them itself")
            reader.run_timers(2.5)
            reader.run_timers(0.1)
            assert_eq({ calls, seen.loaded }, { 1, 1 })
            reader.run_timers(5)
            assert_eq(calls, 1)
            reader.recorder.when_ready(called)
            assert_eq(calls, 2, "at once")
            reader.recorder.forget(99) -- they are loaded anew
            for _ = 1, 5 do reader.run_timers(2.5) end
            assert_eq(calls, 2, "still once")
            local lines = quietly(function() reader.recorder.when_ready(function() error("secret") end) end)
            assert_eq({ #lines, lines[1]:find("secret") }, { 1, nil })
            reader.stop_plugin()

            reader.start_plugin(true)
            no_opening_line()
            open("no_title")
            reader.recorder.when_ready(called)
            reader.close()
            open("no_title")
            reader.run_timers(2.5)
            reader.run_timers(0.1)
            assert_eq(calls, 2, "that book is closed")
            reader.recorder.set_on(false, require("apps/reader/readerui").instance.readingprofile.recorder)
            assert_eq({ reader.recorder.when_ready(called), calls }, { nil, 2 })
            reader.recorder.set_on(true)
            reader.stop_plugin()
        end
        -- When_ready without a book: after a rest, not in sleep, and nothing runs when nobody waits.
        do
            local Device, UIManager = require("device"), require("ui/uimanager")
            local seen, calls = {}, 0
            local function called() calls = calls + 1 end
            local function hooks() return #(UIManager.event_hook.InputEvent or {}) end
            local function touch() reader.device() end
            reader.start_plugin()
            assert_eq(reader.recorder.when_ready(called), true)
            assert_eq({ calls, #UIManager._task_queue, (io.open(reader.db_path)) }, { 1, 0, nil }, "no history: no file")
            open("no_title")
            read(30)
            reader.stop_plugin()

            reader.start_plugin(true, function() watch(seen) end)
            local before = hooks()
            for _ = 1, 3 do touch() reader.run_timers(5) end
            assert_eq({ seen.loaded, #UIManager._task_queue }, { 0, 0 }, "nobody asked")
            reader.recorder.when_ready(called)
            assert_eq(hooks(), before + 1)
            for _ = 1, 4 do reader.run_timers(1.5) touch() end
            assert_eq({ calls, seen.loaded }, { 1, 0 }, "someone is touching it")
            Device.screen_saver_mode = true
            for _ = 1, 4 do reader.run_timers(2.5) end
            assert_eq({ calls, seen.loaded, #UIManager._task_queue }, { 1, 0, 0 }, "asleep, and nothing scheduled")
            Device.screen_saver_mode = false
            touch()
            for _ = 1, 3 do reader.run_timers(2.5) end
            assert_eq({ calls, seen.loaded, hooks(), #UIManager._task_queue }, { 2, 1, before, 0 })
            assert_eq(profile().snap, sums_of(reader.rows()))
            reader.stop_plugin()
        end
    end,

    ["a history that can't be opened is an error, not an empty profile"] = function()
        quietly(function()
            reader.start_plugin()
            local file = io.open(reader.db_path, "wb")
            file:write(("not a database "):rep(400))
            file:close()
            require("readingprofile_store").open = function() return nil, "busy" end
            assert_eq({ reader.recorder.profile() }, { nil, "error" })
            reader.close()
            reader.recorder.stop()
        end)
        os.remove(reader.db_path)
    end,

    ["an error in the sums or the speeds costs only them"] = function()
        -- An error in the sums: no profile, but recording and the model go on.
        do
            local lines = quietly(function()
                reader.start_plugin()
                local tally = getmetatable(require("readingprofile_tally").new()).__index
                open("mixed")
                profile()
                tally.add = function() error("secret title") end
                read(60)
                assert_eq({ reader.recorder.profile() }, { nil, "error" })
                assert_eq((reader.recorder.is_running()), true)
                sleep(20)
            end)
            assert_eq(#lines, 1)
            assert_eq(lines[1]:find("secret"), nil)
            assert_eq(#reader.stop_plugin().page_view, 61)
            assert_eq(state_of("profile"), nil, "what may be half changed isn't saved")
            assert_eq(state_of("speed") ~= nil, true)
            -- The next run reads it all.
            reader.start_plugin(true)
            assert_eq(profile().snap, sums_of(reader.rows()))
            reader.stop_plugin()
        end
        -- An error in the speeds: a profile without them, and the model stays.
        do
            local lines = quietly(function()
                reader.start_plugin()
                open("mixed")
                read(25)
                local model = getmetatable(require("readingprofile_speedmodel").new()).__index
                local real = model.clean_wpm
                model.clean_wpm = function() error("no") end
                local answer = profile()
                assert_eq({ answer.speeds, answer.predict, answer.snap.totals.pages > 10 }, { {}, nil, true })
                model.clean_wpm = real
                assert_eq(#profile().speeds, 1, "it is still there")
                read(25)
                sleep(20)
            end)
            assert_eq(#lines, 1)
            reader.stop_plugin()
            assert_eq(state_of("speed").books["1"] ~= nil, true)
        end
    end,

    ["the speeds, and a forecast once the speed is settled"] = function()
        local C = require("readingprofile_constants").defaults
        local speed -- the same book at the same pace, so for both
        -- { what, book, the language of its sums, how many speeds are told }
        each_case({ { "a novel", "novel", "en", 1 }, { "one that doesn't say its language", "unsaid", "none", 0 } }, function(row)
            reader.start_plugin()
            open(row[2])
            read(10)
            local early = profile()
            assert_eq({ #early.speeds, early.predict }, { row[4], nil })
            if early.speeds[1] then assert_eq(early.speeds[1].lang, row[3]) end
            for _ = 1, 3 do
                read(50, 25)
                reader.wait(86400)
            end
            read(1)
            local answer = profile()
            assert_eq({ #answer.speeds, answer.snap.langs[row[3]].units > C.PROFILE_SPEED_MIN_UNITS }, { row[4], true })
            speed = answer.speeds[1] or speed
            assert_eq({ speed.learning, speed.low < speed.wpm, speed.wpm < speed.high }, { false, true, true })
            local s = answer.predict(2000, 10)
            assert_eq(s > 2000 / speed.high * 60 and s < 3 * 2000 / speed.low * 60, true)
            reader.close()
            assert_eq(profile().predict, nil, "no book is open")
            reader.stop_plugin()
        end)
    end,

    ["what the page keeps is there the next time, and is a copy"] = function()
        reader.start_plugin()
        open("poems")
        read(2)
        local kept = { noun = "owl", since_day = 20000, told = { seen = { ["share:1"] = 20000 } } }
        assert_eq({ reader.recorder.keep(kept) }, { true })
        kept.noun = "bird"
        local first = profile().kept
        assert_eq(first.noun, "owl")
        first.noun = "tea"
        assert_eq(profile().kept.noun, "owl")
        reader.stop_plugin()
        reader.start_plugin(true)
        assert_eq(profile().kept, { noun = "owl", since_day = 20000, told = { seen = { ["share:1"] = 20000 } } })
        assert_eq((reader.recorder.keep("nonsense")), false)
        -- Also when nothing else has to be written.
        open("poems")
        read(2)
        reader.close()
        assert_eq(reader.recorder.keep({ noun = "bat" }), true)
        reader.stop_plugin()
        assert_eq(state_of("profile_type"), { noun = "bat" })
        reader.start_plugin(true)
        reader.stop_plugin()
    end,
}
