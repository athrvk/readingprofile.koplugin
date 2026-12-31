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

    phrases.number(n, env)   "48,000"
    phrases.as(kind, value, env)   a value alone, as {name:kind} would say it
    phrases.pieces           the words that values are made of, for make_pot
    phrases.kinds_problem(text, translation) -> nil | what is wrong with its {name:kind}s

    env = { gettext, ngettext, find, untranslated, is_24h, today, no_titles, breaks }, all optional
        breaks: keep the places where a translated headline may break, for style.lines
        find(ctx, text, many, n) -> translation | nil, and untranslated(text): from
        readingprofile_l10n. With them a sentence is all in one language: if any part of
        it has no translation, all of it is English
        today: calendar day, for leaving out the year; no_titles: for pictures

{name} is filled in, {name:kind} says as what. Kinds on one line are the same value
in other words; a translation may take another one of them.
    length, length_for, length_about   "2 hours": alone, after "for" or a verb, after "about"
    rough                  always after "about"
    short, date, clock, hour, month    as they look
    weekday, weekday_start, on_weekday, start_weekday, weekday_short
                           "Monday", the same at the start of a sentence, "on Monday",
                           "On Monday", "Mon"
    in_lang                "in German"
    weeks, more_weeks      "3 and a half weeks", "3 and a half more weeks"
    known                  the title of a well-known book, see phrases.known
    title, object, of, with, in, start    a book's title in quotation marks, `start` without
                           them if it is a sentence of its own: "{title:start}."
                           Without a title: "this book" for the open one, "a book without
                           a title" if the value is false. The kind says what stands before it
    other                  the same, but "another book"
    (none), number, days, chapters, hours    4; with separators; "4 days", "4 chapters", "4 hours"
Every sentence is whole, and has at most one number that needs a plural form.
How the words get translated: readingprofile_l10n.lua. The template for translators
is made of this file by tools/make_pot.lua: run it after a change.
]]

local constants = require("readingprofile_constants")

local phrases = { list = {} }

local by_key = {}

--[[
An entry: { key, day = first day it can appear, { text, ... }, ... }. A variant:
    { text, one = singular, count = name of the number, when = "in words",
      test = function(values), note = for translators, day = if later,
      ctx = tells the same English in two uses apart,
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

-- A second number, without its noun in English.
local function second(noun)
    return ("The second number counts %s, too. If your language needs the word, write {name:%s} for it: that gives “4 %s”."):format(
        noun, noun, noun)
end
local SECOND_DAYS, SECOND_CHAPTERS, SECOND_HOURS = second("days"), second("chapters"), second("hours")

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
    { "Your first day here: {pages} pages of {title:of}.", one = "Your first day here: {pages} page of {title:of}.",
        count = "pages", when = "one book, 1 page or more",
        test = function(v) return one_book(v) and v.pages >= 1 end })
add("first.s2", 1, { "This page fills up as you read." })

add("sofar.big", 2, { "{read_s:length}" })
add("sofar.s1", 2,
    { "So far, over your first {day_no} days.", one = "So far, over your first {day_no} day.", count = "day_no" },
    { "With {title:with} so far, over your first {day_no} days.", one = "With {title:with} so far, over your first {day_no} day.",
        count = "day_no", when = "one book", test = one_book },
    { "So far. {best_day:weekday_start} had the most, {best_s:length}.", when = "read on 2 days", test = two_days },
    { "So far, in {books} books.", one = "So far, in {books} book.", count = "books", when = "2 books or more",
        test = function(v) return v.books ~= nil and v.books >= 2 end })

add("firstweek.big", 8, { "Your first week" })
add("firstweek.s1", 8,
    { "{read_s:length}, on {days} days.", one = "{read_s:length}, on one day.", count = "days" },
    { "{read_s:length}, on {days} days. {best_day:weekday_start} was the longest.",
        one = "{read_s:length}, on {days} day. {best_day:weekday_start} was the longest.", count = "days", when = "read on 2 days",
        test = two_days },
    { "{read_s:length} with {title:with}, on {days} days.", one = "{read_s:length} with {title:with}, on one day.",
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
    { "About {this_s:rough} with {title:with}. Usually you read for about {usual_s:rough}.",
        when = OTHER .. ", one book", test = function(v) return looks_other(v) and one_book(v) end })
add("form.D", 22,
    { "You read on {days} of the last 7 days. Usually it’s {usual_days}.", note = SECOND_DAYS },
    { "{days} of the last 7 days had reading in them. Your usual is {usual_days}.", note = SECOND_DAYS },
    { "You read on {days} days. In a usual week it’s {usual_days}.",
        one = "You read on one day. In a usual week it’s {usual_days}.", count = "days",
        note = SECOND_DAYS })
add("form.S", 22,
    { "A typical sitting this week lasted {sitting_s:length_for}. Usually it’s {usual_sitting_s:length_for}." },
    { "Half of your sittings lasted {sitting_s:length_for} or more. Usually it’s {usual_sitting_s:length_for}." },
    { "Sittings of about {sitting_s:length_about} this week, against {usual_sitting_s:length_about} in a usual one." })
add("form.none", 22,
    { "You read for about {this_s:rough}." },
    { "About {this_s:rough} of reading, on {days} days.", one = "About {this_s:rough} of reading, on one day.",
        count = "days" })

add("quiet.big", 15, { "A quiet week" })
add("quiet.s1", 15,
    { "No sitting in the 7 days before today.", when = "none, all 7 recorded",
        test = function(v) return v.days == 0 and not v.has_gap end },
    { "You read for {read_s:length_for}, on {days} days.", one = "You read for {read_s:length_for}, on one day.",
        count = "days", when = "read on 1 day", test = function(v) return v.days >= 1 end },
    { "{read_s:length} in the 7 days before today.", when = "read on 1 day", test = function(v) return v.days >= 1 end },
    { "Not every day of this week was recorded.", when = "none, some not recorded",
        test = function(v) return v.days == 0 and v.has_gap end })
add("quiet.s2", 15,
    { "Your book is where you left it." },
    { "{title:start} is where you left it.", when = "a title", test = function(v) return v.title and true end },
    { "You last read {title:object} on {last_day:date}." })

add("seven.big", 9, { "{read_s:length}" })
add("week.elsewhere", 1, { "That includes about {elsewhere_s:rough} on other devices." })

add("seven.s1", 9,
    { "In the last 7 days, on {days} days.", one = "In the last 7 days, all on one day.", count = "days" },
    { "In the last 7 days. {best_day:weekday_start} had the most.", when = "read on 2 days", test = two_days },
    { "With {title:with}, in the last 7 days.", when = "one book", test = one_book })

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
        when = "1 chapter behind", test = has_chapters, note = SECOND_CHAPTERS },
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
        test = has_chapters, note = SECOND_CHAPTERS },
    { "{title:start}. You are in the last chapter.", when = "in the last chapter", test = in_last_chapter },
    { "{title:start}. {percent}% is behind you.", when = "1 to 99%", test = under_way })
