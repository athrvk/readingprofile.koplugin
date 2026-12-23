-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Every sentence of the profile page, the opening line and the settings, by key.
Pure: no KOReader imports, no clock. The rules: docs/contracts-profile.md.

    phrases.text(key, values, env, variant) -> text | nil
    phrases.fits(key, variant, values) -> boolean
    phrases.choose(key, values, today, said) -> variant | nil, said
    phrases.length(s, env)   "1 hour 48 minutes"
    phrases.rough(s, env)    "3 and a half hours", to stand after "about"
    phrases.short(s, env)    "11 h 44 min"
    phrases.date(day, env)   "6 December"       day: a calendar day number
    phrases.clock(min, env)  "9:40 pm", "21:40" min: minutes after midnight
    phrases.civil(day) -> year, month, day of the month    phrases.weekday(day) -> 1 to 7, 1 is Monday
    phrases.weekday_short(day, env)   "Mon"
    phrases.list             the entries, in order

    env = { gettext, ngettext, is_24h, today, no_titles }, all optional
        today: calendar day, for leaving out the year; no_titles: for pictures

For translators. {name} is filled in, {name:kind} says as what:
    length, rough, short, date, clock, hour, lang   as they look
    weekday                "Monday"
    on_weekday, start_weekday   "on Monday", "On Monday" at the start of a sentence
    known                  the title of a well-known book, see phrases.known
    title, start, other    a book's title in quotation marks, `start` without them
                           if it is a sentence of its own: "{title:start}."
                           Without a title: "this book" for the open one,
                           "a book without a title" if the value is false,
                           and "another book" for `other`
    number                 with separators: 48,000
    half                   in halves: 1 and a half, 4
Every sentence is whole, and has at most one number that needs a plural form.
]]

local constants = require("readingprofile_constants")

local phrases = { list = {} }

local by_key = {}

--[[
An entry: { key, day = first day it can appear, { text, ... }, ... }. A variant:
    { text, one = singular, count = name of the number, when = "in words",
      test = function(values), note = for translators, day = if later,
      fixed = values that are the same for everyone }
Those without a `when` are general. Values that a text
names must be there, or it doesn't fit; that needs no test of its own.
]]
local KEEP_NUMBER = "Some languages use the first form for 21, 31 and so on, too: keep the number there, as in the second."

