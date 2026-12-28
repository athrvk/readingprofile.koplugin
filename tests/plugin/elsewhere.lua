-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Reading on other devices, from KOReader's own statistics: its real plugin writes them
-- beside ours, and its real sync brings the pages of a second device.
local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")
-- After the fixture: it sets up what KOReader needs before its windows.
local PluginLoader = require("pluginloader")
local UIManager = require("ui/uimanager")
local time = require("ui/time")

local PLUGIN = "plugins/statistics.koplugin"
local HERE = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
local PHONE = DataStorage:getSettingsDir() .. "/phone.sqlite3"
local BOOK = DataStorage:getDataDir() .. "/elsewhere.epub"

local real_time, real_elapsed = os.time, UIManager.getElapsedTimeSinceBoot

local function sql(path, text)
    local conn = SQ3.open(path)
    local value = conn:rowexec(text)
    conn:close()
    return tonumber(value) or value
end

local function read(pages)
    local function page() return require("apps/reader/readerui").instance.document:getCurrentPage() end
    for _ = 1, pages do
        local before = page()
        reader.wait(40)
        reader.swipe("west")
        assert_eq(page() > before, true, "the page didn't turn")
    end
end

-- Both plugins and a new history, on the clocks of the test.
local function with_both(run)
    local lua_path, interval = package.path, G_reader_settings:readSetting("auto_save_settings_interval_minutes")
    local recorder = reader.start_plugin()
    for _, path in ipairs({ HERE, PHONE }) do os.remove(path) end
    G_reader_settings:delSetting("statistics")
    package.path = PLUGIN .. "/?.lua;" .. lua_path
    os.time = function(date) -- luacheck: ignore
        if date then return real_time(date) end
        return math.floor(reader.wall)
    end
    UIManager.getElapsedTimeSinceBoot = function() return time.s(reader.boot) end
    local statistics = dofile(PLUGIN .. "/main.lua")
    statistics.path, statistics.name = PLUGIN, "statistics"
    table.insert(PluginLoader.enabled_plugins, statistics)
    local ok, err = xpcall(function()
        books.long_title(BOOK)
        reader.wait(5 * 3600)
        reader.open_new(BOOK)
        -- KOReader's statistics have a message the first time.
        while UIManager:getTopmostVisibleWidget().name ~= "ReaderUI" do
            UIManager:close(UIManager:getTopmostVisibleWidget())
        end
        run(recorder, statistics)
    end, debug.traceback)
    reader.close()
    reader.recorder.stop()
    os.time = real_time -- luacheck: ignore
    UIManager.getElapsedTimeSinceBoot = real_elapsed
    package.path = lua_path
    reader.use_plugins({})
    G_reader_settings:delSetting("statistics")
    if interval == nil then G_reader_settings:delSetting("auto_save_settings_interval_minutes") end
    if not ok then error(err, 0) end
end

-- KOReader writes its pages now, as it does every 50 of them.
local function statistics_saved() require("apps/reader/readerui").instance.statistics:insertDB() end

-- What the profile has from elsewhere, in seconds, and the seconds in total.
local function counted(recorder)
    local history, why
    for _ = 1, 50 do
        history, why = recorder.profile(true)
        if history then break end
        assert_eq(why, "busy")
        reader.run_timers(0.1)
    end
    return history.all.totals.elsewhere_s or 0, history.all.totals.read_s - history.snap.totals.read_s, history
end

-- The phone has what this device has uploaded, and `pages` more of a minute each. Then
-- KOReader syncs the two.
local function sync(statistics, md5, start_ts, pages)
    if not io.open(PHONE, "r") then
        sql(HERE, "PRAGMA wal_checkpoint(TRUNCATE)")
        local from, to = assert(io.open(HERE, "rb")), assert(io.open(PHONE, "wb"))
        to:write(from:read("*a"))
        from:close()
        to:close()
        sql(PHONE, "INSERT INTO book (title, authors, md5) VALUES ('Only on the phone', 'N', 'ffff')")
    end
    local conn = SQ3.open(PHONE)
    for i = 0, pages - 1 do
        conn:exec(("INSERT INTO page_stat_data SELECT id, %d, %d, 60, 300 FROM book WHERE md5 = '%s'"):format(i + 1,
            math.floor(start_ts) + 60 * i, md5))
    end
    conn:close()
    assert_eq(statistics.onSync(HERE, HERE .. ".none", PHONE), true)
    os.remove(HERE .. ".none")
end

