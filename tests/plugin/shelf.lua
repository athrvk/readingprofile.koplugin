-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The whole way with a whole shelf: twelve books that differ in everything the plugin
cares about, in one history. Each is read on three days, twelve days apart. SHELF says
per book what must be true. Then the page over all of them, both exports, and deleting
one after the other.
]]
local DataStorage = require("datastorage")
local Event = require("ui/event")
local SQ3 = require("lua-ljsqlite3/init")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local ffi_util = require("ffi/util")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()
local KEPT = DIR .. "/shelf.sqlite3"
local ROUNDS, TURNS = 3, 12

--[[
    title, author   as the history has them; a file without a title gives its name
    lang            the language of the text, whatever the file says; nil: it says none,
                    and Latin letters don't tell
    chapters        in its list
    line            what the line is about: the chapter, the book if it has none
    columns         2: read with two pages side by side
    in_bar          no margin that we know of: the line is offered for KOReader's bar
    opens           the line at the third opening. It needs twenty pages read, a speed
                    for the language (10,000 words on two days)
    secret          only this book says it: in its text or its chapter list
    back            the title where its story is over: what follows isn't left to read
]]
local SHELF = {
    { "novel", title = "The Estuary", author = "Bo Beispiel", lang = "en", chapters = 10, line = "chapter",
        opens = true, secret = "A Letter from the North", back = "Notes" },
    { "stories", title = "Nine Small Harbours", author = "Several Hands", lang = "en", chapters = 9,
        line = "chapter", opens = true, columns = 2 },
    { "textbook", title = "Statics for Beginners", author = "C. Muster", lang = "en", chapters = 4,
        line = "chapter", opens = true, secret = "2 Arches",
        -- The page of rights, then the preface.
        before = { [2] = "^$", [3] = "left in this part$", [4] = "left in this part$", [5] = "^Last page of this part$" } },
    { "poems", title = "Tide Tables", author = "Dee Przykład", lang = "en", chapters = 24, line = "chapter",
        opens = false, is_brief = true }, -- pages of a few words are no reading time to go by
    { "nested", title = "A History of Ropes", author = "Ada Example", lang = "en", chapters = 48,
        line = "chapter", opens = true, secret = "Part 2" },
    { "long_title", title = books.LONG_TITLE, author = ("Ada Example, "):rep(12) .. "and others", lang = "en",
        chapters = 4, line = "chapter", opens = true, secret = "Nobody Is Told" },
    { "no_title", title = "no_title", chapters = 3, line = "chapter", opens = false },
    { "no_toc", title = "One Long Row", author = "Ada  Example", lang = "en", chapters = 0, line = "book",
        opens = false },
    { "hindi", title = "Kagaz ki Naav", author = "Ada Example", lang = "hi", chapters = 1, line = "chapter",
        opens = true },
    { "mixed", title = "नाव और The Boat", author = "Ada Example", lang = "hi", chapters = 3, line = "chapter",
        opens = true, secret = "भाग 2" },
    { "arabic", title = "قارب من ورق", author = "آدا مثال", lang = "ar", chapters = 3, line = "chapter",
        opens = false, secret = "المدينة" },
    { "pdf", title = "pdf", chapters = 0, line = "book", in_bar = true, opens = false },
}

local function top(name)
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == name then return widget end
    end
end

local function plainly(text)
    return (text:gsub("\u{00A0}", " "):gsub("\u{200E}", ""):gsub("\u{200F}", ""):gsub("\226\129[\166-\169]", ""))
end

local function settle()
    for _ = 1, 3 do reader.run_timers(1) end
end

-- Says yes as often as it is asked. Returns the first question.
local function answer_if_asked()
    local first
    for _ = 1, 3 do
        local box = UIManager:getTopmostVisibleWidget()
        if not box.ok_callback then break end
        first = first or box.text
        reader.input(function()
            box.ok_callback()
            UIManager:close(box)
        end)
    end
    return first
end