local function add(key, day, ...)
    local entry = { key = key, day = day, ... }
    for _, item in ipairs(entry) do
        if item.one and not item.one:find("{" .. item.count, 1, true) then
            item.note = item.note and item.note .. " " .. KEEP_NUMBER or KEEP_NUMBER
        end
    end
    phrases.list[#phrases.list + 1] = entry
    by_key[key] = entry
end

-- Shared conditions ---------------------------------------------------------------

local function has_chapters(v) return v.done ~= nil and v.done >= 1 and v.todo ~= nil and v.todo >= 1 end
local function in_last_chapter(v) return v.todo == 1 end
local function under_way(v) return v.percent ~= nil and v.percent >= 1 and v.percent <= 99 end
local function one_book(v) return v.books == 1 end
local function two_days(v) return v.days ~= nil and v.days >= 2 and v.best_day ~= nil end
local function is_early(v) return v.so_far == true end
local function is_later(v) return not v.so_far end
local function over_a_week(v) return v.weeks ~= nil and v.weeks >= 1.5 end
local function has_gap(v) return v.gap ~= nil end
local function no_gap(v) return v.gap == nil end
local function has_tenths(v) return v.tenths ~= nil and v.tenths >= 2 and v.tenths <= 9 end

-- The week ------------------------------------------------------------------------

add("label.week", 0, { "Your week" })
add("label.today", 0, { "Today" })
add("cap.sitting", 0, { "Each mark is a sitting." })
add("cap.today", 0, { "Each mark is a sitting. Today is counted once it is over." })

add("day0.big", 0, { "It starts with a page" })
add("day0.s1", 0,
    { "Read as you always do. Your first sitting will be here when you come back." },
    { "Recording is off. Switch it on, and your first sitting will be here.", when = "recording is off",
        test = function(v) return v.is_off end })

add("first.big", 1, { "{read_s:length}" })
add("first.s1", 1,
    { "Your first day here, in {sittings} sittings.", one = "Your first day here, in one sitting.", count = "sittings" },
    { "Your first day here: {pages} pages of {title}.", one = "Your first day here: {pages} page of {title}.",
        count = "pages", when = "one book, 1 page or more",
        test = function(v) return one_book(v) and v.pages >= 1 end })
add("first.s2", 1, { "This page fills up as you read." })

add("sofar.big", 2, { "{read_s:length}" })
add("sofar.s1", 2,
    { "So far, over your first {day_no} days.", one = "So far, over your first {day_no} day.", count = "day_no" },
    { "With {title} so far, over your first {day_no} days.", one = "With {title} so far, over your first {day_no} day.",
        count = "day_no", when = "one book", test = one_book },
    { "So far. {best_day:weekday} had the most, {best_s:length}.", when = "read on 2 days", test = two_days },
    { "So far, in {books} books.", one = "So far, in {books} book.", count = "books", when = "2 books or more",
        test = function(v) return v.books ~= nil and v.books >= 2 end })

add("firstweek.big", 8, { "Your first week" })
add("firstweek.s1", 8,
    { "{read_s:length}, on {days} days.", one = "{read_s:length}, on one day.", count = "days" },
    { "{read_s:length}, on {days} days. {best_day:weekday} was the longest.",
        one = "{read_s:length}, on {days} day. {best_day:weekday} was the longest.", count = "days", when = "read on 2 days",
        test = two_days },
    { "{read_s:length} with {title}, on {days} days.", one = "{read_s:length} with {title}, on one day.",
        count = "days", when = "one book", test = one_book })

add("form.big", 15, { "{score}" })
add("form.much", 15,
    { "A much fuller week than usual. 50 is your normal." },
    { "Well above your usual week, which is 50." },
    { "A much fuller week than usual, fullest {best_day:on_weekday}. 50 is your normal.", when = "read on 2 days",
        test = two_days })
add("form.full", 15,
    { "A fuller week than usual. 50 is your normal." },
    { "Fuller than your usual week, which is 50." },
    { "A fuller week than usual, fullest {best_day:on_weekday}. 50 is your normal.", when = "read on 2 days",
        test = two_days })
add("form.normal", 15,
    { "A normal week for you. 50 is your normal." },
    { "Close to your usual week, which is 50." },
    { "A week much like your others. 50 is your normal." },
    { "A normal week for you, fullest {best_day:on_weekday}. 50 is your normal.", when = "read on 2 days",
        test = two_days })
add("form.light", 15,
    { "A lighter week than usual. 50 is your normal." },
    { "Lighter than your usual week, which is 50." },
    { "A lighter week than usual, fullest {best_day:on_weekday}. 50 is your normal.", when = "read on 2 days",
        test = two_days })

add("form.young", 15,
    { "This number is still getting to know you.", note = "The number is the big one on the screen, from 0 to 100." },
    { "It settles over the next few weeks." },
    { "It has only a few weeks to compare with so far." })
-- The reason: the part of the number that says most.
-- Not "about 1 hour, usually about 1 hour".
local function looks_other(v) return phrases.rough(v.this_s) ~= phrases.rough(v.usual_s) end
local OTHER = "the two look different"
add("form.T", 22,
    { "You read for about {this_s:rough}. Usually it’s about {usual_s:rough}.", when = OTHER, test = looks_other },
    { "About {this_s:rough} of reading, against about {usual_s:rough} in a usual week.", when = OTHER,
        test = looks_other },
    { "About {this_s:rough} over {days} days. A usual week has about {usual_s:rough}.",
        one = "About {this_s:rough} on one day. A usual week has about {usual_s:rough}.", count = "days",
        when = OTHER .. ", read on 1 day",
        test = function(v) return looks_other(v) and v.days ~= nil and v.days >= 1 end },
    { "About {this_s:rough} with {title}. Usually you read for about {usual_s:rough}.",
        when = OTHER .. ", one book", test = function(v) return looks_other(v) and one_book(v) end })
add("form.D", 22,
    { "You read on {days} of the last 7 days. Usually it’s {usual_days}." },
    { "{days} of the last 7 days had reading in them. Your usual is {usual_days}." },
    { "You read on {days} days. In a usual week it’s {usual_days}.",
        one = "You read on one day. In a usual week it’s {usual_days}.", count = "days",
        note = "The second number counts days, too." })
add("form.S", 22,
    { "A typical sitting this week lasted {sitting_s:length}. Usually it’s {usual_sitting_s:length}." },
    { "Half of your sittings lasted {sitting_s:length} or more. Usually it’s {usual_sitting_s:length}." },
    { "Sittings of about {sitting_s:length} this week, against {usual_sitting_s:length} in a usual one." })
add("form.none", 22,
    { "You read for about {this_s:rough}." },
    { "About {this_s:rough} of reading, on {days} days.", one = "About {this_s:rough} of reading, on one day.",
        count = "days" })

add("quiet.big", 15, { "A quiet week" })
add("quiet.s1", 15,
    { "No sitting in the 7 days before today.", when = "none, all 7 recorded",
        test = function(v) return v.days == 0 and not v.has_gap end },
    { "You read for {read_s:length}, on {days} days.", one = "You read for {read_s:length}, on one day.",
        count = "days", when = "read on 1 day", test = function(v) return v.days >= 1 end },
    { "{read_s:length} in the 7 days before today.", when = "read on 1 day", test = function(v) return v.days >= 1 end },
    { "Not every day of this week was recorded.", when = "none, some not recorded",
        test = function(v) return v.days == 0 and v.has_gap end })
add("quiet.s2", 15,
    { "Your book is where you left it." },
    { "{title:start} is where you left it.", when = "a title", test = function(v) return v.title and true end },
    { "You last read {title} on {last_day:date}." })

add("seven.big", 9, { "{read_s:length}" })
add("seven.s1", 9,
    { "In the last 7 days, on {days} days.", one = "In the last 7 days, all on one day.", count = "days" },
    { "In the last 7 days. {best_day:weekday} had the most.", when = "read on 2 days", test = two_days },
    { "With {title}, in the last 7 days.", when = "one book", test = one_book })

-- This book -------------------------------------------------------------------------

add("cap.chapter", 1, { "Each mark is a chapter." })
add("cap.chapters", 1, { "Each mark is up to {n} chapters.", one = "Each mark is up to {n} chapter.", count = "n" })
add("cap.part", 1, { "Each mark is a part of the book.", note = "Part: the largest division, such as Part One." })
add("cap.twentieth", 1, { "Each mark is a twentieth of the book." })

add("book.big", 8,
    { "Done around {day:date}", when = "later than tomorrow", test = function(v) return not v.soon end },
    { "Done in a day or two", when = "today or tomorrow", test = function(v) return v.soon end })
add("book.left", 2, { "About {left_s:rough} left" })
add("book.s1", 8,
    { "{title:start}. About {left_s:rough} to go." },
    { "{title:start}. {done} chapters behind you, {todo} to go: about {left_s:rough}.",
        one = "{title:start}. {done} chapter behind you, {todo} to go: about {left_s:rough}.", count = "done",
        when = "1 chapter behind", test = has_chapters, note = "{todo} counts chapters, too." },
    { "{title:start}. You are in the last chapter, with about {left_s:rough} to go.", when = "in the last chapter",
        test = in_last_chapter },
    { "{title:start}. {percent}% is behind you, about {left_s:rough} to go.", when = "1 to 99%", test = under_way },
    { "{title:start}. About {left_s:rough} to go, or {sittings} of your usual sittings.",
        one = "{title:start}. About {left_s:rough} to go, or {sittings} of your usual sittings.", count = "sittings",
        when = "2 to 40 sittings",
        test = function(v) return v.sittings ~= nil and v.sittings >= 2 and v.sittings <= 40 end })
-- Under "About 20 hours left", which has the time already.
add("book.where", 2,
    { "{title:start}, from here to the last page." },
    { "{title:start}. {done} chapters behind you, {todo} to go.",
        one = "{title:start}. {done} chapter behind you, {todo} to go.", count = "done", when = "1 chapter behind",
        test = has_chapters, note = "{todo} counts chapters, too." },
    { "{title:start}. You are in the last chapter.", when = "in the last chapter", test = in_last_chapter },
    { "{title:start}. {percent}% is behind you.", when = "1 to 99%", test = under_way })
add("book.guess", 8, { "A first guess, from your first days here." })
add("book.wait", 2, { "The finish date comes after a week, once you have read on 3 days." })
-- In place of a date that is too far off to be right.
add("book.weeks", 36,
    { "That is about a week of your usual reading.", when = "under 1.5 weeks",
        test = function(v) return v.weeks < 1.5 end },
    { "That is about {weeks:half} weeks of your usual reading.",
        one = "That is about {weeks:half} weeks of your usual reading.", count = "weeks", when = "from 1.5 weeks",
        test = over_a_week, note = "The first form is for 1 and a half." },
    { "{weeks:half} more weeks like your usual ones would finish it.",
        one = "{weeks:half} more weeks like your usual ones would finish it.", count = "weeks",
        when = "from 1.5 weeks", test = over_a_week, note = "The first form is for 1 and a half." })

add("done.big", 1, { "You finished {title}" })
add("done.s1", 1,
    { "{read_s:length}, on {days} days.", one = "{read_s:length}, all on one day.", count = "days",
        when = "seen from the start", test = function(v) return v.whole end },
    { "{read_s:length}, from {first_day:date} to {last_day:date}.", when = "seen from the start, over 2 days",
        test = function(v) return v.whole and v.last_day > v.first_day end },
    { "{read_s:length} and {pages} pages.", one = "{read_s:length} and {pages} page.", count = "pages",
        when = "seen from the start, 1 page or more", test = function(v) return v.whole and v.pages >= 1 end },
    { "{read_s:length} here since {first_day:date}, on {days} days.",
        one = "{read_s:length} here since {first_day:date}, on {days} day.", count = "days",
        when = "not seen from the start, read on 2 days", test = function(v) return not v.whole and v.days >= 2 end },
    { "{read_s:length} here on {first_day:date}.", when = "not seen from the start, read on 1 day",
        test = function(v) return not v.whole and v.days < 2 end })

-- The type --------------------------------------------------------------------------

add("type.steady_weekend", 29, { "The Steady Weekend Wanderer" })
add("type.steady_bird", 29, { "The Steady Early Bird" })
add("type.steady_tea", 29, { "The Steady Teatime Reader" })
add("type.steady_evening", 29, { "The Steady Evening Reader" })
add("type.steady_owl", 29, { "The Steady Night Owl" })
add("type.steady_reader", 29, { "The Steady Reader" })
add("type.patient_weekend", 29, { "The Patient Weekend Wanderer" })
add("type.patient_bird", 29, { "The Patient Early Bird" })
add("type.patient_tea", 29, { "The Patient Teatime Reader" })
add("type.patient_evening", 29, { "The Patient Evening Reader" })
add("type.patient_owl", 29, { "The Patient Night Owl" })
add("type.patient_reader", 29, { "The Patient Reader" })
add("type.nimble_weekend", 29, { "The Nimble Weekend Wanderer" })
add("type.nimble_bird", 29, { "The Nimble Early Bird" })
add("type.nimble_tea", 29, { "The Nimble Teatime Reader" })
add("type.nimble_evening", 29, { "The Nimble Evening Reader" })
add("type.nimble_owl", 29, { "The Nimble Night Owl" })
add("type.nimble_reader", 29, { "The Nimble Reader" })
add("type.hungry_weekend", 29, { "The Hungry Weekend Wanderer" })
add("type.hungry_bird", 29, { "The Hungry Early Bird" })
add("type.hungry_tea", 29, { "The Hungry Teatime Reader" })
add("type.hungry_evening", 29, { "The Hungry Evening Reader" })
add("type.hungry_owl", 29, { "The Hungry Night Owl" })
add("type.hungry_reader", 29, { "The Hungry Reader" })
add("type.loyal_weekend", 29, { "The Loyal Weekend Wanderer" })
add("type.loyal_bird", 29, { "The Loyal Early Bird" })
add("type.loyal_tea", 29, { "The Loyal Teatime Reader" })
add("type.loyal_evening", 29, { "The Loyal Evening Reader" })
add("type.loyal_owl", 29, { "The Loyal Night Owl" })
add("type.loyal_reader", 29, { "The Loyal Reader" })
add("type.curious_weekend", 29, { "The Curious Weekend Wanderer" })
add("type.curious_bird", 29, { "The Curious Early Bird" })
add("type.curious_tea", 29, { "The Curious Teatime Reader" })
add("type.curious_evening", 29, { "The Curious Evening Reader" })
add("type.curious_owl", 29, { "The Curious Night Owl" })
add("type.curious_reader", 29, { "The Curious Reader" })
add("type.weekend", 29, { "The Weekend Wanderer" })
add("type.bird", 29, { "The Early Bird" })
add("type.tea", 29, { "The Teatime Reader" })
add("type.evening", 29, { "The Evening Reader" })
add("type.owl", 29, { "The Night Owl" })
add("type.reader", 29, { "The Reader" })

add("band.m", 29, { "Morning" })
add("band.d", 29, { "Midday" })
add("band.e", 29, { "Evening" })
add("band.n", 29, { "Night" })
add("cap.band", 29, { "Where your reading time fell in the last {days} days.",
    one = "Where your reading time fell in the last {days} day.", count = "days" })

add("noun.owl", 29,
    { "{percent}% of your reading happens after {from:hour}." },
    { "After {from:hour}: that is when {percent}% of your reading happens." },
    { "Of every 10 hours you read, about {tenths} come after {from:hour}.", when = "2 to 9 tenths",
        test = has_tenths, note = "{tenths} counts hours." })
-- Early Bird, Teatime Reader and Evening Reader.
add("noun.band", 29,
    { "{percent}% of your reading happens between {from:hour} and {to:hour}." },
    { "Between {from:hour} and {to:hour}: that is when {percent}% of your reading happens." },
    { "Of every 10 hours you read, about {tenths} fall between {from:hour} and {to:hour}.", when = "2 to 9 tenths",
        test = has_tenths, note = "{tenths} counts hours." })
add("noun.sat_sun", 29,
    { "{percent}% of your reading happens on Saturdays and Sundays." },
    { "Saturdays and Sundays hold {percent}% of your reading." },
    { "Of every 10 hours you read, about {tenths} fall on a Saturday or Sunday.", when = "2 to 9 tenths",
        test = has_tenths, note = "{tenths} counts hours." })
add("noun.fri_sat", 29,
    { "{percent}% of your reading happens on Fridays and Saturdays." },
    { "Fridays and Saturdays hold {percent}% of your reading." },
    { "Of every 10 hours you read, about {tenths} fall on a Friday or Saturday.", when = "2 to 9 tenths",
        test = has_tenths, note = "{tenths} counts hours." })
add("noun.reader", 29,
    { "{percent}% of your reading happens between {from:hour} and {to:hour}, more than at any other time." },
    { "The largest part of your reading, {percent}%, falls between {from:hour} and {to:hour}." },
    { "Your reading is spread over the day. The most, {percent}%, falls between {from:hour} and {to:hour}.",
        when = "under 50%", test = function(v) return v.percent < 50 end })

add("adjective.steady", 29,
    { "You read on {days} of {recorded} days.", one = "You read on {days} of {recorded} day.", count = "recorded" },
    { "{days} of the last {recorded} days had reading in them.", one = "{days} of the last {recorded} day had reading in them.",
        count = "recorded", when = "recorded without a gap", test = function(v) return v.no_gap end },
    { "On average you read on about {per_week} days a week.", one = "On average you read on about one day a week.",
        count = "per_week" })
add("adjective.patient", 29,
    { "Your usual sitting lasts {sitting_s:length}." },
    { "Half of your sittings last {sitting_s:length} or longer." },
    { "Once you sit down to read, it is usually for {sitting_s:length}." })
add("adjective.nimble", 29,
    { "Your sittings are short: usually {sitting_s:length}.", when = "20 minutes or less",
        test = function(v) return v.minutes ~= nil and v.minutes <= 20 end },
    { "Half of your sittings last {sitting_s:length} or less." },
    { "On a day with reading, you sit down to it about {times} times.",
        one = "On a day with reading, you sit down to it about {times} time.", count = "times", when = "3 times or more",
        test = function(v) return v.times ~= nil and v.times >= 3 end },
    { "On a day with reading, you sit down to it about twice.", when = "2 times",
        test = function(v) return v.times == 2 end },
    { "About {times} sittings on a day with reading, usually of {sitting_s:length}.",
        one = "About {times} sitting on a day with reading, usually of {sitting_s:length}.", count = "times",
        when = "2 times or more", test = function(v) return v.times ~= nil and v.times >= 2 end })
add("adjective.hungry", 29,
    { "Half of the books you read from start to finish took you {days} days or less.",
        one = "Half of the books you read from start to finish took you {days} day or less.", count = "days" },
    { "From the first page to the last, your usual book takes {days} days.",
        one = "From the first page to the last, your usual book takes one day.", count = "days" },
    { "Your finished books usually took {days} days, counting the day you began and the day you finished.",
        one = "Your finished books usually took {days} day, counting the day you began and the day you finished.",
        count = "days", when = "2 days or more", test = function(v) return v.days ~= nil and v.days >= 2 end })
add("adjective.loyal", 29,
    { "{percent}% of your sittings went on with the same book as the one before." },
    { "You rarely switch: {percent}% of the time you pick up the book you read last.",
        when = "80% or more", test = function(v) return v.percent ~= nil and v.percent >= 80 end },
    { "When you sit down again, it is the same book {percent}% of the time." })
add("adjective.curious", 29,
    { "In a week with reading, you read about {books} different books.",
        one = "In a week with reading, you read about one book.", count = "books" },
    { "About {books} books share a week of your reading.", one = "About {books} book share a week of your reading.",
        count = "books", when = "2 books or more", test = function(v) return v.books ~= nil and v.books >= 2 end },
    { "Week by week, you have about {books} books on the go.", one = "Week by week, you have about one book on the go.",
        count = "books" })

-- The best moment --------------------------------------------------------------------

add("best.big", 8, { "{read_s:length}" })
add("best.s1", 8,
    { "Your longest sitting so far: {day:weekday}, {day:date}.", when = "to day 90", test = is_early },
    { "Your longest sitting so far, on {day:date}. A usual one lasts {usual_s:length}.",
        when = "to day 90, twice the usual or more",
        test = function(v) return is_early(v) and v.usual_s ~= nil and v.read_s >= 2 * v.usual_s end },
    { "No sitting so far has been longer than this one: {day:weekday}, {day:date}.", when = "to day 90",
        test = is_early },
    { "Your longest sitting in the last 90 days: {day:weekday}, {day:date}.", when = "after day 90", day = 91,
        test = is_later },
    { "Your longest sitting in 90 days, on {day:date}. A usual one lasts {usual_s:length}.",
        when = "after day 90, twice the usual or more", day = 91,
        test = function(v) return is_later(v) and v.usual_s ~= nil and v.read_s >= 2 * v.usual_s end },
    { "No sitting in the last 90 days has been longer than this one: {day:weekday}, {day:date}.",
        when = "after day 90", day = 91, test = is_later })
add("best.s2", 8,
    { "{pages} pages of {title}.", one = "{pages} page of {title}.", count = "pages", when = "one book", test = one_book },
    { "{pages} pages, in more than one book.", one = "{pages} page, in more than one book.", count = "pages", when = "2 books or more",
        test = function(v) return v.books ~= nil and v.books >= 2 end })

-- How close the chapter times came -----------------------------------------------------

add("close.big", 2, { "Within {minutes} minutes", one = "Within {minutes} minute", count = "minutes" })
add("close.s1", 2,
    { "For {k} of the last {n} chapters that could be checked, the first estimate was that close.",
        one = "For {k} of the last {n} chapter that could be checked, the first estimate was that close.",
        count = "n",
        note = "A chapter can be checked if it was read to its end in the same sitting." },
    { "That close, {k} times out of the last {n}: the first estimate for a chapter, against when you reached its end.",
        one = "That close, {k} time out of the last {n}: the first estimate for a chapter, against when you reached its end.",
        count = "k", note = "{n} counts chapters." },
    { "Of the last {n} chapters that could be checked, {k} ended that close to the time first given.",
        one = "Of the last {n} chapter that could be checked, {k} ended that close to the time first given.",
        count = "n" })

-- Tellings -----------------------------------------------------------------------------

add("tell.half.big", 2, { "Past the middle" })
add("tell.half.s1", 2,
    { "You passed the middle of {title} {day:on_weekday}." },
    { "{title:start}: {day:on_weekday} you left the first half behind." })
add("tell.tenth.big", 2, { "The last tenth" })
add("tell.tenth.s1", 2,
    { "You reached it in {title} {day:on_weekday}." })
add("tell.firstbook.big", 2, { "The first book finished here" })
add("tell.firstbook.s1", 2, { "{title:start}, {day:on_weekday}, {day:date}." })
add("tell.back.big", 9, { "Back after {days} days", one = "Back after {days} day", count = "days" })
add("tell.back.s1", 9,
    { "Before that, you last read {day:on_weekday}, {day:date}." })
add("tell.month.big", 29, { "A month ago today" })
add("tell.month.s1", 29,
    { "You read for {read_s:length} that day." },
    { "You were reading {title}, for {read_s:length}.", when = "one book", test = one_book })
add("tell.year.big", 366, { "A year ago today" })
add("tell.year.s1", 366, { "You read for {read_s:length} that day." })
-- A page or two at the end is often left out, by the reader or by the book.
local function whole_book(v) return v.percent >= 95 end
local function part_of_book(v) return v.percent < 95 end
add("tell.share.big", 2,
    { "{percent}% in one day", when = "under 95%", test = part_of_book },
    { "A whole book in one day", when = "95% or more", test = whole_book })
add("tell.share.s1", 2,
    { "That much of {title}, {day:on_weekday}, {day:date}.", when = "under 95%", test = part_of_book },
    { "{day:start_weekday}, {day:date}, with {title}." },
    { "{title:start}, read {day:on_weekday}, {day:date}.", when = "95% or more", test = whole_book })
add("tell.longday.big", 15, { "{read_s:length} in one day" })
add("tell.longday.s1", 15,
    { "Your longest day so far: {day:weekday}, {day:date}.", when = "to day 90", test = is_early },
    { "Your longest day in the last 90: {day:weekday}, {day:date}.", when = "after day 90", day = 91,
        test = is_later })
local function are_two(v) return v.n == 2 end
local function are_more(v) return v.n ~= nil and v.n >= 3 end
add("tell.two.big", 2,
    { "Two books at once", when = "2 books, in turn", test = function(v) return are_two(v) and v.at_once end },
    { "{n} books at once", one = "{n} book at once", count = "n", when = "3 books or more, in turn",
        test = function(v) return are_more(v) and v.at_once end },
    { "Two books this week", when = "2 books, one after the other",
        test = function(v) return are_two(v) and not v.at_once end },
    { "{n} books this week", one = "{n} book this week", count = "n", when = "3 books or more, not in turn",
        test = function(v) return are_more(v) and not v.at_once end })
add("tell.two.s1", 2,
    { "{title:start} and {title2:other}, both in the last 7 days.", when = "2 books",
        test = function(v) return v.n == 2 end },
    { "All of them read in the last 7 days, the latest {title}.", when = "3 books or more",
        test = function(v) return v.n >= 3 end })
add("tell.slept.big", 8, { "The screen slept {n} times mid-page", one = "The screen slept {n} time mid-page", count = "n" })
add("tell.slept.s1", 8,
    { "In the last 7 days. Each time you woke it within half a minute." })
add("tell.stop.big", 8, { "Chapter by chapter" })
add("tell.stop.s1", 8,
    { "In books with chapters, {k} of your last {n} sittings ended at the end of one.",
        one = "In books with chapters, {k} of your last {n} sitting ended at the end of one.", count = "n" })
add("tell.again.big", 8, { "One page in {one_in}, read again" })
add("tell.again.s1", 8,
    { "{k} of the last {n} pages you read were ones you had read before.",
        one = "{k} of the last {n} page you read were ones you had read before.", count = "n" })
add("tell.weekday.big", 29, { "{day:weekday} comes first" })
add("tell.weekday.s1", 29,
    { "{percent}% of your reading in the last {weeks} weeks fell on that day.",
        one = "{percent}% of your reading in the last {weeks} week fell on that day.", count = "weeks" })
add("tell.begin.big", 5, { "Often at much the same time" })
add("tell.begin.s1", 5,
    { "{k} of your last {n} sittings began between {from:hour} and {to:hour}.",
        one = "{k} of your last {n} sitting began between {from:hour} and {to:hour}.", count = "n" },
    { "Between {from:hour} and {to:hour}: that is when {k} of your last {n} sittings began.",
        one = "Between {from:hour} and {to:hour}: that is when {k} of your last {n} sitting began.", count = "n" })
add("tell.weekend.big", 29,
    { "More on Saturday and Sunday", when = "those have more", test = function(v) return v.is_weekend end },
    { "More from Monday to Friday", when = "those have more", test = function(v) return not v.is_weekend end })
add("tell.weekend.s1", 29,
    { "About {more_s:rough} a day then, against about {less_s:rough} on the other days." })
add("tell.pace.big", 3, { "Two languages, two paces" })
add("tell.pace.s1", 3,
    { "About {wpm} words a minute in {lang:lang}, about {wpm2} in {lang2:lang}.",
        one = "About {wpm} word a minute in {lang:lang}, about {wpm2} in {lang2:lang}.", count = "wpm" })
add("tell.words.big", 2, { "About {words:number} words so far", one = "About {words:number} word so far", count = "words" })
add("tell.words.s1", 2,
    { "That is how many words were on the pages you have read here since {day:date}." },
    { "Counted on the pages you have read here, from {day:date} on." })
add("tell.lookups.big", 5,
    { "More looked up than usual", when = "half as many again", test = function(v) return v.here > v.usual end },
    { "Less looked up than usual", when = "two thirds or fewer", test = function(v) return v.here < v.usual end })
add("tell.lookups.s1", 5,
    { "{title:start}: about {here} lookups for every 10,000 words. In your other books, about {usual}.",
        one = "{title:start}: about {here} lookup for every 10,000 words. In your other books, about {usual}.",
        count = "here" })
add("tell.chapters.big", 8, { "{n} chapters in 7 days", one = "{n} chapter in 7 days", count = "n" })
add("tell.chapters.s1", 8,
    { "That is how many times you turned the last page of a chapter." },
    { "Each counted when you turned its last page." })
add("tell.long.big", 15, { "Most long sittings begin at much the same time" })
add("tell.long.s1", 15,
    { "{k} of your 10 longest in the last 90 days began between {from:hour} and {to:hour}.",
        note = "The 10 longest sittings." })
add("tell.finished.big", 2, { "{n} books finished", one = "{n} book finished", count = "n" })
add("tell.finished.s1", 2, { "Since {day:date}. The last one was {title}." })
add("tell.companion.big", 22,
    { "With you for {days} days", one = "With you for {days} day", count = "days", when = "no long gap",
        test = no_gap },
    { "A long companion", when = "it lay for 2 weeks or more", day = 46, test = has_gap })
add("tell.companion.s1", 22,
    { "{title:start}, since {day:date}.", when = "no long gap", test = no_gap },
    { "You began {title} on {day:date}.", when = "no long gap", test = no_gap },
    { "{title:start}, since {day:date}. It lay for {gap} days, and you came back to it.",
        one = "{title:start}, since {day:date}. It lay for {gap} day, and you came back to it.", count = "gap",
        when = "it lay for 2 weeks or more", day = 46, test = has_gap },
    { "You began {title} on {day:date}, put it down for {gap} days, and picked it up again.",
        one = "You began {title} on {day:date}, put it down for {gap} day, and picked it up again.", count = "gap",
        when = "it lay for 2 weeks or more", day = 46, test = has_gap })
add("tell.marks.big", 2, { "{n} passages marked", one = "{n} passage marked", count = "n" })
add("tell.marks.s1", 2, { "In {title}. What they say is never recorded." })
add("tell.usual.big", 11, { "{read_s:length} on a usual day" })
add("tell.usual.s1", 11,
    { "In the last 4 weeks, half of the days you read on had that much or more." },
    { "What a day with reading usually holds, going by the last 4 weeks." })
add("tell.hours.big", 2, { "{n:number} hours of reading", one = "{n:number} hour of reading", count = "n" })
add("tell.hours.s1", 2,
    { "You passed that {day:on_weekday}. The first of them began on {first_day:date}." },
    { "Counted from {first_day:date}, and passed {day:on_weekday}." })
add("tell.pages.big", 2, { "{n:number} pages read", one = "{n:number} page read", count = "n" })
add("tell.pages.s1", 2,
    { "You passed that {day:on_weekday}. The first was on {first_day:date}." },
    { "Counted from {first_day:date}, and passed {day:on_weekday}." })
add("tell.nth.big", 2, { "Sitting number {n:number}" })
add("tell.nth.s1", 2,
    { "It was {day:on_weekday}, {day:date}, and lasted {read_s:length}." },
    { "With {title}, {day:on_weekday}, for {read_s:length}.", when = "one book", test = one_book })
add("tell.classic.big", 2, { "As many words as {known:known}" })
add("tell.classic.s1", 2,
    { "{day:start_weekday}, the words on the pages you have read here passed its count, about {words:number}." })
add("tell.asmany.big", 2,
    { "More words than {known:known}", when = "less than twice as many", test = function(v) return v.times < 2 end },
    { "More words than {times} copies of {known:known}", one = "More words than {times} copy of {known:known}",
        count = "times", when = "twice as many or more", test = function(v) return v.times >= 2 end })
add("tell.asmany.s1", 2,
    { "The book has about {book_words:number}. The pages you have read here have about {words:number}." },
    { "About {words:number} on the pages you have read here, and about {book_words:number} in that book." })
add("tell.late.big", 8, { "Still reading at {at:clock}" })
add("tell.late.s1", 8,
    { "{day:start_weekday}, {day:date}: the latest end of a sitting in the last 4 weeks." },
    { "No sitting in the last 4 weeks ended later at night. The date was {day:date}." })
add("tell.early.big", 8, { "Reading by {at:clock}" })
add("tell.early.s1", 8,
    { "Your earliest start in the last 4 weeks: {day:weekday}, {day:date}." },
    { "{day:start_weekday}, {day:date}. No sitting in the last 4 weeks began earlier in the morning." })
add("tell.days30.big", 31, { "{n} of the last 30 days" })
add("tell.days30.s1", 31,
    { "That is how many had reading in them." },
    { "Those had reading in them. In the 30 days before that, {before} did.", when = "60 days recorded, some read", day = 61,
        test = function(v) return v.before ~= nil and v.before >= 1 end })
add("tell.quickest.big", 2, { "The shortest read so far" })
add("tell.quickest.s1", 2,
    { "{title:start}. {read_s:length}. Of the {n} books finished here, it took the least time.",
        one = "{title:start}. {read_s:length}. Of the {n} book finished here, it took the least time.", count = "n" })
add("tell.slowstart.big", 15,
    { "A slow start", when = "up to 15,000 words", test = function(v) return not v.is_past_opening end },
    { "Taking your time", when = "after 15,000 words", test = function(v) return v.is_past_opening end })
add("tell.slowstart.s1", 15,
    { "The first chapter of {title} took you {days} days. Usually you read that much in {usual_days}.",
        one = "The first chapter of {title} took you {days} day. Usually you read that much in {usual_days}.",
        count = "days", when = "the first chapter, usually 2 days or more",
        test = function(v) return v.is_chapter and v.usual_days > 1 end },
    { "The first chapter of {title} took you {days} days. Usually you read that much in one.",
        one = "The first chapter of {title} took you {days} day. Usually you read that much in one.",
        count = "days", when = "the first chapter, usually one day",
        test = function(v) return v.is_chapter and v.usual_days == 1 end },
    { "Getting this far in {title} took you {days} days. Usually it’s {usual_days}.",
        one = "Getting this far in {title} took you {days} day. Usually it’s {usual_days}.",
        count = "days", when = "usually 2 days or more",
        test = function(v) return not v.is_chapter and v.usual_days > 1 end },
    { "Getting this far in {title} took you {days} days. Usually it’s one.",
        one = "Getting this far in {title} took you {days} day. Usually it’s one.",
        count = "days", when = "usually one day",
        test = function(v) return not v.is_chapter and v.usual_days == 1 end })
add("tell.longest.big", 2, { "The longest book finished here" })
add("tell.longest.s1", 2,
    { "{title:start}. About {words:number} words. Of the {n} books finished here, it has the most.",
        one = "{title:start}. About {words:number} words. Of the {n} book finished here, it has the most.", count = "n" })
add("tell.sitpages.big", 8, { "{pages} pages in a usual sitting", one = "{pages} page in a usual sitting", count = "pages" })
add("tell.sitpages.s1", 8,
    { "In the last 4 weeks, half of your sittings had that many or more." },
    { "About how far you get when you sit down, going by the last 4 weeks." })
add("tell.bookhours.big", 5, { "{read_s:length} in one book" })
add("tell.bookhours.s1", 5,
    { "{title:start} so far, on {days} days.", one = "{title:start} so far, on one day.", count = "days" },
    { "That much of your reading went into {title}." },
    { "{title:start} so far. A usual week of yours has about {week_s:rough}.", when = "4 weeks to compare", day = 29,
        test = function(v) return v.week_s ~= nil end })
add("tell.weekago.big", 8, { "A week ago today" })
add("tell.weekago.s1", 8,
    { "You read for {read_s:length} that day." },
    { "{read_s:length}, and {pages:number} pages.", one = "{read_s:length}, and {pages:number} page.", count = "pages",
        when = "2 pages or more", test = function(v) return v.pages ~= nil and v.pages >= 2 end },
    { "You were reading {title}, for {read_s:length}.", when = "one book", test = one_book })
add("tell.rate.big", 3, { "About {n} pages an hour", one = "About {n} page an hour", count = "n" })
add("tell.rate.s1", 3,
    { "That is {title}, as its pages look on your screen." },
    { "In {title}, over {pages:number} pages so far.", one = "In {title}, over {pages:number} page so far.", count = "pages" })

-- More to come, the last page -----------------------------------------------------------

add("more.big", 0, { "More to come" })
add("more.week1", 0, { "After a week" })
add("more.week2", 0, { "After {weeks} weeks", one = "After {weeks} week", count = "weeks",
    fixed = { weeks = math.ceil(constants.defaults.FORM_MIN_DAYS / 7) } })
add("more.week4", 0, { "After {weeks} weeks", one = "After {weeks} week", count = "weeks",
    fixed = { weeks = math.ceil(constants.defaults.TYPE_MIN_DAYS / 7) } })
add("more.reading", 8, { "With more reading", note = "Stands where the lines above stand: the time is up, but there was little reading." })
add("more.book", 0, { "When you’ll finish, once it’s close" })
add("more.form", 0, { "How your week compares" })
add("more.type", 0, { "What kind of reader you are" })

add("last.big", 0, { "That’s you, for now." })
add("last.details", 0, { "All details" })
add("last.pictures", 0, { "Save these pages as pictures" })
add("last.copy", 0, { "Copy my history to a file" })
add("last.foot", 0, { "Everything stays on this device." })
add("page.busy", 0, { "One moment. Your history is being read again." })

-- Opening a book --------------------------------------------------------------------------

add("open.around", 15,
    { "Done around {day:date}", when = "later than tomorrow", test = function(v) return not v.soon end },
    { "Done in a day or two", when = "today or tomorrow", test = function(v) return v.soon end })
add("open.today", 2, { "You could finish today" })
add("open.tonight", 2, { "You could finish tonight" })
add("open.back", 8, { "Back after {days} days", one = "Back after {days} day", count = "days" })
add("open.left", 2, { "About {left_s:rough} left" })
-- The second line, under each of the above but the last.
local function has_more_chapters(v) return v.todo ~= nil and v.todo >= 2 end
add("open.s1", 2,
    { "About {left_s:rough} left." },
    { "{todo} chapters and about {left_s:rough} left.", one = "{todo} chapter and about {left_s:rough} left.",
        count = "todo", when = "2 chapters or more", test = has_more_chapters },
    { "You are at {percent}%, with about {left_s:rough} left.", when = "1 to 99%", test = under_way },
    { "About {left_s:rough} left. A usual sitting of yours lasts {usual_s:length}.", when = "a usual sitting" },
    { "The last chapter, and about {left_s:rough} left.", when = "in the last chapter", test = in_last_chapter })
add("open.where", 2,
    { "To the last page of {title}." },
    { "{todo} chapters to go.", one = "{todo} chapter to go.", count = "todo", when = "2 chapters or more",
        test = has_more_chapters },
    { "You are at {percent}%.", when = "1 to 99%", test = under_way },
    { "This is the last chapter.", when = "in the last chapter", test = in_last_chapter })

-- All details -------------------------------------------------------------------------------

add("details.title", 0, { "All details" })
add("details.book", 0, { "This book" })
add("details.books", 0, { "Every book" })
add("details.months", 0, { "Month by month" })
add("details.days", 0, { "Day by day" })
add("details.total", 0, { "In total" })
add("details.today", 0, { "Today" })
add("details.sitting", 0, { "This sitting" })
add("details.time_pages", 0, { "{read_s:short}, {pages} pages", one = "{read_s:short}, {pages} page", count = "pages" })
add("details.time", 0, { "{read_s:short}" })
add("details.days_read", 0, { "Days read" })
add("details.a_day", 0, { "A day", note = "Average time on a day with reading." })
add("details.a_page", 0, { "A page", note = "Average time for a page." })
add("details.pages", 0, { "Pages" })
add("details.started", 0, { "Started" })
add("details.last_read", 0, { "Last read" })
add("details.date", 0, { "{day:date}" })
add("details.time_left", 0, { "Time left" })
add("details.about", 0, { "about {left_s:rough}" })
add("details.done", 0, { "Done", note = "When the book will be finished; the value is a date." })
add("details.around", 0, { "around {day:date}" })
add("details.finished", 0, { "Finished" })
add("details.marks", 0, { "Highlights and notes" })
add("details.lookups", 0, { "Words looked up" })
add("details.books_read", 0, { "Books" })
add("details.books_finished", 0, { "Books finished" })
add("details.foot", 0, {
    "Counted since {day:date}. A page counts for at most {minutes} minutes, so KOReader’s own statistics can differ.",
    one = "Counted since {day:date}. A page counts for at most {minutes} minute, so KOReader’s own statistics can differ.",
    count = "minutes", fixed = { minutes = math.ceil(constants.defaults.PAUSE_CAP_MAX_S / 60) } })
add("details.foot_books", 0, { "Tap a book for its details." })
add("details.foot_month", 0, { "Tap a day to see its sittings." })

-- Settings ----------------------------------------------------------------------------------

add("menu.title", 0, { "Reading profile" })
add("menu.open", 0, { "Open my profile" })
add("menu.left_in_book", 0, { "Time left in this book" })
add("menu.line_left", 0, { "Time left in the chapter: left" })
add("menu.line_center", 0, { "Time left in the chapter: center" })
add("menu.line_right", 0, { "Time left in the chapter: right" })
add("menu.line_bar", 0, { "Time left in the chapter: status bar" })
add("menu.line_off", 0, { "Time left in the chapter: off" })
add("menu.line_no_room", 0, { "Time left in the chapter: no room in this book" })
add("menu.left", 0, { "Under the text, left" })
add("menu.center", 0, { "Under the text, center" })
add("menu.right", 0, { "Under the text, right" })
add("menu.status_bar", 0, { "In KOReader’s status bar" })
add("menu.off", 0, { "Off" })
add("menu.opening", 0, { "Show when I’ll finish, when I open a book" })
add("menu.history", 0, { "My reading history" })
add("menu.record", 0, { "Record my reading" })
add("menu.what", 0, { "What is recorded" })
add("menu.models_back", 0, { "Use the built-in models" })
add("menu.copy", 0, { "Copy my history to a file" })
add("menu.copy_all", 0, { "Copy for backup" })
add("menu.copy_safe", 0, { "Copy to share, without titles" })
add("menu.csv", 0, { "Save as a spreadsheet" })
add("menu.import", 0, { "Bring back a saved copy…" })
add("menu.delete", 0, { "Delete a book’s history" })
add("menu.this_book", 0, { "Delete this book’s history…" })
add("menu.other_book", 0, { "Delete another book’s history…" })
add("menu.everything", 0, { "Delete all history…" })

-- For gestures and buttons: they stand in KOReader's lists among those of others.
add("action.open", 0, { "Reading profile: open my profile" })
add("action.left", 0, { "Reading profile: time left in this book" })
add("action.bar", 0, { "Reading profile: time left in the chapter, on/off" })
add("bar.on", 0, { "Time left in the chapter: shown" })
add("bar.off", 0, { "Time left in the chapter: hidden" })
add("left.early", 0, { "It’s too early to say how long this book will take. Read on for a few days." })
add("left.not_recorded", 0, { "Your reading isn’t being recorded, so the time left isn’t known." })

-- The line when a book is opened, before any time is known.
add("open.early", 0, { "Getting to know you" })
add("open.early_s", 0, { "After a few days of reading, you’ll see here when you’ll finish." })

-- On a home screen of another plugin.
add("home.learning", 0, { "Learning how you read" })
add("home.learning_s", 0, { "Your first line will be here once you have read a little." })
add("home.open", 0, { "How do you read?", note = "Stands there after KOReader has started, until the history is loaded." })
add("home.open_s", 0, { "Tap to open your profile." })
add("home.week", 0, { "Your week: {score}. 50 is your normal." })
add("home.show_week", 0, { "Show the number of your week" })
add("home.headline", 0, { "Headline" })
add("home.sentence", 0, { "Sentence" })

add("ask.cancel", 0, { "Cancel" })
add("ask.copy_first", 0, { "Copy first", note = "Copy the history to a file before deleting it." })
add("ask.delete", 0, { "Delete" })
add("ask.stop", 0, { "Stop" })
add("ask.ok", 0, { "OK" })
add("ask.not_now", 0, { "Not now" })
add("ask.show", 0, { "Show" })
add("ask.delete_all", 0, { "Delete your whole reading history, and what was learned about your speed? Your profile starts again. This can’t be undone." })
add("ask.delete_book", 0,
    { "Delete what was recorded about {title}? {read_s:length} on {days} days. This can’t be undone.",
        one = "Delete what was recorded about {title}? {read_s:length} on one day. This can’t be undone.", count = "days",
        when = "read on 1 day", test = function(v) return v.days >= 1 end },
    { "Delete what was recorded about {title}? This can’t be undone.", when = "no reading day",
        test = function(v) return v.days == 0 end })
add("ask.stop_recording", 0, { "Stop recording? The chapter time and your profile stop too. What was recorded so far is kept." })
add("ask.installed", 0, { "Reading profile is on. It notes when you read, which pages, and for how long. Never the text, the words you look up, or your notes. Everything stays on this device." })
add("ask.no_room", 0,
    { "No room under the text for your chapter time. Make the bottom margin a little larger, or show it in the status bar." })
add("ask.no_margin", 0, { "This kind of book has no margin for your chapter time. Show it in the status bar?" })
add("ask.no_page", 0, { "In continuous view there is no margin for your chapter time. Show it in the status bar?" })
add("ask.use_bar", 0, { "Status bar" })
add("ask.bar_is_off", 0, { "The status bar is off, so your chapter time can’t show. Turn it on?" })
add("ask.turn_on", 0, { "Turn on" })
add("ask.hidden_bar", 0, { "Your chapter time is ready, but the status bar is showing something else. Show it now?" })

-- Bringing back a saved copy.
add("import.looking", 0, { "Looking at the copy: {percent}%" })
add("import.starting", 0, { "Bringing back your history. A long one takes some minutes." })
add("import.writing", 0, { "Bringing back your history: {percent}%. A long one takes some minutes." })
add("import.saving", 0, { "Almost there." })
add("import.ask", 0, { "Bring this copy back?" })
add("import.replace", 0, { "Replace the history on this device with this copy?" })
add("import.replace_ok", 0, { "Replace" })
add("import.gone", 0,
    { "What was recorded here goes away: {read_s:length}, on {days} days. It is saved as a file first.",
        one = "What was recorded here goes away: {read_s:length}, on {days} day. It is saved as a file first.", count = "days" },
    { "What was recorded here goes away: {read_s:length} of reading. It is saved as a file first.", when = "no reading day",
        test = function(v) return v.days == 0 and v.read_s >= 60 end },
    { "What was recorded here goes away: less than a minute of reading. It is saved as a file first.",
        when = "under a minute", test = function(v) return v.read_s < 60 end })
add("import.back", 0, { "Your history is back." })
add("import.kept", 0, { "What was here before is kept in this file:" })
add("import.books", 0, { "{books} books", one = "{books} book", count = "books" })
add("import.days", 0, { "{days} days with reading", one = "{days} day with reading", count = "days" })
add("import.dates", 0,
    { "From {first_day:date} to {last_day:date}" },
    { "On {first_day:date}", when = "only one day", test = function(v) return v.first_day == v.last_day end })
add("import.unsure", 0,
    { "An older version made this copy. If its last part is missing, that can’t be seen." })
add("import.ok", 0, { "Bring it back" })
add("import.cancel", 0, { "Cancel" })
add("import.done", 0,
    { "Your history is back, with {days} days of reading. Your profile catches up over the next minutes.",
        one = "Your history is back, with {days} day of reading. Your profile catches up over the next minutes.",
        count = "days" })
add("import.cancelled", 0, { "Cancelled. Nothing was brought back." })
add("import.error.nothing", 0, { "There is no reading in this copy, so nothing was brought back." })
add("import.error.share_safe", 0,
    { "This copy was made to share, without titles. Only a copy for backup can be brought back." })
add("import.error.not_a_backup", 0, { "This isn’t a saved copy of a reading history." })
add("import.error.newer_version", 0,
    { "This copy was made by a newer version of the plugin. Please update the plugin here first." })
add("import.error.broken", 0, { "This copy is damaged. Nothing was brought back." })
add("import.error.cut_off", 0, { "The last part of this copy is missing. Nothing was brought back." })
add("import.error.cannot_read", 0, { "This copy can’t be read. Nothing was brought back." })
add("import.error.changed", 0, { "This copy changed while it was read. Nothing was brought back." })
add("import.error.not_kept", 0,
    { "What was recorded here couldn’t be saved as a file, so nothing was replaced. Is there enough free space?" })
add("import.error.too_much", 0,
    { "There is too much reading here by now for a copy to take its place. To bring one back, delete all history first." })
add("import.error.meanwhile", 0, { "Something was recorded here in the meantime. Nothing was brought back. Please try again." })
add("import.error.full", 0, { "There isn’t enough free space on this device. Nothing was brought back." })
add("import.error.busy", 0, { "The reading history is in use right now. Please try again in a moment." })
add("import.error.other", 0, { "That didn’t work. Nothing was brought back." })

add("what.kept", 0, { "Kept, on this device only" })
add("what.kept1", 0, { "When you read, by this device’s clock and time zone, and how long each page was open." })
add("what.kept2", 0, { "What a book says about itself: title, author, series, tags and list of chapters. Your rating, too." })
add("what.kept3", 0, { "Which page it was, and how many words, sentences and pictures are on it. Never the words." })
add("what.kept4", 0, { "That you looked something up, highlighted or wrote a note. Never the word or the note." })
add("what.kept5", 0, { "Light, battery, Wi-Fi on or off, font and screen settings, and the model of the device." })
add("what.never", 0, { "Never kept" })
add("what.never1", 0, { "The book’s text. Pictures of pages. Where in the world you are." })
add("what.sent", 0, { "Never sent" })
add("what.sent1", 0, { "The plugin does not use the network." })

-- Names -------------------------------------------------------------------------------------

add("title.none", 0, { "this book", note = "In the middle of a sentence, in place of the title of the open book." })
add("title.start", 0, { "This book", note = "At the start of a sentence, in place of a title." })
add("title.unnamed", 0, { "a book without a title", note = "In the middle of a sentence, for a book that isn't open." })
add("title.unnamed_start", 0, { "A book without a title", note = "At the start of a sentence, for a book that isn't open." })
add("title.other", 0, { "another book", note = "In place of the second title of a sentence." })

local WEEKDAYS = { "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday" }
-- "On Monday" is one text: other languages change the name of the day, or the word before it.
local ON_WEEKDAYS = { "on Monday", "on Tuesday", "on Wednesday", "on Thursday", "on Friday", "on Saturday", "on Sunday" }
local START_WEEKDAYS = { "On Monday", "On Tuesday", "On Wednesday", "On Thursday", "On Friday", "On Saturday",
    "On Sunday" }
local SHORT_WEEKDAYS = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }
local MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September",
    "October", "November", "December" }