return {
    ["only what KOReader's sync brings counts as read elsewhere, once"] = function()
        with_both(function(recorder, statistics)
            read(12)
            local ui = require("apps/reader/readerui").instance
            local md5 = ui.readingprofile.recorder.checksum
            -- The page stays open while the device sleeps, and the phone goes on with the book.
            reader.device("Suspend")
            local asleep_ts = reader.wall
            reader.wait(7200)
            -- KOReader's statistics go on when the device wakes, and it is unlocked much later.
            ui.statistics:onResume()
            reader.wait(900)
            reader.device("Resume")
            read(8)
            assert_eq((counted(recorder)), 0, "with the book open")
            reader.close()
            assert_eq((counted(recorder)), 0, "all of it was read here")
            assert_eq(sql(HERE, "SELECT count(*) FROM page_stat_data") >= 18, true, "KOReader has them, too")

            sync(statistics, md5, asleep_ts + 600, 10)
            local other_s, more_s, history = counted(recorder)
            assert_eq({ other_s, more_s }, { 600, 600 }, "the same book, during the sleep")
            assert_eq(history.all.totals.books, 1)
            assert_eq(history.all.days[history.all.today].elsewhere_s, 600, "today, by the clock here")
            sync(statistics, "ffff", asleep_ts + 3600, 5)
            other_s, more_s, history = counted(recorder)
            assert_eq({ other_s, more_s }, { 900, 900 }, "a book that was never opened here")
            assert_eq({ history.all.totals.books, history.all.books[-2].title }, { 2, "Only on the phone" })
            assert_eq(history.snap.totals.books, 1)

            local data = require("readingprofile_profile").read({})
            local labels = {}
            for _, item in ipairs(require("readingprofile_details").home(data).spec.rows) do
                if item[1] == data.say("details.total") then
                    for i, row in ipairs(item.open().spec.rows) do labels[i] = row[1] or row end
                end
            end
            assert_eq({ labels[1], labels[2], labels[3], labels[4] }, { data.say("details.time_read"),
                data.say("details.elsewhere"), data.say("details.pages"), data.say("details.days_read") })

            recorder.stop()
            recorder = reader.start_plugin(true)
            assert_eq((counted(recorder)), 900, "after a restart")
            sql(HERE, "DELETE FROM page_stat_data WHERE id_book = (SELECT id FROM book WHERE md5 = 'ffff')")
            assert_eq((counted(recorder)), 600, "what a sync takes away is gone here, too")
        end)
    end,

    ["what isn't to be known here doesn't come back through KOReader's statistics"] = function()
        with_both(function(recorder, statistics)
            read(3)
            local ui = require("apps/reader/readerui").instance
            local md5 = ui.readingprofile.recorder.checksum
            recorder.set_on(false, ui.readingprofile.recorder)
            read(3)
            recorder.set_on(true, ui.readingprofile.recorder)
            read(3)
            reader.close()
            assert_eq((counted(recorder)), 0, "read while recording was off")
            sync(statistics, md5, reader.wall + 60, 10)
            reader.wait(3600)
            local other_s, _more, history = counted(recorder)
            assert_eq(other_s, 600)

            G_reader_settings:readSetting("readingprofile").elsewhere = false
            assert_eq((counted(recorder)), 0, "switched off")
            G_reader_settings:readSetting("readingprofile").elsewhere = nil

            reader.open(BOOK)
            read(3)
            reader.close()
            assert_eq(recorder.forget(next(history.snap.books)), true)
            reader.wait(60)
            reader.open(BOOK)
            read(3)
            reader.close()
            assert_eq((counted(recorder)), 0, "a deleted book")

            reader.open(BOOK)
            read(1)
            local _s, _m, now = counted(recorder)
            assert_eq(recorder.forget(next(now.snap.books)), true)
            read(3)
            statistics_saved()
            assert_eq((counted(recorder)), 0, "deleted while it is open")
            reader.close()
            reader.wait(60)
            sql(HERE, "DELETE FROM page_stat_data WHERE start_time = (SELECT min(start_time) FROM page_stat_data)")
            assert_eq((counted(recorder)), 0, "and all is read again after that")
        end)
    end,

    ["without KOReader's statistics, or with a file that can't be read, the profile is as before"] = function()
        with_both(function(recorder)
            read(6)
            reader.close()
            for _, content in ipairs({ false, "", "no database at all" }) do
                for _, ending in ipairs({ "", "-wal", "-shm" }) do os.remove(HERE .. ending) end
                if content then
                    local file = io.open(HERE, "wb")
                    file:write(content)
                    file:close()
                end
                local other_s, _more, history = counted(recorder)
                assert_eq({ other_s, history.snap.totals.pages > 0 }, { 0, true }, tostring(content))
            end
        end)
    end,
}
