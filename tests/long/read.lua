-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Somebody reads a whole book in KOReader, with and without the plugin. See README.md.

    cd "$KOREADER_DIR"
    KO_HOME=$(mktemp -d) ./luajit PLUGIN/tests/long/read.lua PLUGIN BOOK [name=value ...]

    plugin=0       without our plugin; line=0  without the line in the margin
    pages=N        ends after so many pages; else at the end of the book
    from=0.4       begins there, by a jump, after 30 pages at the beginning
    font=22        size of the letters; font2=26 the size from a quarter of the reading on
    columns=2      two pages side by side on a turned screen
    wpm=240        words a minute of this reader
    perday=40      pages a day, about
    slow=20        the device takes so many times longer than this PC
    events=0       no jumps, font change or turning back
    story=1        prints the profile page three times
    mem=1          forgets its own notes every 500 pages, to see what the plugin keeps

Time is the CPU time of this process, `slow` times over, plus the seconds that the reader
reads or sleeps. So the plugin's own limits per slice work as on the device, all times
printed are times of the device, and it doesn't matter what else this PC does.
]]

io.stdout:setvbuf("line")
os.setlocale("C", "numeric")
local ROOT, BOOK = arg[1], arg[2]
local opt = { plugin = 1, line = 1, pages = 1e9, from = 0, font = 22, font2 = 0, columns = 1, wpm = 240, perday = 40, slow = 20,
    events = 1, story = 0, mem = 0 }
for i = 3, #arg do
    local name, value = arg[i]:match("^(%w+)=([%d.]+)$")
    assert(opt[name], "unknown: " .. arg[i])
    opt[name] = tonumber(value)
end
local home = assert(os.getenv("KO_HOME"), "KO_HOME is missing")
assert(not home:find("/.config/koreader", 1, true), "not with the real settings")

require("setupkoenv")
package.path = ROOT .. "/?.lua;" .. package.path
rawset(_G, "TEST_ROOT", ROOT)
rawset(_G, "G_defaults", require("luadefaults"):open())
local DataStorage = require("datastorage")
rawset(_G, "G_reader_settings", require("luasettings"):open(DataStorage:getDataDir() .. "/settings.reader.lua"))
math.randomseed(7)

-- The windows of the other tests, but on the screen of a Kindle.
local W, H = 1236, 1648
if opt.columns == 2 then W, H = H, W end
local ffi = require("ffi")
ffi.cdef("int setenv(const char *name, const char *value, int overwrite); int malloc_trim(size_t pad);")
ffi.C.setenv("EMULATE_READER_DPI", "300", 1)
local file = assert(io.open(ROOT .. "/tests/fixtures/books/reader.lua"))
local text = file:read("*a"):gsub('ffi%.cdef%b()', "", 1)
file:close()
local count
text, count = text:gsub('EMULATE_READER_W = "%d+", EMULATE_READER_H = "%d+"',
    ('EMULATE_READER_W = "%d", EMULATE_READER_H = "%d"'):format(W, H))
assert(count == 1, "reader.lua has changed")
local reader = assert(loadstring(text, "@reader.lua"))()

-- The clock --------------------------------------------------------------------------------

local time = require("ui/time")
local moved, hidden = 5e9, 0 -- microseconds
local function cpu_us() return os.clock() * 1e6 - hidden end
local function now() return math.floor(cpu_us() * opt.slow + moved) end
time.now, time.monotonic, time.monotonic_coarse, time.boottime_or_realtime_coarse = now, now, now, now
-- What this program does for itself takes no time.
local function unseen(fn, ...)
    local began = os.clock()
    local a, b, c = fn(...)
    hidden = hidden + (os.clock() - began) * 1e6
    return a, b, c
end
local function ms_since(began) return (now() - began) / 1000 end