local LANGUAGES = { ar = "Arabic", cs = "Czech", da = "Danish", de = "German", el = "Greek", en = "English",
    es = "Spanish", fi = "Finnish", fr = "French", he = "Hebrew", hi = "Hindi", hu = "Hungarian", it = "Italian",
    ko = "Korean", nb = "Norwegian", nl = "Dutch", nn = "Norwegian", no = "Norwegian", pl = "Polish",
    pt = "Portuguese", ru = "Russian", sv = "Swedish", tr = "Turkish", uk = "Ukrainian" }
phrases.languages = LANGUAGES

--[[
Well-known books by length, shortest first: { title, words }. Counted with
readingprofile_textstats, as pages are, over the English texts of Project
Gutenberg, from the first sentence of the story to its last: no preface, no list
of contents. Rounded to thousands. The titles are for translators.
]]
phrases.known = {
    { "Alice’s Adventures in Wonderland", 27000 }, { "The Time Machine", 33000 },
    { "The Wonderful Wizard of Oz", 39000 }, { "Peter Pan", 47000 }, { "The War of the Worlds", 60000 },
    { "Treasure Island", 68000 }, { "The Picture of Dorian Gray", 79000 },
    { "Adventures of Huckleberry Finn", 111000 }, { "Pride and Prejudice", 123000 },
    { "A Tale of Two Cities", 136000 }, { "Dracula", 161000 }, { "Great Expectations", 185000 },
}
local KNOWN = {}
for _, book in ipairs(phrases.known) do KNOWN[book[1]] = true end

