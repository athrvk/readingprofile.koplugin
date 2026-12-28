-- SPDX-License-Identifier: AGPL-3.0-or-later
-- "You may have drifted off": in a real reader, from the reading to the way back.
local DataStorage = require("datastorage")
local Event = require("ui/event")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local Widget = require("ui/widget/widget")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local BOOK = DataStorage:getDataDir() .. "/doze.epub"
local PDF = DataStorage:getDataDir() .. "/doze.pdf"
books.novel(BOOK)
books.pdf(PDF, function() return true end, 60)

local handlers = UIManager.event_handlers
local STEADY, SLOW = 30, 5

local function band()
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == "readingprofile_opening" then return widget end
    end
end

-- Lets the line come, if there is one, and says what it is.
local function line()
    local words
    local screen = require("readingprofile_screen")
    local real = screen.band
    screen.band = function(spec, ...)
        words = spec.big .. (spec.say and "\n" .. spec.say or "")
        return real(spec, ...)
    end
    reader.pump()
    for _ = 1, 3 do if not band() then reader.run_timers(2.5) end end
    screen.band = real
    return band() and words and words:gsub("\194\160", " "):gsub("\226\129[\166-\169]", "") or nil
end

local function start()
    reader.start_plugin()
    G_reader_settings:saveSetting("readingprofile", { line_hint = true, line_no_page = true, installed = true })
    G_reader_settings:saveSetting("auto_suspend_timeout_seconds", 900)
end

local function turn(ui, seconds)
    reader.wait(seconds)
    reader.swipe()
    return ui:getCurrentPage()
end

-- A clock of another plugin, instead of KOReader's sleep.
local clock

-- Reads, ever slower, and falls asleep. Returns the last page at the usual pace.
local function doze_off(ui, by_button, by_clock)
    for _ = 1, STEADY - 1 do turn(ui, 60) end
    local own = ui:getCurrentPage()
    turn(ui, 60)
    for _ = 1, SLOW do turn(ui, 130) end
    if by_clock then
        reader.wait(by_clock)
        clock = Widget:new{ covers_fullscreen = true, dimen = Screen:getSize() }
        UIManager:show(clock)
        reader.pump()
        return own
    end
    reader.wait(900)
    if by_button then
        handlers.PowerRelease()
        -- Many devices draw their sleep picture before they say Suspend.
        local picture = Widget:new{ name = "ScreenSaver", covers_fullscreen = true, dimen = Screen:getSize() }
        UIManager:show(picture)
        UIManager:close(picture)
    else
        UIManager:suspend()
    end
    UIManager:broadcastEvent(Event:new("Suspend"))
    reader.pump()
    return own
end

local function wake(hours)
    reader.wait(hours * 3600)
    if clock then
        UIManager:close(clock)
        clock = nil
    else
        UIManager:broadcastEvent(Event:new("Resume"))
    end
end

local function clean_up()
    G_reader_settings:delSetting("auto_suspend_timeout_seconds")
    return reader.stop_plugin()
end

-- These two only leave word why; the event itself comes from doze_off.
local function run(fn)
    return function()
        local suspend, release = handlers.Suspend, handlers.PowerRelease
        handlers.Suspend, handlers.PowerRelease = function() end, function() end
        local ok, err = pcall(fn)
        handlers.Suspend, handlers.PowerRelease = suspend, release
        if not ok then error(err, 0) end
    end
end

local function touch(ges, x, y) reader.gesture({ ges = ges, pos = { x = x, y = y } }) end

