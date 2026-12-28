-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Every number that testing may change, in one place. Pure: no KOReader imports.

    local constants = require("readingprofile_constants")
    constants.defaults                          the values below
    constants.with({ SITTING_GAP_S = 900 })     a full copy with some changed

Modules take the table as their last, optional argument, named C, and fall
back to constants.defaults. How and where: docs/contracts.md, "Constants".

Names end in their unit: _S seconds, _MS milliseconds, _WPM units a minute,
_WORDS reading units. A "unit" is a word, or a character in scripts written
without spaces (docs/contracts.md, "Reading unit").
]]

local defaults = {
    -- Sorting pages -----------------------------------------------------------

    -- Time away that ends a sitting.
    SITTING_GAP_S = 600,
    -- Pause cap: min(PAUSE_CAP_MAX_S, PAUSE_CAP_FACTOR x expected time), but at
    -- least PAUSE_CAP_FLOOR_FACTOR x expected time.
    PAUSE_CAP_MAX_S = 300,
    PAUSE_CAP_FACTOR = 4,
    PAUSE_CAP_FLOOR_FACTOR = 2,
    -- While learning, the cap allows for a reader as slow as this.
    LEARNING_SLOW_WPM = 80,
    -- Uncertain page: untouched before sleep for more than
    -- max(UNCERTAIN_MIN_S, UNCERTAIN_FACTOR x time still expected on the page).
    UNCERTAIN_MIN_S = 60,
    UNCERTAIN_FACTOR = 3,
    -- How much an uncertain page teaches, against 1 for a read page.
    UNCERTAIN_WEIGHT = 0.1,
    -- Faster than this is flipping, not reading.
    MAX_READING_WPM = 900,
    MAX_READING_CPM = 2500,
    -- Fixed cost of one page turn.
    TURN_COST_S = 1,
    -- Input this shortly before a sleep belongs to the sleep itself: KOReader
    -- reports the button or cover as input just before it sends Suspend.
    SLEEP_INPUT_GUARD_S = 2,

    -- Speed model -------------------------------------------------------------

    -- The first book ever starts here.
    FIRST_SPEED_WPM = 240,
    -- A new book starts from the reader's usual speed; that start is worth
    -- this many words of evidence.
    NEW_BOOK_PRIOR_WORDS = 2000,
    -- "Learning your reading speed" until both are reached, once per install.
    LEARNING_WORDS = 1000,
    LEARNING_TURNS = 5,
    -- Spread (standard deviation of log seconds per unit) of one page of
    -- SPEED_NOISE_WORDS; it shrinks with the square root of the units.
    SPEED_NOISE_SD = 0.35,
    SPEED_NOISE_WORDS = 250,
    -- How unsure FIRST_SPEED_WPM is, on the same log scale.
    FIRST_SPEED_SD = 0.4,
    -- How far the reader's level drifts per 1,000 units, on the log scale.
    SPEED_DRIFT_SD = 0.02,
    -- Observations further off than this many deviations are down-weighted.
    SPEED_OUTLIER_SD = 2.5,
    -- A page further off than this many deviations of the reader's own scatter is odd: left
    -- open or skimmed. It teaches nothing until this many units of slow ones, or of fast
    -- ones, came in a row; at twice as many a page counts in full.
    ODD_PAGE_SD = 2.25,
    ODD_SLOW_WORDS = 1000,
    ODD_FAST_WORDS = 10000,
    -- Half-width of low_s..high_s in standard deviations, set to hold about 80% of the simulated readings.
    RANGE_SD = 1.55,
    -- Share of each new error that goes into the learned lateness.
    LATENESS_RATE = 0.03,

    -- The line -----------------------------------------------------------------

    -- Beyond both of these the time is said roughly: high_s against low_s, and the
    -- seconds between them.
    ROUGH_RATIO = 1.5,
    ROUGH_S = 900,
    -- high_s against low_s from which there is no time at all, only "learning".
    UNKNOWN_RATIO = 3,

    -- Recorder and store ------------------------------------------------------

    -- Page views between two flushes.
    FLUSH_EVERY_VIEWS = 20,
    -- Page views summed up in one perf row of each kind.
    PERF_EVERY_VIEWS = 20,
    -- Rows kept in memory while the database can't be written.
    BUFFER_MAX_ROWS = 1000,
    -- Wall clock against boot clock: a larger difference is a clock_jump.
    CLOCK_JUMP_S = 60,
    -- Counting one page may take this long before it is deferred.
    COUNT_BUDGET_MS = 50,
    -- Longest slice of background work after a page turn.
    SLICE_MS = 50,
    -- A good place to stop is only worth a word if the chapter goes on for so long after it.
    STOP_REST_S = 600,
    -- The recorder switches itself off after this many errors in a row.
    MAX_ERRORS = 5,

    -- Profile page (docs/contracts-profile.md) ---------------------------------

    -- A sitting, and a day, count from this much reading time.
    PROFILE_MIN_SITTING_S = 120,
    PROFILE_MIN_DAY_S = 120,
    -- Settled speed: this many units read, and a range no wider than this share.
    PROFILE_SPEED_MIN_UNITS = 10000,
    PROFILE_SPEED_SPREAD = 0.35,
    -- Chapter times that must have been checked before the page speaks of them.
    PROFILE_MIN_PROMISES = 5,
    -- What the running sums keep: days one by one, sittings one by one, chapter times.
    PROFILE_KEEP_DAYS = 400,
    PROFILE_KEEP_SITTINGS_DAYS = 100,
    PROFILE_KEEP_PROMISES = 30,
    -- Local hours at which the parts of the day begin.
    BAND_MORNING_H = 4,
    BAND_MIDDAY_H = 11,
    BAND_EVENING_H = 18,
    BAND_NIGHT_H = 21,
    -- The number of the week, and until how many baseline days it is young.
    FORM_MIN_DAYS = 14,
    FORM_MIN_READING_DAYS = 5,
    FORM_YOUNG_DAYS = 21,
    -- A finish date is shown only this many days ahead: further off it is mostly wrong.
    FINISH_SHOW_DAYS = 7,
    -- Reader type: history needed, least score, lead, days until it may change.
    TYPE_MIN_DAYS = 28,
    TYPE_MIN_READING_DAYS = 10,
    TYPE_MIN = 0.3,
    TYPE_LEAD = 0.15,
    TYPE_HOLD_DAYS = 30,
    -- Days before a telling may come again.
    TELL_REPEAT_DAYS = 14,
    -- A full line of sittings: the longest day in this many days, at least this.
    SCALE_DAYS = 63,
    SCALE_MIN_S = 1800,
    -- Days without this book after which the opening line says where the scene began.
    SCENE_AWAY_DAYS = 3,
    -- "You may have drifted off": the last page views that are looked at, how near the time
    -- untouched must be to the sleep timer, how long ago the device must have fallen asleep.
    DOZE_VIEWS = 150,
    -- A lock screen clock comes about 15 seconds before the timer.
    DOZE_TIMER_OFF_S = 20,
    DOZE_AWAY_S = 3600,
    -- Pages of this book needed to know the reader's pace; words a page needs to count.
    DOZE_KNOWN_PAGES = 20,
    DOZE_PAGE_UNITS = 60,
    -- The slow pages: how many, and so many of the same sitting before them. How many times
    -- slower on average, the most that one page can add, and how far beyond the usual
    -- differences (standard errors, of a spread of at least so much).
    DOZE_LEAST_PAGES = 3,
    DOZE_MOST_PAGES = 15,
    DOZE_PAGES_BEFORE = 3,
    DOZE_TIMES = 1.5,
    DOZE_MOST_TIMES = 3,
    DOZE_SURE = 4,
    DOZE_LEAST_SPREAD = 0.15,
    -- The heartbeat of a book, in 40 parts. A part is known with so many words, and this share
    -- of what a usual one has; the picture needs so many known parts, and pages.
    BEAT_PART_UNITS = 60,
    BEAT_PART_SHARE = 0.25,
    BEAT_LEAST_KNOWN = 20,
    BEAT_LEAST_PAGES = 10,
    -- Of a page that took this many times longer or shorter than usual the time says nothing.
    BEAT_FAR_OFF = 3,
    -- The fastest stretch: parts and pages that must be known, its length in parts, how many
    -- times faster than the rest, and how far beyond chance (standard errors, of a spread of
    -- at least so much). High, as it is the best of some 300 stretches.
    BEAT_FAST_KNOWN = 24,
    BEAT_FAST_PAGES = 80,
    BEAT_FAST_LEAST = 3,
    BEAT_FAST_MOST = 10,
    BEAT_FAST_TIMES = 1.2,
    BEAT_SURE = 5,
    BEAT_LEAST_NOISE = 0.05,
    -- The longest sitting: seconds at least, and the share of the book it went through.
    BEAT_LONG_S = 1800,
    BEAT_LONG_LEAST = 0.05,
    BEAT_LONG_MOST = 0.7,

    -- A book that is new here (docs/contracts-profile.md) --------------------------

    -- Pages of it that are counted, spread over its story.
    FIT_PAGES = 32,
    -- Days looked at for a usual evening, and reading days needed among them.
    FIT_DAYS = 28,
    FIT_READING_DAYS = 7,
    -- From this share of the reading time on, a reading day is called an evening.
    FIT_EVENING_SHARE = 0.67,
    -- Earlier books in its language to compare with: at least, at most, and the units read in each.
    FIT_BOOKS = 3,
    FIT_MOST_BOOKS = 5,
    FIT_BOOK_UNITS = 5000,
    -- Longer sentences, or more uncommon words: than each of them, and by this factor than the
    -- one in the middle.
    FIT_LONGER = 1.2,
    FIT_RARER = 1.25,
    FIT_OVER_EACH = 1.05,
    -- More evenings than this are not worth a number.
    FIT_MOST_DAYS = 100,

    -- Tonight ------------------------------------------------------------------------

    -- Days looked at, evenings needed among them, and the most minutes that the middle half of
    -- their ends may be apart.
    TONIGHT_DAYS = 28,
    TONIGHT_EVENINGS = 10,
    TONIGHT_SPREAD_MIN = 60,
    -- Further from the usual end than this, nothing is said yet.
    TONIGHT_AHEAD_MIN = 240,
    -- A chapter fits if it would still fit when it took so many times longer, on this share of
    -- the evenings that lasted at least until now, and there have to be so many of those.
    TONIGHT_LONGER = 1.35,
    TONIGHT_SHARE = 0.85,
    TONIGHT_LASTING = 5,
}

local function unknown(_, name)
    error("unknown constant: " .. tostring(name), 2)
end

local guard = { __index = unknown, __newindex = unknown }
setmetatable(defaults, guard)

local constants = { defaults = defaults }

-- A full copy of the defaults with `overrides` (name = number) applied.
-- Raises an error for an unknown name or a value that isn't a finite number.
function constants.with(overrides)
    local copy = {}
    for name, value in pairs(defaults) do copy[name] = value end
    for name, value in pairs(overrides or {}) do
        if rawget(defaults, name) == nil then unknown(nil, name) end
        if type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then
            error("constant " .. name .. " must be a finite number", 2)
        end
        copy[name] = value
    end
    return setmetatable(copy, guard)
end

return constants