local UIManager = require("ui/uimanager")
local ReaderUI = require("apps/reader/readerui")
local Event = require("ui/event")
local logger = require("logger")
local problems = {}
for _, level in ipairs({ "warn", "err" }) do
    local real = logger[level]
    logger[level] = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        problems[#problems + 1] = table.concat(parts, " ")
        return real(...)
    end
end

-- Sending the picture to the window of the PC is no work of the device, whose screen does
-- that by itself. Counted, because on the device every time is a refresh to look at.
local refreshes, refreshed = 0, {}
require("device").screen._render = function()
    refreshes = refreshes + 1
    refreshed[refreshes] = now()
end

-- Costs --------------------------------------------------------------------------------------

local costs, order, page_no = {}, {}, 0
local function note(name, ms)
    if not costs[name] then
        costs[name] = {}
        order[#order + 1] = name
    end
    table.insert(costs[name], { ms, page_no })
end

local function wrap(object, prefix, names)
    for _, name in ipairs(names) do
        local real = object[name]
        if real then
            object[name] = function(...)
                local began = now()
                local a, b, c, d = real(...)
                note(prefix .. name, ms_since(began))
                return a, b, c, d
            end
        else
            print("no such function: " .. prefix .. name)
        end
    end
end

local function median(list, share)
    local sorted = {}
    for i, value in ipairs(list) do sorted[i] = value end
    table.sort(sorted)
    return sorted[math.max(1, math.ceil(#sorted * (share or 0.5)))]
end

local function pump()
    for _ = 1, 100 do
        UIManager:_checkTasks()
        UIManager:_repaint()
        if not UIManager._task_queue_dirty then return end
    end
    error("KOReader never comes to rest")
end

-- The seconds go by; what is due meanwhile is done, each thing measured.
local function rest(seconds)
    local stop = now() + seconds * 1e6
    while true do
        local next_task = UIManager._task_queue[#UIManager._task_queue]
        if not next_task or next_task.time > stop then break end
        moved = moved + math.max(0, next_task.time - now())
        local began = now()
        pump()
        note("a task while reading", ms_since(began))
    end
    moved = moved + math.max(0, stop - now())
end

local function input(event)
    UIManager.event_hook:execute("InputEvent")
    UIManager:handleInputEvent(event)
    pump()
end

-- The plugin ------------------------------------------------------------------------------------

local WALL = 1767225600 + 14 * 3600 -- 19:30 in India
local recorder, history
local rests = 0
local function start_plugin(keep)
    recorder = reader.start_plugin(keep)
    recorder.boot = function() return now() / 1e6 end
    recorder.wall = function() return WALL + now() / 1e6, 330 end
    for i = 1, 20 do
        local name, value = debug.getupvalue(recorder.forget, i)
        if name == "history" then history = value end
    end
    wrap(assert(history), "history:", { "open", "flush", "load_model", "relearn_slice", "catch_up_slice", "put_states",
        "learn", "feed" })
    local wrapped = {}
    local function once(module, name, prefix, names)
        local real = module[name]
        module[name] = function(...)
            local object = real(...)
            local class = object and getmetatable(object).__index
            if class and not wrapped[class] then
                wrapped[class] = true
                wrap(class, prefix, names)
            end
            return object
        end
    end
    once(recorder, "new", "recorder:", { "open", "attach", "add_toc", "find_checksum", "painted", "arrive",
        "count_page",
        "note_chapter", "ask_model" })
    once(require("readingprofile_display"), "new", "display:", { "turned", "painted", "count", "work_out" })
    once(require("readingprofile_predictor"), "new", "predictor:",
        { "chain", "slice", "finish", "pages_before", "left" })
    -- It rests when the last pages took too long to count.
    local class = require("readingprofile_predictor")
    local real_new, is_watched = class.new, false
    class.new = function(...)
        local object = real_new(...)
        local methods = getmetatable(object).__index
        if not is_watched then
            is_watched = true
            local real = methods.is_too_slow
            methods.is_too_slow = function(self)
                local before, last_costs = self.rest, self.costs
                local answer = real(self)
                if answer and not before then
                    rests = rests + 1
                    local list = {}
                    for i, ms in ipairs(last_costs) do list[i] = ("%.0f"):format(ms) end
                    local counted = 0
                    for _ in pairs(self.units) do counted = counted + 1 end
                    print(("  counting rests from page %d, turn %d, %d pages counted: the last took %s ms"):format(
                        self.ui.rolling.current_page, page_no, counted, table.concat(list, ", ")))
                end
                return answer
            end
        end
        return object
    end
end

local function memory()
    collectgarbage()
    collectgarbage()
    local function in_all()
        return tonumber(io.open("/proc/self/status"):read("*a"):match("VmRSS:%s*(%d+)")) / 1024
    end
    local before = in_all()
    -- What was freed but not given back: a leak stays.
    ffi.C.malloc_trim(0)
    return ("%.1f MB Lua, %d MB in all, %d in use"):format(collectgarbage("count") / 1024, before, in_all())
end

-- The book ---------------------------------------------------------------------------------------

local ui
local words = {}
local function words_on(page)
    if words[page] then return words[page] end
    local doc = ui.document
    local sum = 0
    if page < doc:getPageCount() then
        local s = require("document/credocument").getTextFromXPointers(doc, doc:getPageXPointer(page),
            doc:getPageXPointer(page + 1))
        for _ in (s or ""):gmatch("%S+") do sum = sum + 1 end
    end
    words[page] = sum
    return sum
end
-- What read_page takes on average, with its pauses.
local PAUSES, PAUSE_S = 0.02, 80
local function true_s(page) return (words_on(page) * 60 / opt.wpm + 0.4) * math.exp(0.25 ^ 2 / 2) + PAUSES * PAUSE_S end
local function true_range(from, to)
    local sum = 0
    for page = from, to do sum = sum + true_s(page) end
    return sum
end

local function page_count() return ui.document:getPageCount() end
local function current() return ui.rolling.current_page end

local function in_view() return ui.document:getVisiblePageNumberCount() end
local function plugin_of() return ui.readingprofile end

local first_line -- { turns, seconds since the opening } until the chapter's time is said
local opened_at
local shown = {} -- { where in the chapter, where in the book, minutes, true minutes }
local function look(tag)
    local plugin = plugin_of()
    local d = plugin and plugin.display
    if not d then return end
    if opened_at and not first_line and d.line.key == "left" then
        first_line = { page_no, (now() - opened_at) / 1e6 }
        print(("the line first says a time after %d turns, %.0f s"):format(first_line[1], first_line[2]))
    end
    local page = current()
    local target = ui.toc:getNextChapter(page)
    local last = target and target - 1 or page_count()
    local first = page
    while first > 1 and not ui.toc:isChapterStart(first) and page - first < 400 do first = first - 1 end
    local left_s = true_range(page, last)
    local line = d.line
    shown[#shown + 1] = { page = page, key = line.key, minutes = line.minutes, about = line.about,
        true_min = left_s / 60,
        share = (page - first) / math.max(1, last - first), size = last - first + 1, tag = tag,
        is_last_chapter = not target, at = page / page_count(), n = page_no }
end

local function normal()
    return math.sqrt(-2 * math.log(1 - math.random())) * math.cos(2 * math.pi * math.random())
end

local function turn(direction)
    local ges = { ges = "swipe", direction = direction or "west", distance = 300, time = now(),
        pos = require("ui/geometry"):new{ x = math.floor(W / 2), y = math.floor(H / 2), w = 0, h = 0 } }
    local began, before = now(), refreshes
    input(Event:new("Gesture", ges))
    note("page turn", ms_since(began))
    note("page turn, until the page is seen", ((refreshed[before + 1] or now()) - began) / 1000)
    note("page turn, number of refreshes", refreshes - before)
    page_no = page_no + 1
    unseen(look)
end

local function read_page()
    local s = 0
    for page = current(), math.min(page_count(), current() + in_view() - 1) do
        s = s + (unseen(words_on, page) * 60 / opt.wpm + 0.4) * math.exp(0.25 * normal())
        if math.random() < PAUSES then s = s + PAUSE_S * (0.5 + math.random()) end
    end
    rest(s)
end

-- The profile ------------------------------------------------------------------------------------

local days_said = {}
local function today() return math.floor((WALL + now() / 1e6 + 330 * 60) / 86400) end

local function clean(s) return s and (s:gsub("\194\160", " ")) or "" end

-- The last page of the story; for a reader in the notes, that of the book. Among our books
-- only "Notes" stands for the end of a story.
local function story_end(page)
    for _, item in ipairs(ReaderUI.instance.toc.toc or {}) do
        if item.title == "Notes" and item.depth == 1 and page < item.page then return item.page - 1 end
    end
    return page_count()
end

local function open_profile(with_story)
    if opt.plugin == 0 then return end
    local began = now()
    plugin_of():openPage()
    pump()
    note("profile page opens", ms_since(began))
    unseen(function()
        local window = UIManager:getTopmostVisibleWidget()
        local data = window and window.data
        if not data then return print("  profile: no data yet") end
        local parts, left = data.parts, data.parts.left
        local page = current()
        if left then
            print(("  profile at page %d of %d: book left %.0f min, truly %.0f"):format(page, page_count(),
                left.left_s / 60, true_range(page, story_end(page)) / 60))
        else
            print("  profile at page " .. page .. ": no time left in the book")
            for _, speed in ipairs(data.speeds) do
                print(("    speed in %s: %.0f words a minute, %.0f to %.0f%s, from %d words"):format(speed.lang,
                    speed.wpm, speed.low, speed.high, speed.learning and ", still learning" or "",
                    data.snap.langs[speed.lang].units))
            end
        end
        if parts.day then
            days_said[#days_said + 1] = { today(), parts.day.around_day, parts.day.by_day, parts.day.first_guess }
        elseif parts.day_why then
            print("  finish day: " .. parts.day_why)
        end
        if with_story and opt.story == 1 then
            local profile = require("readingprofile_profile")
            for _, item in ipairs(data.screens or {}) do
                local line = { "    " .. clean(profile.text(item.big, data.env)) }
                for _, more in ipairs({ item.cap or false, item.says and item.says[1] or false,
                    item.says and item.says[2] or false }) do
                    if more then line[#line + 1] = clean(profile.text(more, data.env)) end
                end
                print(table.concat(line, " | "))
            end
        end
    end)
    local window = UIManager:getTopmostVisibleWidget()
    if window and window.leave then window:leave() end
    pump()
end

-- A day ------------------------------------------------------------------------------------------------

local function sleep(seconds)
    input(Event:new("Suspend"))
    moved = moved + seconds * 1e6
    input(Event:new("Resume"))
end

local function until_evening()
    local clock = WALL + now() / 1e6
    -- Now and then a day without the book.
    local days = math.random() < 0.15 and 2 or 1
    sleep((math.floor((clock - WALL) / 86400) + days) * 86400 + WALL + 1800 * math.random() - clock)
end

-- The run ------------------------------------------------------------------------------------------------

local function open_book(what)
    local began, before = now(), refreshes
    ReaderUI:showReader(BOOK)
    pump()
    note(what, ms_since(began))
    -- The first refresh is KOReader's "Opening file".
    note(what .. ", until the page is seen", ((refreshed[before + 2] or now()) - began) / 1000)
    note(what .. ", number of refreshes", refreshes - before)
    ui = assert(ReaderUI.instance, "the book didn't open")
    opened_at, first_line = now(), nil
    rest(2)
end

-- Where an earlier run stopped.
require("docsettings"):open(BOOK):purge()
G_reader_settings:saveSetting("copt_font_size", opt.font)
if opt.columns == 2 then G_reader_settings:saveSetting("copt_visible_pages", 2) end
if opt.plugin == 1 then
    start_plugin()
    if opt.line == 0 then G_reader_settings:saveSetting("readingprofile", { line = "off" }) end
else
    reader.use_plugins({})
end
print(("== %s %s"):format(BOOK:match("([^/]+)%.epub$"), table.concat(arg, " ", 3)))
-- The first opening also loads KOReader's own parts and makes its cache: only the later
-- ones can be compared.
open_book("first opening")
print(("%d pages, %d side by side, memory after opening: %s"):format(page_count(),
    ui.document:getVisiblePageCount(), memory()))
reader.close()
for _ = 1, 4 do
    open_book("opening again")
    reader.close()
end
open_book("opening again")

local start_page, last_day = current(), nil
local function text_of_line()
    local d = plugin_of() and plugin_of().display
    return d and d.text or "nothing"
end
print("line after opening: " .. unseen(text_of_line))

local today_pages, plan = 0, opt.perday
local total = math.min(opt.pages, math.ceil(page_count() / in_view()) + 200)
local jumped, stories = false, { 0.1, 0.5, 0.95 }
local sizes = {}
local is_done, story_day
for i = 1, total do
    if opt.from > 0 and not jumped and i == 31 then
        jumped = true
        input(Event:new("GotoPage", math.floor(page_count() * opt.from)))
        page_no = page_no + 1
        unseen(look, "jump")
    end
    read_page()
    if opt.events == 1 and i == math.floor(total / 4) and opt.font2 > 0 then
        input(Event:new("SetFontSize", opt.font2))
        words = {}
        rest(3)
        print(("font changed, now page %d of %d, line: %s"):format(current(), page_count(), text_of_line()))
        total = math.min(opt.pages, i + math.ceil((page_count() - current()) / in_view()) + 50)
    end
    if opt.events == 1 and i % 150 == 0 then
        for _ = 1, 3 do turn("east") rest(4) end
        for _ = 1, 3 do turn("west") rest(4) end
    end
    if opt.events == 1 and i % 211 == 0 then
        -- A look at a chapter further on, and back.
        local back, there = current(), ui.toc:getNextChapter(math.min(page_count(), current() + 60))
        if there then
            input(Event:new("GotoPage", there))
            rest(6)
            input(Event:new("GotoPage", back))
            rest(3)
        end
    end
    local at = current() + in_view() - 1
    if not story_day then
        if at < page_count() and at >= story_end(current()) then story_day = today() end
    end
    if stories[1] and at / page_count() >= stories[1] and opt.pages > 1e6 or i == total then
        table.remove(stories, 1)
        open_profile(true)
    elseif i % 60 == 0 then
        open_profile()
    end
    if at >= page_count() then
        is_done = true
        last_day = today()
        break
    end
    turn()
    if page_no % 500 == 0 then
        -- Without what this program itself notes for every page.
        if opt.mem == 1 then
            for name in pairs(costs) do costs[name] = {} end
            shown, words, refreshed, refreshes = {}, {}, {}, 0
        end
        print(("memory after %d pages: %s"):format(page_no, memory()))
    end
    today_pages = today_pages + 1
    if today_pages >= plan then
        until_evening()
        today_pages, plan = 0, math.max(8, opt.perday * (1 + 0.3 * normal()))
    end
    if i % 100 == 0 then sizes[#sizes + 1] = collectgarbage("count") / 1024 end
end
if is_done then
    turn() -- past the end
    print("read to the end; the line on the last page: " .. text_of_line())
    local top = UIManager:getTopmostVisibleWidget()
    if top ~= ui then UIManager:close(top) end
    open_profile(true)
end
print(("read %d pages from page %d to %d; memory: %s"):format(page_no, start_page, current(), memory()))

local began = now()
reader.close()
note("closing", ms_since(began))
if opt.plugin == 1 then
    recorder.stop()
    local size = require("libs/libkoreader-lfs").attributes(reader.db_path, "size")
    local rows = reader.rows()
    print(("history: %.0f kB for %d page views, %d predictions, %d other rows"):format(size / 1024, #rows.page_view,
        #rows.prediction, #rows.coverage + #rows.reader_event + #rows.book_event + #rows.perf))
    local json = 0
    for _, toc in ipairs(rows.toc_snapshot) do json = json + #require("readingprofile_jsonl").encode(toc) end
    print(("contents: %d snapshots, %.0f kB"):format(#rows.toc_snapshot, json / 1024))
    -- A second reader's evening: everything is loaded again.
    start_plugin(true)
    open_book("opening with this history")
    open_profile()
    reader.close()
    recorder.stop()
end

-- What came out -------------------------------------------------------------------------------------------

print(("%-46s %6s %8s %8s %8s   %s"):format("ms on the device", "n", "median", "99 %", "worst",
    "median by quarter; worst at"))
for _, name in ipairs(order) do
    local all, worst, at, quarters = {}, 0, 0, { {}, {}, {}, {} }
    for i, item in ipairs(costs[name]) do
        all[i] = item[1]
        if item[1] > worst then worst, at = item[1], item[2] end
        table.insert(quarters[math.min(4, 1 + math.floor(4 * (i - 1) / #costs[name]))], item[1])
    end
    local parts = {}
    for q = 1, 4 do parts[q] = quarters[q][1] and ("%.1f"):format(median(quarters[q])) or "-" end
    print(("%-46s %6d %8.1f %8.1f %8.1f   %s; %d"):format(name, #all, median(all), median(all, 0.99), worst,
        table.concat(parts, " "), at))
end

local groups, names = {}, {}
local function add(name, item)
    if not groups[name] then
        groups[name] = {}
        names[#names + 1] = name
    end
    table.insert(groups[name], item)
end
for _, item in ipairs(shown) do
    if item.n > 30 then
        add("all", item)
        add(item.share < 0.1 and "start of a chapter" or item.share < 0.9 and "middle" or "end of a chapter", item)
        if item.size > 60 then add("chapters over 60 pages", item) end
        if item.is_last_chapter then add("last chapter", item) end
        add("book, " .. (item.at < 0.33 and "first" or item.at < 0.67 and "second" or "last") .. " third", item)
    end
end
print("time left in the chapter, against this reader's true pace")
for _, name in ipairs(names) do
    local errors, over, none, late = {}, {}, 0, 0
    for _, item in ipairs(groups[name]) do
        if item.key == "left" then
            local off = item.minutes - item.true_min
            errors[#errors + 1] = math.abs(off)
            if item.true_min >= 5 then over[#over + 1] = math.abs(off) / item.true_min end
            late = late + (off > 0 and 1 or 0)
        elseif item.key ~= "last_page" then
            none = none + 1
        end
    end
    local function show(list, share, form) return list[1] and form:format(median(list, share)) or "-" end
    local form = "  %-24s %5d pages, nothing said on %4d; off by %s min, 90 %% within %s; "
        .. "over 5 min: %s %%, 90 %% %s; too long %s %%"
    local shares = {}
    for i, value in ipairs(over) do shares[i] = 100 * value end
    print(form:format(name, #groups[name], none, show(errors, 0.5, "%.1f"), show(errors, 0.9, "%.1f"),
        show(shares, 0.5, "%.0f"), show(shares, 0.9, "%.0f"),
        errors[1] and ("%.0f"):format(100 * late / #errors) or "-"))
end
for _, said in ipairs(days_said) do
    print(("  finish day said %s days ahead: in %d, by %s%s; truly %s"):format(last_day and last_day - said[1] or "?",
        said[2] - said[1], said[3] and said[3] - said[1] or "-", said[4] and " (first guess)" or "",
        last_day and "in " .. (story_day or last_day) - said[1] or "not finished"))
end
print(("counting rested %d times"):format(rests))
print(("problems in the log: %d"):format(#problems))
for i = 1, math.min(10, #problems) do print("  " .. problems[i]:sub(1, 200)) end
os.exit(0)
