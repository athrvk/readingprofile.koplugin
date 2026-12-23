-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The made-up readers, and the check of a whole export file.

Other specs can use the check:

    local validate = assert(loadfile(TEST_ROOT .. "/tests/logic/simreader.lua"))("validator")
    local problems, data = validate(text)

`text` is a complete JSON Lines file. `problems` is a list of texts, empty for
a good file. `data` is { header = {...}, tables = { [name] = list of rows } }.
It is written for made-up files, which are complete: in a real export the
recorder may have been off for a while, and some facts may be missing.
]]

local schema = require("readingprofile_schema")
local jsonl = require("readingprofile_jsonl")

local FORMAT = 1
local MAX_PROBLEMS = 50
local WL_BUCKETS, SL_BUCKETS = 16, 8

local function set(text)
    local s = {}
    for name in text:gmatch("%S+") do s[name] = true end
    return s
end

-- Columns that may be NULL. Any other column must be there in every row.
local COUNTS = "words chars sentences paragraphs wl_hist sl_hist quotes digits punct capitals cjk_chars"
local SLEEP = "longest_sleep_s idle_before_sleep_s awake_before_sleep_s sleep_cause"
local NULLABLE = {
    book = set("series series_index keywords total_words main_end_xp user_end_xp rating imported"),
    book_event = set("value"),
    toc_snapshot = {},
    layout = {},
    page_view = set("page_label end_xp word_offset wake_cause suspend_setting_s charging_at_sleep"
        .. " chapter_pages_left page_share turn_method uncommon_words images tables ink_summary " .. SLEEP .. " " .. COUNTS),
    reader_event = set("book_id page_view_id value duration_s idle_s"),
    coverage = set("value"),
    prediction = set("model_version weights_version target_xp words_left pages_left pace_s_per_word"
        .. " low_s mid_s high_s sitting_elapsed_s usual_sitting_s shown_key shown_value shown_text"
        .. " koreader_avg_time koreader_pages_left source p_stop"),
    perf = set("value_ms worst_ms value"),
}
COUNTS, SLEEP = set(COUNTS), set(SLEEP)

local FLAGS = set("layout.embedded_styles page_view.charging_at_sleep page_view.touched"
    .. " page_view.layout_changed page_view.counted prediction.visible")
-- Numbers that may be below zero.
local SIGNED = set("utc_offset_min first_seen_utc_offset_min")

-- reader_event.kind = what `value` holds, and whether there is a duration.
local COVERS = set("dictionary wikipedia translate note menu_top menu_bottom toc search footnote overlay")
local EVENT_VALUE = { highlight = "count", bookmark = "flag", link = "link", status_bar = "flag",
    night_mode = "flag", charging = "flag", wifi = "flag", frontlight = "count", warmth = "percent",
    battery = "percent", room_light = "number", sleep = "cause", wake = "cause" }
local CAUSES = set("button cover software unknown")

-- "table.column" = SQL type, "" for value columns.
local TYPES = {}
for _, sql in ipairs(schema.statements) do
    local name, columns = sql:match("^CREATE TABLE IF NOT EXISTS ([%w_]+) %((.*)%)$")
    for definition in (columns or ""):gmatch("[^,]+") do
        local column, kind = definition:match("^%s*([%w_]+)%s*(%u*)")
        TYPES[name .. "." .. column] = kind
    end
end

local ENUMS = {}
for path, values in pairs(schema.enums) do
    ENUMS[path] = {}
    for _, value in ipairs(values) do ENUMS[path][value] = true end
end

local function is_number(v)
    return type(v) == "number" and v == v and math.abs(v) < math.huge
end

local function is_whole(v)
    return is_number(v) and v % 1 == 0
end

local function sum(list)
    local total = 0
    for _, v in ipairs(list) do total = total + v end
    return total
end