add("book.guess", 8, { "A first guess, from your first days here." })
add("book.wait", 2, { "The finish date comes after a week, once you have read on 3 days." })
-- In place of a date that is too far off to be right.
add("book.weeks", 36,
    { "That is about a week of your usual reading.", when = "under 1.5 weeks",
        test = function(v) return v.weeks < 1.5 end },
    { "That is about {weeks:weeks} of your usual reading.", when = "from 1.5 weeks", test = over_a_week },
    { "{weeks:more_weeks} like your usual ones would finish it.", when = "from 1.5 weeks", test = over_a_week })

add("done.big", 1, { "You finished {title:object}" })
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

-- The heartbeat of a finished book. `from` and `to` are places in it, in percent.
add("cap.beat", 0, { "Above the line: quicker than your average here. Below it: slower.", note = "Under a picture of the pace along a book. “Here” is this book." })
add("beat.fast.big", 1, { "It flew by from {from}% to {to}%", note = "Two places in a book that was finished." })
add("beat.fast.s1", 1, { "As much text took you about {percent}% less time there than elsewhere in {title:in}." })
add("beat.long.big", 1, { "{read_s:length} in one sitting" })
add("beat.long.s1", 1, { "Your longest with {title:with}, from {from}% to {to}%.",
    note = "The longest sitting with this book, and the two places in it." })
add("beat.plain.big", 1, { "From start to finish" })
add("beat.plain.s1", 1, { "How your pace went in {title:in}." })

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
        test = has_tenths, note = SECOND_HOURS })
-- Early Bird, Teatime Reader and Evening Reader.
add("noun.band", 29,
    { "{percent}% of your reading happens between {from:hour} and {to:hour}." },
    { "Between {from:hour} and {to:hour}: that is when {percent}% of your reading happens." },
    { "Of every 10 hours you read, about {tenths} fall between {from:hour} and {to:hour}.", when = "2 to 9 tenths",
        test = has_tenths, note = SECOND_HOURS })
add("noun.sat_sun", 29,
    { "{percent}% of your reading happens on Saturdays and Sundays." },
    { "Saturdays and Sundays hold {percent}% of your reading." },
    { "Of every 10 hours you read, about {tenths} fall on a Saturday or Sunday.", when = "2 to 9 tenths",
        test = has_tenths, note = SECOND_HOURS })
add("noun.fri_sat", 29,
    { "{percent}% of your reading happens on Fridays and Saturdays." },
    { "Fridays and Saturdays hold {percent}% of your reading." },
    { "Of every 10 hours you read, about {tenths} fall on a Friday or Saturday.", when = "2 to 9 tenths",
        test = has_tenths, note = SECOND_HOURS })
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
    { "Your usual sitting lasts {sitting_s:length_for}." },
    { "Half of your sittings last {sitting_s:length_for} or longer." },
    { "Once you sit down to read, it is usually for {sitting_s:length_for}." })
add("adjective.nimble", 29,
    { "Your sittings are short: usually {sitting_s:length_for}.", when = "20 minutes or less",
        test = function(v) return v.minutes ~= nil and v.minutes <= 20 end },
    { "Half of your sittings last {sitting_s:length_for} or less." },
    { "On a day with reading, you sit down to it about {times} times.",
        one = "On a day with reading, you sit down to it about {times} time.", count = "times", when = "3 times or more",
        test = function(v) return v.times ~= nil and v.times >= 3 end },
    { "On a day with reading, you sit down to it about twice.", when = "2 times",
        test = function(v) return v.times == 2 end },
    { "About {times} sittings on a day with reading, usually of {sitting_s:length_for}.",
        one = "About {times} sitting on a day with reading, usually of {sitting_s:length_for}.", count = "times",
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
    { "Your longest sitting so far, on {day:date}. A usual one lasts {usual_s:length_for}.",
        when = "to day 90, twice the usual or more",
        test = function(v) return is_early(v) and v.usual_s ~= nil and v.read_s >= 2 * v.usual_s end },
    { "No sitting so far has been longer than this one: {day:weekday}, {day:date}.", when = "to day 90",
        test = is_early },
    { "Your longest sitting in the last 90 days: {day:weekday}, {day:date}.", when = "after day 90", day = 91,
        test = is_later },
    { "Your longest sitting in 90 days, on {day:date}. A usual one lasts {usual_s:length_for}.",
        when = "after day 90, twice the usual or more", day = 91,
        test = function(v) return is_later(v) and v.usual_s ~= nil and v.read_s >= 2 * v.usual_s end },
    { "No sitting in the last 90 days has been longer than this one: {day:weekday}, {day:date}.",
        when = "after day 90", day = 91, test = is_later })
add("best.s2", 8,
    { "{pages} pages of {title:of}.", one = "{pages} page of {title:of}.", count = "pages", when = "one book", test = one_book },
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
    { "You passed the middle of {title:of} {day:on_weekday}." },
    { "{title:start}: {day:on_weekday} you left the first half behind." })
add("tell.tenth.big", 2, { "The last tenth" })
add("tell.tenth.s1", 2,
    { "You reached it in {title:in} {day:on_weekday}." })
add("tell.firstbook.big", 2, { "The first book finished here" })
add("tell.firstbook.s1", 2, { "{title:start}, {day:on_weekday}, {day:date}." })
add("tell.back.big", 9, { "Back after {days} days", one = "Back after {days} day", count = "days" })
add("tell.back.s1", 9,
    { "Before that, you last read {day:on_weekday}, {day:date}." })
add("tell.month.big", 29, { "A month ago today" })
add("tell.month.s1", 29,
    { "You read for {read_s:length_for} that day." },
    { "You were reading {title:object}, for {read_s:length_for}.", when = "one book", test = one_book })
add("tell.year.big", 366, { "A year ago today" })
add("tell.year.s1", 366, { "You read for {read_s:length_for} that day." })
-- A page or two at the end is often left out, by the reader or by the book.
local function whole_book(v) return v.percent >= 95 end
local function part_of_book(v) return v.percent < 95 end
add("tell.share.big", 2,
    { "{percent}% in one day", when = "under 95%", test = part_of_book },
    { "A whole book in one day", when = "95% or more", test = whole_book })
add("tell.share.s1", 2,
    { "That much of {title:of}, {day:on_weekday}, {day:date}.", when = "under 95%", test = part_of_book },
    { "{day:start_weekday}, {day:date}, with {title:with}." },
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
add("tell.weekday.big", 29, { "{day:weekday_start} comes first" })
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
    { "About {wpm} words a minute {lang:in_lang}, about {wpm2} {lang2:in_lang}.",
        one = "About {wpm} word a minute {lang:in_lang}, about {wpm2} {lang2:in_lang}.", count = "wpm" })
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
    { "You began {title:object} on {day:date}.", when = "no long gap", test = no_gap },
    { "{title:start}, since {day:date}. It lay for {gap} days, and you came back to it.",
        one = "{title:start}, since {day:date}. It lay for {gap} day, and you came back to it.", count = "gap",
        when = "it lay for 2 weeks or more", day = 46, test = has_gap },
    { "You began {title:object} on {day:date}, put it down for {gap} days, and picked it up again.",
        one = "You began {title:object} on {day:date}, put it down for {gap} day, and picked it up again.", count = "gap",
        when = "it lay for 2 weeks or more", day = 46, test = has_gap })