-- One opening and twelve turns, by somebody who reads as many words a minute in every
-- book. What was seen goes into `seen`.
local function read(b, round, seen)
    local band_words
    local screen = require("readingprofile_screen")
    local real_band = screen.band
    screen.band = function(spec, ...)
        band_words = plainly(spec.big .. "\n" .. spec.say)
        return real_band(spec, ...)
    end
    G_reader_settings:saveSetting("copt_visible_pages", b.columns or 1)
    local ui = reader.open_new(books.path(DIR, b[1]))
    reader.run_timers(2.5)
    reader.run_timers(0.1)
    screen.band = real_band
    seen.opening, seen.opened_at = band_words, ui:getCurrentPage()
    seen.is_shown = top("readingprofile_opening") ~= nil
    if seen.is_shown then UIManager:close(top("readingprofile_opening")) end
    seen.question = answer_if_asked() or seen.question
    local recorder = ui.readingprofile.recorder
    seen.lines, seen.pages = {}, ui.document:getPageCount()
    for _ = 1, math.min(TURNS, seen.pages - 1) do
        reader.wait(5 + (recorder.pv.view.row.words or 0) / 4)
        reader.swipe("west")
        settle()
        seen.question = answer_if_asked() or seen.question
        local display = recorder.listener
        local at = display.page_line and display.page_line.drawn
        seen.lines[#seen.lines + 1] = { text = display.text and plainly(display.text), at = at and at:copy(),
            page = ui:getCurrentPage(), bar = plainly(ui.view.footer.footer_text.text),
            margin = ui.rolling and ui.document:getPageMargins().bottom }
    end
    seen.columns = ui.rolling and ui.document:getVisiblePageCount() or false
    seen.screens_left = require("readingprofile_profile").live(ui, 1).screens_left
    seen.last_page, seen.end_page = ui:getCurrentPage(), seen.pages
    for _, item in ipairs(ui.toc.toc or {}) do
        if item.title == b.back then seen.end_page = item.page - 1 end
    end
    reader.close()
    G_reader_settings:delSetting("copt_visible_pages")
    if b.in_bar then G_reader_settings:readSetting("readingprofile").line = nil end
end

local function put(from, to)
    for _, side in ipairs({ "", "-wal", "-shm", "-journal" }) do os.remove(to .. side) end
    assert_eq(ffi_util.copyFile(from, to), nil)
end

-- The history all tests here begin with: [name] = { [round] = what was seen }, rows.
local seen, rows
local function shelf()
    if rows then
        put(KEPT, reader.db_path)
        reader.start_plugin(true)
        return seen, rows
    end
    G_reader_settings:saveSetting("kopt_page_scroll", 0)
    reader.start_plugin()
    G_reader_settings:saveSetting("readingprofile", { line_hint = true, installed = true, opening = true })
    seen = {}
    for round = 1, ROUNDS do
        for _, b in ipairs(SHELF) do
            seen[b[1]] = seen[b[1]] or {}
            seen[b[1]][round] = {}
            read(b, round, seen[b[1]][round])
            reader.wait(86400)
        end
    end
    rows = reader.stop_plugin()
    put(reader.db_path, KEPT)
    reader.start_plugin(true)
    return seen, rows
end

local function all_bytes(path)
    local file = io.open(path, "rb")
    local bytes = file and file:read("*a") or ""
    if file then file:close() end
    return bytes
end

