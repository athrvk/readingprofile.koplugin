-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The line on the page: where it stands, what it refreshes, and that it changes nothing.
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")
local copy = require("util").tableDeepCopy

local Screen = Device.screen
local DIR = DataStorage:getDataDir()

local made = {}
local function book(name)
    if not made[name] then
        made[name] = DIR .. "/onpage_" .. name .. ".epub"
        books[name](made[name])
    end
    return made[name]
end

local seconds, is_learning
local function use_model()
    package.loaded["readingprofile_speedmodel"] = { NAME = "speed", VERSION = "speed-test", new = function()
        local m = {}
        function m:set_language() end
        function m:expected_page_s() return 30 end
        function m:learning() return is_learning end
        function m:update() end
        function m:clean_wpm() return 200, 180, 220 end
        function m:state() return { model_version = "speed-test" } end
        function m:predict(_, words, pages)
            local s = words and words > 0 and seconds(pages) or 0
            return { mid_s = s, low_s = s * .9, high_s = s * 1.1 }
        end
        return m, false
    end }
end

local function ours() return G_reader_settings:readSetting("readingprofile") end

local function bar_settings()
    return { copy(G_reader_settings:readSetting("footer")), G_reader_settings:readSetting("reader_footer_mode") }
end

-- o: { seconds, learning, footer, mode, ours }
local function start(o)
    o = o or {}
    seconds, is_learning = o.seconds or function() return 780 end, o.learning or false
    local footer = copy(require("apps/reader/modules/readerfooter").default_settings)
    footer.all_at_once = true
    footer.battery, footer.wifi_status, footer.time = false, false, false
    for name, value in pairs(o.footer or {}) do footer[name] = value end
    G_reader_settings:saveSetting("footer", footer)
    G_reader_settings:saveSetting("reader_footer_mode", o.mode or 1)
    reader.start_plugin(false, use_model)
    local saved = { line_hint = true, line_no_room = true, installed = true, opening = false }
    for name, value in pairs(o.ours or {}) do saved[name] = value end
    G_reader_settings:saveSetting("readingprofile", saved)
end

local function settle()
    for _ = 1, 30 do reader.run_timers(1) end
end

-- margins: { top, bottom } as in KOReader's menu.
local function set_margins(ui, margins)
    reader.input(function()
        ui.document.configurable.t_page_margin, ui.document.configurable.b_page_margin = margins[1], margins[2]
        ui:handleEvent(Event:new("SetPageTopAndBottomMargin", margins))
    end)
    settle()
end

local function open(name, margins)
    margins = margins or { 20, 40 }
    -- Not by set_margins: there KOReader itself fails if its bar is disabled.
    G_reader_settings:saveSetting("copt_t_page_margin", margins[1])
    G_reader_settings:saveSetting("copt_b_page_margin", margins[2])
    local ui = reader.open_new(book(name or "main"))
    settle()
    G_reader_settings:delSetting("copt_t_page_margin")
    G_reader_settings:delSetting("copt_b_page_margin")
    return ui
end

local function turn()
    reader.wait(30)
    reader.tap()
    settle()
end

local function line_of(ui) return ui.readingprofile.recorder.listener.page_line end

-- Nothing if the bar is disabled.
local function bar_text(ui) return ui.view.footer.footer_text and ui.view.footer.footer_text.text end

local function menu_of(ui)
    local items = {}
    ui.readingprofile:addToMainMenu(items)
    return items.readingprofile.sub_item_table[3]
end

local function question()
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == "ReaderUI" or not widget.text then return nil end
        return widget
    end
end

local function picture() return Screen.bb:copy() end

-- The box around all pixels that differ, or nil.
local function difference(a, b)
    local x0, y0, x1, y1
    for y = 0, a:getHeight() - 1 do
        for x = 0, a:getWidth() - 1 do
            if a:getPixel(x, y):getColor8().a ~= b:getPixel(x, y):getColor8().a then
                x0, y0 = math.min(x0 or x, x), math.min(y0 or y, y)
                x1, y1 = math.max(x1 or x, x), math.max(y1 or y, y)
            end
        end
    end
    return x0 and { x0 = x0, y0 = y0, x1 = x1, y1 = y1 }