add("tell.marks.big", 2, { "{n} passages marked", one = "{n} passage marked", count = "n" })
add("tell.marks.s1", 2, { "In {title:in}. What they say is never recorded." })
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
    { "It was {day:on_weekday}, {day:date}, and lasted {read_s:length_for}." },
    { "With {title:with}, {day:on_weekday}, for {read_s:length_for}.", when = "one book", test = one_book })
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
        note = SECOND_DAYS,
        test = function(v) return v.before ~= nil and v.before >= 1 end })
add("tell.quickest.big", 2, { "The shortest read so far" })
add("tell.quickest.s1", 2,
    { "{title:start}. {read_s:length}. Of the {n} books finished here, it took the least time.",
        one = "{title:start}. {read_s:length}. Of the {n} book finished here, it took the least time.", count = "n" })
add("tell.slowstart.big", 15,
    { "A slow start", when = "up to 15,000 words", test = function(v) return not v.is_past_opening end },
    { "Taking your time", when = "after 15,000 words", test = function(v) return v.is_past_opening end })
add("tell.slowstart.s1", 15,
    { "The first chapter of {title:of} took you {days} days. Usually you read that much in {usual_days}.",
        one = "The first chapter of {title:of} took you {days} day. Usually you read that much in {usual_days}.",
        count = "days", note = SECOND_DAYS, when = "the first chapter, usually 2 days or more",
        test = function(v) return v.is_chapter and v.usual_days > 1 end },
    { "The first chapter of {title:of} took you {days} days. Usually you read that much in one.",
        one = "The first chapter of {title:of} took you {days} day. Usually you read that much in one.",
        count = "days", when = "the first chapter, usually one day",
        test = function(v) return v.is_chapter and v.usual_days == 1 end },
    { "Getting this far in {title:in} took you {days} days. Usually it’s {usual_days}.",
        one = "Getting this far in {title:in} took you {days} day. Usually it’s {usual_days}.",
        count = "days", note = SECOND_DAYS, when = "usually 2 days or more",
        test = function(v) return not v.is_chapter and v.usual_days > 1 end },
    { "Getting this far in {title:in} took you {days} days. Usually it’s one.",
        one = "Getting this far in {title:in} took you {days} day. Usually it’s one.",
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
    { "That much of your reading went into {title:object}." },
    { "{title:start} so far. A usual week of yours has about {week_s:rough}.", when = "4 weeks to compare", day = 29,
        test = function(v) return v.week_s ~= nil end })
add("tell.weekago.big", 8, { "A week ago today" })
add("tell.weekago.s1", 8,
    { "You read for {read_s:length_for} that day." },
    { "{read_s:length}, and {pages:number} pages.", one = "{read_s:length}, and {pages:number} page.", count = "pages",
        when = "2 pages or more", test = function(v) return v.pages ~= nil and v.pages >= 2 end },
    { "You were reading {title:object}, for {read_s:length_for}.", when = "one book", test = one_book })
add("tell.rate.big", 3, { "About {n} pages an hour", one = "About {n} page an hour", count = "n" })
add("tell.rate.s1", 3,
    { "That is {title}, as its pages look on your screen." },
    { "In {title:in}, over {pages:number} pages so far.", one = "In {title:in}, over {pages:number} page so far.", count = "pages" })

add("tell.firstpages.big", 15, { "The first pages take longer" })
add("tell.firstpages.s1", 15,
    { "Word for word, about {percent}% longer than the pages after them, in {n} sittings.",
        one = "Word for word, about {percent}% longer than the pages after them, in {n} sitting.", count = "n" },
    { "The first {words:number} words of a sitting took you about {percent}% longer than the next, over {n} sittings.",
        one = "The first {words:number} words of a sitting took you about {percent}% longer than the next, over {n} sitting.",
        count = "n", when = "in languages written with words", test = function(v) return v.words ~= nil end })
add("tell.uncommon.big", 15, { "Uncommon words take their time" })
add("tell.uncommon.s1", 15,
    { "Pages with more of them took you about {percent}% longer, word for word, over {n} sittings.",
        one = "Pages with more of them took you about {percent}% longer, word for word, over {n} sitting.", count = "n" },
    { "For as many words, the pages with more of them took about {percent}% longer. That is from {n} sittings.",
        one = "For as many words, the pages with more of them took about {percent}% longer. That is from {n} sitting.",
        count = "n" })
add("tell.firstdays.big", 29, { "Books begin with a long read" })
add("tell.firstdays.s1", 29,
    { "On your first two days with a book you read about {percent}% more of it than on other days. That is from {n} books.",
        one = "On your first two days with a book you read about {percent}% more of it than on other days. That is from {n} book.",
        count = "n" },
    { "In {n} books, the first two days had about {percent}% more words than the days with them after that.",
        one = "In {n} book, the first two days had about {percent}% more words than the days with it after that.", count = "n" })
add("tell.letters.big", 8, { "Larger letters in one book" })
add("tell.letters.s1", 8,
    { "{title:start}: font size {size}. In {n} other books in the same language it was {most} at most.",
        one = "{title:start}: font size {size}. In {n} other book in the same language it was {most} at most.", count = "n" })
add("tell.nightletters.big", 8, { "Larger letters in the evening" })
add("tell.nightletters.s1", 8,
    { "On {n} days you read in one book before and after {from:hour}. On {k} of them, the letters were larger after.",
        one = "On {n} day you read in one book before and after {from:hour}. On {k} of them, the letters were larger after.",
        count = "n" })
local function takes_much(v) return v.percent ~= nil and v.percent >= 2 end
add("tell.battery.big", 15, { "A tenth of the battery, about {read_s:rough}" })
add("tell.battery.s1", 15,
    { "That is with a book open, worked out from about {used_h} hours of it. Sleep and charging are left out.",
        one = "That is with a book open, worked out from about {used_h} hour of it. Sleep and charging are left out.",
        count = "used_h" },
    { "An hour with a book open takes about {percent}% of the battery, going by about {used_h} hours of it.",
        one = "An hour with a book open takes about {percent}% of the battery, going by about {used_h} hour of it.",
        count = "used_h", when = "2% an hour or more", test = takes_much })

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
add("open.weekend", 15,
    { "You could finish this weekend" },
    { "You’ll likely finish this weekend", when = "likely", test = function(v) return v.is_likely == true end })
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
    { "About {left_s:rough} left. A usual sitting of yours lasts {usual_s:length_for}.", when = "a usual sitting" },
    { "The last chapter, and about {left_s:rough} left.", when = "in the last chapter", test = in_last_chapter })
