-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Continuous view in a real reader: PDFs and comics open in it, e-books can be set to it.
local DataStorage = require("datastorage")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()
local FILES = { pdf = ".pdf", long_pdf = ".pdf", part_scanned = ".pdf", comic = ".cbz" }

function books.long_pdf(path) books.pdf(path, function() return true end, 24) end

local made = {}
local function book(name)
    if not made[name] then
        made[name] = DIR .. "/scroll_" .. name .. (FILES[name] or ".epub")
        books[name](made[name])
    end
    return made[name]
end

local function settle()
    for _ = 1, 30 do reader.run_timers(1) end
end

-- place: of the chapter line.
local function open(name, place)
    local footer = require("util").tableDeepCopy(require("apps/reader/modules/readerfooter").default_settings)
    footer.all_at_once, footer.battery, footer.wifi_status, footer.time = true, false, false, false
    G_reader_settings:saveSetting("footer", footer)
    G_reader_settings:saveSetting("reader_footer_mode", 1)
    if not FILES[name] then G_reader_settings:saveSetting("copt_view_mode", 1) end
    reader.start_plugin()
    G_reader_settings:saveSetting("readingprofile", { line = place or "bar", line_hint = true, installed = true, opening = false })
    local ui = reader.open_new(book(name))
    settle()
    return ui
end

-- The settings that the tests change, or KOReader because of them.
local function put_back(run)
    local before = {}
    for _, key in ipairs({ "footer", "reader_footer_mode", "copt_view_mode", "kopt_page_scroll", "copt_visible_pages" }) do
        before[key] = { G_reader_settings:readSetting(key) }
    end
    G_reader_settings:delSetting("kopt_page_scroll")
    local ok, err = xpcall(run, debug.traceback)
    for key, value in pairs(before) do
        if value[1] == nil then G_reader_settings:delSetting(key) else G_reader_settings:saveSetting(key, value[1]) end
    end
    if not ok then error(err, 0) end
end

-- Moves by so many screens, as one drag of a finger with a few stops on the way.
local function drag(ui, screens)
    local px = screens * ui.dimen.h
    local function move(part)
        if ui.rolling then
            ui.rolling:_gotoPos(math.floor(ui.rolling.current_pos + px * part))
        else
            ui.paging:onScrollPanRel(math.floor(px * part))
        end
    end
    for _ = 1, 3 do
        reader.input(function()
            UIManager.currently_scrolling = true
            move(0.25)
        end)
    end
    reader.input(function()
        move(0.25)
        UIManager.currently_scrolling = false
        UIManager:setDirty(ui.dialog, "partial")
    end)
end

-- { seconds, screens }: waits, then moves. Whole screens are a tap.
local function go(ui, steps)
    for _, step in ipairs(steps) do
        reader.wait(step[1])
        if step[2] == 1 then reader.tap() elseif step[2] == -1 then reader.swipe("east") else drag(ui, step[2]) end
        settle()
    end
end

local function times(n, ...)
    local list = {}
    for i = 1, n do list[i] = { ... } end
    return list
end

local function display(ui) return ui.readingprofile.recorder.listener end

local spec = {}

spec["rows: every part once, and how somebody got there"] = function()
    -- { what, book, steps, how each view began, whether each was counted }. Where a page ends
    -- KOReader goes less far than it was asked to.
    each_case({
        { "a comic, screen by screen", "comic", times(3, 30, 1), "open forward forward forward", "1 1 1 1" },
        { "half screens", "comic", times(3, 30, 0.5), "open forward forward forward", "1 1 1 1" },
        { "in steps that are no view of their own", "comic", times(6, 10, 0.25), "open forward forward forward", "1 1 1 1" },
        { "back and on again", "comic", { { 30, 1 }, { 30, -1 }, { 5, 1 }, { 30, 1 } }, "open forward back forward forward",
            "1 1 0 0 1" },
        { "a text", "pdf", times(3, 30, 0.5), "open forward forward forward", "1 1 1 1" },
        { "an e-book", "stories", times(3, 30, 0.5), "open forward forward forward", "1 1 1 1" },
        { "a screen with text and a picture teaches nothing", "part_scanned", times(4, 30, 1),
            "open forward forward forward forward", "1 0 0 1 0" },
    }, function(row)
        put_back(function()
            local ui = open(row[2])
            go(ui, row[3])
            local now = require("readingprofile_scroll").screen(ui)
            local views, began, counted, sum, first = reader.stop_plugin().page_view, {}, {}, 0, nil
            for i, view in ipairs(views) do
                began[i], counted[i] = view.entered_by, view.counted
                sum, first = sum + view.page_share, first or view.progress * view.page_count
            end
            assert_eq(table.concat(began, " "), row[4])
            assert_eq(table.concat(counted, " "), row[5])
            assert_near(first + sum, now.bottom, 0.02, "all there was to see, once")
        end)
    end)
end