-- Values -------------------------------------------------------------------------------------

-- Keeps a number and its unit on one line.
local NBSP = "\194\160"
local MAX_TITLE = 60

local function get(env, text)
    return env and env.gettext and env.gettext(text) or text
end

local function plural(env, one, many, n)
    if env and env.ngettext then return env.ngettext(one, many, n) end
    return n == 1 and one or many
end

local function round(x) return math.floor(x + 0.5) end

-- Puts plain values into a template of this file.
local function put(template, values)
    return (template:gsub("{(%w+)}", function(name) return tostring(values[name]) end))
end

local function minutes_text(n, env)
    return put(plural(env, "{n}" .. NBSP .. "minute", "{n}" .. NBSP .. "minutes", n), { n = n })
end

local function hours_text(n, env)
    return put(plural(env, "{n}" .. NBSP .. "hour", "{n}" .. NBSP .. "hours", n), { n = n })
end

function phrases.length(s, env)
    local minutes = math.max(1, round(s / 60))
    local hours = math.floor(minutes / 60)
    if hours == 0 then return minutes_text(minutes, env) end
    if minutes % 60 == 0 then return hours_text(hours, env) end
    return put(get(env, "{hours} {minutes}"), { hours = hours_text(hours, env), minutes = minutes_text(minutes % 60, env) })