-- Every text in an export, and the objects by type.
local function exported(share_safe)
    local jsonl = require("readingprofile_jsonl")
    local path = DIR .. "/shelf.jsonl"
    assert_eq((reader.recorder.export(path, share_safe)), true)
    local texts, by_type = {}, {}
    local function walk(value)
        if type(value) == "table" then
            for key, inside in pairs(value) do
                if type(key) == "string" then texts[#texts + 1] = key end
                walk(inside)
            end
        elseif type(value) == "string" then
            texts[#texts + 1] = value
        end
    end
    for line in io.lines(path) do
        local object = assert(jsonl.decode(line))
        walk(object)
        by_type[object.type] = by_type[object.type] or {}
        table.insert(by_type[object.type], object)
    end
    os.remove(path)
    return table.concat(texts, "\n"), by_type
end

return {
    ["every book is recorded, and has its lines"] = function()
        local all, history = shelf()
        reader.stop_plugin()
        assert_eq(#history.book, #SHELF, "no two are taken for one")
        local contents, views = {}, {}
        for _, row in ipairs(history.toc_snapshot) do contents[row.book_id] = #row.items_json end
        for _, view in ipairs(history.page_view) do
            views[view.book_id] = views[view.book_id] or {}
            table.insert(views[view.book_id], view)
        end
        for id, b in ipairs(SHELF) do
            local name, book = b[1], history.book[id]
            assert_eq({ book.title, book.authors, book.text_language }, { b.title, b.author, b.lang }, name)
            assert_eq(contents[id] or 0, b.chapters, name .. ": chapters")
            local count, words = 0, 0
            for round = 1, ROUNDS do count = count + #all[name][round].lines + 1 end
            assert_eq(#views[id], count, name .. ": a row for every page")
            for i, view in ipairs(views[id]) do
                assert_eq(view.counted, 1, name .. ": counted " .. i)
                words = words + view.words
            end
            assert_eq(words > 1000, true, name .. ": words")

            for round = 1, ROUNDS do
                local lines = all[name][round].lines
                for i, line in ipairs(lines) do
                    local what = ("%s, day %d, turn %d: %s"):format(name, round, i, tostring(line.text))
                    assert_eq(line.page, i + 1, what)
                    if b.in_bar then
                        -- Asked for on the first day; on the others the place is the page again.
                        local is_there = line.text ~= nil and line.bar:find(line.text, 1, true) ~= nil
                        assert_eq({ line.at, is_there }, { nil, round == 1 and line.page < all[name][round].pages }, what)
                    elseif line.text then
                        -- The box of the letters may reach a little further than their ink.
                        local under, right = Screen:getHeight() - line.margin, Screen:getWidth()
                        assert_eq({ line.at.y > under - line.at.h / 2, line.at.y + line.at.h / 2 < Screen:getHeight(),
                            line.at.x > 0, line.at.x + line.at.w < right }, { true, true, true, true }, what)
                    end
                    if round == (b.in_bar and 1 or ROUNDS) and line.page < all[name][round].pages then
                        local before = b.before and b.before[line.page]
                        assert_eq(before ~= nil and (line.text or ""):find(before) ~= nil
                            or before == nil and line.text:find("left in " .. b.line, 1, true) ~= nil
                            or before == nil and b.line == "chapter" and line.text == "Last page of the chapter", true, what)
                    end
                end
            end
            assert_eq(all[name][1].question, b.in_bar and "This kind of book has no margin for your chapter time. "
                .. "Show it in the status bar?" or nil, name)
            assert_eq({ all[name][2].question, all[name][3].question }, {}, name .. ": once")

            local last = all[name][ROUNDS]
            assert_eq(last.end_page < last.pages, b.back ~= nil, name .. ": what is behind the story")
            assert_eq({ last.columns, last.screens_left }, { not b.in_bar and (b.columns or 1), last.end_page - last.last_page + 1 },
                name .. ": turns to the end")
            -- Of the others the end isn't known, but where there is a line on the page the chapter's is. The poems are over too soon.
            assert_eq({ last.is_shown, last.opened_at }, { b.opens or not b.in_bar and not b.is_brief, 1 }, name .. ": opening line")
            if last.is_shown and not b.opens then
                assert_eq(last.opening:gsub("\u{00A0}", " "):find("^You’ll [%a%s]+ around %d") ~= nil, true, name .. ": " .. last.opening)
            end
            if b.opens then
                assert_eq(last.opening:find("^Done around %d+ %a+\n") ~= nil or last.opening:find("^Back after 12 days\n")
                    ~= nil or last.opening:find("^You could finish t") ~= nil, true, name .. ": " .. last.opening)
            end
        end
    end,

    ["the page and its lists take every title"] = function()
        shelf()
        local ui = reader.open(books.path(DIR, "long_title"))
        if top("readingprofile_opening") then UIManager:close(top("readingprofile_opening")) end
        ui:handleEvent(Event:new("ShowReadingProfile"))
        reader.pump()
        for _ = 1, 20 do
            if top("readingprofile_page") and #top("readingprofile_page").data.screens > 0 then break end
            reader.run_timers(1.5)
        end
        local window = top("readingprofile_page")
        assert_eq(window.data.snap.totals.books, #SHELF)
        for at = 2, #window.data.screens do
            reader.swipe("west")
            assert_eq({ window:view().at, top("readingprofile_page") == window }, { at, true })
        end
        local details = require("readingprofile_details")
        window:push(details.books(window.data))
        reader.pump()
        local listed = {}
        for _, row in ipairs(window:view().spec.rows) do listed[plainly(row[1])] = true end
        for id, b in ipairs(SHELF) do
            assert_eq(listed[b.title], true, b[1])
            window:push(details.book(window.data, id))
            reader.pump()
            assert_eq(top("readingprofile_page") == window, true, b[1])
            window:onGoBack()
        end
        reader.stop_plugin()
    end,

    ["the copy to share says nothing about any book, the full one everything"] = function()
        shelf()
        local full, everything = exported(false)
        local safe, shared = exported(true)
        assert_eq({ #everything.book, #shared.book }, { #SHELF, #SHELF })
        assert_eq(#shared.page_view, #everything.page_view)
        for id, b in ipairs(SHELF) do
            assert_eq(everything.book[id].title, b.title, b[1])
            for _, private in ipairs({ b.author and b.title or false, b.author or false, b.secret or false,
                everything.book[id].md5 }) do
                if private then
                    assert_eq(full:find(private, 1, true) ~= nil, true, b[1] .. ": there to be found")
                    assert_eq(safe:find(private, 1, true), nil, b[1])
                end
            end
        end
        for _, text in ipairs({ full, safe }) do assert_eq(text:find(DIR, 1, true), nil, "no folder") end
        reader.stop_plugin()
    end,

    ["a full copy brought back after deleting everything: the profile says what it said"] = function()
        shelf()
        local recorder, copy = reader.recorder, DIR .. "/shelf-copy.jsonl"
        local function profile()
            for _ = 1, 200 do
                local answer, why = recorder.profile()
                if answer then return answer end
                assert_eq(why, "busy")
                reader.run_timers(0.2)
            end
        end
        local before = profile()
        assert_eq((recorder.export(copy, false)), true)
        assert_eq(recorder.forget(nil), true)
        assert_eq(profile().snap.totals.pages, 0)

        assert_eq(recorder.pause(), true)
        assert_eq(recorder.profile(), nil, "the file is let go of")
        local job = assert(require("readingprofile_import").open(copy, reader.db_path, SQ3,
            { states = recorder.LEARNED }))
        while assert(job:step(5)) ~= "ready" do end -- luacheck: ignore
        assert_eq({ job.plan.is_unsure, job.plan.found.book }, { false, #SHELF })
        job:write()
        while assert(job:step(5)) ~= "done" do end -- luacheck: ignore
        recorder.resume(true)
        os.remove(copy)
        local after = profile()
        assert_eq(after.snap.totals, before.snap.totals)
        assert_eq(after.speeds, before.speeds)
        -- Reading goes on behind it, in a book it knows.
        local ui = reader.open(books.path(DIR, "novel"))
        assert_eq(ui.readingprofile.recorder.book_id, 1)
        reader.wait(30)
        reader.swipe("west")
        reader.close()
        assert_eq(profile().snap.totals.pages >= before.snap.totals.pages, true)
        reader.stop_plugin()
    end,

    ["deleting one after the other: nothing of it is left, and the others are as they were"] = function()
        local _, history = shelf()
        local expected = {}
        for name, list in pairs(history) do
            if list[1] and (list[1].book_id or name == "book") then expected[name] = list end
        end
        assert_eq({ expected.page_view ~= nil, expected.toc_snapshot ~= nil, expected.prediction ~= nil }, { true, true, true })
        for id, b in ipairs(SHELF) do
            local needles = { b.author and b.title, b.secret or nil }
            for _, needle in pairs(needles) do
                assert_eq(all_bytes(reader.db_path):find(needle, 1, true) ~= nil, true, b[1] .. ": there to be found")
            end
            assert_eq({ reader.recorder.forget(id) }, { true }, b[1])
            for _, needle in pairs(needles) do
                for _, side in ipairs({ "", "-wal", "-journal" }) do
                    assert_eq(all_bytes(reader.db_path .. side):find(needle, 1, true), nil, b[1] .. side)
                end
            end
            local conn = SQ3.open(reader.db_path, "ro")
            for name, list in pairs(expected) do
                local ids = {}
                for _, row in ipairs(list) do
                    if (row.book_id or row.id) > id then ids[#ids + 1] = row.id end
                end
                local column = name == "book" and "id" or "book_id"
                local found = conn:exec("SELECT id FROM " .. name .. " WHERE " .. column .. " IS NOT NULL ORDER BY id")
                local left = {}
                for i, row_id in ipairs(found and found[1] or {}) do left[i] = tonumber(row_id) end
                assert_eq(left, ids, b[1] .. " gone: " .. name)
            end
            conn:close()
        end
        reader.stop_plugin()
    end,
}
