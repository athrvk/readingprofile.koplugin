-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The recorder in a real reader: real documents, windows and events, with
-- clocks that only move when the test says so.
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")
local UIManager = require("ui/uimanager")

local DIR = DataStorage:getDataDir()

local made = {}
local function book(name)
    if not made[name] then
        made[name] = DIR .. "/" .. name .. (name == "pdf" and ".pdf" or name == "no_toc" and ".fb2" or ".epub")
        books[name](made[name])
    end
    return made[name]
end

local function open(name)
    return reader.open_new(book(name))
end

-- Reads n pages, `seconds` each.
local function read(n, seconds)
    for _ = 1, n do
        reader.wait(seconds or 30)
        reader.tap()
    end
end

local function pick(rows, column, value)
    local found = {}
    for _, row in ipairs(rows) do
        if row[column] == value then found[#found + 1] = row end
    end
    return found
end

local function column(rows, name)
    local values = {}
    for i, row in ipairs(rows) do values[i] = row[name] == nil and "-" or row[name] end
    return values
end

local function kinds(rows)
    return table.concat(column(rows, "kind"), " ")
end

local function only(rows, kind)
    local found = pick(rows, "kind", kind)
    assert_eq(#found, 1, "rows of kind " .. kind)
    return found[1]
end

return {
    ["a session is recorded as it was scripted"] = function()
        local began = reader.wall
        reader.start_plugin()
        local ui = open("main")
        read(12, 30)
        -- A lookup of 8 seconds on page 13.
        reader.wait(10)
        ui.dictionary:showDict("sesquipedalian", { { dict = "Made up", word = "sesquipedalian",
            definition = "a made-up meaning" } })
        reader.pump()
        reader.wait(8)
        reader.input(function() UIManager:close(ui.dictionary.dict_window) end)
        reader.wait(12)
        reader.swipe("west")
        -- Asleep for an hour on page 14, after 20 seconds.
        reader.wait(20)
        UIManager:broadcastEvent(Event:new("Suspend"))
        reader.wait(3600)
        UIManager:broadcastEvent(Event:new("Resume"))
        reader.wait(15)
        reader.tap()
        -- Another font size on page 15.
        reader.wait(5)
        ui:handleEvent(Event:new("ChangeSize", 2))
        reader.run_timers(1)
        reader.wait(5)
        -- By the chapter list to the first page.
        reader.input(function() ui.toc:onShowToc() end)
        reader.wait(4)
        reader.input(function() ui.toc.toc_menu:onMenuSelect(ui.toc.toc[1]) end)
        read(14, 25)
        reader.wait(7)
        local rows = reader.stop_plugin()

        assert_eq(#rows.book, 1)
        local b = rows.book[1]
        assert_eq({ b.title, b.authors, b.series, b.series_index, b.language, b.text_language, b.format,
            b.first_seen_progress, b.first_seen_ts },
            { "The Paper Boats", "Ada Example", "Marsh Tales", 2, "en-GB", "en", "epub", 0, began })
        assert_eq(#b.md5, 32)
        assert_eq(type(b.cre_dom_version), "number")
        assert_eq(kinds(rows.book_event), "status open close")

        local v = rows.page_view
        assert_eq(#v, 12 + 1 + 1 + 1 + 1 + 14 + 1)
        assert_eq(v[1].entered_by, "open")
        assert_eq(v[#v].left_by, "close")
        for i = 2, #v do assert_eq(v[i].entered_by, v[i - 1].left_by, "view " .. i) end
        for i, row in ipairs(v) do
            assert_eq(row.counted, 1, "counted " .. i)
            assert_near(row.total_s, row.awake_s + row.asleep_s, 1e-6)
            assert_eq(row.words > 0, true, "words " .. i)
            if i < 16 then assert_eq(row.page, i, "page") end
        end
        for i = 1, 12 do
            assert_eq({ v[i].awake_s, v[i].covered_s, v[i].touched, v[i].turn_method, v[i].left_by },
                { 30, 0, 1, "tap", "forward" }, "page " .. i)
        end
        assert_eq({ v[13].awake_s, v[13].covered_s, v[13].turn_method }, { 30, 8, "swipe" })
        assert_eq({ v[14].awake_s, v[14].asleep_s, v[14].sleep_count, v[14].idle_before_sleep_s,
            v[14].sleep_cause, v[14].wake_cause }, { 35, 3600, 1, 20, "unknown", "unknown" })
        assert_eq({ v[15].awake_s, v[15].left_by, v[15].layout_changed }, { 5, "rerender", 1 })
        assert_eq({ v[16].awake_s, v[16].left_by, v[16].layout_changed, v[16].covered_s },
            { 9, "jump", 0, 4 })
        assert_eq(v[17].page, 1)
        assert_eq(#rows.layout, 2)
        assert_eq({ rows.layout[1].font_size + 1 <= rows.layout[2].font_size, rows.layout[1].view_mode,
            rows.layout[1].margins, rows.layout[1].word_spacing }, { true, "page", "10,15,10,15", "95,75" })
        assert_eq({ v[15].layout_id, v[16].layout_id }, { 1, 2 })

        -- Pages join up, and the last one of the book has no end.
        for i = 1, 14 do assert_eq(v[i].end_xp, v[i + 1].start_xp, "end of page " .. i) end

        local e = rows.reader_event
        assert_eq({ only(e, "dictionary").duration_s, only(e, "dictionary").page_view_id }, { 8, v[13].id })
        assert_eq({ only(e, "sleep").value, only(e, "sleep").idle_s, only(e, "sleep").page_view_id },
            { "unknown", 20, v[14].id })
        assert_eq({ only(e, "wake").duration_s, only(e, "wake").value }, { 3600, "unknown" })
        assert_eq({ only(e, "toc").duration_s, only(e, "toc").page_view_id }, { 4, v[16].id })
        assert_eq(#pick(e, "kind", "overlay"), 0)

        assert_eq(#rows.toc_snapshot, 1)
        local items = rows.toc_snapshot[1].items_json
        assert_eq({ #items, items[1].title, items[1].depth, items[1].page, items[2].title },
            { 3, "Low Water", 1, 1, "High Water" })
        assert_eq(kinds(rows.coverage), "app_start app_stop")
        assert_eq(#pick(rows.perf, "kind", "count_page"), 1)
        assert_eq(#pick(rows.perf, "kind", "model_update"), 1)
        assert_eq(only(rows.perf, "versions").value:match("plugin=(.*)$"), "0.0.1-test")
    end,

    ["time in the sitting"] = function()
        reader.start_plugin()
        local ui = open("stories")
        read(3, 30)
        reader.wait(10)
        local r = ui.readingprofile.recorder
        assert_eq(r:now().sitting_elapsed_s, 100)
        UIManager:broadcastEvent(Event:new("Suspend"))
        reader.wait(3600)
        UIManager:broadcastEvent(Event:new("Resume"))
        reader.wait(5)
        assert_eq(r:now().sitting_elapsed_s, 5, "a long sleep ends the sitting")
        reader.tap()
        reader.wait(5)
        assert_eq(r:now().sitting_elapsed_s, 10)
        reader.close()
        reader.wait(300)
        ui = open("hidden")
        reader.wait(1)
        assert_eq(ui.readingprofile.recorder:now().sitting_elapsed_s, 11, "another book, same sitting")
        reader.close()
        reader.wait(601)
        ui = open("stories")
        reader.wait(1)
        assert_eq(ui.readingprofile.recorder:now().sitting_elapsed_s, 1, "after a long time away")
        reader.stop_plugin()
    end,

    ["only touches and keys are input, not what the device says"] = function()
        local Key = require("device/key")
        local Widget = require("ui/widget/widget")
        local handlers = UIManager.event_handlers
        handlers.Charging = function() end
        reader.start_plugin()
        local ui = open("poems")
        local r = ui.readingprofile.recorder
        local function nobody()
            reader.device("Charging")
            -- KOReader's own name for what it doesn't know, and for a request from
            -- the network.
            reader.device(Event:new("GenericInput", {}))
            reader.device(Event:new("InputEvent"))
        end
        -- A clock opened by a timer, with something from the device every minute.
        read(1)
        local clock = Widget:new{ covers_fullscreen = true }
        UIManager:show(clock)
        reader.pump()
        for _ = 1, 60 do
            reader.wait(60)
            nobody()
        end
        reader.device(function() UIManager:close(clock) end)
        reader.wait(40)
        assert_eq(r:now().sitting_elapsed_s, 40)
        reader.tap()

        -- A page turned by a timer is still an automatic one, and time without a
        -- touch goes on.
        reader.wait(20)
        nobody()
        reader.wait(20)
        ui:handleEvent(Event:new("GotoViewRel", 1))
        reader.pump()
        reader.wait(5)
        reader.input(Event:new("KeyRepeat", Key:new("F24", {}))) -- any key counts
        reader.wait(300)
        nobody()
        reader.wait(100)
        UIManager:broadcastEvent(Event:new("Suspend"))
        reader.wait(50)
        UIManager:broadcastEvent(Event:new("Resume"))
        local rows = reader.stop_plugin()
        handlers.Charging = nil
        local v = rows.page_view
        assert_eq({ v[3].left_by, v[3].touched, v[3].turn_method }, { "forward", 0, "auto" })
        assert_eq(v[2].touched, 1)
        assert_eq({ v[4].touched, v[4].idle_before_sleep_s }, { 1, 400 })
    end,

    ["a touch is noted before KOReader handles it, also with another plugin in between"] = function()
        local handlers = UIManager.event_handlers
        local original = handlers.__default__
        reader.start_plugin()
        local ui = open("nested")
        local seen = 0
        local ours = handlers.__default__
        assert_eq(ours ~= original, true)
        handlers.__default__ = function(...) seen = seen + 1 return ours(...) end
        reader.wait(10)
        reader.tap()
        reader.close()
        ui = open("nested")
        reader.wait(10)
        reader.tap()
        assert_eq(ui.rolling.current_page > 1, true)
        reader.close()
        handlers.__default__ = original
        local v = reader.stop_plugin().page_view
        assert_eq(seen, 2)
        assert_eq({ v[1].touched, v[1].turn_method, v[3].touched, v[3].turn_method }, { 1, "tap", 1, "tap" })
    end,

    ["turning back, jumping, hidden parts, the end"] = function()
        -- Turning back, jumping, and turning without a touch.
        do
            reader.start_plugin()
            local ui = open("hindi")
            read(3)
            reader.wait(5)
            reader.swipe("east")
            reader.wait(5)
            ui:handleEvent(Event:new("GotoPage", 9))
            reader.pump()
            -- The auto-turn plugin: no input at all.
            reader.wait(40)
            ui:handleEvent(Event:new("GotoViewRel", 1))
            reader.pump()
            -- A touch, and an automatic turn much later.
            reader.input()
            reader.gesture({ ges = "tap", pos = { x = 300, y = 795 } })
            reader.run_timers(1)
            reader.wait(40)
            ui:handleEvent(Event:new("GotoViewRel", 1))
            reader.pump()
            local v = reader.stop_plugin().page_view
            assert_eq(column(v, "left_by"),
                { "forward", "forward", "forward", "back", "jump", "forward", "forward", "close" })
            assert_eq(column(v, "turn_method"), { "tap", "tap", "tap", "swipe", "-", "auto", "-", "-" })
            assert_eq({ v[6].touched, v[7].touched }, { 0, 1 })
        end
        -- Hidden parts are skipped, and that is an ordinary turn.
        do
            G_reader_settings:saveSetting("hide_nonlinear_flows", true)
            reader.start_plugin()
            local ui = open("hidden")
            assert_eq(ui.document:hasHiddenFlows(), true)
            read(9)
            reader.wait(5)
            reader.swipe("east")
            local v = reader.stop_plugin().page_view
            G_reader_settings:delSetting("hide_nonlinear_flows")
            assert_eq(column(v, "left_by"), { "forward", "forward", "forward", "forward", "forward",
                "forward", "forward", "forward", "forward", "back", "close" })
            local skipped = false
            for i = 2, #v do skipped = skipped or v[i].page > v[i - 1].page + 1 end
            assert_eq(skipped, true, "the test never crossed the hidden part")
        end
        -- The end of the book.
        do
            reader.start_plugin()
            local ui = open("hindi")
            ui:handleEvent(Event:new("GotoPage", ui.document:getPageCount()))
            reader.pump()
            reader.wait(20)
            reader.tap()
            reader.run_timers(1)
            local rows = reader.stop_plugin()
            local v = rows.page_view
            assert_eq({ #v, v[2].end_xp, v[2].left_by, v[2].words > 0 }, { 2, nil, "close", true })
            assert_eq(kinds(rows.book_event), "status open end_reached close")
        end
    end,

    ["two pages side by side are one view"] = function()
        reader.start_plugin()
        local ui = open("arabic")
        ui:handleEvent(Event:new("SetVisiblePages", 2))
        reader.run_timers(1)
        read(4)
        reader.wait(3)
        reader.swipe("east")
        local rows = reader.stop_plugin()
        local v = rows.page_view
        assert_eq(column(v, "left_by"),
            { "rerender", "forward", "forward", "forward", "forward", "back", "close" })
        assert_eq(rows.layout[2].visible_pages, 2)
        for i = 2, 5 do assert_eq(v[i].end_xp, v[i + 1].start_xp, "view " .. i) end
    end,

    ["scroll mode, every piece of text once"] = function()
        -- Scroll mode.
        do
            reader.start_plugin()
            local ui = open("long_title")
            reader.wait(5)
            ui.view:onSetViewMode("scroll")
            reader.run_timers(1)
            read(4)
            reader.wait(5)
            reader.swipe("east")
            -- A few lines further is still the same place.
            ui.rolling:_gotoPos(ui.rolling.current_pos + 100)
            reader.pump()
            ui:handleEvent(Event:new("GotoPage", 18))
            reader.pump()
            local rows = reader.stop_plugin()
            local v = rows.page_view
            assert_eq(column(v, "left_by"),
                { "rerender", "forward", "forward", "forward", "forward", "back", "jump", "close" })
            assert_eq(rows.layout[2].view_mode, "scroll")
            for i = 2, 5 do
                assert_eq(v[i].progress < v[i + 1].progress, true, "progress")
                assert_eq({ v[i].counted, v[i].words > 20, v[i].start_xp ~= nil, v[i].end_xp ~= nil },
                    { 1, true, true, true })
            end
        end
        -- Scroll mode counts every piece of text once.
        do
            reader.start_plugin()
            local ui = open("long_title")
            ui.view:onSetViewMode("scroll")
            reader.run_timers(1)
            local class = require("document/credocument")
            local textstats = require("readingprofile_textstats")
            local function words(from, to)
                return textstats.count(class.getTextFromXPointers(ui.document, from, to), "en").words
            end
            -- Steps of 60% of a screen, so that much is seen twice.
            local step = math.floor(ui.dimen.h * 0.6)
            for _ = 1, 8 do
                reader.wait(20)
                reader.input(function() ui.rolling:_gotoPos(ui.rolling.current_pos + step) end)
            end
            reader.input(function() ui.rolling:_gotoPos(ui.rolling.current_pos - step) end)
            -- Two steps in one go: nobody saw where the first one ended.
            reader.input(function()
                ui.rolling:_gotoPos(ui.rolling.current_pos + step)
                ui.rolling:_gotoPos(ui.rolling.current_pos + step)
            end)
            reader.input(function() ui.rolling:_gotoPos(ui.rolling.current_pos + step) end)
            reader.close()
            local v = reader.rows().page_view
            assert_eq(column(v, "entered_by"), { "open", "rerender", "forward", "forward", "forward", "forward",
                "forward", "forward", "forward", "forward", "back", "forward", "forward", "forward" })
            local whole, sum = {}, 0
            ui = reader.open(book("long_title"))
            for i = 2, 11 do
                whole[i] = words(v[i].start_xp, v[i].end_xp)
                if i <= 10 then sum = sum + v[i].words end
            end
            assert_near(v[2].words, whole[2], 3, "the first view: the whole screen")
            assert_near(v[11].words, whole[11], 3, "gone back: the whole screen")
            for i = 3, 10 do assert_eq(v[i].words < 0.8 * whole[i], true, "only what is new in " .. i) end
            assert_near(sum, words(v[2].start_xp, v[10].end_xp), 8, "each word once")
            assert_eq({ v[12].counted, v[13].counted, v[14].counted }, { 0, 0, 1 })
            assert_eq({ v[13].words, v[13].end_xp ~= nil }, { nil, true })
            reader.stop_plugin()
        end
    end,

    ["PDFs, by page and scrolled"] = function()
        local by_page = 0 -- words
        -- A PDF.
        do
            G_reader_settings:saveSetting("kopt_page_scroll", 0)
            reader.start_plugin()
            open("pdf")
            for _ = 1, 12 do -- zoomed in, a page takes several turns
                reader.wait(10)
                reader.tap()
            end
            local rows = reader.stop_plugin()
            local v = rows.page_view
            assert_eq(column(v, "page"), { 1, 2, 3, 4, 5, 6 })
            assert_eq({ rows.book[1].format, rows.book[1].cre_dom_version, rows.book[1].text_language },
                { "pdf", nil, nil })
            for i = 1, 5 do
                by_page = by_page + v[i].words / 5
                assert_eq({ v[i].start_xp, v[i].end_xp, v[i].left_by, v[i].counted, v[i].sentences,
                    v[i].paragraphs }, { nil, nil, "forward", 1, 30, 1 })
            end
            assert_eq({ v[6].counted, v[6].words, v[6].images }, { 1, 0, nil }, "a page without text")
            assert_eq({ rows.layout[1].font_face, rows.layout[1].view_mode }, { nil, "page" })
        end
        -- A PDF that scrolls.
        -- KOReader's default for PDFs.
        do
            G_reader_settings:saveSetting("kopt_page_scroll", 1)
            reader.start_plugin()
            local class, fetched = require("document/pdfdocument"), 0
            local real, own = class.getPageTextBoxes, rawget(class, "getPageTextBoxes")
            class.getPageTextBoxes = function(...)
                fetched = fetched + 1
                return real(...)
            end
            open("pdf")
            for _ = 1, 8 do
                reader.wait(10)
                reader.tap()
            end
            local rows = reader.stop_plugin()
            class.getPageTextBoxes = own
            local v = rows.page_view
            assert_eq(rows.layout[1].view_mode, "scroll")
            assert_eq({ #v >= 4, v[1].page, v[1].progress, fetched <= 3 * #v }, { true, 1, 0, true })
            local words, share = 0, 0
            for i = 1, #v do
                if i > 1 then
                    assert_eq(v[i].progress > v[i - 1].progress, true)
                    assert_eq({ v[i - 1].left_by, v[i - 1].turn_method }, { "forward", "tap" })
                end
                -- Until the last page, on which there is no text.
                if v[i].counted == 1 and v[i].words > 0 then words, share = words + v[i].words, share + v[i].page_share end
            end
            assert_near(words / share, by_page, 0.02 * by_page, "words a page")
        end
    end,

    ["every window has its kind and its time"] = function()
        reader.start_plugin()
        local ui = open("no_title")
        local function for_a_while(seconds, show, close)
            reader.input(show)
            reader.wait(seconds)
            reader.input(close)
            reader.wait(1)
        end
        for_a_while(2, function() ui.menu:onShowMenu() end, function() ui.menu:onCloseReaderMenu() end)
        for_a_while(3, function() ui.config:onShowConfigMenu() end,
            function() ui.config:onCloseConfigMenu() end)
        for_a_while(4, function()
            ui.wikipedia:showDict("w", { { dict = "W", word = "w", definition = "d" } })
        end, function() UIManager:close(ui.wikipedia.dict_window) end)
        for_a_while(5, function() ui.search:onShowFulltextSearchInput() end, function()
            ui.search.input_dialog:onCloseKeyboard()
            UIManager:close(ui.search.input_dialog)
        end)
        local translator = require("ui/translator")
        local real_load = translator.loadPage
        translator.loadPage = function() return { { { "translated", "text" } }, nil, "fr" } end
        local text_window
        for_a_while(6, function()
            translator:_showTranslation("text", false, "fr", "en")
            text_window = UIManager:getTopmostVisibleWidget()
        end, function() UIManager:close(text_window) end)
        translator.loadPage = real_load
        local info = require("ui/widget/infomessage"):new{ text = "x" }
        for_a_while(7, function() UIManager:show(info) end, function() UIManager:close(info) end)
        UIManager:show(require("ui/widget/notification"):new{ text = "a toast is not a window" })
        reader.input()

        local rows = reader.stop_plugin()
        local e = rows.reader_event
        for kind, seconds in pairs({ menu_top = 2, menu_bottom = 3, wikipedia = 4, search = 5, translate = 6,
            overlay = 7 }) do
            assert_eq(only(e, kind).duration_s, seconds, kind)
        end
        assert_eq(#pick(e, "kind", "dictionary"), 0)
        assert_eq(#rows.page_view, 1)
        assert_eq(rows.page_view[1].covered_s, 27)
    end,

    ["a sleep with a window open doesn't count as window time"] = function()
        reader.start_plugin()
        local ui = open("main")
        ui.menu:onShowMenu()
        reader.input()
        reader.wait(5)
        UIManager:broadcastEvent(Event:new("Suspend"))
        reader.wait(500)
        UIManager:broadcastEvent(Event:new("Resume"))
        reader.wait(2)
        reader.input(function() ui.menu:onCloseReaderMenu() end)
        local rows = reader.stop_plugin()
        assert_eq(only(rows.reader_event, "menu_top").duration_s, 7)
        assert_eq(rows.page_view[1].covered_s, 7)
    end,

    ["marks, notes and links, and none of their text"] = function()
        local WORD, NOTE = "zanzibarquux", "privatethoughtquux"
        local log = {}
        local logger = require("logger")
        local real_warn, real_info = logger.warn, logger.info
        logger.warn = function(...) log[#log + 1] = table.concat({ tostring((...)), tostring((select(2, ...))) }, " ") end
        logger.info = logger.warn
        reader.start_plugin()
        local ui = open("main")
        ui.dictionary:showDict(WORD, { { dict = "D", word = WORD, definition = WORD } })
        reader.input()
        UIManager:close(ui.dictionary.dict_window)
        reader.input()

        local doc = ui.document
        local range = doc._document:getTextFromPositions(50, 300, 400, 330, false, false)
        ui.highlight.selected_text = { text = "né " .. WORD, pos0 = range.pos0, pos1 = range.pos1 }
        local index = ui.highlight:saveHighlight()
        ui.highlight:editNote(index)
        reader.input()
        reader.wait(9)
        local editor
        for widget in UIManager:topdown_widgets_iter() do
            if widget.getInputText and widget.button_table then editor = widget break end
        end
        editor:setInputText(NOTE)
        editor.button_table:getButtonById("close")
        for _, row in ipairs(editor.buttons) do
            for _, button in ipairs(row) do
                if button.is_enter_default then button.callback() end
            end
        end
        reader.input()
        ui.bookmark:toggleBookmark()
        ui.bookmark:toggleBookmark()

        local links = doc:getPageLinks(true)
        local internal, footnote
        for _, link in ipairs(links) do
            if link.section and not footnote then footnote = link
            elseif link.section then internal = link end
        end
        ui.link:onGotoLink({ xpointer = "https://example.org/" })
        reader.input()
        UIManager:close(ui.link.external_link_dialog)
        reader.input()
        assert_eq(ui.link:showAsFootnotePopup({ xpointer = footnote.section, a_xpointer = footnote.a_xpointer,
            from_xpointer = footnote.a_xpointer }) == true, true, "no footnote popup")
        reader.input()
        reader.wait(6)
        UIManager:close(UIManager:getTopmostVisibleWidget())
        reader.input()
        ui.link:onGotoLink({ xpointer = internal.section })
        reader.input()
        local share = DIR .. "/marks.jsonl"
        assert_eq(reader.recorder.export(share, false), true)
        local rows = reader.stop_plugin()
        logger.warn, logger.info = real_warn, real_info

        local e = rows.reader_event
        assert_eq(only(e, "highlight").value, 3 + #WORD, "characters, not bytes")
        assert_eq({ only(e, "note").duration_s, only(e, "note").value }, { 9, nil })
        assert_eq(column(pick(e, "kind", "bookmark"), "value"), { 1, 0 })
        assert_eq(column(pick(e, "kind", "link"), "value"), { "external", "internal" })
        assert_eq(only(e, "footnote").duration_s, 6)
        assert_eq(#pick(e, "kind", "dictionary"), 1)
        assert_eq(kinds(rows.book_event), "status open notes close")
        for _, path in ipairs({ share, reader.db_path }) do
            local file = io.open(path, "rb")
            local text = file:read("*a")
            file:close()
            assert_eq({ text:find(WORD, 1, true), text:find(NOTE, 1, true) }, {}, path:match("[^/]+$"))
        end
        assert_eq(table.concat(log, "\n"):find("quux", 1, true), nil)
    end,

    ["surroundings, room light, firmware"] = function()
        -- Surroundings: once at the start, then on change.
        do
            reader.start_plugin()
            local ui = open("mixed")
            local powerd = Device:getPowerDevice()
            read(1)
            ui:handleEvent(Event:new("ToggleNightMode"))
            ui.view.footer:onToggleFooterMode()
            reader.pump()
            for level = 1, 5 do powerd:setIntensity(level) reader.pump() end
            UIManager:broadcastEvent(Event:new("Charging"))
            UIManager:broadcastEvent(Event:new("Charging"))
            UIManager:broadcastEvent(Event:new("NotCharging"))
            read(2)
            ui:handleEvent(Event:new("SetNightMode", false))
            local rows = reader.stop_plugin()
            local e = rows.reader_event
            assert_eq(column(pick(e, "kind", "night_mode"), "value"), { 0, 1, 0 })
            assert_eq(#pick(e, "kind", "status_bar") >= 1, true)
            local light = pick(e, "kind", "frontlight")
            if Device:hasFrontlight() then
                assert_eq({ #light, light[#light].value, light[#light].page_view_id },
                    { 2, powerd:frontlightIntensity(), rows.page_view[2].id })
            end
            local charging = column(pick(e, "kind", "charging"), "value")
            assert_eq({ charging[#charging - 1], charging[#charging] }, { 1, 0 })
        end
        -- Room light: after waking up, and nothing if it can't be read.
        do
            local lux, reads = 50, 0
            local powerd = Device:getPowerDevice()
            Device.hasLightSensor, Device.isKindle = function() return true end, function() return true end
            Device.ambientBrightnessLevel = function() reads = reads + 1 return lux and 1 or 0 end
            powerd.lipc_handle = { get_int_property = function() return lux end }
            reader.start_plugin()
            open("mixed")
            for _, value in ipairs({ 60, false }) do
                lux = value
                UIManager:broadcastEvent(Event:new("Suspend"))
                reader.pump()
                reader.wait(100)
                local before = reads
                UIManager:broadcastEvent(Event:new("Resume"))
                assert_eq(reads, before, "nobody waits for it")
                reader.pump()
            end
            local rows = reader.stop_plugin()
            Device.hasLightSensor, Device.isKindle, Device.ambientBrightnessLevel = nil, nil, nil
            powerd.lipc_handle = nil
            assert_eq(column(pick(rows.reader_event, "kind", "room_light"), "value"), { 1, 1 })
        end
        -- The firmware: KOReader's word, or a Kindle's own file.
        do
            local real_open, real_kindle, real_rev = io.open, Device.isKindle, Device.firmware_rev
            local opened = {}
            local function versions(rev, is_kindle, text)
                Device.firmware_rev, Device.isKindle = rev, function() return is_kindle end
                io.open = function(path, ...)
                    if path ~= "/etc/prettyversion.txt" then return real_open(path, ...) end
                    opened[#opened + 1] = path
                    if not text then return nil, "no such file" end
                    local file = io.tmpfile()
                    file:write(text)
                    file:seek("set")
                    return file
                end
                reader.start_plugin()
                open("mixed")
                local ok, rows = pcall(reader.stop_plugin)
                io.open, Device.isKindle, Device.firmware_rev = real_open, real_kindle, real_rev
                assert(ok, rows)
                return only(rows.perf, "versions").value:match("firmware=([^,]*),plugin=")
            end
            assert_eq(versions("4.38.1", false), "4.38.1")
            assert_eq(versions(nil, false), "unknown")
            assert_eq(versions("none", false), "unknown")
            assert_eq(#opened, 0)
            assert_eq(versions(nil, true, "Kindle 5.19.2 (4670760040)\n"), "5.19.2")
            assert_eq(versions(nil, true, "Kindle 5.17.1.0.3, build 7\n"), "5.17.1.0.3")
            assert_eq(versions(nil, true, "Somebody's own text\n"), "unknown")
            assert_eq(versions(nil, true, ""), "unknown")
            assert_eq(versions(nil, true), "unknown")
        end
    end,

    ["sleep: why, and what only looks like it"] = function()
        -- Why it slept and woke, on Kindle and on Kobo.
        do
            local calls = {}
            local handlers = UIManager.event_handlers
            local real = { Suspend = handlers.Suspend, Resume = handlers.Resume,
                suspend = rawget(UIManager, "suspend") }
            local function broadcast(name) UIManager:broadcastEvent(Event:new(name)) end
            -- Fakes that do what the real ones do towards us.
            Device.intoScreenSaver = function(self, source)
                calls[#calls + 1] = { self == Device, source }
                broadcast("Suspend")
                return "slept", nil, source
            end
            Device.outofScreenSaver = function(_, source) calls[#calls + 1] = source broadcast("Resume") end
            handlers.Suspend = function() broadcast("Suspend") end
            handlers.Resume = function() broadcast("Resume") end
            handlers.PowerRelease = function()
                if Device.test_sleeps then handlers.Resume() else handlers.Suspend() end
                Device.test_sleeps = not Device.test_sleeps
            end
            handlers.SleepCoverClosed = function() handlers.Suspend() end
            handlers.SleepCoverOpened = function() handlers.Resume() end
            local before = { Device.intoScreenSaver, Device.outofScreenSaver, handlers.PowerRelease,
                handlers.SleepCoverClosed, handlers.SleepCoverOpened, UIManager.suspend }

            reader.start_plugin()
            open("stories")
            local function night(sleep, wake)
                reader.wait(60)
                sleep()
                reader.pump()
                reader.wait(100)
                wake()
                reader.pump()
            end
            night(function()
                local results = { n = select("#", Device:intoScreenSaver(2)), Device:intoScreenSaver(2) }
                assert_eq({ results.n, results[1], results[3] }, { 3, "slept", 2 }, "results are passed on")
            end, function() Device:outofScreenSaver(6) end)
            night(function() Device:intoScreenSaver(4) end, function() Device:outofScreenSaver(1) end)
            night(function() UIManager:suspend() end, handlers.Resume)
            -- On a Kindle KOReader sleeps by a press of the button in software.
            handlers.Suspend = function() reader.wait(1) Device:intoScreenSaver(2) end
            night(function() UIManager:suspend() end, handlers.Resume)
            handlers.Suspend = function() broadcast("Suspend") end
            night(function() handlers.PowerRelease() end, function() handlers.PowerRelease() end)
            night(function() handlers.SleepCoverClosed() end, function() handlers.SleepCoverOpened() end)
            night(handlers.Suspend, handlers.Resume)

            -- Another plugin wraps two of them after us, and stays when we go.
            local ours, ours_too = Device.intoScreenSaver, handlers.PowerRelease
            local others = 0
            Device.intoScreenSaver = function(...) others = others + 1 return ours(...) end
            handlers.PowerRelease = function(...) others = others + 1 return ours_too(...) end
            reader.close()
            assert_eq({ Device.outofScreenSaver, handlers.SleepCoverClosed, handlers.SleepCoverOpened,
                UIManager.suspend }, { before[2], before[4], before[5], before[6] }, "given back")
            calls = {}
            assert_eq((Device:intoScreenSaver(2)), "slept")
            handlers.PowerRelease()
            assert_eq({ others, #calls }, { 2, 1 }, "the originals still run, once")

            -- With the next book it goes on, through the other plugin's function.
            open("stories")
            night(function() Device:intoScreenSaver(4) end, function() Device:outofScreenSaver(1) end)
            assert_eq(#calls, 3, "still once")
            local rows = reader.stop_plugin()
            Device.intoScreenSaver, Device.outofScreenSaver, Device.test_sleeps = nil, nil, nil
            handlers.PowerRelease, handlers.SleepCoverClosed, handlers.SleepCoverOpened = nil, nil, nil
            handlers.Suspend, handlers.Resume = real.Suspend, real.Resume
            assert_eq(column(pick(rows.reader_event, "kind", "sleep"), "value"), { "button", "cover",
                "software", "software", "button", "cover", "unknown", "cover" })
            assert_eq(column(pick(rows.reader_event, "kind", "wake"), "value"), { "cover", "button",
                "unknown", "unknown", "button", "cover", "unknown", "button" })
        end
        -- Another plugin's lock screen counts as sleep.
        do
            local Widget = require("ui/widget/widget")
            local function clock() return Widget:new{ covers_fullscreen = true, dimen = Device.screen:getSize() } end
            local shown
            -- It takes the button and says nothing.
            Device.intoScreenSaver = function()
                shown = clock()
                UIManager:show(shown)
                UIManager:forceRePaint()
            end
            reader.start_plugin()
            local ui = open("stories")
            read(2)
            reader.wait(20)
            reader.device(function() Device:intoScreenSaver(2) end)
            reader.wait(1800)
            reader.input() -- a touch on the clock
            assert_eq(ui.readingprofile.recorder:now().sitting_elapsed_s, 80)
            reader.wait(1800)
            reader.input(function() UIManager:close(shown) end)
            reader.wait(15)
            assert_eq(ui.readingprofile.recorder:now().sitting_elapsed_s, 15, "an hour away ends the sitting")
            reader.tap()

            -- KOReader really goes to sleep behind the clock, and comes back to it.
            reader.wait(5)
            reader.device(function() Device:intoScreenSaver(2) end)
            reader.wait(100)
            UIManager:broadcastEvent(Event:new("Suspend"))
            reader.wait(100)
            UIManager:broadcastEvent(Event:new("Resume"))
            reader.pump()
            reader.wait(100)
            UIManager:close(shown) -- by itself: only the drawing of the page tells
            reader.pump()
            reader.wait(7)
            reader.tap()

            -- One opened by a timer: nobody pressed anything, so it is a window. It
            -- covers the page from then on, not from the last touch.
            reader.wait(30)
            shown = clock()
            UIManager:show(shown)
            reader.pump()
            reader.wait(500)
            reader.input(function() UIManager:close(shown) end)
            reader.wait(5)
            reader.tap()

            local rows = reader.stop_plugin()
            Device.intoScreenSaver = nil
            local v = rows.page_view
            assert_eq({ v[3].awake_s, v[3].asleep_s, v[3].covered_s, v[3].sleep_count, v[3].sleep_cause },
                { 35, 3600, 0, 1, "button" })
            assert_eq({ v[4].awake_s, v[4].asleep_s, v[4].covered_s, v[4].sleep_count }, { 12, 300, 0, 1 })
            assert_eq({ v[5].awake_s, v[5].asleep_s, v[5].covered_s, v[5].sleep_count }, { 535, 0, 500, 0 })
            local e = rows.reader_event
            assert_eq({ #pick(e, "kind", "sleep"), #pick(e, "kind", "wake") }, { 2, 2 })
            assert_eq(only(e, "overlay").duration_s, 500, "the lock screen itself is no window")
        end
        -- A lock screen that goes with its book.
        do
            local Widget = require("ui/widget/widget")
            Device.intoScreenSaver = function() UIManager:show(Widget:new{ covers_fullscreen = true }) end
            reader.start_plugin()
            local ui = open("stories")
            book("hidden")
            reader.wait(10)
            reader.device(function() Device:intoScreenSaver(4) end)
            reader.wait(600)
            ui:switchDocument(made.hidden)
            for _ = 1, 5 do reader.run_timers(0.5) end
            for i = #UIManager._window_stack, 1, -1 do
                local widget = UIManager._window_stack[i].widget
                if widget ~= require("apps/reader/readerui").instance then UIManager:close(widget) end
            end
            reader.input()
            read(3, 30)
            local rows = reader.stop_plugin()
            Device.intoScreenSaver = nil
            local v = rows.page_view
            assert_eq({ v[1].left_by, v[1].awake_s, v[1].asleep_s, v[1].wake_cause }, { "sleep", 10, 600, nil })
            assert_eq({ #v, v[2].awake_s, v[2].sleep_count, v[2].covered_s }, { 5, 30, 0, 0 })
            assert_eq(#pick(rows.reader_event, "kind", "sleep"), 1)
        end
        -- An ordinary dialog at the button isn't sleep.
        do
            local ConfirmBox = require("ui/widget/confirmbox")
            local dialog
            Device.intoScreenSaver = function()
                dialog = ConfirmBox:new{ text = "The battery is low." }
                UIManager:show(dialog)
            end
            reader.start_plugin()
            local ui = open("stories")
            reader.wait(10)
            reader.device(function() Device:intoScreenSaver(2) end)
            reader.wait(50)
            reader.input(function() UIManager:close(dialog) end)
            -- Nor is it when a full page of KOReader is open already and nothing comes.
            reader.close()
            Device.intoScreenSaver = function() end
            ui = open("stories")
            reader.input(function() ui.toc:onShowToc() end)
            reader.wait(5)
            reader.device(function() Device:intoScreenSaver(2) end)
            reader.wait(5)
            local rows = reader.stop_plugin()
            Device.intoScreenSaver = nil
            assert_eq(#pick(rows.reader_event, "kind", "sleep"), 0)
            assert_eq({ only(rows.reader_event, "overlay").duration_s, rows.page_view[1].covered_s }, { 50, 50 })
            assert_eq(only(rows.reader_event, "toc").duration_s, 10)
        end
    end,

    ["the clock is set, a night on one page"] = function()
        -- The clock is set while a page is open.
        do
            reader.start_plugin()
            open("poems")
            read(1)
            reader.wait(10)
            reader.wall = reader.wall + 3600
            reader.wait(10)
            reader.tap()
            reader.wall = reader.wall - 3600
            local rows = reader.stop_plugin()
            assert_eq({ rows.page_view[2].total_s, rows.page_view[2].awake_s }, { 20, 20 })
            assert_eq(column(pick(rows.coverage, "kind", "clock_jump"), "value"), { 3600 })
        end
        -- A clock left on the page for a night ends the sitting.
        do
            local Widget = require("ui/widget/widget")
            reader.start_plugin()
            local ui = open("poems")
            local r = ui.readingprofile.recorder
            local function sitting() return r:now().sitting_elapsed_s end
            local function clock()
                local window = Widget:new{ covers_fullscreen = true }
                UIManager:show(window)
                reader.pump()
                return window
            end
            read(2, 30)
            reader.wait(20)
            local window = clock() -- by a timer
            reader.wait(28800)
            reader.input(function() UIManager:close(window) end)
            assert_eq(sitting(), 0)
            reader.wait(15)
            assert_eq(sitting(), 15)
            reader.tap()
            reader.wait(5)
            assert_eq(sitting(), 20, "over the page turn")

            -- It closes by itself, and nobody touches anything.
            window = clock()
            reader.wait(601)
            UIManager:close(window)
            reader.pump()
            reader.wait(4)
            assert_eq(sitting(), 4)
            -- A touch on the clock, long before the page is back.
            window = clock()
            reader.wait(700)
            reader.input()
            reader.wait(50)
            reader.input(function() UIManager:close(window) end)
            reader.wait(3)
            assert_eq(sitting(), 3, "it starts when the page is back")
            -- A long look at a window that is used isn't being away.
            window = clock()
            for _ = 1, 3 do
                reader.wait(400)
                reader.input()
            end
            reader.input(function() UIManager:close(window) end)
            assert_eq(sitting(), 1203)
            -- A night's sleep on the same page after all that.
            UIManager:broadcastEvent(Event:new("Suspend"))
            reader.wait(3600)
            UIManager:broadcastEvent(Event:new("Resume"))
            reader.wait(6)
            assert_eq(sitting(), 6)
            reader.tap()
            reader.wait(4)
            assert_eq(sitting(), 10)
            -- The book is closed under the clock.
            clock()
            reader.wait(700)
            reader.close()
            ui = open("hidden")
            reader.wait(2)
            assert_eq(ui.readingprofile.recorder:now().sitting_elapsed_s, 2)

            local v = reader.stop_plugin().page_view
            assert_eq({ v[3].awake_s, v[3].covered_s, v[3].asleep_s, v[3].sleep_count },
                { 28835, 28800, 0, 0 }, "the row says what happened")
        end
    end,

    ["a reload is one stay in the book"] = function()
        reader.start_plugin()
        local ui = open("nested")
        read(2)
        reader.wait(10)
        ui:reloadDocument()
        for _ = 1, 5 do reader.run_timers(0.5) end
        read(1)
        local rows = reader.stop_plugin()
        assert_eq(column(rows.page_view, "left_by"), { "forward", "forward", "rerender", "forward", "close" })
        assert_eq(rows.page_view[4].entered_by, "rerender")
        assert_eq(#rows.book, 1)
    end,

    ["recording off and on again"] = function()
        reader.start_plugin()
        local ui = open("hindi")
        read(2)
        local plugin = ui.readingprofile
        plugin:switch(false)
        read(3)
        plugin:switch(true)
        reader.pump()
        read(1)
        local rows = reader.stop_plugin()
        assert_eq(column(rows.page_view, "page"), { 1, 2, 3, 6, 7 })
        assert_eq(kinds(rows.coverage), "app_start plugin_off plugin_on app_stop")
        assert_eq(#pick(rows.reader_event, "kind", "night_mode"), 2)
    end,

    ["the menu and the export"] = function()
        reader.start_plugin()
        local ui = open("arabic")
        read(3)
        local items = {}
        ui.readingprofile:addToMainMenu(items)
        local menu = items.readingprofile.sub_item_table[6].sub_item_table_func()
        assert_eq(menu[1].checked_func(), true)
        G_reader_settings:saveSetting("home_dir", DIR)
        local shown
        local real_show = UIManager.show
        UIManager.show = function(self, widget, ...) shown = widget return real_show(self, widget, ...) end
        for i, name in ipairs({ "Copy for backup", "Copy to share, without titles" }) do
            for _, item in ipairs(menu) do if item.text == name then item.callback() end end
            local path = shown.text:gsub("\226\129[\166-\169]", ""):match("(/[^\n]*%.jsonl)")
            assert_eq(path ~= nil, true, "the message says where: " .. shown.text)
            local count = 0
            local header
            for line in io.lines(path) do
                local row = assert(require("readingprofile_jsonl").decode(line))
                header = header or row
                if row.type == "page_view" then count = count + 1 end
            end
            assert_eq({ header.type, header.share_safe, count }, { "header", i == 2, 3 })
            os.remove(path)
        end
        UIManager.show = nil
        UIManager.show = real_show
        G_reader_settings:delSetting("home_dir")
        reader.stop_plugin()
    end,
}
