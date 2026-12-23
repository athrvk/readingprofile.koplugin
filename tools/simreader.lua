-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Writes the reading history of a made-up reader, as an export file (JSON Lines,
format 1; docs/contracts.md). Needs nothing but LuaJIT.

    luajit tools/simreader.lua --reader steady --books 2 --days 8 --seed 1 --out file.jsonl

    steady      the same pace all the time
    distracted  long pauses at random; the device falls asleep in some of them
    weekend     reads on Saturday and Sunday only, for one to two hours at a time
    speeding    reads faster from the middle of each book on
    sleepy      the device sleeps before a page is finished
    bilingual   English and Hindi books in turn, and much slower in Hindi

With --script cjk the books are in a script without spaces: the text is in
cjk_chars, with a few words in between, and speeds are units a minute as always.
The bilingual reader has scripts of their own, so --script is refused there.

All of them flip, turn back, jump, change the font and use automatic turns.
The same options always give the same bytes. The header holds the `truth`:

    clean_wpm            a page read undisturbed lasts
                         units x 60 / clean_wpm + TURN_COST_S on average
    page_noise_sd        spread of that time, turn cost aside, from page to page
    pause_share          share of read pages with a pause; it lasts from
    pause_min_s, _max_s  the one to the other
    suspend_setting_s    the device sleeps after this long without a touch
    pace_change_progress, clean_wpm_before, clean_wpm_after
                         "speeding" only: the place in the book, by units, and
                         the two speeds. clean_wpm is then the average over the
                         undisturbed pages of this file
    clean_wpm_by_language
                         "bilingual" only: the speed for each book.text_language.
                         clean_wpm is the average, as for "speeding"
    seed, books, days, script
                         the options

Every page that looks undisturbed was read from top to bottom at the true
speed: a page read only in part always shows it in its row. The one exception
is a short pause of the distracted reader, which no recorder could see either.

As a module:

    local simreader = require("tools.simreader")
    simreader.lines({ reader = "steady", books = 2, days = 8, seed = 1, script = "latin" }) -> list of lines
    simreader.main(args) -> true | nil, err
]]

local as_module = ... == "tools.simreader"
if not as_module then
    local root = arg[0]:match("^(.*)/tools/[^/]+$") or (arg[0]:match("^tools/") and ".") or ".."
    package.path = root .. "/?.lua;" .. package.path
end

local C = require("readingprofile_constants").defaults
local schema = require("readingprofile_schema")
local jsonl = require("readingprofile_jsonl")

local FEATURE_VERSION = 1 -- textstats.FEATURE_VERSION the counts stand for
local PLUGIN_VERSION = "0.0.0"
local UTC_OFFSET_MIN = 120
local FIRST_DAY = 1704499200 -- a Saturday, 2024-01-06 00:00 UTC
local DAY = 86400
local MAX_SITTINGS_A_DAY = 12
local COVER = 1 -- the first page: a picture without text
local MIN_PAGE_UNITS = 40

local READERS = {
    steady = { wpm = 205, noise = 0.06, pause_share = 0, pause_min_s = 0, pause_max_s = 0,
        suspend_s = 600, sittings = 2, minutes = { 9, 14 }, slack = 1.15 },
    distracted = { wpm = 265, noise = 0.15, pause_share = 0.07, pause_min_s = 20, pause_max_s = 1200,
        suspend_s = 600, sittings = 2, minutes = { 12, 20 }, slack = 1.8 },
    weekend = { wpm = 185, noise = 0.12, pause_share = 0.01, pause_min_s = 400, pause_max_s = 900,
        suspend_s = 900, sittings = 1, minutes = { 65, 110 }, slack = 1.2, weekend = true },
    speeding = { wpm = 170, wpm_after = 280, change = 0.5, noise = 0.1, pause_share = 0.01,
        pause_min_s = 400, pause_max_s = 900, suspend_s = 600, sittings = 2, minutes = { 9, 14 },
        slack = 1.0 },
    sleepy = { wpm = 160, noise = 0.12, pause_share = 0.02, pause_min_s = 60, pause_max_s = 600,
        suspend_s = 60, sittings = 2, minutes = { 9, 14 }, slack = 1.2 },
    bilingual = { by_language = { en = 300, hi = 110 }, scripts = { "latin", "devanagari" }, noise = 0.04,
        pause_share = 0, pause_min_s = 0, pause_max_s = 0, suspend_s = 600, sittings = 2,
        minutes = { 10, 15 }, slack = 1.15 },
}

-- Chance ------------------------------------------------------------------------------

local Random = {}
Random.__index = Random

-- A generator of its own: math.random differs between builds of Lua.
local function random_from(name)
    local state = 1
    for i = 1, #name do state = (state * 65599 + name:byte(i)) % 2147483646 end
    local r = setmetatable({ state = state + 1 }, Random)
    for _ = 1, 10 do r:unit() end
    return r
