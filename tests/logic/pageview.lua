-- SPDX-License-Identifier: AGPL-3.0-or-later
local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")
local pageview = require("readingprofile_pageview")
local schema = require("readingprofile_schema")

local C = constants.defaults

local COLUMNS = {}
for _, name in ipairs(schema.tables.page_view) do COLUMNS[name] = true end

local ENUMS = {}
for _, name in ipairs({ "entered_by", "left_by", "turn_method", "sleep_cause", "wake_cause" }) do
    ENUMS[name] = {}
    for _, value in ipairs(schema.enums["page_view." .. name]) do ENUMS[name][value] = true end
end

-- Without these a row says nothing about its time.
local ALWAYS = { "total_s", "awake_s", "asleep_s", "covered_s", "sleep_count", "touched",
    "layout_changed", "counted" }

-- What must hold for every row, whatever happened. No tolerance anywhere.
local function check_row(row, msg)
    assert_eq(type(row), "table", msg)
    for name, value in pairs(row) do
        assert_eq(COLUMNS[name], true, (msg or "") .. " unknown column " .. tostring(name))
        assert_eq(type(value) ~= "boolean", true, name)
        if type(value) == "number" and name ~= "utc_offset_min" then
            assert_eq(value >= 0 and value < math.huge, true, (msg or "") .. " " .. name)
        end
        if ENUMS[name] then assert_eq(ENUMS[name][value], true, name .. " " .. tostring(value)) end
    end
    for _, name in ipairs(ALWAYS) do assert_eq(type(row[name]), "number", name) end
    assert_eq(row.total_s, row.awake_s + row.asleep_s, msg)
    assert_eq(row.covered_s <= row.awake_s, true, (msg or "") .. " covered_s above awake_s")
    for _, name in ipairs({ "touched", "layout_changed", "counted" }) do
        assert_eq(row[name] == 0 or row[name] == 1, true, name)
    end
    if row.sleep_count == 0 then
        assert_eq(row.asleep_s, 0, msg)
        for _, name in ipairs({ "longest_sleep_s", "idle_before_sleep_s", "awake_before_sleep_s",
            "sleep_cause", "wake_cause", "suspend_setting_s", "charging_at_sleep" }) do
            assert_eq(row[name], nil, name .. " without a sleep")
        end
    else
        assert_eq(row.longest_sleep_s <= row.asleep_s, true, msg)
        assert_eq(row.idle_before_sleep_s <= row.awake_before_sleep_s, true, msg)
        assert_eq(row.awake_before_sleep_s <= row.awake_s, true, msg)
        assert_eq(type(row.sleep_cause), "string", msg)
    end
    if row.left_by == "forward" and row.touched == 0 then assert_eq(row.turn_method, "auto", msg) end
    return row
end

-- Compares only the columns named in `want`. "nil" stands for a column that must be absent.
local function check(row, want)
    check_row(row)
    for name, value in pairs(want) do
        if value == "nil" then value = nil end
        assert_eq(row[name], value, name)
    end
end