end

-- 5 minutes under an hour, then half hours, from 10 hours on whole ones.
function phrases.rough(s, env)
    local minutes = math.max(5, 5 * round(s / 300))
    if minutes < 60 then return minutes_text(minutes, env) end
    local halves = math.max(2, round(s / 1800))
    if halves % 2 == 0 or halves > 20 then return hours_text(round(s >= 36000 and s / 3600 or halves / 2), env) end
    local hours = (halves - 1) / 2
    return put(plural(env, "{n} and a half" .. NBSP .. "hours", "{n} and a half" .. NBSP .. "hours", hours), { n = hours })
end

function phrases.short(s, env)
    if s < 600 then
        local whole = round(s)
        if whole < 60 then return put(get(env, "{s}" .. NBSP .. "s"), { s = whole }) end
        if whole % 60 == 0 then return put(get(env, "{m}" .. NBSP .. "min"), { m = whole / 60 }) end
        return put(get(env, "{m}" .. NBSP .. "min {s}" .. NBSP .. "s"), { m = math.floor(whole / 60), s = whole % 60 })
    end
    local minutes = round(s / 60)
    if minutes < 60 then return put(get(env, "{m}" .. NBSP .. "min"), { m = minutes }) end
    if minutes % 60 == 0 then return put(get(env, "{h}" .. NBSP .. "h"), { h = minutes / 60 }) end
    return put(get(env, "{h}" .. NBSP .. "h {m}" .. NBSP .. "min"), { h = math.floor(minutes / 60), m = minutes % 60 })