end

function Random:unit() -- 0 < x < 1
    self.state = self.state * 48271 % 2147483647
    return self.state / 2147483647
end

function Random:between(low, high)
    return low + (high - low) * self:unit()
end

function Random:whole(low, high) -- both included
    return low + math.floor((high - low + 1) * self:unit())
end

function Random:chance(share)
    return self:unit() < share
end

function Random:pick(list)
    return list[self:whole(1, #list)]
end

-- Close to a normal distribution, never beyond 3: the mean stays exactly 0.
function Random:normal()
    while true do
        local sum = -6
        for _ = 1, 12 do sum = sum + self:unit() end
        if sum >= -3 and sum <= 3 then return sum end
    end
end

function Random:hex(digits)
    local out = {}
    for i = 1, digits do out[i] = string.format("%x", self:whole(0, 15)) end
    return table.concat(out)
end

-- Times are multiples of 1/8 second. Such sums are exact, so a page ends
-- precisely when the next one starts, and total = awake + asleep holds.
local function eighths(seconds)
    return math.floor(seconds * 8 + 0.5) / 8
end

-- Books ---------------------------------------------------------------------------------

-- words: share of words among the units; in cjk they are such as names in Latin
-- letters. marks: vowel signs for each letter. layout: part of the layout's name.
local SCRIPTS = {
    latin = { language = "en", hyphenation = "English_US.pattern", layout = "", words = 1, marks = 0,
        capitals = true, common_words = true },
    cjk = { language = "ja", hyphenation = "off", layout = "ja-", words = 0.01, marks = 0, capitals = true },
    devanagari = { language = "hi", hyphenation = "off", layout = "hi-", words = 1, marks = 0.5 },
}
-- What --script may choose. The default is the first.
local SCRIPT_CHOICE = { "latin", "cjk" }

-- How often words have 1, 2, ... 15, 16 or more letters.
local WORD_LENGTHS = { 30, 170, 210, 165, 110, 90, 80, 60, 40, 22, 11, 6, 3, 1, 1, 1 }
local WORD_LENGTHS_SUM = 0
for _, weight in ipairs(WORD_LENGTHS) do WORD_LENGTHS_SUM = WORD_LENGTHS_SUM + weight end
local SENTENCE_LIMITS = { 5, 10, 15, 20, 30, 40, 60, math.huge }

local function zeros(n)
    local list = {}
    for i = 1, n do list[i] = 0 end
    return list
end

-- What textstats.count might say about a page of this many units.
local function page_counts(r, units, script)
    local wl_hist, sl_hist = zeros(16), zeros(8)
    if units == 0 then
        return { words = 0, chars = 0, sentences = 0, paragraphs = 0, wl_hist = wl_hist, sl_hist = sl_hist,
            quotes = 0, digits = 0, punct = 0, capitals = 0, cjk_chars = 0,
            uncommon_words = script.common_words and 0 or nil }
    end
    local words = units
    if script.words < 1 then
        words = 0
        for _ = 1, units do
            if r:chance(script.words) then words = words + 1 end
        end
    end
    local letters, digits = 0, 0
    for _ = 1, words do
        local x, length = r:whole(1, WORD_LENGTHS_SUM), 1
        while x > WORD_LENGTHS[length] do
            x = x - WORD_LENGTHS[length]
            length = length + 1
        end
        wl_hist[length] = wl_hist[length] + 1
        if length == 16 then length = r:whole(16, 19) end
        letters = letters + length
        if length <= 4 and r:chance(0.01) then digits = digits + length end
    end
    local sentences, left = 0, units
    while left > 0 do
        local length = r:whole(3, 14) + r:whole(0, 14)
        if left - length < 3 then length = left end
        local bucket = 1
        while length > SENTENCE_LIMITS[bucket] do bucket = bucket + 1 end
        sl_hist[bucket] = sl_hist[bucket] + 1
        sentences = sentences + 1
        left = left - length
    end
    local quotes = 2 * r:whole(0, 5)
    local punct = sentences + r:whole(0, sentences)
    local counts = { words = words, sentences = sentences, wl_hist = wl_hist, sl_hist = sl_hist,
        quotes = quotes, digits = digits, punct = punct, cjk_chars = units - words }
    counts.chars = letters + math.floor(letters * script.marks) + counts.cjk_chars + quotes + punct + r:whole(0, 4)
    counts.paragraphs = math.ceil(sentences / r:whole(2, 5))
    if script.common_words then
        counts.capitals = sentences + r:whole(0, 8)
        counts.uncommon_words = math.floor(words * r:between(0.02, 0.09))
    else
        -- Numbers have no capitals.
        counts.capitals = script.capitals and digits == 0 and r:whole(0, words) or 0
    end
    return counts
end

-- The text is a row of units: chapters, and in them places counted from the start.
local function new_book(seed, number, units, script)
    local r = random_from(seed .. "/book/" .. number)
    local book = { number = number, script = script, seed = seed .. "/text/" .. number,
        chapters = {}, units = 0, views = 0, at = 0, seconds = 0, seconds_pages = 0, highlights = 0, notes = 0,
        md5 = r:hex(32), toc_hash = r:hex(32), labels = number % 2 == 0, layouts = {} }
    while #book.chapters < 3 or units - book.units > 700 do
        local length = r:whole(900, 1900)
        book.chapters[#book.chapters + 1] = { start = book.units, units = length }
        book.units = book.units + length
    end
    book.size = book.units * 6 + r:whole(20000, 90000)
    return book
end

-- The first file of the book holds the cover, the next ones a chapter each.
local function xpointer(chapter, place)
    return string.format("/body/DocFragment[%d]/body/p[%d]/text().%d", chapter + 1,
        math.floor(place / 60) + 1, place % 60 * 6)
end

-- The pages of a book in one font size.
local function pages_of(book, font_size)
    if book.layouts[font_size] then return book.layouts[font_size] end
    local capacity = math.floor(230 * (22 / font_size) ^ 2)
    local pages = { { start = 0, units = 0, xp = "/body/DocFragment[1]/body/div/img",
        counts = page_counts(nil, 0, book.script), images = 1 } }
    for c, chapter in ipairs(book.chapters) do
        local place = 0
        while place < chapter.units do
            local r = random_from(table.concat({ book.seed, font_size, c, place }, "/"))
            local units = r:whole(math.floor(capacity * 0.88), math.floor(capacity * 1.12))
            if chapter.units - place - units < MIN_PAGE_UNITS then units = chapter.units - place end
            pages[#pages + 1] = { start = chapter.start + place, units = units, xp = xpointer(c, place),
                counts = page_counts(r, units, book.script), images = r:chance(0.03) and 1 or 0,
                chapter = c, first = place == 0 }
            if place == 0 then chapter[font_size] = #pages end
            place = place + units
        end
    end
    book.layouts[font_size] = pages
    return pages
end

-- The reader and the device -----------------------------------------------------------------

local Reader = {}
Reader.__index = Reader

function Reader:add(name, row)
    if not row.id then
        self.ids[name] = self.ids[name] + 1
        row.id = self.ids[name]
    end
    row.type = name
    local rows = self.rows[name]
    rows[#rows + 1] = row
    return row.id
end

function Reader:log(name, kind, value, more)
    local row = more or {}
    row.ts, row.utc_offset_min, row.kind, row.value = row.ts or self.now, UTC_OFFSET_MIN, kind, value
    return self:add(name, row)
end

function Reader:event(kind, value, more)
    local row = more or {}
    if self.view then row.book_id, row.page_view_id = self.book.id, self.view.id end
    return self:log("reader_event", kind, value, row)
end

function Reader:light()
    local hour = (self.now + 60 * UTC_OFFSET_MIN) % DAY / 3600
    if hour >= 19 then return 12, 40, self.r:whole(0, 5) end
    return 0, 0, self.r:whole(80, 400)
end

-- Frontlight and warmth at open and at every wake, but once per page view.
function Reader:log_light()
    local brightness, warmth, room = self:light()
    if not self.view.light then
        self:event("frontlight", brightness)
        self:event("warmth", warmth)
        self.view.light = true
    end
    self:event("room_light", room)
end

function Reader:layout_id()
    local font_size, script = self.font_size, self.book.script
    local name = "made-up-layout-" .. script.layout .. font_size
    if not self.layouts[name] then
        self.layouts[name] = self:add("layout", { hash = name,
            font_face = "Made-up Serif", font_size = font_size, font_weight = 0, word_spacing = "95,75",
            hyphenation = script.hyphenation, embedded_styles = 1, line_spacing = 100,
            margins = "10,10,10,10", view_mode = "page", visible_pages = 1, rotation = 0,
            screen_w = 1200, screen_h = 1600, dpi = 300, device_model = "MadeUpReader" })
    end
    return self.layouts[name]
end

function Reader:page()
    return self.pages[self.index]
end

-- A page appears.
function Reader:show(index, entered_by)
    local book = self.book
    self.index = index
    local page = self:page()
    book.at = index == COVER and -1 or page.start
    book.views = book.views + 1
    self.ids.page_view = self.ids.page_view + 1
    -- awake: seconds so far. idle_from: awake time at the last touch or wake.
    self.view = { id = self.ids.page_view, start = self.now, entered_by = entered_by, awake = 0, asleep = 0,
        covered = 0, sleeps = 0, touched = 0, layout_changed = 0, idle_from = 0, layout_id = self:layout_id(),
        counted = index == COVER or not self.r:chance(0.015), known = book.views > 2 }
    self.untouched = 0 -- what the device's own sleep timer sees
    if book.views == 3 then self:log("perf", "count_chapter", book.units, { value_ms = 412, worst_ms = 48 }) end
    if page.first and entered_by == "forward" then self:log_koreader_estimate(page) end
    self.battery_views = self.battery_views + 1
    if self.battery_views % 9 == 0 then
        self.battery = self.battery - 1
        self:event("battery", self.battery)
    end
end

-- KOReader's own guess at a chapter start: average seconds per page.
function Reader:log_koreader_estimate(page)
    local book = self.book
    if book.seconds_pages == 0 then return end
    local last = page.chapter == #book.chapters
    local target = last and #self.pages or book.chapters[page.chapter + 1][self.font_size]
    self:add("prediction", { ts = self.now, utc_offset_min = UTC_OFFSET_MIN, book_id = book.id,
        page_view_id = self.view.id, kind = "koreader_chapter",
        target_xp = not last and self.pages[target].xp or nil,
        words_left = self.view.known and book.chapters[page.chapter].units or nil,
        pages_left = target - self.index, visible = 1,
        koreader_avg_time = eighths(book.seconds / book.seconds_pages),
        koreader_pages_left = target - self.index - (last and 0 or 1) })
end

-- The page is left: its row is written.
function Reader:leave(left_by, turn_method)
    local view, book, page = self.view, self.book, self:page()
    if left_by ~= "sleep" and turn_method ~= "auto" then view.touched = 1 end
    local row = { id = view.id, book_id = book.id, layout_id = view.layout_id, start_ts = view.start,
        utc_offset_min = UTC_OFFSET_MIN, page = self.index, page_count = #self.pages, start_xp = page.xp,
        progress = (self.index - 1) / #self.pages, word_offset = view.known and page.start or nil,
        total_s = view.awake + view.asleep, awake_s = view.awake, asleep_s = view.asleep,
        covered_s = view.covered, sleep_count = view.sleeps, longest_sleep_s = view.longest,
        idle_before_sleep_s = view.idle, awake_before_sleep_s = view.awake_before,
        sleep_cause = view.sleep_cause, wake_cause = view.wake_cause,
        suspend_setting_s = view.sleeps > 0 and self.kind.suspend_s or nil,
        charging_at_sleep = view.charging, entered_by = view.entered_by, left_by = left_by,
        turn_method = turn_method, touched = view.touched, layout_changed = view.layout_changed,
        counted = view.counted and 1 or 0, images = page.images, tables = 0,
        feature_version = FEATURE_VERSION }
    local following = self.pages[self.index + 1]
    if following then row.end_xp = following.xp end
    if book.labels and self.index ~= COVER then
        row.page_label = tostring(math.floor(page.start / 280) + 1)
    end
    if view.counted then
        for column, value in pairs(page.counts) do row[column] = value end
    end
    self:add("page_view", row)

    if view.awake >= 5 then
        book.seconds = book.seconds + math.min(view.awake, 120)
        book.seconds_pages = book.seconds_pages + 1
    end
    -- For the truth: pages read in full, without anything in between.
    if view.true_s and not view.disturbed and view.counted and view.covered == 0 and view.sleeps == 0
        and left_by == "forward" and (view.entered_by == "forward" or view.entered_by == "open") then
        self.true_units = self.true_units + page.units
        self.true_s = self.true_s + view.true_s
    end
    self.view = nil
    self.written = self.written + 1
    if self.written % C.PERF_EVERY_VIEWS == 0 then
        local ms = self.r:whole(8, 20)
        self:log("perf", "count_page", nil, { value_ms = ms, worst_ms = ms + self.r:whole(5, 40) })
        ms = self.r:whole(15, 60)
        self:log("perf", "flush", nil, { value_ms = ms, worst_ms = ms + self.r:whole(5, 80) })
    end
end

-- Time passing on a page ----------------------------------------------------------------------

function Reader:touch()
    self.view.touched = 1
    self.view.idle_from = self.view.awake
    self.untouched = 0
end

function Reader:pass(seconds) -- awake
    self.now = self.now + seconds
    self.view.awake = self.view.awake + seconds
    self.untouched = self.untouched + seconds
end

-- wake_cause nil: the device doesn't wake while the book is open.
function Reader:sleep(cause, seconds, wake_cause)
    local view = self.view
    if view then
        local idle = view.awake - view.idle_from
        if not view.idle or idle > view.idle then view.idle, view.awake_before = idle, view.awake end
        view.sleeps = view.sleeps + 1
        view.longest = math.max(view.longest or 0, seconds)
        view.asleep = view.asleep + seconds
        view.sleep_cause, view.wake_cause = cause, wake_cause
        view.charging = self.charging
        self:event("sleep", cause, { idle_s = idle })
    else
        self:event("sleep", cause, { idle_s = eighths(self.r:between(2, 20)) })
    end
    self.now = self.now + seconds
    if wake_cause then self:event("wake", wake_cause, { duration_s = seconds }) end
    if view and wake_cause then
        view.idle_from, self.untouched = view.awake, 0
        self:log_light()
    end
end

-- Time without a touch, so the device may fall asleep. A reader wakes it at
-- once and reads on. Someone who is away (`away`) comes back when the time is up.
function Reader:stay(seconds, away)
    seconds = eighths(seconds)
    local limit = self.kind.suspend_s
    while self.untouched + seconds >= limit do
        local awake = limit - self.untouched
        self:pass(awake)
        seconds = seconds - awake
        local wake_cause = self.r:chance(0.7) and "button" or "cover"
        if away then
            self:sleep("software", math.max(seconds, 3), wake_cause)
            return
        end
        self:sleep("software", eighths(self.r:between(2, 12)), wake_cause)
    end
    self:pass(seconds)
end

-- Something lies on top of the page for a while.
function Reader:cover(kind, low, high)
    local seconds = eighths(self.r:between(low, high))
    local ts = self.now
    self:touch()
    self:pass(seconds)
    self.view.covered = self.view.covered + seconds
    self:touch()
    self:event(kind, nil, { ts = ts, duration_s = seconds })
end

local COVERS = { "dictionary", "dictionary", "dictionary", "wikipedia", "translate", "note", "menu_top",
    "menu_bottom", "search", "footnote", "overlay" }

function Reader:something_on_the_page()
    local r, book = self.r, self.book
    local x = r:unit()
    if x < 0.2 then
        self:touch()
        self:event("highlight", r:whole(20, 300))
        book.highlights = book.highlights + 1
    elseif x < 0.3 then
        self:touch()
        self:event("bookmark", 1)
    else
        local kind = r:pick(COVERS)
        if kind == "note" then book.notes = book.notes + 1 end
        self:cover(kind, 3, 25)
    end
end

-- Reading ----------------------------------------------------------------------------------------

function Reader:speed(page)
    local kind = self.kind
    if kind.by_language then return kind.by_language[self.book.script.language] end
    if kind.wpm_after and page.start >= self.book.units * kind.change then return kind.wpm_after end
    return kind.wpm
end

-- Reads the whole page. What disturbs it comes at one random place.
function Reader:read()
    local r, kind, view, page = self.r, self.kind, self.view, self:page()
    if page.units == 0 then return self:stay(r:between(3, 8)) end
    local mean = page.units * 60 / self:speed(page)
    local seconds = mean * (1 + kind.noise * r:normal()) + C.TURN_COST_S
    view.true_s = mean
    local before = seconds * r:between(0.1, 0.9)
    local x = r:unit()
    if x < kind.pause_share then
        view.disturbed = true
        self:stay(before)
        self:stay(r:between(kind.pause_min_s, kind.pause_max_s), true)
    elseif x < kind.pause_share + 0.07 then
        self:stay(before)
        self:something_on_the_page()
    elseif x < kind.pause_share + 0.09 then
        self:stay(before)
        local cause = r:pick({ "button", "cover" })
        self:sleep(cause, eighths(r:between(20, 400)), cause)
    else
        before = 0
    end
    self:stay(seconds - before)
end

function Reader:turn(step, method)
    if method == nil then
        local x = self.r:unit()
        method = x < 0.7 and "tap" or x < 0.92 and "swipe" or x < 0.97 and "key" or nil
    end
    local by = step > 0 and "forward" or "back"
    self:leave(by, method or nil)
    self:show(self.index + step, by)
end

function Reader:jump(index)
    self:leave("jump")
    self:show(index, "jump")
end

-- What happens between two pages. Each starts on a page that just appeared by a
-- forward turn, and ends on one that nobody has read yet: read() follows.
local episodes = {}

function episodes.flips(self)
    local n = math.min(self.r:whole(2, 4), #self.pages - self.index)
    for _ = 1, n do
        self:stay(self.r:between(0.5, 1.1))
        self:turn(1)
    end
    for _ = 1, n do
        self:stay(self.r:between(0.5, 1.5))
        self:turn(-1)
    end
end

function episodes.look_back(self)
    self:stay(self.r:between(1, 4))
    self:turn(-1)
    self:stay(self.r:between(8, 25))
    self:turn(1)
    -- Forward onto a page seen for a moment only: it is read in full now.
end

function episodes.jump(self)
    local from = self.index
    local targets = {}
    for _, chapter in ipairs(self.book.chapters) do
        local index = chapter[self.font_size]
        if math.abs(index - from) > 1 then targets[#targets + 1] = index end
    end
    self:stay(self.r:between(2, 10))
    if self.r:chance(0.7) then
        self:cover("toc", 2, 9)
    else
        self:touch()
        self:event("link", "internal")
    end
    self:jump(self.r:pick(targets))
    self:stay(self.r:between(4, 25))
    self:jump(from)
end

function episodes.automatic(self)
    local n = math.min(self.r:whole(2, 4), #self.pages - self.index - 1)
    if n < 1 then return end
    self:read()
    self:cover("menu_top", 3, 8) -- the reader switches automatic turns on
    self:turn(1, false)
    local seconds = eighths(230 * 60 / self:speed(self:page()))
    for _ = 1, n do
        -- KOReader stays awake during automatic turns.
        self:pass(seconds)
        self:turn(1, "auto")
    end
end

function episodes.new_font_size(self)
    local at = self:page().start
    self:stay(self.r:between(1, 4))
    self:cover("menu_bottom", 4, 12)
    self.view.layout_changed = 1
    self:pass(eighths(self.r:between(0.5, 2)))
    self:leave("rerender")
    self.font_size = self.font_size == 22 and 24 or 22
    self:go_to(at)
    self:show(self.index, "rerender")
end

local EPISODES = { "flips", "look_back", "automatic", "jump", "flips", "new_font_size", "look_back",
    "automatic", "jump" }

-- Points self.pages and self.index at a place in the book, in the present layout.
function Reader:go_to(place)
    self.pages = pages_of(self.book, self.font_size)
    self.index = COVER
    if place < 0 then return end
    for index, page in ipairs(self.pages) do
        if page.units > 0 and page.start <= place then self.index = index end
    end
end

-- Opening and closing --------------------------------------------------------------------------------

function Reader:start_app()
    if self.running then return end
    self.running = true
    self:log("coverage", "app_start")
end

function Reader:stop_app()
    self:log("coverage", "app_stop")
    self.running = false
end

function Reader:open(book)
    self.book = book
    self:go_to(book.at)
    local new = not book.id
    if new then
        book.at = -1
        self:go_to(-1)
        book.row = { md5 = book.md5, title = "Made-up Book " .. book.number,
            authors = "Invented Author " .. book.number, language = book.script.language,
            text_language = book.script.language, format = "epub",
            cre_dom_version = 20240114, total_words = book.units, first_seen_xp = self:page().xp,
            first_seen_progress = 0, first_seen_ts = self.now, first_seen_utc_offset_min = UTC_OFFSET_MIN,
            file_mtime = FIRST_DAY - 1000 * book.number, file_size = book.size }
        if book.number % 2 == 0 then
            book.row.series, book.row.series_index = "Made-up Series", book.number / 2
            book.row.keywords = "invented\ntest"
        end
        book.id = self:add("book", book.row)
        local items = {}
        for i, chapter in ipairs(book.chapters) do
            items[i] = { depth = 1, title = "Chapter " .. i, xp = xpointer(i, 0),
                page = chapter[self.font_size], words = chapter.units }
        end
        self:add("toc_snapshot", { book_id = book.id, ts = self.now, utc_offset_min = UTC_OFFSET_MIN,
            toc_hash = book.toc_hash, ignored_levels = {}, items_json = items })
    end
    self:log("book_event", "open", nil, { book_id = book.id })
    if new then self:log("book_event", "status", "reading", { book_id = book.id }) end
    self:show(self.index, "open")
    self:event("status_bar", 1)
    self:event("night_mode", 0)
    self:event("battery", self.battery)
    self:event("charging", self.charging)
    self:event("wifi", 0)
    self:log_light()
end

function Reader:close(left_by, status)
    local book = self.book
    self:leave(left_by)
    if status then self:log("book_event", "status", status, { book_id = book.id }) end
    for _, kind in ipairs({ "highlights", "notes" }) do
        if book[kind] ~= (book["logged_" .. kind] or 0) then
            self:log("book_event", kind, book[kind], { book_id = book.id })
            book["logged_" .. kind] = book[kind]
        end
    end
    self:log("book_event", "close", nil, { book_id = book.id })
    self.book = nil
end

-- One sitting. `latest`: when to stop even if only a few pages are left.
function Reader:sit(finish, latest, last_of_book)
    local r, book = self.r, self.book
    while true do
        self:read()
        if self.index == #self.pages then
            self:log("book_event", "end_reached", nil, { book_id = book.id })
            book.finished = true
            book.row.rating = r:whole(3, 5)
            self:stay(r:between(2, 8))
            return self:close("close", "complete")
        end
        self:turn(1)
        if self.now >= (last_of_book and latest or finish) then break end
        self.until_episode = self.until_episode - 1
        if self.until_episode <= 0 and self.index > COVER + 1 and self.index < #self.pages then
            self.episode = self.episode % #EPISODES + 1
            self.until_episode = r:whole(5, 9)
            episodes[EPISODES[self.episode]](self)
        end
    end
    -- A new page has just appeared. It is read in the next sitting.
    self:stay(r:between(2, 8))
end

-- Sleeping since the last sitting, with or without a book open.
function Reader:wake_up(at)
    if not self.asleep then return end
    self:sleep(self.asleep, at - self.now, self.asleep)
    self.asleep = nil
    if self.charging == 1 then
        self.charging, self.battery = 0, 100
        if self.view then
            self:touch()
            self:event("charging", 0)
            self:event("battery", 100)
        end
    end
end

function Reader:put_down(same_book_next)
    local r = self.r
    if self.view and not same_book_next then
        self:close("close", "abandoned")
    elseif self.view then
        local x = r:unit()
        if x < 0.3 then
            self:close("close")
        elseif x < 0.4 then
            -- The device sleeps, and switches itself off without waking up.
            self:sleep("cover", 900, nil)
            self:close("sleep")
            return self:stop_app()
        elseif self.charging == 0 and self.battery < 97 and r:chance(0.4) then
            self:touch()
            self.charging = 1
            self:event("charging", 1)
            -- Longer than SLEEP_INPUT_GUARD_S, or the touch would count as the sleep's own.
            self:pass(eighths(C.SLEEP_INPUT_GUARD_S + r:between(1, 4)))
        end
    end
    if not self.view and r:chance(0.5) then return self:stop_app() end
    self.asleep = r:pick({ "button", "cover" })
end

-- The whole history ------------------------------------------------------------------------------------

-- Start and length of every sitting, or nil and why not.
local function plan(r, kind, books, days)
    local reading_days = {}
    for day = 0, days - 1 do
        if not kind.weekend or day % 7 < 2 then reading_days[#reading_days + 1] = day end
    end
    local per_day = math.max(kind.sittings, math.ceil(books / #reading_days))
    if per_day > MAX_SITTINGS_A_DAY then
        return nil, "at most " .. MAX_SITTINGS_A_DAY * #reading_days .. " books in this many days"
    end
    -- Many books on few days: shorter sittings, so that all fit.
    local longest = per_day > 1 and 0.6 * 13 * 3600 / (per_day - 1) or DAY
    local sittings = {}
    for _, day in ipairs(reading_days) do
        local midnight = FIRST_DAY + day * DAY - 60 * UTC_OFFSET_MIN
        for n = 1, per_day do
            local hour = per_day == 1 and 10 or 7.5 + 13 * (n - 1) / (per_day - 1)
            sittings[#sittings + 1] = { start = midnight + eighths(3600 * (hour + r:between(0, 0.4))),
                seconds = math.min(longest, 60 * r:between(kind.minutes[1], kind.minutes[2])),
                latest = midnight + 22.5 * 3600 }
        end
    end
    for i, sitting in ipairs(sittings) do
        sitting.book = math.floor((i - 1) * books / #sittings) + 1
        local following = sittings[i + 1]
        if following then sitting.latest = math.min(sitting.latest, following.start - 2400) end
        sitting.latest = math.max(sitting.start + sitting.seconds, sitting.latest)
    end
    return sittings
end

-- options = { reader, books, days, seed, script }. Returns the header and the rows by table.
local function simulate(options)
    local kind = READERS[options.reader]
    -- Books in turn, if the reader has several scripts.
    local scripts = kind.scripts or { options.script or SCRIPT_CHOICE[1] }
    local seed = options.reader .. "/" .. options.seed
    local r = random_from(seed)
    local sittings, err = plan(r, kind, options.books, options.days)
    if not sittings then return nil, err end

    local planned = {}
    for _, sitting in ipairs(sittings) do
        planned[sitting.book] = (planned[sitting.book] or 0) + sitting.seconds
    end
    local books = {}
    for number = 1, options.books do
        local script = SCRIPTS[scripts[(number - 1) % #scripts + 1]]
        local wpm = kind.wpm or kind.by_language[script.language]
        books[number] = new_book(seed, number, planned[number] * wpm / 60 / kind.slack, script)
    end

    local self = setmetatable({ kind = kind, r = r, now = sittings[1].start, rows = {}, ids = {}, layouts = {},
        font_size = 22, battery = r:whole(60, 95), battery_views = 0, charging = 0, written = 0, episode = 0,
        until_episode = 4, true_units = 0, true_s = 0 }, Reader)
    for _, name in ipairs(schema.export_order) do self.rows[name], self.ids[name] = {}, 0 end

    local install_id = random_from(seed .. "/install"):hex(32)
    self:log("coverage", "plugin_on")
    self:log("perf", "versions", "koreader=v0.0,firmware=0.0,plugin=" .. PLUGIN_VERSION)
    local current, measured_day = 1, nil
    for i, sitting in ipairs(sittings) do
        current = math.max(current, sitting.book)
        if books[current].finished then current = current + 1 end
        local book = books[current]
        if not book then break end

        local start = math.max(sitting.start, self.now + 900)
        if i == 1 then start = self.now end
        self:wake_up(start)
        self.now = math.max(self.now, start)
        self:start_app()
        local day = math.floor(self.now / DAY)
        if day ~= measured_day then
            measured_day = day
            self:log("perf", "db_bytes", 40960 + 4096 * math.floor(self.written / 3))
        end
        if not self.view then self:open(book) end
        local following = sittings[i + 1]
        local last = not following or following.book > current
        self:sit(self.now + sitting.seconds, math.max(self.now + sitting.seconds, sitting.latest), last)
        if following then self:put_down(not last) end
    end
    if self.view then self:close("close") end
    if self.running and not self.asleep then self:stop_app() end

    local clean_wpm = kind.wpm or kind.by_language[SCRIPTS[scripts[1]].language]
    if (kind.wpm_after or kind.by_language) and self.true_s > 0 then
        clean_wpm = math.floor(self.true_units * 6000 / self.true_s + 0.5) / 100
    end
    return { type = "header", format = 1, schema = schema.version, install_id = install_id,
        plugin_version = PLUGIN_VERSION, exported_ts = self.now + 60, share_safe = false,
        truth = { reader = options.reader, seed = options.seed, books = options.books, days = options.days,
            script = not kind.scripts and scripts[1] or nil, clean_wpm_by_language = kind.by_language,
            clean_wpm = clean_wpm, clean_wpm_before = kind.wpm_after and kind.wpm or nil,
            clean_wpm_after = kind.wpm_after, pace_change_progress = kind.change,
            page_noise_sd = kind.noise, pause_share = kind.pause_share, pause_min_s = kind.pause_min_s,
            pause_max_s = kind.pause_max_s, suspend_setting_s = kind.suspend_s } }, self.rows
end

local simreader = {}

-- The lines of the file, without line breaks, or nil and what is wrong.
function simreader.lines(options)
    local header, rows = simulate(options)
    if not header then return nil, rows end
    local lines = { assert(jsonl.encode(header)) }
    for _, name in ipairs(schema.export_order) do
        for _, row in ipairs(rows[name]) do lines[#lines + 1] = assert(jsonl.encode(row)) end
    end
    return lines
end

local USAGE = "usage: luajit tools/simreader.lua --reader steady|distracted|weekend|speeding|sleepy|bilingual"
    .. " [--books N] [--days N] [--seed N] [--script latin|cjk] --out file.jsonl"

function simreader.main(args)
    local options = { books = 2, days = 8, seed = 1 }
    local known = { reader = true, books = true, days = true, seed = true, script = true, out = true }
    for i = 1, #args, 2 do
        local name, value = args[i]:match("^%-%-(%l+)$"), args[i + 1]
        if not known[name] then return nil, "unknown option " .. args[i] .. "\n" .. USAGE end
        if not value then return nil, args[i] .. " needs a value\n" .. USAGE end
        options[name] = value
    end
    if not READERS[options.reader] then return nil, "unknown or missing --reader\n" .. USAGE end
    if options.script then
        if READERS[options.reader].scripts then return nil, "this reader has scripts of their own\n" .. USAGE end
        local known_script = false
        for _, name in ipairs(SCRIPT_CHOICE) do known_script = known_script or name == options.script end
        if not known_script then return nil, "unknown --script\n" .. USAGE end
    end
    if not options.out then return nil, "missing --out\n" .. USAGE end
    for name, limits in pairs({ books = { 1, 1000 }, days = { 1, 3650 }, seed = { 0, 2 ^ 31 } }) do
        local text = tostring(options[name])
        local n = text:match("^%d+$") and tonumber(text)
        if not n or n < limits[1] or n > limits[2] then
            return nil, "--" .. name .. " must be a whole number from " .. limits[1] .. " to " .. limits[2]
        end
        options[name] = n
    end
    local lines, err = simreader.lines(options)
    if not lines then return nil, err end
    local file, open_err = io.open(options.out, "wb")
    if not file then return nil, open_err end
    for _, line in ipairs(lines) do
        local ok, write_err = file:write(line, "\n")
        if not ok then
            file:close()
            return nil, write_err
        end
    end
    local ok, close_err = file:close()
    if not ok then return nil, close_err end
    return true
end

if as_module then return simreader end

local ok, err = simreader.main(arg)
if not ok then
    io.stderr:write(err, "\n")
    os.exit(1)
end