spec["a pan counts when it has come to rest, one that is taken back not at all"] = function()
    put_back(function()
        local ui = open("comic")
        reader.wait(30)
        local paging, seen = ui.paging, ui.readingprofile.recorder.pv
        -- KOReader lets it glide on after the finger is gone, with a timer.
        reader.input(function()
            UIManager.currently_scrolling = true
            paging:onScrollPanRel(300)
        end)
        assert_eq(seen.view.row.entered_by, "open", "still moving")
        paging:onScrollPanRel(300)
        reader.pump()
        assert_eq(seen.view.row.entered_by, "open")
        ui.scrolling._scroll_done_callback()
        assert_eq(seen.view.row.entered_by, "forward")
        reader.pump()
        local before = ui.view.page_states
        reader.input(function()
            UIManager.currently_scrolling = true
            paging:onScrollPanRel(300)
        end)
        reader.input(function()
            paging._pan_started, paging._pan_has_scrolled, paging._pan_page_states_to_restore = true, true, before
            paging:onHandledAsSwipe()
        end)
        assert_eq(#reader.stop_plugin().page_view, 2)
    end)
end

spec["the time goes down with every step, and costs no refresh"] = function()
    -- { what, book, step in screens }
    each_case({
        { "a comic", "comic", 1 }, { "a comic, small steps", "comic", 0.2 }, { "a text", "long_pdf", 0.2 },
        { "an e-book", "long_title", 1 }, { "an e-book, small steps", "long_title", 0.2 },
    }, function(row)
        local counts, minutes = {}, {}
        for _, place in ipairs({ "off", "bar" }) do
            put_back(function()
                local ui = open(row[2], place)
                go(ui, times(11, 60, 0.5))
                local real, all = UIManager.setDirty, 0
                UIManager.setDirty = function(...)
                    all = all + 1
                    return real(...)
                end
                for _ = 1, 4 do
                    go(ui, { { 120 * row[3], row[3] } })
                    minutes[#minutes + 1] = place == "bar" and display(ui).line.minutes or nil
                end
                UIManager.setDirty = real
                counts[place] = all
                if place == "bar" then
                    assert_eq(display(ui).text:find(" left in ", 1, true) ~= nil or display(ui).line.key == "learning", true)
                    assert_eq(ui.view.footer.footer_text.text:gsub("\u{00A0}", " "):find(display(ui).text, 1, true) ~= nil, true)
                    -- What is on the screen, and the reader's own choice.
                    assert_eq(ui.rolling and ui.view.view_mode or ui.view.page_scroll, ui.rolling and "scroll" or true)
                end
                reader.stop_plugin()
            end)
        end
        assert_eq(counts.bar, counts.off)
        assert_eq(#minutes, 4)
        for i = 2, #minutes do assert_eq(minutes[i] <= minutes[i - 1], true, table.concat(minutes, " ")) end
        assert_eq(minutes[#minutes] < minutes[1], true, table.concat(minutes, " "))
    end)
end

spec["what is left is counted in parts of pages"] = function()
    -- { what, book, its language, back: where its story is over, columns }
    each_case({
        { "a text that doesn't say", "pdf", nil }, { "an e-book", "stories", "en" },
        { "set to two pages side by side", "stories", "en", columns = 2 },
        { "notes behind the story", "novel", "en", back = "Notes" },
        { "a first page in another language", "arabic", "ar" },
    }, function(row)
        put_back(function()
            G_reader_settings:saveSetting("copt_visible_pages", row.columns or 1)
            local ui = open(row[2])
            local last = ui.document:getPageCount()
            for _, item in ipairs(ui.toc.toc or {}) do
                if item.title == row.back then last = item.page - 1 end
            end
            assert_eq(last < ui.document:getPageCount(), row.back ~= nil)
            go(ui, times(3, 30, 0.5))
            local top = require("readingprofile_scroll").screen(ui).top
            local live = require("readingprofile_profile").live(ui, 1)
            assert_near(live.screens_left, last - top, 1e-6)
            assert_eq({ live.is_scrolling, live.ahead }, { true, nil })
            -- The time: from where the new part begins, and from the lower edge.
            local now = ui.readingprofile.recorder:now()
            local left = display(ui).predictor:left(now.page, now.new_from, now.new_to)
            assert_near(left.pages - left.pages_after, now.new_to - now.new_from, 1e-6)
            assert_eq(now.new_to % 1 > 0.01, true, "an edge in the middle of a page")
            -- Behind the story: the pages counted there, as they are.
            if row.back then
                ui:handleEvent(Event:new("GotoPage", last + 2))
                for _ = 1, 5 do reader.run_timers(1) end
                local units, count = 0, 0
                for page, known in pairs(display(ui).predictor.units) do
                    if page > last + 1 and known then units, count = units + known, count + 1 end
                end
                assert_eq(count > 0 and require("readingprofile_profile").live(ui, 1).ahead, { units = units, screens = count })
            end
            assert_eq(reader.stop_plugin().book[1].text_language, row[3])
        end)
    end)
end

return spec
