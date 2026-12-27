-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The heartbeat of a book: the sums, what they say, and when they say nothing.
local C = require("readingprofile_constants").with({ TURN_COST_S = 1, PAUSE_CAP_MAX_S = 300, BEAT_PART_UNITS = 60,
    BEAT_PART_SHARE = 0.25, BEAT_LEAST_KNOWN = 20, BEAT_LEAST_PAGES = 10, BEAT_FAR_OFF = 3, BEAT_FAST_KNOWN = 24,
    BEAT_FAST_PAGES = 80, BEAT_FAST_LEAST = 3, BEAT_FAST_MOST = 10, BEAT_FAST_TIMES = 1.2, BEAT_SURE = 5,
    BEAT_LEAST_NOISE = 0.05, BEAT_LONG_S = 1800, BEAT_LONG_LEAST = 0.05, BEAT_LONG_MOST = 0.7 })
local heartbeat = require("readingprofile_heartbeat")
local jsonl = require("readingprofile_jsonl")
local phrases = require("readingprofile_phrases")
local tally = require("readingprofile_tally")

local START = 1767225600 + 30 * 86400 + 9 * 3600

local function sum(list)
    local total = 0
    for _, n in ipairs(list) do total = total + n end
    return total
end

-- A tally that is fed by reading. h.page(change) reads one more page of 200 words in 61 s.
local function new_reader(book_id, page_count)
    local h = { t = tally.new(nil, C), id = 0, ts = START, at = 0, count = page_count or 400, book = book_id or 1 }
    function h.page(change)
        h.id = h.id + 1
        local row = { id = h.id, book_id = h.book, layout_id = 1, start_ts = h.ts, utc_offset_min = 0, page = h.at + 1,
            page_count = h.count, progress = h.at / h.count, awake_s = 61, covered_s = 0, sleep_count = 0,
            entered_by = "forward", left_by = "forward", touched = 1, layout_changed = 0, words = 200 }
        for name, value in pairs(change or {}) do row[name] = value end
        row.total_s = row.awake_s
        h.ts, h.at = h.ts + row.awake_s, h.at + 1
        h.t:add("page_view", row)
    end
    function h.finish()
        h.t:add("book_event", { id = h.id, book_id = h.book, kind = "status", value = "complete", ts = h.ts,
            utc_offset_min = 0 })
    end
    function h.beat() return h.t:snapshot(h.ts, 0).books[h.book].beat end
    return h
end

-- A book of 400 pages; pace(i) is how many times as fast its part i of 40 is read. Pages
-- differ by up to `noise`, always in the same way.
local function beat_of(pace, noise, pages, story_end)
    local beat, seed = heartbeat.new(), 1
    pages = pages or 400
    for page = 0, pages - 1 do
        seed = seed * 16807 % 2147483647
        local times = pace(math.floor(page / pages * 40) + 1)
        if times then
            local ms = 60000 / times * (1 + (noise or 0.2) * (2 * seed / 2147483647 - 1))
            heartbeat.add(beat, page / pages, (page + 1) / pages, math.floor(ms), 300)
        end
    end
    beat.story_end = story_end
    return beat
end

local spec = {}

spec["a page is shared out over its parts, and nothing is lost, in any size of letters"] = function()
    each_case({ { "as many as parts", 40 }, { "7 pages", 7 }, { "one", 1 }, { "333", 333 }, { "changed on the way", 100, 260 } },
        function(row)
            local beat = heartbeat.new()
            local function read(count, from, to)
                for page = math.floor(from * count + 0.5), math.floor(to * count + 0.5) - 1 do
                    heartbeat.add(beat, page / count, (page + 1) / count, math.floor(3000017 / count), math.floor(60000 / count))
                end
            end
            read(row[2], 0, row[3] and 0.5 or 1)
            if row[3] then read(row[3], 0.5, 1) end
            local whole = 0
            for i = 1, 40 do
                assert_near(beat.ms[i] / 75000, 1, row[2] == 333 and 0.13 or 0.02, "part " .. i)
                assert_eq({ beat.ms[i] % 1, beat.units[i] % 1 }, { 0, 0 })
                whole = whole + beat.ms[i]
            end
            local pages = row[3] and 0 or row[2] * math.floor(3000017 / row[2])
            if pages > 0 then assert_eq(whole, pages) end
        end)
end

spec["the stretch read fastest, only if it stands out"] = function()
    local function from_to(from, to, times) return function(i) return i >= from and i <= to and times or 1 end end
    each_case({
        { "a third faster", from_to(21, 25, 1.35), {}, { 50, 63 } },
        { "all alike", from_to(1, 40, 1), {}, nil },
        { "a tenth faster", from_to(21, 25, 1.1), {}, nil },
        { "one part only", from_to(21, 21, 1.6), {}, nil },
        { "a slow stretch", from_to(21, 25, 0.7), {}, nil },
        { "half the book", from_to(1, 20, 1.35), {}, nil },
        { "few pages that differ wildly", from_to(1, 40, 1), { noise = 0.95, pages = 90 }, nil },
        { "the notes behind the story", from_to(37, 40, 2), { story_end = 0.9 }, nil },
        { "the same without notes", from_to(37, 40, 2), {}, { 90, 100 } },
        { "too few pages", from_to(21, 25, 1.35), { pages = 60 }, nil },
        { "with a gap in it", function(i) if i == 23 then return nil end return from_to(21, 25, 1.35)(i) end, {}, nil },
    }, function(row)
        local o = row[3]
        local fast = heartbeat.of(beat_of(row[2], o.noise, o.pages, o.story_end), C).fast
        assert_eq(fast and { fast.from, fast.to }, row[4])
    end)
    local fast = heartbeat.of(beat_of(from_to(21, 25, 1.35), 0.1), C).fast
    assert_near(fast.percent, 26, 2)
