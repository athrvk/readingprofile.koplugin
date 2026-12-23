-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The histories of the made-up people: whole files, the time on a page, and how
often things happen. The rules tested are those of docs/people.md; the numbers
expected are worked out here, not taken from the generator.

The file check of the simreader spec doesn't fit these files: people scroll,
set their clocks and share a device.
]]

local C = require("readingprofile_constants").defaults
local jsonl = require("readingprofile_jsonl")
local schema = require("readingprofile_schema")
local population = require("tools.people")
local peoplesim = require("tools.peoplesim")
local replay = require("tools.replay")

local PERSON = {}
for _, person in ipairs(population.people) do PERSON[person.id] = person end

local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copy(v) end
    return out
end

local function sum(list)
    local total = 0
    for _, n in ipairs(list) do total = total + n end
    return total
end

local function set(list)
    local out = {}
    for _, name in ipairs(list) do out[name] = true end
    return out
end

-- A history as { header, tables, truth = rows by id }.
local function read(history)
    local data = { header = assert(jsonl.decode(history.lines[1])), tables = {}, truth = {}, truths = #history.truth }
    for _, name in ipairs(schema.export_order) do data.tables[name] = {} end
    for i = 2, #history.lines do
        local row = assert(jsonl.decode(history.lines[i]))
        local rows = data.tables[row.type]
        rows[#rows + 1] = row
    end
    for i, line in ipairs(history.truth) do
        local row = assert(jsonl.decode(line))
        assert_eq(row.id, data.tables.page_view[i].id, "order of the truth")
        data.truth[row.id] = row
    end
    return data
end

-- The same without the way through JSON, which takes most of the time.
local function simulate(person, options)
    local data = peoplesim.rows(person, options)
    local by_id = {}
    for _, row in ipairs(data.truth) do by_id[row.id] = row end
    data.truths, data.truth = #data.truth, by_id
    return data
end

local function units(row)
    return row.words + row.cjk_chars
end

-- Somebody to whom nothing ever happens: no noise, no events, no trends.
local function quiet(changes)
    local person = copy(PERSON.p001)
    for key, value in pairs(person) do
        if type(value) == "number" and (key:find("_per_") or key:find("_share$") or key:find("_pct")) then person[key] = 0 end
    end
    person.langs = { { lang = "en", level = "native", share = 1, wpm = 250, growth_pct_y = 0, lookups_per_1000 = 0 } }
    person.kinds = { fic = 1 }
    for _, key in ipairs({ "difficulty_sens", "book_sd", "sitting_sd", "drift_sd_week", "noise_sd", "minutes_sigma",
        "week_sigma" }) do person[key] = 0 end
    person.interrupt_run, person.tail_factor, person.noise_corr = 1, 2, 0.5
    person.between_books_d = 0.01
    person.suspend_s, person.page_units, person.days = 3600, 250, 60
    person["end"] = { button = 1, cover = 0, timeout = 0, close = 0 }
    person.slots = { { hour = 12, sd_h = 0.5, per_week = 14, minutes = 60, weekend_x = 1 } }
    person.events = {}
    for key, value in pairs(changes or {}) do person[key] = value end
    return person
end

local function count(data, word)
    local n = 0
    for _, truth in pairs(data.truth) do
        for _, what in ipairs(truth.what) do
            if what == word then n = n + 1 end
        end
    end
    return n
end

-- Pages of 250 units that were read forward.
local function pages_read(data)
    local n = 0
    for _, row in ipairs(data.tables.page_view) do
        local flipped = false
        for _, what in ipairs(data.truth[row.id].what) do
            flipped = flipped or what == "flip" or what == "look"
        end
        if not flipped and (row.entered_by == "forward" or row.entered_by == "open") then n = n + units(row) / 250 end
    end
    return n
end

-- A count that depends on chance: within four standard deviations.
local function assert_rate(got, want, msg)
    assert(want >= 50, msg .. ": too few to tell")
    assert_near(got, want, 4 * math.sqrt(want), msg)
end

-- The whole file -----------------------------------------------------------------------------

local ENUMS = {}
for path, values in pairs(schema.enums) do ENUMS[path] = set(values) end

-- What must hold in every history. Returns a list of problems.
local function check(data)
    local problems, tables = {}, data.tables
    local function need(ok, row, what)
        if not ok and #problems < 20 then
            problems[#problems + 1] = tostring(row.type) .. " " .. tostring(row.id) .. ": " .. what
        end
    end
    local ids = {}
    for _, name in ipairs(schema.export_order) do
        local known, last = set(schema.tables[name]), 0
        known.type, ids[name] = true, {}
        for _, row in ipairs(tables[name]) do
            need(row.id > last, row, "ids don't rise")
            last, ids[name][row.id] = row.id, row
            for column, value in pairs(row) do
                need(known[column], row, "unknown column " .. column)
                local values = ENUMS[name .. "." .. column]
                need(not values or values[value], row, column .. " has an unknown value")
            end
            for column, target in pairs({ book_id = "book", layout_id = "layout" }) do
                need(row[column] == nil or ids[target][row[column]], row, column .. " points nowhere")
            end
        end
    end
    for _, toc in ipairs(tables.toc_snapshot) do
        local words = 0
        for _, item in ipairs(toc.items_json) do words = words + item.words end
        need(words == ids.book[toc.book_id].total_words, toc, "chapters don't add up")
    end

    local jumps, before = {}, nil
    for _, row in ipairs(tables.coverage) do
        if row.kind == "clock_jump" then jumps[#jumps + 1] = row.value end
    end
    local texts = {}
    need(data.truths == #tables.page_view, { type = "truth" }, "not one line per page view")
    for _, row in ipairs(tables.page_view) do
        local truth, book = data.truth[row.id], ids.book[row.book_id]
        need(row.total_s == row.awake_s + row.asleep_s and row.covered_s <= row.awake_s, row, "times don't add up")
        need(truth.read_s + truth.other_s == row.total_s, row, "the truth doesn't add up")
        need(truth.read_s >= 0 and truth.other_s >= 0 and truth.expected_s >= C.TURN_COST_S, row, "a time below zero")
        need(truth.read_s <= row.awake_s - row.covered_s, row, "read while asleep or covered")
        need(sum(row.wl_hist) == row.words, row, "wl_hist isn't all words")
        need(sum(row.sl_hist) == row.sentences, row, "sl_hist isn't all sentences")
        need(row.capitals <= row.words and (row.uncommon_words or 0) <= row.words, row, "more than its words")
        need(row.progress >= 0 and row.progress < 1 and row.page >= 1 and row.page <= row.page_count, row, "no such place")
        need(row.word_offset + units(row) <= book.total_words, row, "past the end of the book")
        if row.entered_by == "open" then
            need(before == nil or before.left_by == "close", row, "opened over an open page")
        else
            need(before.left_by == row.entered_by and before.book_id == row.book_id, row, "doesn't follow the last page")
            need(before.start_ts + before.total_s == row.start_ts, row, "a hole in the time")
        end
        local scroll = ids.layout[row.layout_id].view_mode == "scroll"
        if not scroll then
            if row.entered_by == "forward" then
                need(row.word_offset == before.word_offset + units(before), row, "text left out")
                need(row.start_xp == before.end_xp, row, "start_xp isn't the last end_xp")
            end
            -- The same page always holds the same text.
            local key = row.book_id .. "/" .. row.layout_id .. "/" .. row.page
            local text = table.concat({ row.words, row.chars, row.sentences, row.quotes, row.word_offset }, " ")
            need(not texts[key] or texts[key] == text, row, "another text than before")
            texts[key] = text
        end
        before = row
    end
    need(before == nil or before.left_by == "close", before or {}, "still open at the end")

    local awake = true
    for _, event in ipairs(tables.reader_event) do
        local view = ids.page_view[event.page_view_id]
        need(view and view.book_id == event.book_id, event, "no such page")
        need(event.ts >= view.start_ts and event.ts <= view.start_ts + view.total_s, event, "outside its page")
        if event.kind == "sleep" or event.kind == "wake" then
            need(awake == (event.kind == "sleep"), event, "sleep and wake don't alternate")
            awake = event.kind == "wake"
        end
    end
    return problems, jumps
end

local tests = {}

-- One of every kind: page mode, scrolling, two columns, automatic turns, a trip
-- with and without the device, a clock set by hand, no sleep timer, characters,
-- right to left, a learner, textbooks, a shared device.
local SAMPLES = { p001 = 40, p074 = 25, p099 = 60, p091 = 30, p096 = 30 }

tests["whole histories hold together and replay reads them"] = function()
    local ids = {}
    for id in pairs(SAMPLES) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        assert_eq(PERSON[id].set, "tune")
        local history = peoplesim.history(PERSON[id], { days = SAMPLES[id] })
        local data = read(history)
        assert(#data.tables.page_view > 100, id .. " hardly reads")
        assert_eq((check(data)), {}, id)

        local report = replay.run({ header = data.header, tables = data.tables }, {})
        assert_eq(report.unusable_rows, 0, id)
        local question = report.questions[1]
        assert_eq(question.question, "chapter")
        assert(question.scored > 0, id .. ": no chapter end to judge")
        assert_eq(question.not_asked.no_chapter_list, nil, id)
        assert_eq(question.not_asked.no_place, nil, id)
        assert((question.unscored.place or 0) <= 0.01 * question.asked, id .. ": places unknown")
    end
end

tests["the check finds damage"] = function()
    local history = peoplesim.history(PERSON.p001, { days = 10 })
    local damages = {
        function(d) d.tables.page_view[20].total_s = d.tables.page_view[20].total_s + 1 end,
        function(d) d.truth[d.tables.page_view[20].id].read_s = 5000 end,
        function(d) table.remove(d.tables.page_view, 20) end,
        function(d) d.tables.page_view[20].word_offset = d.tables.page_view[20].word_offset + 1 end,
        function(d) d.tables.page_view[20].entered_by = "sideways" end,
        function(d) d.tables.page_view[20].words = d.tables.page_view[20].words + 1 end,
        function(d) d.tables.toc_snapshot[1].items_json[2].words = 1 end,
    }
    for i, damage in ipairs(damages) do
        local data = read(history)
        damage(data)
        assert(#(check(data)) > 0, "damage " .. i .. " wasn't found")
    end
end

-- Time on a page -------------------------------------------------------------------------------------

tests["page times follow the formula"] = function()
    local kind = population.book_kinds.fic
    local person = quiet({ warmup_pct = 12, tired_pct_h = 10, sleepy_pct = 20, sleepy_from_h = 12.25 })
    person.langs[1].growth_pct_y = 40
    person.slots[1].minutes = 90
    person.days = 150
    local data = simulate(person)
    local book_of, first_day = {}, nil
    for _, book in ipairs(data.tables.book) do book_of[book.id] = { total = book.total_words } end
    for _, toc in ipairs(data.tables.toc_snapshot) do book_of[toc.book_id].front = toc.items_json[1].words end
    local read_units, read_s, checked, worst = 0, 0, 0, 0
    for _, row in ipairs(data.tables.page_view) do
        local local_ts = row.start_ts + row.utc_offset_min * 60
        first_day = first_day or math.floor(local_ts / 86400) * 86400
        local n, book, truth = units(row), book_of[row.book_id], data.truth[row.id]
        -- The page in front when a sitting ends is read in the next one.
        if row.entered_by == "open" or row.sleep_count > 0 then read_units, read_s = 0, 0 end
        if n > 0 and truth.what[1] ~= "flip" then
            if row.word_offset >= book.front and row.entered_by == "forward" and row.sleep_count == 0
                and #truth.what == 0 then
                local function slower(pct) return 1 + pct / 100 end
                local hour = local_ts % 86400 / 3600
                local start = math.max(0, 1 - (row.word_offset - book.front) / 3000)
                local ending = math.max(0, (row.word_offset / book.total - 0.92) / 0.08)
                local wpm = 250 * 1.4 ^ ((local_ts - first_day) / 86400 / 365) * slower(kind.end_fast_pct * ending)
                    / slower(kind.start_slow_pct * start) / slower(12 * math.exp(-read_units / 1500))
                    / slower(10 * math.max(0, read_s / 3600 - 0.5))
                    / ((hour >= 12.25 and hour < 18.25) and 1.2 or 1)
                -- The share of dialogue isn't in the file. It makes a page up to 0.12 x 0.9 faster.
                local without = n * 60 / wpm + C.TURN_COST_S
                local ratio = (truth.expected_s - C.TURN_COST_S) / (without - C.TURN_COST_S)
                local quotes = row.quotes * 6 / n -- about q
                assert(ratio < 1.004 and ratio > math.exp(-0.12 * 0.9) - 0.004, "page view " .. row.id .. ": " .. ratio)
                if n >= 100 then worst = math.max(worst, math.abs(math.log(ratio) + 0.12 * quotes)) end
                -- Times are kept in eighths of a second.
                assert_near(truth.read_s, truth.expected_s, 0.13, "page view " .. row.id)
                assert_eq(truth.other_s, 0)
                checked = checked + 1
            end
            read_units, read_s = read_units + n, read_s + truth.read_s - C.TURN_COST_S
        end
    end
    assert(checked > 5000, "only " .. checked .. " pages")
    assert(worst < 0.04, "dialogue: off by " .. worst)
end

-- How often ---------------------------------------------------------------------------------------------

tests["each thing happens as often as its trait says"] = function()
    local words = { reread_per_100 = "reread", skim_per_100 = "skim", menu_per_100 = "menu",
        highlight_per_100 = "highlight", note_per_100 = "note", micro_per_100 = "glance", pause_per_100 = "pause" }
    for trait, word in pairs(words) do
        -- Small and large pages: the rate is per 250 units, not per page.
        for _, size in ipairs(trait == "reread_per_100" and { 125, 750 } or { 250 }) do
            local person = quiet({ [trait] = 6, page_units = size, pause_median_s = 20, pause_sigma = 0.5,
                days = 30 })
            local data = simulate(person)
            assert_rate(count(data, word), 0.06 * pages_read(data), trait .. " at " .. size)
            for _, other in pairs(words) do
                if other ~= word then assert_eq(count(data, other), 0, other .. " with " .. trait) end
            end
        end
    end
end

tests["going back early and late, skipping and jumping"] = function()
    local data = simulate(quiet({ back_per_100 = 8, days = 40 }))
    local backs = 0
    for _, row in ipairs(data.tables.page_view) do
        if row.entered_by == "back" then backs = backs + 1 end
    end
    -- Half of them one page, half one to three.
    assert_near(backs / (0.08 * pages_read(data)), 0.5 + 0.5 * 2, 0.25)
    assert_eq((check(data)), {})

    data = simulate(quiet({ skip_per_100 = 4, days = 40 }))
    local flips, front = 0, {}
    for _, toc in ipairs(data.tables.toc_snapshot) do front[toc.book_id] = toc.items_json[1].words end
    for _, row in ipairs(data.tables.page_view) do
        local truth = data.truth[row.id]
        if truth.what[1] == "flip" and row.word_offset >= front[row.book_id] then
            flips = flips + 1
            assert(row.total_s >= 0.5 and row.total_s <= 2.6, "a flip of " .. row.total_s)
        end
    end
    assert_near(flips / (0.04 * pages_read(data)), 4, 0.9)

    data = simulate(quiet({ jump_per_100 = 4, jump_return_share = 1 }))
    local jumps = 0
    for _, row in ipairs(data.tables.page_view) do
        if row.entered_by == "jump" then jumps = jumps + 1 end
    end
    assert_near(jumps / 2 / (0.04 * pages_read(data)), 1, 0.25)
    assert_eq((check(data)), {})
end

-- Sittings and books ------------------------------------------------------------------------------------------

tests["sittings come as often as the slots say, at their hour"] = function()
    local person = quiet({ days = 350 })
    person.slots = { { hour = 21, sd_h = 0.5, per_week = 5, minutes = 1, weekend_x = 3 } }
    local data = simulate(person)
    local n, weekend, hours = 0, 0, 0
    for _, row in ipairs(data.tables.reader_event) do
        if row.kind == "sleep" then n = n + 1 end
    end
    for _, row in ipairs(data.tables.page_view) do
        if row.sleep_count > 0 then
            local local_ts = row.start_ts + row.asleep_s + row.utc_offset_min * 60
            hours = hours + local_ts % 86400 / 3600
            -- The first of January 1970 was a Thursday.
            if (math.floor(local_ts / 86400) + 3) % 7 >= 5 then weekend = weekend + 1 end
        end
    end
    -- Sittings that overlap become one; these are too short for that to matter.
    assert_rate(n, 5 * 350 / 7, "sittings")
    assert_near(weekend / n, 6 / 11, 0.1)
    assert_near(hours / n, 21, 0.15)
end

tests["books are finished, or given up as often as asked"] = function()
    local person = quiet({ days = 270, kinds = { kid = 1 }, page_units = 1000 })
    person.slots[1].minutes = 90
    local function outcome()
        local data = simulate(person)
        local ends, given_up = 0, 0
        for _, event in ipairs(data.tables.book_event) do
            if event.kind == "end_reached" then ends = ends + 1 end
            if event.value == "abandoned" then given_up = given_up + 1 end
        end
        return ends, given_up, #data.tables.book
    end
    local ends, given_up, books = outcome()
    assert(books > 40 and ends >= books - 1 and given_up == 0, ends .. " of " .. books .. " read to the end")
    person.abandon_share = 0.5 -- x 0.8 for children's books
    ends, given_up, books = outcome()
    assert_near(ends / books, 0.6, 0.2)
    -- Three in ten say so.
    assert_near(given_up / (books - ends), 0.3, 0.2)
end

tests["non-fiction stops before its notes, textbooks are never complete"] = function()
    local data = simulate(quiet({ kinds = { nonfic = 1 }, page_units = 1000, days = 100 }))
    local complete = 0
    for _, event in ipairs(data.tables.book_event) do
        assert(event.kind ~= "end_reached", "read to the end")
        if event.value == "complete" then complete = complete + 1 end
    end
    assert(complete > 0 and complete < #data.tables.book, complete .. " complete")

    data = simulate(quiet({ kinds = { text = 1 }, days = 60 }))
    for _, event in ipairs(data.tables.book_event) do
        assert(event.kind ~= "end_reached" and event.value ~= "complete", "a textbook read through")
    end
    assert_eq((check(data)), {})
end

tests["scrolling through a book counts every word once"] = function()
    local person = quiet({ view_mode = "scroll", kinds = { kid = 1 }, days = 30 })
    local data = simulate(person)
    assert_eq((check(data)), {})
    local done, last, counted = 0, nil, {}
    for _, row in ipairs(data.tables.page_view) do
        assert(row.entered_by == "open" or row.entered_by == "forward", row.entered_by)
        if row.entered_by == "forward" then
            local step = (row.word_offset - last.word_offset) / 250
            assert(step > 0.49 and step < 1.01, "a step of " .. step)
            assert(row.start_xp ~= last.end_xp, "nothing of the last screen is left")
        end
        if row.entered_by ~= "open" or not counted[row.book_id] then
            counted[row.book_id] = (counted[row.book_id] or 0) + units(row)
        end
        last = row
    end
    local ended = {}
    for _, event in ipairs(data.tables.book_event) do ended[event.book_id] = ended[event.book_id] or event.kind == "end_reached" end
    for _, book in ipairs(data.tables.book) do
        if ended[book.id] then
            done = done + 1
            assert_eq(counted[book.id], book.total_words, "book " .. book.id)
        end
    end
    assert(done >= 3, "only " .. done .. " books read")
end

-- Devices, clocks, languages ---------------------------------------------------------------------------------------

tests["the replay compares with KOReader, in every way of reading"] = function()
    -- Two columns: only chapters that start on the left page are a start to KOReader,
    -- and it counts single pages, though time passes by the screen.
    local modes = { page = {}, two = { visible_pages = 2 }, scroll = { view_mode = "scroll" } }
    for name, changes in pairs(modes) do
        changes.days, changes.page_units = 25, 250
        local data = simulate(quiet(changes))
        assert_eq((check(data)), {}, name)
        local question = replay.run({ header = data.header, tables = data.tables }, {}).questions[2]
        assert_eq(question.question, "chapter_start")
        assert(question.scored > 30, name .. ": " .. question.scored .. " scored")
        local koreader
        for _, model in ipairs(question.models) do
            if model.model == "koreader" then koreader = model end
        end
        if name == "two" then
            assert_near(koreader.bias_s / koreader.median_error_s, 1, 0.01, "always too long")
            assert(koreader.median_error_share > 0.7 and koreader.median_error_share < 1.2, "about twice the time")
        else
            assert(koreader.median_error_share < 0.2, name .. ": off by " .. koreader.median_error_share)
        end
    end
end

tests["clock changes and trips show as the contract says"] = function()
    local function rows_of(event)
        return simulate(quiet({ days = 40, utc_offset_min = 60, events = { event } }))
    end
    local function offsets(data)
        local seen = {}
        for _, row in ipairs(data.tables.page_view) do seen[row.utc_offset_min] = true end
        return seen
    end
    local function jumps(data)
        local list = {}
        for _, row in ipairs(data.tables.coverage) do
            if row.kind == "clock_jump" then list[#list + 1] = row.value end
        end
        return list
    end
    local data = rows_of({ kind = "dst", day = 20, shift_min = 60 })
    assert_eq(offsets(data), { [60] = true, [120] = true })
    assert_eq(jumps(data), {})
    data = rows_of({ kind = "trip", day = 10, days = 9, shift_min = 300, device_follows = 1 })
    assert_eq(offsets(data), { [60] = true, [360] = true })
    assert_eq(jumps(data), {})
    data = rows_of({ kind = "trip", day = 10, days = 9, shift_min = 300, device_follows = 0 })
    assert_eq(offsets(data), { [60] = true })
    assert_eq(jumps(data), { 18000, -18000 })
    data = rows_of({ kind = "clock_jump", day = 20, jump_s = -86400 })
    assert_eq(jumps(data), { -86400 })
    assert_eq((check(data)), {})
end

tests["two people on one device: one file, their own books and places"] = function()
    local data = simulate({ PERSON.p085, PERSON.p086 }, { days = 60 })
    assert_eq((check(data)), {})
    assert_eq(data.header.truth.reader, "p085")
    local readers, fonts = {}, {}
    for _, row in ipairs(data.tables.page_view) do
        local who = data.truth[row.id].person
        readers[who] = (readers[who] or 0) + 1
    end
    assert(readers.p085 > 100 and readers.p086 > 100, "only one of them reads")
    for _, layout in ipairs(data.tables.layout) do fonts[layout.font_size] = true end
    assert(fonts[PERSON.p085.font_size] and fonts[PERSON.p086.font_size], "not both font sizes")
end

-- The command --------------------------------------------------------------------------------------------------------------

local function in_folder(run)
    local folder = os.tmpname()
    os.remove(folder)
    local ok, err = pcall(run, folder)
    os.execute("rm -rf '" .. folder .. "'")
    if not ok then error(err, 0) end
end

local function files_in(folder)
    local pipe = assert(io.popen("cd '" .. folder .. "' && find . -type f | sort"))
    local files = {}
    for name in pipe:lines() do
        local file = assert(io.open(folder .. "/" .. name, "rb"))
        files[#files + 1] = { name = name, text = file:read("*a") }
        file:close()
    end
    pipe:close()
    return files
end

tests["parts make the same files as one run, and a pair makes one"] = function()
    in_folder(function(folder)
        local one, parts = folder .. "/one", folder .. "/parts"
        assert(peoplesim.main({ "--out", one, "--set", "test", "--days", "1" }))
        for n = 1, 2 do assert(peoplesim.main({ "--out", parts, "--set", "test", "--days", "1", "--part", n .. "/2" })) end
        local a, b = files_in(one), files_in(parts)
        -- 30 people, two of whom share a device; two files each.
        assert_eq(#a, 58)
        assert_eq(#b, 58)
        for i, file in ipairs(a) do
            assert_eq(b[i].name, file.name)
            assert(b[i].text == file.text, file.name .. " differs")
        end
    end)
    in_folder(function(folder)
        assert(peoplesim.main({ "--out", folder, "--id", "p086", "--days", "4", "--seed", "2" }))
        local files = files_in(folder)
        assert_eq(#files, 2)
        assert_eq(files[1].name, "./p085.jsonl")
        assert_eq(files[2].name, "./truth/p085.truth.jsonl")
        local history = peoplesim.history({ PERSON.p085, PERSON.p086 }, { days = 4, seed = 2 })
        assert(files[1].text == table.concat(history.lines, "\n") .. "\n", "not the same as in memory")
        assert(files[2].text == table.concat(history.truth, "\n") .. "\n", "another truth than in memory")
        local other = peoplesim.history({ PERSON.p085, PERSON.p086 }, { days = 4, seed = 3 })
        assert(files[1].text ~= table.concat(other.lines, "\n") .. "\n", "the seed changes nothing")
    end)
end

tests["wrong options are refused"] = function()
    for _, args in ipairs({ {}, { "--out" }, { "--out", "x", "--set", "both" }, { "--out", "x", "--id", "p999" },
        { "--out", "x", "--part", "5/4" }, { "--out", "x", "--days", "0" }, { "--out", "x", "--sed", "1" } }) do
        local ok, err = peoplesim.main(args)
        assert_eq(ok, nil)
        assert(type(err) == "string" and not err:find("traceback"), tostring(err))
    end
end

return tests
