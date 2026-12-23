-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The replay tool: what it asks, how it scores, and that nothing leaks.

The histories here are tiny and made by hand, so every number can be worked
out on paper: pages of 100 units, 30 seconds each, which is 0.3 s a unit.

Reading a .sqlite3 file needs KOReader's own LuaJIT. Those tests exist only
there. Run this file by its path:

    cd "$KOREADER_DIR" && KO_HOME=$(mktemp -d) ./luajit /path/tests/test_plugin.lua /path/tests/logic/replay.lua
]]

local constants = require("readingprofile_constants")
local jsonl = require("readingprofile_jsonl")
local schema = require("readingprofile_schema")
local replay = require("tools.replay")
local simreader = require("tools.simreader")

local T0 = 1700000000
local PAGE_UNITS, PAGE_S = 100, 30
local PACE = PAGE_S / PAGE_UNITS
local FIXTURES = TEST_ROOT .. "/tests/fixtures/readers/"

-- Histories by hand --------------------------------------------------------------------

--[[
options = { pages, items, ignored, total }; `steps` is a list of
    { page (from 0), s = seconds, by = entered_by, away = seconds before it, more columns }
A step without `by` is a forward turn. left_by follows from the next step.
]]
local function history(steps, options)
    options = options or {}
    local pages = options.pages or 10
    local total = options.total or pages * PAGE_UNITS
    local tables = {
        book = { { id = 1, md5 = "x", total_words = total } },
        toc_snapshot = { { id = 1, book_id = 1, ts = T0, ignored_levels = options.ignored or {},
            items_json = options.items or { { depth = 1, words = 400 }, { depth = 1, words = total - 500 } } } },
        page_view = {}, book_event = {}, coverage = {}, prediction = {}, layout = {},
    }
    local now = T0
    for i, step in ipairs(steps) do
        now = now + (step.away or 0)
        local seconds = step.s or PAGE_S
        local units = step.units or PAGE_UNITS
        local start = step.start or step[1] * PAGE_UNITS
        local following = steps[i + 1]
        local row = { id = i, book_id = 1, layout_id = 1, start_ts = now, utc_offset_min = 0, page = step[1] + 1,
            page_count = step.page_count or pages, word_offset = start, total_s = seconds, awake_s = seconds,
            asleep_s = 0, covered_s = 0, sleep_count = 0, touched = 1, layout_changed = 0, counted = 1,
            words = units, cjk_chars = 0, entered_by = step.by or (i == 1 and "open" or "forward"),
            left_by = following and (following.by or "forward") or "close" }
        for name, value in pairs(step.row or {}) do row[name] = value end
        for _, name in ipairs(step.without or {}) do row[name] = nil end
        tables.page_view[i] = row
        now = now + seconds
        if step.finish then
            tables.book_event[1] = { id = 1, book_id = 1, ts = now, kind = "end_reached" }
        end
    end
    return { header = { format = 1, schema = schema.version, share_safe = false }, tables = tables }
end

