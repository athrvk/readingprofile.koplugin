-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Turns the made-up people of tools/people.lua into reading histories: export
files (JSON Lines, format 1) and, beside them, what really happened. Every
trait and rule is in docs/people.md, the formats are in docs/contracts.md.
Needs nothing but LuaJIT.

    luajit tools/peoplesim.lua --out folder [--set tune|test|all] [--id p001]
        [--days n] [--seed 1] [--part 1/4] [--more 100] [--books shelf.lua]

    --set    whose histories; default all
    --id     one person only
    --days   cut the histories short
    --part   a share of the files, of about equal size. All parts together
             give the same files as one run
    --more   so many readers of tools/newcomers.lua instead of the 100
    --books  a Lua file that returns a list of { lang, kind, chapters = { units, ... } }, the
             shapes of real books: they are read instead of made-up ones, in the languages
             that the list has

Writes <folder>/<id>.jsonl and <folder>/truth/<id>.truth.jsonl. The truth has a
folder of its own because tools/replay.lua takes every .jsonl file in a folder
for a history. Two people who share a device make one file, named after the
first. The same options always give the same bytes.

THE TRUTH, one line per page view, in the same order:

    id, person   the page view, and who was reading
    expected_s   what this person needs at this moment for the text the row
                 counts, without chance, TURN_COST_S included
    read_s       time spent on the text: reading, skimming, reading again,
                 looking something up on the page, and the page turn
    other_s      the rest of the page view, sleeps included:
                 read_s + other_s = total_s, exactly
    what         a list of what happened, a word for each time; [] means read
                 once from top to bottom without a break

    skim         only a part was read             reread   a part was read twice
    part         not all of it was read during this view: the reader left in
                 the middle, or had begun it before
    restart      begun again after a break        again    read on an earlier day
    flip         passed without reading           look     a short look only
    auto         left by an automatic turn, or meant to be
    unread       turned by itself while the reader was asleep
    asleep       the reader fell asleep here      timer    the device slept while
                                                           they were reading
    glance pause interrupted lookup highlight note menu footnote contents link
    search layout                                 as in docs/people.md
    rest         the sitting ended here

The rows themselves come from readingprofile_pageview.lua, fed with the same
calls the recorder makes. So they can't hold anything a recorder couldn't see.

At a chapter start that is reached by a forward turn there is a `prediction` row
with KOReader's own estimate, as its statistics plugin has it at that moment: see
tools/koreader_statistics.lua. No other kind of prediction is written.

As a module:

    local peoplesim = require("tools.peoplesim")
    peoplesim.history(people, { days = n, seed = 1 }) -> { lines, truth }
        people: one person, or the two who share a device; both results are
        lists of lines. For tests; a long history takes much memory.
    peoplesim.rows(people, options) -> { header, tables, truth }
        the same as Lua tables, by table name; truth is a list of rows
    peoplesim.main(args) -> true | nil, err
    peoplesim.page_units(person, lang) -> units on a full screen
]]

local as_module = ... == "tools.peoplesim"
if not as_module then
    local root = arg[0]:match("^(.*)/tools/[^/]+$") or (arg[0]:match("^tools/") and ".") or ".."
    package.path = root .. "/?.lua;" .. package.path
end

local bit = require("bit")
local C = require("readingprofile_constants").defaults
local jsonl = require("readingprofile_jsonl")
local pageview = require("readingprofile_pageview")
local schema = require("readingprofile_schema")
local population = require("tools.people")
local statistics = require("tools.koreader_statistics")

local FEATURE_VERSION = 1 -- textstats.FEATURE_VERSION the counts stand for
local PLUGIN_VERSION = "0.0.0"
local DAY, HOUR = 86400, 3600
local FIRST_DAY = 1704067200 -- a Monday, 2024-01-01 00:00 UTC
local SECOND_READING = 0.67 -- of the time of the first
local UNITS_OF_A_PAGE = 250 -- the rates count per 100 pages of this size
local MIN_SCROLL, MAX_SCROLL = 0.5, 0.95 -- of a screen

local exp, log, floor, max, min = math.exp, math.log, math.floor, math.max, math.min
local band, bxor, lshift, rshift = bit.band, bit.bxor, bit.lshift, bit.rshift

-- Languages with a list of common words, so with uncommon_words.
local COMMON_WORDS = { de = true, el = true, en = true, es = true, fi = true, fr = true, hi = true, it = true,
    nl = true, pl = true, pt = true, ru = true, sv = true, tr = true, uk = true }
-- textstats knows the capitals of these.
local CAPITALS = { latin = true, cyrillic = true, greek = true }
-- Vowel signs and other marks for each letter: they count in `chars` only.
local MARKS = { devanagari = 0.5, tamil = 0.4, thai = 0.25 }

-- Chance --------------------------------------------------------------------------------------

local Random = {}
Random.__index = Random

-- L'Ecuyer's LFSR113. math.random differs between builds of Lua, and a small
-- generator would repeat itself within these millions of draws.
local function random_from(...)
    local h = 1
    for i = 1, select("#", ...) do
        local part = select(i, ...)
        if type(part) == "string" then
            for k = 1, #part do h = (h * 65599 + part:byte(k)) % 2147483629 end
        else
            h = (h * 65599 + part) % 2147483629
        end
        h = (h * 48271 + 11) % 2147483647
    end
    local z = {}
    for i = 1, 4 do
        h = (h * 48271 + i) % 2147483647
        z[i] = bit.tobit(bit.bor(h, 256))
    end
    local r = setmetatable({ z1 = z[1], z2 = z[2], z3 = z[3], z4 = z[4] }, Random)
    for _ = 1, 6 do r:unit() end
    return r
end

function Random:unit() -- 0 < x < 1
    local z1, z2, z3, z4 = self.z1, self.z2, self.z3, self.z4
    z1 = bxor(lshift(band(z1, -2), 18), rshift(bxor(lshift(z1, 6), z1), 13))
    z2 = bxor(lshift(band(z2, -8), 2), rshift(bxor(lshift(z2, 2), z2), 27))
    z3 = bxor(lshift(band(z3, -16), 7), rshift(bxor(lshift(z3, 13), z3), 21))
    z4 = bxor(lshift(band(z4, -128), 13), rshift(bxor(lshift(z4, 3), z4), 12))
    self.z1, self.z2, self.z3, self.z4 = z1, z2, z3, z4
    return (bxor(z1, z2, z3, z4) + 2147483648.5) / 4294967296
end

function Random:between(low, high)
    return low + (high - low) * self:unit()
end

function Random:whole(low, high) -- both included
    return low + floor((high - low + 1) * self:unit())
end

function Random:chance(share)
    return self:unit() < share
end

function Random:normal(mean, sd)
    return mean + sd * math.sqrt(-2 * log(self:unit())) * math.cos(2 * math.pi * self:unit())
end

function Random:lognormal(median, sigma)
    return median * exp(self:normal(0, sigma))
end

function Random:poisson(mean)
    if mean <= 0 then return 0 end
    local limit, product, n = exp(-mean), self:unit(), 0
    while product > limit do
        product = product * self:unit()
        n = n + 1
    end
    return n
end

-- An event with this mean: a chance below 1, more than once above it.
function Random:times(mean)
    local sure = floor(mean)
    return sure + (self:unit() < mean - sure and 1 or 0)
end

function Random:gamma(shape) -- shape >= 1; Marsaglia and Tsang
    local d = shape - 1 / 3
    local c = 1 / math.sqrt(9 * d)
    while true do
        local x = self:normal(0, 1)
        local v = (1 + c * x) ^ 3
        if v > 0 and log(self:unit()) < x * x / 2 + d - d * v + d * log(v) then return d * v end
    end
end

function Random:beta(a, b)
    local x = self:gamma(a)
    return x / (x + self:gamma(b))
end

