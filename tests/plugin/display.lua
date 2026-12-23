-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The chapter line in a real reader. Most tests use a model that says what the
-- test wants, so that only the line is tested; one goes the whole way.
local DataStorage = require("datastorage")
local Event = require("ui/event")
local logger = require("logger")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")
local UIManager = require("ui/uimanager")

local DIR = DataStorage:getDataDir()

local made = {}
local function book(name)
    if not made[name] then
        made[name] = DIR .. "/line_" .. name
            .. (name:match("pdf") and ".pdf" or name:match("scanned") and ".pdf" or name:match("^stray") and ".pdf" or name:match("^thin") and ".pdf" or name == "comic" and ".cbz"
                or name == "no_toc" and ".fb2" or ".epub")
        books[name](made[name])
    end
    return made[name]
end

local function pick(rows, column, value)
    local found = {}
    for _, row in ipairs(rows) do
        if row[column] == value then found[#found + 1] = row end
    end
    return found
end

-- Lets the counting after a page turn come to its end.
local function settle()
    for _ = 1, 30 do reader.run_timers(1) end
end

-- Our spaces are no-break ones; the marks are for the writing direction.
local function plainly(text)
    return (text:gsub("\u{2068}", ""):gsub("\u{2069}", ""):gsub("\u{00A0}", " "))
end

-- What is drawn at the bottom.
local function bar(ui) return plainly(ui.view.footer.footer_text.text) end

local function shows(ui, text)
    return bar(ui):find(text, 1, true) ~= nil
end

-- A model that keeps to the contract. m.mid(words, pages) is what it answers.
local function use_model(mid, learning)
    local model = { NAME = "speed", VERSION = "speed-test", asked = {} }
    model.mid, model.is_learning = mid, learning or false
    function model.new(state)
        local m = {}
        function m:set_language() end
        function m:expected_page_s() return 30 end
        function m:learning() return model.is_learning end
        function m:update() end
        function m:state() return { model_version = model.VERSION } end
        function m:predict(book_id, words, pages)
            assert(type(book_id) == "number")
            if not words or words == 0 then return { mid_s = 0, low_s = 0, high_s = 0 } end
            table.insert(model.asked, { words = words, pages = pages })
            local s = model.mid(words, pages)
            return { mid_s = s, low_s = s * .9, high_s = s * 1.1 }
        end
        return m, state ~= nil and model.discards == true
    end
    package.loaded["readingprofile_speedmodel"] = model
    return model
end

-- What KOReader's statistics plugin has for others.
local function statistics(average, off)
    return { settings = { is_enabled = not off }, avg_time = average, getTimeForPages = function() return "1:00" end }
end

local function footer_settings(changes)
    local defaults = require("apps/reader/modules/readerfooter").default_settings
    local settings = require("util").tableDeepCopy(defaults)
    settings.all_at_once = true
    -- Items that change by themselves stay out.
    settings.battery, settings.wifi_status, settings.time = false, false, false
    for name, value in pairs(changes or {}) do settings[name] = value end
    G_reader_settings:saveSetting("footer", settings)
    return settings
end

-- o: { model, learning, footer, mode, line, prepare }
local function start(o)
    o = o or {}
    footer_settings(o.footer)
    G_reader_settings:saveSetting("reader_footer_mode", o.mode or 1)
    local model
    local recorder = reader.start_plugin(false, function(r)
        if o.model then model = use_model(o.model, o.learning) end
        if o.prepare then o.prepare(r) end
    end)
    G_reader_settings:saveSetting("readingprofile", { line = o.line or "bar", line_hint = o.hint ~= true, installed = true, opening = false })
    return recorder, model
end

local function open(name)
    local ui = reader.open_new(book(name))
    settle()
    return ui
end

local function turn(seconds)
    reader.wait(seconds or 30)
    reader.tap()
    settle()
end

local function no_line(ui)
    for _, sign in ipairs({ "Learning", " left in ", "Last page" }) do
        assert_eq(shows(ui, sign), false, bar(ui))
    end
end

local function minutes(n) return function() return n * 60 end end

local function by_words(words) return words / 4 end

-- Another text on every page.
local function by_pages(_, pages) return pages * 120 end

-- A table of cases, each with a clean set of settings.
local CHANGED = { "footer", "reader_footer_mode", "hide_nonlinear_flows", "kopt_page_scroll" }
local function put_back_settings(run)
    local before, copy = {}, require("util").tableDeepCopy
    for _, key in ipairs(CHANGED) do
        local value = G_reader_settings:readSetting(key)
        before[key] = type(value) == "table" and copy(value) or value
    end
    local ok, err = xpcall(run, debug.traceback)
    for _, key in ipairs(CHANGED) do
        if before[key] == nil then
            G_reader_settings:delSetting(key)
        else
            G_reader_settings:saveSetting(key, before[key])
        end
    end
    if not ok then error(err, 0) end
end
local function each_book(rows, check)
    each_case(rows, function(row) put_back_settings(function() check(row) end) end)
end

-- What a reader does. A step is a number of pages turned, one every 30 s; { "event", value }, as KOReader's
-- menus send it; "settle", time for the counting; a function, called with the reader; { to = f }, a turn that ends on page f(chapter starts, pages).
local function act(ui, steps)
    for _, step in ipairs(steps) do
        if type(step) == "number" then
            for _ = 1, step do turn(30) end
        elseif step == "settle" then
            settle()
        elseif type(step) == "function" then
            reader.input(function() step(ui) end)
        elseif step.to then
            local page = step.to(ui.toc:getTocTicksFlattened(true), ui.document:getPageCount())
            reader.input(function() ui:handleEvent(Event:new("GotoPage", page - 1)) end)
            settle()
            turn(30)
            assert_eq(ui.view.state.page, page)
        else
            local value = step[2]
            if type(value) == "function" then value = value(ui) end
            reader.input(function() ui:handleEvent(Event:new(step[1], value)) end)
        end
    end
end

local function suspend() reader.device(function() UIManager:broadcastEvent(Event:new("Suspend")) end) end
local function resume() reader.device(function() UIManager:broadcastEvent(Event:new("Resume")) end) end

-- How many texts are taken out of the book meanwhile.
local function texts_read(fn)
    local cre, count = require("document/credocument"), 0
    local real = cre.getTextFromXPointers
    cre.getTextFromXPointers = function(...)
        count = count + 1
        return real(...)
    end
    local ok, err = pcall(fn)
    cre.getTextFromXPointers = real
    if not ok then error(err, 0) end
    return count
end

-- A device on which counting the words of one text takes this long.
local function slow(ms, watch)
    return function()
        local textstats = require("readingprofile_textstats")
        local real = textstats.count
        textstats.count = function(...)
            if watch then watch() end
            reader.spend(ms)
            return real(...)
        end
    end
end

-- Counting one of these texts is a lot of work, not only a long time.
local function held_up(is_dear)
    return function()
        local textstats = require("readingprofile_textstats")
        local real, clock, spent = textstats.count, os.clock, 0
        os.clock = function() return clock() + spent end -- luacheck: ignore
        textstats.count = function(...)
            if is_dear() then
                spent = spent + 0.6
                reader.spend(600)
            end
            return real(...)
        end
    end
end

local function predictions(rows) return pick(rows.prediction, "kind", "chapter_eta") end

local function menu_of(ui)
    local items = {}
    ui.readingprofile:addToMainMenu(items)
    return items.readingprofile.sub_item_table[3].sub_item_table, items.readingprofile.sub_item_table[3]
end

local function log_of(fn)
    local count, real = 0, logger.warn
    logger.warn = function(first, ...)
        if tostring(first):find("ReadingProfile", 1, true) then count = count + 1 else real(first, ...) end
    end
    local ok, err = pcall(fn)
    logger.warn = real
    if not ok then error(err, 0) end
    return count
end

-- The message or question on top of the page, or nil.
local function question()
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == "ReaderUI" or not widget.text then return nil end
        return widget
    end
end

local function answer(label)
    local box = question()
    assert_eq(box ~= nil, true, "a question")
    reader.input(function()
        if label == box.ok_text then box.ok_callback() else box.cancel_callback() end
        UIManager:close(box)
    end)
end

-- KOReader's settings of its bar.
local function bar_settings()
    return { footer = require("util").tableDeepCopy(G_reader_settings:readSetting("footer")),
        mode = G_reader_settings:readSetting("reader_footer_mode") }
end

local function ours()
    return G_reader_settings:readSetting("readingprofile")
end

local function one_at_a_time(changes)
    local footer = { all_at_once = false, page_progress = true, pages_left_book = true }
    for name, value in pairs(changes or {}) do footer[name] = value end
    return footer
end

-- Other plugins' text in the same bar.
local function neighbour(ui, text)
    ui.view.footer:addAdditionalFooterContent(function() return text end)
end

local spec = {
    ["the line is drawn with the page and logged"] = function()
        local left = 1800
        local _, model = start({ model = function() return left end })
        local ui = open("mixed")
        -- The page it opens on has its own line, see below. Without it the text is new.
        assert_eq(shows(ui, "30 min left in chapter"), true, bar(ui))
        reader.wait(600)
        model.asked, left = {}, 1200
        local drawn
        local real = ui.view.footer.paintTo
        ui.view.footer.paintTo = function(self, ...)
            drawn = drawn or bar(ui)
            return real(self, ...)
        end
        local real_repaint, painted_twice = UIManager.widgetRepaint, false
        UIManager.widgetRepaint = function(self, widget, ...)
            painted_twice = painted_twice or widget == ui.view.footer
            return real_repaint(self, widget, ...)
        end
        reader.wait(30)
        reader.tap()
        UIManager.widgetRepaint = real_repaint
        assert_eq(painted_twice, false, "with the page, not by itself")
        local text = "20 min left in chapter"
        assert_eq(drawn:find(text, 1, true) ~= nil, true, "the first paint already has it: " .. drawn)
        assert_eq(ui.rolling.current_page, 2)
        local asked = model.asked[1]
        assert_eq(asked.pages, 6, "pages 2 to 7")
        local rows = reader.stop_plugin()
        local lines = predictions(rows)
        assert_eq({ #lines, lines[1].visible, lines[1].page_view_id }, { 2, 1, rows.page_view[1].id })
        local row = lines[2]
        assert_eq(row.shown_text, text)
        assert_eq(row.shown_key, "left")
        assert_eq(row.shown_value, 20)
        assert_eq(row.visible, 1)
        assert_eq(row.model_version, "speed-test")
        assert_eq(row.pages_left, 6)
        assert_eq(row.mid_s, 1200)
        assert_eq(row.low_s, 1080)
        assert_near(row.pace_s_per_word, 1200 / row.words_left, 1e-9)
        assert_eq(row.target_xp, "/body/DocFragment[2].0")
        assert_eq(row.page_view_id, rows.page_view[2].id)
        assert_eq(row.book_id, rows.book[1].id)
        assert_eq(row.usual_sitting_s, nil)
        assert_near(row.sitting_elapsed_s, 630, 0.01)
        -- The same words as the recorder counted, page by page.
        start()
        ui = open("mixed")
        for _ = 1, 7 do turn(30) end
        assert_eq(ui.rolling.current_page, 8)
        rows = reader.stop_plugin()
        local words = 0
        for i = 2, 7 do words = words + rows.page_view[i].words + rows.page_view[i].cjk_chars end
        assert_eq(row.words_left, words)
    end,

    ["the page a book opens on: learning at once, a time when it is counted, one redraw"] = function()
        -- Counts the times the bar is drawn by itself, and what else is refreshed.
        local function watch(ui)
            local seen, real = { bar = 0, page = 0 }, UIManager.setDirty
            UIManager.setDirty = function(self, widget, kind, ...)
                if type(kind) == "function" then seen.mode = kind() else seen.mode = kind end
                if widget == ui.dialog and kind == "partial" then seen.page = seen.page + 1 end
                if seen.mode == "full" or seen.mode == "flashui" then seen.flash = true end
                return real(self, widget, kind, ...)
            end
            local paint = ui.view.footer.updateFooterText
            ui.view.footer.updateFooterText = function(self, ...)
                seen.bar = seen.bar + 1
                return paint(self, ...)
            end
            return seen, function() UIManager.setDirty = real end
        end
        -- The counting takes its time: nothing runs until the test lets it.
        local function open_uncounted(name)
            local slice = require("readingprofile_predictor")
            local new, wait = slice.new, { on = true }
            slice.new = function(...)
                local p = new(...)
                local real = p.slice
                p.slice = function(self, ...) if wait.on then return true end return real(self, ...) end
                return p
            end
            local ui = reader.open_new(book(name))
            slice.new = new
            return ui, wait
        end

        local _, model = start({ model = minutes(20) })
        local ui, wait = open_uncounted("stories")
        settle()
        no_line(ui)
        local seen, stop = watch(ui)
        wait.on = false
        settle()
        stop()
        assert_eq(shows(ui, " left in chapter"), true, bar(ui))
        assert_eq({ seen.bar, seen.page, seen.flash }, { 1, 0, nil }, "one redraw, of the bar only")
        assert_eq(ui.rolling.current_page, 1)
        -- Once: it isn't a clock.
        local text = bar(ui)
        reader.wait(2000)
        reader.input(function() UIManager:setDirty(ui.dialog, "ui") end)
        settle()
        assert_eq(bar(ui), text)
        local rows = reader.stop_plugin()
        assert_eq({ #predictions(rows), predictions(rows)[1].visible }, { 1, 1 })

        -- Learning needs no counting.
        _, model = start({ model = minutes(20), learning = true })
        ui, wait = open_uncounted("stories")
        assert_eq(shows(ui, "Learning your reading speed"), true, bar(ui))
        seen, stop = watch(ui)
        wait.on = false
        settle()
        stop()
        assert_eq({ shows(ui, "Learning your reading speed"), seen.bar }, { true, 0 })
        assert_eq(model.is_learning, true)
        reader.stop_plugin()

        -- Turned before it was counted: no late line on the next page by itself.
        start({ model = minutes(20) })
        ui, wait = open_uncounted("stories")
        reader.wait(5)
        reader.tap()
        wait.on = false
        settle()
        no_line(ui)
        turn(30)
        assert_eq(shows(ui, " left in chapter"), true, bar(ui))
        reader.stop_plugin()

        -- Under a window: when it is closed. Asleep: not before the wake.
        start({ model = minutes(20) })
        ui, wait = open_uncounted("stories")
        local window = require("ui/widget/infomessage"):new{ text = "Something else" }
        reader.input(function() UIManager:show(window) end)
        seen, stop = watch(ui)
        wait.on = false
        settle()
        assert_eq(seen.bar, 0)
        stop()
        reader.input(function() UIManager:close(window) end)
        settle()
        assert_eq(shows(ui, " left in chapter"), true, bar(ui))
        reader.stop_plugin()
        start({ model = minutes(20) })
        ui, wait = open_uncounted("stories")
        reader.device(function() UIManager:broadcastEvent(Event:new("Suspend")) end)
        seen, stop = watch(ui)
        wait.on = false
        settle()
        stop()
        assert_eq(seen.bar, 0)
        reader.wait(600)
        reader.device(function() UIManager:broadcastEvent(Event:new("Resume")) end)
        settle()
        assert_eq(shows(ui, " left in chapter"), true, bar(ui))
        reader.stop_plugin()
    end,

    ["what the bar says, in books and bars of every kind"] = function()
        local one, all = one_at_a_time(), { all_at_once = true }
        local left, asked
        local function exactly(seconds) return { model = function() return seconds end } end
        local later = { model = function() return left end }
        local hidden = { hide_nonlinear_flows = true, model = minutes(20) }
        local function ten(ui)
            for _ = 1, 10 do ui:handleEvent(Event:new("GotoViewRel", 1)) end
        end
        local function first_hidden(ui)
            local page = 1
            while ui.document:getPageFlow(page) == 0 do page = page + 1 end
            return page
        end
        -- { what, start, book, steps, what the bar says or false for no line of ours }. visible: as it is logged.
        -- through: the bar says it on every page to the end.
        each_book({
            { "2 h", exactly(7200), "no_toc", { 1 }, "| 2 h left in book" },
            { "2 h 15 min", exactly(8100), "no_toc", { 1 }, "| 2 h 15 min left in book" },
            { "50 min", exactly(3000), "no_toc", { 1 }, "| 50 min left in book" },
            { "59 min", exactly(3540), "no_toc", { 1 }, "| 59 min left in book" },
            { "never 0 min", exactly(20), "no_toc", { 1 }, "| 1 min left in book" },
            { "a chapter", exactly(7200), "hindi", { 1 }, "| 2 h left in chapter" },
            { "more than a day", later, "hindi", { 1, function() left = 90000 end, 1 }, false, visible = 0 },
            { "no number", later, "hindi", { 1, function() left = 0 / 0 end, 1 }, false, visible = 0 },
            { "the last page of a chapter", { model = by_pages }, "many", { { to = function(t) return t[2] - 1 end } },
                "Last page of the chapter", visible = 1 },
            { "the page before it", { model = by_pages }, "many", { { to = function(t) return t[2] - 2 end } },
                "4 min left in chapter" },
            { "a chapter of one page", { model = by_pages }, "many", { { to = function(t) return t[5] end } },
                "2 min left in chapter" },
            { "the last page of the book", { model = by_pages }, "many", { { to = function(_, last) return last end } },
                "min left in" },
            { "a last chapter of one page", { model = by_pages }, "poems", { { to = function(_, last) return last end } },
                "2 min left in chapter" },
            { "the same without chapters", { model = by_pages }, "no_toc", { { to = function(_, last) return last end } },
                "left in book" },
            { "chapters that end in the middle of a page", { model = by_pages }, "flowing", {}, "min left in", through = true },
            { "scrolled", { model = minutes(20) }, "nested", { 1, { "SetViewMode", "scroll" }, "settle", 1 },
                "20 min left in chapter" },
            { "scrolled, and by page again", { model = minutes(20) }, "nested", { 1, { "SetViewMode", "scroll" }, "settle",
                1, { "SetViewMode", "page" }, "settle", 1 }, " left in chapter" },
            { "a PDF by page", { model = minutes(20) }, "pdf", { 1 }, " left in book" },
            { "a PDF scrolled", { model = minutes(20) }, "pdf", { 1, { "SetScrollMode", true }, "settle", 1 }, "20 min left in book" },
            { "scrolled to where a chapter ends in the middle of a page", { model = by_pages }, "flowing",
                { { "SetViewMode", "scroll" }, "settle", 4 }, " left in chapter" },
            { "a comic scrolled", { model = minutes(20), learning = true }, "comic", { { "SetScrollMode", true }, 7 },
                " min left in book" },
            -- Pages without text go by the time that the pages before took: 30 s each.
            { "a scan, whatever is known about words", { model = minutes(20) }, "scanned_pdf", { 4 },
                "Learning your reading speed" },
            { "and after five pages", { model = minutes(20), learning = true }, "comic", { { "SetZoomMode", "page" }, 6 },
                "3 min left in book" },
            { "a comic whose pages are slow to open", { model = minutes(20), prepare = slow(60) }, "comic",
                { { "SetZoomMode", "page" }, 6 }, "3 min left in book" },
            { "a scan that is slow to ask for text", { model = minutes(20), prepare = slow(60, function() asked = asked + 1 end) },
                "scanned_pdf", { { "SetZoomMode", "page" }, 1 }, "Learning your reading speed", most_asked = 4 },
            { "every third page scanned: both times", { model = by_pages }, "part_scanned", { { "SetZoomMode", "page" }, 16 },
                "12 min left in book" },
            -- No scan: words were found. But too few of the pictures read were asked about to know their time.
            { "the same, slow to ask", { model = by_pages, prepare = slow(60) }, "part_scanned",
                { { "SetZoomMode", "page" }, 16 }, "Learning your reading speed" },
            { "pictures with a few stray words: by the page, on all of them", { model = by_words }, "stray_words",
                { { "SetZoomMode", "page" }, 6 }, "9 min left in book" },
            { "a text PDF that begins with thin pages", { model = by_words }, "thin_start", { { "SetZoomMode", "page" }, 6 },
                "25 min left in book" },
            { "in a hidden part", hidden, "hidden", { { "GotoPage", first_hidden }, "settle", 1 }, false },
            { "after a jump, not counted yet", { model = minutes(20) }, "many", { { "GotoPage", function() return 40 end } },
                false },
            { "another font size: the line stays", { model = minutes(20) }, "mixed", { 1, { "SetFontSize", 30 } },
                "20 min left in chapter", lines = 1 },
            { "and is counted again", { model = minutes(20) }, "mixed", { 1, { "SetFontSize", 30 }, "settle", 1 },
                "20 min left in chapter" },
            { "without a line, the pages of the old layout are forgotten, too", { model = by_pages, line = "off" }, "textbook",
                { 4, { "SetFontSize", 30 }, "settle", function(ui)
                    local known = 0
                    for _ in pairs(ui.readingprofile.display.predictor.units) do known = known + 1 end
                    assert_eq(known, 1)
                end } },
            { "but what was said about one page goes", { model = by_pages }, "mixed", { 6, { "SetFontSize", 30 } },
                " left in chapter" },
            { "pages that take too long to count: a rough time", { model = minutes(20), prepare = slow(60) }, "textbook", { 7 },
                "20 min left in chapter" },
            { "and at once after a jump into a chapter that isn't counted", { model = minutes(20), prepare = slow(60) },
                "textbook", { 4, { "GotoPage", function(ui) return ui.toc:getTocTicksFlattened(true)[3] + 5 end } },
                "20 min left in chapter" },
            { "places that hold up the reader: after two by the pages known", { model = by_words, prepare = held_up(function()
                asked = asked + 1
                return true
            end) }, "textbook", { 16 }, " left in chapter", most_asked = 20 },
            { "the first one, and one more: counted to the end", { model = by_pages, prepare = held_up(function()
                asked = asked + 1
                return asked == 2 or asked == 9
            end) }, "textbook", { 3, ten, "settle", ten, "settle", { to = function(t) return t[3] - 1 end } },
                "Last page of the chapter" },
            { "a rest, and on with the counting: all of it in the end", { model = by_pages, prepare = slow(60) }, "textbook",
                { 3, ten, "settle", ten, "settle", ten, "settle", ten, "settle", { to = function(t) return t[3] - 1 end } },
                "Last page of the chapter" },
            -- KOReader's bar. What isn't on the screen, or not whole, is logged as not visible.
            { "all items at once", { model = by_pages, footer = all }, "no_title", { 1 }, "min left in", visible = 1 },
            { "compact items", { model = minutes(20), footer = { all_at_once = true, item_prefix = "compact_items",
                percentage = true } }, "poems", { 1 }, "20 min left in chapter", visible = 1,
                exactly = "20\u{00A0}min\u{00A0}left\u{00A0}in\u{00A0}chapter" },
            { "the bar is hidden", { model = by_pages, footer = all, mode = 0 }, "no_title", { 1 }, visible = 0 },
            { "one at a time: the page number", { model = by_pages, footer = one, mode = 1 }, "no_title", { 1 }, false,
                visible = 0 },
            { "one at a time: the pages left", { model = by_pages, footer = one, mode = 2 }, "no_title", { 1 }, false,
                visible = 0 },
            { "one at a time: hidden", { model = by_pages, footer = one, mode = 0 }, "no_title", { 1 }, false, visible = 0 },
            { "one at a time: ours", { model = by_pages, footer = one }, "no_title", { function(ui)
                ui.view.footer:applyFooterMode(ui.view.footer.mode_list.additional_content)
            end, 1 }, "min left in", visible = 1 },
            { "no bar at all", { model = by_pages, footer = { disabled = true } }, "no_title", { 1 }, visible = 0 },
            { "cut off at the edge", { model = by_pages }, "no_title", { function(ui)
                table.insert(ui.view.footer.additional_footer_content, 1, function() return ("long "):rep(60) end)
            end, 1 }, visible = 0 },
        }, function(row)
            local o, says = row[2], row[5]
            left, asked = 1200, 0
            if o.hide_nonlinear_flows then G_reader_settings:saveSetting("hide_nonlinear_flows", true) end
            G_reader_settings:saveSetting("kopt_page_scroll", 0)
            start(o)
            local ui = open(row[3])
            act(ui, row[4])
            for _ = 1, row.through and ui.document:getPageCount() or 1 do
                if row.through then turn(30) end
                if says == false then no_line(ui) elseif says then
                    assert_eq(shows(ui, says), true, bar(ui))
                    if not says:match("^Last") then assert_eq(shows(ui, "Last page"), false, bar(ui)) end
                end
            end
            if row.exactly then assert_eq(ui.view.footer.footer_text.text:find(row.exactly, 1, true) ~= nil, true) end
            if o.mode then
                assert_eq({ ui.view.footer.mode, ui.view.footer_visible }, { o.mode, o.mode ~= 0 }, "the reader's choice")
            end
            local lines = predictions(reader.stop_plugin())
            if row.lines then assert_eq(#lines, row.lines) end
            if row.most_asked then assert_eq(asked <= row.most_asked, true, asked) end
            if row.visible then
                local line = lines[#lines]
                assert_eq(line.visible, row.visible)
                if row[1]:match("^more than") or row[1]:match("^no number") then
                    assert_eq({ line.shown_key, line.shown_text }, { "none", nil })
                else
                    assert_eq(line.shown_text ~= nil, true)
                    if says and says:match("^Last") then
                        assert_eq({ line.shown_key, line.shown_value, line.shown_text, line.mid_s },
                            { "last_page", nil, says, 120 })
                    end
                end
            end
        end)
    end,

    ["counting goes in short slices, and not while the device sleeps"] = function()
        local texts, slices = 0, 0
        start({ model = minutes(20), prepare = slow(20, function() texts = texts + 1 end) })
        local ui = reader.open_new(book("long_title"))
        for _ = 1, 5 do reader.run_timers(0.05) end
        for _ = 1, 3 do
            texts = 0
            reader.run_timers(0.4)
            assert_eq(texts <= 3, true, "pages in one go: " .. texts)
            if texts > 0 then slices = slices + 1 end
        end
        assert_eq(slices > 0, true)
        suspend()
        texts = 0
        settle()
        assert_eq(texts, 0, "asleep")
        resume()
        settle()
        assert_eq(texts > 0, true, "goes on after the wake")
        assert_eq(ui.rolling.current_page, 1)
        reader.stop_plugin()
    end,

    ["counting changes nothing for the reader"] = function()
        start({ model = minutes(20) })
        local ui = reader.open_new(book("arabic"))
        local doc = ui.document
        local before = { doc:getXPointer(), doc:getCurrentPage(), #ui.link.location_stack,
            tostring(ui.highlight.selected_text), doc:getCurrentPos() }
        local calls = 0
        for _, name in ipairs({ "getTextFromXPointers", "gotoPage", "gotoXPointer", "gotoPos", "clearSelection" }) do
            local real = doc[name]
            doc[name] = function(...)
                calls = calls + 1
                return real(...)
            end
        end
        local real_dirty, dirty = UIManager.setDirty, 0
        UIManager.setDirty = function(...)
            dirty = dirty + 1
            return real_dirty(...)
        end
        -- Everything once more, now that we watch.
        local display = ui.readingprofile.recorder.listener
        display.predictor:layout("another")
        display:count_later(0)
        settle()
        assert_eq(display.predictor:left(1) ~= nil, true, "it did count")
        UIManager.setDirty = real_dirty
        assert_eq(calls, 0)
        assert_eq(dirty, 0, "no redrawing while the page is read")
        local after = { doc:getXPointer(), doc:getCurrentPage(), #ui.link.location_stack,
            tostring(ui.highlight.selected_text), doc:getCurrentPos() }
        for i = 1, 5 do assert_eq(after[i], before[i]) end
        reader.stop_plugin()
    end,

    ["turning back after a jump, also into the chapter before"] = function()
        start({ model = minutes(20) })
        local ui = open("many")
        local start_4 = ui.toc:getTocTicksFlattened(true)[4]
        reader.input(function() ui:handleEvent(Event:new("GotoPage", start_4 + 2)) end)
        no_line(ui)
        settle()
        -- The few pages counted for turning back aren't taken for a chapter in the log.
        local logged, recorder = 0, ui.readingprofile.recorder
        recorder.add_perf = function() logged = logged + 1 end
        assert_eq(recorder.listener.predictor:left(start_4 - 6) ~= nil, true, "they are counted")
        local function wanted(page)
            return page == start_4 - 1 and "Last page of the chapter" or " left in chapter"
        end
        for page = start_4 + 1, start_4 - 5, -1 do
            reader.wait(30)
            reader.input(function() ui:handleEvent(Event:new("GotoViewRel", -1)) end)
            -- No time for counting.
            assert_eq(ui.rolling.current_page, page)
            assert_eq(shows(ui, wanted(page)), true, page .. bar(ui))
        end
        settle()
        -- And the way forward again. What is counted once isn't counted again.
        assert_eq(texts_read(function()
            for page = start_4 - 4, start_4 + 3 do
                turn(30)
                assert_eq(ui.rolling.current_page, page)
                assert_eq(shows(ui, wanted(page)), true, page .. bar(ui))
            end
        end), 8, "only the recorder's own")
        reader.stop_plugin()
    end,

    ["what is left is all the text up to the end of the chapter, and nothing else"] = function()
        each_book({
            { "a usual chapter", "mixed", { 1 } }, { "a hidden part inside", "hidden_inside", { 1 }, "hidden" },
            { "a hidden chapter behind it", "hidden", { { "GotoPage", function(ui)
                local page = 1
                while ui.document:getPageFlow(page) == 0 do page = page + 1 end
                return page - 2
            end }, "settle", 1 }, "hidden" },
            { "it ends half way down a page", "flowing", { 1 }, "middle" },
            { "the last pages of a book", "no_toc", { { to = function(_, last) return last - 1 end } } },
        }, function(row)
            G_reader_settings:saveSetting("hide_nonlinear_flows", true)
            start({ model = by_pages })
            local ui = open(row[2])
            act(ui, row[3])
            assert_eq(shows(ui, " min left in"), true, bar(ui))
            local doc, cre = ui.document, require("document/credocument")
            local function units(from, to)
                return require("readingprofile_classify").units(require("readingprofile_textstats").count(
                    cre.getTextFromXPointers(doc, from, to), "en"))
            end
            local page, last = ui.rolling.current_page, doc:getPageCount()
            local target = ui.toc:getNextChapter(page) or last
            local words, pages, skipped = 0, 0, false
            for i = page, target - 1 do
                if doc:getPageFlow(i) == 0 then
                    words, pages = words + units(doc:getPageXPointer(i), doc:getPageXPointer(i + 1)), pages + 1
                else
                    skipped = true
                end
            end
            local middle = ui.toc.toc[2] and ui.toc.toc[2].xpointer
            if row[4] == "middle" then
                assert_eq(doc:getPageXPointer(target) ~= middle, true)
                words = words + units(doc:getPageXPointer(target), middle) -- no turn more
            end
            local hidden_next = doc:getPageFlow(target) ~= 0
            local lines = predictions(reader.stop_plugin())
            local line = lines[#lines]
            assert_eq(skipped or hidden_next, row[4] == "hidden", "there is a hidden part")
            if row[2] == "no_toc" then
                assert_eq({ line.pages_left, line.words_left > words + 100 }, { pages + 1, true }, "the last page too")
            else
                assert_eq({ line.words_left, line.pages_left }, { words, pages })
            end
            if row[4] == "middle" then assert_eq(line.target_xp, middle) end
        end)
    end,

    ["two pages side by side: one turn, and which page is the last"] = function()
        -- Two pages side by side are one turn.
        do
            start({ model = minutes(20) })
            local ui = open("no_toc")
            reader.input(function() ui:handleEvent(Event:new("SetVisiblePages", 2)) end)
            settle()
            local is_double = ui.document:getVisiblePageCount() == 2
            turn(30)
            turn(30)
            local page, count = ui.rolling.current_page, ui.document:getPageCount()
            local predictor = ui.readingprofile.recorder.listener.predictor
            local per_turn = ui.document:getVisiblePageNumberCount()
            local pages = predictor:left(page).pages
            -- Depending on a setting of KOReader each of the two has its own number.
            ui.document.getVisiblePageNumberCount = function() return 2 end
            local twos = predictor:left(page)
            assert_eq({ twos.pages, twos.pages_after },
                { math.ceil((count - page + 1) / 2), math.ceil((count - page - 1) / 2) })
            reader.stop_plugin()
            assert_eq(is_double, true)
            assert_eq(pages, math.ceil((count - page + 1) / per_turn))
        end
        -- The last page with two pages side by side.
        do
            start({ model = minutes(20) })
            local ui = open("many")
            local ticks = ui.toc:getTocTicksFlattened(true)
            for page = 1, ticks[4] do
                reader.input(function() ui:handleEvent(Event:new("GotoPage", page)) end)
                settle()
            end
            local predictor = ui.readingprofile.recorder.listener.predictor
            local function is_last(page) return predictor:left(page).is_last_page end
            local last = ticks[2] - 1
            assert_eq({ is_last(last), is_last(last - 1) }, { true, false })
            ui.document.getVisiblePageNumberCount = function() return 2 end
            assert_eq(is_last(last - 1), true, "both pages belong to it")
            assert_eq(is_last(last), false, "the next one begins on the right")
            assert_eq(is_last(last - 2), false)
            assert_eq(ticks[3] - ticks[2], 2)
            assert_eq(is_last(ticks[2]), false, "all of the short one is in view")
            reader.stop_plugin()
        end
    end,

    ["a wake: the time on the page comes off, with KOReader's own refresh"] = function()
        -- 5 min a page, 6 pages to go: 30 min. { what, seconds on the page, seconds asleep, minutes left, seconds left }
        each_book({
            { "a short look away", 200, 0, 27, 1600 }, { "four minutes read, four fewer to go", 240, 1, 26, 1560 },
            { "never less than the pages after this one", 500, 500, 25, 1500 },
            { "after an hour the page starts anew", 240, 3600, 30, 1800 },
        }, function(row)
            start({ model = function(_, pages) return pages * 300 end })
            local ui = open("mixed")
            turn(30)
            reader.wait(row[2])
            local refreshes, drawn = 0, nil
            local paint = ui.view.footer.paintTo
            ui.view.footer.paintTo = function(self, ...)
                drawn = bar(ui)
                return paint(self, ...)
            end
            suspend()
            reader.wait(row[3])
            local real = UIManager._repaint
            UIManager._repaint = function(self, ...)
                if self._refresh_func_stack[1] or next(self._dirty) or self._refresh_stack[1] then
                    refreshes = refreshes + 1
                end
                return real(self, ...)
            end
            resume()
            UIManager._repaint = real
            assert_eq(drawn:find(row[4] .. " min left in chapter", 1, true) ~= nil, true, drawn)
            assert_eq(refreshes, 1, "KOReader's own")
            local lines = predictions(reader.stop_plugin())
            local line = lines[#lines]
            assert_eq({ line.shown_value, line.visible, line.mid_s }, { row[4], 1, row[5] })
        end)
    end,

    ["KOReader's estimate at a chapter start"] = function()
        start({ model = minutes(20) })
        local ui = open("mixed")
        ui.statistics = statistics(42.5)
        for _ = 1, 8 do turn(30) end
        assert_eq(ui.rolling.current_page, 9)
        local rows = reader.stop_plugin()
        local theirs = pick(rows.prediction, "kind", "koreader_chapter")
        assert_eq(#theirs, 1)
        local row = theirs[1]
        assert_eq(row.koreader_avg_time, 42.5)
        assert_eq(row.koreader_pages_left, 6)
        assert_eq(row.pages_left, 7)
        assert_eq(row.mid_s, 1200)
        assert_eq(row.shown_key, nil)
        assert_eq(row.shown_text, nil)
        assert_eq(row.page_view_id, rows.page_view[8].id)
        for _, theirs_now in ipairs({ statistics(40, true), statistics(nil), statistics(0 / 0), false }) do
            start({ model = minutes(20) })
            ui = open("mixed")
            ui.statistics = theirs_now or nil
            for _ = 1, 7 do turn(30) end
            assert_eq(shows(ui, " left in chapter"), true)
            assert_eq(#pick(reader.stop_plugin().prediction, "kind", "koreader_chapter"), 0)
        end
    end,

    ["the bar's settings are the reader's again after every book"] = function()
        local rows = {
            { "all at once", {}, 1, "close" }, { "one at a time, hidden", one_at_a_time(), 0, "close" },
            { "other plugins' items off", one_at_a_time({ additional_content = false }), 1, "close" },
            { "other plugins' items on", one_at_a_time({ additional_content = true }), 1, "close" },
            { "no bar", { disabled = true }, 1, "close" },
        }
        for _, ending in ipairs({ "close", "off", "recording", "errors", "no file", "off without a file",
            "recorder errors", "early", "recording is off", "KOReader ended", "KOReader ended, taken out" }) do
            rows[#rows + 1] = { ending, one_at_a_time(), 2, ending }
        end
        each_book(rows, function(row)
            local footer, mode, ending = row[2], row[3], row[4]
            local recorder = start({ model = minutes(20), footer = footer, mode = mode, prepare = function()
                if ending ~= "errors" then return end
                require("readingprofile_eta").chapter_line = function() error("broken") end
            end })
            if ending:match("file") then
                require("readingprofile_store").open = function() return nil, "busy" end
            end
            if ending == "recording is off" then ours().recording = false end
            local before = bar_settings()
            local ui = ending == "early" and reader.open_new(book("no_title")) or open("no_title")
            if footer.disabled or ending == "recording is off" then
                turn(30)
                assert_eq({ bar_settings(), #ui.view.footer.additional_footer_content }, { before,
                    footer.disabled and #ui.view.footer.additional_footer_content or 0 })
            elseif ending ~= "early" then
                assert_eq(ui.view.footer.settings.additional_content, true)
                if ending ~= "errors" then turn(30) end
            end
            local gone = true
            if ending == "off" then
                reader.input(function() menu_of(ui)[5].callback() end)
                assert_eq({ ui.view.footer.mode, ui.view.footer_visible }, { mode, true })
            elseif ending == "recording" or ending == "off without a file" then
                reader.input(function() ui.readingprofile:switch(false) end)
            elseif ending == "recorder errors" then
                ui.readingprofile.recorder.arrive = function() error("broken") end
                log_of(function() for _ = 1, 7 do turn(30) end end)
                assert_eq((recorder.is_running()), false)
            elseif ending == "errors" then
                log_of(function() for _ = 1, 9 do turn(30) end end)
                assert_eq(ui.readingprofile.recorder.listener, nil)
            else
                gone = false
            end
            if gone then assert_eq(bar_settings(), before, "with the book still open") end
            local copy, unticked = require("util").tableDeepCopy, nil
            local saved, mine = bar_settings(), copy(ours())
            reader.close()
            if ending:match("^KOReader ended") then
                -- It starts again with what was saved while the book was open.
                unticked = ending:match("taken out") and true or nil
                saved.footer.additional_content = not unticked
                G_reader_settings:saveSetting("footer", copy(saved.footer))
                G_reader_settings:saveSetting("readingprofile", mine)
                ui = open("no_title")
                assert_eq(#ui.view.footer.additional_footer_content, unticked and 0 or 1)
                reader.close()
                if unticked then before.footer.additional_content = false end
            end
            assert_eq(bar_settings(), before)
            assert_eq({ ours().line_undo, ours().line_in_view, ours().line_unticked }, { nil, nil, unticked })
            recorder.stop()
        end)
    end,

    ["a hidden bar: asked once, and hidden again afterwards"] = function()
        each_book({ { "all at once", { all_at_once = true } }, { "one at a time", one_at_a_time() } }, function(row)
            local footer = row[2]
            start({ model = minutes(20), learning = true, hint = true, footer = footer, mode = 0 })
            local before = bar_settings()
            local ui = open("nested")
            assert_eq(question().text, "The status bar is off, so your chapter time can’t show. Turn it on?")
            answer("Not now")
            turn(30)
            assert_eq({ question(), ui.view.footer_visible }, { nil, false }, "once")
            reader.close()
            assert_eq(bar_settings(), before)
            ours().line_hint = nil
            ui = open("nested")
            local page = ui.rolling.current_page
            answer("Turn on")
            assert_eq({ ui.view.footer_visible, shows(ui, "Learning your reading speed"), ui.rolling.current_page },
                { true, true, page }, bar(ui))
            for _ = 1, 2 do
                reader.close()
                assert_eq(bar_settings(), before, "KOReader's setting is the reader's")
                ui = open("nested")
                assert_eq({ ui.view.footer_visible, shows(ui, "Learning your reading speed") }, { true, true })
            end
            reader.input(function() ui.readingprofile:switch(false) end)
            assert_eq({ ui.view.footer_visible, ui.view.footer.mode }, { false, 0 })
            assert_eq(bar_settings(), before)
            reader.stop_plugin()
            -- Hidden again by the reader: it stays hidden.
            start({ model = minutes(20), hint = true, footer = footer, mode = 0 })
            ui = open("nested")
            answer("Turn on")
            if footer.all_at_once then
                reader.input(function() ui.view.footer:onToggleFooterMode() end)
                assert_eq(ui.view.footer_visible, false)
                reader.close()
                ui = open("nested")
                assert_eq(ui.view.footer_visible, false)
            end
            reader.stop_plugin()
        end)
    end,

    ["our item was on show: the bar is as before after the book, and shows it in the next"] = function()
        each_book({ { "a bar with the pages left", 2 }, { "a hidden bar", 0 } }, function(row)
            start({ model = minutes(20), footer = one_at_a_time(), mode = row[2] })
            local before = bar_settings()
            local ui = open("mixed")
            assert_eq(ui.view.footer_visible, row[2] ~= 0)
            reader.input(function() ui.readingprofile.recorder.listener:show_item() end)
            turn(30)
            for _ = 1, 2 do
                assert_eq({ ui.view.footer_visible, shows(ui, " left in chapter") }, { true, true }, bar(ui))
                reader.close()
                assert_eq(bar_settings(), before)
                ui = open("mixed")
                turn(30)
            end
            local function is_as_before(what)
                assert_eq({ bar_settings(), ui.view.footer.mode, ui.view.footer_visible }, { before, row[2], row[2] ~= 0 }, what)
                if row[2] ~= 0 then assert_eq(shows(ui, "/ 21"), true, bar(ui)) end
            end
            reader.input(function() ui.readingprofile:switch(false) end)
            is_as_before("recording off")
            reader.input(function() ui.readingprofile:switch(true) end)
            turn(30)
            turn(30)
            assert_eq(shows(ui, " left in chapter"), true, bar(ui))
            reader.input(function() menu_of(ui)[5].callback() end)
            is_as_before("the line off")
            -- Chosen away: it isn't on show from then on.
            reader.input(function() menu_of(ui)[4].callback() end)
            assert_eq(ui.view.footer.mode, row[2])
            reader.stop_plugin()
        end)
    end,

    ["taken out of the bar in KOReader's menu: it stays out until it is wanted"] = function()
        start({ model = minutes(20) })
        local ui = open("stories")
        turn(30)
        ui.view.footer.settings.additional_content = false
        reader.close()
        assert_eq(G_reader_settings:readSetting("footer").additional_content, false)
        ui = open("stories")
        turn(30)
        assert_eq(#ui.view.footer.additional_footer_content, 0)
        no_line(ui)
        -- Another plugin's text is no invitation.
        neighbour(ui, "Neighbour")
        turn(30)
        turn(30)
        assert_eq({ shows(ui, "Neighbour"), shows(ui, " left in chapter") }, { true, false })
        assert_eq(ours().line_unticked, true)
        reader.close()
        -- Ticked again in KOReader's menu.
        G_reader_settings:readSetting("footer").additional_content = true
        ui = open("stories")
        turn(30)
        assert_eq(shows(ui, " left in chapter"), true, bar(ui))
        ui.view.footer.settings.additional_content = false
        reader.close()
        assert_eq(G_reader_settings:readSetting("footer").additional_content, false)
        -- Or chosen in ours, where it is ticked already.
        ui = open("stories")
        turn(30)
        no_line(ui)
        reader.input(function() menu_of(ui)[4].callback() end)
        assert_eq(question(), nil, "it can be seen")
        assert_eq(shows(ui, " left in chapter"), true, bar(ui))
        turn(30)
        assert_eq(shows(ui, " left in chapter"), true, bar(ui))
        reader.stop_plugin()
    end,

    ["other plugins in the bar are left alone, and off stops everything"] = function()
        each_book({
            { "our line off", 2, function(ui, on) menu_of(ui)[on and 4 or 5].callback() end },
            { "recording off", 0, function(ui, on) ui.readingprofile:switch(on) end },
        }, function(row)
            local _, model = start({ model = minutes(20) })
            local ui = open("poems")
            neighbour(ui, "Neighbour")
            turn(30)
            assert_eq({ shows(ui, "Neighbour"), shows(ui, " left in chapter") }, { true, true }, bar(ui))
            assert_eq(menu_of(ui)[4].checked_func(), true)
            reader.input(function() row[3](ui, false) end)
            assert_eq(menu_of(ui)[5].checked_func(), row[2] > 0)
            assert_eq(shows(ui, "Neighbour"), true)
            no_line(ui)
            local footer = ui.view.footer
            assert_eq({ #footer.additional_footer_content, footer.settings.additional_content, ours().line_unticked },
                { 1, true, nil })
            model.asked = {}
            assert_eq(texts_read(function() act(ui, { 2 }) end), row[2], "only the recorder's own")
            assert_eq(#model.asked, 0)
            reader.close()
            ui = open("poems")
            turn(30)
            no_line(ui)
            assert_eq(#ui.view.footer.additional_footer_content, 0)
            reader.input(function() row[3](ui, true) end)
            settle()
            turn(30)
            assert_eq(shows(ui, " left in chapter"), true, "on again")
            reader.stop_plugin()
        end)
    end,

    ["the question in the way: once, with the first line, on a page without a window"] = function()
        -- The question comes with the first line that can't be seen, once.
        do
            local _, model = start({ model = minutes(20), learning = true, hint = true, footer = one_at_a_time() })
            local ui = open("hindi")
            assert_eq(question(), nil, "no line yet")
            turn(30)
            assert_eq(question(), nil, "still learning")
            model.is_learning = false
            turn(30)
            assert_eq(question().text,
                "Your chapter time is ready, but the status bar is showing something else. Show it now?")
            no_line(ui)
            local before = bar_settings()
            answer("Not now")
            assert_eq(bar_settings(), before)
            turn(30)
            assert_eq(question(), nil, "once")
            reader.close()
            ui = open("hindi")
            turn(30)
            assert_eq(question(), nil, "once")
            -- The menu brings it back.
            reader.input(function() menu_of(ui)[4].callback() end)
            local page = ui.rolling.current_page
            answer("Show")
            assert_eq(question(), nil)
            assert_eq({ shows(ui, " left in chapter"), ui.rolling.current_page }, { true, page }, bar(ui))
            assert_eq(G_reader_settings:readSetting("reader_footer_mode"), ui.view.footer.mode)
            turn(30)
            assert_eq(shows(ui, " left in chapter"), true)
            reader.close()
            -- The bar was at the page number before, and is again.
            assert_eq(G_reader_settings:readSetting("reader_footer_mode"), 1)
            reader.stop_plugin()
        end
        -- The question waits for a page without a window on it.
        do
            local _, model = start({ model = minutes(20), learning = true, hint = true, footer = one_at_a_time() })
            open("hindi")
            model.is_learning = false
            local window = require("ui/widget/infomessage"):new{ text = "Something else" }
            local real = UIManager.show
            reader.wait(30)
            reader.input(function()
                require("apps/reader/readerui").instance:handleEvent(Event:new("GotoViewRel", 1))
                UIManager:show(window)
            end)
            assert_eq(question(), window)
            assert_eq(ours().line_hint, false)
            reader.input(function() UIManager:close(window) end)
            turn(30)
            assert_eq(question() ~= nil, true)
            assert_eq(UIManager.show, real)
            reader.stop_plugin()
        end
        -- Chosen in the menu before there is a line: the question comes later.
        do
            local _, model = start({ model = minutes(20), learning = true, footer = one_at_a_time(), line = "off" })
            local ui = open("hindi")
            turn(30)
            reader.input(function() menu_of(ui)[4].callback() end)
            assert_eq(question(), nil)
            model.is_learning = false
            turn(30)
            settle()
            turn(30)
            assert_eq(question() ~= nil, true)
            reader.stop_plugin()
        end
    end,

    ["every way not to see the line has its own words"] = function()
        local off, other, full = "The status bar is off", "is showing something else", "is too full"
        -- { what, bar, mode, the question, does the bar show our line? }
        each_book({
            { "it can be seen", { all_at_once = true }, 1, nil, true },
            { "hidden", { all_at_once = true }, 0, off, false },
            { "one at a time, hidden", one_at_a_time(), 0, off, false },
            { "one at a time", one_at_a_time(), 1, other, false },
            { "one at a time, no taps", one_at_a_time({ lock_tap = true }), 1, other, false },
            { "no bar", { disabled = true }, 1, off },
            { "no room", { all_at_once = true, text_font_size = 40 }, 1, full, false },
            { "the reader doesn't want the line", one_at_a_time(), 1, nil, false, place = "off" },
            { "the reader has taken it out", { all_at_once = true }, 1, nil, false, taken_out = true },
        }, function(row)
            start({ model = minutes(20), hint = true, footer = row[2], mode = row[3], line = row.place })
            local ui = open("arabic")
            local footer = ui.view.footer
            if row.taken_out then
                footer.settings.additional_content = false
                footer:updateFooterTextGenerator()
                turn(30)
            end
            local box = question()
            assert_eq(box and box.text:find(row[4] or "nothing", 1, true) ~= nil, row[4] and true, box and box.text)
            if not row.place then assert_eq(ours().line_hint, true) end
            if row[5] ~= nil then
                assert_eq(shows(ui, " left in chapter") and not footer.footer_text:isTruncated()
                    and ui.view.footer_visible, row[5])
            end
            reader.stop_plugin()
        end)
    end,

    ["errors show nothing and cost no page"] = function()
        -- { what, whose, pages before the first, how often, pages with it, attempts }
        each_book({
            { "a model that fails", "model", 1, math.huge, 2 },
            { "our own mistakes", "eta", 0, math.huge, 8, 5 },
            { "a line that is up goes", "eta", 1, math.huge, 1, 1 },
            { "after five the line is off, for this book only", "eta", 0, 5, 9, 5 },
        }, function(row)
            local broken, calls = row[3] == 0, 0
            local function fail()
                if not broken or calls >= row[4] and row[4] > 5 then return end
                calls = calls + 1
                if calls <= row[4] then error("broken") end
            end
            start({ model = function()
                if row[2] == "model" then fail() end
                return 1200
            end, prepare = function()
                if row[2] == "model" then return end
                local eta = require("readingprofile_eta")
                local real = eta.chapter_line
                eta.chapter_line = function(...)
                    fail()
                    return real(...)
                end
            end })
            local ui
            local logged = log_of(function()
                ui = open("hindi")
                act(ui, { row[3] })
                if row[3] > 0 then assert_eq(shows(ui, " left in chapter"), true, bar(ui)) end
                broken = true
                for _ = 1, row[5] do
                    turn(30)
                    no_line(ui)
                end
            end)
            assert_eq(logged, 1)
            if row[6] then assert_eq(calls, row[6]) end
            assert_eq(ui.rolling.current_page, 1 + row[3] + row[5])
            reader.close()
            if row[4] == 5 then
                ui = open("hindi")
                turn(30)
                assert_eq(shows(ui, " left in chapter"), true, bar(ui))
            end
            assert_eq(#reader.stop_plugin().page_view, 1 + row[3] + row[5] + (row[4] == 5 and 2 or 0))
        end)
    end,

    ["nothing is shown while relearning"] = function()
        local _, model = start({ model = minutes(20) })
        open("arabic")
        for _ = 1, 3 do turn(30) end
        reader.close()
        reader.recorder.stop()
        model.discards = true
        model.is_learning = true
        reader.start_plugin(true, function() package.loaded["readingprofile_speedmodel"] = model end)
        local settings = G_reader_settings:readSetting("readingprofile")
        settings.line_hint = true
        local ui = reader.open_new(book("arabic"))
        -- Opening runs 2.5 s of timers, in which these few pages were read again to the end.
        assert_eq(ui.readingprofile.recorder:now().model ~= nil, true)
        reader.close()
        -- As if that took longer. now() and ask_model() give no model while it lasts.
        local class = getmetatable(ui.readingprofile.recorder).__index
        local real_now, real_ask = class.now, class.ask_model
        class.now = function(self)
            local now = real_now(self)
            if now then now.model = nil end
            return now
        end
        class.ask_model = function() return nil end
        ui = reader.open_new(book("arabic"))
        for _ = 1, 3 do reader.run_timers(2.5) end
        no_line(ui)
        class.now, class.ask_model = real_now, real_ask
        for _ = 1, 3 do reader.run_timers(2.5) end
        settle()
        assert_eq(shows(ui, "Learning your reading speed"), true, "on the page it opened on: " .. bar(ui))
        settle()
        model.is_learning = false
        for _ = 1, 25 do turn(30) end
        reader.close()
        ui = open("arabic")
        turn(30)
        assert_eq(shows(ui, " left in chapter"), true, "and then it is there")
        reader.stop_plugin()
    end,

    ["no line on the page of a PDF, nor in continuous view: said once, and then nothing is counted for it"] = function()
        local no_margin = "This kind of book has no margin for your chapter time. Show it in the status bar?"
        -- { what, book, what is said, continuous view }
        each_book({
            { "a PDF by page", "pdf", no_margin }, { "scrolled", "pdf", no_margin, true },
            { "an e-book", "no_toc", "In continuous view there is no margin for your chapter time. Show it in the status bar?",
                true },
        }, function(row)
            G_reader_settings:saveSetting("kopt_page_scroll", row[4] and 1 or 0)
            local _, model = start({ model = minutes(20), line = "page" })
            local ui = open(row[2])
            if ui.rolling then act(ui, { { "SetViewMode", "scroll" }, "settle" }) end
            if not question() then turn(30) end
            assert_eq(question().text, row[3])
            answer("Not now")
            model.asked = {}
            turn(30)
            turn(30)
            assert_eq({ #model.asked, question() }, { 0, nil })
            local display = ui.readingprofile.recorder.listener
            assert_eq({ display.text, display.line.key }, { nil, "none" }, "nor an old time for others")
            assert_eq(select(2, menu_of(ui)).text_func(), "Time left in the chapter: no room in this book")
            assert_eq(ui.rolling and ui.view.view_mode == "scroll" or ui.view.page_scroll == true, row[4] == true)
            reader.input(function() menu_of(ui)[4].callback() end)
            settle()
            turn(30)
            assert_eq(shows(ui, "20 min left in book"), true, bar(ui))
            -- The drawn pages are in the same cache: the text of pages ahead stays out.
            assert_eq(require("document/doccache"):check("textbox|" .. ui.document.file .. "|6"), nil)
            reader.stop_plugin()
        end)
    end,
}

-- The bar's settings are put back, or the line would show in the specs that follow.
for name, run in pairs(spec) do
    spec[name] = function() put_back_settings(run) end
end

return spec
