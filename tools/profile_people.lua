-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The profile page of a made-up reader, as text.

    luajit tools/profile_people.lua --in file.jsonl [--days 1,3,8,15,29] [--speed] [--24h] [--short]

Feeds the history day by day through the tally, form, types, tellings, time left
and story, as the plugin does, and prints the page on the days asked for.
--speed runs the speed model too: time left, finish day, two paces, chapter times.
--short prints the first two screens and the tellings only.

The reader opens the page once every day from day 1 on. That matters: wordings,
tellings and a new type depend on what was shown before. When: right after the
last page of the day, with the book still open. On a day without reading: at 8 in
the evening, from the file browser. Nothing that happened later is known then.

What the device knows and the file lacks is made up here, for this tool only:
  - Pages of each chapter: from the contents in the file, stretched to the
    present page count when the layout has changed.
  - Our own chapter times (only with --speed): asked of our model where the file
    has KOReader's estimate, on the first page of a chapter. Chapters entered in
    the middle are missing, so there are fewer than on a device.
  - The number of highlights of a book, counted from the single ones.

As a module: loadfile(path)("tools.profile_people")
    tool.walk(path, { last_day, C, speed = bool }, fn)   fn(page) for every day
        page = { day_no, snap, parts, live, screens, memory, now_ts, offset, has_read }
    tool.text(screen_part, page, env)       the sentence of { key, values, variant }
    tool.print_page(page, env, out)
]]

local as_module = ... == "tools.profile_people"
if not as_module then
    package.path = (arg[0]:match("^(.*)/tools/[^/]+$") or ".") .. "/?.lua;" .. package.path
end

local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")
local eta = require("readingprofile_eta")
local finish = require("readingprofile_finish")
local form = require("readingprofile_form")
local jsonl = require("readingprofile_jsonl")
local phrases = require("readingprofile_phrases")
local speedmodel = require("readingprofile_speedmodel")
local page_steps = require("tools.page_steps")
local story = require("readingprofile_story")
local tally = require("readingprofile_tally")
local tells = require("readingprofile_tells")
local types = require("readingprofile_types")

local tool = {}

local DAY_S, DAY_START_S, EVENING_S = 86400, 14400, 20 * 3600

local function day_of(ts, offset)
    return math.floor((ts + 60 * (offset or 0) - DAY_START_S) / DAY_S)
end

-- Reading the file ------------------------------------------------------------------------

local SIDE_TABLES = { book = "first_seen_ts", coverage = "ts", book_event = "ts", reader_event = "ts" }