local function validate(text)
    local problems = {}
    local data = { tables = {} }
    local by_id = {}
    for _, name in ipairs(schema.export_order) do data.tables[name], by_id[name] = {}, {} end

    local function problem(where, what)
        if #problems < MAX_PROBLEMS then problems[#problems + 1] = where .. ": " .. what end
    end

    -- One row on its own -------------------------------------------------------

    local function check_row(where, name, row)
        local known = { type = true }
        for _, column in ipairs(schema.tables[name]) do
            known[column] = true
            local path, value = name .. "." .. column, row[column]
            if value == nil then
                if not NULLABLE[name][column] then problem(where, "no " .. column) end
            elseif schema.json_columns[path] then
                if type(value) ~= "table" then problem(where, column .. " is not a list") end
            elseif TYPES[path] == "TEXT" then
                if type(value) ~= "string" or value == "" then problem(where, column .. " is not a text") end
            elseif TYPES[path] == "" then
                if type(value) ~= "string" and not is_number(value) then
                    problem(where, column .. " is neither a number nor a text")
                end
            elseif not is_number(value) or (TYPES[path] == "INTEGER" and value % 1 ~= 0) then
                problem(where, column .. " is not a number of the right kind")
            elseif value < 0 and not SIGNED[column] then
                problem(where, column .. " is negative")
            end
            if value ~= nil and ENUMS[path] and not ENUMS[path][value] then
                problem(where, column .. " has an unknown value")
            end
            if value ~= nil and FLAGS[path] and value ~= 0 and value ~= 1 then
                problem(where, column .. " is not 0 or 1")
            end
        end
        for column in pairs(row) do
            if not known[column] then problem(where, "unknown column " .. tostring(column)) end
        end
        if name == "book" and type(row.text_language) == "string" and not row.text_language:find("^%l%l%l?$") then
            problem(where, "text_language is not the first part of a language code")
        end
        if name ~= "page_view" then return end
        for column in pairs(COUNTS) do
            if (row[column] ~= nil) ~= (row.counted == 1) then problem(where, column .. " doesn't fit counted") end
        end
        for column, buckets in pairs({ wl_hist = WL_BUCKETS, sl_hist = SL_BUCKETS }) do
            local list = row[column]
            if type(list) == "table" then
                if #list ~= buckets then problem(where, column .. " has the wrong length") end
                for _, value in ipairs(list) do
                    if not is_whole(value) or value < 0 then problem(where, column .. " holds something else") end
                end
            end
        end
    end

    -- The file -----------------------------------------------------------------

    if type(text) ~= "string" or text:sub(-1) ~= "\n" then
        problem("file", "the last line has no line break")
        return problems, data
    end
    local position = {}
    for i, name in ipairs(schema.export_order) do position[name] = i end
    local number, table_at, last_id = 0, 0, 0
    for line in text:gmatch("([^\n]*)\n") do
        number = number + 1
        local where = "line " .. number
        local row, err = jsonl.decode(line)
        if not row then
            problem(where, err)
        elseif number == 1 then
            data.header = row
            if row.type ~= "header" then problem(where, "no header") end
            if row.format ~= FORMAT then problem(where, "wrong format") end
            if row.schema ~= schema.version then problem(where, "wrong schema") end
            if type(row.install_id) ~= "string" or not row.install_id:match("^%x+$")
                or #row.install_id ~= 32 then
                problem(where, "install_id is not 32 hex digits")
            end
            if type(row.plugin_version) ~= "string" then problem(where, "no plugin_version") end
            if not is_number(row.exported_ts) then problem(where, "no exported_ts") end
            if row.share_safe ~= false then problem(where, "share_safe is not false") end
            local truth = row.truth
            if type(truth) ~= "table" or type(truth.reader) ~= "string" or not is_number(truth.clean_wpm)
                or truth.clean_wpm <= 0 then
                problem(where, "no usable truth")
            end
        elseif not position[row.type] then
            problem(where, "unknown type")
        else
            local name = row.type
            if position[name] < table_at then problem(where, "tables out of order") end
            if position[name] ~= table_at then table_at, last_id = position[name], 0 end
            if not is_whole(row.id) or row.id <= last_id then
                problem(where, "ids are not whole and rising")
            else
                last_id = row.id
                by_id[name][row.id] = row
            end
            check_row(where .. " (" .. name .. ")", name, row)
            local rows = data.tables[name]
            rows[#rows + 1] = row
        end
    end
    -- The checks below calculate with these columns, so each part needs the last one clean.
    if not data.header then problem("file", "empty") end
    if #problems > 0 then return problems, data end

    local tables = data.tables

    -- References, times, repeated values ----------------------------------------

    for _, name in ipairs(schema.export_order) do
        for _, row in ipairs(tables[name]) do
            local where = name .. " " .. row.id
            for column, target in pairs({ book_id = "book", layout_id = "layout", page_view_id = "page_view" }) do
                if row[column] and not by_id[target][row[column]] then
                    problem(where, column .. " points nowhere")
                end
            end
            local ts = row.ts or row.start_ts or row.first_seen_ts
            if ts and ts > data.header.exported_ts then problem(where, "later than the export") end
            local offset = row.utc_offset_min or row.first_seen_utc_offset_min
            if offset and math.abs(offset) > 14 * 60 then problem(where, "impossible UTC offset") end
        end
    end
    for path in pairs(set("book.md5 layout.hash")) do
        local name, column = path:match("(.*)%.(.*)")
        local seen = {}
        for _, row in ipairs(tables[name]) do
            if seen[row[column]] then problem(name .. " " .. row.id, column .. " is not unique") end
            seen[row[column]] = true
        end
    end

    if #problems > 0 then return problems, data end

    local speeds = data.header.truth.clean_wpm_by_language
    for _, book in ipairs(tables.book) do
        if speeds ~= nil and (type(speeds) ~= "table" or not is_number(speeds[book.text_language])) then
            problem("book " .. book.id, "no true speed for its language")
        end
    end

    -- Chapters --------------------------------------------------------------------

    local toc_seen = {}
    for _, toc in ipairs(tables.toc_snapshot) do
        local where = "toc_snapshot " .. toc.id
        if toc_seen[toc.book_id] == toc.toc_hash then problem(where, "same hash twice in a row") end
        toc_seen[toc.book_id] = toc.toc_hash
        local words, page = 0, 0
        for _, item in ipairs(toc.items_json) do
            if not is_whole(item.depth) or type(item.title) ~= "string" or type(item.xp) ~= "string"
                or not is_whole(item.page) or item.page < page or not is_whole(item.words) then
                problem(where, "a broken chapter item")
                break
            end
            words, page = words + item.words, item.page
        end
        if by_id.book[toc.book_id].total_words ~= words then
            problem(where, "chapter words don't add up to total_words")
        end
    end
    for _, book in ipairs(tables.book) do
        if not toc_seen[book.id] then problem("book " .. book.id, "no toc_snapshot") end
    end

    if #problems > 0 then return problems, data end

    -- Events, gathered per page view ------------------------------------------------

    local events = {}
    for _, row in ipairs(tables.page_view) do
        events[row.id] = { sleeps = {}, wakes = {}, covered = 0, touches = 0, seen = {} }
    end
    local loose = 0 -- sleeps without a page, waiting for their wake
    for _, event in ipairs(tables.reader_event) do
        local where = "reader_event " .. event.id .. " " .. event.kind
        local kind, value = event.kind, event.value
        local want = EVENT_VALUE[kind]
        local ok
        if want == nil then ok = value == nil
        elseif want == "count" then ok = is_whole(value) and value >= 0
        elseif want == "flag" then ok = value == 0 or value == 1
        elseif want == "percent" then ok = is_whole(value) and value >= 0 and value <= 100
        elseif want == "number" then ok = is_number(value)
        elseif want == "link" then ok = value == "internal" or value == "external"
        else ok = CAUSES[value] == true end
        if not ok then problem(where, "wrong value") end
        if (event.duration_s ~= nil) ~= (COVERS[kind] == true or kind == "wake") then
            problem(where, "duration_s present or missing by mistake")
        end
        if (event.idle_s ~= nil) ~= (kind == "sleep") then
            problem(where, "idle_s present or missing by mistake")
        end
        local view = by_id.page_view[event.page_view_id]
        if not view then
            if event.book_id then problem(where, "a book but no page") end
            if kind == "sleep" then
                loose = loose + 1
            elseif kind == "wake" then
                loose = loose - 1
            else
                problem(where, "no page open")
            end
            if loose < 0 or loose > 1 then problem(where, "sleep and wake don't alternate") end
        else
            local of = events[view.id]
            if event.book_id ~= view.book_id then problem(where, "another book than its page") end
            if event.ts < view.start_ts or event.ts > view.start_ts + view.total_s then
                problem(where, "outside its page view")
            end
            if kind == "sleep" then
                if #of.sleeps ~= #of.wakes then problem(where, "asleep twice") end
                of.sleeps[#of.sleeps + 1] = event
            elseif kind == "wake" then
                of.wakes[#of.wakes + 1] = event
                local sleep = of.sleeps[#of.wakes]
                if not sleep or sleep.ts + (event.duration_s or -1) ~= event.ts then
                    problem(where, "doesn't fit its sleep")
                end
            elseif COVERS[kind] then
                of.covered = of.covered + (event.duration_s or 0)
                of.touches = of.touches + 1
            elseif kind == "highlight" or kind == "bookmark" or kind == "link" then
                of.touches = of.touches + 1
            elseif kind == "frontlight" or kind == "warmth" then
                if of.seen[kind] then problem(where, "twice on one page view") end
                of.seen[kind] = true
            end
        end
    end

    -- Page views, each on its own ------------------------------------------------------

    local contents = {} -- book, layout and page = the first view of that page
    for _, view in ipairs(tables.page_view) do
        local where = "page_view " .. view.id
        local of = events[view.id]
        if view.total_s ~= view.awake_s + view.asleep_s then problem(where, "total_s is not awake + asleep") end
        if view.covered_s > view.awake_s then problem(where, "covered longer than awake") end
        if of.covered > view.covered_s then problem(where, "events cover more than covered_s") end

        if view.page < 1 or view.page > view.page_count then problem(where, "page outside the book") end
        if view.progress ~= (view.page - 1) / view.page_count then problem(where, "wrong progress") end
        if (view.end_xp == nil) ~= (view.page == view.page_count) then
            problem(where, "end_xp must be missing on the last page, and only there")
        end

        -- Sleeps
        local slept = view.sleep_count > 0
        for column in pairs(SLEEP) do
            if (view[column] ~= nil) ~= slept then problem(where, column .. " doesn't fit sleep_count") end
        end
        if not slept and (view.asleep_s ~= 0 or view.wake_cause or view.suspend_setting_s
            or view.charging_at_sleep) then
            problem(where, "facts about a sleep without a sleep")
        end
        if #of.sleeps ~= view.sleep_count then problem(where, "sleep_count is not the number of sleep events") end
        local no_wake = view.left_by == "sleep"
        if #of.wakes ~= #of.sleeps - (no_wake and 1 or 0) then problem(where, "a wake event is missing") end
        if slept and #of.sleeps == view.sleep_count and #of.wakes <= #of.sleeps then
            local asleep, longest, idle, before = 0, 0, -1, {}
            for i, sleep in ipairs(of.sleeps) do
                local wake = of.wakes[i]
                local length = wake and (wake.duration_s or 0) or view.start_ts + view.total_s - sleep.ts
                local awake = sleep.ts - view.start_ts - asleep
                local untouched = sleep.idle_s or 0
                if untouched > awake then problem(where, "untouched longer than awake") end
                if untouched > idle then idle, before = untouched, {} end
                -- Several sleeps may tie; the contract doesn't say which one counts.
                if untouched == idle then before[awake] = true end
                asleep, longest = asleep + length, math.max(longest, length)
            end
            if asleep ~= view.asleep_s then problem(where, "asleep_s is not the sum of the sleeps") end
            if longest ~= view.longest_sleep_s then problem(where, "wrong longest_sleep_s") end
            if idle ~= view.idle_before_sleep_s then problem(where, "wrong idle_before_sleep_s") end
            if not before[view.awake_before_sleep_s] then problem(where, "wrong awake_before_sleep_s") end
            if of.sleeps[#of.sleeps].value ~= view.sleep_cause then problem(where, "wrong sleep_cause") end
            local wake = not no_wake and of.wakes[#of.wakes] or nil
            if (wake and wake.value) ~= view.wake_cause then problem(where, "wrong wake_cause") end
        end

        -- Movement
        if view.entered_by == "sleep" or view.entered_by == "close" then problem(where, "impossible entered_by") end
        if view.left_by == "open" then problem(where, "impossible left_by") end
        if of.touches > 0 and view.touched ~= 1 then problem(where, "events but no touch") end
        if view.touched == 0 and view.left_by ~= "sleep"
            and not (view.left_by == "forward" and view.turn_method == "auto") then
            problem(where, "left without a touch, and not by an automatic turn")
        end
        if view.touched == 1 and view.turn_method == "auto" then problem(where, "automatic turn with a touch") end
        if view.turn_method and view.left_by ~= "forward" and view.left_by ~= "back"
            and view.left_by ~= "jump" then
            problem(where, "turn_method without a turn")
        end
        if view.left_by == "rerender" and view.layout_changed ~= 1 then
            problem(where, "laid out again, but layout_changed is 0")
        end

        -- Text counts
        if view.counted == 0 then
            if view.uncommon_words then problem(where, "uncommon_words without a count") end
        else
            local wl, sl = view.wl_hist, view.sl_hist
            if sum(wl) ~= view.words then problem(where, "wl_hist doesn't add up to words") end
            if sum(sl) ~= view.sentences then problem(where, "sl_hist doesn't add up to sentences") end
            local letters = 0
            for length, count in ipairs(wl) do letters = letters + length * count end
            if view.chars < letters + view.cjk_chars + view.quotes + view.punct then
                problem(where, "chars is too small")
            end
            if view.digits + view.capitals > view.chars then problem(where, "more digits and capitals than chars") end
            local units = view.words + view.cjk_chars
            if view.sentences > units or view.paragraphs > view.sentences or (units > 0) ~= (view.sentences > 0) then
                problem(where, "sentences or paragraphs don't fit the words")
            end
            if (view.uncommon_words or 0) > view.words then problem(where, "too many uncommon words") end

            -- The same page holds the same text.
            local key = view.book_id .. "/" .. view.layout_id .. "/" .. view.page
            local first = contents[key] or view
            contents[key] = first
            for column in pairs(COUNTS) do
                if jsonl.encode({ first[column] }) ~= jsonl.encode({ view[column] }) then
                    problem(where, column .. " differs from the last time on this page")
                end
            end
            if first.start_xp ~= view.start_xp or first.end_xp ~= view.end_xp then
                problem(where, "another place than the last time on this page")
            end
        end
        if view.ink_summary and #view.ink_summary ~= 20 then
            problem(where, "ink_summary is not 20 bytes")
        end
    end

    -- Page views, one after the other ----------------------------------------------------

    local opened, closed = {}, {} -- book/ts = true
    for _, event in ipairs(tables.book_event) do
        local where = "book_event " .. event.id .. " " .. event.kind
        local key = event.book_id .. "/" .. event.ts
        if event.kind == "open" then opened[key] = true end
        if event.kind == "close" then closed[key] = true end
        local counts = event.kind == "highlights" or event.kind == "notes"
        if event.kind == "status" then
            if not set("reading complete abandoned")[event.value] then problem(where, "wrong value") end
        elseif counts or event.kind == "dom_version" then
            if not is_whole(event.value) then problem(where, "wrong value") end
        elseif event.value ~= nil then
            problem(where, "wrong value")
        end
    end

    local previous
    local function check_end(view)
        if view.left_by ~= "close" and view.left_by ~= "sleep" then
            problem("page_view " .. view.id, "the book was never closed")
        elseif not closed[view.book_id .. "/" .. (view.start_ts + view.total_s)] then
            problem("page_view " .. view.id, "no close event")
        end
    end
    for _, view in ipairs(tables.page_view) do
        local where = "page_view " .. view.id
        local previous_end = previous and previous.start_ts + previous.total_s
        if view.entered_by == "open" then
            if previous then
                check_end(previous)
                if view.start_ts < previous_end then problem(where, "starts before the last one ended") end
            end
            if not opened[view.book_id .. "/" .. view.start_ts] then problem(where, "no open event") end
        elseif not previous then
            problem(where, "the first view isn't entered by open")
        else
            if previous.left_by ~= view.entered_by then problem(where, "entered_by isn't the last left_by") end
            if previous.book_id ~= view.book_id then problem(where, "another book without opening it") end
            if previous_end ~= view.start_ts then problem(where, "doesn't start where the last one ended") end
            if view.entered_by == "rerender" then
                if previous.layout_id == view.layout_id then problem(where, "laid out again in the same layout") end
            else
                if previous.layout_id ~= view.layout_id or previous.page_count ~= view.page_count then
                    problem(where, "another layout without a rerender")
                end
                local step = view.page - previous.page
                local want = ({ forward = 1, back = -1 })[view.entered_by]
                if want and step ~= want then problem(where, "not the next page") end
                if not want and math.abs(step) < 2 then problem(where, "a jump to the next page") end
                if view.entered_by == "forward" then
                    if previous.end_xp ~= view.start_xp then problem(where, "start_xp isn't the last end_xp") end
                    if previous.counted == 1 and previous.word_offset and view.word_offset
                        and previous.word_offset + previous.words + previous.cjk_chars ~= view.word_offset then
                        problem(where, "wrong word_offset")
                    end
                end
            end
        end
        previous = view
    end
    if previous then check_end(previous) end
    -- A page that a chapter starts on has the chapter's position and word offset.
    for _, toc in ipairs(tables.toc_snapshot) do
        local starts, words = {}, 0
        for _, item in ipairs(toc.items_json) do
            starts[item.xp] = words
            words = words + item.words
        end
        for _, view in ipairs(tables.page_view) do
            local offset = view.book_id == toc.book_id and starts[view.start_xp]
            if offset and view.word_offset and view.word_offset ~= offset then
                problem("page_view " .. view.id, "word_offset doesn't fit the chapter list")
            end
        end
    end
    return problems, data
end

if ... == "validator" then return validate end

-- Tests ------------------------------------------------------------------------------

local simreader = require("tools.simreader")
local constants = require("readingprofile_constants")
local C = constants.defaults

local READERS = { "steady", "distracted", "weekend", "speeding", "sleepy", "bilingual" }
local FIXTURES = TEST_ROOT .. "/tests/fixtures/readers/"

local function read(path)
    local file = assert(io.open(path, "rb"))
    local text = file:read("*a")
    file:close()
    return text
end

local function text_of(options)
    return table.concat(simreader.lines(options), "\n") .. "\n"
end

local cache = {}
local function load(reader, seed, books, days, script)
    local key = table.concat({ reader, seed, books, days, script or "latin" }, " ")
    if not cache[key] then
        local text = text_of({ reader = reader, seed = seed, books = books, days = days, script = script })
        local problems, data = validate(text)
        assert_eq(problems, {}, key)
        cache[key] = { text = text, data = data }
    end
    return cache[key].data, cache[key].text
end

local function units(view)
    return view.counted == 1 and view.words + view.cjk_chars or 0
end

-- Nothing in the row says the reading was disturbed. Uses the row alone.
local function undisturbed(view)
    local n = units(view)
    if n == 0 or view.touched ~= 1 or view.layout_changed ~= 0 or view.covered_s > 0 or view.sleep_count > 0
        or view.left_by ~= "forward" or not (view.entered_by == "forward" or view.entered_by == "open") then
        return false
    end
    local expected = n * 60 / C.FIRST_SPEED_WPM + C.TURN_COST_S
    return n * 60 / view.awake_s <= C.MAX_READING_WPM
        and view.awake_s <= math.min(C.PAUSE_CAP_MAX_S, C.PAUSE_CAP_FACTOR * expected)
end

local function measured_wpm(views, filter)
    local n, seconds, pages = 0, 0, 0
    for _, view in ipairs(views) do
        if undisturbed(view) and (not filter or filter(view)) then
            n, seconds, pages = n + units(view), seconds + view.awake_s - C.TURN_COST_S, pages + 1
        end
    end
    return n * 60 / seconds, pages
end

local function count(rows, matches)
    local n = 0
    for _, row in ipairs(rows) do
        if matches(row) then n = n + 1 end
    end
    return n
end

-- text_language of every book, by id. Counts that a language can't have are refused.
local function check_languages(data)
    local languages = {}
    for _, book in ipairs(data.tables.book) do languages[book.id] = book.text_language end
    for _, view in ipairs(data.tables.page_view) do
        if languages[view.book_id] == "hi" then -- no capital letters, and no list of common words
            assert_eq(view.capitals or 0, 0)
            assert_eq(view.uncommon_words, nil)
        end
    end
    return languages
end

local function check_behaviour(data, message)
    local views = data.tables.page_view
    local function has(matches, what)
        assert_eq(count(views, matches) > 0, true, message .. ": " .. what)
    end
    has(function(v)
        return v.entered_by == "forward" and v.left_by == "forward" and units(v) > 0
            and units(v) * 60 / v.awake_s > C.MAX_READING_WPM
    end, "flips")
    has(function(v) return v.entered_by == "back" end, "back turns")
    has(function(v) return v.entered_by == "jump" end, "jumps")
    has(function(v) return v.entered_by == "rerender" end, "new layouts")
    has(function(v) return v.touched == 0 and v.left_by == "forward" end, "automatic turns")
    has(function(v) return v.counted == 1 and units(v) == 0 end, "pages without text")
    has(function(v) return v.sleep_count > 0 end, "sleeps")
    has(undisturbed, "read pages")
    assert_eq(count(data.tables.prediction, function(p)
        return p.kind == "koreader_chapter" and p.koreader_avg_time ~= nil
    end) > 0, true, message .. ": KOReader's estimates")
end

-- Changes one row of a good file and returns what the check says about it.
local function broken(change)
    local _, text = load("distracted", 3, 2, 4)
    local header, rows = nil, {}
    local by_table = {}
    for line in text:gmatch("([^\n]*)\n") do
        local row = assert(jsonl.decode(line))
        if not header then
            header = row
        else
            rows[#rows + 1] = row
            by_table[row.type] = by_table[row.type] or {}
            table.insert(by_table[row.type], row)
        end
    end
    change(by_table, header, rows)
    local out = { jsonl.encode(header) }
    for _, row in ipairs(rows) do out[#out + 1] = jsonl.encode(row) end
    return validate(table.concat(out, "\n") .. "\n")
end

local function first(rows, matches)
    for i, row in ipairs(rows) do
        if matches(row, rows[i + 1]) then return row, i end
    end
    error("no row to break", 2)
end

local function slept(v) return v.sleep_count > 0 and v.left_by ~= "sleep" end
local function counted(v) return v.counted == 1 and v.words > 0 end
local function moved(v, following) return v.left_by == "forward" and following and v.word_offset end

local DAMAGE = {
    ["header type"] = function(_, header) header.type = "head" end,
    ["header format"] = function(_, header) header.format = 2 end,
    ["truth"] = function(_, header) header.truth.clean_wpm = nil end,
    ["install id"] = function(_, header) header.install_id = "abc" end,
    ["unknown table"] = function(t) t.book[1].type = "shelf" end,
    ["unknown column"] = function(t) t.page_view[5].mood = 1 end,
    ["missing column"] = function(t) t.page_view[5].touched = nil end,
    ["boolean flag"] = function(t) t.page_view[5].touched = true end,
    ["flag of 2"] = function(t) t.page_view[5].layout_changed = 2 end,
    ["number as text"] = function(t) t.page_view[5].awake_s = "12" end,
    ["fraction in a whole column"] = function(t) t.page_view[5].page = 1.5 end,
    ["negative time"] = function(t) t.page_view[5].covered_s = -1 end,
    ["unknown enum value"] = function(t) t.page_view[5].left_by = "teleport" end,
    ["id used twice"] = function(t) t.page_view[5].id = t.page_view[4].id end,
    ["table order"] = function(_, _, rows) rows[1], rows[#rows] = rows[#rows], rows[1] end,
    ["book that isn't there"] = function(t) t.page_view[5].book_id = 99 end,
    ["layout that isn't there"] = function(t) t.page_view[5].layout_id = 99 end,
    ["page view that isn't there"] = function(t)
        first(t.reader_event, function(e) return e.page_view_id end).page_view_id = 9999
    end,
    ["event on another page"] = function(t)
        local e = first(t.reader_event, function(e) return e.page_view_id end)
        e.page_view_id = e.page_view_id + 5
    end,
    ["md5 used twice"] = function(t) t.book[2].md5 = t.book[1].md5 end,
    ["total time"] = function(t) t.page_view[5].total_s = t.page_view[5].total_s + 0.125 end,
    ["covered too long"] = function(t) t.page_view[5].covered_s = t.page_view[5].awake_s + 1 end,
    ["covered too short"] = function(t) first(t.page_view, function(v) return v.covered_s > 0 end).covered_s = 0 end,
    ["asleep time"] = function(t)
        local v = first(t.page_view, slept)
        v.asleep_s, v.awake_s = v.asleep_s + 1, v.awake_s - 1
    end,
    ["sleep count"] = function(t) local v = first(t.page_view, slept) v.sleep_count = v.sleep_count + 1 end,
    ["longest sleep"] = function(t) local v = first(t.page_view, slept) v.longest_sleep_s = v.longest_sleep_s + 1 end,
    ["idle before sleep"] = function(t)
        local v = first(t.page_view, slept)
        v.idle_before_sleep_s = v.idle_before_sleep_s + 1
    end,
    ["awake before sleep"] = function(t)
        local v = first(t.page_view, slept)
        v.awake_before_sleep_s = v.awake_before_sleep_s + 1
    end,
    ["sleep cause"] = function(t) first(t.page_view, slept).sleep_cause = "unknown" end,
    ["wake cause"] = function(t) first(t.page_view, slept).wake_cause = "unknown" end,
    ["sleep event lost"] = function(t, _, rows)
        local e = first(t.reader_event, function(e) return e.kind == "sleep" and e.page_view_id end)
        for i, row in ipairs(rows) do
            if row == e then table.remove(rows, i) break end
        end
    end,
    ["wake length"] = function(t)
        local e = first(t.reader_event, function(e) return e.kind == "wake" and e.page_view_id end)
        e.duration_s = e.duration_s + 1
    end,
    ["event value"] = function(t)
        first(t.reader_event, function(e) return e.kind == "battery" end).value = 101
    end,
    ["looked-up word"] = function(t)
        first(t.reader_event, function(e) return COVERS[e.kind] end).value = "word"
    end,
    ["event length"] = function(t)
        first(t.reader_event, function(e) return COVERS[e.kind] end).duration_s = nil
    end,
    ["idle time of a sleep event"] = function(t)
        first(t.reader_event, function(e) return e.kind == "sleep" and e.page_view_id end).idle_s = nil
    end,
    ["no length of a wake"] = function(t)
        first(t.reader_event, function(e) return e.kind == "wake" and e.page_view_id end).duration_s = nil
    end,
    ["left_by and entered_by"] = function(t) first(t.page_view, moved).left_by = "back" end,
    ["page skipped"] = function(t)
        local _, i = first(t.page_view, moved)
        local v = t.page_view[i + 1]
        v.page = v.page + 1
        v.progress = (v.page - 1) / v.page_count
    end,
    ["progress"] = function(t) t.page_view[5].progress = 0.5 end,
    ["place"] = function(t) local _, i = first(t.page_view, moved) t.page_view[i + 1].start_xp = "/body" end,
    ["end of the document"] = function(t) first(t.page_view, moved).end_xp = nil end,
    ["word offset"] = function(t)
        local _, i = first(t.page_view, moved)
        local v = t.page_view[i + 1]
        v.word_offset = v.word_offset + 1
    end,
    ["start time"] = function(t) local _, i = first(t.page_view, moved) t.page_view[i + 1].start_ts = 1 end,
    ["automatic turn with a touch"] = function(t)
        first(t.page_view, function(v) return v.turn_method == "auto" end).touched = 1
    end,
    ["rerender without a change"] = function(t)
        first(t.page_view, function(v) return v.left_by == "rerender" end).layout_changed = 0
    end,
    ["word lengths"] = function(t) local h = first(t.page_view, counted).wl_hist h[4] = h[4] + 1 end,
    ["sentence lengths"] = function(t) local h = first(t.page_view, counted).sl_hist h[4] = h[4] + 1 end,
    ["short histogram"] = function(t) table.remove(first(t.page_view, counted).sl_hist) end,
    ["too few chars"] = function(t) first(t.page_view, counted).chars = 10 end,
    ["counts on an uncounted page"] = function(t) first(t.page_view, counted).counted = 0 end,
    ["other text on the same page"] = function(t)
        local v = first(t.page_view, function(v) return v.entered_by == "back" and counted(v) end)
        v.chars = v.chars + 1
    end,
    ["chapter words"] = function(t) local item = t.toc_snapshot[1].items_json[2] item.words = item.words + 1 end,
    ["language code"] = function(t) t.book[1].text_language = "en-US" end,
    ["no language"] = function(t) t.book[1].text_language = nil end,
    ["language without a speed"] = function(_, header) header.truth.clean_wpm_by_language = { fr = 200 } end,
    ["total words"] = function(t) t.book[1].total_words = t.book[1].total_words + 1 end,
    ["open event lost"] = function(t) first(t.book_event, function(e) return e.kind == "open" end).kind = "close" end,
    ["close event lost"] = function(t) first(t.book_event, function(e) return e.kind == "close" end).ts = 1 end,
    ["row after the export"] = function(t, header) t.coverage[#t.coverage].ts = header.exported_ts + 1 end,
}

return {
    ["every reader and seed gives a valid file"] = function()
        for _, reader in ipairs(READERS) do
            load(reader, 1, 2, 8)
            load(reader, 5, 1, 1)
        end
    end,
    ["the check finds every kind of damage"] = function()
        assert_eq(broken(function() end), {})
        for name, change in pairs(DAMAGE) do
            assert_eq(#broken(change) > 0, true, "not found: " .. name)
        end
        -- The page number breaks other rules first; the movement must be noticed too.
        assert_eq(table.concat(broken(DAMAGE["page skipped"]), "\n"):find("not the next page", 1, true) ~= nil, true)
        local _, text = load("distracted", 3, 2, 4)
        assert_eq(#validate("") > 0, true)
        assert_eq(#validate(text:sub(1, -2)) > 0, true)
        assert_eq(#validate(text .. "{\n") > 0, true)
        assert_eq(#validate("\239\187\191" .. text) > 0, true)
    end,
    ["same seed, same bytes"] = function()
        for _, reader in ipairs(READERS) do
            local options = { reader = reader, seed = 9, books = 2, days = 8 }
            local text = text_of(options)
            assert_eq(text_of(options) == text, true, reader)
            options.seed = 10
            assert_eq(text_of(options) == text, false, reader)
        end
    end,
    ["undisturbed pages of the steady reader give the true speed within 2%"] = function()
        for seed = 1, 4 do
            local data = load("steady", seed, 3, 20)
            local truth = data.header.truth.clean_wpm
            local wpm, pages = measured_wpm(data.tables.page_view)
            assert_eq(pages > 100, true, "pages")
            assert_near(wpm / truth, 1, 0.02, "seed " .. seed)
            -- A model that never learns must not look right by luck.
            assert_eq(math.abs(truth / C.FIRST_SPEED_WPM - 1) > 0.1, true)
        end
    end,
    ["cjk: the text is in cjk_chars, and the true speed is still in units"] = function()
        for seed = 1, 2 do
            local data = load("steady", seed, 3, 20, "cjk")
            local words, chars = 0, 0
            for _, view in ipairs(data.tables.page_view) do
                assert_eq(view.uncommon_words, nil)
                words, chars = words + (view.words or 0), chars + (view.cjk_chars or 0)
            end
            assert_eq(words > 0 and words < chars * 0.05, true, words .. " words, " .. chars .. " characters")
            for _, book in ipairs(data.tables.book) do
                assert_eq(book.language, "ja")
                assert_eq(book.text_language, "ja")
            end
            assert_eq(data.header.truth.script, "cjk")
            local wpm, pages = measured_wpm(data.tables.page_view)
            assert_eq(pages > 100, true)
            assert_near(wpm / data.header.truth.clean_wpm, 1, 0.02, "seed " .. seed)
        end
        for _, reader in ipairs(READERS) do
            if reader ~= "bilingual" then check_behaviour(load(reader, 1, 2, 8, "cjk"), reader .. " cjk") end
        end
    end,
    ["bilingual: books in turn, and both true speeds come back within 2%"] = function()
        for seed = 1, 3 do
            local data = load("bilingual", seed, 4, 28)
            local truth, languages = data.header.truth, check_languages(data)
            assert_eq(languages, { "en", "hi", "en", "hi" })
            assert_eq(truth.clean_wpm_by_language, { en = 300, hi = 110 })
            assert_eq(truth.clean_wpm > 110 and truth.clean_wpm < 300, true)
            assert_near(measured_wpm(data.tables.page_view) / truth.clean_wpm, 1, 0.02, "seed " .. seed)
            for language, wpm in pairs(truth.clean_wpm_by_language) do
                local measured, pages = measured_wpm(data.tables.page_view, function(v)
                    return languages[v.book_id] == language
                end)
                assert_eq(pages > 100, true, language .. ": " .. pages .. " pages")
                assert_near(measured / wpm, 1, 0.02, language .. " seed " .. seed)
            end
        end
    end,
    ["distracted: long pauses, and sleeps in the middle of them"] = function()
        for seed = 1, 4 do
            local views = load("distracted", seed, 2, 8).tables.page_view
            assert_eq(count(views, function(v) return v.awake_s > C.PAUSE_CAP_MAX_S end) > 2, true)
            assert_eq(count(views, function(v) return v.sleep_cause == "software" end) > 0, true)
        end
    end,
    ["speeding: the pace changes in the middle of the book"] = function()
        for seed = 1, 4 do
            local data = load("speeding", seed, 3, 20)
            local truth, totals = data.header.truth, {}
            for _, book in ipairs(data.tables.book) do totals[book.id] = book.total_words end
            local function part(late)
                return measured_wpm(data.tables.page_view, function(v)
                    return v.word_offset
                        and (v.word_offset >= totals[v.book_id] * truth.pace_change_progress) == late
                end)
            end
            assert_near(part(false) / truth.clean_wpm_before, 1, 0.05)
            assert_near(part(true) / truth.clean_wpm_after, 1, 0.05)
            assert_eq(truth.clean_wpm_after / truth.clean_wpm_before > 1.3, true)
            assert_eq(truth.clean_wpm > truth.clean_wpm_before and truth.clean_wpm < truth.clean_wpm_after, true)
        end
    end,
    ["sleepy: the device sleeps while a page is being read"] = function()
        for seed = 1, 4 do
            local data = load("sleepy", seed, 2, 8)
            local setting = data.header.truth.suspend_setting_s
            local views = data.tables.page_view
            local n = count(views, function(v)
                return v.suspend_setting_s == setting and v.sleep_cause == "software"
                    and v.idle_before_sleep_s == setting
            end)
            assert_eq(n > #views / 4, true, n .. " of " .. #views)
        end
    end,
    ["titles and authors are obviously made up"] = function()
        for _, book in ipairs(load("steady", 6, 4, 15).tables.book) do
            assert_eq(book.title:find("^Made%-up Book %d+$") ~= nil, true)
            assert_eq(book.authors:find("^Invented Author %d+$") ~= nil, true)
        end
    end,
    ["wrong options are refused"] = function()
        for name, args in pairs({
            ["no options"] = {},
            ["unknown reader"] = { "--reader", "lazy", "--out", "x" },
            ["no reader"] = { "--out", "x" },
            ["no file"] = { "--reader", "steady" },
            ["unknown option"] = { "--reader", "steady", "--out", "x", "--speed", "3" },
            ["no value"] = { "--reader", "steady", "--out" },
            ["books not a number"] = { "--reader", "steady", "--out", "x", "--books", "two" },
            ["no books"] = { "--reader", "steady", "--out", "x", "--books", "0" },
            ["half a day"] = { "--reader", "steady", "--out", "x", "--days", "1.5" },
            ["negative seed"] = { "--reader", "steady", "--out", "x", "--seed", "-1" },
            ["unknown script"] = { "--reader", "steady", "--out", "x", "--script", "runes" },
            ["script of a bilingual reader"] = { "--reader", "bilingual", "--out", "x", "--script", "cjk" },
            ["too many books"] = { "--reader", "steady", "--out", "x", "--books", "100", "--days", "1" },
        }) do
            local ok, err = simreader.main(args)
            assert_eq(ok, nil, name)
            assert_eq(type(err), "string", name)
        end
    end,
    ["fixtures: valid, small, and made by the noted commands"] = function()
        local seen = {}
        for command in read(FIXTURES .. "README.md"):gmatch("luajit tools/simreader%.lua ([^\r\n]+)") do
            local args, name = {}, nil
            for word in command:gmatch("%S+") do args[#args + 1] = word end
            for i, word in ipairs(args) do
                if word == "--out" then
                    name = args[i + 1]:match("^tests/fixtures/readers/([%w_]+%.jsonl)$")
                    args[i + 1] = os.tmpname()
                    seen[name] = args[i + 1]
                end
            end
            assert(simreader.main(args))
            local made = read(seen[name])
            os.remove(seen[name])
            local text = read(FIXTURES .. name)
            assert_eq(made == text, true, name .. " differs from its command")
            assert_eq(#text <= 200000, true, name .. " has " .. #text .. " bytes")
            local problems, data = validate(text)
            assert_eq(problems, {}, name)
            assert_eq(#data.tables.book, name == "bilingual.jsonl" and 3 or 2, name)
            check_behaviour(data, name)
            if name == "bilingual.jsonl" then
                local languages, read_units = check_languages(data), { en = 0, hi = 0 }
                for _, view in ipairs(data.tables.page_view) do
                    if undisturbed(view) then
                        local language = languages[view.book_id]
                        read_units[language] = read_units[language] + units(view)
                    end
                end
                for language, wpm in pairs(data.header.truth.clean_wpm_by_language) do
                    assert_eq(read_units[language] >= 1000, true, language .. ": " .. read_units[language])
                    assert_near(measured_wpm(data.tables.page_view, function(v)
                        return languages[v.book_id] == language
                    end) / wpm, 1, 0.02, name .. " " .. language)
                end
            end
            if name == "steady.jsonl" then
                assert_near(measured_wpm(data.tables.page_view) / data.header.truth.clean_wpm, 1, 0.02)
            end
        end
        for _, reader in ipairs(READERS) do
            assert_eq(seen[reader .. ".jsonl"] ~= nil, true, "no fixture for " .. reader)
        end
    end,
}
