-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The replay tool scores right. The histories here are tiny and made by hand, so every number can
be worked out on paper: pages of 100 units, 30 seconds each, which is 0.3 s a unit.
]]

local constants = require("readingprofile_constants")
local jsonl = require("readingprofile_jsonl")
local schema = require("readingprofile_schema")
local replay = require("tools.replay")

local T0 = 1700000000
local PAGE_UNITS, PAGE_S = 100, 30
local PACE = PAGE_S / PAGE_UNITS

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

return {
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
}