-- Only what happened up to `last_day`; the rest isn't even decoded.
local function read(path, last_day)
    local data = { views = {}, side = {}, estimates = {}, layouts = {}, contents = {} }
    local limit = math.huge
    for line in io.lines(path) do
        local kind = line:match('^{"type":"([%w_]+)"')
        if kind == "page_view" then
            local ts = tonumber(line:match('"start_ts":([%d.]+)'))
            if #data.views == 0 then limit = ts + (last_day + 1) * DAY_S end
            data.last_ts, data.last_offset = ts, tonumber(line:match('"utc_offset_min":(-?%d+)')) or 0
            if ts <= limit then data.views[#data.views + 1] = assert(jsonl.decode(line)) end
        elseif kind == "header" then
            data.header = assert(jsonl.decode(line))
            assert(data.header.truth and data.header.truth.set ~= "test", "never look at the people marked test")
            assert(data.header.schema >= 2, "this file has no chapter_pages_left, make it again")
        elseif kind == "layout" then
            local row = assert(jsonl.decode(line))
            data.layouts[row.id] = row
        elseif kind == "toc_snapshot" then
            local row = assert(jsonl.decode(line))
            data.contents[row.book_id] = row.items_json
        elseif kind == "prediction" then
            local row = assert(jsonl.decode(line))
            if row.kind == "koreader_chapter" then data.estimates[row.page_view_id] = row end
        elseif SIDE_TABLES[kind] then
            local row = assert(jsonl.decode(line))
            row.total_words = nil
            data.side[#data.side + 1] = { kind = kind, row = row, ts = row[SIDE_TABLES[kind]], at = #data.side }
        end
    end
    table.sort(data.views, function(a, b) return a.id < b.id end)
    data.steps = page_steps.of(data.views)
    -- In order of time; a book before anything that happened in it.
    table.sort(data.side, function(a, b)
        if a.ts ~= b.ts then return a.ts < b.ts end
        if (a.kind == "book") ~= (b.kind == "book") then return a.kind == "book" end
        return a.at < b.at
    end)
    return data
end

-- The device ----------------------------------------------------------------------------------

local Reader = {}
Reader.__index = Reader

local function new_reader(data, options)
    local C = options.C or constants.defaults
    return setmetatable({ data = data, C = C, tally = tally.new(nil, C), next_side = 1, first_count = {},
        highlights = {}, newest_book = {}, langs = {}, event_id = 0, kept = {},
        model = options.speed and speedmodel.new(nil, nil, C) or nil }, Reader)
end

function Reader:add_side(until_ts)
    local side = self.data.side
    while side[self.next_side] and side[self.next_side].ts <= until_ts do
        local kind, row = side[self.next_side].kind, side[self.next_side].row
        self.next_side = self.next_side + 1
        if kind == "book_event" then self:add_event(row) else self.tally:add(kind, row) end
        if kind == "book" then
            self.langs[row.id] = row.text_language
            if self.model then self.model:set_language(row.id, row.text_language) end
        elseif kind == "reader_event" and row.kind == "highlight" and row.book_id then
            self.highlights[row.book_id] = (self.highlights[row.book_id] or 0) + 1
            self:add_event({ ts = row.ts, utc_offset_min = row.utc_offset_min, book_id = row.book_id,
                kind = "highlights", value = self.highlights[row.book_id] })
        end
    end
end

-- Some are ours, so all get ids of their own: the tally wants them rising.
function Reader:add_event(row)
    self.event_id = self.event_id + 1
    row.id = self.event_id
    self.tally:add("book_event", row)
end

-- Page on which each chapter begins, in the present layout.
function Reader:chapter_starts(view)
    local items, starts = self.data.contents[view.book_id] or {}, {}
    local stretch = view.page_count / (self.first_count[view.book_id] or view.page_count)
    for i, item in ipairs(items) do
        starts[i] = math.max(starts[i - 1] or 1, math.floor((item.page - 1) * stretch + 0.5) + 1)
    end
    return starts
end

function Reader:chapters(view)
    local starts, sizes = self:chapter_starts(view), {}
    for i, start in ipairs(starts) do sizes[i] = math.max(0, (starts[i + 1] or view.page_count + 1) - start) end
    return starts, sizes
end

function Reader:live()
    local view = self.view
    if not view then return nil end
    local starts, sizes = self:chapters(view)
    local no = 0
    for i, start in ipairs(starts) do
        if start <= view.page then no = i end
    end
    if #sizes < 2 then sizes, no = {}, 0 end
    local layout, left = self.data.layouts[view.layout_id] or {}, view.page_count - view.page + 1
    return { book_id = view.book_id, page = view.page, page_count = view.page_count, chapter_pages = sizes,
        chapter_no = no, chapter_share = no > 0 and sizes[no] > 0 and (view.page - starts[no]) / sizes[no] or 0,
        pages_left = left, screens_left = math.ceil(left / self.data.steps[view.layout_id]),
        is_scrolling = layout.view_mode == "scroll" }
end

-- What our line would have said here, where KOReader's was asked, too.
function Reader:promise(view)
    local estimate = self.data.estimates[view.id]
    if not estimate or not self.model then return end
    local line = eta.chapter_line({ learning = self.model:learning(view.book_id),
        mid_s = self.model:predict(view.book_id, estimate.words_left, estimate.pages_left).mid_s })
    self.tally:add("prediction", { id = estimate.id, ts = estimate.ts, book_id = view.book_id, page_view_id = view.id,
        kind = "chapter_eta", target_xp = estimate.target_xp, pages_left = estimate.pages_left,
        visible = estimate.visible, shown_key = line.key, shown_value = line.minutes })
end

function Reader:add_view(view)
    self:add_side(view.start_ts)
    self.first_count[view.book_id] = self.first_count[view.book_id] or view.page_count
    self:promise(view)
    self.tally:add("page_view", view)
    self.view = view
    local lang = self.langs[view.book_id]
    if lang then self.newest_book[lang] = view.book_id end
    if self.model then
        local units, id = classify.units(view), view.book_id
        local expected = units and units > 0 and self.model:expected_page_s(id, units) or nil
        local seen = classify.observation(view, expected, self.C, self.model:learning(id))
        if seen then self.model:update(seen) end
    end
end

function Reader:speeds()
    local list = {}
    for lang, id in pairs(self.model and self.newest_book or {}) do
        local wpm, low, high = self.model:clean_wpm(id)
        list[#list + 1] = { lang = lang, wpm = wpm, low = low, high = high, learning = self.model:learning(id) }
    end
    table.sort(list, function(a, b) return a.lang < b.lang end)
    return list
end

-- The page as it would be drawn now.
function Reader:open_page(now_ts, offset, has_read)
    local C = self.C
    local snap = self.tally:snapshot(now_ts, offset)
    local live = has_read and self:live() or nil
    local speeds, parts = self:speeds(), { recording = true }
    parts.form = form.of(snap, C)
    parts.type, self.kept = types.of(snap, self.kept, C)
    if live and self.model then
        local lang, settled = snap.books[live.book_id].lang, false
        for _, speed in ipairs(speeds) do
            if speed.lang == lang then settled = finish.settled(snap, speed, C) end
        end
        parts.left = finish.left(live, snap, settled and function(units, turns)
            return self.model:predict(live.book_id, units, turns).mid_s
        end or nil)
        if parts.left then
            parts.day, parts.day_why = finish.day(snap, live.book_id, parts.left.units_left, C)
            if parts.day_why == "far" then parts.weeks = finish.weeks(parts.left, parts.form) end
        end
    end
    parts.tells = tells.of(snap, { book_id = live and live.book_id, speeds = speeds,
        adjective = parts.type and parts.type.adjective, noun = parts.type and parts.type.noun }, C)
    local screens
    screens, self.kept = story.screens(snap, parts, live, self.kept, C)
    return { day_no = snap.day_no, snap = snap, parts = parts, live = live, screens = screens, memory = self.kept,
        now_ts = now_ts, offset = offset, has_read = has_read }
end

function tool.walk(path, options, fn)
    local data = read(path, options.last_day)
    local reader = new_reader(data, options)
    local views, i, offset = data.views, 1, nil
    if not views[1] then return data end
    local first = day_of(views[1].start_ts, views[1].utc_offset_min)
    -- Weeks without reading count too, as long as the person comes back.
    local last = day_of(data.last_ts, data.last_offset)
    for day = first, math.min(last, first + options.last_day - 1) do
        local has_read = false
        while views[i] and day_of(views[i].start_ts, views[i].utc_offset_min) <= day do
            offset, has_read = views[i].utc_offset_min or offset or 0, true
            reader:add_view(views[i])
            i = i + 1
        end
        local now_ts = day * DAY_S + EVENING_S - 60 * offset
        if has_read then
            local view = reader.view
            -- The end of the sitting for the tally, not when the device woke again the next day.
            now_ts = math.min(view.start_ts + math.min(view.total_s, reader.C.PAUSE_CAP_MAX_S),
                (day + 1) * DAY_S + DAY_START_S - 60 * offset - 1)
        end
        reader:add_side(now_ts)
        fn(reader:open_page(now_ts, offset, has_read))
    end
    return data
end

-- As text ----------------------------------------------------------------------------------------

local WIDTH = 40

function tool.env(page, is_24h)
    return { is_24h = is_24h, today = math.floor((page.now_ts + 60 * page.offset) / DAY_S) }
end

function tool.text(item, page, env)
    if not item then return nil end
    local text = phrases.text(item[1], item[2], env or tool.env(page), item[3])
    return text and (text:gsub("\194\160", " ")) or nil
end

local function wrapped(text, width)
    local lines, line = {}, ""
    for word in text:gmatch("%S+") do
        if #line + #word + 1 > width and line ~= "" then
            lines[#lines + 1], line = line, word
        else
            line = line == "" and word or line .. " " .. word
        end
    end
    lines[#lines + 1] = line
    return lines
end

local function picture(pic, env)
    local lines = {}
    if pic.kind == "line" then
        lines[1] = string.rep("=", WIDTH)
        lines[2] = phrases.clock(pic.from, env) .. " to " .. phrases.clock(pic.to, env)
    elseif pic.kind == "book" then
        local sum = 0
        for _, n in ipairs(pic.marks) do sum = sum + n end
        local line = {}
        for i, n in ipairs(pic.marks) do
            local width = math.max(1, math.floor(4 * WIDTH * n / math.max(1, sum) + 0.5))
            local black = i <= pic.done and width or i == pic.done + 1 and math.floor(width * pic.part + 0.5) or 0
            line[i] = string.rep("#", black) .. string.rep(".", width - black)
        end
        lines = wrapped(table.concat(line, " "), 84)
    else
        for _, row in ipairs(pic.rows) do
            local label = row.label.weekday and phrases.weekday_short(row.label.weekday, env)
                or phrases.text(row.label[1], {}, env)
            local marks = {}
            for i, n in ipairs(row) do
                marks[i] = string.rep("=", math.max(1, math.floor(WIDTH * n / pic.full + 0.5)))
            end
            if row.gap then lines[#lines + 1] = "" end
            lines[#lines + 1] = ("%-8s %s"):format(label, table.concat(marks, " "))
        end
    end
    return lines
end

function tool.print_page(page, env, out)
    env, out = env or tool.env(page), out or print
    local function say(item)
        local text = tool.text(item, page, env)
        for _, line in ipairs(text and wrapped(text, 84) or {}) do out("          " .. line) end
    end
    for i, screen in ipairs(page.screens) do
        local folio = ("%d of %d"):format(i, #page.screens)
        out(((" %-8s %s"):format(folio, screen.label and tool.text(screen.label, page, env) or ""):gsub("%s+$", "")))
        out("          ** " .. tool.text(screen.big, page, env) .. " **")
        if screen.pic then
            for _, line in ipairs(picture(screen.pic, env)) do
                out((("            " .. line):gsub("%s+$", "")))
            end
        end
        say(screen.cap)
        for n = 1, 2 do say(screen.says[n]) end
        for _, row in ipairs(screen.rows or {}) do
            local left, right = tool.text(row[1], page, env), tool.text(row[2], page, env)
            out("          - " .. left .. (right and ": " .. right or ""))
        end
        say(screen.foot)
        out("")
    end
end

local function print_short(page, env)
    local line = {}
    for i, screen in ipairs(page.screens) do
        if i <= 2 or screen.tell then
            line[#line + 1] = ("%-5s %s | %s"):format(screen.id, tool.text(screen.big, page, env),
                tool.text(screen.says[1], page, env) or "")
        end
    end
    print(("Day %-3d %s"):format(page.day_no, table.concat(line, "\n        ")))
end

if as_module then return tool end

-- The command line ----------------------------------------------------------------------------------

local options, i = { days = "1,3,8,15,29" }, 1
while arg[i] do
    local name = arg[i]:match("^%-%-(%w+)$")
    if name == "speed" or name == "short" or name == "24h" then
        options[name] = true
    elseif (name == "in" or name == "days") and arg[i + 1] then
        options[name] = arg[i + 1]
        i = i + 1
    else
        io.stderr:write("unknown: " .. arg[i] .. "\n")
        os.exit(2)
    end
    i = i + 1
end
if not options["in"] then
    io.stderr:write("luajit tools/profile_people.lua --in file.jsonl [--days 1,3,8,15,29] [--speed] [--24h] [--short]\n")
    os.exit(2)
end

local wanted, last_day = {}, 0
for day in options.days:gmatch("%d+") do
    wanted[tonumber(day)] = true
    last_day = math.max(last_day, tonumber(day))
end
tool.walk(options["in"], { last_day = last_day, speed = options.speed }, function(page)
    if not wanted[page.day_no] then return end
    local env = tool.env(page, options["24h"])
    if options.short then return print_short(page, env) end
    print(("===== Day %d: %s, %s, %s ====="):format(page.day_no,
        phrases.text("details.date", { day = env.today }, env):gsub("\194\160", " "),
        phrases.clock((page.now_ts + 60 * page.offset) % DAY_S / 60, env):gsub("\194\160", " "),
        page.has_read and "after the last page of the day" or "no reading today"))
    print("")
    tool.print_page(page, env)
end)
