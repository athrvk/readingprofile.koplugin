-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Replays a saved reading history through the models and scores them.

    luajit tools/replay.lua --in file.jsonl [--models speed,path/to/other.lua]
        [--set NAME=value]... [--params file.json]... [--report text|json]

Many readers: several files, or a folder with .jsonl files. Parts can run side
by side; merging their reports gives exactly what one run would have given.

    luajit tools/replay.lua --in folder
    for n in 1 2 3 4; do
        luajit tools/replay.lua --in folder --part $n/4 --report json > part$n.json &
    done; wait
    luajit tools/replay.lua --merge part1.json part2.json part3.json part4.json

A history file (.sqlite3) needs KOReader's own LuaJIT, started in its folder:

    cd "$KOREADER_DIR" && ./luajit /full/path/tools/replay.lua --in /full/path/file.sqlite3

--models  Names: `speed` is readingprofile_speedmodel.lua, `panel` all of them together, `x` is
          readingprofile_x.lua. Or paths. The two baselines are always there.
          Default: speed, if it exists.
--set     Another value for a constant (readingprofile_constants.lua).
--params  Weights for one model, one JSON object: { "model": NAME,
          "weights_version": n, "feature_version": n, "params": { ... } }.
          Models with tensors can't be given this way.

WHAT IS ASKED. When a page appears, every model is asked how long it takes

    chapter end   to the next chapter: the first item of the chapter list, of
                  a level that isn't ignored, that starts after this page. If
                  there is none, to the end of the book. The words left run
                  from the start of the page on screen.
    5, 15, 30,    to a place N units further on. N = minutes / the reader's
    60 min        average pace over all pages before this one, in any book
                  of the same language, together with 1,000 units at 240 a minute, so that the first
                  pages don't decide alone. N takes ABOUT that long. It is
                  never worked out from what came later, and is the same for
                  every model. A place beyond the end of the book isn't asked.
    chapter start the chapter end question again, only at the moments where
                  the file holds KOReader's own estimate, with that beside it:
                  its seconds per page x its pages left, as KOReader shows it.

A question uses only what was known when the page appeared: earlier page
views, the chapter list with an earlier time, and the place, units and page
count of the page itself. Two facts of the text (total words, words in each
chapter) may have been counted a little later; the file doesn't say when.
Page turns left are an estimate: words left x page count / total words.

WHAT HAPPENED. The wall-clock time from then until

    chapter end   the first page at or after that place appears; for the end
                  of the book, until KOReader reported the end.
    minutes       the reader gets to the place. It is mostly inside a page:
                  the time on that page is split by units.

It counts only if the reader got there in the same sitting. Not scored:

    sitting ended first     which also means: long times are scored less often
                            if they were slow. No score can repair that.
    text was skipped        the place was passed, but part of the text before
                            it was jumped over or flipped past
    page was flipped past   the page with the question was left faster than
                            anyone reads (classify.fastest_s; pages with fewer
                            than 40 units are never called that)
    clock was changed, place unknown

So flipping ahead past the end and coming back isn't an arrival: the end counts
once the text before it was read. Such a detour is part of the time.

THE SCORES. Error = estimate - what happened. Below zero is early: the
estimate said the end would come sooner than it did.

    median error   of the errors without their sign
    of true time   median of the errors as a share of the true time; only for
                   chapters, as the other questions have a fixed length
    within 5 min   share of errors up to 300 s
    bias           median of the errors with their sign
    in range       share of outcomes from low_s to high_s; 80% is the aim
    range width    median; a range that is always right may just be wide

A model that gives no estimate misses: its error counts as endless and as out
of range. Only the bias leaves it out.

THE BASELINES
    baseline       seconds over units, of all pages so far in the language
    book average   the same for the book alone, together with
                   NEW_BOOK_PRIOR_WORDS units at the pace of the baseline. The
                   one to beat, since books differ.

MANY READERS. Every reader counts once, however much they read, and only where
something of theirs was scored. Shown per question and model:

    median error, of true time, bias, in range, range width
                   the median over readers of each reader's own figure
    worst tenth    a tenth of the readers (at least one) have a median error
                   of this or more
    best in        readers for whom this model has the smallest median error;
                   a draw counts for each

The json holds every reader's own report too.

With books in several languages, every question has its total and then a line
for each language. The baseline and the horizons keep one average per language.
Models are told a book's language before its first page: book.text_language, or
the first part of book.language.

--set and --params change the models, never the questions, the scoring or the
baseline. Those always use the default constants, so two runs can be compared.
Neighbouring predictions share most of their outcome: "sittings" says how much
independent evidence there is.

As a module:

    local replay = require("tools.replay")
    replay.load(path) -> data | nil, err
    replay.run(data, { models = { { name, module, params } }, C, trace }) -> report
    replay.summary(reports) -> summary
    replay.text(report or summary) -> string
    replay.main(args, print) -> true | nil, err
    replay.baseline

data = { header, tables = { [name] = rows } }. With `trace`, the report also
holds every single prediction. run raises an error if a model misbehaves.
]]

local as_module = ... == "tools.replay"
if not as_module then
    local root = arg[0]:match("^(.*)/tools/[^/]+$") or (arg[0]:match("^tools/") and ".") or ".."
    package.path = root .. "/?.lua;" .. package.path
end

local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")
local jsonl = require("readingprofile_jsonl")
local page_steps = require("tools.page_steps")
local schema = require("readingprofile_schema")
local textstats = require("readingprofile_textstats")

local FORMAT = 1
local HORIZONS_MIN = { 5, 15, 30, 60 }
local CLOSE_S = 300
-- The book's word count and a page's own may differ by a word cut at a page break.
local SLACK_UNITS = 2
-- Pages with less text than this are never called flipped past.
local FEW_UNITS = 40
-- Questions, outcomes and the baseline never use anything else.
local RULES = constants.defaults

-- What a replay needs. Other tables are read past.
local NEEDED = { book = true, layout = true, toc_snapshot = true, book_event = true, coverage = true,
    page_view = true, prediction = true }

-- Large columns nothing here reads: a year of reading should fit in memory.
local HEAVY = { "wl_hist", "sl_hist", "ink_summary", "start_xp", "page_label" }