end

-- Year, month and day of the month. Day 0 is 1 January 1970.
function phrases.civil(day)
    local z = day + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local month = mp < 10 and mp + 3 or mp - 9
    return yoe + era * 400 + (month <= 2 and 1 or 0), month, doy - math.floor((153 * mp + 2) / 5) + 1
end

-- 1 is Monday.
function phrases.weekday(day) return (day + 3) % 7 + 1 end

function phrases.weekday_short(day, env) return get(env, SHORT_WEEKDAYS[phrases.weekday(day)]) end

function phrases.date(day, env)
    local year, month, d = phrases.civil(day)
    local values = { d = d, month = get(env, MONTHS[month]), year = year }
    if env and env.today and phrases.civil(env.today) ~= year then
        return put(get(env, "{d}" .. NBSP .. "{month} {year}"), values)
    end
    return put(get(env, "{d}" .. NBSP .. "{month}"), values)
end

function phrases.clock(min, env, whole)
    min = math.floor(min) % 1440
    local h, m = math.floor(min / 60), min % 60
    if env and env.is_24h then return string.format("%d:%02d", h, m) end
    local text = tostring((h + 11) % 12 + 1)
    if not whole then text = string.format("%s:%02d", text, m) end
    return put(h < 12 and get(env, "{time}" .. NBSP .. "am") or get(env, "{time}" .. NBSP .. "pm"), { time = text })