-- Every page from `first` to `last` in 30 seconds, and the end of the book.
local function plain(pages, options)
    local steps = {}
    for page = 0, pages - 1 do steps[#steps + 1] = { page, finish = page == pages - 1 } end
    options = options or {}
    options.pages = pages
    return history(steps, options)
end

-- One history after another, each with one book: ids and times go on, after `away` seconds.
local function one_after_another(list, languages, away)
    local all
    for n, data in ipairs(list) do
        data.tables.book[1].id, data.tables.book[1].md5 = n, "x" .. n
        for column, value in pairs(languages[n]) do data.tables.book[1][column] = value end
        if not all then
            all = data
        else
            local views = all.tables.page_view
            local last = views[#views]
            local shift, id = last.start_ts + last.total_s + (away or 0) - T0, last.id
            for name, rows in pairs(data.tables) do
                for _, row in ipairs(rows) do
                    if name ~= "book" then row.book_id, row.id = n, row.id + id end
                    if row.ts then row.ts = row.ts + shift end
                    if row.start_ts then row.start_ts = row.start_ts + shift end
                    table.insert(all.tables[name], row)
                end
            end
        end
    end
    return all
end

local function plain_at(seconds)
    local steps = {}
    for page = 0, 9 do steps[#steps + 1] = { page, s = seconds, finish = page == 9 } end
    return history(steps)
end

-- Models by hand -----------------------------------------------------------------------

-- Always the same pace. `range(words)` gives low and high.
local function fixed(pace, range)
    local module = { NAME = "fixed", VERSION = "fixed-1" }
    function module.new()
        return { update = function() end, predict = function(_, _, words)
            local low, high
            if range then low, high = range(words) end
            return { mid_s = words * pace, low_s = low, high_s = high }
        end }
    end
    return module
end

local function run(data, models, more)
    local options = more or {}
    options.trace = true
    options.models = {}
    for name, module in pairs(models or {}) do
        options.models[#options.models + 1] = { name = name, module = module }
    end
    table.sort(options.models, function(a, b) return a.name < b.name end)
    return replay.run(data, options)
end

local function question(report, name)
    for _, q in ipairs(report.questions) do
        if q.question == name then return q end
    end
    error("no question " .. name)
end

local function score(report, name, model)
    for _, m in ipairs(question(report, name).models) do
        if m.model == model then return m end
    end
    error("no model " .. model)
end

-- The prediction for a target, made when page view `id` began.
local function asked(report, id, name)
    for _, p in ipairs(report.predictions) do
        if p.page_view_id == id and p.question == name then return p end
    end
end

local function chapter(report, id)
    return assert(asked(report, id, "chapter"), "no chapter question at view " .. id)
end

-- Files ----------------------------------------------------------------------------------

local function with_file(text, fn, ending)
    local path = os.tmpname()
    if ending then
        os.remove(path)
        path = path .. ending
    end
    local file = assert(io.open(path, "wb"))
    file:write(text)
    file:close()
    local ok, err = pcall(fn, path)
    os.remove(path)
    if not ok then error(err, 0) end
end

local function lines_of(data)
    local header = { type = "header" }
    for k, v in pairs(data.header) do header[k] = v end
    local lines = { assert(jsonl.encode(header)) }
    for _, name in ipairs(schema.export_order) do
        for _, row in ipairs(data.tables[name] or {}) do
            local copy = { type = name }
            for k, v in pairs(row) do copy[k] = v end
            lines[#lines + 1] = assert(jsonl.encode(copy))
        end
    end
    return table.concat(lines, "\n") .. "\n"
end

-- Runs the command and returns what it printed, or nil and the error.
local function command(...)
    local out = {}
    local ok, err = replay.main({ ... }, function(text) out[#out + 1] = text end)
    if not ok then return nil, err end
    return table.concat(out, "\n")
end

local function made_up(reader, books, days, seed)
    local text = table.concat(assert(simreader.lines({ reader = reader, books = books, days = days,
        seed = seed or 1 })), "\n") .. "\n"
    local data
    with_file(text, function(path) data = assert(replay.load(path)) end)
    return data
end

local function copy(value)
    if type(value) ~= "table" or value == jsonl.null then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copy(v) end
    return out
end

-- Runs fn with a new folder that holds these files: name = text.
local function with_folder(files, fn)
    local dir = os.tmpname()
    os.remove(dir)
    assert(os.execute("mkdir '" .. dir .. "'"))
    for name, text in pairs(files) do
        local file = assert(io.open(dir .. "/" .. name, "wb"))
        file:write(text)
        file:close()
    end
    local ok, err = pcall(fn, dir)
    os.execute("rm -r '" .. dir .. "'")
    if not ok then error(err, 0) end
end

local spec = {
    ["a right predictor scores 0, a wrong one by the right amount, none counts as none"] = function()
        -- A perfect predictor scores 0.
        -- Scores by hand: chapters at 100, 500 and the end, 1000. Units left at each page:
        -- 100, 400, 300, 200, 100, 500, 400, 300, 200, 100; each unit takes 0.3 s.
        do
            local s = score(run(plain(10), { perfect = fixed(PACE) }), "chapter", "perfect")
            assert_eq(s.scored, 10)
            assert_near(s.median_error_s, 0, 1e-9)
            assert_near(s.bias_s, 0, 1e-9)
            assert_eq(s.within_5_min, 1)
        end
        -- A wrong predictor scores worse, by the right amount.
        do
            local report = run(plain(10), { double = fixed(2 * PACE), far = fixed(3.3) })
            -- Errors 30 120 90 60 30 150 120 90 60 30: the middle two are 60 and 90.
            assert_near(score(report, "chapter", "double").median_error_s, 75, 1e-9)
            assert_near(score(report, "chapter", "double").bias_s, 75, 1e-9)
            -- Errors of 3 s a unit: exactly 300 s for 100 units, 3 times of 10.
            assert_near(score(report, "chapter", "far").within_5_min, 0.3, 1e-9)
        end
        -- No estimate is counted and never flatters.
        do
            -- Answers only the easy ones. 7 of 10 are missing, so the median error is endless.
            local shy = { new = function()
                return { update = function() end, predict = function(_, _, words)
                    return { mid_s = words <= 100 and words * PACE or 0 }
                end }
            end }
            local s = score(run(plain(10), { shy = shy }), "chapter", "shy")
            assert_eq(s.scored, 10)
            assert_eq(s.no_estimate, 7)
            assert_eq(s.median_error_s, math.huge)
            assert_near(s.within_5_min, 0.3, 1e-9)
            assert_eq(s.median_endless, true)
            local perfect = score(run(plain(10), { perfect = fixed(PACE) }), "chapter", "perfect")
            assert_eq(perfect.median_endless, nil)
            -- JSON has no infinity: the flag keeps it apart from "nothing scored".
            assert_eq(jsonl.decode(jsonl.encode(s)).median_endless, true)
        end
    end,
    ["the range: share inside, and its width"] = function()
        -- 0 to 100 s holds the outcomes of 100, 200 and 300 units: 7 of 10.
        local report = run(plain(10), { ranged = fixed(PACE / 10, function() return 0, 100 end) })
        local s = score(report, "chapter", "ranged")
        assert_near(s.in_range, 0.7, 1e-9)
        assert_near(s.range_width_s, 100, 1e-9)
        assert_eq(score(report, "chapter", "baseline").in_range, nil)
    end,

    -- What is asked ----------------------------------------------------------------------

    ["what is left of a chapter: front matter, levels, lists that change or are missing"] = function()
        -- Words and pages to the end of the chapter, front matter included.
        do
            local report = run(plain(10))
            local words, pages = {}, {}
            for i = 1, 10 do words[i], pages[i] = chapter(report, i).words, chapter(report, i).pages end
            assert_eq(words, { 100, 400, 300, 200, 100, 500, 400, 300, 200, 100 })
            assert_eq(pages, { 1, 4, 3, 2, 1, 5, 4, 3, 2, 1 })
        end
        -- Nested chapters: each level ends one, ignored levels don't.
        do
            local items = { { depth = 1, words = 0 }, { depth = 2, words = 300 }, { depth = 2, words = 300 },
                { depth = 1, words = 400 } }
            assert_eq(chapter(run(plain(10, { items = items })), 1).words, 300)
            assert_eq(chapter(run(plain(10, { items = items, ignored = { 2 } })), 1).words, 600)
        end
        -- A chapter list counts from its own moment on.
        do
            local data = plain(10)
            local later = copy(data.tables.toc_snapshot[1])
            later.id, later.ts = 2, T0 + 60
            later.items_json = { { depth = 1, words = 700 }, { depth = 1, words = 300 } }
            data.tables.toc_snapshot[2] = later
            local report = run(data)
            assert_eq(chapter(report, 2).words, 400)
            assert_eq(chapter(report, 3).words, 500)
        end
        -- No total, no list, an empty list.
        do
            local data = plain(10)
            data.tables.book[1].total_words = nil
            assert_eq(question(run(data), "chapter").not_asked, { not_counted = 10 })
            data = plain(10)
            data.tables.toc_snapshot = {}
            assert_eq(question(run(data), "chapter").not_asked, { no_chapter_list = 10 })
            assert_eq(chapter(run(plain(10, { items = {} })), 1).words, 1000)
        end
        -- Missing counts: only what is certain is asked.
        do
            -- The first length is unknown: nothing before the second chapter can be placed.
            local items = { { depth = 1 }, { depth = 1, words = 300 }, { depth = 1, words = 300 } }
            local report = run(plain(10, { items = items }))
            assert_eq(asked(report, 1, "chapter"), nil)
            assert_eq(chapter(report, 5).words, 300)
            assert_eq(question(report, "chapter").not_asked.not_counted, 4)

            local data = plain(10)
            data.tables.page_view[3].word_offset = nil
            data.tables.page_view[4].words, data.tables.page_view[4].cjk_chars = nil, nil
            data.tables.page_view[4].counted = 0
            report = run(data)
            assert_eq(question(report, "chapter").not_asked, { no_place = 1, not_counted = 1 })
            assert_eq(question(report, "chapter").asked, 8)
        end
    end,
    ["fixed horizons: past pace, whole units, and the moment inside a page"] = function()
        local report = run(plain(60), { perfect = fixed(PACE) })
        -- Nothing read yet: 240 a minute, so 5 minutes are 1200 units, which take 360 s.
        assert_eq(asked(report, 1, "5 min").words, 1200)
        assert_near(asked(report, 1, "5 min").actual_s, 360, 1e-6)
        -- One page read: (1000 x 0.25 + 30) / 1100 s a unit, 1178.57 units. They end inside a page.
        assert_eq(asked(report, 2, "5 min").words, 1179)
        assert_near(asked(report, 2, "5 min").actual_s, 353.7, 1e-6)
        assert_eq(asked(report, 1, "15 min").words, 3600)
        for _, name in ipairs({ "5 min", "15 min" }) do
            assert_near(score(report, name, "perfect").median_error_s, 0, 1e-6, name)
        end
        -- 60 minutes are 14400 units; the book has 6000.
        assert_eq(question(report, "60 min").asked, 0)
        assert_eq(question(report, "60 min").not_asked.book_ends, 60)
    end,

    -- What counts as reached ---------------------------------------------------------------

    ["what isn't reading to the end"] = function()
        -- Tapping through the rest of a chapter is skipping, not reading.
        do
            local report = run(history({ { 1 }, { 2, s = 1 }, { 3, s = 1 }, { 4, s = 1 }, { 5 }, { 6 } }))
            assert_eq(chapter(report, 1).actual_s, nil)
            assert_eq(chapter(report, 1).unscored, "skipped")
            -- One flipped page is enough, and so is the last page of the book.
            assert_eq(chapter(run(history({ { 3 }, { 4, s = 2 }, { 5 } })), 1).unscored, "skipped")
            assert_eq(chapter(run(history({ { 8 }, { 9, s = 1, finish = true } })), 1).unscored, "skipped")
        end
        -- Flipping past: letters go by faster than words.
        do
            -- 100 units in 4 s: 1500 a minute. Too fast for words, not for characters.
            local function unscored(row)
                return chapter(run(history({ { 3, s = 4, row = row }, { 4 }, { 5 } })), 1).unscored
            end
            assert_eq(unscored({}), "flipped")
            assert_eq(unscored({ words = 0, cjk_chars = 100 }), nil)
            -- Uncounted passes for a page of 250 words, which takes 16.7 s.
            local function uncounted(seconds)
                return asked(run(history({ { 0, s = seconds, row = { counted = 0 }, without = { "words", "cjk_chars" } } },
                    { pages = 60 })), 1, "5 min").unscored
            end
            assert_eq(uncounted(16), "flipped")
            assert_eq(uncounted(17), "sitting_ended")
        end
        -- Jumping there and back waits, jumping away for good is not scored.
        do
            local report = run(history({ { 2 }, { 8, by = "jump", s = 20 }, { 2, by = "jump" }, { 3 }, { 4 }, { 5 } }))
            assert_eq(chapter(report, 1).actual_s, 140)
            report = run(history({ { 2 }, { 7, by = "jump" }, { 8 }, { 9 } }))
            assert_eq(chapter(report, 1).unscored, "skipped")
            -- Skipping a part of the chapter, then reading to its end.
            report = run(history({ { 1 }, { 4, by = "jump" }, { 5 }, { 6 } }))
            assert_eq(chapter(report, 1).unscored, "skipped")
            assert_eq(chapter(report, 2).actual_s, 30)
            -- From the last page to the next chapter: it is there, whatever comes after.
            report = run(history({ { 4 }, { 5, by = "jump", s = 20 }, { 4, by = "jump" }, { 5 }, { 6 } }))
            assert_eq(chapter(report, 1).actual_s, 30)
        end
        -- A glance at the next chapter and one look back: the first arrival counts.
        do
            local report = run(history({ { 3 }, { 4 }, { 5, s = 2 }, { 4, s = 10, by = "back" }, { 5 }, { 6 } }))
            assert_eq(chapter(report, 1).actual_s, 60)
        end
        -- A few words on a page can be read in a moment.
        do
            local report = run(history({ { 3 }, { 4, units = 90 }, { 4, start = 490, units = 10, s = 0.5 }, { 5 } }))
            assert_eq(chapter(report, 1).actual_s, 60.5)
        end
    end,
    ["the end of the book needs KOReader's word for it"] = function()
        assert_eq(chapter(run(plain(10)), 10).actual_s, 30)
        local data = plain(10)
        data.tables.book_event = {}
        assert_eq(chapter(run(data), 10).unscored, "sitting_ended")
    end,
    ["what comes in between"] = function()
        -- Another book in between is part of the time.
        do
            local data = history({ { 3 }, { 4 }, { 5, away = 100 } })
            table.insert(data.tables.page_view, { id = 9, book_id = 2, start_ts = T0 + 60, total_s = 100, awake_s = 100,
                entered_by = "open", left_by = "close", counted = 1, words = 100, cjk_chars = 0 })
            data.tables.page_view[3].id = 10
            assert_eq(chapter(run(data), 1).actual_s, 160)
        end
        -- A new font in the middle of a chapter.
        do
            -- Pages of 100 become pages of 150 at unit 200; the chapter ends at 500.
            local report = run(history({ { 1 }, { 2, s = 5, row = { layout_changed = 1 } },
                { 1, start = 200, units = 150, s = 45, by = "rerender", page_count = 7 },
                { 2, start = 350, units = 150, s = 45, page_count = 7 },
                { 3, start = 500, units = 150, s = 45, page_count = 7 } }))
            assert_eq(chapter(report, 1).words, 400)
            assert_eq(chapter(report, 1).actual_s, 125)
            assert_eq(chapter(report, 3).words, 300)
            assert_eq(chapter(report, 3).pages, 2)
            assert_eq(chapter(report, 3).actual_s, 90)
        end
        -- A long sleep on a page ends the sitting.
        do
            local report = run(history({ { 3 }, { 4, s = 30, row = { total_s = 1030, asleep_s = 1000,
                longest_sleep_s = 1000, sleep_count = 1 } }, { 5, away = 1000 } }))
            assert_eq(chapter(report, 1).unscored, "sitting_ended")
            assert_eq(chapter(report, 2).unscored, "sitting_ended")
        end
        -- Only the same sitting counts, by the limit of the definition.
        do
            for away, scored in pairs({ [600] = true, [601] = false }) do
                local report = run(history({ { 1 }, { 2 }, { 3, away = away }, { 4 }, { 5 } }))
                local p = chapter(report, 1)
                assert_eq(p.actual_s, scored and 120 + away or nil)
                assert_eq(p.unscored, not scored and "sitting_ended" or nil)
                assert_eq(chapter(report, 3).actual_s, 60)
            end
        end
        -- A changed clock makes no outcome.
        do
            local data = history({ { 3 }, { 4 }, { 5 }, { 6 } })
            data.tables.coverage = { { id = 1, ts = T0 + 45, kind = "clock_jump", value = 200 } }
            assert_eq(chapter(run(data), 1).unscored, "clock")
            -- Set back: rows sort by time, the ids tell.
            data = history({ { 3 }, { 4 }, { 5 }, { 6 } })
            data.tables.page_view[2].id, data.tables.page_view[3].id = 3, 2
            assert_eq(chapter(run(data), 1).unscored, "clock")
        end
    end,

    -- The models ---------------------------------------------------------------------------

    ["a model sees what the device's would, in the same order"] = function()
        local calls = {}
        local spy = { new = function(state, params, C)
            assert_eq(state, nil)
            assert_eq(params, nil)
            assert_eq(C.TURN_COST_S, 1)
            return {
                expected_page_s = function(_, book_id, words)
                    calls[#calls + 1] = "expect " .. book_id .. " " .. words
                    return 5
                end,
                update = function(_, obs) calls[#calls + 1] = "update " .. obs.kind .. " " .. obs.session_s end,
                predict = function(_, book_id, words, pages)
                    calls[#calls + 1] = "predict " .. book_id .. " " .. words .. " " .. pages
                    return { mid_s = 1 }
                end,
            }
        end }
        run(history({ { 3 }, { 4 }, { 5 } }), { spy = spy })
        -- Expected 5 s, so the cap is 20 s and 30 s are a pause. Chapters only: the book is too short.
        assert_eq(calls, { "predict 1 200 2", "expect 1 100", "update pause 20", "predict 1 100 1", "expect 1 100",
            "update pause 20", "predict 1 500 5" })
    end,
    ["languages"] = function()
        -- Languages: told once a book, before its first page, and learning() gets the book.
        do
            local calls = {}
            local spy = { new = function()
                return {
                    set_language = function(_, book_id, lang) calls[#calls + 1] = book_id .. " is " .. tostring(lang) end,
                    learning = function(_, book_id) calls[#calls + 1] = "learning " .. tostring(book_id) end,
                    update = function() end,
                    predict = function(_, book_id)
                        calls[#calls + 1] = "predict " .. book_id
                        return { mid_s = 1 }
                    end,
                }
            end }
            local function two() return history({ { 3 }, { 4 } }) end
            run(one_after_another({ two(), two(), two() }, { { language = "en-US" },
                { language = "en", text_language = "hi" }, {} }), { spy = spy })
            assert_eq(calls, { "1 is en", "predict 1", "learning 1", "predict 1", "learning 1", "2 is hi", "predict 2",
                "learning 2", "predict 2", "learning 2", "3 is nil", "predict 3", "learning 3", "predict 3" })
        end
        -- Languages: a horizon follows the pace in its own language.
        do
            local function long(seconds)
                local steps = {}
                for page = 0, 59 do steps[#steps + 1] = { page, s = seconds } end
                return history(steps, { pages = 60 })
            end
            local report = run(one_after_another({ long(30), long(60) }, { { language = "en" }, { language = "hi" } }))
            assert_eq(asked(report, 61, "5 min").words, 1200)
            assert_eq(asked(report, 62, "5 min").words, 1065) -- 300 x 1100 / (250 + 60)
        end
        -- Languages: a line for each and the total, only if there are several.
        do
            -- Right for English, half of the truth for Hindi.
            local data = one_after_another({ plain_at(30), plain_at(60) }, { { language = "en" }, { language = "hi" } })
            local report = run(data, { english = fixed(PACE) })
            local q = question(report, "chapter")
            assert_eq(#q.languages, 2)
            local found = {}
            for _, part in ipairs(q.languages) do
                for _, m in ipairs(part.models) do
                    if m.model == "english" then found[part.language] = { part.scored, m.scored, m.median_error_s } end
                end
            end
            assert_eq(found.en[1], 10)
            assert_eq(found.hi[2], 10)
            assert_near(found.en[3], 0, 1e-9)
            assert_near(found.hi[3], 75, 1e-9)
            assert_eq(score(report, "chapter", "english").scored, 20)
            local text = replay.text(report)
            assert_eq(text:find("\n  en ") ~= nil and text:find("\n  hi ") ~= nil, true, text)

            report = run(plain_at(30))
            assert_eq(question(report, "chapter").languages, nil)
            -- A book without a language is a group of its own.
            data = one_after_another({ plain_at(30), plain_at(60) }, { { language = "en" }, {} })
            assert_eq(question(run(data), "chapter").languages[2].language, "unknown")
        end
    end,
    ["book average: the book's own pace, leaning on the language"] = function()
        local data = one_after_another({ plain_at(30), plain_at(60), plain_at(60) }, { { language = "en" },
            { language = "en" }, { language = "hi" } })
        local report = run(data)
        local function mid(id) return chapter(report, id).answers["book average"].mid_s end
        assert_near(mid(1), 100 * 0.25, 1e-9)
        -- Nine pages count (the last one was closed): 270 s for 900 units.
        assert_near(mid(11), 100 * 0.3, 1e-9)
        -- One page of 60 s: 0.33 in English so far, worth 2000 units, and 60 s for 100 units.
        assert_near(mid(12), 400 * (2000 * 0.33 + 60) / 2100, 1e-9)
        assert_near(mid(21), 100 * 0.25, 1e-9, "another language")
    end,
    ["the error as a share of the true time, for chapters"] = function()
        local report = run(plain(60), { double = fixed(2 * PACE), hasty = fixed(PACE / 2) })
        assert_near(score(report, "chapter", "double").median_error_share, 1, 1e-9)
        assert_near(score(report, "chapter", "hasty").median_error_share, 0.5, 1e-9)
        assert_eq(score(report, "5 min", "double").median_error_share, nil)
        assert_eq(replay.text(report):find("of true time", 1, true) ~= nil, true)
    end,

    -- Many readers -------------------------------------------------------------------------

    ["many readers"] = function()
        -- Many readers: medians, the worst tenth and who is best, by hand.
        do
            -- Errors of 20 readers: a has 1 to 20 s; b has 10 s, but only for the first 15.
            local readers = {}
            for i = 1, 20 do
                readers[i] = { file = "r" .. i, page_views = 5, books = 1, sittings = 1, languages = { "en" }, questions = {
                    { question = "chapter", asked = 4, scored = 3, sittings = 1, unscored = { flipped = 1 }, not_asked = {},
                        models = {
                            { model = "a", scored = 3, median_error_s = i, median_error_share = i / 100, bias_s = -i,
                                in_range = i / 20, range_width_s = 60 },
                            { model = "b", scored = 3, median_error_s = i <= 15 and 10 or math.huge, bias_s = 1 },
                        } },
                    { question = "5 min", asked = 0, scored = 0, sittings = 0, unscored = {}, not_asked = { book_ends = 2 },
                        models = { { model = "a", scored = 0 }, { model = "b", scored = 0 } } },
                } }
            end
            local q = replay.summary(readers).questions[1]
            assert_eq({ q.asked, q.scored, q.readers, q.unscored }, { 80, 60, 20, { flipped = 20 } })
            local a, b = q.models[1], q.models[2]
            assert_near(a.median_error_s, 10.5, 1e-9)
            -- Two of 20 are a tenth: 19 and 20 s.
            assert_eq(a.worst_tenth_s, 19)
            assert_near(a.median_error_share, 0.105, 1e-9)
            assert_near(a.in_range, 0.525, 1e-9)
            assert_near(a.bias_s, -10.5, 1e-9)
            -- Reader 10 is a draw and counts for both. An endless error is never best.
            assert_eq({ a.best_in, b.best_in }, { 15, 6 })
            assert_eq({ b.median_error_s, b.worst_tenth_s, b.in_range }, { 10, math.huge, nil })
            assert_eq(replay.summary(readers).questions[2].readers, 0)
        end
        -- Many readers: a reader without a scored answer is left out of that question.
        do
            local function reader(name, scored, err)
                return { file = name, page_views = 1, books = 1, sittings = 1, languages = { "en" }, questions = {
                    { question = "chapter", asked = 1, scored = scored, sittings = scored, unscored = {}, not_asked = {},
                        models = { { model = "a", scored = scored, median_error_s = err } } } } }
            end
            local q = replay.summary({ reader("x", 1, 8), reader("y", 0), reader("z", 1, 4) }).questions[1]
            assert_eq({ q.readers, q.models[1].median_error_s, q.models[1].best_in }, { 2, 6, 2 })
        end
        -- Many readers: a language counts the readers who read in it.
        do
            local function part(lang, scored, err)
                return { language = lang, asked = 9, scored = scored, sittings = 1, unscored = {}, not_asked = {},
                    question = "chapter", models = { { model = "a", scored = scored, median_error_s = err } } }
            end
            local both = part(nil, 5, 7)
            both.languages = { part("hi", 2, 20), part("en", 3, 6) }
            local q = replay.summary({
                { file = "x", languages = { "hi", "en" }, questions = { both } },
                { file = "y", languages = { "en" }, questions = { part(nil, 4, 10) } },
            }).questions[1]
            assert_eq({ q.readers, q.models[1].median_error_s }, { 2, 8.5 })
            assert_eq({ q.languages[1].language, q.languages[1].readers, q.languages[1].models[1].median_error_s },
                { "en", 2, 8 })
            assert_eq({ q.languages[2].language, q.languages[2].readers, q.languages[2].models[1].median_error_s },
                { "hi", 1, 20 })
        end
    end,
    ["many files: a folder, a list and merged parts all say the same"] = function()
        local shy = [[return { NAME = "shy", new = function() return { update = function() end,
            predict = function(_, _, words) return { mid_s = words <= 100 and 30 or 0 } end } end }]]
        local two = one_after_another({ plain_at(30), plain_at(60) }, { { language = "en" }, { language = "hi" } })
        with_folder({ ["a.jsonl"] = lines_of(plain_at(30)), ["b.jsonl"] = lines_of(plain_at(60)),
            ["c d'.jsonl"] = lines_of(two), ["notes.txt"] = "not a history", ["shy.lua"] = shy }, function(dir)
            local model = dir .. "/shy.lua"
            for _, form in ipairs({ "text", "json" }) do
                local whole = assert(command("--in", dir, "--models", model, "--report", form))
                assert_eq(command("--in", dir .. "/b.jsonl", dir .. "/c d'.jsonl", dir .. "/a.jsonl", "--models", model,
                    "--report", form) == whole, true, "list, " .. form)
                local parts = {}
                for part = 1, 4 do -- one more than there are files
                    parts[part] = dir .. "/part" .. part .. ".json"
                    local file = assert(io.open(parts[part], "wb"))
                    file:write((assert(command("--in", dir, "--part", part .. "/4", "--models", model, "--report",
                        "json"))))
                    file:close()
                end
                assert_eq(command("--merge", parts[3], parts[1], parts[4], parts[2], "--report", form) == whole, true,
                    "merged, " .. form)
                local ok, err = command("--merge", parts[1], parts[1])
                assert_eq(ok, nil)
                assert_eq(err:find("twice") ~= nil, true, err)
                -- A part that failed must not go unnoticed.
                ok, err = command("--merge", parts[1], parts[2], parts[4])
                assert_eq(ok, nil)
                assert_eq(err:find("part 3/4 is missing", 1, true) ~= nil, true, err)
                -- Reports of one file each can be merged too.
                local function single(name, to, ...)
                    local file = assert(io.open(to, "wb"))
                    file:write((assert(command("--in", dir .. "/" .. name, "--models", model, "--report", "json", ...))))
                    file:close()
                end
                single("a.jsonl", parts[1])
                single("b.jsonl", parts[2])
                single("c d'.jsonl", parts[3])
                assert_eq(command("--merge", parts[1], parts[2], parts[3], "--report", form) == whole, true,
                    "singles, " .. form)
                -- Other settings: not the same exam.
                single("a.jsonl", parts[1], "--set", "TURN_COST_S=2")
                ok, err = command("--merge", parts[1], parts[2])
                assert_eq(ok, nil)
                assert_eq(err:find("settings") ~= nil, true, err)
            end
            local decoded = jsonl.decode((command("--in", dir, "--models", model, "--report", "json")))
            assert_eq(#decoded.readers, 3)
            assert_eq(decoded.readers[1].file, dir .. "/a.jsonl")
            local text = command("--in", dir, "--models", model)
            for _, part in ipairs({ "3 readers", "worst tenth", "best in", "book average", "\n  hi " }) do
                assert_eq(text:find(part, 1, true) ~= nil, true, part)
            end
        end)
    end,

    -- What the models are given --------------------------------------------------------------

    ["KOReader's estimate is scored beside the models, at the same moments"] = function()
        local data = plain(10)
        data.tables.prediction = {
            { id = 1, ts = T0 + 30, book_id = 1, page_view_id = 2, kind = "koreader_chapter", koreader_avg_time = 40,
                koreader_pages_left = 3 },
            { id = 2, ts = T0 + 150, book_id = 1, page_view_id = 6, kind = "koreader_chapter", koreader_avg_time = 40,
                koreader_pages_left = 4 },
            { id = 3, ts = T0 + 150, book_id = 1, page_view_id = 6, kind = "chapter_eta", mid_s = 5 },
        }
        local report = run(data, { perfect = fixed(PACE) })
        -- 120 against 120 s, and 160 against 150 s.
        local s = score(report, "chapter_start", "koreader")
        assert_eq(s.scored, 2)
        assert_near(s.median_error_s, 5, 1e-9)
        assert_near(s.bias_s, 5, 1e-9)
        assert_eq(score(report, "chapter_start", "perfect").scored, 2)
        assert_eq(pcall(score, run(plain(10)), "chapter_start", "koreader"), false)
    end,

    -- No leaks -----------------------------------------------------------------------------

    ["nothing later changes a prediction"] = function()
        local learner = replay.baseline
        local function all(data)
            local report = run(data, { learner = learner })
            local by_view = {}
            for _, p in ipairs(report.predictions) do
                by_view[p.page_view_id] = by_view[p.page_view_id] or {}
                by_view[p.page_view_id][p.question] = { p.words, p.pages, p.answers }
            end
            return by_view
        end
        for _, reader in ipairs({ "distracted", "weekend" }) do
            local original = assert(replay.load(FIXTURES .. reader .. ".jsonl"))
            original.tables.book[2].language = "hi"
            local before = all(original)
            local rows = original.tables.page_view
            for _, cut in ipairs({ 1, 2, 30, 77, 120, #rows - 1 }) do
                for _, how in ipairs({ "remove", "garble" }) do
                    local data = copy(original)
                    data.header.truth = nil
                    local now = data.tables.page_view[cut].start_ts
                    -- How this view goes on is not known yet when it begins.
                    local row = data.tables.page_view[cut]
                    row.awake_s, row.total_s, row.covered_s, row.left_by = 7, 9, 3, "jump"
                    row.touched, row.layout_changed, row.longest_sleep_s = 0, 1, 5000
                    for _, name in ipairs({ "page_view", "toc_snapshot", "book_event", "coverage", "prediction" }) do
                        local list = data.tables[name]
                        for i = #list, 1, -1 do
                            local r = list[i]
                            if (r.start_ts or r.ts) > now then
                                if how == "remove" then
                                    table.remove(list, i)
                                elseif name == "page_view" then
                                    r.start_ts = now + (r.start_ts - now) * 3
                                    r.awake_s, r.total_s = r.awake_s * 5 + 1, r.total_s * 5 + 1
                                    r.words, r.word_offset, r.entered_by = 17, 3 * i, "forward"
                                elseif name == "toc_snapshot" then
                                    r.items_json = {}
                                end
                            end
                        end
                    end
                    local after = all(data)
                    for i = 1, cut do
                        local id = rows[i].id
                        assert_eq(after[id], before[id], reader .. " " .. how .. " after " .. cut .. ", view " .. id)
                    end
                end
            end
        end
    end,

    -- The made-up readers -------------------------------------------------------------------

    ["weekend reader: the long horizons are scored too"] = function()
        local report = run(made_up("weekend", 2, 8))
        assert_eq(question(report, "30 min").scored > 50, true)
        assert_eq(question(report, "60 min").scored > 0, true)
    end,
    ["reports: the same each time, and no zeros when nothing can be scored"] = function()
        -- The same file gives the same report.
        do
            for _, reader in ipairs({ "steady", "distracted", "weekend", "speeding", "sleepy" }) do
                local path = FIXTURES .. reader .. ".jsonl"
                local first = assert(command("--in", path, "--models", "baseline", "--report", "json"))
                assert_eq(first == command("--in", path, "--models", "baseline", "--report", "json"), true, reader)
            end
        end
        -- Text and json reports.
        do
            local path = FIXTURES .. "steady.jsonl"
            local text = assert(command("--in", path, "--models", "baseline"))
            for _, part in ipairs({ "chapter end", "5 min", "60 min", "baseline", "koreader", "median error", "Not scored" }) do
                assert_eq(text:find(part, 1, true) ~= nil, true, part)
            end
            local decoded = assert(jsonl.decode(assert(command("--in", path, "--models", "baseline", "--report", "json"))))
            assert_eq(decoded.questions[1].question, "chapter")
            assert_eq(decoded.predictions, nil)
            assert_eq(decoded.questions[1].models[1].model, "baseline")
        end
        -- When nothing can be scored, it says so and shows no zeros.
        do
            local report = run(history({ { 1 } }))
            local text = replay.text(report)
            assert_eq(text:find("Nothing could be scored", 1, true) ~= nil, true)
            assert_eq(text:find("0.0 min", 1, true), nil)
            assert_eq(text:find("%%"), nil)
        end
    end,

    -- The command ----------------------------------------------------------------------------

    ["a model by path, constants and params"] = function()
        local model = [[
            local m = { NAME = "toy" }
            function m.check(p)
                for name in pairs(p.params) do if name ~= "pace" then return nil, "unknown name " .. name end end
                if not p.params.pace then return nil, "missing name pace" end
                return true
            end
            function m.new(_, params, C)
                local pace = params and params.params.pace or 60 / C.FIRST_SPEED_WPM
                return { update = function() end,
                    predict = function(_, _, words) return { mid_s = words * pace } end }
            end
            return m]]
        with_file(model, function(module)
            with_file(lines_of(plain(10)), function(path)
                local function median(...)
                    local out = assert(command("--in", path, "--models", module, "--report", "json", ...))
                    for _, m in ipairs(jsonl.decode(out).questions[1].models) do
                        if m.model == "toy" then return m.median_error_s end
                    end
                end
                assert_near(median(), 250 * 0.05, 1e-6)
                assert_near(median("--set", "FIRST_SPEED_WPM=200"), 0, 1e-6)
                local function params(fields)
                    return '{"model":"toy","weights_version":1,"feature_version":1,"languages":["*"],"params":' .. fields .. "}"
                end
                with_file(params('{"pace":0.3}'), function(file)
                    assert_near(median("--params", file), 0, 1e-6)
                end)
                for text, pattern in pairs({ [params('{"pace":1,"x":1}')] = "unknown name x", [params("{}")] = "missing",
                    [params('{"pace":1}'):gsub("toy", "other")] = "other", ["{"] = "JSON",
                    [params('{"pace":1}'):gsub('n":1,"l', 'n":99,"l')] = "feature_version" }) do
                    with_file(text, function(file)
                        local ok, err = command("--in", path, "--models", module, "--params", file)
                        assert_eq(ok, nil, text)
                        assert_eq(err:find(pattern) ~= nil, true, text .. ": " .. err)
                    end)
                end
            end)
        end, ".lua")
    end,
    ["options, files and models that are wrong"] = function()
        -- Wrong options and files are errors.
        do
            local good = FIXTURES .. "steady.jsonl"
            for name, args in pairs({
                ["no file"] = {}, ["missing file"] = { "--in", "/nowhere/x.jsonl" },
                ["unknown option"] = { "--in", good, "--what", "1" }, ["no value"] = { "--in", good, "--set" },
                ["unknown constant"] = { "--in", good, "--set", "NO_SUCH=1" },
                ["no number"] = { "--in", good, "--set", "TURN_COST_S=x" },
                ["no equals"] = { "--in", good, "--set", "TURN_COST_S" },
                ["unknown model"] = { "--in", good, "--models", "nosuchmodel" },
                ["not a model"] = { "--in", good, "--models", "classify" },
                ["unknown report"] = { "--in", good, "--report", "html" },
            }) do
                local ok, err = command(unpack(args))
                assert_eq(ok, nil, name)
                assert_eq(type(err), "string", name)
            end
            local header = '{"type":"header","format":1,"schema":' .. schema.version .. '}\n'
            for name, text in pairs({ empty = "", ["no header"] = '{"type":"book","id":1}\n',
                ["new format"] = '{"type":"header","format":2,"schema":' .. schema.version .. '}\n',
                ["new schema"] = '{"type":"header","format":1,"schema":99}\n',
                ["two headers"] = header .. header, damaged = header .. '{"type":"book"\n',
                ["unknown table"] = header .. '{"type":"nonsense"}\n' }) do
                with_file(text, function(path) assert_eq(replay.load(path), nil, name) end)
            end
        end
        -- A broken answer stops the replay.
        do
            for name, answer in pairs({ nan = { mid_s = 0 / 0 }, order = { mid_s = 5, low_s = 6, high_s = 7 },
                half = { mid_s = 5, low_s = 4 }, endless = { mid_s = math.huge }, number = 5,
                negative = { mid_s = -1 } }) do
                local broken = { new = function()
                    return { update = function() end, predict = function() return answer end }
                end }
                assert_error(function() run(plain(10), { broken = broken }) end, "broken", name)
            end
        end
        -- Many files: a bad one stops the run and is named.
        do
            local bad = plain(10)
            bad.header.share_safe = true
            with_folder({ ["a.jsonl"] = lines_of(plain(10)), ["bad.jsonl"] = lines_of(bad) }, function(dir)
                local ok, err = command("--in", dir)
                assert_eq(ok, nil)
                assert_eq(err:find("bad.jsonl", 1, true) ~= nil and err:find("share%-safe") ~= nil, true, err)
                assert_eq(command("--in", dir .. "/a.jsonl", dir .. "/a.jsonl"), nil)
                assert_eq(command("--in", dir .. "/a.jsonl", "--part", "3/2"), nil)
                assert_eq(command("--merge", dir .. "/a.jsonl"), nil)
            end)
            with_folder({}, function(dir) assert_eq(command("--in", dir), nil) end)
        end
        -- A constant that nothing read is pointed out.
        do
            with_file(lines_of(plain(10)), function(path)
                local out = assert(command("--in", path, "--models", "baseline", "--set", "COUNT_BUDGET_MS=60"))
                assert_eq(out:find("COUNT_BUDGET_MS", 1, true) ~= nil, true)
            end)
        end
    end,
}

-- Only inside KOReader's Lua environment ----------------------------------------------------

local has_sqlite, SQ3 = pcall(require, "lua-ljsqlite3/init")
if has_sqlite then
    local function database(data)
        local path = os.tmpname()
        os.remove(path)
        path = path .. ".sqlite3"
        local conn = SQ3.open(path)
        for _, sql in ipairs(schema.statements) do conn:exec(sql) end
        conn:exec("INSERT INTO meta (key, value) VALUES ('schema_version', " .. schema.version .. ")")
        conn:exec("BEGIN")
        for name, rows in pairs(data.tables) do
            for _, row in ipairs(rows) do
                local names, marks, values, n = {}, {}, {}, 0
                for _, column in ipairs(schema.tables[name]) do
                    local value = row[column]
                    if value ~= nil then
                        n = n + 1
                        if schema.json_columns[name .. "." .. column] then value = assert(jsonl.encode(value)) end
                        names[n], marks[n], values[n] = column, "?", value
                    end
                end
                local stmt = conn:prepare("INSERT INTO " .. name .. " (" .. table.concat(names, ",") .. ") VALUES ("
                    .. table.concat(marks, ",") .. ")")
                stmt:bind(unpack(values, 1, n)):step()
                stmt:close()
            end
        end
        conn:exec("COMMIT")
        conn:close()
        return path
    end
    local function bytes(path)
        local file = assert(io.open(path, "rb"))
        local text = file:read("*a")
        file:close()
        return text
    end

    spec["sqlite: the same report as the export, and the file is untouched"] = function()
        for _, reader in ipairs({ "steady", "weekend" }) do
            local from_lines = assert(replay.load(FIXTURES .. reader .. ".jsonl"))
            local path = database(from_lines)
            local before = bytes(path)
            local from_database = assert(replay.load(path))
            local a, b = replay.run(from_lines, {}), replay.run(from_database, {})
            a.reader, b.reader = nil, nil
            assert_eq(jsonl.encode(a), jsonl.encode(b))
            assert_eq(a.questions[1].scored > 0, true)
            assert_eq(bytes(path) == before, true)
            os.remove(path)
        end
    end
    spec["sqlite: started as a command, only the report is printed"] = function()
        local path = database(plain(10))
        local pipe = io.popen("./luajit '" .. TEST_ROOT .. "/tools/replay.lua' --in '" .. path
            .. "' --models baseline --report json 2>/dev/null")
        local out = pipe:read("*a")
        pipe:close()
        os.remove(path)
        assert_eq(assert(jsonl.decode(out)).questions[1].scored, 10)
    end
    spec["sqlite: another schema version or a damaged file is refused"] = function()
        local path = database(plain(10))
        local conn = SQ3.open(path)
        conn:exec("UPDATE meta SET value = 99")
        conn:close()
        local data, err = replay.load(path)
        assert_eq(data, nil)
        assert_eq(err:find("schema") ~= nil, true, err)
        os.remove(path)
        with_file("SQLite format 3\0" .. ("x"):rep(5000), function(broken)
            assert_eq(replay.load(broken), nil)
        end)
    end
else
    spec["sqlite: plain LuaJIT gets told what to do"] = function()
        with_file("SQLite format 3\0", function(path)
            local data, err = replay.load(path)
            assert_eq(data, nil)
            assert_eq(err:find("KOReader") ~= nil, true, err)
        end)
    end
end

return spec