end

-- The page with the line and without it.
local function ink(ui)
    local l = line_of(ui)
    reader.input(function() UIManager:setDirty(ui.dialog, "ui") end)
    local with, text = picture(), l.text
    l.text = nil
    reader.input(function() UIManager:setDirty(ui.dialog, "ui") end)
    local without = picture()
    l.text = text
    reader.input(function() UIManager:setDirty(ui.dialog, "ui") end)
    local box = difference(with, without)
    with:free()
    without:free()
    return box
end

-- Everything that asks for a refresh while fn runs: { mode, region }.
local function refreshes(fn)
    local seen, real = {}, UIManager.setDirty
    UIManager.setDirty = function(self, widget, kind, region, ...)
        if type(kind) == "function" then
            local ask = kind
            kind = function()
                local mode, area = ask()
                seen[#seen + 1] = { mode = mode, region = area }
                return mode, area
            end
        elseif kind then
            seen[#seen + 1] = { mode = kind, region = region }
        end
        return real(self, widget, kind, region, ...)
    end
    local ok, err = pcall(fn)
    UIManager.setDirty = real
    if not ok then error(err, 0) end
    return seen
end

local MINE = { align = "left", item_prefix = "compact_items", text_font_size = 12, disable_progress_bar = true,
    percentage = true, book_chapter = true, book_chapter_max_width_pct = 80, page_progress = false, pages_left = false,
    book_time_to_read = false, chapter_time_to_read = false }

local spec = {
    ["where it fits and in which column: tables"] = function()
        -- Where it fits: a table.
        do
            reader.start_plugin()
            local strip = require("readingprofile_line").strip
            -- { margin, own, bar, px, wanted top, wanted height } on a screen of 1000
            for i, case in ipairs({
                { 60, 60, 0, 30, 940, 60 },      -- no bar: the reader's own margin
                { 90, 60, 30, 30, 910, 60 },     -- a bar below it: the same place
                { 90, 60, 0, 30, 910, 60 },      -- the bar was tapped away: still the same
                { 60, 60, 30, 30, nil },         -- the bar lies over the margin, 30 are left
                { 70, 70, 30, 30, 930, 40 },     -- over the margin, but there is room above it
                { 50, 20, 30, 30, nil },         -- a narrow margin
                { 50, 20, 0, 30, 950, 50 },      -- and the bar tapped away: its place is free
                { 34, 34, 0, 30, 966, 34 },      -- just enough
                { 33, 33, 0, 30, nil },
                { 0, 0, 0, 30, nil },
                { 30, 0, 30, 30, nil },
            }) do
                local top, height = strip({ h = 1000, margin = case[1], own = case[2], bar = case[3], px = case[4] })
                assert_eq({ top, height }, { case[5], case[6] }, "case " .. i)
            end
        end
        -- The column it stands in: a table.
        do
            reader.start_plugin()
            local column = require("readingprofile_line").column
            for i, case in ipairs({
                { { w = 600, left = 40, right = 20 }, "left", 40, 540 },
                { { w = 600, left = 40, right = 20 }, "center", 40, 540 },
                { { w = 600, left = 40, right = 20 }, "right", 40, 540 },
                { { w = 800, left = 40, right = 40, offset = 400 }, "left", 40, 320 },
                { { w = 800, left = 40, right = 40, offset = 400 }, "center", 40, 320 },
                { { w = 800, left = 40, right = 40, offset = 400 }, "right", 440, 320 },
                { { w = 800, left = 40, right = 40, offset = 400, is_alone = true }, "right", 40, 320 },
            }) do
                assert_eq({ column(case[1], case[2]) }, { case[3], case[4] }, "case " .. i)
            end
        end
    end,

    ["left, center and right, at once, and nothing else on the page changes"] = function()
        for _, look in ipairs({ { mode = 0 }, { mode = 1 }, { mode = 1, footer = MINE } }) do
            start(look)
            local ui = open()
            turn()
            local l, margins = line_of(ui), ui.document:getPageMargins()
            assert_eq(l.text, "13 min left in chapter")
            local bar = ui.view.footer_visible and ui.view.footer:getHeight() or 0
            local menu = menu_of(ui)
            assert_eq(menu.enabled_func(), true)
            assert_eq(menu.sub_item_table[1].checked_func(), true, "left, if nothing was chosen")
            local settings, count = bar_settings(), ui.document:getPageCount()
            for i, align in ipairs({ "left", "center", "right" }) do
                local seen = refreshes(function()
                    reader.input(function() menu.sub_item_table[i].callback() end)
                end)
                assert_eq({ ours().line_align, menu.sub_item_table[i].checked_func() }, { align, true })
                assert_eq(menu.text_func(), "Time left in the chapter: " .. align)
                if i > 1 then assert_eq({ #seen, seen[1].mode, seen[1].region ~= nil }, { 1, "ui", true }) end
                local at, box = l.drawn, ink(ui)
                local right = Screen:getWidth() - margins.right
                if align == "left" then assert_eq(at.x, margins.left) end
                if align == "right" then assert_eq(at.x + at.w, right) end
                if align == "center" then assert_near(at.x + at.w / 2, (margins.left + right) / 2, 1) end
                assert_eq(box.x0 >= at.x - 1 and box.x1 <= at.x + at.w + 1, true, align)
                -- Under the text and above the bar.
                assert_eq(box.y0 >= Screen:getHeight() - margins.bottom, true, align .. " below the text")
                assert_eq(box.y1 < Screen:getHeight() - bar, true, align .. " above the bar")
                assert_eq(box.y0 >= at.y and box.y1 < at.y + at.h, true, "inside what is refreshed")
            end
            assert_eq(bar_settings(), settings)
            assert_eq(ui.document:getPageCount(), count, "nothing is laid out again")
            reader.stop_plugin()
        end
    end,

    ["in a right-to-left interface it stands on the right, but a choice means what it says"] = function()
        start({ seconds = function(pages) return pages * 120 end })
        local ui = open()
        turn()
        local BD = require("ui/bidi")
        local real = BD.mirroredUILayout
        BD.mirroredUILayout = function() return true end
        local ok, err = pcall(function()
            turn()
            local l, margins = line_of(ui), ui.document:getPageMargins()
            assert_eq(l.drawn.x + l.drawn.w, Screen:getWidth() - margins.right)
            assert_eq(menu_of(ui).sub_item_table[3].checked_func(), true)
            reader.input(function() menu_of(ui).sub_item_table[1].callback() end)
            assert_eq(l.drawn.x, margins.left)
            ours().line_align = "something newer"
            turn()
            assert_eq(l.drawn.x + l.drawn.w, Screen:getWidth() - margins.right)
        end)
        BD.mirroredUILayout = real
        if not ok then error(err, 0) end
        reader.stop_plugin()
    end,

    ["KOReader's bar and its settings are never touched"] = function()
        for i, look in ipairs({ { mode = 1 }, { mode = 0 }, { mode = 1, footer = { disabled = true } },
            { mode = 2, footer = { all_at_once = false, page_progress = true, pages_left_book = true } } }) do
            start(look)
            -- Pages without our plugin's line.
            ours().line = "off"
            local before = bar_settings()
            local ui = open()
            local count, text = ui.document:getPageCount(), bar_text(ui)
            reader.close()
            ours().line = nil
            ui = open()
            assert_eq({ ui.document:getPageCount(), bar_text(ui) }, { count, text }, "case " .. i)
            assert_eq(line_of(ui).text, "13 min left in chapter")
            assert_eq(#ui.view.footer.additional_footer_content, 0)
            turn()
            reader.input(function() ui.readingprofile:setPlace("off") end)
            assert_eq(line_of(ui).drawn, nil)
            reader.input(function() ui.readingprofile:setPlace("page") end)
            settle()
            assert_eq(line_of(ui).drawn ~= nil, true)
            reader.input(function() ui.readingprofile:switch(false) end)
            assert_eq(ui.view.view_modules.readingprofile_line, nil)
            assert_eq(bar_settings(), before, "case " .. i)
            reader.stop_plugin()
            assert_eq(bar_settings(), before, "case " .. i)
        end
    end,

    ["what is refreshed: nothing for a turn, one small area for new words"] = function()
        start({ seconds = function(pages) return pages * 120 end })
        local ui = open()
        turn()
        local l = line_of(ui)
        local seen = refreshes(turn)
        for _, ask in ipairs(seen) do
            assert_eq(ask.region == nil or ask.region.h > 300, true, "only KOReader's own: the whole page")
        end
        assert_eq(#seen, 1)
        -- The same words in the same place.
        assert_eq(#refreshes(function() reader.input(function() l:redraw(true) end) end), 0)
        local old = l.drawn:copy()
        seen = refreshes(function()
            reader.input(function()
                l:set("1 h 25 min left in chapter", "right")
                l:redraw()
            end)
        end)
        assert_eq({ #seen, seen[1].mode }, { 1, "ui" })
        local both = old:combine(l.drawn)
        both.x, both.y, both.w, both.h = both.x - 2, both.y - 2, both.w + 4, both.h + 4
        assert_eq(seen[1].region, both, "where it was and where it is, and a little around it")
        assert_eq(seen[1].region.h < 60, true)
        -- Drawn alone, it looks as if the whole page had been drawn.
        local alone = picture()
        reader.input(function() UIManager:setDirty(ui.dialog, "ui") end)
        local whole = picture()
        assert_eq(difference(alone, whole), nil)
        alone:free()
        whole:free()

        -- Opened again where it was closed: the line comes with the page. A new one, or none,
        -- takes one small area.
        local minutes = 13
        local function reopen(change)
            start({ seconds = function() return 60 * minutes end })
            open()
            turn()
            reader.close()
            if change then change() end
            local first
            local paint = require("apps/reader/modules/readerview").paintTo
            require("apps/reader/modules/readerview").paintTo = function(self, ...)
                paint(self, ...)
                local l = self.ui.readingprofile.recorder.listener.page_line
                first = first or { l.text or "nothing" }
            end
            local seen_after = refreshes(function()
                ui = reader.open(book("main"))
                settle()
            end)
            require("apps/reader/modules/readerview").paintTo = paint
            local small = 0
            for _, ask in ipairs(seen_after) do
                if ask.region and ask.region.h < 60 then small = small + 1 end
            end
            local text = line_of(ui).text
            local rows = reader.stop_plugin()
            local last = rows.prediction[#rows.prediction]
            return { first[1], text, small, last.page_view_id == rows.page_view[#rows.page_view].id and last.visible }
        end
        local was = "13 min left in chapter"
        each_case({
            { "the same page", nil, { was, was, 0, 1 } },
            { "another speed by now", function() minutes = 20 end, { was, "20 min left in chapter", 1, 1 } },
            { "other letters", function() ours().last_line.layout = "other" end, { "nothing", was, 1, 1 } },
            { "another book", function() ours().last_line.book = "other" end, { "nothing", was, 1, 1 } },
            { "everything deleted", function()
                assert_eq(ours().last_chapter.left_s, 13 * 60, "for the home screen")
                reader.recorder.forget()
                assert_eq(ours().last_chapter, nil)
            end, { "nothing", was, 1, 1 } },
        }, function(row)
            minutes = 13
            local got = reopen(row[2])
            for i = 1, 2 do got[i] = got[i]:gsub("\u{00A0}", " ") end
            assert_eq(got, row[3])
        end)

        -- The history can't be opened: no time at all, also not the old one.
        for _, turns in ipairs({ 0, 3 }) do
            start()
            open()
            turn()
            reader.close()
            assert_eq(type(ours().last_line), "table")
            reader.stop_plugin()
            local last_line = ours().last_line
            local conn = require("lua-ljsqlite3/init").open(reader.db_path)
            conn:exec("UPDATE meta SET value = 99 WHERE key = 'schema_version'")
            conn:close()
            reader.start_plugin(true, use_model)
            ours().last_line = last_line
            ui = reader.open(book("main"))
            if turns == 0 then settle() end
            for _ = 1, turns do turn() end
            assert_eq({ reader.recorder.is_running(), line_of(ui).text, line_of(ui).drawn }, { false })
        end
    end,

    ["a tap on the bar: the line stays, or comes and goes if there is only the bar's room"] = function()
        for _, case in ipairs({ { 40, true }, { 5, false } }) do
            start({ mode = 1, footer = MINE })
            local ui = open("stories", { 20, case[1] })
            turn()
            local l = line_of(ui)
            local place = l.drawn and l.drawn:copy()
            assert_eq(place ~= nil, case[2])
            local function tap_bar()
                local mine = 0
                local seen = refreshes(function() reader.input(function() ui.view.footer:onToggleFooterMode() end) end)
                for _, ask in ipairs(seen) do
                    if ask.region and l.drawn and ask.region.y == l.drawn.y - 2 and ask.region.h == l.drawn.h + 4 then mine = mine + 1 end
                end
                return mine
            end
            local mine = tap_bar()
            assert_eq(ui.view.footer_visible, false)
            if case[2] then
                assert_eq({ l.drawn, mine }, { place, 0 }, "in the same place")
            else
                assert_eq({ l.drawn ~= nil, mine }, { true, 1 }, "in the bar's place")
                tap_bar()
                assert_eq({ ui.view.footer_visible, l.drawn }, { true, nil }, "gone before it lies under the bar")
            end
            reader.stop_plugin()
        end
    end,

    ["a wake: the new time is in KOReader's own refresh"] = function()
        start({ mode = 0, seconds = function(pages) return pages * 300 end })
        local ui = open()
        turn()
        local l = line_of(ui)
        assert_eq(l.text, "30 min left in chapter")
        reader.wait(200)
        reader.device(function() UIManager:broadcastEvent(Event:new("Suspend")) end)
        local count, real, drawn, paint = 0, UIManager._repaint, {}, l.paint
        local function counted(self, ...)
            if self._refresh_func_stack[1] or next(self._dirty) or self._refresh_stack[1] then count = count + 1 end
            return real(self, ...)
        end
        UIManager._repaint = counted
        l.paint = function(self, ...)
            drawn[#drawn + 1] = self.text
            return paint(self, ...)
        end
        reader.device(function() UIManager:broadcastEvent(Event:new("Resume")) end)
        UIManager._repaint = real
        assert_eq({ count, drawn[#drawn] }, { 1, "27 min left in chapter" })
        reader.stop_plugin()

        -- Noticed only while the page is drawn: another plugin's window was the screensaver.
        local window = require("ui/widget/widget"):new{ covers_fullscreen = true }
        local saver = rawget(Device, "intoScreenSaver")
        Device.intoScreenSaver = function() UIManager:show(window) end
        start({ mode = 0, seconds = function(pages) return pages * 300 end })
        ui = open()
        turn()
        l, drawn, paint = line_of(ui), {}, line_of(ui).paint
        l.paint = function(self, ...)
            drawn[#drawn + 1] = self.text
            return paint(self, ...)
        end
        reader.wait(200)
        reader.device(function() Device:intoScreenSaver() end)
        reader.wait(3600)
        count, UIManager._repaint = 0, counted
        reader.device(function() UIManager:close(window) end)
        UIManager._repaint = real
        Device.intoScreenSaver = saver
        assert_eq(drawn[#drawn], "30 min left in chapter")
        assert_eq(count, 1)
        local rows = reader.stop_plugin().prediction
        assert_eq({ rows[#rows].shown_value, rows[#rows].visible }, { 30, 1 })
    end,

    ["other margins while the book is open"] = function()
        start({ mode = 1, footer = MINE })
        local ui = open("poems", { 20, 40 })
        turn()
        local l = line_of(ui)
        local first = l.drawn:copy()
        set_margins(ui, { 20, 80 })
        turn()
        assert_eq(l.drawn.y < first.y, true, "right under the text, which ends higher")
        assert_eq(ink(ui).y0 >= Screen:getHeight() - ui.document:getPageMargins().bottom, true)
        set_margins(ui, { 20, 0 })
        turn()
        assert_eq(l.drawn, nil)
        assert_eq({ l:where() }, { nil, "room" })
        set_margins(ui, { 20, 40 })
        turn()
        assert_eq(l.drawn, first)
        reader.input(function() ui:handleEvent(Event:new("SetPageHorizMargins", { 60, 20 })) end)
        settle()
        turn()
        assert_eq(l.drawn.x, ui.document:getPageMargins().left)
        assert_eq(l.drawn.x > first.x, true)
        reader.stop_plugin()
    end,

    ["two pages side by side: under the page it belongs to"] = function()
        start({ mode = 0 })
        local was = Screen:getRotationMode()
        local ui = open("many")
        reader.input(function() ui:handleEvent(Event:new("SetRotationMode", Screen.DEVICE_ROTATED_CLOCKWISE)) end)
        settle()
        reader.input(function() ui:handleEvent(Event:new("SetVisiblePages", 2)) end)
        settle()
        turn()
        local doc, l = ui.document, line_of(ui)
        assert_eq(doc:getVisiblePageCount(), 2)
        -- What crengine really drew: the empty gap between the two texts.
        l.text = nil
        reader.input(function() UIManager:setDirty(ui.dialog, "ui") end)
        local w, margins = Screen:getWidth(), doc:getPageMargins()
        local empty = {}
        for x = 0, w - 1 do
            empty[x] = true
            for y = margins.top, Screen:getHeight() - margins.bottom - 1 do
                if Screen.bb:getPixel(x, y):getColor8().a < 200 then empty[x] = false break end
            end
        end
        local gap_from, gap_to = math.floor(w / 2), math.floor(w / 2)
        while empty[gap_from - 1] do gap_from = gap_from - 1 end
        while empty[gap_to + 1] do gap_to = gap_to + 1 end
        assert_eq(gap_to - gap_from > 10, true, "a gap")
        for _, case in ipairs({ { "left", margins.left, "x" }, { "right", w - margins.right, "end" },
            { "center", (margins.left + gap_from) / 2, "middle" } }) do
            l:set("13 min left in chapter", case[1])
            reader.input(function() l:redraw() end)
            local at = l.drawn
            local got = case[3] == "x" and at.x or case[3] == "end" and at.x + at.w or at.x + at.w / 2
            assert_near(got, case[2], case[3] == "middle" and 6 or 1, case[1])
            assert_eq(at.x + at.w <= gap_from + 2 or at.x >= gap_to - 2, true, case[1] .. ": under one page only")
        end
        -- The last page of the book, alone or not, has it under a page with text.
        reader.input(function() ui:handleEvent(Event:new("GotoPage", doc:getPageCount())) end)
        settle()
        l:set("13 min left in chapter", "right")
        assert_eq(l:where() ~= nil, true)
        reader.input(function() ui:handleEvent(Event:new("SetVisiblePages", 1)) end)
        reader.input(function() ui:handleEvent(Event:new("SetRotationMode", was)) end)
        settle()
        reader.stop_plugin()
    end,

    ["too long for the page: smaller letters first, then cut, and that isn't called visible"] = function()
        start({ mode = 0 })
        local ui = open()
        turn()
        local l = line_of(ui)
        local normal, width = l:where(), 0
        local margins = ui.document:getPageMargins()
        local column = Screen:getWidth() - margins.left - margins.right
        for _, text in ipairs({ "Noch 1 Std. 25 Min. in diesem Kapitel", "अध्याय में 1 घंटा 25 मिनट बाकी" }) do
            l:set(text, "left")
            assert_eq(l:where().cut, false, text)
        end
        -- Longer and longer: there is a length that fits only in smaller letters.
        local text, saw_smaller, last = "", false, nil
        repeat
            text = text .. "ab "
            l:set(text, "left")
            last = l:where()
            width = last.dimen.w
            assert_eq(width <= column, true)
            saw_smaller = saw_smaller or not last.cut and last.px < normal.px
        until last.cut
        assert_eq(saw_smaller, true)
        reader.input(function() l:redraw() end)
        assert_eq(ink(ui).x1 <= margins.left + column, true)
        assert_eq(ui.readingprofile.recorder.listener:is_drawn(), false)
        reader.stop_plugin()
    end,

    ["no room: asked once, said in the menu, and the bar takes it"] = function()
        start({ mode = 1, ours = { line_no_room = false } })
        ours().line_no_room = nil
        G_reader_settings:saveSetting("copt_b_page_margin", 0)
        local ok, err = pcall(function()
            local ui = reader.open_new(book("nested"))
            settle()
            if not question() then turn() end
            local box = question()
            assert_eq(box and box.text, "No room under the text for your chapter time. "
                .. "Make the bottom margin a little larger, or show it in the status bar.")
            assert_eq({ box.ok_text, box.cancel_text }, { "Status bar", "Not now" })
            reader.input(function() UIManager:close(box) end)
            turn()
            assert_eq(question(), nil, "once")
            assert_eq(menu_of(ui).text_func(), "Time left in the chapter: no room in this book")
            -- Chosen again it is said again.
            reader.input(function() menu_of(ui).sub_item_table[1].callback() end)
            box = question()
            reader.input(function()
                box.ok_callback()
                UIManager:close(box)
            end)
            settle()
            assert_eq(ours().line, "bar")
            assert_eq(ui.view.footer.footer_text.text:find("13\u{00A0}min\u{00A0}left", 1, true) ~= nil, true)
            assert_eq(menu_of(ui).text_func(), "Time left in the chapter: status bar")
            assert_eq(line_of(ui).text, nil, "not in two places")
            local rows = reader.stop_plugin().prediction
            assert_eq({ rows[1].visible, rows[#rows].visible }, { 0, 1 })
        end)
        G_reader_settings:delSetting("copt_b_page_margin")
        if not ok then error(err, 0) end
    end,

    ["the opening words lie over all of it, and it is back afterwards"] = function()
        start({ mode = 0 })
        for _, bottom in ipairs({ 40, 60 }) do
            local ui = open("hindi", { 20, bottom })
            turn()
            local l = line_of(ui)
            local sheet = require("readingprofile_screen").band({ big = "Tonight.", say = nil, bottom = 0 },
                Screen:getWidth(), Screen:getHeight())
            local box = ink(ui)
            assert_eq(sheet.dimen.y < box.y0 and sheet.dimen.y + sheet.dimen.h > box.y1, true, "margin " .. bottom)
            local before = picture()
            local window = require("ui/widget/infomessage"):new{ text = "Something" }
            reader.input(function() UIManager:show(window) end)
            reader.input(function() UIManager:close(window) end)
            assert_eq({ l.drawn ~= nil, difference(before, Screen.bb) }, { true, nil })
            before:free()
            reader.close()
        end
        reader.stop_plugin()
    end,

    ["scroll mode has none, which is said, and an error of ours costs only the line"] = function()
        start({ mode = 0 })
        local ui = open()
        turn()
        reader.input(function() ui:handleEvent(Event:new("SetViewMode", "scroll")) end)
        settle()
        assert_eq({ line_of(ui).drawn, ours().line_no_page }, { nil, true })
        reader.input(function() UIManager:close(question()) end)
        reader.input(function() ui:handleEvent(Event:new("SetViewMode", "page")) end)
        settle()
        turn()
        assert_eq(line_of(ui).drawn ~= nil, true)
        local logger, warnings = require("logger"), 0
        local real = logger.warn
        logger.warn = function() warnings = warnings + 1 end
        line_of(ui).widget = function() error("broken") end
        local page = ui.rolling.current_page
        for _ = 1, 3 do turn() end
        logger.warn = real
        assert_eq(ui.rolling.current_page, page + 3)
        assert_eq(warnings <= 5, true, warnings)
        reader.stop_plugin()
    end,

    ["a promise in minutes is checked when the chapter ends"] = function()
        start({ mode = 0, seconds = function(pages) return pages * 60 end })
        open()
        settle()
        -- Six pages to the next chapter after this turn: 6 minutes said, 6 x 40 s taken.
        turn()
        for _ = 1, 8 do
            reader.wait(10)
            turn()
        end
        local rows = reader.stop_plugin()
        local first
        for _, row in ipairs(rows.prediction) do
            if row.shown_key == "left" and row.visible == 1 then first = first or row end
        end
        assert_eq({ first.shown_value, first.pages_left }, { first.pages_left, first.pages_left })
        reader.start_plugin(true, use_model)
        ours().opening = false
        open()
        local answer
        for _ = 1, 30 do
            answer = reader.recorder.profile()
            if answer then break end
            reader.run_timers(1)
        end
        local kept = answer.snap.promises
        assert_eq(#kept >= 1, true, "one that was kept")
        assert_eq(kept[1].err_s < 0 and kept[1].err_s > -300, true, "earlier than said: " .. tostring(kept[1].err_s))
        reader.stop_plugin()
    end,

    ["settings of versions before: old places mean the page, and KOReader's bar is given back once"] = function()
        for _, case in ipairs({ { "bottom", "page" }, { "top", "page" }, { "something newer", "page" }, { "off", "off" },
            { "bar", "bar" } }) do
            start({ ours = { line = case[1], line_on = "top", line_style = "short" } })
            assert_eq(require("readingprofile_display").place(), case[2])
        end
        -- As an installed version left them when KOReader ended without closing the book.
        local before
        for _, old in ipairs({ { all_at_once = true }, { all_at_once = false, page_progress = true } }) do
            for _, how in ipairs({ "page", "off", "recording" }) do
                old.additional_content = false
                start({ mode = 1, footer = old })
                before = bar_settings()
                ours().line = "bar"
                open()
                local mine, footer = copy(ours()), copy(G_reader_settings:readSetting("footer"))
                assert_eq({ footer.additional_content, mine.line_undo ~= nil }, { true, true })
                local mode = G_reader_settings:readSetting("reader_footer_mode")
                reader.close()
                mine.line = how == "off" and "off" or "bottom"
                if how == "recording" then mine.recording = false end
                G_reader_settings:saveSetting("readingprofile", mine)
                G_reader_settings:saveSetting("footer", footer)
                G_reader_settings:saveSetting("reader_footer_mode", mode)
                local ui = open()
                assert_eq(bar_settings(), before, how)
                assert_eq(#ui.view.footer.additional_footer_content, 0)
                assert_eq({ ours().line_undo, ours().line_in_view, ours().line_unticked }, {}, how)
                -- Once: what the reader ticks now stays.
                ui.view.footer.settings.additional_content = true
                reader.close()
                assert_eq(G_reader_settings:readSetting("footer").additional_content, true)
                reader.stop_plugin()
            end
        end
    end,
}

for name, run in pairs(spec) do
    spec[name] = function()
        local footer, mode = G_reader_settings:readSetting("footer"), G_reader_settings:readSetting("reader_footer_mode")
        footer = footer and copy(footer)
        local ok, err = xpcall(run, debug.traceback)
        reader.close()
        G_reader_settings:saveSetting("footer", footer)
        G_reader_settings:saveSetting("reader_footer_mode", mode)
        if not ok then error(err, 0) end
    end
end

return spec