add("open.where", 2,
    { "To the last page of {title:of}." },
    { "{todo} chapters to go.", one = "{todo} chapter to go.", count = "todo", when = "2 chapters or more",
        test = has_more_chapters },
    { "You are at {percent}%.", when = "1 to 99%", test = under_way },
    { "This is the last chapter.", when = "in the last chapter", test = in_last_chapter })

-- A book that is new here: how long it will take, and how it compares.
add("open.evenings", 15, { "About {days} of your usual evenings", one = "About one of your usual evenings", count = "days" })
add("open.days", 15, { "About {days} of your usual reading days", one = "About one of your usual reading days", count = "days" })
add("open.s_longer", 15, { "Longer sentences than in your last books: about {this} words, not {others}.",
    one = "Longer sentences than in your last books: about {this} word, not {others}.", count = "this" })
add("open.s_rarer", 15, { "More uncommon words than in your last books: about {this} in 100, not {others}." })

-- The cards that the line under the text opens -------------------------------------------------

add("road.finish", 2, { "You’ll finish this chapter around {at:clock}" })
add("road.finish_part", 2, { "You’ll finish this part around {at:clock}", note = "A part of the book that is no chapter, such as a preface." })
add("road.finish_book", 2, { "You’ll reach the end around {at:clock}" })
add("road.next", 2, { "Next chapter" })
add("road.today", 2, { "today" })
add("road.usual_stop", 15, { "You usually stop", note = "In the evening. The value beside it is a time: “around 11:30 pm”." })
add("road.around", 15, { "around {at:clock}" })
add("road.this_chapter", 15, { "This chapter" })
add("road.fits", 15, { "fits before that", note = "Beside “This chapter”, under the time at which the reader usually stops." })
add("until.title", 0, { "Read until…" })
add("until.stop", 0, { "The next good place to stop" })
add("until.chapter", 0, { "The end of this chapter" })
add("until.part", 0, { "The end of this part" })
add("until.book", 0, { "The end" })
add("until.next", 0, { "The end of the next chapter" })
add("until.minutes", 0, { "About 20 minutes from now" })
add("until.none", 0, { "No stop, just the chapter" })

-- All details -------------------------------------------------------------------------------

add("details.title", 0, { "All details" })
add("details.book", 0, { "This book" })
add("details.books", 0, { "Every book" })
add("details.months", 0, { "Month by month" })
add("details.days", 0, { "Day by day" })
add("details.total", 0, { "In total" })
add("details.today", 0, { "Today" })
add("details.elsewhere", 0, { "On other devices" })
add("details.on_other", 0, { "On another device: {title}" })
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
add("details.weekday_date", 0, { "{day:weekday_short}, {day:date}" })
add("details.month", 0, { "{month:month} {year}", note = "The name of a month, over its calendar." })
add("details.time_read", 0, { "Time", note = "All the time spent reading." })
add("details.time_left", 0, { "Time left" })
add("details.about", 0, { "about {left_s:rough}" })
add("details.done", 0, { "Done", ctx = "when the book will be finished", note = "The value beside it is a date." })
add("details.around", 0, { "around {day:date}" })
add("details.fit", 15, { "For you", note = "Beside it: about how many evenings a new book will take this reader." })
add("details.evenings", 15, { "about {days} evenings", one = "about one evening", count = "days" })
add("details.some_days", 15, { "about {days} days", one = "about one day", count = "days" })
add("details.sentence", 15, { "Words in a sentence" })
add("details.uncommon", 15, { "Uncommon words in 100" })
add("details.than", 15, { "{this}, in your last books {others}" })
add("details.finished", 0, { "Finished" })
add("details.beat", 0, { "Your pace through the book" })
add("details.beat_save", 0, { "Save it as a picture" })
add("details.marks", 0, { "Highlights and notes" })
add("details.lookups", 0, { "Words looked up" })
add("details.books_read", 0, { "Books" })
add("details.books_finished", 0, { "Books finished" })
add("details.font_size", 0, { "Font size" })
add("details.battery", 0, { "A tenth of the battery", note = "The value is how long it lasts with a book open." })
add("details.foot", 0, {
    "Counted since {day:date}. A page counts for at most {minutes} minutes, so KOReader’s own statistics can differ.",
    one = "Counted since {day:date}. A page counts for at most {minutes} minute, so KOReader’s own statistics can differ.",
    count = "minutes", fixed = { minutes = math.ceil(constants.defaults.PAUSE_CAP_MAX_S / 60) } })
add("details.nothing", 0, { "Nothing has been recorded about this book." })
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
add("menu.stops", 0, { "Also show good places to stop" })
add("menu.touch", 0, { "Tap or long-press it for more" })
add("menu.opening", 0, { "Show when I’ll finish, when I open a book" })
add("menu.header", 0, { "In KOReader’s top bar" })
add("menu.line_header", 0, { "Time left in the chapter: top bar" })
add("menu.files", 0, { "Show my time on a long press on a book" })
add("menu.history", 0, { "My reading history" })
add("menu.elsewhere", 0, { "Count reading on other devices" })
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
add("action.book", 0, { "Reading profile: this book" })
add("action.sittings", 0, { "Reading profile: my last sittings" })
add("action.save", 0, { "Reading profile: save a copy of my history" })

-- On a long press on a book, in KOReader's file browser and its lists of books.
add("file.new", 0, { "About {left_s:rough} to read at your pace" })
add("file.left", 0, { "About {left_s:rough} left at your pace" })
add("file.done", 0, { "You finished it on {day:date}" })
add("file.known", 0, { "Your history with this book" })
add("file.ask", 0, { "How long will it take me?" })
add("file.evenings", 0, { "That is about {days} evenings of your reading.", one = "That is about one evening of your reading.",
    count = "days" })