return {
    ["at a wake: the finger on the line leads back, and KOReader's way back returns"] = run(function()
        start()
        -- Switched on only after the book was opened.
        local set = G_reader_settings:readSetting("readingprofile")
        set.opening = false
        local ui = reader.open_new(BOOK)
        set.opening = nil
        local own = doze_off(ui)
        local slept_on = ui:getCurrentPage()
        assert_eq(slept_on, own + SLOW + 1)
        wake(7)
        assert_eq(line(), "You may have drifted off around page " .. own .. "\nTap here to go back to it.")
        local at = band().dimen
        touch("touch", 300, at.y + 20)
        assert_eq(band() ~= nil, true, "the finger is only down")
        touch("tap", 300, at.y + 20)
        assert_eq({ ui:getCurrentPage(), band() }, { own, nil })
        assert_eq(UIManager:getTopmostVisibleWidget(), ui, "the book's own menu down there stays shut")
        ui.link:onGoBackLink()
        assert_eq(ui:getCurrentPage(), slept_on)
        clean_up()
    end),

    ["any other touch closes it and is the book's; it is said once"] = run(function()
        start()
        local ui = reader.open_new(BOOK)
        -- The pages of the printed book, in the foreword.
        local function with_labels(label)
            ui.pagemap.wantsPageLabels = function() return true end
            ui.pagemap.getXPointerPageLabel = function() return label end
            ui.pagemap.cleanPageLabel = function(_, own) return own or "" end
        end
        doze_off(ui)
        with_labels("xiv")
        wake(7)
        assert_eq((line() or ""):match("around page [^\n]*"), "around page xiv")
        local page = ui:getCurrentPage()
        reader.tap(560, 400)
        assert_eq({ ui:getCurrentPage(), band() }, { page + 1, nil })
        clean_up()

        -- With a clock that has fractions, as real ones have, and KOReader started anew.
        start()
        reader.wall = reader.wall + 0.123456789
        ui = reader.open_new(BOOK)
        local own = doze_off(ui)
        with_labels("")
        wake(7)
        assert_eq((line() or ""):match("around page [^\n]*"), "around page " .. own, "before the first label")
        band():leave()
        reader.stop_plugin()
        reader.start_plugin(true)
        reader.open(BOOK)
        assert_eq((line() or ""):find("drifted"), nil, "at the next opening")
        clean_up()
        reader.wall = math.floor(reader.wall)
    end),

    ["at the next opening, in another font size"] = run(function()
        start()
        local ui = reader.open_new(BOOK)
        local own = doze_off(ui)
        local xp, count = ui.document:getPageXPointer(own), ui.document:getPageCount()
        local size = ui.document.configurable.font_size
        reader.stop_plugin()
        reader.wait(8 * 3600)
        reader.start_plugin(true)
        require("docsettings"):open(BOOK):saveSetting("copt_font_size", size + 6):flush()
        ui = reader.open(BOOK)
        assert_eq(ui.document:getPageCount() > count, true)
        local now = ui.document:getPageFromXPointer(xp)
        assert_eq((line() or ""):find("around page " .. now, 1, true) ~= nil, true, "page " .. now)
        local at = band().dimen
        touch("tap", 300, at.y + 20)
        assert_eq(ui:getCurrentPage(), now)
        clean_up()
    end),

    ["a PDF has page numbers only"] = run(function()
        start()
        local ui = reader.open_new(PDF)
        ui:handleEvent(Event:new("SetScrollMode", false))
        local own = doze_off(ui)
        wake(2)
        assert_eq((line() or ""):find("around page " .. own, 1, true) ~= nil, true)
        touch("tap", 300, band().dimen.y + 20)
        assert_eq(ui:getCurrentPage(), own)
        clean_up()
    end),

    ["a clock as lock screen, which comes shortly before the sleep, is one"] = run(function()
        each_case({ { "14 minutes 45", 885, true }, { "a clock after a minute is only a window", 60, false } }, function(row)
            start()
            local own = doze_off(reader.open_new(BOOK), false, row[2])
            wake(7)
            local said = line()
            local view = reader.stop_plugin().page_view
            G_reader_settings:delSetting("auto_suspend_timeout_seconds")
            assert_eq((said or ""):find("around page " .. own, 1, true) ~= nil, row[3])
            assert_eq(view[#view].sleep_cause, row[3] and "software" or nil)
        end)
    end),

    ["nothing: by the button, too soon, switched off"] = run(function()
        each_case({
            { "the button", true, 7 },
            { "half an hour", false, 0.5 },
            { "switched off while the book is open", false, 7, true },
        }, function(row)
            start()
            doze_off(reader.open_new(BOOK), row[2])
            if row[4] then G_reader_settings:saveSetting("readingprofile", { installed = true, opening = false }) end
            wake(row[3])
            local said = line()
            clean_up()
            assert_eq(said, nil)
        end)
    end),
}