local REASONS = {
    sitting_ended = "sitting ended first",
    skipped = "text was skipped",
    flipped = "page was flipped past",
    clock = "clock was changed",
    place = "place unknown",
    no_place = "place on the page not known yet",
    not_counted = "words not counted",
    no_chapter_list = "no chapter list yet",
    nothing_left = "nothing left to read",
    book_ends = "book ends sooner",
}

-- The group of the books without a language.
local UNKNOWN = "unknown"

local TITLES = { chapter = "chapter end", chapter_start = "chapter start" }

local function number(value)
    if type(value) == "number" and value == value and math.abs(value) < math.huge then return value end
end

local function median(list)
    local n = #list
    if n == 0 then return nil end
    table.sort(list)
    if n % 2 == 1 then return list[(n + 1) / 2] end
    return (list[n / 2] + list[n / 2 + 1]) / 2
end

local replay = {}

-- Reading files ------------------------------------------------------------------------

local SHARE_SAFE = "this is a share-safe export: it has no word counts, places or exact times, so there is"
    .. " nothing to replay. Export again without the share-safe option."

local function empty_tables()
    local tables = {}
    for name in pairs(NEEDED) do tables[name] = {} end
    return tables
end

local function load_lines(file)
    local header
    local tables = empty_tables()
    local n = 0
    for line in file:lines() do
        n = n + 1
        local row, err = jsonl.decode(line)
        if not row then return nil, "line " .. n .. " can't be read: " .. tostring(err) end
        if row.type == "header" then
            if header then return nil, "line " .. n .. " is a second header" end
            if not number(row.format) or row.format > FORMAT then return nil, "unknown file format" end
            -- An older one only lacks columns.
            if not number(row.schema) or row.schema > schema.version then return nil, "unknown schema version" end
            if row.share_safe then return nil, SHARE_SAFE end
            header = row
        elseif not header then
            return nil, "this isn't an export: line 1 is no header"
        elseif not schema.tables[row.type] then
            return nil, "line " .. n .. " belongs to no known table"
        elseif NEEDED[row.type] then
            local rows = tables[row.type]
            for _, column in ipairs(HEAVY) do row[column] = nil end
            rows[#rows + 1] = row
        end
    end
    if not header then return nil, "the file is empty" end
    return { header = header, tables = tables }
end

local function load_database(path)
    -- KOReader's libraries are found only from its own folder.
    -- Loading them prints a log, which would end up in the report.
    local real_print = print
    rawset(_G, "print", function() end)
    local probe = io.open("setupkoenv.lua")
    if probe then
        probe:close()
        pcall(require, "setupkoenv")
    end
    local found, SQ3 = pcall(require, "lua-ljsqlite3/init")
    rawset(_G, "print", real_print)
    if not found then
        return nil, "reading a history file needs KOReader's own LuaJIT: go to KOReader's folder and start"
            .. " ./luajit with the full paths of this tool and of the file"
    end
    local tables = empty_tables()
    local conn
    local ok, err = pcall(function()
        conn = SQ3.open(path, "ro")
        local version = conn:rowexec("SELECT value FROM meta WHERE key = 'schema_version'")
        if tonumber(version) ~= schema.version then error("unknown schema version", 0) end
        for name in pairs(NEEDED) do
            local columns = schema.tables[name]
            local stmt = conn:prepare("SELECT " .. table.concat(columns, ", ") .. " FROM " .. name .. " ORDER BY id")
            local values = stmt:step({})
            while values do
                local row = {}
                for i, column in ipairs(columns) do
                    local value = values[i]
                    if type(value) == "cdata" then value = tonumber(value) end
                    if value ~= nil and schema.json_columns[name .. "." .. column] then
                        value = jsonl.decode(value)
                    end
                    row[column] = value
                end
                tables[name][#tables[name] + 1] = row
                values = stmt:step({})
            end
            stmt:close()
        end
    end)
    if conn then pcall(conn.close, conn) end
    if not ok then return nil, "the database can't be read: " .. tostring(err) end
    return { header = { format = FORMAT, schema = schema.version, share_safe = false }, tables = tables }
end

function replay.load(path)
    local file, err = io.open(path, "rb")
    if not file then return nil, err end
    if file:read(16) == "SQLite format 3\0" then
        file:close()
        return load_database(path)
    end
    file:seek("set", 0)
    local data
    data, err = load_lines(file)
    file:close()
    return data, err
end

-- The baseline: seconds over units, of everything read so far in the same language ----------

local baseline = { NAME = "baseline", VERSION = "baseline-1" }
replay.baseline = baseline

function baseline.new(_, _, C)
    C = C or constants.defaults
    local m = {}
    local language_of, sums = {}, {}
    function m.set_language(_, book_id, lang)
        language_of[book_id] = lang
    end
    function m.sums(_, book_id)
        local lang = language_of[book_id] or UNKNOWN
        sums[lang] = sums[lang] or { seconds = 0, units = 0 }
        return sums[lang]
    end
    function m:update(obs)
        local sum = self:sums(obs.book_id)
        sum.seconds = sum.seconds + obs.session_weight * obs.session_s
        sum.units = sum.units + obs.session_weight * obs.words
    end
    -- Seconds per unit. Page turns are in them already.
    function m:pace(book_id)
        local sum = self:sums(book_id)
        return sum.units > 0 and sum.seconds / sum.units or 60 / C.FIRST_SPEED_WPM
    end
    function m:predict(book_id, words)
        return { mid_s = words * self:pace(book_id) }
    end
    function m:expected_page_s(book_id, words)
        return self:sums(book_id).units > 0 and words * self:pace(book_id) or nil
    end
    return m
end

-- The harder one: the average of the book, together with NEW_BOOK_PRIOR_WORDS
-- units at the average of its language.
local book_average = { NAME = "book average", VERSION = "book-average-1" }

function book_average.new(_, _, C)
    local m = baseline.new(nil, nil, C)
    local usual, learn_usual, books = m.pace, m.update, {}
    function m:update(obs)
        learn_usual(self, obs)
        local sum = books[obs.book_id] or { seconds = 0, units = 0 }
        books[obs.book_id] = sum
        sum.seconds = sum.seconds + obs.session_weight * obs.session_s
        sum.units = sum.units + obs.session_weight * obs.words
    end
    function m:pace(book_id)
        local sum, prior = books[book_id] or { seconds = 0, units = 0 }, C.NEW_BOOK_PRIOR_WORDS
        return (sum.seconds + prior * usual(self, book_id)) / (sum.units + prior)
    end
    return m
end

local BUILT_IN = { baseline, book_average }

-- The history, put in order --------------------------------------------------------------------

-- The language the models are told, or nil: "en-US" is "en".
local function language_of(book)
    if not book then return nil end
    if type(book.text_language) == "string" and book.text_language ~= "" then return book.text_language end
    local first = type(book.language) == "string" and book.language:match("^%s*(%a+)")
    return first and first:lower() or nil
end

local function page_seconds(row)
    return math.max(0, (number(row.awake_s) or 0) - (number(row.covered_s) or 0))
end

-- Left faster than anyone reads. An uncounted page passes for one of average size.
-- With only a few words on it, or none, nobody can tell.
local function is_flip(row, units)
    if units and units < FEW_UNITS then return false end
    local seconds = page_seconds(row)
    return seconds == 0 or seconds < classify.fastest_s(units and row or { words = RULES.SPEED_NOISE_WORDS }, RULES)
end

-- Rows by time, and per book the list of places the reader was at.
local function prepare(data)
    local tables = data.tables
    local h = { rows = {}, unusable = 0, books = {}, tocs = {}, visits = {}, jumps = {}, koreader = {},
        offsets = {} }
    for _, row in ipairs(tables.page_view or {}) do
        if number(row.start_ts) and number(row.id) and row.book_id then
            h.rows[#h.rows + 1] = row
        else
            h.unusable = h.unusable + 1
        end
    end
    table.sort(h.rows, function(a, b)
        if a.start_ts ~= b.start_ts then return a.start_ts < b.start_ts end
        return a.id < b.id
    end)
    for _, book in ipairs(tables.book or {}) do h.books[book.id] = book end
    h.steps = page_steps.of(h.rows)
    for _, toc in ipairs(tables.toc_snapshot or {}) do
        if number(toc.ts) and type(toc.items_json) == "table" then
            h.tocs[toc.book_id] = h.tocs[toc.book_id] or {}
            table.insert(h.tocs[toc.book_id], toc)
        end
    end
    for _, list in pairs(h.tocs) do
        table.sort(list, function(a, b)
            if a.ts ~= b.ts then return a.ts < b.ts end
            return a.id < b.id
        end)
    end
    for _, row in ipairs(tables.coverage or {}) do
        if row.kind == "clock_jump" and number(row.ts) then
            local before = row.ts - (number(row.value) or 0)
            h.jumps[#h.jumps + 1] = { from = math.min(before, row.ts), to = math.max(before, row.ts) }
        end
    end
    for _, row in ipairs(tables.prediction or {}) do
        if row.kind == "koreader_chapter" and row.page_view_id and not h.koreader[row.page_view_id]
            and number(row.koreader_avg_time) and number(row.koreader_pages_left) then
            h.koreader[row.page_view_id] = row
        end
    end

    local ends = {} -- moments KOReader reported the end, by book
    for _, event in ipairs(tables.book_event or {}) do
        if event.kind == "end_reached" and number(event.ts) then
            ends[event.book_id] = ends[event.book_id] or {}
            table.insert(ends[event.book_id], event.ts)
        end
    end
    for _, list in pairs(ends) do table.sort(list) end

    h.sittings = classify.sittings(h.rows, nil, RULES)
    local disorder = 0 -- how often the clock was set back so far
    for number_of_sitting, sitting in ipairs(h.sittings) do
        for i = sitting.first, sitting.last do
            local row = h.rows[i]
            if i > 1 and row.id < h.rows[i - 1].id then disorder = disorder + 1 end
            local units = classify.units(row)
            if row.counted ~= 1 then units = nil end
            local visits = h.visits[row.book_id] or {}
            h.visits[row.book_id] = visits
            local visit = { row = row, ts = row.start_ts, start = number(row.word_offset), units = units,
                entered_by = row.entered_by, sitting = number_of_sitting, disorder = disorder,
                flip = is_flip(row, units) }
            visits[#visits + 1] = visit
            visit.position = #visits
            h.visits[row] = visit

            -- KOReader says so on the last page. It stands for the page after it.
            local total = h.books[row.book_id] and number(h.books[row.book_id].total_words)
            local finish = visit.start and units and visit.start + units
            local at_end = total and (not finish or total - finish <= math.max(SLACK_UNITS, units))
            local following -- the next page of this book
            for j = i + 1, at_end and ends[row.book_id] and #h.rows or 0 do
                if h.rows[j].book_id == row.book_id then
                    following = h.rows[j]
                    break
                end
            end
            for _, ts in ipairs(at_end and ends[row.book_id] or {}) do
                if ts >= row.start_ts and ts <= row.start_ts + (number(row.total_s) or 0) + 1
                    and not (following and following.start_ts <= ts) then
                    local slept = (number(row.longest_sleep_s) or 0) > RULES.SITTING_GAP_S
                    visits[#visits + 1] = { ts = ts, start = total, units = 0, entered_by = "forward",
                        sitting = not slept and number_of_sitting or nil, disorder = disorder }
                    break
                end
            end
        end
    end
    return h
end

-- The questions: only what was known when the page appeared ------------------------------------

-- Units before every item of the chapter list; nil where a count is missing.
-- Counted from the end, because text before the first item is in no item.
local function item_offsets(items, total)
    local offsets, offset = {}, total
    for i = #items, 1, -1 do
        local words = type(items[i]) == "table" and number(items[i].words)
        offset = offset and words and offset - words
        if offset and offset < -SLACK_UNITS then return {} end -- the counts don't fit together
        offsets[i] = offset
    end
    return offsets
end

-- Where the chapter on this page ends: units from the start of the book and the
-- place in the chapter list. Or nil and the reason.
local function chapter_target(h, row, visit)
    local toc
    for _, snapshot in ipairs(h.tocs[row.book_id] or {}) do
        if snapshot.ts <= row.start_ts then toc = snapshot end
    end
    if not toc then return nil, "no_chapter_list" end
    if not visit.start then return nil, "no_place" end
    local book = h.books[row.book_id]
    local total = book and number(book.total_words)
    if not total or not visit.units then return nil, "not_counted" end

    local ignored = {}
    for _, depth in ipairs(toc.ignored_levels or {}) do ignored[depth] = true end
    local items = toc.items_json
    local offsets = h.offsets[toc] or item_offsets(items, total)
    h.offsets[toc] = offsets
    local page_end = visit.start + visit.units
    local certain = #items == 0 or offsets[1] ~= nil
    for i, item in ipairs(items) do
        local offset = offsets[i]
        if offset then
            local follows = offset >= page_end - SLACK_UNITS and offset > visit.start
                or (row.end_xp ~= nil and item.xp == row.end_xp)
            if not follows then
                certain = true -- the items without a count come before this page's end
            elseif not certain then
                return nil, "not_counted"
            elseif not ignored[item.depth] then
                return offset, item.xp
            end
        end
    end
    if not certain then return nil, "not_counted" end
    return total, nil
end

-- Page turns to a place: this layout's average page, as far as it is known.
local function pages_to(h, row, visit, words)
    local book = h.books[row.book_id]
    local total, count = book and number(book.total_words), number(row.page_count)
    local pages
    if total and total > 0 and count then
        pages = words * count / total / h.steps[row.layout_id]
    elseif (visit.units or 0) > 0 then
        pages = words / visit.units
    else
        return nil
    end
    return math.max(1, math.floor(pages + 0.5))
end

-- What happened ----------------------------------------------------------------------------------

-- Seconds from the start of visit `from` until `target`, or nil and the reason.
-- `front` is how far the text was read without a hole: pages that were flipped
-- past don't move it. `inside`: the target is a place in a page, not a page.
local function outcome(h, from, target, inside)
    if from.flip then return nil, "flipped" end
    local visits = h.visits[from.row.book_id]
    local slack = inside and 0 or SLACK_UNITS
    local front = from.start + (from.units or 0)
    local in_turn, before, unknown, past = true, from, false, false
    for q = from.position + 1, #visits do
        local visit = visits[q]
        if visit.sitting ~= from.sitting then break end
        if visit.start and visit.start <= front + SLACK_UNITS then
            in_turn = true
        elseif visits[q - 1].flip or visit.entered_by ~= "forward" and visit.entered_by ~= "rerender" then
            in_turn = false
        end
        if in_turn and not visit.flip then front = math.max(front, (visit.start or front) + (visit.units or 0)) end

        if not visit.start then
            unknown = true
        elseif visit.start < target - slack then
            past = false
            if in_turn then before, unknown = visit, false end
        elseif not in_turn then
            past = true
        else
            if unknown then return nil, "place" end
            local ts = visit.ts
            if inside then
                ts = before.ts + (ts - before.ts) * (target - before.start) / (visit.start - before.start)
            end
            if visit.disorder ~= from.disorder then return nil, "clock" end
            for _, jump in ipairs(h.jumps) do
                if jump.from <= visit.ts and jump.to >= from.ts then return nil, "clock" end
            end
            return ts - from.ts
        end
    end
    return nil, past and "skipped" or "sitting_ended"
end

-- Models ---------------------------------------------------------------------------------------------

-- The answer as { mid_s, low_s, high_s }, or {} if there is no estimate.
local function checked(name, answer)
    local function bad(what) error("model " .. name .. ": " .. what, 0) end
    if type(answer) ~= "table" then bad("predict gave no table") end
    local mid, low, high = answer.mid_s, answer.low_s, answer.high_s
    if mid == nil or mid == 0 then return {} end
    for _, value in pairs({ mid, low, high }) do
        if not number(value) or value < 0 then bad("predict gave something that is no time") end
    end
    if (low == nil) ~= (high == nil) then bad("predict gave half a range") end
    if low and not (low <= mid and mid <= high) then bad("low, mid and high are out of order") end
    return { mid_s = mid, low_s = low, high_s = high }
end

local function learn(runner, row)
    if runner.model.learn then return runner.model:learn(row) end
    local units = classify.units(row)
    local expected
    if units and runner.model.expected_page_s then
        expected = number(runner.model:expected_page_s(row.book_id, units))
        if expected and expected <= 0 then expected = nil end
    end
    local learning
    if runner.model.learning then learning = runner.model:learning(row.book_id) end
    local obs = classify.observation(row, expected, runner.C, learning)
    if obs then runner.model:update(obs) end
end

-- Scores ----------------------------------------------------------------------------------------------

local function score(name, predictions, with_share)
    local errors, signed, widths, shares = {}, {}, {}, {}
    local s = { model = name, scored = 0, no_estimate = 0 }
    local close, inside, has_range = 0, 0, false
    for _, p in ipairs(predictions) do
        if p.actual_s then
            s.scored = s.scored + 1
            local answer = p.answers[name]
            if answer.mid_s then
                local err = answer.mid_s - p.actual_s
                errors[#errors + 1], signed[#signed + 1] = math.abs(err), err
                shares[#shares + 1] = err == 0 and 0 or math.abs(err) / p.actual_s
                if math.abs(err) <= CLOSE_S then close = close + 1 end
            else
                s.no_estimate = s.no_estimate + 1
                errors[#errors + 1], shares[#shares + 1] = math.huge, math.huge
            end
            if answer.low_s then
                has_range = true
                widths[#widths + 1] = answer.high_s - answer.low_s
                if answer.low_s <= p.actual_s and p.actual_s <= answer.high_s then inside = inside + 1 end
            end
        end
    end
    if s.scored == 0 then return s end
    s.median_error_s, s.bias_s = median(errors), median(signed)
    s.median_endless = s.median_error_s == math.huge or nil -- JSON has no infinity
    if with_share then s.median_error_share = median(shares) end
    s.within_5_min = close / s.scored
    if has_range then s.in_range, s.range_width_s = inside / s.scored, median(widths) end
    return s
end

-- All models on the same predictions, and from how many sittings those are.
local function scores(names, predictions, with_share)
    local list, seen, sittings = {}, {}, 0
    for i, name in ipairs(names) do list[i] = score(name, predictions, with_share) end
    for _, p in ipairs(predictions) do
        if p.actual_s and not seen[p.sitting] then seen[p.sitting], sittings = true, sittings + 1 end
    end
    return list, sittings
end

-- Replay ----------------------------------------------------------------------------------------------

function replay.run(data, options)
    options = options or {}
    local h = prepare(data)
    local C = options.C or constants.defaults

    local runners = {}
    for i, module in ipairs(BUILT_IN) do
        runners[i] = { name = module.NAME, model = module.new(nil, nil, RULES), C = RULES }
    end
    for _, entry in ipairs(options.models or {}) do
        for _, other in ipairs(runners) do
            if other.name == entry.name then error("two models are called " .. entry.name, 0) end
        end
        runners[#runners + 1] = { name = entry.name, version = entry.module.VERSION, C = C,
            model = (entry.module.new(nil, entry.params, C)) }
    end
    -- Not one of the models: it only sets how long the horizons are.
    local ruler = { model = baseline.new(nil, nil, RULES), C = RULES }

    local order = { "chapter", "chapter_start" }
    local questions = {}
    for _, minutes in ipairs(HORIZONS_MIN) do order[#order + 1] = minutes .. " min" end
    for _, name in ipairs(order) do
        questions[name] = { question = name, asked = 0, scored = 0, sittings = 0, unscored = {}, not_asked = {},
            predictions = {}, asked_in = {} }
    end
    local trace = options.trace and {}

    local function skip(name, reason)
        local list = questions[name].not_asked
        list[reason] = (list[reason] or 0) + 1
    end

    local function file(name, p)
        local q = questions[name]
        q.asked = q.asked + 1
        q.asked_in[p.language] = (q.asked_in[p.language] or 0) + 1
        if p.actual_s then
            q.scored = q.scored + 1
            q.predictions[q.scored] = p
        else
            q.unscored[p.unscored] = (q.unscored[p.unscored] or 0) + 1
        end
    end

    local function ask(name, visit, target, inside)
        local row = visit.row
        local words = target - visit.start
        local p = { question = name, page_view_id = row.id, book_id = row.book_id, sitting = visit.sitting,
            language = language_of(h.books[row.book_id]) or UNKNOWN, words = words,
            pages = pages_to(h, row, visit, words), answers = {} }
        for _, runner in ipairs(runners) do
            p.answers[runner.name] = checked(runner.name, runner.model:predict(row.book_id, words, p.pages))
        end
        p.actual_s, p.unscored = outcome(h, visit, target, inside)
        file(name, p)
        if trace then trace[#trace + 1] = p end
        return p
    end

    local waiting = {} -- rows no model has seen yet
    local told, met, languages = {}, {}, {} -- books and languages so far
    for _, row in ipairs(h.rows) do
        -- A row was written before a later one began. After the clock was set
        -- back the order by time is wrong, and only the id tells.
        local later = {}
        for _, earlier in ipairs(waiting) do
            if earlier.id < row.id then
                for _, runner in ipairs(runners) do learn(runner, earlier) end
                learn(ruler, earlier)
            else
                later[#later + 1] = earlier
            end
        end
        waiting = later
        waiting[#waiting + 1] = row

        if not told[row.book_id] then
            told[row.book_id] = true
            local lang = language_of(h.books[row.book_id])
            if not met[lang or UNKNOWN] then
                met[lang or UNKNOWN] = true
                languages[#languages + 1] = lang or UNKNOWN
            end
            ruler.model:set_language(row.book_id, lang)
            for _, runner in ipairs(runners) do
                if runner.model.set_language then runner.model:set_language(row.book_id, lang) end
            end
        end

        local visit = h.visits[row]
        local target, more = chapter_target(h, row, visit)
        local estimate = h.koreader[row.id]
        if target and target - visit.start <= SLACK_UNITS then target, more = nil, "nothing_left" end
        if not target then
            skip("chapter", more)
            if estimate then skip("chapter_start", more) end
        else
            local p = ask("chapter", visit, target, false)
            -- Only if KOReader meant the same chapter end.
            if estimate and (not estimate.target_xp or not more or estimate.target_xp == more) then
                local answers = { koreader = { mid_s = estimate.koreader_avg_time * estimate.koreader_pages_left } }
                for name, answer in pairs(p.answers) do answers[name] = answer end
                file("chapter_start", { answers = answers, actual_s = p.actual_s, unscored = p.unscored,
                    sitting = p.sitting, language = p.language })
            elseif estimate then
                skip("chapter_start", "other_target")
            end
        end

        local start_units = RULES.LEARNING_WORDS
        local sum = ruler.model:sums(row.book_id)
        local pace = (start_units * 60 / RULES.FIRST_SPEED_WPM + sum.seconds) / (start_units + sum.units)
        local total = h.books[row.book_id] and number(h.books[row.book_id].total_words)
        for _, minutes in ipairs(HORIZONS_MIN) do
            local name = minutes .. " min"
            local words = math.max(1, math.floor(minutes * 60 / pace + 0.5))
            if not visit.start then
                skip(name, "no_place")
            elseif total and visit.start + words > total then
                skip(name, "book_ends")
            else
                ask(name, visit, visit.start + words, true)
            end
        end
    end

    local books = 0
    for _ in pairs(h.books) do books = books + 1 end
    local truth = type(data.header) == "table" and data.header.truth
    local report = { page_views = #h.rows, unusable_rows = h.unusable, books = books, sittings = #h.sittings,
        reader = type(truth) == "table" and truth.reader or nil, languages = languages, questions = {}, models = {} }
    for _, runner in ipairs(runners) do
        report.models[#report.models + 1] = { model = runner.name, version = runner.version }
    end
    for _, name in ipairs(order) do
        local q = questions[name]
        -- Without a word from KOReader in the file there is nothing to compare.
        if name ~= "chapter_start" or q.asked > 0 or next(q.not_asked) then
            local names = {}
            for i, runner in ipairs(runners) do names[i] = runner.name end
            if name == "chapter_start" then names[#names + 1] = "koreader" end
            local with_share = TITLES[name] ~= nil
            q.models, q.sittings = scores(names, q.predictions, with_share)
            if #languages > 1 then
                q.languages = {}
                for i, lang in ipairs(languages) do
                    local own = {}
                    for _, p in ipairs(q.predictions) do
                        if p.language == lang then own[#own + 1] = p end
                    end
                    local part = { language = lang, asked = q.asked_in[lang] or 0, scored = #own }
                    part.models, part.sittings = scores(names, own, with_share)
                    q.languages[i] = part
                end
            end
            q.predictions, q.asked_in = nil, nil
            report.questions[#report.questions + 1] = q
        end
    end
    report.predictions = trace or nil
    return report
end

-- Many readers ------------------------------------------------------------------------------------------

local PER_READER = { "median_error_s", "median_error_share", "bias_s", "in_range", "range_width_s" }

-- One question over many readers. Every reader counts once, however much they read.
-- `parts` are the readers' results: { asked, scored, models }.
local function over_readers(parts)
    local all = { asked = 0, scored = 0, readers = 0, models = {} }
    local by_name = {}
    for _, part in ipairs(parts) do
        all.asked, all.scored = all.asked + part.asked, all.scored + part.scored
        if part.scored > 0 then all.readers = all.readers + 1 end
        local best = math.huge
        for _, s in ipairs(part.models) do
            local m = by_name[s.model]
            if not m then
                m = { model = s.model, readers = 0, scored = 0, no_estimate = 0, best_in = 0, lists = {} }
                by_name[s.model], all.models[#all.models + 1] = m, m
            end
            if s.scored > 0 then
                m.readers, m.scored = m.readers + 1, m.scored + s.scored
                m.no_estimate = m.no_estimate + (s.no_estimate or 0)
                for _, field in ipairs(PER_READER) do
                    m.lists[field] = m.lists[field] or {}
                    table.insert(m.lists[field], s[field])
                end
                best = math.min(best, s.median_error_s)
            end
        end
        for _, s in ipairs(part.models) do
            if s.scored > 0 and s.median_error_s == best and best < math.huge then
                by_name[s.model].best_in = by_name[s.model].best_in + 1
            end
        end
    end
    for _, m in ipairs(all.models) do
        for field, list in pairs(m.lists) do m[field] = median(list) end
        local errors = m.lists.median_error_s -- sorted by now
        if errors then m.worst_tenth_s = errors[#errors - math.max(1, math.floor(#errors / 10)) + 1] end
        m.median_endless = m.median_error_s == math.huge or nil
        m.worst_endless = m.worst_tenth_s == math.huge or nil
        m.lists = nil
    end
    return all
end

-- `readers` are reports of replay.run.
function replay.summary(readers)
    local summary = { readers = #readers, page_views = 0, books = 0, sittings = 0, unusable_rows = 0, questions = {} }
    local parts, order, languages, met = {}, { "chapter", "chapter_start" }, {}, {}
    for _, minutes in ipairs(HORIZONS_MIN) do order[#order + 1] = minutes .. " min" end
    for _, reader in ipairs(readers) do
        for _, field in ipairs({ "page_views", "books", "sittings", "unusable_rows" }) do
            summary[field] = summary[field] + (reader[field] or 0)
        end
        for _, lang in ipairs(reader.languages) do
            if not met[lang] then met[lang], languages[#languages + 1] = true, lang end
        end
        for _, q in ipairs(reader.questions) do
            local p = parts[q.question] or { all = {}, by_language = {}, unscored = {}, not_asked = {} }
            parts[q.question] = p
            p.all[#p.all + 1] = q
            for _, kind in ipairs({ "unscored", "not_asked" }) do
                for reason, n in pairs(q[kind]) do p[kind][reason] = (p[kind][reason] or 0) + n end
            end
            for i, lang in ipairs(reader.languages) do
                p.by_language[lang] = p.by_language[lang] or {}
                -- Without a split, all of it is in the one language there is.
                table.insert(p.by_language[lang], q.languages and q.languages[i] or q)
            end
        end
    end
    table.sort(languages)
    for _, name in ipairs(order) do
        local p = parts[name]
        if p then
            local q = over_readers(p.all)
            q.question, q.unscored, q.not_asked = name, p.unscored, p.not_asked
            if #languages > 1 then
                q.languages = {}
                for _, lang in ipairs(languages) do
                    if p.by_language[lang] then
                        local part = over_readers(p.by_language[lang])
                        part.language = lang
                        q.languages[#q.languages + 1] = part
                    end
                end
            end
            summary.questions[#summary.questions + 1] = q
        end
    end
    return summary
end

-- The report as text -----------------------------------------------------------------------------------

REASONS.other_target = "KOReader meant another chapter"

local function minutes_text(seconds)
    if not seconds then return "-" end
    if seconds == math.huge then return "none" end
    return string.format("%.1f min", seconds / 60)
end

local function bias_text(seconds)
    if not seconds then return "-" end
    local text = minutes_text(math.abs(seconds))
    if text == "0.0 min" then return text end
    return text .. (seconds < 0 and " early" or " late")
end

local function share_text(share)
    return share and string.format("%.0f%%", 100 * share) or "-"
end

local function reasons_text(counts)
    local names = {}
    for name in pairs(counts) do names[#names + 1] = name end
    table.sort(names, function(a, b)
        if counts[a] ~= counts[b] then return counts[a] > counts[b] end
        return a < b
    end)
    for i, name in ipairs(names) do names[i] = counts[name] .. " " .. (REASONS[name] or name) end
    return table.concat(names, ", ")
end

-- Adds the rows to `out` in columns. A title at the margin starts a new block.
local function add_table(out, rows)
    local widths = {}
    for _, row in ipairs(rows) do
        for i, cell in ipairs(row) do widths[i] = math.max(widths[i] or 0, #cell) end
    end
    for n, row in ipairs(rows) do
        local cells = {}
        for i, cell in ipairs(row) do
            local space = (" "):rep(widths[i] - #cell)
            cells[i] = i <= 2 and cell .. space or space .. cell
        end
        if n > 2 and row[1]:find("^[^ ]") then out[#out + 1] = "" end
        out[#out + 1] = (table.concat(cells, "  "):gsub("%s+$", ""))
    end
end

-- { heading, text of one model's score }; `part` is the question or one language of it.
local COLUMNS = {
    { "scored", function(s) return tostring(s.scored) end },
    { "sittings", function(_, part) return tostring(part.sittings) end },
    { "median error", function(s) return minutes_text(s.median_error_s) end },
    { "of true time", function(s) return share_text(s.median_error_share) end },
    { "within 5 min", function(s) return share_text(s.within_5_min) end },
    { "bias", function(s) return bias_text(s.bias_s) end },
    { "in range", function(s) return share_text(s.in_range) end },
    { "range width", function(s) return minutes_text(s.range_width_s) end },
    { "no estimate", function(s) return tostring(s.no_estimate) end },
}
local COLUMNS_OF_MANY = {
    { "readers", function(s) return tostring(s.readers) end },
    COLUMNS[1],
    COLUMNS[3],
    { "worst tenth", function(s) return minutes_text(s.worst_tenth_s) end },
    COLUMNS[4],
    { "best in", function(s) return tostring(s.best_in) end },
    COLUMNS[6], COLUMNS[7], COLUMNS[8], COLUMNS[9],
}

-- A report of replay.run, or a summary of many.
function replay.text(report)
    local columns = report.readers and COLUMNS_OF_MANY or COLUMNS
    local rows = { { "question", "model" } }
    for _, column in ipairs(columns) do table.insert(rows[1], column[1]) end
    local function add(title, part)
        for i, s in ipairs(part.models) do
            local row = { i == 1 and title or "", s.model }
            for _, column in ipairs(columns) do row[#row + 1] = column[2](s, part) end
            rows[#rows + 1] = row
        end
    end
    local scored = 0
    for _, q in ipairs(report.questions) do
        scored = scored + q.scored
        add(TITLES[q.question] or q.question, q)
        -- Where nothing was scored at all, once is enough.
        for _, part in ipairs(q.scored > 0 and q.languages or {}) do add("  " .. part.language, part) end
    end

    local out = { string.format("%s%d page views, %d books, %d sittings%s",
        report.readers and report.readers .. " readers, " or "", report.page_views, report.books, report.sittings,
        report.reader and " (made-up reader: " .. report.reader .. ")" or ""), "" }
    if report.readers then
        out[1] = out[1] .. ". Each reader counts once: errors, bias and ranges are medians over readers."
    end
    add_table(out, rows)
    out[#out + 1] = ""
    if scored == 0 then
        out[#out + 1] = "Nothing could be scored. The lines below say why."
        out[#out + 1] = ""
    end
    for _, part in ipairs({ { "Not scored", "unscored" }, { "Not asked", "not_asked" } }) do
        local first = true
        for _, q in ipairs(report.questions) do
            if next(q[part[2]]) then
                if first then out[#out + 1] = part[1] .. ":" end
                first = false
                out[#out + 1] = string.format("  %-13s  %s", TITLES[q.question] or q.question,
                    reasons_text(q[part[2]]))
            end
        end
    end
    if report.unusable_rows > 0 then
        out[#out + 1] = report.unusable_rows .. " page views without an id, a book or a time were left out."
    end
    for _, note in ipairs(report.notes or {}) do out[#out + 1] = note end
    return table.concat(out, "\n")
end

-- The command -------------------------------------------------------------------------------------------

local USAGE = "usage: luajit tools/replay.lua --in file|folder... [--part n/of] [--models a,b] [--set NAME=value]..."
    .. " [--params file.json]... [--report text|json]\n"
    .. "       luajit tools/replay.lua --merge report.json... [--report text|json]"

-- Raised inside main and given back by it as nil, err.
local function stop(text)
    error({ text = text }, 0)
end

local function find_model(name)
    local module
    if name:find("/", 1, true) or name:find("%.lua$") then
        local chunk, err = loadfile(name)
        if not chunk then stop("model " .. name .. ": " .. err) end
        module = chunk(name)
    else
        for _, candidate in ipairs({ "readingprofile_" .. name .. "model", "readingprofile_" .. name }) do
            if package.searchpath(candidate, package.path) then
                module = require(candidate)
                break
            end
        end
        if module == nil then stop("there is no model " .. name) end
    end
    if type(module) ~= "table" or type(module.new) ~= "function" then stop(name .. " is not a model") end
    -- The panel holds several models: one params file is for one of them.
    if type(module.contestant) == "function" then
        local panel = module
        module = { NAME = panel.NAME, VERSION = panel.VERSION, new = function(_, params, C)
            return panel.contestant(params and { [params.model] = params }, C)
        end }
    end
    return { name = module.NAME or name:match("([^/]+)%.lua$") or name, module = module }
end

local function read_params(path, models)
    local file, err = io.open(path, "rb")
    if not file then stop(err) end
    local text = file:read("*a")
    file:close()
    local params, decode_err = jsonl.decode(text)
    if not params then stop(path .. " is not JSON: " .. tostring(decode_err)) end
    if type(params.params) ~= "table" then stop(path .. " has no params") end
    if type(params.tensors) == "table" and next(params.tensors) then stop(path .. ": tensors can't be given as JSON") end
    if params.feature_version ~= textstats.FEATURE_VERSION then stop(path .. " has another feature_version") end
    params.tensors = {}
    for _, entry in ipairs(models) do
        if entry.name == params.model then
            if entry.params then stop("two params files for model " .. entry.name) end
            if type(entry.module.check) ~= "function" then stop("model " .. entry.name .. " takes no params") end
            -- new() would quietly fall back to the built-in values.
            local ok, why = entry.module.check(params)
            if not ok then stop("model " .. entry.name .. " refuses the params: " .. tostring(why)) end
            entry.params = params
            return
        end
    end
    stop(path .. " is for the model " .. tostring(params.model) .. ", which isn't in this run")
end

-- The files a list of files and folders stands for, sorted, without a double.
local function find_files(paths)
    local files, seen = {}, {}
    local function add(path)
        if seen[path] then stop(path .. " is given twice") end
        seen[path], files[#files + 1] = true, path
    end
    for _, path in ipairs(paths) do
        local file, err = io.open(path, "rb")
        if not file then stop(err) end
        local _, _, code = file:read(1)
        file:close()
        if code == 21 then -- a folder
            path = path:gsub("(.)/+$", "%1")
            local before = #files
            local pipe = io.popen("ls '" .. path:gsub("'", "'\\''") .. "'")
            for name in pipe:lines() do
                if name:find("%.jsonl$") then add(path .. "/" .. name) end
            end
            pipe:close()
            if #files == before then stop(path .. " holds no .jsonl file") end
        else
            add(path)
        end
    end
    table.sort(files)
    return files
end

-- The readers in reports written with --report json, and the settings they share.
local function read_reports(paths)
    local readers, seen, settings, used, parts = {}, {}, nil, {}, {}
    for _, path in ipairs(paths) do
        local file, err = io.open(path, "rb")
        if not file then stop(err) end
        local report = jsonl.decode(file:read("*a") or "")
        file:close()
        if not report or type(report.settings) ~= "table" then stop(path .. " is not a report of this tool") end
        local own = jsonl.encode(report.settings)
        if settings and jsonl.encode(settings) ~= own then stop(path .. " was made with other settings or models") end
        settings = report.settings
        for name in pairs(report.used) do used[name] = true end
        if report.part then
            parts[report.of] = parts[report.of] or {}
            if parts[report.of][report.part] then stop(path .. " holds a part that is in there twice") end
            parts[report.of][report.part] = true
        end
        for _, reader in ipairs(report.readers or { report }) do
            if seen[reader.file] then stop(reader.file .. " is in there twice") end
            seen[reader.file] = true
            reader.settings, reader.used, reader.notes = nil, nil, nil
            for _, q in ipairs(reader.questions) do
                local parts = { q }
                for _, part in ipairs(q.languages or {}) do parts[#parts + 1] = part end
                for _, part in ipairs(parts) do
                    for _, s in ipairs(part.models) do
                        -- JSON has no infinity.
                        if s.median_endless then
                            s.median_error_s = math.huge
                            if TITLES[q.question] then s.median_error_share = math.huge end
                        end
                    end
                end
            end
            readers[#readers + 1] = reader
        end
    end
    -- Without this a part that failed would only make the result look better or worse.
    for of, there in pairs(parts) do
        for part = 1, of do
            if not there[part] then stop("part " .. part .. "/" .. of .. " is missing") end
        end
    end
    table.sort(readers, function(a, b) return a.file < b.file end)
    return readers, settings, used
end

local function read_options(args)
    local options = { sets = {}, params = {}, report = "text" }
    local i = 1
    while i <= #args do
        local name, value = args[i], args[i + 1]
        if not value then stop(name .. " needs a value\n" .. USAGE) end
        i = i + 2
        if name == "--in" or name == "--merge" then
            local list = options[name] or {}
            options[name] = list
            list[#list + 1] = value
            while args[i] and args[i]:sub(1, 2) ~= "--" do
                list[#list + 1] = args[i]
                i = i + 1
            end
        elseif name == "--part" then
            local part, of = value:match("^(%d+)/(%d+)$")
            options.part, options.of = tonumber(part), tonumber(of)
            if not part or options.part < 1 or options.part > options.of then stop("--part needs n/of, such as 2/4") end
        elseif name == "--models" then
            options.models = value
        elseif name == "--params" then
            options.params[#options.params + 1] = value
        elseif name == "--report" and (value == "text" or value == "json") then
            options.report = value
        elseif name == "--set" then
            local constant, text = value:match("^([%w_]+)=(.+)$")
            if not constant or not tonumber(text) then stop("--set needs NAME=number\n" .. USAGE) end
            options.sets[constant] = tonumber(text)
        else
            stop("unknown option " .. name .. " " .. value .. "\n" .. USAGE)
        end
    end
    if not options["--in"] == not options["--merge"] then stop("give either --in or --merge\n" .. USAGE) end
    if options["--merge"] and (options.part or options.models or next(options.params) or next(options.sets)) then
        stop("--merge takes only --report: the models have run already\n" .. USAGE)
    end
    return options
end

local function find_models(options)
    local models = {}
    if options.models then
        for name in options.models:gmatch("[^,]+") do
            local built_in = false
            for _, module in ipairs(BUILT_IN) do built_in = built_in or module.NAME == name end
            if not built_in then models[#models + 1] = find_model(name) end
        end
    elseif package.searchpath("readingprofile_speedmodel", package.path) then
        models[1] = find_model("speed")
    end
    for _, path in ipairs(options.params) do read_params(path, models) end
    return models
end

-- The constants for the models, and which of them were read: that points out
-- a --set without effect.
local function watched_constants(sets)
    local used = {}
    if not next(sets) then return constants.defaults, used end
    local ok, values = pcall(constants.with, sets)
    if not ok then stop((tostring(values):gsub("^[^:]*:%d+: ", ""))) end
    return setmetatable({}, { __index = function(_, name)
        used[name] = true
        return values[name]
    end, __newindex = function() error("constants can't be changed", 2) end }), used
end

local function notes_on(settings, used)
    local notes, names = {}, {}
    if #settings.models == 0 then notes[1] = "Only the baselines ran." end
    for name in pairs(settings.sets) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        notes[#notes + 1] = "Set for the models: " .. name .. " = " .. settings.sets[name]
            .. (used[name] and "" or ". No model read it, so it changed nothing.")
    end
    for _, entry in ipairs(settings.models) do
        if entry.params then
            notes[#notes + 1] = "Weights from a file: " .. entry.model .. ", version "
                .. tostring(entry.params.weights_version)
        end
    end
    return notes
end

local function replay_file(path, models, C)
    local data, err = replay.load(path)
    if not data then stop(path .. ": " .. err) end
    local report = replay.run(data, { models = models, C = C })
    report.file = path
    return report
end

local function command(args, print_line)
    local options = read_options(args)
    local readers, settings, used
    if options["--merge"] then
        readers, settings, used = read_reports(options["--merge"])
    else
        local C
        local models = find_models(options)
        C, used = watched_constants(options.sets)
        settings = { sets = options.sets, models = {} }
        for i, entry in ipairs(models) do
            settings.models[i] = { model = entry.name, version = entry.module.VERSION, params = entry.params }
        end
        local files = find_files(options["--in"])
        readers = {}
        for i, path in ipairs(files) do
            if not options.part or i % options.of == options.part % options.of then
                -- One history in memory at a time; only its scores stay.
                readers[#readers + 1] = replay_file(path, models, C)
                collectgarbage()
            end
        end
        for name in pairs(used) do
            if options.sets[name] == nil then used[name] = nil end
        end
        if #files == 1 and not options.part then
            local report = readers[1]
            report.notes, report.settings, report.used = notes_on(settings, used), settings, used
            print_line(options.report == "json" and assert(jsonl.encode(report)) or replay.text(report))
            return
        end
    end
    local summary = replay.summary(readers)
    summary.notes = notes_on(settings, used)
    if options.report == "json" then
        print_line(assert(jsonl.encode({ summary = summary, readers = readers, settings = settings, used = used,
            part = options.part, of = options.of })))
    else
        print_line(replay.text(summary))
    end
end

function replay.main(args, print_line)
    local ok, err = xpcall(function() command(args, print_line or print) end, function(problem)
        if type(problem) == "table" and problem.text then return problem.text end
        return debug.traceback(tostring(problem), 2)
    end)
    if ok then return true end
    return nil, err
end

if as_module then return replay end

local ok, err = replay.main(arg)
if not ok then
    io.stderr:write("replay: ", err, "\n")
    os.exit(1)
end