add("file.days", 0, { "That is about {days} days of your reading.", one = "That is about one day of your reading.",
    count = "days" })
add("file.rough", 0, { "Estimated from the text in the file and your reading speed." })
add("file.guess", 0, { "This is a first guess. It gets closer as you read on." })
add("file.unknown", 0, { "It isn’t known yet how long this book will take you. Read on for a few days." })
add("bar.on", 0, { "Time left in the chapter: shown" })
add("bar.off", 0, { "Time left in the chapter: hidden" })
add("left.early", 0, { "It’s too early to say how long this book will take. Read on for a few days." })
add("left.not_recorded", 0, { "Your reading isn’t being recorded, so the time left isn’t known." })

-- The line when a book is opened, before any time is known.
add("open.early", 0, { "Getting to know you" })
add("open.early_s", 0, { "After a few days of reading, you’ll see here when you’ll finish." })

-- After the device fell asleep by itself over pages that had become slow. A guess, so "may".
-- After some days without the book. A tap goes there.
add("scene.break", 0, { "This scene began {pages} pages ago", one = "This scene began {pages} page ago", count = "pages" })
add("scene.net", 0, { "A scene began {pages} pages ago", one = "A scene began {pages} page ago", count = "pages",
    note = "There may be a later one: this isn’t certain." })
add("scene.chapter", 0, { "This chapter began {pages} pages ago", one = "This chapter began {pages} page ago", count = "pages" })
add("scene.s1", 0, { "Tap here to start from there." })
add("doze.big", 0, { "You may have drifted off around page {page:label}", note = "The reader seems to have fallen asleep while reading." })
add("doze.s1", 0, { "Tap here to go back to it." })

-- On a home screen of another plugin.
add("home.learning", 0, { "Learning how you read" })
add("home.learning_s", 0, { "Your first line will be here once you have read a little." })
add("home.open", 0, { "How do you read?", note = "Stands there after KOReader has started, until the history is loaded." })
add("home.open_s", 0, { "Tap to open your profile." })
add("home.continue", 0, { "Reading profile: continue" })
add("home.continue_label", 0, { "Continue", note = "Above the book that was read last. A tap opens it." })
add("home.open_book", 0, { "Open your book" })
add("home.chapter", 0, { "{left_s:length} to the end of the chapter" })
add("home.fits", 0, { "Fits before you usually stop, around {at:clock}." })
local function has_day(v) return v.day ~= nil and not v.soon and not v.weekend end
local function is_soon(v) return v.day ~= nil and v.soon == true and not v.weekend end
add("home.whole", 0, { "About {left_s:rough} left in the book." })
add("home.finish", 0,
    { "Done around {day:date}.", when = "later than tomorrow", test = has_day },
    { "Done in a day or two.", when = "today or tomorrow", test = is_soon },
    { "You could finish this weekend.", when = "this weekend", test = function(v) return v.weekend == "could" end },
    { "You’ll likely finish this weekend.", when = "likely this weekend", test = function(v) return v.weekend == "likely" end })
add("home.your_week", 0, { "Reading profile: your week" })
add("home.week_none", 0, { "Nothing read in the last 7 days" })
add("home.seven", 0,
    { "In the last 7 days." },
    { "In the last 7 days, {today_s:length} of it today.", when = "read today, and before",
        test = function(v) return v.today_s >= 60 and v.read_s - v.today_s >= 60 end })
add("home.your_shelf", 0, { "Reading profile: your shelf" })
add("label.shelf", 0, { "Your shelf", note = "Over a drawing of the books read in the last 7 days, standing on a shelf." })
add("home.shelf_book", 0, { "From {from}% to {to}%", note = "Large letters, under a book's title: how far the reader got in it in the last 7 days." })
add("home.shelf_books", 0, { "{books} books", one = "{books} book", count = "books" })
add("home.shelf_say", 0, { "In the last 7 days." })
add("home.quiz", 0, { "Reading profile: can you guess?" })
add("home.quiz_label", 0, { "Can you guess?", note = "Above one question a day about the reader's own reading, with three answers to choose from." })
add("home.quiz_tap", 0, { "Tap your guess." })
add("home.quiz_month", 0, { "In the last 4 weeks." })
add("home.quiz_quarter", 0, { "In the last 3 months." })
add("quiz.weekday", 0, { "Which day do you read the most?", note = "The answers are days of the week." })
add("quiz.band", 0, { "When do you read the most?", note = "The answers are parts of the day." })
add("quiz.longest_day", 0, { "When was your longest day of reading?", note = "The answers are dates." })
add("quiz.most_book", 0, { "Which book got the most of your time?" })
add("quiz.most_days", 0, { "Which book did you pick up on the most days?" })
add("quiz.fastest", 0, { "Which book do you read the fastest?" })
add("quiz.lookups", 0, { "In which book did you look up the most words?" })
add("quiz.sitting", 0, { "How long do you usually read in one go?" })
add("quiz.longest_sitting", 0, { "How long was your longest sitting?" })
add("quiz.book_time", 0, { "How long have you spent with this book?", note = "The title of the book stands below." })
add("quiz.reading_days", 0, { "On how many days did you read?", note = "The answers are numbers." })
add("quiz.pages_hour", 0, { "How many pages do you read in an hour?", note = "The answers are numbers." })
add("home.guess", 0, { "This is a first guess." })
add("home.no_book", 0, { "The time left will be here" })
add("home.no_book_s", 0, { "Once you have read a little in an EPUB." })
add("home.headline", 0, { "Headline" })
add("home.sentence", 0, { "Sentence" })

