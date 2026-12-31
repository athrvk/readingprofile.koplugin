-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The histories of the made-up people (docs/people.md) hold together, and the replay tool reads them.

local C = require("readingprofile_constants").defaults
local jsonl = require("readingprofile_jsonl")
local schema = require("readingprofile_schema")
local population = require("tools.people")
local peoplesim = require("tools.peoplesim")
local replay = require("tools.replay")

local PERSON = {}
for _, person in ipairs(population.people) do PERSON[person.id] = person end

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

local function units(row)
    return row.words + row.cjk_chars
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

return tests