end

spec["what isn't known stays empty, and with too little there is no picture"] = function()
    local function until_part(last) return function(i) return i <= last and 1 or nil end end
    local parts = heartbeat.of(beat_of(function(i) return i ~= 7 and (i <= 20 and 1 or 2) or nil end, 0), C).parts
    assert_eq({ #parts, parts[7] }, { 40, false })
    assert_near(parts[30] / parts[1], 2, 1e-3)
    each_case({
        { "half the book", until_part(20), 400, true },
        { "less", until_part(19), 400, false },
        { "ten pages", until_part(40), 10, true },
        { "nine", until_part(40), 9, false },
    }, function(row)
        assert_eq(heartbeat.of(beat_of(row[2], 0, row[3]), C) ~= nil, row[4])
    end)
    assert_eq({ heartbeat.of(nil, C), heartbeat.of(heartbeat.new(), C) }, {})
end

spec["which pages count"] = function()
    each_case({
        { "read", {}, true },
        { "slept on", { sleep_count = 1, longest_sleep_s = 20 }, false },
        { "away for a while", { awake_s = 290 }, false },
        { "longer than a page can take", { awake_s = 400 }, false },
        { "turned by itself", { touched = 0 }, false },
        { "other letters on the way", { layout_changed = 1 }, false },
        { "left backward", { left_by = "backward" }, false },
        { "with a menu over it", { awake_s = 100, covered_s = 39 }, true },
    }, function(row)
        local h = new_reader()
        for _ = 1, 20 do h.page() end
        h.page(row[2])
        h.finish()
        local beat = h.beat()
        assert_eq({ beat.pages, sum(beat.units), sum(beat.ms) }, row[3] and { 21, 4200, 1260000 } or { 20, 4000, 1200000 })
    end)
end

spec["for finished books, the 24 read last, and it survives being saved"] = function()
    local h = new_reader()
    for book = 1, 26 do
        h.book, h.at = book, 0
        for _ = 1, 3 do h.page() end
        if book == 10 then
            h.book, h.at = 1, 3
            h.page()
        end
        h.t = tally.new(assert(jsonl.decode(assert(jsonl.encode(h.t:state())))), C)
    end
    assert_eq(h.beat(), nil, "not finished")
    for book = 1, 26 do
        h.id, h.book = h.id + 1, book
        h.finish()
    end
    local kept = {}
    for id, book in pairs(h.t:snapshot(h.ts, 0).books) do kept[id] = book.beat and book.beat.pages or false end
    -- The second and the third were read before the first was opened again.
    for id = 1, 26 do assert_eq(kept[id], id == 1 and 4 or id > 3 and 3 or false, "book " .. id) end
end

spec["the longest sitting, and its way through the book"] = function()
    local h = new_reader()
    local function sitting(pages)
        for _ = 1, pages do h.page() end
        h.ts = h.ts + 7200
    end
    sitting(20)
    for _ = 1, 60 do h.page() end
    -- A look at the end of the book isn't on the way.
    h.at = 390
    h.page()
    h.ts, h.at = h.ts + 7200, 80
    sitting(30)
    h.finish()
    assert_eq(h.beat().best, { 60 * 61000, 0.05, 0.2 })
    each_case({
        { "an hour through a fifth", { 3600000, 0.05, 0.25 }, { from = 5, to = 25, read_s = 3600 } },
        { "too short", { 1700000, 0.05, 0.25 }, nil },
        { "hardly a step", { 3600000, 0.05, 0.09 }, nil },
        { "nearly the whole book", { 3600000, 0.05, 0.9 }, nil },
    }, function(row)
        local beat = beat_of(function() return 1 end)
        beat.best = row[2]
        assert_eq(heartbeat.of(beat, C).longest, row[3])
    end)
end

spec["one thing is said: the stretch, else the sitting, else neither"] = function()
    local function fast(i) return i >= 21 and i <= 25 and 1.35 or 1 end
    local function even() return 1 end
    each_case({
        { "both", fast, { 7500000, 0.05, 0.25 }, "It flew by from 50% to 63%",
            "As much text took you about 2%d%% less time there than elsewhere in “Salt”%." },
        { "the sitting", even, { 7500000, 0.05, 0.25 }, "2 hours 5 minutes in one sitting",
            "Your longest with “Salt”, from 5%% to 25%%%." },
        { "neither", even, nil, "From start to finish", "How your pace went in “Salt”%." },
    }, function(row)
        local beat = beat_of(row[2])
        beat.best = row[3]
        local screen = heartbeat.screen(beat, "Salt", function(key, values) return { key, values, 1 } end, C)
        local function text(item) return (phrases.text(item[1], item[2], nil, item[3]):gsub("\194\160", " ")
            :gsub("\226\129[\166-\169]", "")) end
        assert_eq({ text(screen.big), #screen.pic.parts }, { row[4], 40 })
        assert_eq(text(screen.says[1]):find("^" .. row[5] .. "$") ~= nil, true, text(screen.says[1]))
    end)
end

return spec