-- A key of `weights`, in the order of `keys`.
function Random:weighted(keys, weights)
    local sum = 0
    for _, key in ipairs(keys) do sum = sum + (weights[key] or 0) end
    local x = self:unit() * sum
    for _, key in ipairs(keys) do
        x = x - (weights[key] or 0)
        if x < 0 then return key end
    end
    return keys[#keys]
end

function Random:hex(digits)
    local out = {}
    for i = 1, digits do out[i] = string.format("%x", self:whole(0, 15)) end
    return table.concat(out)
end

-- Times are multiples of 1/8 second, so every sum of them is exact.
local function eighths(seconds)
    return floor(seconds * 8 + 0.5) / 8
end

-- "Slower by p percent", for the logarithm of a speed.
local function slower(percent)
    return -log(max(0.3, 1 + percent / 100))
end

-- Text ------------------------------------------------------------------------------------------------

-- How often words have 1, 2, ... 15, 16 or more letters, before it is bent to
-- the mean length of a page.
local WORD_LENGTHS = { 30, 170, 210, 165, 110, 90, 80, 60, 40, 22, 11, 6, 3, 1, 1, 1 }
local SENTENCE_LIMITS = { 5, 10, 15, 20, 30, 40, 60, math.huge }
local word_tables = {}

-- Running sums of the shares of word lengths with this mean (in tenths).
local function word_table(tenths)
    tenths = max(35, min(75, tenths))
    if word_tables[tenths] then return word_tables[tenths] end
    local low, high, sums = -1, 1, nil
    for _ = 1, 40 do
        local bend, total, mean = (low + high) / 2, 0, 0
        sums = {}
        for length, weight in ipairs(WORD_LENGTHS) do
            weight = weight * exp(bend * length)
            total, mean = total + weight, mean + weight * length
            sums[length] = total
        end
        for length = 1, #sums do sums[length] = sums[length] / total end
        if mean / total < tenths / 10 then low = bend else high = bend end
    end
    sums[#sums] = 1
    word_tables[tenths] = sums
    return sums
end

-- What textstats.count might say about `units` units of a book. x: how hard the
-- text is, q: its share of dialogue (docs/people.md, "Text counts").
local function text_counts(r, book, units, x, q)
    local wl_hist, sl_hist = {}, {}
    for i = 1, 16 do wl_hist[i] = 0 end
    for i = 1, 8 do sl_hist[i] = 0 end
    local has_list = COMMON_WORDS[book.lang]
    if units == 0 then
        return { words = 0, chars = 0, sentences = 0, paragraphs = 0, wl_hist = wl_hist, sl_hist = sl_hist,
            quotes = 0, digits = 0, punct = 0, capitals = 0, cjk_chars = 0, uncommon_words = has_list and 0 or nil }
    end
    local words = units
    if book.by_char then words = min(units, r:poisson(units * 0.01)) end
    local letters, digits = 0, 0
    local sums = word_table(floor((4.6 + 1.5 * x) * 10 + 0.5))
    for _ = 1, words do
        local y, length = r:unit(), 1
        while y > sums[length] do length = length + 1 end
        wl_hist[length] = wl_hist[length] + 1
        letters = letters + length
    end
    -- Four-digit years and the like.
    for _ = 1, min(wl_hist[4], r:poisson(words * 0.003)) do digits = digits + 4 end

    local mean = max(4, (14 + 12 * x) * (1 - 0.4 * q)) * book.stretch
    local sentences, left = 0, units
    while left > 0 do
        local length = max(1, floor(r:lognormal(mean * 0.87, 0.52) + 0.5))
        if left - length < 3 then length = left end
        local bucket = 1
        while length > SENTENCE_LIMITS[bucket] do bucket = bucket + 1 end
        sl_hist[bucket] = sl_hist[bucket] + 1
        sentences, left = sentences + 1, left - length
    end
    local quotes = floor(q * units / book.stretch / 6 * r:between(0.8, 1.2) + 0.5)
    local punct = sentences + r:poisson(units / book.stretch / 18)
    return { words = words, sentences = sentences, wl_hist = wl_hist, sl_hist = sl_hist, quotes = quotes,
        digits = digits, punct = punct, cjk_chars = units - words,
        chars = letters + floor(letters * book.marks) + floor((units - words) * (1 + book.marks)) + quotes + punct,
        paragraphs = max(1, floor(sentences / r:between(q > 0.4 and 1.2 or 3, q > 0.4 and 2.5 or 7))),
        capitals = CAPITALS[book.script] and (book.by_char and 0 or min(words - digits / 4, sentences + r:poisson(words * 0.02))) or 0,
        uncommon_words = has_list and min(words, r:poisson(words * max(0.01, 0.05 + 0.1 * x))) or nil }
end

-- Books ------------------------------------------------------------------------------------------------------

local KIND_NAMES = {}
for name in pairs(population.book_kinds) do KIND_NAMES[#KIND_NAMES + 1] = name end
table.sort(KIND_NAMES)

-- Units on a full screen of this person's font in a language.
local function page_units(person, lang)
    local first = population.languages[person.langs[1].lang]
    return person.page_units * population.languages[lang].page_x / first.page_x
end

-- A book as the file holds it: chapters, scenes and how hard it is. It doesn't
-- know who reads it, apart from the difficulty that this reader's shelf has.
local function new_book(r, person, number, shelf)
    local names, shares, by_name = {}, {}, {}
    for i, entry in ipairs(person.langs) do
        names[i], shares[entry.lang], by_name[entry.lang] = entry.lang, entry.share, entry
    end
    local lang = r:weighted(names, shares)
    local real = shelf and shelf[lang] and shelf[lang][r:whole(1, #shelf[lang])]
    local kind_name = real and real.kind or by_name[lang].kind or r:weighted(KIND_NAMES, person.kinds)
    local kind, language = population.book_kinds[kind_name], population.languages[lang]
    local by_char = language.unit == "char"
    local stretch = by_char and language.ratio or 1
    local book = { number = number, lang = lang, kind_name = kind_name, kind = kind, script = language.script,
        by_char = by_char, stretch = stretch, marks = MARKS[language.script] or 0, seed = r:whole(1, 2 ^ 31 - 2),
        md5 = r:hex(32), toc_hash = r:hex(32), chapters = {}, scenes = {}, pages = {} }

    local function add_chapter(title, units, main)
        units = max(1, floor(units + 0.5))
        book.chapters[#book.chapters + 1] = { title = title, start = book.total or 0, units = units, main = main,
            c = r:normal(0, 0.04) }
        book.total = (book.total or 0) + units
    end
    book.front_pages = r:whole(2, 8)
    book.front_units = {}
    local front = 0
    for i = 1, book.front_pages do
        book.front_units[i] = floor(r:between(20, 120) * stretch)
        front = front + book.front_units[i]
    end
    add_chapter("Front matter", front, false)

    for i, length in ipairs(real and real.chapters or {}) do add_chapter("Chapter " .. i, length, true) end
    local units = real and 0 or max(2000, r:lognormal(kind.units, kind.units_sigma)) * stretch
    local main = kind_name == "nonfic" and units * r:between(0.82, 0.95) or units
    local left, n = main, 0
    while left > 0 do
        local length = max(200, r:lognormal(kind.chapter_units, kind.chapter_sigma)) * stretch
        if left - length < kind.chapter_units * stretch / 4 then length = left end
        n = n + 1
        add_chapter("Chapter " .. n, length, true)
        left = left - length
    end
    book.main_end = book.total
    if kind_name == "nonfic" and not real then add_chapter("Notes", units - main, false) end

    local at = 0
    while at < book.total do
        local q = r:chance(kind.dialogue_share / 0.7) and r:between(0.5, 0.9) or r:between(0, 0.15)
        book.scenes[#book.scenes + 1] = { start = at, q = q }
        at = at + max(50, r:lognormal(1500, 0.6)) * stretch
    end

    book.hard = r:chance(person.hard_book_share)
    book.d = kind.difficulty + r:normal(0, kind.difficulty_sd) + (book.hard and r:between(0.35, 0.7) or 0)
    book.first_units, book.first_font = page_units(person, lang), person.font_size
    book.settings = { font_size = person.font_size, line_spacing = 100, margins = 10, face = 1, turned = false }
    return book
end

-- The last entry of a list, sorted by `start`, that starts at or before `at`.
local function entry_at(list, at)
    local low, high = 1, #list
    while low < high do
        local middle = floor((low + high + 1) / 2)
        if list[middle].start <= at then low = middle else high = middle - 1 end
    end
    return list[low], low
end

local function settings_key(settings)
    return settings.font_size * 100000 + settings.line_spacing * 100 + settings.margins
        + (settings.face - 1) * 10000000 + (settings.turned and 100000000 or 0)
end

-- Units on a full screen in the book's present settings. They belong to the book,
-- as in KOReader: on a shared book it doesn't matter who holds the device.
local function capacity_of(book)
    local settings = book.settings
    return book.first_units * (book.first_font / settings.font_size) ^ 2
        * 100 / settings.line_spacing * (1 - 0.004 * (settings.margins - 10)) * (settings.face == 2 and 0.96 or 1)
end

--[[
The screens of a book in its present settings, as a list of
    { start, units, q, x (chapter and page part of the difficulty), image, chapter, page }
In two columns a screen is two pages. In scroll mode there is no such list:
a screen is wherever the reader stops (see Device:screen_from).
]]
local function screens_of(person, book)
    local key = settings_key(book.settings)
    if book.pages.key == key then return book.pages end
    local r = random_from("pages", book.seed, key)
    local columns = person.visible_pages
    local capacity = capacity_of(book) / columns
    local pages = { { start = 0, units = 0, q = 0, x = 0, image = 1, chapter = 1 } }
    local at = 0
    for _, units in ipairs(book.front_units) do
        pages[#pages + 1] = { start = at, units = units, q = 0, x = 0, image = 0, chapter = 1 }
        at = at + units
    end
    local scenes, scene = book.scenes, 1
    for c = 2, #book.chapters do
        local chapter = book.chapters[c]
        at = chapter.start
        local finish = at + chapter.units
        while at < finish do
            while scenes[scene + 1] and scenes[scene + 1].start <= at do scene = scene + 1 end
            local q = scenes[scene].q
            local image = r:chance(book.kind.image_share) and 1 or 0
            local units = capacity * r:between(0.88, 1.12) * (1 - 0.25 * q) * (image == 1 and 0.5 or 1)
            units = min(finish - at, max(1, floor(units + 0.5)))
            pages[#pages + 1] = { start = at, units = units, q = q, x = chapter.c + r:normal(0, 0.07), image = image,
                chapter = c }
            at = at + units
        end
    end
    -- Where each chapter starts, by the page numbers of KOReader. The cover is page 1.
    local ticks = { 2 }
    for i, page in ipairs(pages) do
        if page.chapter > #ticks then ticks[page.chapter] = i end
    end
    local screens = { key = key, page_count = #pages, ticks = ticks }
    for i = 1, #pages, columns do
        local screen, second = pages[i], columns == 2 and pages[i + 1]
        screen.page = i
        if second then
            local units = screen.units + second.units
            if units > 0 then
                screen.q = (screen.q * screen.units + second.q * second.units) / units
                screen.x = (screen.x * screen.units + second.x * second.units) / units
            end
            if screen.units == 0 then screen.chapter = second.chapter end
            screen.units, screen.image = units, screen.image + second.image
        end
        screen.index = #screens + 1
        screens[screen.index] = screen
    end
    book.pages = screens
    return screens
end

local function xpointer(book, at)
    local chapter, c = entry_at(book.chapters, at)
    local place = (at - chapter.start) / book.stretch
    local paragraph = floor(place / 60)
    return string.format("/body/DocFragment[%d]/body/p[%d]/text().%d", c, paragraph + 1,
        floor((place - paragraph * 60) * 6 + 0.5))
end

-- The device ------------------------------------------------------------------------------------------------------

--[[
One install: the clock, the open book, the rows. `person` is who holds it now.

    now         boot clock, seconds; counts from the day before the history
    adjust      seconds the wall clock was moved by hand
    view        the page in front of the reader and what happened on it
    untouched   seconds awake since the last touch: KOReader's own sleep timer
    asleep      cause of the present sleep, or nil
    forgotten   left awake on a table, without a sleep timer
]]
local Device = {}
Device.__index = Device

local function new_device(people, sink)
    local self = setmetatable({ people = people, person = people[1], sink = sink, pv = pageview.new(), now = 0,
        adjust = 0, untouched = 0, ids = {}, tables = {}, layouts = {}, books = {}, running = false }, Device)
    for _, name in ipairs(schema.export_order) do self.ids[name], self.tables[name] = 0, {} end
    return self
end

-- Minutes east of UTC. `device`: as the device shows it, else where the person is.
local function offset_min(person, now, device)
    local offset, trip = person.utc_offset_min, 0
    local home = now - DAY + offset * 60
    for _, event in ipairs(person.events) do
        if event.kind == "dst" and home >= event.day * DAY + 2 * HOUR then
            offset = offset + event.shift_min
        elseif event.kind == "trip" and home >= (event.day + 0.5) * DAY and home < (event.day + event.days + 0.5) * DAY
            and (event.device_follows == 1 or not device) then
            trip = event.shift_min
        end
    end
    return offset + trip
end

function Device:wall()
    return FIRST_DAY - DAY + self.now + self.adjust, offset_min(self.people[1], self.now, true)
end

function Device:id(name)
    self.ids[name] = self.ids[name] + 1
    return self.ids[name]
end

-- Small tables stay in memory until the end: they come first in the file.
function Device:add(name, row)
    row.id, row.type = self:id(name), name
    local rows = self.tables[name]
    rows[#rows + 1] = row
    return row
end

function Device:book_event(kind, value)
    local ts, offset = self:wall()
    self:add("book_event", { book_id = self.book.row.id, ts = ts, utc_offset_min = offset, kind = kind, value = value })
end

function Device:coverage(kind, value)
    local ts, offset = self:wall()
    self:add("coverage", { ts = ts, utc_offset_min = offset, kind = kind, value = value })
end

function Device:event(kind, value, seconds, idle_s, ts_before)
    local ts, offset = self:wall()
    self.sink.reader_event({ type = "reader_event", id = self:id("reader_event"),
        book_id = self.book.row.id, page_view_id = self.view.id, ts = ts - (ts_before or 0), utc_offset_min = offset,
        kind = kind, value = value, duration_s = seconds, idle_s = idle_s })
end

function Device:note(what)
    local list = self.view.what
    list[#list + 1] = what
end

-- Time and touches

function Device:touch()
    self.pv:input(self.now, false)
    self.untouched = 0
end

-- Awake, whatever the sleep timer says. `reading`: the time counts as such.
function Device:pass(seconds, reading)
    self.now = self.now + seconds
    self.untouched = self.untouched + seconds
    if reading then self.view.read = self.view.read + seconds end
end

function Device:suspend(cause)
    -- The button and the cover reach the input hook first.
    if cause ~= "software" then self.pv:input(self.now, false) end
    local result = self.pv:suspend(self.now, { cause = cause, suspend_setting_s = self.person.suspend_s, charging = 0 })
    self:event("sleep", cause, nil, result.idle_s)
    self.book.statistics:suspend((self:wall()))
    self.asleep = cause
end

function Device:resume(seconds)
    self.now = self.now + seconds
    local cause = self.asleep
    if cause == "software" then
        local ways = self.person["end"]
        local by_cover = self.person.r:chance(ways.cover / max(0.01, ways.cover + ways.button))
        cause = by_cover and "cover" or "button"
    end
    local result = self.pv:resume(self.now, cause)
    self:event("wake", cause, result.asleep_s)
    self.book.statistics:resume((self:wall()), self.now)
    self.asleep, self.untouched = nil, 0
end

-- Looking at the page without a touch. If the timer runs out, the device sleeps
-- and the reader wakes it.
function Device:stay(seconds, reading)
    seconds = eighths(seconds)
    local limit = self.person.suspend_s
    while limit > 0 and self.untouched + seconds >= limit do
        local awake = max(0, limit - self.untouched)
        self:pass(awake, reading)
        seconds = seconds - awake
        self:suspend("software")
        self:note("timer")
        self:resume(eighths(self.person.r:between(2, 12)))
    end
    self:pass(seconds, reading)
end

-- Nobody is looking at the page for so long.
function Device:away(seconds)
    seconds = eighths(min(seconds, 4 * HOUR))
    local person = self.person
    local limit = person.suspend_s
    if seconds > 120 then
        local x = person.r:unit()
        local cause = x < person["end"].button and "button"
            or x < person["end"].button + person["end"].cover and "cover" or nil
        if cause then
            self:suspend(cause)
            return self:resume(seconds)
        end
    end
    if limit > 0 and self.untouched + seconds >= limit then
        local awake = max(0, limit - self.untouched)
        self:pass(awake)
        self:suspend("software")
        return self:resume(max(1, seconds - awake))
    end
    self:pass(seconds)
end

-- Something lies on top of the page. The reader is busy with it, so the sleep
-- timer doesn't run out.
function Device:window(kind, seconds)
    seconds = eighths(min(seconds, HOUR / 2))
    self:touch()
    self.pv:cover(self.now, true)
    self:pass(seconds)
    self.pv:input(self.now, true)
    self.pv:cover(self.now, false)
    self.untouched = 0
    self:event(kind, nil, seconds, nil, seconds)
end

-- Places and page views

-- A screen in scroll mode, by its top. `after`: the end of the text that was on
-- the screen before, if this one was reached by scrolling on.
function Device:screen_from(top, after)
    local book = self.book
    local capacity = self.capacity
    top = max(0, min(floor(top + 0.5), book.total - capacity))
    local bottom = min(book.total, top + capacity)
    local from = after and after > top and min(after, bottom) or top
    local chapter, c = entry_at(book.chapters, from)
    local r = random_from("scroll", book.seed, from, bottom)
    return { top = top, bottom = bottom, start = from, units = bottom - from, chapter = c,
        q = entry_at(book.scenes, from).q, x = chapter.c + r:normal(0, 0.07), image = 0,
        page = floor(top / capacity) + 1 }
end

function Device:prepare_layout()
    local person, book, settings = self.person, self.book, self.book.settings
    if person.view_mode == "scroll" then
        self.capacity = min(book.total, floor(capacity_of(book) + 0.5))
        self.page_count = math.ceil(book.total / self.capacity)
        self.screens, self.ticks = nil, {}
        for i, chapter in ipairs(book.chapters) do self.ticks[i] = self:screen_from(chapter.start).page end
    else
        self.screens = screens_of(person, book)
        self.page_count, self.ticks = self.screens.page_count, self.screens.ticks
    end
    local screen = population.devices[person.device_kind]
    local sideways = (person.visible_pages == 2) ~= settings.turned
    local face = settings.face == 2 and "Made-up Sans" or "Made-up Serif"
    local name = table.concat({ "made-up", book.lang, person.view_mode, person.visible_pages, settings_key(settings) }, "-")
    if not self.layouts[name] then
        self.layouts[name] = self:add("layout", { hash = name, font_face = face, font_size = settings.font_size,
            font_weight = 0, word_spacing = "95,75", hyphenation = CAPITALS[book.script] and book.lang or "off",
            embedded_styles = 1, line_spacing = settings.line_spacing,
            margins = string.format("%d,10,%d,10", settings.margins, settings.margins), view_mode = person.view_mode,
            visible_pages = person.visible_pages, rotation = sideways and 1 or 0,
            screen_w = sideways and screen.screen_h or screen.screen_w,
            screen_h = sideways and screen.screen_w or screen.screen_h, dpi = screen.dpi,
            device_model = "MadeUpReader" }).id
    end
    self.layout_id = self.layouts[name]
end

-- The screen that holds a place in the text.
function Device:screen_at(at)
    if not self.screens then return self:screen_from(at) end
    local screen = entry_at(self.screens, at)
    return screen
end

-- The next or last screen, or nil at the end of the book.
function Device:next_screen()
    local screen = self.view.screen
    if self.screens then return self.screens[screen.index + 1] end
    local left = (self.book.total - screen.bottom) / self.capacity
    if left <= 0 then return nil end
    -- KOReader's last step is as long as what is left. The recorder overlooks
    -- steps below half a screen, so none is planned that short.
    local step = self.person.r:between(MIN_SCROLL, MAX_SCROLL)
    if left <= 1 then step = left elseif left - step < MIN_SCROLL then step = left - MIN_SCROLL end
    return self:screen_from(screen.top + step * self.capacity, screen.bottom)
end

function Device:previous_screen()
    local screen = self.view.screen
    if self.screens then return self.screens[screen.index - 1] end
    if screen.top < MIN_SCROLL * self.capacity then return nil end
    return self:screen_from(max(0, screen.top - self.person.r:between(MIN_SCROLL, MAX_SCROLL) * self.capacity))
end

-- How the recorder calls the way from one screen to another; nil: not a move.
function Device:move_to(screen)
    local old = self.view.screen
    local steps
    if self.screens then
        steps = screen.index - old.index
        if steps == 0 then return nil end
    else
        steps = (screen.top - old.top) / self.capacity
        if math.abs(steps) < MIN_SCROLL - 0.01 then return nil end
    end
    if math.abs(steps) > 1.1 then return "jump" end
    return steps > 0 and "forward" or "back"
end

function Device:describe(screen, entered_by)
    local person, book = self.person, self.book
    local ts, offset = self:wall()
    local top, bottom = screen.top or screen.start, screen.bottom or screen.start + screen.units
    local hash = self.screens and random_from("text", book.seed, self.screens.key, screen.index)
        or random_from("text", book.seed, screen.start, screen.bottom)
    self.view = { id = self:id("page_view"), screen = screen, person = person, read = 0, what = {} }
    book.place, book.on_cover = top, screen.index == 1
    self.view.expected = person:needs(self, screen)
    local last = bottom >= book.total
    local left, _, next_tick = statistics.pages_left(self.ticks, screen.page, self.page_count)
    return { id = self.view.id, book_id = book.row.id, layout_id = self.layout_id, start_ts = ts,
        utc_offset_min = offset, page = screen.page, page_count = self.page_count,
        start_xp = screen.index == 1 and "/body/DocFragment[1]/body/div/img" or xpointer(book, top),
        end_xp = not last and xpointer(book, bottom) or nil,
        progress = self.screens and (screen.page - 1) / self.page_count or top / book.total, word_offset = top,
        images = screen.image, tables = 0, feature_version = FEATURE_VERSION, entered_by = entered_by,
        chapter_pages_left = self.screens and next_tick and max(0, left - person.visible_pages + 1) or nil,
        stats = text_counts(hash, book, screen.units, book.d + screen.x, screen.q) }
end

-- Writes the row of the page that was left, and its truth.
function Device:finish(row, view)
    row.type = "page_view"
    self.sink.page_view(row)
    self.sink.truth({ id = row.id, person = view.person.id, expected_s = floor(view.expected * 1000 + 0.5) / 1000,
        read_s = view.read, other_s = row.total_s - view.read, what = view.what })
    if view.whole then
        local sums = view.person.sums[self.book.lang] or { units = 0, seconds = 0 }
        view.person.sums[self.book.lang] = sums
        sums.units = sums.units + view.screen.units
        sums.seconds = sums.seconds + view.expected - C.TURN_COST_S
    end
end

-- Goes to a screen. `how`: turn (by the reader), menu (from a window or link),
-- auto. False if that is where the reader is already.
function Device:go(screen, how)
    local entered_by = self:move_to(screen)
    if not entered_by then return false end
    if entered_by ~= "forward" and screen.top then screen = self:screen_from(screen.top) end
    local method
    if how == "turn" then
        method = self.person.r:weighted({ "tap", "swipe", "key" }, self.person.turn)
    end
    if how ~= "auto" then self:touch() end
    local view = self.view
    self:finish(self.pv:turn(self:describe(screen, entered_by), self.now, method), view)
    self.untouched = 0
    local ts = self:wall()
    self.book.statistics:arrive(ts, self.now, screen.page)
    if entered_by == "forward" and screen.page ~= view.screen.page then self:koreader_estimate(ts) end
    self.book.statistics:settle(ts)
    return true
end

-- KOReader's own estimate, if a chapter starts on this page.
function Device:koreader_estimate(ts)
    local book, screen = self.book, self.view.screen
    local avg_s = book.statistics.avg_s
    local left, is_start, page = statistics.pages_left(self.ticks, screen.page, self.page_count)
    if not is_start or not avg_s then return end
    local target
    for c = #book.chapters, 1, -1 do
        if self.ticks[c] == page then target = book.chapters[c] end
    end
    local _, offset = self:wall()
    local finish = target and target.start or book.total
    local turns = (page or self.page_count) - screen.page
    if self.screens then turns = (target and entry_at(self.screens, finish).index or #self.screens) - screen.index end
    self:add("prediction", { ts = ts, utc_offset_min = offset, book_id = book.row.id, page_view_id = self.view.id,
        kind = "koreader_chapter", target_xp = target and xpointer(book, finish) or nil,
        words_left = finish - (screen.top or screen.start), pages_left = turns, visible = self.person.status_bar,
        koreader_avg_time = avg_s, koreader_pages_left = left })
end

function Device:start_app()
    if self.running then return end
    self.running = true
    self:coverage("app_start")
end

function Device:open(book)
    self.book = book
    self:prepare_layout()
    if not book.row then
        local items = {}
        for i, chapter in ipairs(book.chapters) do
            items[i] = { depth = 1, title = chapter.title, xp = xpointer(book, chapter.start),
                page = self:screen_at(chapter.start).page, words = chapter.units }
        end
        local ts, offset = self:wall()
        book.row = self:add("book", { md5 = book.md5, title = "Made-up Book " .. book.number,
            authors = "Invented Author " .. book.number, language = book.lang, text_language = book.lang, format = "epub",
            cre_dom_version = 20240114, total_words = book.total, first_seen_xp = "/body/DocFragment[1]/body/div/img",
            first_seen_progress = 0, first_seen_ts = ts, first_seen_utc_offset_min = offset,
            file_mtime = FIRST_DAY - 1000 * book.number, file_size = floor(book.total * 6) + 50000 })
        self:add("toc_snapshot", { book_id = book.row.id, ts = ts, utc_offset_min = offset, toc_hash = book.toc_hash,
            ignored_levels = {}, items_json = items })
        self:book_event("open")
        self:book_event("status", "reading")
        book.place, book.on_cover = 0, true
    else
        self:book_event("open")
    end
    local screen = book.on_cover and self.screens and self.screens[1] or self:screen_at(book.place)
    self.pv:open(self:describe(screen, "open"), self.now)
    book.statistics = book.statistics or statistics.new()
    book.statistics:open((self:wall()), self.now, screen.page, self.page_count)
    self.untouched = 0
end

function Device:close()
    self:touch()
    self:finish(self.pv:close(self.now), self.view)
    self.book.statistics:close((self:wall()))
    self:book_event("close")
    self.view, self.book.pages, self.book = nil, {}, nil
end

function Device:stop_app()
    if self.view then self:close() end
    self:coverage("app_stop")
    self.running = false
end

-- Time until the next sitting begins, with the book open or not.
function Device:rest_until(start)
    if self.forgotten then
        -- Awake on a table until somebody presses the button, or picks it up again.
        self:pass(min(self.forgotten, start - self.now))
        self.forgotten = nil
        if self.now < start then self:suspend("button") end
    end
    if self.asleep then self:resume(start - self.now) end
    self.now = start
    self.untouched = 0
end

function Device:put_down(kind)
    self:note("rest")
    local r = self.person.r
    if kind == "timeout" then
        if self.person.suspend_s > 0 then
            self:pass(max(0, self.person.suspend_s - self.untouched))
            self:suspend("software")
        else
            self.forgotten = eighths(r:between(5, 9) * HOUR)
        end
    elseif kind == "close" then
        self:pass(eighths(r:between(1, 3)))
        self:stop_app()
    else
        self:suspend(kind)
    end
end

-- The settings in KOReader's bottom menu. The text stays where it was.
function Device:change_layout(settings)
    local at = self.view.screen.top or self.view.screen.start
    self:note("layout")
    self:window("menu_bottom", self.person.r:between(5, 40))
    self:pass(eighths(self.person.r:between(0.5, 2)))
    self.book.settings = settings
    self:prepare_layout()
    self.pv:layout_changed(self.now)
    local view = self.view
    local screen = self:screen_at(at)
    self:finish(self.pv:turn(self:describe(screen, "rerender"), self.now), view)
    self.untouched = 0
    local ts = self:wall()
    self.book.statistics:arrive(ts, self.now, screen.page)
    self.book.statistics:rerendered(ts, self.page_count)
    self.book.statistics:settle(ts)
    -- Text before the old place has been read already.
    return screen.units > 0 and max(0, min(0.95, (at - screen.start) / screen.units)) or 0
end

-- A person ---------------------------------------------------------------------------------------------------------------

--[[
The traits of tools/people.lua, and on top of them

    r           chance of what they do
    level       the weekly walk, by week
    reading     books being read; shelved: given up, perhaps to be taken up again
    sitting     { r_units, seconds: read so far, s: how this sitting goes, z: the
                slow part of the noise, ... }
A book in someone's hands ("copy") has
    book, b     the book, and how it suits this reader
    place       where the page starts that is read next
    half        share of that page that was read already, or nil
    units_read  in all
]]
local Person = {}

local function new_person(traits, seed, days)
    local self = setmetatable({}, { __index = function(_, key)
        local own = Person[key]
        if own ~= nil then return own end
        return traits[key]
    end })
    self.r = random_from("person", traits.id, seed)
    self.plan_r = random_from("plan", traits.id, seed)
    self.book_r = random_from("books", traits.id, seed)
    self.traits, self.days = traits, days
    self.reading, self.shelved, self.had, self.sums = {}, {}, {}, {}
    self.wait_until, self.run = 0, false
    self.speeds = {}
    for _, entry in ipairs(traits.langs) do self.speeds[entry.lang] = entry end

    local walk, level = random_from("walk", traits.id, seed), 0
    self.level = {}
    for week = 0, math.ceil(days / 7) + 2 do
        self.level[week] = level
        level = level + walk:normal(0, traits.drift_sd_week)
        if level > 0.35 then level = 0.7 - level elseif level < -0.35 then level = -0.7 - level end
    end
    return self
end

-- Seconds this person needs for the text of a screen, now and without chance.
function Person:needs(device, screen)
    if screen.units == 0 then return C.TURN_COST_S end
    return screen.units * 60 / self:speed(device, screen) + C.TURN_COST_S
end

function Person:speed(device, screen)
    local copy, sitting, book = self.copy, self.sitting, device.book
    local kind, language = book.kind, self.speeds[book.lang]
    local day = device.now / DAY - 1
    local v = log(language.wpm) + log(1 + language.growth_pct_y / 100) * day / 365
        + self.level[max(0, floor(day / 7))] + copy.b + sitting.s
        - self.difficulty_sens * (book.d + screen.x) + 0.12 * screen.q

    local stretch = book.stretch
    -- A textbook is read out of order, so its start is where the reader started.
    local from_start = copy.todo and copy.units_read or screen.start - book.chapters[1].units
    local slow_start = max(0, 1 - max(0, from_start) / (3000 * stretch))
    if copy.resumed_at then
        slow_start = max(slow_start, 0.5 * (1 - (copy.units_read - copy.resumed_at) / (3000 * stretch)))
    end
    v = v + slower(kind.start_slow_pct * slow_start)
    v = v + log(1 + kind.end_fast_pct / 100 * max(0, (screen.start / book.total - 0.92) / 0.08))

    v = v + slower(self.warmup_pct * exp(-sitting.units / (1500 * stretch)))
        + slower(self.tired_pct_h * max(0, sitting.seconds / HOUR - 0.5))
    local hour = ((device.now + offset_min(self, device.now) * 60) % DAY) / HOUR
    if (hour - self.sleepy_from_h) % 24 < 6 then v = v + slower(self.sleepy_pct) end
    if sitting.after_break then v = v + slower(5) end
    return exp(v)
end

-- The factor chance puts on the time of a page of so many units (as English).
function Person:noise(units)
    units = max(20, units)
    local r, sitting = self.r, self.sitting
    local s = self.noise_sd * (UNITS_OF_A_PAGE / units) ^ 0.25
    local keep = self.noise_corr ^ (units / UNITS_OF_A_PAGE)
    sitting.z = sitting.z and keep * sitting.z + math.sqrt(1 - keep * keep) * r:normal(0, 1) or r:normal(0, 1)
    local slow, tail = self.noise_slow_share, self.tail_share
    local fast = s * math.sqrt((1 - slow) / (1 - tail + tail * self.tail_factor ^ 2))
    if r:chance(tail) then fast = fast * self.tail_factor end
    return exp(-(s * math.sqrt(slow) * sitting.z + r:normal(0, fast)))
end

-- On the page --------------------------------------------------------------------------------------------------------------

-- What a stop at one place of the page does. Each returns nil to read on, "ended"
-- if the sitting is over, or "moved" if the reader is on another page now.
local stops = {}

function stops.glance(self, device)
    device:note("glance")
    device:stay(self.r:lognormal(6, 0.7))
end

function stops.menu(self, device)
    device:note("menu")
    device:window(self.r:chance(0.5) and "menu_top" or "menu_bottom", self.r:between(3, 20))
end

function stops.footnote(self, device)
    device:note("footnote")
    device:window("footnote", self.r:lognormal(10, 0.6))
end

function stops.highlight(self, device)
    device:note("highlight")
    device:touch()
    device:event("highlight", max(1, floor(self.r:lognormal(120, 0.8))))
    device:stay(self.r:between(3, 8))
end

function stops.note(self, device)
    device:note("note")
    device:window("note", self.r:lognormal(40, 0.8))
end

function stops.lookup(self, device)
    local r = self.r
    device:note("lookup")
    device:window("dictionary", r:lognormal(8, 0.6))
    if r:chance(0.1) then device:window(r:chance(0.5) and "wikipedia" or "translate", r:lognormal(30, 0.6)) end
    device:stay(r:between(1, 4))
    if self.speeds[device.book.lang].lookups_per_1000 >= 8 and r:chance(0.3) then
        device:touch()
        device:event("highlight", r:whole(4, 14))
    end
end

function stops.pause(self, device)
    device:note("pause")
    local seconds = self.r:lognormal(self.pause_median_s, self.pause_sigma)
    device:away(seconds)
    return nil, seconds > 600 and self.r:chance(0.3)
end

function stops.interrupted(self, device)
    device:note("interrupted")
    device:away(self.r:lognormal(120, 1.3))
    self.run = true -- the next page decides whether it goes on
    if self.r:chance(self.interrupt_end_share) then return "ended" end
end

-- One more page of a run of interruptions.
function stops.interrupted_again(self, device)
    device:note("interrupted")
    device:away(self.r:lognormal(40, 1))
end

-- Turns back and comes back to the same page.
function stops.look_back(self, device)
    local r = self.r
    local here, way = device.view.screen, {}
    device:note("part")
    for i = 1, r:whole(1, 3) do
        local screen = device:previous_screen()
        if not screen then break end
        if i > 1 then
            device:note("flip")
            device:stay(r:between(0.7, 2))
        end
        way[#way + 1] = device.view.screen
        device:go(screen, "turn")
    end
    if #way == 0 then return end
    device:note("look")
    device:stay(r:between(5, 40), true)
    for i = #way, 1, -1 do
        local screen = i == 1 and here or way[i]
        -- Scrolling on shows as new what wasn't on the screen before.
        if screen.top then screen = device:screen_from(screen.top, device.view.screen.bottom) end
        device:go(screen, "turn")
        if i > 1 then
            device:note("flip")
            device:stay(r:between(0.7, 2))
        end
    end
    device:note("part")
    device:stay(2) -- to find the line again
end

local function other_chapter(self, device)
    local chapters, list = device.book.chapters, {}
    for c, chapter in ipairs(chapters) do
        if chapter.main and c ~= device.view.screen.chapter then list[#list + 1] = chapter end
    end
    return #list > 0 and list[self.r:whole(1, #list)] or nil
end

function stops.jump(self, device)
    local r = self.r
    local chapter = other_chapter(self, device)
    if not chapter then return end
    local target, here = device:screen_at(chapter.start), device.view.screen
    if not device:move_to(target) then return end
    local x = r:unit()
    if x < 0.7 then
        device:note("contents")
        device:window("toc", r:between(3, 15))
    elseif x < 0.9 then
        device:note("link")
        device:touch()
        device:event("link", "internal")
    else
        device:note("search")
        device:window("search", r:between(8, 40))
    end
    device:note("part")
    device:go(target, "menu")
    if r:chance(self.jump_return_share) then
        device:note("look")
        device:stay(r:between(4, 60), true)
        device:go(here, "menu")
        device:note("part")
        return
    end
    self.copy.chapter = device.view.screen.chapter
    return "moved"
end

local function by_place(a, b)
    if a.at ~= b.at then return a.at < b.at end
    return a.order < b.order
end

-- What will happen on this page, in order of its place on it.
function Person:events_on_page(device, seconds, from)
    local r, screen, book = self.r, device.view.screen, device.book
    local units = screen.units / book.stretch
    local pages = units / UNITS_OF_A_PAGE / 100
    local list = {}
    local function add(name, times, low)
        for _ = 1, times do
            local at = r:between(low or 0, 1)
            if at >= from then list[#list + 1] = { name = name, at = at, order = #list } end
        end
    end
    -- Someone who has settled in leaves the menus alone.
    local day = device.now / DAY - 1
    local menus = self.settle_days and day > self.settle_days and 0.1 or 1
    add("glance", r:times(self.micro_per_100 * pages))
    add("menu", r:times(self.menu_per_100 * menus * pages))
    add("footnote", r:times(book.kind.footnotes_per_100 * pages))
    add("highlight", r:times(self.highlight_per_100 * pages))
    add("note", r:times(self.note_per_100 * pages))
    add("pause", r:times(self.pause_per_100 * pages))
    add("look_back", r:times(self.back_per_100 / 2 * pages), 0.3)
    add("jump", r:times(self.jump_per_100 * pages))
    add("lookup", r:poisson(self.speeds[book.lang].lookups_per_1000 * units / 1000 * (1 + 2 * max(0, book.d))))
    if self.run then
        self.run = r:chance(1 - 1 / self.interrupt_run)
        if self.run then add("interrupted_again", 1, from) end
    end
    local per_hour = self.interrupt_per_h + (self.sitting.travelling and 3 or 0)
    add("interrupted", r:poisson(per_hour * seconds / HOUR))
    table.sort(list, by_place)
    return list
end

--[[
Reads the page in front. options:
    from    share of it that needs no reading (it was on the page before)
    pace    1.25: that much faster, as it was read shortly before
    slow    2: half as fast, falling asleep
    reread  a part is read twice in any case
Returns nil when done, "ended" or "moved" as above.
]]
function Person:read(device, options)
    local r, copy, sitting = self.r, self.copy, self.sitting
    local screen = device.view.screen
    local units = screen.units
    device.view.expected = self:needs(device, screen)
    if units == 0 then
        device:stay(r:between(2, 6))
        return
    end
    local stretch = device.book.stretch
    local rate = units / stretch / UNITS_OF_A_PAGE / 100
    local mean = device.view.expected - C.TURN_COST_S
    local seconds = mean * self:noise(units / stretch) * (options.slow or 1) / (options.pace or 1)

    -- first: share of the page seen in the last sitting, read again a bit faster.
    local from, first = options.from or 0, 0
    if copy.half then
        if r:chance(0.5) then
            first = copy.half
            device:note("restart")
        else
            from = max(from, copy.half)
        end
        copy.half = nil
    end
    if from > 0 then device:note("part") end
    if options.pace then device:note("again") end

    local skim = self.skim_per_100 * rate
    if self.skim_per_100 >= 8 then skim = skim * 2 * (1 - screen.q) end
    if r:chance(skim) then
        seconds = seconds * r:between(0.15, 0.5)
        device:note("skim")
    end
    local whole = from == 0 and first == 0 and not options.pace and not options.slow

    local at = from
    local function read_to(place)
        if place <= at then return end
        local seen = max(0, min(place, first) - at)
        device:stay(seconds * (place - at - 0.15 * seen), true)
        at = place
    end
    for _, event in ipairs(self:events_on_page(device, seconds, from)) do
        read_to(event.at)
        local result, start_again = stops[event.name](self, device)
        if result == "ended" then
            device:note("part")
            copy.half = at
            return result
        elseif result == "moved" then
            return result
        elseif start_again then
            device:note("restart")
            device:stay(SECOND_READING * seconds * (at - from), true)
        end
    end
    read_to(1)
    for _ = 1, options.reread and 1 or r:times(self.reread_per_100 * rate) do
        device:note("reread")
        device:stay(SECOND_READING * r:between(0.2, 1) * seconds, true)
    end
    device:pass(C.TURN_COST_S, true)
    device.view.whole = whole
    sitting.units = sitting.units + units
    sitting.seconds = sitting.seconds + seconds * (1 - from)
    copy.units_read = copy.units_read + units
end

-- Books on the shelf -----------------------------------------------------------------------------------------------------------

-- Where this reader will give up, in units read; or nil.
local function plan_giving_up(self, copy)
    local book, r = copy.book, self.book_r
    copy.give_up_at = nil
    if copy.again then return end
    local share = min(0.9, self.abandon_share * book.kind.abandon_x * (book.hard and 2 or 1))
    if r:chance(share) then
        copy.give_up_at = copy.units_read + (copy.to_read - copy.units_read) * r:beta(1.2, 4)
    end
end

function Person:take_book(device)
    local r, book = self.book_r, nil
    local other = self.partner
    if other and r:chance(0.1) then
        for _, candidate in ipairs(device.books) do
            if not self.had[candidate] and self.speeds[candidate.lang] then book = candidate end
        end
    end
    if not book then
        book = new_book(r, self, #device.books + 1, device.shelf)
        device.books[#device.books + 1] = book
    end
    self.had[book] = true
    local again = r:chance(self.rebook_share)
    local copy = { book = book, again = again, b = r:normal(0, self.book_sd) + (again and 0.11 or 0), units_read = 0,
        to_read = book.main_end, flips_front = r:chance(0.6), last_read = device.now, new = true }
    if book.kind_name == "text" then
        local list = {}
        for c, chapter in ipairs(book.chapters) do
            if chapter.main then table.insert(list, r:whole(1, #list + 1), c) end
        end
        copy.todo, copy.to_read = {}, 0
        for i = 1, max(1, floor(#list * r:between(0.15, 0.6) + 0.5)) do
            copy.todo[i] = list[i]
            copy.to_read = copy.to_read + book.chapters[list[i]].units
        end
    end
    plan_giving_up(self, copy)
    self.reading[#self.reading + 1] = copy
    return copy
end

local function remove(list, item)
    for i, other in ipairs(list) do
        if other == item then return table.remove(list, i) end
    end
end

-- The book for a sitting that starts at `start`, or nil: nothing to read yet.
function Person:choose(device, start)
    local r = self.book_r
    for i, entry in ipairs(self.shelved) do
        if entry.due <= start and entry.copy ~= self.copy and self.copy and self.copy.last_read > entry.copy.last_read then
            table.remove(self.shelved, i)
            local copy = entry.copy
            copy.done, copy.resumed_at = nil, copy.units_read
            plan_giving_up(self, copy)
            if r:chance(0.5) then copy.look_back = { pages = r:whole(2, 6) } end
            self.reading[#self.reading + 1] = copy
            return copy
        end
    end
    local last = self.copy and not self.copy.done and self.copy or nil
    if last and r:chance(0.7) then return last end
    local others = {}
    for _, copy in ipairs(self.reading) do
        if copy ~= last then others[#others + 1] = copy end
    end
    if #self.reading < self.parallel_books and start >= self.wait_until then others[#others + 1] = "new" end
    local choice = #others > 0 and others[r:whole(1, #others)] or last
    if choice == "new" then return self:take_book(device) end
    return choice
end

function Person:finish_book(device, how)
    local copy, r = self.copy, self.book_r
    copy.done = true
    remove(self.reading, copy)
    if how == "given up" then
        if r:chance(0.3) then
            device:book_event("status", "abandoned")
        elseif r:chance(self.resume_share) then
            self.shelved[#self.shelved + 1] = { copy = copy,
                due = device.now + DAY * max(14, r:lognormal(self.resume_median_d, 0.8)) }
        end
        return
    end
    if how == "complete" then
        device:book_event("status", "complete")
        device.book.row.rating = r:whole(2, 5)
    end
    if not self.sitting.binge then self.wait_until = device.now + DAY * r:lognormal(self.between_books_d, 0.8) end
end

-- Sittings -----------------------------------------------------------------------------------------------------------------------

-- Turns the pages back that were read before, to read them again.
function Person:turn_back(device, look_back)
    local n = 0
    for _ = 1, look_back.pages do
        local screen = device:previous_screen()
        if not screen or screen.units == 0 then break end
        device:note("flip")
        device:stay(self.r:between(0.7, 2))
        device:go(screen, "turn")
        n = n + 1
    end
    if n > 0 then
        self.copy.half = nil
        self.sitting.again, self.sitting.again_pace = n, look_back.pace
    end
end

function Person:change_layout(device)
    local r, sitting = self.r, self.sitting
    local old, new = device.book.settings, {}
    for key, value in pairs(old) do new[key] = value end
    if sitting.undo then
        new, sitting.undo = sitting.undo, nil
    else
        local x, step = r:unit(), r:chance(0.5) and 1 or -1
        if x < 0.7 then
            local size = old.font_size + step * r:whole(1, 2)
            if math.abs(size - self.font_size) > 4 then size = 2 * old.font_size - size end
            new.font_size = size
        elseif x < 0.85 then
            new.line_spacing = old.line_spacing + step * 5
            if new.line_spacing > 120 or new.line_spacing < 85 then new.line_spacing = old.line_spacing - step * 5 end
        elseif x < 0.95 then
            new.margins = old.margins + step * 5
            if new.margins > 30 or new.margins < 5 then new.margins = old.margins - step * 5 end
        elseif x < 0.975 then
            new.face = 3 - old.face
        else
            new.turned = not old.turned
        end
        if r:chance(0.4) then sitting.undo, sitting.undo_in = old, r:whole(1, 3) end
    end
    sitting.from = device:change_layout(new)
    self.copy.half = nil
end

-- Before a page that just appeared is read. Every way out has an unread page in front.
function Person:on_arrival(device)
    local r, sitting = self.r, self.sitting
    if sitting.undo then
        sitting.undo_in = sitting.undo_in - 1
        if sitting.undo_in <= 0 then
            device:stay(r:between(1, 4))
            self:change_layout(device)
        end
    elseif sitting.change_at and device.now >= sitting.change_at then
        sitting.change_at = nil
        device:stay(r:between(1, 4))
        self:change_layout(device)
    end
    if sitting.from then return end
    local pages = device.view.screen.units / device.book.stretch / UNITS_OF_A_PAGE / 100
    if r:chance(self.skip_per_100 * pages) then
        for _ = 1, 1 + floor(log(r:unit()) / log(0.75)) do
            local screen = device:next_screen()
            if not screen or screen.start + screen.units > device.book.main_end then break end
            device:note("flip")
            device:stay(r:between(0.6, 2.5))
            device:go(screen, "turn")
        end
    elseif r:chance(self.back_per_100 / 2 * pages) then
        local here, screen = device.view.screen, device:previous_screen()
        if screen then
            device:note("look")
            device:stay(r:between(1, 4))
            device:go(screen, "turn")
            device:note("look")
            device:stay(r:between(8, 25), true)
            if here.top then here = device:screen_from(here.top, device.view.screen.bottom) end
            device:go(here, "turn")
        end
    end
end

-- Automatic turns: the page goes by itself after `interval` seconds, but for a
-- few on which the reader taps.
function Person:auto_page(device, interval)
    local r, screen = self.r, device.view.screen
    device.view.expected = self:needs(device, screen)
    device:note("auto")
    if r:chance(0.04) then
        local back = device:previous_screen()
        if back then
            device:pass(eighths(r:between(1, 5)))
            device:go(back, "turn")
            device:note("look")
            device:pass(eighths(r:between(2, 8)), true)
            if screen.top then screen = device:screen_from(screen.top, device.view.screen.bottom) end
            device:go(screen, "turn")
            device:note("auto")
        end
    end
    local seconds = screen.units == 0 and 0
        or eighths((device.view.expected - C.TURN_COST_S) * self:noise(screen.units / device.book.stretch) + C.TURN_COST_S)
    local early = r:chance(0.08)
    local shown = early and eighths(interval * r:between(0.4, 0.95)) or interval
    device:pass(min(shown, seconds), true)
    device:pass(max(0, shown - seconds))
    if seconds > shown then device:note("part") end
    self.sitting.units = self.sitting.units + screen.units
    self.sitting.seconds = self.sitting.seconds + min(shown, seconds)
    self.copy.units_read = self.copy.units_read + screen.units
    return early and "turn" or "auto"
end

-- The reader falls asleep over the page in front.
function Person:fall_asleep(device, interval)
    local r, copy = self.r, self.copy
    local unread = 0
    copy.half = nil
    if interval then
        local finish = device.now + r:between(5, 40) * 60
        while device.now < finish do
            local screen = device:next_screen()
            if not screen then break end
            device:note("unread")
            device:pass(interval)
            device:go(screen, "auto")
            unread = unread + 1
        end
    else
        device.view.expected = self:needs(device, device.view.screen)
        device:stay(r:between(0.2, 0.8) * device.view.expected, true)
        device:note("part")
    end
    device:note("asleep")
    copy.look_back = { pages = unread > 0 and unread or r:whole(1, 4), pace = 1.25 }
    device:put_down("timeout")
end

-- What the page just read means for the book: "finished", "given up" or nil.
-- For a textbook it may also ask for a jump to the next chapter.
function Person:book_state(device)
    local copy, book, screen = self.copy, device.book, device.view.screen
    local finish = screen.start + screen.units
    if copy.give_up_at and copy.units_read >= copy.give_up_at then return "given up" end
    if copy.todo then
        local chapter = book.chapters[copy.chapter]
        if finish < chapter.start + chapter.units then return nil end
        table.remove(copy.todo, 1)
        if not copy.todo[1] then return "finished" end
        copy.chapter = nil
    elseif finish >= book.main_end then
        return "finished"
    end
end

-- Turns on past the end of what was read, and sees that something else begins.
function Person:look_on(device)
    local screen = device:next_screen()
    if not screen or not device:go(screen, "turn") then return end
    device:note("look")
    device:stay(self.r:between(1, 4))
end

-- To the next chapter the reader has chosen, through the contents.
function Person:to_chapter(device)
    local copy = self.copy
    copy.chapter = copy.todo[1]
    local start = device.book.chapters[copy.chapter].start
    local here = device.view.screen
    if here.start + here.units == start then return device:go(device:next_screen(), "turn") end
    if here.chapter > 1 then self:look_on(device) end
    local target = device:screen_at(start)
    device:note("contents")
    device:window("toc", self.r:between(3, 15))
    device:go(target, "menu")
end

function Person:end_of_book(device, state)
    local r, copy = self.r, self.copy
    if state == "given up" then
        self:finish_book(device, state)
    elseif copy.todo then
        self:look_on(device)
        self:finish_book(device, "left")
    elseif device.book.main_end < device.book.total then
        -- Notes and index: a look, and that's it.
        self:look_on(device)
        self:finish_book(device, r:chance(0.5) and "complete" or "left")
    else
        device:touch()
        device:book_event("end_reached")
        self:finish_book(device, "complete")
        device:stay(r:between(2, 6))
    end
    device:put_down("close")
end

-- When the time is up: how far the reader goes on, as a place in the book.
function Person:last_goal(device, plan)
    local r, book, screen = self.r, device.book, device.view.screen
    local at = screen.start + screen.units
    local pace = (device.view.expected - C.TURN_COST_S) / max(1, screen.units)
    if at >= 0.95 * book.main_end and not self.copy.todo and (book.main_end - at) * pace < 2700 and r:chance(0.8) then
        return book.main_end
    end
    local chapter = book.chapters[screen.chapter]
    local chapter_end = chapter.start + chapter.units
    if r:chance(self.chapter_stop_share) and (chapter_end - at) * pace <= max(300, 0.4 * plan.seconds) then
        return chapter_end
    end
    return at
end

function Person:sit(device, plan)
    local r, copy = self.r, self.copy
    local sitting = self.sitting
    local book = device.book
    local finish, goal = device.now + plan.seconds, nil
    if r:chance(self.layout_changes_per_100_sittings / 100
        * (self.settle_days and plan.day > self.settle_days and 0.1 or 1)) then
        sitting.change_at = device.now + r:unit() * plan.seconds
    end
    if copy.look_back then
        self:turn_back(device, copy.look_back)
        copy.look_back = nil
    end
    local interval
    if plan.auto then
        local usual = device.capacity or page_units(self, book.lang)
        interval = max(5, 5 * floor((usual * 60 / self.speeds[book.lang].wpm + C.TURN_COST_S) * 1.15 / 5 + 0.5))
        device:window("menu_top", r:between(3, 8))
    end
    local drowsy, drowsy_pages, drowsy_from = nil, nil, nil

    while true do
        local screen = device.view.screen
        local result, turn_how = nil, "turn"
        if copy.todo and not copy.chapter and screen.chapter > 1 then copy.chapter = screen.chapter end
        if screen.chapter == 1 and copy.flips_front and screen.units > 0 then
            device:note("flip")
            device:stay(r:between(1, 4))
        elseif interval then
            turn_how = self:auto_page(device, interval)
        else
            local options = { from = sitting.from }
            sitting.from = nil
            if sitting.again and sitting.again > 0 then
                options.pace = sitting.again_pace
                if not options.pace then device:note("again") end
                sitting.again = sitting.again - 1
            end
            if drowsy then
                options.slow = 1.1 + 0.9 * (drowsy - 1) / max(1, drowsy_pages - 1)
                options.reread = true
            end
            result = self:read(device, options)
        end
        if result == "ended" then
            return device:put_down(r:weighted({ "button", "cover", "timeout", "close" }, self["end"]))
        end
        if result ~= "moved" then
            screen = device.view.screen
            local state
            if screen.chapter > 1 then state = self:book_state(device) end
            if state then return self:end_of_book(device, state) end

            local at = screen.start + screen.units
            if not goal and device.now >= finish then
                goal = self:last_goal(device, plan)
                if plan.asleep then drowsy, drowsy_pages, drowsy_from = 0, r:whole(3, 10), at end
            end
            if drowsy then drowsy = drowsy + 1 end
            local over = goal and (drowsy and drowsy > drowsy_pages or not drowsy and at >= goal)

            if copy.todo and not copy.chapter then
                -- Past the front matter there is only a jump to the chosen chapter.
                if screen.chapter > 1 or screen.units > 0 then
                    self:to_chapter(device)
                else
                    device:go(device:next_screen(), turn_how)
                end
            else
                device:go(device:next_screen(), turn_how)
            end
            if over and drowsy_from then return self:fall_asleep(device, interval) end
            if over then
                device:stay(r:between(1, 3))
                return device:put_down(r:weighted({ "button", "cover", "timeout", "close" }, self["end"]))
            end
            if not interval and device.view.screen.chapter > 1 then self:on_arrival(device) end
        end
    end
end

-- When somebody reads ----------------------------------------------------------------------------------------------------------------

-- Minutes east of UTC that the body lives by.
local function body_offset(person, day)
    local offset, trip = person.utc_offset_min, 0
    for _, event in ipairs(person.events) do
        local since = day - event.day
        if event.kind == "dst" and since >= 0 then
            offset = offset + event.shift_min
            if since < 3 then trip = trip - event.shift_min / 2 * (1 - since / 3) end
        elseif event.kind == "trip" and since >= 0 then
            local size = math.abs(event.shift_min)
            local sign = event.shift_min < 0 and -1 or 1
            local moved = min(size, 60 * min(since, event.days))
            if since > event.days then moved = max(0, moved - 60 * (since - event.days)) end
            trip = trip + sign * moved
        end
    end
    return offset + trip
end

local function in_spans(spans, day)
    for _, span in ipairs(spans) do
        if day >= span.from and day < span.to then return span end
    end
end

-- All sittings of a person: { start, seconds, day, person, ... }, in order.
function Person:plan()
    local r, days = self.plan_r, self.days
    -- Always drawn for the whole history, so that --days only cuts it off.
    local years = self.traits.days / 365
    local breaks, binges, plans = {}, {}, {}
    for _ = 1, r:poisson(self.gap_per_y * years) do
        local from = r:between(1, self.traits.days)
        breaks[#breaks + 1] = { from = from, to = from + r:lognormal(self.gap_median_d, 0.8) }
    end
    for _ = 1, r:poisson(self.binge_per_y * years) do
        local from = floor(r:between(0, self.traits.days))
        binges[#binges + 1] = { from = from, to = from + self.binge_days }
    end
    local function add(day, hour, seconds, more)
        local start = eighths(DAY + day * DAY + hour * HOUR - body_offset(self, day) * 60)
        if start < 0 then return end
        local plan = more or {}
        plan.start, plan.seconds, plan.day, plan.person = start, max(60, min(5 * HOUR, seconds)), day, self
        plans[#plans + 1] = plan
    end

    local week_factor = 1
    for day = 0, days - 1 do
        local day_r = random_from("day", self.id, self.seed, day)
        if day % 7 == 0 then
            week_factor = exp(random_from("week", self.id, self.seed, day):normal(-self.week_sigma ^ 2 / 2,
                self.week_sigma))
        end
        local binge = in_spans(binges, day)
        if not in_spans(breaks, day) then
            local later = self.slots_later
            local level = self.rate_levels and self.rate_levels[floor(day / 28)] or 1
            for _, slot in ipairs(later and day >= later.from and later.slots or self.slots) do
                local weight = 7 / (5 + 2 * slot.weekend_x) * (day % 7 >= 5 and slot.weekend_x or 1)
                local rate = slot.per_week / 7 * weight * week_factor * level * (binge and self.binge_x or 1)
                for _ = 1, day_r:poisson(rate) do
                    add(day, day_r:normal(slot.hour, slot.sd_h),
                        60 * day_r:lognormal(slot.minutes, self.minutes_sigma) * (binge and 1.5 or 1),
                        { binge = binge ~= nil })
                end
            end
        end
        for _, event in ipairs(self.events) do
            if event.kind == "trip" and (day == event.day or day == event.day + event.days) then
                add(day, day_r:between(8, 18), 60 * day_r:lognormal(120, 0.5), { travelling = true })
            end
        end
    end
    table.sort(plans, function(a, b) return a.start < b.start end)

    local merged = {}
    for _, plan in ipairs(plans) do
        local last = merged[#merged]
        if last and plan.start < last.start + last.seconds then
            last.seconds = max(last.seconds, plan.start + plan.seconds - last.start)
            last.binge, last.travelling = last.binge or plan.binge, last.travelling or plan.travelling
        else
            merged[#merged + 1] = plan
        end
    end
    for _, plan in ipairs(merged) do
        local hour = (plan.start / HOUR + offset_min(self, plan.start) / 60 - self.sleepy_from_h) % 24
        plan.asleep = (hour < 6 or hour + plan.seconds / HOUR > 24) and r:chance(self.asleep_share)
        plan.auto = r:chance(self.auto_turn_share)
    end
    self.breaks = breaks
    return merged
end

-- After a break of more than 30 days many books are never opened again.
function Person:after_long_breaks(start)
    local day = start / DAY - 1
    for _, span in ipairs(self.breaks) do
        if not span.over and day >= span.to then
            span.over = true
            if span.to - span.from > 30 then
                for i = #self.reading, 1, -1 do
                    local copy = self.reading[i]
                    if self.book_r:chance(0.4) then
                        copy.done = true
                        table.remove(self.reading, i)
                    else
                        copy.look_back = { pages = self.book_r:whole(2, 6) }
                    end
                end
            end
        end
    end
end

-- Moments when the wall clock moves against the boot clock.
local function clock_changes(person)
    local list = {}
    local r = random_from("clock", person.id, person.seed)
    local function add(day, seconds)
        list[#list + 1] = { at = DAY + day * DAY - person.utc_offset_min * 60, seconds = seconds }
    end
    for _, event in ipairs(person.events) do
        if event.kind == "clock_jump" then
            add(event.day, event.jump_s)
        elseif event.kind == "trip" and event.device_follows == 0 then
            add(event.day + 3.5, event.shift_min * 60)
            add(event.day + event.days + 0.5 + r:between(0, 4), -event.shift_min * 60)
        end
    end
    table.sort(list, function(a, b) return a.at < b.at end)
    return list
end

-- One history: a device and the one or two people who use it.
local function simulate(traits, options, sink)
    local people, plans, days = {}, {}, 0
    for i, entry in ipairs(traits) do
        local person = new_person(entry, options.seed, min(entry.days, options.days or entry.days))
        person.seed = options.seed
        people[i] = person
        days = max(days, person.days)
        for _, plan in ipairs(person:plan()) do plans[#plans + 1] = plan end
    end
    if people[2] then people[1].partner, people[2].partner = people[2], people[1] end
    table.sort(plans, function(a, b)
        if a.start ~= b.start then return a.start < b.start end
        return a.person.id < b.person.id
    end)

    local device = new_device(people, sink)
    device.shelf = options.shelf
    device.now = plans[1] and eighths(plans[1].start - 60) or DAY
    device:coverage("plugin_on")
    local changes = clock_changes(people[1])
    for _, plan in ipairs(plans) do
        local person = plan.person
        -- A sitting that began before the last one was over is part of it.
        if plan.start >= device.now + 60 then
            person:after_long_breaks(plan.start)
            local copy = person:choose(device, plan.start)
            if copy then
                device:rest_until(plan.start)
                while changes[1] and changes[1].at <= device.now do
                    -- The clock is set outside KOReader, so the book is closed first.
                    if device.running then
                        if device.view then device:pass(eighths(person.r:between(2, 20))) end
                        device:stop_app()
                    end
                    device.now = device.now + 60
                    device.adjust = device.adjust + changes[1].seconds
                    device:coverage("clock_jump", changes[1].seconds)
                    table.remove(changes, 1)
                end
                device:start_app()
                -- Who opens a book also closes the one that lies open.
                if device.view and device.book ~= copy.book then
                    device:pass(eighths(person.r:between(2, 8)))
                    device:close()
                end
                -- Days without reading, or without this book.
                local away = max(device.now - (person.last_read or device.now),
                    copy.new and 0 or device.now - copy.last_read)
                device.person, person.copy = person, copy
                person.sitting = { units = 0, seconds = 0, s = person.r:normal(0, person.sitting_sd),
                    after_break = away >= 14 * DAY, travelling = plan.travelling, binge = plan.binge }
                person.run = false
                if not device.view then device:open(copy.book) end
                device.view.person = person
                -- On a shared book the reader first goes to their own place.
                if not copy.new and person.partner and copy.place ~= device.book.place then
                    local target = device:screen_at(copy.place)
                    if device:move_to(target) then
                        device:pass(eighths(person.r:between(1, 4)))
                        device:note("contents")
                        device:window("toc", person.r:between(3, 15))
                        device:go(target, "menu")
                    end
                elseif copy.new and copy.book.place > 0 then
                    device:note("contents")
                    device:window("toc", person.r:between(3, 15))
                    device:go(device.screens and device.screens[1] or device:screen_at(0), "menu")
                end
                copy.new = false
                local book = copy.book
                person:sit(device, plan)
                copy.place, copy.last_read, person.last_read = book.place, device.now, device.now
            end
        end
    end
    if device.forgotten then
        device:rest_until(device.now + device.forgotten + 60)
    elseif device.asleep then
        device:rest_until(device.now + 60)
    end
    if device.running then device:stop_app() end

    -- The truth in the header: averages over the pages read once and in full.
    local truth = { reader = people[1].id, set = people[1].set, seed = options.seed, days = days, people = {},
        clean_wpm_by_language = {} }
    local units, seconds, by_language = 0, 0, {}
    for i, person in ipairs(people) do
        local speeds = {}
        for _, entry in ipairs(person.langs) do
            local sum = person.sums[entry.lang] or { units = 0, seconds = 0 }
            local all = by_language[entry.lang] or { units = 0, seconds = 0 }
            by_language[entry.lang] = all
            all.units, all.seconds = all.units + sum.units, all.seconds + sum.seconds
            units, seconds = units + sum.units, seconds + sum.seconds
            local growth = (1 + entry.growth_pct_y / 100) ^ (person.days / 365)
            speeds[entry.lang] = { first_day_wpm = entry.wpm,
                last_day_wpm = floor(entry.wpm * growth * exp(person.level[floor(person.days / 7)]) * 100 + 0.5) / 100,
                clean_wpm = sum.seconds > 0 and floor(sum.units * 6000 / sum.seconds + 0.5) / 100 or nil }
        end
        truth.people[i] = { id = person.id, languages = speeds }
    end
    local first = people[1].langs[1].wpm
    truth.clean_wpm = seconds > 0 and floor(units * 6000 / seconds + 0.5) / 100 or first
    for lang, sum in pairs(by_language) do
        truth.clean_wpm_by_language[lang] = sum.seconds > 0 and floor(sum.units * 6000 / sum.seconds + 0.5) / 100 or nil
    end
    -- The clock may have been ahead for a while; the export is made at the end.
    local ts = device:wall()
    local header = { type = "header", format = 1, schema = schema.version,
        install_id = random_from("install", people[1].id, options.seed):hex(32), plugin_version = PLUGIN_VERSION,
        exported_ts = ts + 60, share_safe = false, truth = truth }
    return header, device.tables
end

-- Files -------------------------------------------------------------------------------------------------------------------------------------

-- Calls write(line) for the header and all tables, in the order of the file.
-- streamed: functions that write the tables that aren't in memory.
local function write_all(header, tables, streamed, write)
    write(assert(jsonl.encode(header)))
    for _, name in ipairs(schema.export_order) do
        if streamed[name] then
            streamed[name]()
        else
            for _, row in ipairs(tables[name]) do write(assert(jsonl.encode(row))) end
        end
    end
end

local peoplesim = { page_units = page_units }

function peoplesim.rows(people, options)
    if people.id then people = { people } end
    options = options or {}
    local views, events, truth = {}, {}, {}
    local header, tables = simulate(people, { seed = options.seed or 1, days = options.days }, {
        page_view = function(row) views[#views + 1] = row end,
        reader_event = function(row) events[#events + 1] = row end,
        truth = function(row) truth[#truth + 1] = row end,
    })
    tables.page_view, tables.reader_event = views, events
    return { header = header, tables = tables, truth = truth }
end

function peoplesim.history(people, options)
    local data = peoplesim.rows(people, options)
    local lines, truth = {}, {}
    write_all(data.header, data.tables, {}, function(line) lines[#lines + 1] = line end)
    for i, row in ipairs(data.truth) do truth[i] = assert(jsonl.encode(row)) end
    return { lines = lines, truth = truth }
end

local function stop(text)
    error({ text = text }, 0)
end

-- A file written in large pieces: small writes are slow on some drives.
local function open_writer(path)
    local file, err = io.open(path, "wb")
    if not file then stop(err) end
    local lines, n = {}, 0
    local writer = {}
    local function flush()
        local ok, write_err = file:write(table.concat(lines, "", 1, n))
        if not ok then stop(write_err) end
        n = 0
    end
    function writer.line(line)
        lines[n + 1], lines[n + 2] = line, "\n"
        n = n + 2
        if n >= 1000 then flush() end
    end
    function writer.row(row)
        writer.line(assert(jsonl.encode(row)))
    end
    function writer.copy(from)
        flush()
        local source, open_err = io.open(from, "rb")
        if not source then stop(open_err) end
        while true do
            local piece = source:read(1048576)
            if not piece then break end
            lines[1], n = piece, 1
            flush()
        end
        source:close()
    end
    function writer.close()
        flush()
        local ok, close_err = file:close()
        if not ok then stop(close_err) end
    end
    return writer
end

local function write_history(people, out, options)
    local id = people[1].id
    local views_path, events_path = out .. "/" .. id .. ".views.tmp", out .. "/" .. id .. ".events.tmp"
    local views, events = open_writer(views_path), open_writer(events_path)
    local truth = open_writer(out .. "/truth/" .. id .. ".truth.jsonl")
    local header, tables = simulate(people, options,
        { page_view = views.row, reader_event = events.row, truth = truth.row })
    views.close()
    events.close()
    truth.close()
    local file = open_writer(out .. "/" .. id .. ".jsonl")
    write_all(header, tables, {
        page_view = function() file.copy(views_path) end,
        reader_event = function() file.copy(events_path) end,
    }, file.line)
    file.close()
    os.remove(views_path)
    os.remove(events_path)
end

-- Everybody in groups that share a device, the smaller id first.
local function groups_of(people)
    local by_id, groups = {}, {}
    for _, person in ipairs(people) do by_id[person.id] = person end
    for _, person in ipairs(people) do
        local other = person.shares_with and by_id[person.shares_with]
        if not other then
            groups[#groups + 1] = { person }
        elseif person.id < other.id then
            groups[#groups + 1] = { person, other }
        end
    end
    return groups
end

-- About how many page views a history has.
local function size_of(group, days)
    local size = 0
    for _, person in ipairs(group) do
        for _, slot in ipairs(person.slots) do
            size = size + slot.per_week * slot.minutes * person.langs[1].wpm / person.page_units
                * min(person.days, days or person.days)
        end
    end
    return size
end

-- The groups of one part: the largest first, each to the part with the least so far.
local function part_of(groups, part, of, days)
    local order, loads, mine = {}, {}, {}
    for i, group in ipairs(groups) do order[i] = { group = group, size = size_of(group, days) } end
    table.sort(order, function(a, b)
        if a.size ~= b.size then return a.size > b.size end
        return a.group[1].id < b.group[1].id
    end)
    for n = 1, of do loads[n] = 0 end
    for _, entry in ipairs(order) do
        local least = 1
        for n = 2, of do
            if loads[n] < loads[least] then least = n end
        end
        loads[least] = loads[least] + entry.size
        if least == part then mine[#mine + 1] = entry.group end
    end
    return mine
end

local USAGE = "usage: luajit tools/peoplesim.lua --out folder [--set tune|test|all] [--id p001] [--days n] [--seed n]"
    .. " [--part n/of] [--more n] [--books file]"

local function command(args)
    local options = { set = "all", seed = "1" }
    local known = { out = true, set = true, id = true, days = true, seed = true, part = true, more = true, books = true }
    for i = 1, #args, 2 do
        local name, value = args[i]:match("^%-%-(%l+)$"), args[i + 1]
        if not known[name] then stop("unknown option " .. args[i] .. "\n" .. USAGE) end
        if not value then stop(args[i] .. " needs a value\n" .. USAGE) end
        options[name] = value
    end
    if not options.out then stop("missing --out\n" .. USAGE) end
    if options.set ~= "all" and options.set ~= "tune" and options.set ~= "test" then stop("unknown --set\n" .. USAGE) end
    for _, name in ipairs({ "days", "seed", "more" }) do
        if options[name] then
            local n = options[name]:match("^%d+$") and tonumber(options[name])
            if not n or n > 2 ^ 31 or (name ~= "seed" and n < 1) then stop("--" .. name .. " needs a whole number") end
            options[name] = n
        end
    end
    local part, of = 1, 1
    if options.part then
        part, of = options.part:match("^(%d+)/(%d+)$")
        part, of = tonumber(part), tonumber(of)
        if not part or part < 1 or part > of then stop("--part needs n/of, such as 2/4") end
    end

    local shelf
    if options.books then
        local load, problem = loadfile(options.books)
        if not load then stop(problem) end
        shelf = {}
        for _, book in ipairs(load()) do
            shelf[book.lang] = shelf[book.lang] or {}
            table.insert(shelf[book.lang], book)
        end
    end
    local people = options.more and require("tools.newcomers")(population, options.more, options.seed)
        or population.people

    local groups = {}
    for _, group in ipairs(groups_of(people)) do
        local wanted = options.set == "all" or group[1].set == options.set
        if options.id then
            wanted = wanted and (group[1].id == options.id or (group[2] and group[2].id == options.id))
        end
        if wanted then groups[#groups + 1] = group end
    end
    if #groups == 0 then stop("nobody fits these options") end

    local folder = options.out:gsub("(.)/+$", "%1")
    os.execute("mkdir -p '" .. (folder .. "/truth"):gsub("'", "'\\''") .. "'")
    for _, group in ipairs(part_of(groups, part, of, options.days)) do
        write_history(group, folder, { seed = options.seed, days = options.days, shelf = shelf })
        collectgarbage()
    end
end

function peoplesim.main(args)
    local ok, err = xpcall(function() command(args) end, function(problem)
        if type(problem) == "table" and problem.text then return problem.text end
        return debug.traceback(tostring(problem), 2)
    end)
    if ok then return true end
    return nil, err
end

if as_module then return peoplesim end

local ok, err = peoplesim.main(arg)
if not ok then
    io.stderr:write("peoplesim: ", err, "\n")
    os.exit(1)
end
