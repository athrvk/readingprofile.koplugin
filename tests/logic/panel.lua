-- SPDX-License-Identifier: AGPL-3.0-or-later
-- All models behind one door: the ranges change the range and never the time, and what is
-- missing or fails costs no more than itself.
local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")
local jsonl = require("readingprofile_jsonl")
local panel = require("readingprofile_panel")
local ranges = require("readingprofile_ranges")
local speedmodel = require("readingprofile_speedmodel")

local C = constants.defaults
local READERS = { "steady", "weekend", "distracted", "sleepy", "speeding", "bilingual" }

local function history(name)
    local books, rows = {}, {}
    for line in io.lines(TEST_ROOT .. "/tests/fixtures/readers/" .. name .. ".jsonl") do
        local row = assert(jsonl.decode(line))
        if row.type == "book" then books[#books + 1] = row elseif row.type == "page_view" then rows[#rows + 1] = row end
    end
    return books, rows
end

-- What the recorder did before there was a panel.
local function learn_alone(m, row)
    local units = classify.units(row)
    local expected = units and units > 0 and m:expected_page_s(row.book_id, units) or nil
    local obs = classify.observation(row, expected, C, m:learning(row.book_id))
    if obs then m:update(obs) end
end

local function stored(states) return assert(jsonl.decode((jsonl.encode(states)))) end

local spec = {}

-- The panel while its ranges are missing, or raise in one of their calls.
local function with_ranges(stand_in, fn)
    local real = package.loaded["readingprofile_ranges"]
    package.loaded["readingprofile_ranges"] = stand_in
    local ok, err = pcall(fn)
    package.loaded["readingprofile_ranges"] = real
    if not ok then error(err, 0) end
end

local function raising(name)
    return { new = function(...)
        local m, discarded = ranges.new(...)
        return setmetatable({ [name] = function() error("broken") end }, { __index = m }), discarded
    end }
end

local LEFT = { words = 4000, pages = 16, words_after = 3700, pages_after = 15 }

spec["without its ranges it says what the speed model says, on every page, also over a restart"] = function()
    for n, name in ipairs(READERS) do
        local stand_in = ({ {}, raising("learn"), raising("fit"), raising("state") })[n % 4 + 1]
        local was_off, again = false, 0
        with_ranges(stand_in, function()
            local books, rows = history(name)
            local alone, p = speedmodel.new(nil, nil, C), panel.new(nil, nil, C)
            for _, book in ipairs(books) do
                alone:set_language(book.id, book.text_language)
                p:set_language(book.id, book.text_language)
            end
            for i, row in ipairs(rows) do
                local got, all = p:predict(row.book_id, LEFT), alone:predict(row.book_id, 4000, 16)
                assert_eq({ got.all.mid_s, got.learning, got.version, got.source },
                    { all.mid_s, alone:learning(row.book_id), speedmodel.VERSION, "speed" }, name .. " " .. i)
                -- They break at some call, and are out from then on.
                was_off = was_off or p.off.ranges ~= nil
                if p.off.ranges then
                    assert_eq({ got.all, got.rest }, { all, alone:predict(row.book_id, 3700, 15) }, name .. " " .. i)
                end
                learn_alone(alone, row)
                p:learn(row)
                assert_eq(p.upto, row.id)
                if i % 90 == 0 then
                    local states, missing = stored(p:states()), nil
                    was_off = was_off or p.off.ranges ~= nil
                    p, missing = panel.new(states, nil, C)
                    if missing then
                        again = again + 1
                        for _, book in ipairs(books) do p:set_language(book.id, book.text_language) end
                        for k = 1, i do p:learn(rows[k]) end
                    end
                    assert_eq(p.upto, row.id, "a restart")
                end
            end
            assert_eq(p:states().speed, alone:state(), name)
            assert_eq({ was_off, again }, { true, stand_in.new and 1 or 0 }, "all is learned again once, and no more")
            assert_eq({ p:clean_wpm(1) }, { alone:clean_wpm(1) })
        end)
    end
end

spec["the ranges are the same live, over restarts and learned from the file, and the time stays"] = function()
    for _, name in ipairs(READERS) do
        local books, rows = history(name)
        local whole, p, alone = panel.new(nil, nil, C), panel.new(nil, nil, C), speedmodel.new(nil, nil, C)
        for _, m in ipairs({ whole, p, alone }) do
            for _, book in ipairs(books) do m:set_language(book.id, book.text_language) end
        end
        local has_moved = false
        for i, row in ipairs(rows) do
            local got, plain = p:predict(row.book_id, LEFT), alone:predict(row.book_id, 4000, 16)
            assert_eq(got, whole:predict(row.book_id, LEFT), name .. " " .. i)
            assert_eq(got.all.mid_s, plain.mid_s)
            has_moved = has_moved or got.all.low_s ~= plain.low_s
            for _, m in ipairs({ whole, p }) do m:learn(row) end
            learn_alone(alone, row)
            if i % 7 == 0 then p = panel.new(stored(p:states()), nil, C) end
        end
        assert_eq(p:states(), whole:states(), name)
        assert_eq({ has_moved, next(p.off) }, { true, nil }, name)
    end
end

spec["what it says it has seen, for every kind of saved state"] = function()
    local books, rows = history("weekend")
    local p = panel.new()
    p:set_language(books[1].id, "en")
    for i = 1, 40 do p:learn(rows[i]) end
    p:learn({ id = rows[40].id, book_id = 77, awake_s = 40, words = 0, counted = 1, entered_by = "forward",
        left_by = "forward", touched = 1 })
    local kept = stored(p:states())
    local file = { model = "speed", weights_version = 3, params = {} }
    for name, constant in pairs({ first_speed_wpm = "FIRST_SPEED_WPM", first_speed_sd = "FIRST_SPEED_SD",
        new_book_prior_words = "NEW_BOOK_PRIOR_WORDS", speed_noise_sd = "SPEED_NOISE_SD",
        speed_noise_words = "SPEED_NOISE_WORDS", speed_drift_sd = "SPEED_DRIFT_SD", speed_outlier_sd = "SPEED_OUTLIER_SD",
        range_sd = "RANGE_SD", lateness_rate = "LATENESS_RATE" }) do file.params[name] = C[constant] end
    for _, case in ipairs({
        { "nothing saved", nil, nil, "all", nil },
        { "as it was", kept, nil, nil, rows[40].id },
        { "from before the panel: the ranges need all pages", { speed = kept.speed }, nil, "all", nil },
        { "without ranges", { speed = kept.speed, panel = { upto = 7 } }, nil, "all", nil },
        { "the ranges broke once", { speed = kept.speed, panel = { upto = 7, ranges_broke = 1, pagetime = kept.panel.pagetime } }, nil, "all", nil },
        { "and again", { speed = kept.speed, panel = { upto = 7, ranges_broke = 2, pagetime = kept.panel.pagetime } }, nil, nil, 7 },
        { "without the times of pages", { speed = kept.speed, panel = { upto = 7, ranges = kept.panel.ranges } }, nil, "all", nil },
        { "those broke", { speed = kept.speed, panel = { upto = 7, ranges = kept.panel.ranges, pagetime = { books = {} } } }, nil, nil, 7 },
        { "only the panel's own", { panel = kept.panel }, nil, "all", nil },
        { "another version", { speed = { model_version = "speed-1" }, panel = kept.panel }, nil, "all", nil },
        { "rubbish", { speed = kept.speed, panel = { upto = "x", passed_over = 5, ranges = 3 } }, nil, "all", nil },
        { "a broken sitting", { speed = kept.speed, sessionend = kept.sessionend, panel = { upto = 7, sitting = { start_ts = 5 }, ranges = kept.panel.ranges, pagetime = kept.panel.pagetime } }, nil, nil, 7 },
        { "another file", kept, { speed = file }, "all", nil },
    }) do
        local q, missing = panel.new(case[2], case[3], C)
        assert_eq({ missing, q.upto }, { case[4], case[5] }, case[1])
        if missing then
            -- Or a page would be learned twice.
            local own, fresh = q:states().panel, panel.new(nil, nil, C):states().panel
            assert_eq({ own.pagetime, own.ranges }, { fresh.pagetime, fresh.ranges }, case[1])
        end
        q:predict(rows[41].book_id, { words = 100, pages = 1 }, { start_ts = rows[41].start_ts })
        q:learn(rows[41])
        assert_eq(q:predict(rows[41].book_id, { words = 100, pages = 1 }).weights_version, case[3] and 3 or nil, case[1])
    end
end

-- As if classify.sittings had seen the whole history at once.
local function lengths(rows)
    local list, all = {}, classify.sittings(rows, nil, C)
    for i = 1, #all - 1 do -- the last one may go on
        local first, last = rows[all[i].first], rows[all[i].last]
        local awake_s = last.awake_before_sleep_s
            and math.max(0, last.awake_before_sleep_s - (last.idle_before_sleep_s or 0)) or last.awake_s
        list[i] = math.max(1, last.start_ts + math.min(awake_s, last.awake_s) - first.start_ts)
    end
    return list
end

spec["the session end learns each sitting once: live, over restarts, and later from the file"] = function()
    for _, name in ipairs(READERS) do
        local _, rows = history(name)
        local live, late = panel.new(nil, nil, C), nil
        for i, row in ipairs(rows) do
            local stops = live:predict(1, { words = 4000, pages = 16 }, { start_ts = row.start_ts }).p_stop
            assert_eq(stops >= 0.01 and stops <= 0.99, true)
            live:learn(row)
            if i % 17 == 0 then live = panel.new(stored(live:states()), nil, C) end
            if i == math.floor(#rows / 2) then
                -- It comes to somebody who has read for long.
                local missing
                local states = live:states()
                states.sessionend, states.panel.sitting = nil, nil
                late, missing = panel.new(states, nil, C)
                assert_eq({ missing, late.needs_sittings }, { nil, true }, "the time left doesn't wait")
            elseif late then
                late:learn(row)
                assert_eq(late:predict(1, { words = 1, pages = 1 }, { start_ts = row.start_ts }).p_stop, nil, "not yet")
            end
        end
        assert_eq(late:states().sessionend, nil, "nothing is saved that isn't whole")
        for _, row in ipairs(rows) do late:learn_sittings(row) end
        late:sittings_are_learned()
        for _, p in ipairs({ live, late }) do
            local got, want = p:states().sessionend.lengths, lengths(rows)
            assert_eq(#got, #want, name)
            for i, length_s in ipairs(want) do assert_near(got[i], length_s, 1e-6, name) end
        end
        assert_eq(live:states(), late:states(), name)

        -- A start without the session end: its row in the file grows old, and isn't believed later.
        local kept, real = stored(live:states()), package.loaded["readingprofile_sessionend"]
        package.loaded["readingprofile_sessionend"] = {}
        local without = panel.new(kept, nil, C)
        without:learn(rows[#rows])
        for key, state in pairs(stored(without:states())) do kept[key] = state end
        package.loaded["readingprofile_sessionend"] = real
        assert_eq({ without.off.sessionend ~= nil, panel.new(kept, nil, C).needs_sittings }, { true, true })
    end
end

-- A page that broke a model must not break it at every start.
spec["a page that is passed over"] = function()
    local books, rows = history("steady")
    local p = panel.new()
    p:set_language(books[1].id, "en")
    p:learn(rows[1])
    local kept = stored(p:states())
    for id = 101, 130 do kept.panel = stored(panel.pass_over(kept.panel, id, speedmodel.VERSION)) end
    assert_eq({ #kept.panel.passed_over, kept.panel.upto }, { 20, rows[1].id }, "the rest stays as it was")
    kept.panel = panel.pass_over(kept.panel, rows[2].id, speedmodel.VERSION)
    local function speed_after(states, list)
        local q = panel.new(stored(states), nil, C)
        for _, row in ipairs(list) do q:learn(row) end
        return q:states().speed
    end
    assert_eq(speed_after(kept, { rows[2], rows[3] }), speed_after({ speed = kept.speed,
        panel = { ranges = kept.panel.ranges, pagetime = kept.panel.pagetime } }, { rows[3] }))
    -- Another version is given it again. And there may be nothing to add it to.
    assert_eq(#panel.pass_over(kept.panel, 7, "speed-9").passed_over, 1)
    assert_eq(panel.new({ panel = panel.pass_over(nil, 7, speedmodel.VERSION) }).passed_over, { 7 })
end

-- Twenty pages with text and twenty without, in turns, and what is said then.
spec["pages without text have a time of their own, which is added and teaches nothing else"] = function()
    local function page(id, words, seconds)
        return { id = id, book_id = 1, start_ts = id * 100, awake_s = seconds, total_s = seconds, words = words, counted = 1,
            entered_by = "forward", left_by = "forward", touched = 1 }
    end
    local function reader(with_text, without)
        local p = panel.new(nil, nil, C)
        p:set_language(1, "en")
        for i = 1, 20 do
            if with_text then p:learn(page(2 * i, 250, 60)) end
            if without then p:learn(page(2 * i + 1, 0, 40)) end
        end
        return p
    end
    local both, text, scan = reader(true, true), reader(true, false), reader(false, true)
    local by_words = text:predict(1, { words = 1000, pages = 4 }).all.mid_s
    assert_eq(both:states().speed, text:states().speed, "no words a minute from a page without words")
    assert_eq(scan:states().speed, reader(false, false):states().speed)
    local kept, missing = panel.new(stored(both:states()), nil, C)
    assert_eq({ kept:states().panel.pagetime, missing }, { both:states().panel.pagetime, nil }, "over a restart")
    assert_eq({ next(both:states().panel.ranges.open or {}) }, {}, "a question about text isn't answered by a scan")
    assert_eq(next(text:states().panel.ranges.open) ~= nil, true)
    -- { what, panel, words, pages, blank, share of blank ones in the chapter, seconds, learning, source }
    each_case({
        { "text and pictures", both, 1000, 10, 6, 0.5, by_words + 240, false, "speed" },
        { "a scan, by one who never read text", scan, 0, 6, 6, 1, 240, false, "pagetime" },
        { "its title page has text", scan, 20, 7, 6, 0.9, nil, false, "speed" },
        { "but half of it is text", scan, 1000, 10, 6, 0.6, nil, true, "speed" },
        { "a scan, by one who read only text", text, 0, 6, 6, 1, nil, true, "pagetime" },
        { "a few plates, time not known: as if they weren't there", text, 1000, 5, 1, 0.1,
            text:predict(1, { words = 1000, pages = 5 }).all.mid_s, false, "speed" },
        { "a few plates, time known", both, 1000, 5, 1, 0.1, by_words + 40, false, "speed" },
    }, function(row)
        local got = row[2]:predict(1, { words = row[3], pages = row[4], blank = row[5], blank_share = row[6],
            words_after = row[3], pages_after = row[4] - 1, blank_after = row[5] - 1 })
        assert_eq({ got.learning, got.source }, { row[8], row[9] })
        if row[7] then assert_near(got.all.mid_s, row[7], 0.01) end
        assert_eq(got.all.low_s < got.all.mid_s and got.all.mid_s < got.all.high_s, true)
        assert_eq(got.rest.mid_s < got.all.mid_s, true, "a page less")
    end)
end

return spec