local function stats(words)
    return { words = words, chars = words * 5, sentences = 10, paragraphs = 3,
        wl_hist = { words, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
        sl_hist = { 10, 0, 0, 0, 0, 0, 0, 0 }, quotes = 4, digits = 2, punct = 20, capitals = 11,
        cjk_chars = 0, uncommon_words = 7 }
end

local function page(entered_by, n)
    return { id = n or 1, book_id = 1, layout_id = 2, start_ts = 1000000, utc_offset_min = 60,
        page = n or 1, page_count = 300, progress = 0.5, entered_by = entered_by,
        stats = stats(200), feature_version = 1 }
end

local function opened(t, entered_by)
    local pv = pageview.new()
    assert_eq(pv:open(page(entered_by or "open"), t), nil)
    return pv
end

-- A copy that can be closed to see the row so far without disturbing the original.
local function copy_of(value)
    if type(value) ~= "table" or value == C then return value end
    local copy = {}
    for k, v in pairs(value) do copy[k] = copy_of(v) end
    return setmetatable(copy, getmetatable(value))
end

return {
    ["plain forward reading"] = function()
        local pv = opened(100)
        pv:input(130, false)
        local row = pv:turn(page("forward", 2), 130, "tap")
        check(row, { id = 1, entered_by = "open", left_by = "forward", turn_method = "tap",
            touched = 1, total_s = 30, awake_s = 30, asleep_s = 0, covered_s = 0, sleep_count = 0,
            layout_changed = 0 })
        pv:input(175, false)
        row = pv:turn(page("forward", 3), 175, "swipe")
        check(row, { id = 2, entered_by = "forward", left_by = "forward", turn_method = "swipe",
            awake_s = 45 })
        row = pv:close(180)
        check(row, { id = 3, entered_by = "forward", left_by = "close", turn_method = "nil",
            touched = 0, awake_s = 5 })
        assert_eq(pv:close(190), nil)
    end,
    ["facts about the page: copied, filled in later, missing"] = function()
        -- Every page fact is copied, and nothing given is changed or kept.
        do
            local given = { id = 9, book_id = 3, layout_id = 4, start_ts = 5.5, utc_offset_min = -300,
                page = 6, page_count = 7, page_label = "xii", start_xp = "/a", end_xp = "/b",
                progress = 0.25, word_offset = 0, images = 1, tables = 0, ink_summary = "00ff", chapter_pages_left = 0, page_share = 0.5,
                feature_version = 1, entered_by = "jump", stats = stats(200), other = "ignored" }
            local before = copy_of(given)
            local pv = pageview.new()
            pv:open(given, 10)
            assert_eq(given, before)
            given.page = 99
            given.stats.words = 99
            given.stats.wl_hist[1] = 99
            local row = pv:close(12)
            check_row(row)
            for name, value in pairs(before) do
                if name == "other" then value = nil end
                if name ~= "stats" then assert_eq(row[name], value, name) end
            end
            for name, value in pairs(before.stats) do assert_eq(row[name], value, name) end
            assert_eq(row.counted, 1)
        end
        -- Update fills in later facts and ignores the rest.
        do
            local pv = pageview.new()
            local p = page("open")
            pv:open(p, 0)
            local late = { words = 0, cjk_chars = 12, images = 5 }
            pv:update({ stats = late, images = 2, tables = 1, ink_summary = "0f", page_label = "7",
                word_offset = 50, page = 88, awake_s = 1000, touched = 1, nonsense = 1 })
            pv:update(nil)
            pv:update({ stats = "broken", images = 0 / 0 })
            check(pv:close(3), { words = 0, cjk_chars = 12, uncommon_words = "nil", chars = "nil",
                counted = 1, images = 2, tables = 1, ink_summary = "0f", page_label = "7", word_offset = 50,
                page = 1, awake_s = 3, touched = 0 })
        end
        -- Without stats the page is not counted.
        do
            local pv = pageview.new()
            local p = page("open")
            p.stats = nil
            pv:open(p, 0)
            check(pv:close(1), { counted = 0, words = "nil", wl_hist = "nil", feature_version = 1 })
        end
        -- Unknown enum values are not written.
        do
            local pv = opened(0)
            pv:input(1, false)
            check(pv:turn(page("sideways"), 1, "shake"), { left_by = "nil", turn_method = "nil" })
            check(pv:close(2, "nonsense"), { entered_by = "nil", left_by = "close" })
        end
        -- Layout change.
        do
            local pv = opened(0)
            pv:cover(0, true)
            pv:layout_changed(10)
            check(pv:turn(page("rerender"), 12), { layout_changed = 1, left_by = "rerender",
                awake_s = 12, covered_s = 12, touched = 0 })
            check(pv:close(13), { layout_changed = 0 })
        end
    end,
    ["together the events fill every column"] = function()
        local pv = pageview.new()
        local p = page("forward")
        p.page_label, p.start_xp, p.end_xp, p.word_offset = "1", "/a", "/b", 10
        p.images, p.tables, p.ink_summary, p.chapter_pages_left, p.page_share = 0, 0, "00", 3, 0.5
        pv:open(p, 0)
        pv:suspend(10, { cause = "cover", suspend_setting_s = 900, charging = true })
        pv:resume(20, "cover")
        pv:input(30, false)
        local row = check_row(pv:turn(page("forward"), 30, "tap"))
        for name in pairs(COLUMNS) do assert_eq(row[name] ~= nil, true, name) end
    end,

    ["several sleeps, and views that end in one"] = function()
        -- Several sleeps on one page.
        do
            -- awake 0-40, asleep 40-1040, awake 1040-1100, asleep 1100-1400, awake 1400-1410
            local pv = opened(0)
            pv:input(10, false)
            assert_eq(pv:suspend(40, { cause = "button", suspend_setting_s = 900, charging = true }),
                { cause = "button", idle_s = 30 })
            assert_eq(pv:resume(1040, "cover"), { cause = "cover", asleep_s = 1000 })
            pv:input(1090, false)
            assert_eq(pv:suspend(1100, { cause = "cover", suspend_setting_s = 0, charging = 0 }),
                { cause = "cover", idle_s = 10 })
            assert_eq(pv:resume(1400, "button"), { cause = "button", asleep_s = 300 })
            pv:input(1410, false)
            check(pv:turn(page("forward"), 1410, "tap"), { total_s = 1410, awake_s = 110,
                asleep_s = 1300, sleep_count = 2, longest_sleep_s = 1000,
                -- the longest idle stretch belongs to the first sleep
                idle_before_sleep_s = 30, awake_before_sleep_s = 40,
                -- the rest to the last one
                sleep_cause = "cover", wake_cause = "button", suspend_setting_s = 0,
                charging_at_sleep = 0, touched = 1 })
        end
        -- The longest idle stretch may come from a later sleep.
        do
            local pv = opened(0)
            pv:suspend(5, { cause = "cover" })
            pv:resume(10, "cover")
            assert_eq(pv:suspend(80, nil), { cause = "unknown", idle_s = 70 })
            pv:resume(90, "nonsense")
            check(pv:close(95), { idle_before_sleep_s = 70, awake_before_sleep_s = 75, awake_s = 80,
                asleep_s = 15, longest_sleep_s = 10, sleep_cause = "unknown", wake_cause = "unknown",
                suspend_setting_s = "nil", charging_at_sleep = "nil" })
        end
        -- Close while asleep.
        do
            local pv = opened(0)
            pv:suspend(30, { cause = "cover" })
            pv:resume(40, "cover")
            pv:suspend(50, { cause = "button" })
            check(pv:close(150, "close"), { left_by = "sleep", wake_cause = "nil", sleep_cause = "button",
                asleep_s = 110, longest_sleep_s = 100, awake_s = 40, turn_method = "nil" })
        end
        -- Turn while asleep.
        do
            local pv = opened(0)
            pv:input(10, false)
            pv:suspend(30, { cause = "cover" })
            check(pv:turn(page("forward", 2), 130, "tap"), { left_by = "forward", awake_s = 30,
                asleep_s = 100, longest_sleep_s = 100, sleep_count = 1, wake_cause = "unknown",
                touched = 1, turn_method = "tap" })
            assert_eq(pv:resume(140, "cover"), nil, "the new page is awake")
            check(pv:close(150), { awake_s = 20, asleep_s = 0, sleep_count = 0 })
        end
    end,

    ["a sleep takes back the touch that belongs to it, and only that"] = function()
        -- Only the guarded inputs are taken back.
        do
            local pv = opened(0)
            pv:input(10, false)
            pv:input(19, false)
            pv:input(20, false)
            assert_eq(pv:suspend(20.5, {}).idle_s, 10.5)
            check(pv:close(20.5), { touched = 1, idle_before_sleep_s = 10.5, awake_before_sleep_s = 20.5 })
        end
        -- The guard takes back the touch, not the covered time.
        do
            local pv = opened(0)
            pv:input(10, false)
            pv:cover(10, true)
            pv:input(29, true)
            pv:suspend(30, {})
            check(pv:close(40), { covered_s = 20, idle_before_sleep_s = 20 })
        end
        -- Idle is 0 at a sleep that follows a wake at once.
        do
            local pv = opened(0)
            assert_eq(pv:suspend(0, {}), { cause = "unknown", idle_s = 0 })
            pv:resume(7)
            check(pv:close(7), { idle_before_sleep_s = 0, awake_before_sleep_s = 0, awake_s = 0 })
        end
    end,

    ["covered time"] = function()
        -- Covered time between inputs.
        do
            local pv = opened(0)
            pv:input(20, false)
            pv:cover(20.5, true)      -- a dictionary opened: 20.5 to 50.5
            pv:input(50, true)
            pv:cover(50.5, false)
            pv:input(60, false)
            check(pv:turn(page("forward"), 60, "tap"), { awake_s = 60, covered_s = 30 })
        end
        -- Cover is not input.
        do
            local pv = opened(0)
            pv:cover(10, true)
            pv:cover(20, false)
            assert_eq(pv:suspend(30, {}).idle_s, 30)
            check(pv:close(30), { touched = 0 })
        end
        -- Still covered at the turn, and the new page starts uncovered.
        do
            local pv = opened(0)
            pv:input(20, false)
            pv:cover(20, true)
            check(pv:turn(page("jump"), 50), { covered_s = 30 })
            check(pv:close(70), { covered_s = 0, awake_s = 20 })
        end
        -- Input says what the time before it was; cover does not.
        do
            local pv = opened(0)
            pv:input(10, true)        -- 0 to 10 was covered, whatever was believed
            pv:input(15, false)       -- 10 to 15 was not
            pv:cover(18, true)        -- 15 to 18 counted by the old state
            pv:cover(20, false)       -- 18 to 20 covered
            check(pv:close(30), { covered_s = 12, awake_s = 30 })
        end
    end,

    ["dictionary open, automatic sleep, wake, turn"] = function()
        local pv = opened(0)
        pv:input(20, false)
        pv:cover(20.5, true)
        assert_eq(pv:suspend(320.5, { cause = "software", suspend_setting_s = 300 }),
            { cause = "software", idle_s = 300.5 })
        pv:resume(1320.5, "button")
        pv:input(1330.5, true)    -- closes the dictionary
        pv:cover(1331, false)
        pv:input(1351, false)
        -- awake 320.5 + 30.5 = 351; covered 300 + 10 + 0.5 = 310.5; page time 40.5
        local row = pv:turn(page("forward"), 1351, "tap")
        check(row, { total_s = 1351, awake_s = 351, asleep_s = 1000, covered_s = 310.5,
            idle_before_sleep_s = 300.5, awake_before_sleep_s = 320.5, touched = 1 })
        -- 21 s expected, 20 s awake before the idle stretch: 1 s to go, limit 60 s
        row.entered_by = "forward"
        row.words = 80
        assert_eq(classify.page(row, 21), { kind = "uncertain", weight = 0.1 })
    end,
    ["the worked example of an uncertain page"] = function()
        -- 75 s expected, 10 s awake, then 480 s untouched, then sleep
        local pv = opened(0, "forward")
        pv:input(10, false)
        assert_eq(pv:suspend(490, { cause = "software" }).idle_s, 480)
        pv:resume(4000, "button")
        pv:input(4000, false)
        local row = pv:turn(page("forward"), 4000, "tap")
        check(row, { awake_s = 490, idle_before_sleep_s = 480, awake_before_sleep_s = 490 })
        assert_eq(classify.page(row, 75), { kind = "uncertain", weight = 0 })
        assert_eq(classify.observation(row, 75), { book_id = 1, kind = "uncertain", weight = 0,
            words = 200, session_s = 300, session_weight = 0.1 })
    end,

    ["clocks and times that can't be"] = function()
        -- A clock running backwards costs one interval.
        do
            local pv = opened(100)
            pv:input(110, false)      -- 10
            pv:input(50, false)       -- lost
            pv:input(70, false)       -- 20
            assert_eq(pv:suspend(75, {}).idle_s, 5)
            assert_eq(pv:resume(60), { cause = "unknown", asleep_s = 0 })
            pv:input(65, false)       -- 5
            check(pv:turn(page("forward"), 40, "tap"), { awake_s = 40, asleep_s = 0, total_s = 40 })
            check(pv:close(43), { awake_s = 3 })
        end
        -- A missing time adds nothing.
        do
            local pv = opened(0)
            for _, bad in ipairs({ 0 / 0, math.huge, -math.huge, "5", {} }) do pv:input(bad, false) end
            pv:input(nil, false)
            pv:input(10, false)
            check(pv:turn(page("forward"), nil, "tap"), { awake_s = 10 })
            check(pv:close(15), { awake_s = 5 })
            pv:open(page("open"), nil)
            pv:input(500, false)
            check(pv:close(501), { awake_s = 1 })
        end
        -- A negative suspend setting means off.
        do
            local pv = opened(0)
            pv:suspend(5, { cause = "software", suspend_setting_s = -1, charging = false })
            check(pv:close(6), { suspend_setting_s = 0, charging_at_sleep = 0 })
        end
    end,

    ["elapsed"] = function()
        local pv = opened(0)
        pv:input(10, false)
        assert_eq(pv:elapsed(25), { awake_s = 25, since_wake = false })
        pv:suspend(30, {})
        assert_eq(pv:elapsed(5000), { awake_s = 30, since_wake = false }, "still asleep")
        pv:resume(630)            -- exactly the limit: the sitting goes on
        assert_eq(pv:elapsed(640), { awake_s = 40, since_wake = false })
        pv:suspend(650, {})
        pv:resume(1250.25)        -- longer than the limit
        assert_eq(pv:elapsed(1250.25), { awake_s = 0, since_wake = true })
        assert_eq(pv:elapsed(1260.25), { awake_s = 10, since_wake = true })
        pv:suspend(1270.25, {})
        pv:resume(1280.25)        -- a short one after it changes nothing
        assert_eq(pv:elapsed(1285.25), { awake_s = 25, since_wake = true })
        assert_eq(pv:elapsed(3), { awake_s = 20, since_wake = true }, "clock backwards")
        pv:turn(page("forward"), 1290.25)
        assert_eq(pv:elapsed(1291.25), { awake_s = 1, since_wake = false })
    end,

    ["how a view begins and ends"] = function()
        -- Open with a view still open returns it.
        do
            local pv = opened(0)
            pv:input(4, false)
            check(pv:open(page("open", 2), 10), { id = 1, left_by = "open", awake_s = 10, turn_method = "nil" })
            pv:suspend(20, {})
            check(pv:open(page("open", 3), 30), { id = 2, asleep_s = 10, wake_cause = "unknown" })
            check(pv:close(31), { id = 3, awake_s = 1 })
        end
        -- A turn without a page ends the view and opens none.
        do
            local pv = opened(0)
            pv:input(3, false)
            check(pv:turn(nil, 3, "tap"), { left_by = "nil", turn_method = "nil", awake_s = 3 })
            assert_eq(pv:elapsed(4), nil)
            assert_eq(pv:turn("nonsense", 5), nil)
            check(pv:open(page("open"), 6) or pv:close(8), { awake_s = 2 })
        end
        -- Without an open view.
        do
            local pv = pageview.new()
            assert_eq(pv:input(1, true), nil)
            assert_eq(pv:cover(2, true), nil)
            assert_eq(pv:suspend(3, {}), nil)
            assert_eq(pv:resume(4, "button"), nil)
            assert_eq(pv:layout_changed(5), nil)
            assert_eq(pv:update({ images = 1 }), nil)
            assert_eq(pv:elapsed(6), nil)
            assert_eq(pv:close(7), nil)
            assert_eq(pv:turn(page("forward"), 8), nil, "acts as open")
            check(pv:close(10), { awake_s = 2, covered_s = 0, entered_by = "forward", images = "nil" })
            -- The time between two documents belongs to no view.
            pv:open(page("open"), 100)
            check(pv:close(101), { awake_s = 1 })
        end
        -- Back, jump and rerender.
        do
            local pv = opened(0)
            pv:input(5, false)
            check(pv:turn(page("back"), 5, "key"), { left_by = "back", turn_method = "key" })
            pv:input(9, false)
            check(pv:turn(page("jump"), 9), { entered_by = "back", left_by = "jump", turn_method = "nil" })
            check(pv:turn(page("rerender"), 12, "tap"),
                { entered_by = "jump", left_by = "rerender", turn_method = "nil", touched = 0 })
            check(pv:close(13, "close"), { entered_by = "rerender", left_by = "close" })
        end
        -- A turn nobody made is automatic, whatever was passed.
        do
            local pv = opened(0)
            check(pv:turn(page("forward"), 30), { touched = 0, turn_method = "auto" })
            check(pv:turn(page("forward"), 60, "tap"), { touched = 0, turn_method = "auto" })
            check(pv:turn(page("back"), 90), { touched = 0, turn_method = "nil" })
            pv:input(100, false)
            check(pv:turn(page("forward"), 100), { touched = 1, turn_method = "nil" })
        end
    end,

    -- Random event sequences against a plain model that keeps the whole list
    -- of events and works every number out again from the start.
    ["random events, checked after every call"] = function()
        math.randomseed(20261222)
        local random = math.random
        local moves = { "forward", "forward", "forward", "back", "jump", "rerender" }
        local causes = { "button", "cover", "software", "unknown" }
        local methods = { "tap", "swipe", "key" }

        -- One view from its log. Each entry: { op, step (>= 0), flag, forward clock t }.
        local function work_out(log, asleep_at_end)
            local want = { awake = 0, asleep = 0, covered = 0, sleeps = 0, touched = 0, layout = 0 }
            local asleep, covered = false, false
            local inputs, stretch_start, this_sleep = {}, 0, 0
            for _, e in ipairs(log) do
                local op, step, flag = e[1], e[2], e[3]
                if asleep then
                    want.asleep = want.asleep + step
                    this_sleep = this_sleep + step
                else
                    if op == "input" then covered = flag end
                    want.awake = want.awake + step
                    if covered then want.covered = want.covered + step end
                end
                if op == "layout" then want.layout = 1 end
                if not asleep then
                    if op == "input" then inputs[#inputs + 1] = want.awake end
                    if op == "cover" then covered = flag end
                    if op == "suspend" then
                        local from = stretch_start
                        for _, at in ipairs(inputs) do
                            if want.awake - at > 2 then
                                from = math.max(from, at)
                                want.touched = 1
                            end
                        end
                        inputs = {}
                        want.sleeps = want.sleeps + 1
                        want.last_idle = want.awake - from
                        if not want.idle or want.last_idle > want.idle then
                            want.idle, want.before = want.last_idle, want.awake
                        end
                        asleep, this_sleep = true, 0
                        want.longest = want.longest or 0
                    end
                elseif op == "resume" then
                    asleep, stretch_start = false, want.awake
                    want.longest = math.max(want.longest, this_sleep)
                    if this_sleep > 600 then want.base = want.awake end
                end
            end
            if asleep then want.longest = math.max(want.longest, this_sleep) end
            if #inputs > 0 then want.touched = 1 end
            assert_eq(asleep, asleep_at_end, "the test itself")
            return want
        end

        local function compare(row, want, msg)
            check_row(row, msg)
            assert_eq({ row.awake_s, row.asleep_s, row.covered_s, row.sleep_count, row.touched,
                row.layout_changed }, { want.awake, want.asleep, want.covered, want.sleeps,
                want.touched, want.layout }, msg)
            assert_eq(row.longest_sleep_s, want.longest, msg)
            assert_eq(row.idle_before_sleep_s, want.idle, msg)
            assert_eq(row.awake_before_sleep_s, want.before, msg)
        end

        local calls, views = 0, 0
        for sequence = 1, 3000 do
            -- Quarter seconds are exact in floating point, so sums are compared
            -- exactly. Every third sequence uses awkward steps instead, where
            -- the model below adds in the same order and must still agree.
            local awkward = sequence % 3 == 0
            local pv = pageview.new()
            local t = random(0, 100000) / 4
            local log, asleep, is_open = {}, false, false
            local elapsed, summed = 0, 0

            for i = 1, random(5, 40) do
                local step = random(0, 60) / 4
                if random(8) == 1 then step = random(0, 4000) / 4 end
                if awkward then step = step * 0.1 end
                if random(25) == 1 then step = -step end
                local before = t
                t = math.max(0, t + step)
                local forward = math.max(0, t - before)
                local msg = "sequence " .. sequence .. ", call " .. i
                local op = random(100)
                local row, ended
                calls = calls + 1
                if is_open then elapsed = elapsed + forward end

                local function add(name, flag)
                    if is_open then log[#log + 1] = { name, forward, flag } end
                end
                if op <= 30 then
                    local flag = random(3) == 1
                    add("input", flag)
                    assert_eq(pv:input(t, flag), nil, msg)
                elseif op <= 45 then
                    local flag = random(2) == 1
                    add("cover", flag)
                    assert_eq(pv:cover(t, flag), nil, msg)
                elseif op <= 57 then
                    add("suspend")
                    local got = pv:suspend(t, { cause = causes[random(4)], charging = random(2) == 1 })
                    assert_eq(got ~= nil, is_open and not asleep, msg)
                    if got then
                        asleep = true
                        assert_eq(got.idle_s, work_out(log, true).last_idle, msg)
                    end
                elseif op <= 72 then
                    add("resume")
                    local got = pv:resume(t, causes[random(4)])
                    assert_eq(got ~= nil, asleep, msg)
                    if got then assert_eq(got.asleep_s >= 0, true, msg) end
                    asleep = false
                elseif op <= 76 then
                    add("layout")
                    assert_eq(pv:layout_changed(t), nil, msg)
                elseif op <= 79 then
                    t = before      -- update has no time
                    if is_open then elapsed = elapsed - forward end
                    assert_eq(pv:update({ stats = stats(random(300)) }), nil, msg)
                else
                    add("end")
                    local how = random(20)
                    local next_page = page(moves[random(#moves)], i)
                    if how == 1 then
                        row = pv:close(t)
                    elseif how == 2 then
                        next_page.entered_by = "open"
                        row = pv:open(next_page, t)
                    else
                        row = pv:turn(next_page, t, methods[random(4)])
                    end
                    assert_eq(row ~= nil, is_open, msg)
                    ended = true
                    if row then
                        views = views + 1
                        summed = summed + row.total_s
                        compare(row, work_out(log, asleep), msg)
                        if how == 1 then
                            assert_eq(row.left_by, asleep and "sleep" or "close", msg)
                        else
                            assert_eq(row.left_by, next_page.entered_by, msg)
                        end
                    end
                    is_open, asleep, log = how ~= 1, false, {}
                end

                if is_open and not ended then
                    local want = work_out(log, asleep)
                    compare(copy_of(pv):close(t), want, msg)
                    assert_eq(pv:elapsed(t), { awake_s = want.awake - (want.base or 0),
                        since_wake = want.base ~= nil }, msg)
                end
                -- Views add up to the time that passed while one was open.
                local open_row = is_open and copy_of(pv):close(t)
                assert_near(summed + (open_row and open_row.total_s or 0), elapsed,
                    awkward and 1e-6 or 0, msg)
            end
        end
        assert_eq(calls > 50000 and views > 5000, true, calls .. " calls, " .. views .. " views")
    end,
    ["random nonsense never raises"] = function()
        math.randomseed(7)
        local junk = { 0 / 0, math.huge, -math.huge, -5, 0, 3, 1e300, "x", "", true, false, {},
            { cause = 5, suspend_setting_s = "a", charging = "b" }, { stats = { words = 0 / 0,
            wl_hist = 5 }, entered_by = {}, start_ts = 0 / 0 }, { stats = 4, entered_by = "forward" } }
        local names = { "open", "input", "cover", "suspend", "resume", "layout_changed", "update",
            "elapsed", "turn", "close" }
        for _ = 1, 2000 do
            local pv = pageview.new()
            pv:open(page("open"), 1)
            for _ = 1, 20 do
                local name = names[math.random(#names)]
                -- One past the end gives nil.
                local a, b, c = junk[math.random(#junk + 1)], junk[math.random(#junk + 1)],
                    junk[math.random(#junk + 1)]
                local got = pv[name](pv, a, b, c)
                if name == "open" or name == "turn" or name == "close" then
                    if got then
                        assert_eq(got.total_s, got.awake_s + got.asleep_s)
                        for column, value in pairs(got) do
                            assert_eq(COLUMNS[column], true, column)
                            assert_eq(value == value and value ~= math.huge, true, column)
                        end
                    end
                end
            end
        end
    end,
}