end

-- For translators: change only what stands between the two.
local function grouped(n, env)
    local text = string.format("%d", round(n))
    local first = (#text - 1) % 3 + 1
    local out = text:sub(1, first)
    for at = first + 1, #text, 3 do
        out = put(get(env, "{thousands},{rest}"), { thousands = out, rest = text:sub(at, at + 2) })
    end
    return out
end

local function halves(n, env)
    local whole = math.floor(n)
    return n == whole and tostring(whole) or put(get(env, "{n} and a half"), { n = whole })
end

-- A title on one line, cut between two characters if it is very long.
local function title_text(title)
    title = title:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    local at, count = 1, 0
    while at <= #title do
        count = count + 1
        if count > MAX_TITLE then return (title:sub(1, at - 1):gsub(" $", "")) .. "…" end
        at = at + 1
        while at <= #title and title:byte(at) >= 0x80 and title:byte(at) < 0xC0 do at = at + 1 end
    end
    return title
end

local NO_TITLE = { title = "title.none", start = "title.start", other = "title.other" }
-- For a book that isn't the open one.
local UNNAMED = { title = "title.unnamed", start = "title.unnamed_start", other = "title.other" }

-- For translators: the quotation marks of your language.
local function quoted(title, env) return (put(get(env, "“{title}”"), { title = title })) end

local FORMAT = {
    length = phrases.length, rough = phrases.rough, short = phrases.short, date = phrases.date, clock = phrases.clock,
    weekday = function(day, env) return get(env, WEEKDAYS[phrases.weekday(day)]) end,
    on_weekday = function(day, env) return get(env, ON_WEEKDAYS[phrases.weekday(day)]) end,
    start_weekday = function(day, env) return get(env, START_WEEKDAYS[phrases.weekday(day)]) end,
    hour = function(hour, env) return phrases.clock(hour * 60, env, true) end,
    lang = function(lang, env) return get(env, LANGUAGES[lang]) end,
    known = function(title, env) return quoted(get(env, title), env) end, number = grouped, half = halves,
}

local function kind_of(name, kind)
    if kind == "" then return name == "title" and "title" or "plain" end
    return kind
end

local function is_usable(value, kind)
    if NO_TITLE[kind] then return true end
    if kind == "lang" then return LANGUAGES[value] ~= nil end
    if kind == "known" then return value ~= nil and KNOWN[value] == true end
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local PLACE = "{([%w_]+):?([%a_]*)}"

-- With what is the same for everyone.
local function all_values(item, values)
    if not item.fixed then return values end
    local all = {}
    for name, value in pairs(item.fixed) do all[name] = value end
    for name, value in pairs(values) do all[name] = value end
    return all
end

function phrases.fits(key, variant, values)
    local entry = by_key[key]
    local item = entry and entry[variant]
    if not item then return false end
    values = all_values(item, values or {})
    for name, kind in item[1]:gmatch(PLACE) do
        if not is_usable(values[name], kind_of(name, kind)) then return false end
    end
    if item.count and not is_usable(values[item.count], "plain") then return false end
    if not item.test then return true end
    local ok, fits = pcall(item.test, values)
    return ok and fits and true or false
end

function phrases.text(key, values, env, variant)
    values = values or {}
    local entry = by_key[key]
    if not entry then return nil end
    if not variant then
        for i = 1, #entry do
            if (not variant or entry[i].when and not entry[variant].when) and phrases.fits(key, i, values) then
                variant = i
            end
        end
    end
    if not variant or not phrases.fits(key, variant, values) then return nil end
    local item = entry[variant]
    values = all_values(item, values)
    -- Of "3 and a half weeks" the 3.
    local template = item.count and plural(env, item.one, item[1], math.floor(values[item.count])) or get(env, item[1])
    return (template:gsub(PLACE .. "(%.?)", function(name, kind, stop)
        local value = values[name]
        kind = kind_of(name, kind)
        if NO_TITLE[kind] then
            local title = type(value) == "string" and not (env and env.no_titles) and title_text(value) or ""
            if title == "" then
                return get(env, by_key[(value == false and UNNAMED or NO_TITLE)[kind]][1][1]) .. stop
            end
            if kind ~= "start" or stop == "" then return quoted(title, env) .. stop end
            -- A sentence of its own. It may end with a mark: no full stop after "Who is there?".
            return title .. ((title:match("[.!?]$") or title:match("…$")) and "" or stop)
        end
        if not is_usable(value, kind) then return "" end
        local text = FORMAT[kind] and FORMAT[kind](value, env) or tostring(value)
        return text .. stop
    end))
end

--[[
Which wording today. The same one all day; never the one used last if another
fits; those with a condition before those without.
    said = { [key] = { day, variant } }, returned as a new table.
]]
function phrases.choose(key, values, today, said)
    local entry = by_key[key]
    said = type(said) == "table" and said or {}
    local last = type(said[key]) == "table" and said[key] or {}
    if not entry then return nil, said end
    if last[1] == today and phrases.fits(key, last[2], values) then return last[2], said end

    local special, general = {}, {}
    for i = 1, #entry do
        if i ~= last[2] and phrases.fits(key, i, values) then
            local list = entry[i].when and special or general
            list[#list + 1] = i
        end
    end
    local list = #special > 0 and special or general
    local variant = list[math.floor(today / 2) % math.max(1, #list) + 1]
    if not variant and phrases.fits(key, last[2], values) then variant = last[2] end
    if not variant then return nil, said end
    -- One wording only: nothing to remember.
    if #entry == 1 then return variant, said end
    local after = {}
    for name, item in pairs(said) do after[name] = item end
    after[key] = { today, variant }
    return variant, after
end

return phrases
