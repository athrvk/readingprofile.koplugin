-- SPDX-License-Identifier: AGPL-3.0-or-later
local phrases = require("readingprofile_phrases")

local FIXTURES = TEST_ROOT .. "/tests/fixtures/profile/"
local samples = dofile(FIXTURES .. "samples.lua")
local NAMES = { "day0", "day1", "day3", "week1", "week2", "week4", "quiet", "done", "full" }
local N = "\194\160"

local ENTRY = {}
for _, entry in ipairs(phrases.list) do
    assert_eq(ENTRY[entry.key], nil, "twice: " .. entry.key)
    ENTRY[entry.key] = entry
end

local function values_for(key, variant, more)
    local values = {}
    local own = (samples.keys[key] or {})[variant] or {}
    for _, from in ipairs({ samples.common, own, more or {} }) do
        for name, value in pairs(from) do values[name] = value end
    end
    return values
end

local function each(fn)
    for _, entry in ipairs(phrases.list) do
        for i, item in ipairs(entry) do fn(entry.key, i, item, entry) end
    end
end

local function plain(text) return (text:gsub(N, " ")) end

local tests = {}

tests["every wording can be filled in, and has our voice: no praise, no streaks, no exclamation marks, no I"] = function()
    local wordings = {}
    each(function(key, i, item) wordings[#wordings + 1] = { key .. " " .. i, key, i, item } end)
    each_case(wordings, function(row)
        local key, i, item = row[2], row[3], row[4]
        local filled = phrases.text(key, values_for(key, i), { today = 20793 }, i)
        assert_eq(type(filled), "string")
        for _, rest in ipairs({ "[{}]", "nil", "  " }) do assert_eq(filled:find(rest), nil, filled) end
        assert_eq(#filled > 0, true)
        for _, text in ipairs({ item[1], item.one }) do
            local lower = " " .. text:lower():gsub("[%p]", " ") .. " "
            for _, word in ipairs({ "great", "well done", "congrat", "amazing", "impressive", " only a day", "streak",
                "in a row", "keep it up", "goal", "behind schedule", "faster", "better" }) do
                assert_eq(lower:find(word, 1, true), nil, word)
            end
            assert_eq(text:find("!", 1, true), nil, text)
            assert_eq(text:find("'", 1, true), nil, "a straight apostrophe: " .. text)
            -- The menu speaks for the reader: "when I'll finish".
            if not key:match("^menu%.") then assert_eq(text:find("%f[%w]I%f[%W]"), nil, text) end
        end
    end)
end

tests["what is met often has three wordings or more"] = function()
    for _, key in ipairs({ "form.much", "form.full", "form.normal", "form.light", "form.young", "form.T", "form.D", "form.S",
        "book.s1", "book.where", "best.s1", "close.s1", "noun.owl", "noun.band", "noun.sat_sun", "noun.fri_sat",
        "noun.reader", "adjective.steady", "adjective.patient", "adjective.nimble", "adjective.hungry",
        "adjective.loyal", "adjective.curious", "book.weeks", "open.s1", "seven.s1", "quiet.s1" }) do
        assert_eq(#ENTRY[key] >= 3 and #ENTRY[key] <= 6, true, key .. " has " .. #ENTRY[key])
    end
end

tests["something always fits, whatever is missing"] = function()
    -- The least that story knows on each of these.
    for key, values in pairs({
        ["day0.s1"] = {}, ["first.s1"] = { sittings = 1 }, ["sofar.s1"] = { day_no = 2 },
        ["firstweek.s1"] = { read_s = 300, days = 1 }, ["form.much"] = {}, ["form.full"] = {}, ["form.normal"] = {},
        ["form.light"] = {}, ["form.none"] = { this_s = 900 }, ["form.T"] = { this_s = 900, usual_s = 5000 },
        ["form.D"] = { days = 1, usual_days = 3 }, ["form.S"] = { sitting_s = 300, usual_sitting_s = 540 }, ["quiet.s2"] = {},
        ["seven.s1"] = { days = 1 }, ["book.s1"] = { left_s = 900 }, ["book.where"] = {}, ["open.where"] = {},
        ["open.s1"] = { left_s = 60 }, ["noun.owl"] = { percent = 100, from = 21 },
        ["noun.reader"] = { percent = 70, from = 18, to = 21 }, ["adjective.steady"] = { days = 20, recorded = 28 },
        ["close.s1"] = { k = 4, n = 5 }, ["tell.month.s1"] = { read_s = 200 },
    }) do
        assert_eq(phrases.fits(key, (phrases.choose(key, values, 100, {})), values), true, key)
        assert_eq(type(phrases.text(key, values)), "string", key)
    end
    for _, whole in ipairs({ true, false }) do
        assert_eq(type(phrases.text("done.s1", { read_s = 300, days = 1, whole = whole, first_day = 5, last_day = 5,
            pages = 0 })), "string")
    end
    for _, so_far in ipairs({ true, false }) do
        assert_eq(type(phrases.text("best.s1", { day = 5, so_far = so_far, read_s = 300 })), "string")
    end
    for _, days in ipairs({ 0, 1 }) do
        assert_eq(type(phrases.text("quiet.s1", { read_s = 300, days = days })), "string")
    end
end

tests["sentences say what the figures say"] = function()
    local function say(key, values, variant, env) return plain(phrases.text(key, values, env, variant)) end
    assert_eq(say("form.full", { best_day = 20793, days = 5 }, 3),
        "A fuller week than usual, fullest on Sunday. 50 is your normal.")
    assert_eq(say("tell.share.s1", { day = 20793, title = "A" }, 2), "On Sunday, 6 December, with “A”.")
    assert_eq(phrases.text("form.T", { this_s = 3500, usual_s = 3700, days = 3, books = 1 }), nil)
    assert_eq(say("adjective.patient", { sitting_s = 5400 }, 1), "Your usual sitting lasts 1 hour 30 minutes.")
    assert_eq(say("adjective.nimble", { times = 2, sitting_s = 600 }, 4),
        "On a day with reading, you sit down to it about twice.")
    assert_eq(phrases.fits("tell.days30.s1", 2, { before = 0 }), false)
    assert_eq(say("more.week2"), "After 2 weeks")
    assert_eq(say("more.week4"), "After 4 weeks")
    assert_eq(say("form.T", { this_s = 17760, usual_s = 13080 }, 1),
        "You read for about 5 hours. Usually it’s about 3 and a half hours.")
    assert_eq(say("firstweek.s1", { read_s = 13080, days = 6, best_day = 20786 }, 2),
        "3 hours 38 minutes, on 6 days. Sunday was the longest.")
    assert_eq(say("first.s1", { sittings = 1 }), "Your first day here, in one sitting.")
    assert_eq(say("first.s1", { sittings = 2, books = 1, pages = 1, title = "A" }), "Your first day here: 1 page of “A”.")
    assert_eq(say("noun.owl", { percent = 70, from = 21 }, 1), "70% of your reading happens after 9 pm.")
    assert_eq(say("noun.owl", { percent = 70, from = 21 }, 1, { is_24h = true }),
        "70% of your reading happens after 21:00.")
    assert_eq(say("noun.band", { percent = 70, from = 18, to = 21 }, 1), "70% of your reading happens between 6 pm and 9 pm.")
    assert_eq(say("book.weeks", { weeks = 1 }), "That is about a week of your usual reading.")
    assert_eq(say("book.weeks", { weeks = 1.5 }, 2), "That is about 1 and a half weeks of your usual reading.")
    assert_eq(say("book.weeks", { weeks = 12 }, 2), "That is about 12 weeks of your usual reading.")
    assert_eq(phrases.text("book.weeks", {}), nil)
    -- One hour in ten, or all ten, would read badly.
    assert_eq(phrases.fits("noun.owl", 3, { percent = 97, tenths = 10, from = 21 }), false)
    assert_eq(phrases.text("book.s1", {}), nil)
    assert_eq(phrases.text("nonsense", {}), nil)
    assert_eq(phrases.text("book.left", { left_s = 0 / 0 }), nil)
end

tests["no wording claims more than the figures say"] = function()
    -- A type is kept for a month, whatever today's figure is. { what, wording, its number, values }
    each_case({
        { "nimble, but once", "adjective.nimble", 1, { minutes = 35, times = 1, sitting_s = 2100 } },
        { "loyal, but half", "adjective.loyal", 2, { percent = 55 } },
        { "nearly the whole book isn't 95%", "tell.share.s1", 1, { percent = 95, day = 20781, title = "A" } },
    }, function(row)
        assert_eq(phrases.fits(row[2], row[3], row[4]), false)
        if row[2]:match("^adjective") then assert_eq(type(phrases.text(row[2], row[4])), "string", "another one does") end
    end)
    each_case({ { "94% in one day", 94 }, { "A whole book in one day", 95 }, { "A whole book in one day", 100 } },
        function(row) assert_eq(phrases.text("tell.share.big", { percent = row[2] }), row[1]) end)
end

tests["titles"] = function()
    local function finished(title, env) return phrases.text("done.big", { title = title }, env) end
    assert_eq(finished("50% {n} of %1"), "You finished “50% {n} of %1”")
    assert_eq(finished(nil), "You finished this book")
    assert_eq(finished(""), "You finished this book")
    assert_eq(finished("Secret", { no_titles = true }), "You finished this book")
    assert_eq(phrases.text("book.where", { title = "Who?" }), "“Who?”, from here to the last page.")
    assert_eq(phrases.text("tell.companion.s1", { title = nil, day = 20781 }), "This book, since 24" .. N .. "November.")
    assert_eq(plain(phrases.text("book.s1", { title = "Who is there?", left_s = 3600 }, nil, 1)),
        "Who is there? About 1 hour to go.")
    assert_eq(phrases.text("tell.two.s1", { n = 2, title = "A", title2 = "B" }, { no_titles = true }),
        "This book and another book, both in the last 7 days.")
    assert_eq(phrases.text("tell.two.s1", { n = 2, title = "Who?", title2 = "It" }),
        "“Who?” and “It”, both in the last 7 days.")
    -- Not the open book.
    assert_eq(finished(false), "You finished a book without a title")
    assert_eq(phrases.text("tell.two.s1", { n = 2, title = false, title2 = false }),
        "A book without a title and another book, both in the last 7 days.")
    assert_eq(finished("Vol. 1.", { gettext = function(text) return text == "“{title}”" and "«{title}»" or text end }),
        "You finished «Vol. 1.»")
    assert_eq(finished("One\nTwo  "), "You finished “One Two”")
    local long = finished(("é"):rep(200))
    assert_eq(long, "You finished “" .. ("é"):rep(60) .. "…”")
end

tests["lengths"] = function()
    for s, want in pairs({ [0] = "1 minute", [60] = "1 minute", [119] = "2 minutes", [3570] = "1 hour",
        [6480] = "1 hour 48 minutes", [7260] = "2 hours 1 minute", [81600] = "22 hours 40 minutes" }) do
        assert_eq(plain(phrases.length(s)), want, s)
    end
    for s, want in pairs({ [0] = "5 minutes", [2400] = "40 minutes", [3449] = "55 minutes", [3450] = "1 hour",
        [4600] = "1 and a half hours", [6400] = "2 hours", [13080] = "3 and a half hours", [34500] = "9 and a half hours",
        [35500] = "10 hours", [37799] = "10 hours", [39000] = "11 hours", [72000] = "20 hours" }) do
        assert_eq(plain(phrases.rough(s)), want, s)
    end
    for s, want in pairs({ [40] = "40 s", [120] = "2 min", [136] = "2 min 16 s", [1440] = "24 min", [3600] = "1 h",
        [42240] = "11 h 44 min" }) do
        assert_eq(plain(phrases.short(s)), want, s)
    end
end

tests["dates and clock times"] = function()
    assert_eq({ phrases.civil(0) }, { 1970, 1, 1 })
    assert_eq({ phrases.civil(19782) }, { 2024, 2, 29 })
    -- LuaJIT's own calendar, over ten years.
    for day = 20000, 23650, 13 do
        local want = os.date("!*t", day * 86400)
        assert_eq({ phrases.civil(day) }, { want.year, want.month, want.day }, day)
        assert_eq(phrases.weekday(day), (want.wday + 5) % 7 + 1, day)
    end
    assert_eq(phrases.weekday_short(20793), "Sun")
    assert_eq(plain(phrases.date(20793, { today = 20800 })), "6 December")
    assert_eq(plain(phrases.date(20793, { today = 20900 })), "6 December 2026")
    for min, want in pairs({ [0] = "12:00 am", [5] = "12:05 am", [720] = "12:00 pm", [1300] = "9:40 pm" }) do
        assert_eq(plain(phrases.clock(min)), want)
    end
    assert_eq(phrases.clock(1300, { is_24h = true }), "21:40")
    assert_eq(plain(phrases.text("tell.words.big", { words = 1234567 })), "About 1,234,567 words so far")
    assert_eq(plain(phrases.text("tell.words.big", { words = 98000 })), "About 98,000 words so far")
    assert_eq(plain(phrases.text("tell.words.big", { words = 1234567 }, { gettext = function(text)
        return text == "{thousands},{rest}" and "{thousands}.{rest}" or text
    end })), "About 1.234.567 words so far")
end

tests["for translators: whole sentences, one number each, the right plural"] = function()
    -- A translator gets whole sentences and the right number.
    do
        local asked = {}
        local env = { gettext = function(text) asked[#asked + 1] = text return text end,
            ngettext = function(one, many, n)
                asked[#asked + 1] = { one, many, n }
                return "{pages}|{title}"
            end }
        assert_eq(phrases.text("best.s2", { pages = 3, title = "T", books = 1 }, env), "3|“T”")
        assert_eq(asked, { { "{pages} page of {title:of}.", "{pages} pages of {title:of}.", 3 }, "“{title}”" })
    end
    -- Templates: one number with a plural, and its singular where there is one.
    do
        -- Words that follow a number in these texts.
        local nouns = { "days", "pages", "sittings", "chapters", "books", "minutes", "times", "weeks", "passages", "lookups",
            "words", "hours" }
        each(function(key, i, item)
            local where = key .. " " .. i
            assert_eq((item.one ~= nil) == (item.count ~= nil), true, where)
            if item.count then assert_eq(item[1]:find("{" .. item.count, 1, true) ~= nil, true, where) end
            assert_eq((item.when ~= nil) == (item.test ~= nil) or item.when == "a usual sitting", true, where)
            for name, word in item[1]:gmatch("{(%w+)} (%a+)") do
                for _, noun in ipairs(nouns) do
                    if word == noun then assert_eq(item.count, name, where .. " needs a plural for " .. name) end
                end
            end
            -- A singular must not ask for a value that the plural doesn't have.
            for name in (item.one or ""):gmatch("{(%w+)") do
                assert_eq(item[1]:find("{" .. name, 1, true) ~= nil, true, where)
            end
        end)
    end
    -- For translators: the days, and a first form that also stands for 21.
    do
        -- What can't be 1 here must say its number: some languages have the same form for 21.
        local always_more = { "sofar.s1", "cap.chapters", "cap.band", "close.big", "close.s1", "tell.back.big", "tell.two.big",
            "tell.slept.big", "tell.stop.s1", "tell.again.s1", "tell.weekday.s1", "tell.begin.s1", "tell.chapters.big",
            "tell.finished.big", "tell.companion.big", "tell.marks.big", "tell.hours.big", "tell.pages.big",
            "tell.asmany.big", "tell.quickest.s1", "tell.longest.s1", "tell.sitpages.big", "open.back" }
        for _, key in ipairs(always_more) do
            for i, item in ipairs(ENTRY[key]) do
                if item.one then assert_eq(item.one:find("{" .. item.count, 1, true) ~= nil, true, key .. " " .. i) end
            end
        end
        each(function(key, i, item)
            for _, text in ipairs({ item[1], item.one }) do
                for word in text:lower():gmatch("(%a+) {[%w_]+:weekday}") do
                    assert_eq(word == "on" or word == "since" or word == "from", false, key .. " " .. i)
                end
            end
            if item.one and not item.one:find("{" .. item.count, 1, true) then
                assert_eq(item.note:find("21", 1, true) ~= nil, true, key .. " " .. i)
            end
        end)
        local asked
        phrases.text("book.weeks", { weeks = 3.5 }, { gettext = function(text) return text end,
            ngettext = function(_, many, n) asked = n return many end }, 2)
        assert_eq(asked, 3)
    end
end

tests["choosing"] = function()
    -- Choosing: a wording that says more goes first, and all get their turn.
    do
        assert_eq((phrases.choose("form.full", { best_day = 20793, days = 3 }, 7, {})), 3)
        -- Used today, but its value is gone: another one.
        assert_eq((phrases.choose("form.full", {}, 7, { ["form.full"] = { 7, 3 } })) ~= 3, true)
        local seen, said = {}, {}
        for today = 1, 30 do
            local variant
            variant, said = phrases.choose("form.S", { sitting_s = 300, usual_sitting_s = 540 }, today, said)
            seen[variant] = true
        end
        assert_eq(seen, { true, true, true })
        -- Rubbish from a damaged state is no reason to fail.
        assert_eq(type((phrases.choose("form.full", {}, 7, { ["form.full"] = 5 }))), "number")
        assert_eq(type((phrases.choose("form.full", {}, 7, "x"))), "number")
    end
    -- Choosing: all day the same, never two days running, and it only depends on what it is given.
    do
        each(function(key, _, _, entry)
            local values = values_for(key, 1)
            local fitting = 0
            for i = 1, #entry do fitting = fitting + (phrases.fits(key, i, values) and 1 or 0) end
            local said, before = {}, nil
            for today = 20800, 20812 do
                local copy = said[key] and { [key] = { said[key][1], said[key][2] } } or {}
                local variant, after = phrases.choose(key, values, today, said)
                assert_eq(phrases.fits(key, variant, values), true, key)
                assert_eq(said, copy, "changed what it was given")
                assert_eq({ phrases.choose(key, values, today, said) }, { variant, after }, key)
                assert_eq((phrases.choose(key, values, today, after)), variant, key)
                if fitting > 1 then assert_eq(variant ~= before, true, key .. " twice running") end
                before, said = variant, after
            end
        end)
    end
end

tests["the table in the contract is this module's"] = function()
    local file = assert(io.open(TEST_ROOT .. "/docs/contracts-profile.md", "rb"))
    local text = file:read("*a"):gsub("\r", "")
    file:close()
    local want = require("tools.phrase_table")()
    assert_eq(text:find(want, 1, true) ~= nil, true, "run: luajit tools/phrase_table.lua --write")
    for _, entry in ipairs(phrases.list) do
        local tell = entry.key:match("^tell%.(%w+)%.big$")
        if tell then
            assert_eq(text:find("\n| `" .. tell .. "` | [123] |") ~= nil, true, tell .. " has no rule")
            assert_eq(ENTRY["tell." .. tell .. ".s1"] ~= nil, true, tell .. " has no proof")
        end
    end
end

-- The fixtures ----------------------------------------------------------------------

tests["fixtures: the sums add up, the screens are named"] = function()
    -- Fixtures: the sums add up.
    do
        for _, name in ipairs(NAMES) do
            local snap = dofile(FIXTURES .. name .. ".lua").snap
            local sums = { read_s = 0, pages = 0, units = 0, sittings = 0, reading_days = 0 }
            for day, entry in pairs(snap.days) do
                assert_eq(day >= snap.first_day and day <= snap.today, true, name)
                local bands = entry.band_s
                assert_eq(bands.m + bands.d + bands.e + bands.n, entry.read_s, name)
                assert_eq(entry.reading, entry.read_s >= 120, name)
                for _, field in ipairs({ "read_s", "pages", "units", "sittings" }) do sums[field] = sums[field] + entry[field] end
                sums.reading_days = sums.reading_days + (entry.reading and 1 or 0)
            end
            for field, sum in pairs(sums) do assert_eq(snap.totals[field], sum, name .. " " .. field) end
            for _, list in ipairs({ snap.sittings, snap.books, snap.months }) do
                local read_s = 0
                for _, item in pairs(list) do read_s = read_s + item.read_s end
                assert_eq(read_s, snap.totals.read_s, name)
            end
            local before = 0
            for _, sitting in ipairs(snap.sittings) do
                assert_eq(sitting.start_ts > before and sitting.end_ts >= sitting.start_ts + sitting.read_s, true, name)
                before = sitting.start_ts
            end
            assert_eq(snap.day_no, snap.first_day and snap.today - snap.first_day + 1 or 0, name)
        end
    end
    -- Fixtures: the screens are named, there are at most 7, and the last page is last.
    do
        for _, name in ipairs(NAMES) do
            local fixture = dofile(FIXTURES .. name .. ".lua")
            local list = fixture.screens
            assert_eq(#list >= 2 and #list <= 7, true, name)
            assert_eq(list[#list][1], "last", name)
            for _, screen in ipairs(list) do
                for i = 2, #screen do assert_eq(ENTRY[screen[i]] ~= nil, true, name .. ": " .. screen[i]) end
            end
            for _, tell in ipairs(fixture.parts.tells) do
                for _, key in ipairs({ "tell." .. tell.key .. ".big", "tell." .. tell.key .. ".s1" }) do
                    assert_eq(type(phrases.text(key, tell.values)), "string", key)
                end
            end
        end
    end
end

return tests