add("ask.cancel", 0, { "Cancel" })
add("ask.copy_first", 0, { "Copy first", note = "Copy the history to a file before deleting it." })
add("ask.delete", 0, { "Delete" })
add("ask.stop", 0, { "Stop" })
add("ask.ok", 0, { "OK" })
add("ask.no_header", 0, { "KOReader’s top bar can’t be seen here, and the time left in the chapter is in it. In books such as EPUB it is called “Alt status bar”, in the menu at the bottom of the page. PDF files and continuous view have none." })
add("ask.not_now", 0, { "Not now" })
add("ask.show", 0, { "Show" })
add("ask.delete_all", 0, { "Delete your whole reading history, and what was learned about your speed? Your profile starts again. This can’t be undone." })
add("ask.delete_book", 0,
    { "Delete what was recorded about {title:in}? {read_s:length} on {days} days. This can’t be undone.",
        one = "Delete what was recorded about {title:in}? {read_s:length} on one day. This can’t be undone.", count = "days",
        when = "read on 1 day", test = function(v) return v.days >= 1 end },
    { "Delete what was recorded about {title:in}? This can’t be undone.", when = "no reading day",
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

-- In place of a title. English needs one form, other languages one for each way it is used.
-- For translators: {title} in quotation marks stays as it is, these words may change.
local USES = {
    { "", nil, "As the subject of a sentence" },
    { "_object", "what you read", "After words such as “you finished”, “you began”" },
    { "_of", "of", "After “of”" },
    { "_with", "with", "After “with”" },
    { "_in", "in", "After “in” and “about”" },
}
for _, use in ipairs(USES) do
    add("title.none" .. use[1], 0, { "this book", ctx = use[2],
        note = use[3] .. ", in place of the title of the open book." })
end
add("title.start", 0, { "This book", note = "At the start of a sentence, in place of a title." })
for _, use in ipairs(USES) do
    add("title.unnamed" .. use[1], 0, { "a book without a title", ctx = use[2],
        note = use[3] .. ", for a book that isn’t open." })
end
add("title.unnamed_start", 0, { "A book without a title", note = "At the start of a sentence, for a book that isn’t open." })
add("title.other", 0, { "another book", note = "In place of the second title of a sentence, and alone in a list." })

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

-- Keeps a number and its unit on one line. Translators never see it: they write spaces.
local NBSP = "\194\160"
local MAX_TITLE = 60

--[[
The words that values are made of: { text, one, count = "n", ctx, note }. Whatever the
functions below look up is in here, or translators would never get it.
]]
phrases.pieces = {}
local PIECES = {}
local function piece(name, item)
    if item.one then item.count = "n" end
    phrases.pieces[#phrases.pieces + 1] = item
    PIECES[name] = item
end

-- The ctx of each kind of length.
local LENGTHS = { length = "", length_for = "for how long", length_about = "about" }
for _, use in ipairs({ { "", "Alone: “2 hours, on 4 days”." },
    { "for how long", "After “for” or “lasts”: “You read for 2 hours”." }, { "about", "After “about”: “About 2 hours left”." } }) do
    local ctx, note = use[1], use[2]
    local context = ctx ~= "" and ctx or nil
    piece("minutes" .. ctx, { "{n} minutes", one = "{n} minute", ctx = context, note = note })
    piece("hours" .. ctx, { "{n} hours", one = "{n} hour", ctx = context, note = note })
end
local HALF = "{n} is the whole number before “and a half”, and the plural form is chosen by it."
piece("half_hours", { "{n} and a half hours", one = "{n} and a half hours", ctx = "about",
    note = "After “about”. " .. HALF })
piece("hours_minutes", { "{hours} {minutes}", note = "“1 hour 48 minutes”. Both parts come with their words." })
piece("weeks", { "{n} weeks", one = "{n} week", ctx = "about", note = "After “about”." })
piece("half_weeks", { "{n} and a half weeks", one = "{n} and a half weeks", ctx = "about",
    note = "After “about”. " .. HALF })
piece("more_weeks", { "{n} more weeks", one = "{n} more week",
    note = "At the start of “3 more weeks like your usual ones would finish it”." })
piece("half_more_weeks", { "{n} and a half more weeks", one = "{n} and a half more weeks", note = HALF })
piece("days", { "{n} days", one = "{n} day", note = "Only used where a translation has {name:days}." })
piece("chapters", { "{n} chapters", one = "{n} chapter", note = "Only used where a translation has {name:chapters}." })
local SHORT = "Beside a word in a list: short."
piece("s", { "{s} s", note = "Seconds. " .. SHORT })
piece("min", { "{m} min", note = "Minutes. " .. SHORT })
piece("min_s", { "{m} min {s} s", note = "Minutes and seconds. " .. SHORT })
piece("h", { "{h} h", note = "Hours. " .. SHORT })
piece("h_min", { "{h} h {m} min", note = "Hours and minutes. " .. SHORT })
local DATE = "A date inside a sentence or alone, {d} is the day of the month, {month} its name."
local FIRST = "The same for the 1st of a month: “1er janvier” in French. Most languages write what they write for the other days."
piece("date", { "{d} {month}", note = DATE })
piece("date_first", { "{d} {month}", ctx = "first of the month", note = FIRST })
piece("date_year", { "{d} {month} {year}", note = DATE })
piece("date_year_first", { "{d} {month} {year}", ctx = "first of the month", note = FIRST })
piece("time", { "{h}:{m}", note = "A time of the day in a sentence, with 24 hours. {m} always has two digits. "
    .. "Add a word if one belongs there: “{h}:{m} Uhr” in German." })
piece("am", { "{time} am", note = "A time before noon, with 12 hours and minutes: “9:40 am”." })
piece("pm", { "{time} pm", note = "A time after noon, with 12 hours and minutes: “9:40 pm”." })
-- Whole hours, in the parts of the day that languages have words for.
local HOURS = "A whole hour, with 12 hours, after words such as “after” and “between”. Say it as people do: “9 Uhr abends” in German. "
for name, part in pairs({ night = { "am", "1 to 3 at night", "3 am" }, dawn = { "am", "4 and 5 in the morning", "5 am" },
        morning = { "am", "6 to 11 in the morning", "9 am" },
        afternoon = { "pm", "1 to 3 in the afternoon", "3 pm" }, late = { "pm", "4 and 5 in the afternoon", "5 pm" }, dusk = { "pm", "6 and 7 in the evening", "7 pm" },
        evening = { "pm", "8 to 11 in the evening", "9 pm" } }) do
    PIECES[name] = { "{h} " .. part[1], ctx = "12-hour clock, " .. part[2], note = HOURS .. "Here: “" .. part[3] .. "”." }
end
for _, name in ipairs({ "night", "dawn", "morning", "afternoon", "late", "dusk", "evening" }) do piece(name, PIECES[name]) end
piece("midnight", { "12 am", ctx = "12-hour clock, midnight", note = HOURS .. "A word such as “midnight” is fine, too." })
piece("noon", { "12 pm", ctx = "12-hour clock, noon", note = HOURS .. "A word such as “noon” is fine, too." })
piece("thousands", { "{thousands},{rest}", note = "Change only the sign between the two." })
piece("quoted", { "“{title}”", note = "The quotation marks of your language, round the title of a book." })
for _, name in ipairs(MONTHS) do piece(name, { name, note = "A month in a date: “6 December”." }) end
for _, name in ipairs(MONTHS) do
    piece(name .. "alone", { name, ctx = "alone", note = "A month over its calendar: “December 2026”." })
end
for i, name in ipairs(WEEKDAYS) do
    piece(name, { name, note = "In the middle of a sentence, or with a date: “Sunday, 6 December”." })
    piece(name .. "start", { name, ctx = "start of a sentence", note = "“Sunday had the most.”" })
    piece(ON_WEEKDAYS[i], { ON_WEEKDAYS[i], note = "In the middle or at the end of a sentence." })
    piece(START_WEEKDAYS[i], { START_WEEKDAYS[i], note = "At the start of a sentence." })
end
for _, name in ipairs(SHORT_WEEKDAYS) do
    piece(name, { name, note = "Over a calendar and beside a chart: 2 or 3 letters, 4 at most." })
end
local by_lang, langs = {}, {}
for _, name in pairs(LANGUAGES) do
    if not by_lang[name] then by_lang[name], langs[#langs + 1] = true, name end
end
table.sort(langs)
for _, name in ipairs(langs) do
    piece("in " .. name, { "in " .. name, note = "The language of a book: “230 words a minute in " .. name .. "”." })
end
for _, book in ipairs(phrases.known) do
    piece(book[1], { book[1], note = "A well-known book, by the title it is known by in your language. Without quotation marks." })
end

-- For readingprofile_style, which breaks the lines there.
local BREAK = "\226\128\139"

-- Set when a text had no translation. A sentence is then made again, all in English.
local missed

local function look_up(env, item, n)
    if env and env.find then
        local text = env.find(item.ctx, item[1], item.one, n)
        -- "|" is where a headline may break. It is a sign without width from here on, and
        -- only for those who ask for it.
        if text then return (text:gsub("|", env.breaks and BREAK or "")) end
        missed = true
    elseif item.one and env and env.ngettext then
        return env.ngettext(item.one, item[1], n)
    elseif not item.one and env and env.gettext then
        return env.gettext(item[1])
    end
    return item.one and n == 1 and item.one or item[1]
end

local function word(env, name, n) return look_up(env, PIECES[name], n) end

local function round(x) return math.floor(x + 0.5) end

-- Puts plain values into a piece.
local function put(template, values)
    return (template:gsub("{(%w+)}", function(name) return tostring(values[name] or "") end))
end

-- "{n} minutes": the first space after a number doesn't break.
local function firm(template) return (template:gsub("({%w+}) ([^{])", "%1" .. NBSP .. "%2")) end
local function all_firm(template) return (template:gsub(" ", NBSP)) end

local function counted(env, name, n) return put(firm(word(env, name, n)), { n = n }) end

-- "3 and a half hours" is a text of its own: in other languages the word after a half
-- isn't the one after 3.
local function halves(env, whole_name, half_name, n)
    local whole = math.floor(n)
    if n == whole then return counted(env, whole_name, whole) end
    return put((word(env, half_name, whole):gsub("^(.*) ", "%1" .. NBSP)), { n = whole })
end

function phrases.length(s, env, ctx)
    ctx = ctx or ""
    local minutes = math.max(1, round(s / 60))
    local hours = math.floor(minutes / 60)
    if hours == 0 then return counted(env, "minutes" .. ctx, minutes) end
    if minutes % 60 == 0 then return counted(env, "hours" .. ctx, hours) end
    return put(word(env, "hours_minutes"), { hours = counted(env, "hours" .. ctx, hours),
        minutes = counted(env, "minutes" .. ctx, minutes % 60) })
end

-- 5 minutes under an hour, then half hours, from 10 hours on whole ones.
function phrases.rough(s, env)
    local minutes = math.max(5, 5 * round(s / 300))
    if minutes < 60 then return counted(env, "minutesabout", minutes) end
    local half_hours = math.max(2, round(s / 1800))
    local hours = (half_hours % 2 == 0 or half_hours > 20) and round(s >= 36000 and s / 3600 or half_hours / 2)
        or half_hours / 2
    return halves(env, "hoursabout", "half_hours", hours)
end

function phrases.short(s, env)
    local function short(name, values) return put(firm(word(env, name)), values) end
    if s < 600 then
        local whole = round(s)
        if whole < 60 then return short("s", { s = whole }) end
        if whole % 60 == 0 then return short("min", { m = whole / 60 }) end
        return short("min_s", { m = math.floor(whole / 60), s = whole % 60 })
    end
    local minutes = round(s / 60)
    if minutes < 60 then return short("min", { m = minutes }) end
    if minutes % 60 == 0 then return short("h", { h = minutes / 60 }) end
    return short("h_min", { h = math.floor(minutes / 60), m = minutes % 60 })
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

function phrases.weekday_short(day, env) return word(env, SHORT_WEEKDAYS[phrases.weekday(day)]) end

function phrases.date(day, env)
    local year, month, d = phrases.civil(day)
    local name = (env and env.today and phrases.civil(env.today) ~= year and "date_year" or "date")
        .. (d == 1 and "_first" or "")
    local template = word(env, name):gsub("({d}[^ {]*) ", "%1" .. NBSP)
    return put(template, { d = d, month = word(env, MONTHS[month]), year = year })
end

-- in_sentence: with the word that belongs there, "21:40 Uhr".
function phrases.clock(min, env, whole, in_sentence)
    min = math.floor(min) % 1440
    local h, m = math.floor(min / 60), min % 60
    if env and env.is_24h then
        local digits = string.format("%02d", m)
        if not in_sentence then return h .. ":" .. digits end
        return put(all_firm(word(env, "time")), { h = h, m = digits })
    end
    local hour = (h + 11) % 12 + 1
    if whole then
        local part = h == 0 and "midnight" or h < 4 and "night" or h < 6 and "dawn" or h < 12 and "morning" or h == 12 and "noon"
            or h < 16 and "afternoon" or h < 18 and "late" or h < 20 and "dusk" or "evening"
        return put(all_firm(word(env, part)), { h = hour })
    end
    return put(all_firm(word(env, h < 12 and "am" or "pm")), { time = string.format("%d:%02d", hour, m) })
end

function phrases.number(n, env)
    local text = string.format("%d", round(n))
    local first = (#text - 1) % 3 + 1
    local out = text:sub(1, first)
    for at = first + 1, #text, 3 do
        out = put(all_firm(word(env, "thousands")), { thousands = out, rest = text:sub(at, at + 2) })
    end
    return out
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

local NO_TITLE = { title = "title.none", object = "title.none_object", of = "title.none_of", with = "title.none_with",
    ["in"] = "title.none_in", start = "title.start", other = "title.other" }
-- For a book that isn't the open one.
local UNNAMED = { title = "title.unnamed", object = "title.unnamed_object", of = "title.unnamed_of",
    with = "title.unnamed_with", ["in"] = "title.unnamed_in", start = "title.unnamed_start", other = "title.other" }

local function quoted(title, env) return put(all_firm(word(env, "quoted")), { title = title }) end

local function length_as(ctx) return function(s, env) return phrases.length(s, env, ctx) end end
local function day_as(names, more)
    return function(day, env) return word(env, names[phrases.weekday(day)] .. (more or "")) end
end
local function counted_as(name) return function(n, env) return counted(env, name, n) end end

local FORMAT = {
    length = length_as(LENGTHS.length), length_for = length_as(LENGTHS.length_for),
    length_about = length_as(LENGTHS.length_about),
    rough = phrases.rough, short = phrases.short, date = phrases.date, number = phrases.number,
    clock = function(min, env) return phrases.clock(min, env, false, true) end,
    hour = function(hour, env) return phrases.clock(hour * 60, env, true, true) end,
    month = function(month, env) return word(env, MONTHS[month] .. "alone") end,
    weekday = day_as(WEEKDAYS), weekday_start = day_as(WEEKDAYS, "start"), on_weekday = day_as(ON_WEEKDAYS),
    start_weekday = day_as(START_WEEKDAYS), weekday_short = phrases.weekday_short,
    in_lang = function(lang, env) return word(env, "in " .. LANGUAGES[lang]) end,
    known = function(title, env) return quoted(word(env, title), env) end,
    -- A page of a printed book may be “xiv”.
    label = function(label) return title_text(tostring(label)) end,
    weeks = function(n, env) return halves(env, "weeks", "half_weeks", n) end,
    more_weeks = function(n, env) return halves(env, "more_weeks", "half_more_weeks", n) end,
    days = counted_as("days"), chapters = counted_as("chapters"), hours = counted_as("hours"),
}

function phrases.as(kind, value, env) return FORMAT[kind](value, env) end

-- Kinds of one family say the same value in other words.
local FAMILY = { plain = "number", number = "number", days = "number", chapters = "number", hours = "number",
    weeks = "weeks", more_weeks = "weeks", length = "length", length_for = "length", length_about = "length",
    rough = "rough", short = "short", date = "day", clock = "clock", hour = "hour", month = "month",
    in_lang = "in_lang", known = "known", other = "other", label = "label" }
for _, kind in ipairs({ "weekday", "weekday_start", "on_weekday", "start_weekday", "weekday_short" }) do
    FAMILY[kind] = "day"
end
for _, kind in ipairs({ "title", "object", "of", "with", "in", "start" }) do FAMILY[kind] = "title" end

local function kind_of(name, kind)
    if kind == "" then return name == "title" and "title" or "plain" end
    return kind
end

local function is_usable(value, kind)
    if NO_TITLE[kind] then return true end
    if kind == "in_lang" then return LANGUAGES[value] ~= nil end
    if kind == "known" then return value ~= nil and KNOWN[value] == true end
    if kind == "month" then return MONTHS[value] ~= nil end
    if kind == "label" and type(value) == "string" then return value ~= "" end
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local PLACE = "{([%w_]+):?([%a_]*)}"

function phrases.kinds_problem(text, translation)
    local families = {}
    for name, kind in text:gmatch(PLACE) do families[name] = FAMILY[kind_of(name, kind)] end
    for name, kind in translation:gmatch(PLACE) do
        kind = kind_of(name, kind)
        if not families[name] then return "{" .. name .. "} isn't in the original" end
        if not FAMILY[kind] then return "there is no kind :" .. kind end
        if FAMILY[kind] ~= families[name] then return "{" .. name .. "} can't be written as :" .. kind end
    end
    if translation:gsub(PLACE, ""):find("[{}]") then return "a { or } too many, or a space inside them" end
    return nil
end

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

-- What ends a sentence, in scripts whose texts can hold a title of their own.
local STOPS = { ".", "。", "।", "۔", "։", "።" }
local ENDS = { ".", "!", "?", "…", "。", "！", "？", "؟" }

local function ends_itself(title)
    for _, sign in ipairs(ENDS) do
        if title:sub(-#sign) == sign then return true end
    end
    return false
end

local function a_title(value, kind, stop, env)
    local title = type(value) == "string" and not (env and env.no_titles) and title_text(value) or ""
    if title == "" then
        return look_up(env, by_key[(value == false and UNNAMED or NO_TITLE)[kind]][1]) .. stop
    end
    if kind ~= "start" or stop == "" then return quoted(title, env) .. stop end
    -- A sentence of its own. It may end with a mark: no full stop after "Who is there?".
    return title .. (ends_itself(title) and "" or stop)
end

-- Nothing in it but a value.
local function is_bare(text) return text:find("^{[^{}]*}$") ~= nil end
phrases.is_bare = is_bare

-- Chinese and Japanese signs, not Korean ones: Korean has spaces between words.
local HAN = "[\227-\233][\128-\191][\128-\191]"

local function fill(item, values, env)
    local n = item.count and math.floor(values[item.count])
    local template = is_bare(item[1]) and item[1] or look_up(env, item, n)
    if template ~= item[1] and template ~= item.one and phrases.kinds_problem(item[1], template) then
        missed = true
        template = item[1]
    end
    local out, at = {}, 1
    while true do
        local from, to, name, kind = template:find(PLACE, at)
        if not from then break end
        out[#out + 1] = template:sub(at, from - 1)
        at = to + 1
        kind = kind_of(name, kind)
        local value = values[name]
        if NO_TITLE[kind] then
            local stop = ""
            for _, sign in ipairs(STOPS) do
                if template:sub(at, at + #sign - 1) == sign then stop = sign end
            end
            at = at + #stop
            out[#out + 1] = a_title(value, kind, stop, env)
        elseif is_usable(value, kind) then
            local text = FORMAT[kind] and FORMAT[kind](value, env) or tostring(value)
            -- Chinese has spaces round "21:00", but not round "晚上 9 点".
            if kind == "hour" or kind == "clock" then
                if text:find("^" .. HAN) then out[#out] = out[#out]:gsub("(" .. HAN .. ") $", "%1") end
                if text:find(HAN .. "$") and template:find("^ " .. HAN, at) then at = at + 1 end
            end
            out[#out + 1] = text
        end
    end
    out[#out + 1] = template:sub(at)
    return table.concat(out)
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
    missed = false
    local text = fill(item, values, env)
    if not missed then return text end
    text = fill(item, values, { is_24h = env.is_24h, today = env.today, no_titles = env.no_titles })
    return env.untranslated and env.untranslated(text) or text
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
