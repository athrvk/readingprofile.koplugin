-- SPDX-License-Identifier: AGPL-3.0-or-later
-- tools/koreader_statistics.lua against the real thing: KOReader's own statistics
-- plugin runs in a real reader, and after every step both must give the same
-- average time per page and the same pages left in the chapter.
local DataStorage = require("datastorage")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local time = require("ui/time")

package.path = TEST_ROOT .. "/?.lua;" .. package.path
local statistics = require("tools.koreader_statistics")
local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local PLUGIN = "plugins/statistics.koplugin"
local BOOK = DataStorage:getDataDir() .. "/statistics.epub"

-- Our own chance: math.random differs between builds.
local function dice(seed)
    return function(n)
        seed = seed * 48271 % 2147483647
        return seed % n + 1
    end
end

local real_time, real_elapsed = os.time, UIManager.getElapsedTimeSinceBoot

-- A new history with KOReader's plugin only, on the clocks of the test.
local function with_statistics(run)
    reader.close()
    os.remove(DataStorage:getSettingsDir() .. "/statistics.sqlite3")
    G_reader_settings:delSetting("statistics")
    local interval = G_reader_settings:readSetting("auto_save_settings_interval_minutes")
    local lua_path = package.path
    package.path = PLUGIN .. "/?.lua;" .. lua_path
    G_reader_settings:saveSetting("auto_save_settings_interval_minutes", 15)
    os.time = function(date) -- luacheck: ignore
        if date then return real_time(date) end
        return math.floor(reader.wall)
    end
    UIManager.getElapsedTimeSinceBoot = function() return time.s(reader.boot) end
    local plugin = dofile(PLUGIN .. "/main.lua")
    plugin.path, plugin.name = PLUGIN, "statistics"
    reader.use_plugins({ plugin })
    local ok, err = xpcall(run, debug.traceback)
    reader.close()
    os.time = real_time -- luacheck: ignore
    UIManager.getElapsedTimeSinceBoot = real_elapsed
    package.path = lua_path
    reader.use_plugins({})
    G_reader_settings:delSetting("statistics")
    if interval then
        G_reader_settings:saveSetting("auto_save_settings_interval_minutes", interval)
    else
        G_reader_settings:delSetting("auto_save_settings_interval_minutes")
    end
    if not ok then error(err, 0) end
end

-- Reads at random and compares. mode: page, two, scroll.
local function compare(mode, seed, steps)
    with_statistics(function()
        local roll = dice(seed)
        local ours = statistics.new()
        local ui = reader.open_new(BOOK)
        local function page() return ui.document:getCurrentPage() end
        local seen, counted = { starts = 0, reopened = 0, slept = 0, layouts = 0 }, 0

        local function same(what)
            local theirs = ui.statistics.avg_time
            if theirs ~= theirs then theirs = nil end
            assert_eq(ours.avg_s, theirs, "average after " .. what)
            local ticks = {}
            for i, item in ipairs(ui.toc.toc) do ticks[i] = item.page end
            local count = ui.document:getPageCount()
            local left, starts = statistics.pages_left(ticks, page(), count)
            assert_eq(left, ui.toc:getChapterPagesLeft(page()) or ui.document:getTotalPagesLeft(page()),
                "pages left after " .. what)
            assert_eq(starts, ui.toc:isChapterStart(page()), "chapter start after " .. what)
            if starts then seen.starts = seen.starts + 1 end
            if theirs and theirs ~= 60 then counted = counted + 1 end
        end
        local function opened()
            ours:open(reader.wall, reader.boot, page(), ui.document:getPageCount())
        end
        local function moved()
            ours:arrive(reader.wall, reader.boot, page())
            ours:settle(reader.wall)
        end
        local function layout(change)
            change()
            reader.run_timers(1)
            ours:arrive(reader.wall, reader.boot, page())
            ours:rerendered(reader.wall, ui.document:getPageCount())
            ours:settle(reader.wall)
        end

        opened()
        if mode == "two" then layout(function() ui:handleEvent(Event:new("SetVisiblePages", 2)) end) end
        if mode == "scroll" then
            ui.view:onSetViewMode("scroll")
            reader.run_timers(1)
            moved()
        end
        same("opening")
        for step = 1, steps do
            local waited = ({ 2, 4.5, 20, 31.25, 47.5, 130, 700 })[roll(7)]
            reader.wait(waited)
            local x = roll(100)
            local what
            if x <= 60 then
                what = "a turn"
                if page() >= ui.document:getPageCount() - 2 then
                    ui:handleEvent(Event:new("GotoPage", 1))
                else
                    ui:handleEvent(Event:new("GotoViewRel", 1))
                end
                reader.pump()
                moved()
            elseif x <= 72 then
                what = "going back"
                ui:handleEvent(Event:new("GotoViewRel", -1))
                reader.pump()
                -- On the first page nothing moves.
                moved()
            elseif x <= 80 then
                what = "a jump"
                ui:handleEvent(Event:new("GotoPage", roll(ui.document:getPageCount())))
                reader.pump()
                moved()
            elseif x <= 88 then
                what = "a sleep"
                seen.slept = seen.slept + 1
                UIManager:broadcastEvent(Event:new("Suspend"))
                ours:suspend(reader.wall)
                reader.wait(500 * roll(5))
                UIManager:broadcastEvent(Event:new("Resume"))
                reader.pump()
                ours:resume(reader.wall, reader.boot)
            elseif x <= 93 then
                what = "a new font size"
                seen.layouts = seen.layouts + 1
                layout(function() ui:handleEvent(Event:new("ChangeSize", roll(2) == 1 and 2 or -2)) end)
            else
                what = "closing and opening"
                seen.reopened = seen.reopened + 1
                ours:close(reader.wall)
                reader.close()
                reader.wait(60 * roll(100))
                ui = reader.open(BOOK)
                opened()
            end
            same(what .. ", step " .. step)
        end
        assert_eq(seen.starts > 3 and seen.reopened > 1 and seen.slept > 2 and seen.layouts > 1, true,
            "too little happened: " .. mode)
        assert_eq(counted > steps / 2, true, "hardly ever an average")
    end)
end

books.stories(BOOK)

return {
    ["the same by page, with two pages side by side, and while scrolling"] = function()
        compare("page", 11, 90)
        compare("two", 12, 90)
        compare("scroll", 13, 90)
    end,
}
