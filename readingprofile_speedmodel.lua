-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
How fast this reader reads: a small robust Kalman filter.
Pure: no KOReader imports, no clock.

    m, discarded = speedmodel.new(state, params, C)
    m:update(obs)                          obs from classify.observation
    m:set_language(book_id, lang)          before the book's first use; nil = unknown
    m:predict(book_id, words, pages) -> { mid_s, low_s, high_s }
    m:expected_page_s(book_id, words) -> seconds
    m:clean_wpm(book_id) -> wpm, low, high
    m:learning(book_id) -> boolean
    m:state() -> table
    speedmodel.check(params) -> true | nil, err

"Words" are reading units. The shape of a model: docs/contracts.md.

What it believes. A pace is the logarithm of seconds per word, so that "20%
slower" is the same step for everyone. Every belief is a mean and a variance.

    usual    the reader's usual pace in one language: usual, usual_var
    a book   its pace = own + follows * usual, give or take a spread (var)

A new book has own = 0 and follows = 1: it is read at the usual pace. Each page
moves weight from `follows` to `own`, until the book stands on its own feet.
Because the book is stored relative to the usual pace, a book read in between
moves this one only as far as this one still leans on the usual pace. Each book
also keeps `trend`, the running average of its recent errors: far from 0 means
that the pace has changed, and the filter listens more to new pages.

Every language has its own usual pace and is learned on its own: a "group" in the
code. Books without a language share the group NONE. Reading in one group leaves
the others exactly as they are. That goes for `late` too: the same pauses are a
smaller share of the time where pages take longer.

An odd page is far from the book's pace and from the usual one, by this reader's
own scatter. It was left open or skimmed, or the book really is another one, and
one page can't tell which. So odd pages teach nothing until enough of them came in a
row, all slow or all fast. Then the book gives up the pace it had and takes theirs.
Until then the range reaches as far as they do. A page that is as expected takes two
odd ones back. Slow books are common, so slow pages are believed soon; nobody
suddenly reads twice as fast, so fast ones hardly ever.

What it learns from its own errors, as running averages:

    noise    how much single pages scatter around the pace (squared, log scale)
    late     how much time goes into pauses, as a share of the clean time. Only
             what the filter left out: a change of pace is not lateness
    spread   how much page times vary around both (squared, for a page of
             SPEED_NOISE_WORDS)

Clean speed is the pace alone. Session pace is the clean pace times 1 + late.
]]

local constants = require("readingprofile_constants")

local speedmodel = { NAME = "speed", VERSION = "speed-2" }

local Model = {}
Model.__index = Model

-- Param in a model file = the constant it replaces, and the values the model can
-- work with. The limits are far outside anything sensible, and keep sums finite.
local PARAMS = {
    first_speed_wpm = { "FIRST_SPEED_WPM", 1, 10000 },
    first_speed_sd = { "FIRST_SPEED_SD", 0.001, 3 },
    new_book_prior_words = { "NEW_BOOK_PRIOR_WORDS", 1, 1e6 },
    speed_noise_sd = { "SPEED_NOISE_SD", 0.001, 1 },
    speed_noise_words = { "SPEED_NOISE_WORDS", 10, 10000 },
    speed_drift_sd = { "SPEED_DRIFT_SD", 1e-6, 0.5 },
    speed_outlier_sd = { "SPEED_OUTLIER_SD", 0.1, 100 },
    range_sd = { "RANGE_SD", 0.01, 10 },
    lateness_rate = { "LATENESS_RATE", 1e-6, 1 },
}

-- Typical speeds, units a minute. Any language that isn't here starts at
-- FIRST_SPEED_WPM.
local TYPICAL_WPM = {
    -- Medians of silent reading from MECO L1 v2.1, CC BY 4.0, osf.io/3527a.
    -- Rounded, and scaled so that English is at the 240 of FIRST_SPEED_WPM.
    da = 165, de = 190, el = 210, es = 225, et = 150, eu = 120, fi = 175, he = 200, hi = 125, is = 200,
    it = 205, ko = 245, nl = 215, no = 200, pt = 215, ru = 235, sv = 200, tr = 170,
    -- Counted by the character. Chinese: the words of MECO, at about 1.5
    -- characters each.
    zh = 420,
    -- Assumptions, nobody measured these: the 17 languages of the IReST study
    -- average 863 characters a minute. Japanese is taken to be near Chinese, the
    -- others, which count every letter, near that average.
    ja = 450, th = 800, lo = 800, km = 800, my = 800, bo = 800,
}

local NONE = "none"

-- The name of a language's group: "en-US" is "en", and both forms of Norwegian are "no".
local function group_name(lang)
    local code = type(lang) == "string" and (lang:lower() .. "-"):match("^(%l%l%l?)[-_]")
    if code == "nb" or code == "nn" then return "no" end
    return code or NONE
end

-- The language of the optional param first_speed_wpm_<lang>, or nil.
local function typical_param(name)
    local lang = type(name) == "string" and name:match("^first_speed_wpm_(%l%l%l?)$")
    return lang and group_name(lang) == lang and lang or nil
end

-- Words and seconds of a page beyond these are nonsense.
local SMALLEST, LARGEST = 1e-6, 1e6

-- A number above 0 that the model can calculate with, or nil.
local function positive(value)
    if type(value) == "number" and value >= SMALLEST and value <= LARGEST then return value end
    return nil
end

-- A finite number between low and high, or nil. NaN fails both comparisons.
local function within(value, low, high)
    if type(value) == "number" and value >= low and value <= high then return value end
    return nil
end

function speedmodel.check(params)
    if type(params) ~= "table" then return nil, "params must be a table" end
    if params.model ~= speedmodel.NAME then return nil, "made for another model" end
    local version = within(params.weights_version, 1, 2 ^ 53 - 1)
    if not version or version % 1 ~= 0 then return nil, "weights_version must be a whole number from 1" end
    if type(params.params) ~= "table" then return nil, "params are missing" end
    local speed = PARAMS.first_speed_wpm
    for name, value in pairs(params.params) do
        if typical_param(name) then
            if not within(value, speed[2], speed[3]) then return nil, name .. " is out of range" end
        elseif not PARAMS[name] then
            return nil, "unknown param"
        end
    end
    for name, param in pairs(PARAMS) do
        if not within(params.params[name], param[2], param[3]) then
            return nil, name .. " is missing or out of range"
        end
    end
    if params.tensors ~= nil and (type(params.tensors) ~= "table" or next(params.tensors) ~= nil) then
        return nil, "this model has no tensors"
    end
    return true
end

-- State ------------------------------------------------------------------------

-- Reading takes at least this much of what the clean pace says, less one.
local LEAST_LATE = -0.9

-- The scatter of pages never counts for more than this, as a variance.
local MOST_NOISE = 1

-- A page over the pause cap was a pause, or the book is read much more slowly than
-- expected. It is taken for an odd page that took as long as the cap, at this weight.
-- It took longer, but as the pace follows, so does the cap.
local PAUSE_WEIGHT = 0.3

-- Up to so many units in a language little is known of the reader. The usual pace may
-- itself come from odd pages, so a page at the pace of a typical reader isn't odd yet.
local YOUNG_WORDS = 3000

-- The own scatter that odd pages are judged by, for a page of SPEED_NOISE_WORDS: what was
-- learned, within these. The learned one starts as a wide guess, and grows with odd pages.
local LEAST_SCATTER, MOST_SCATTER = 0.15, 0.25

-- When a book turns out to be another one, its variance is at least this share of the
-- squared distance: from there the filter needs only a few pages.
local NEW_PACE_SHARE = 0.5

-- No usual pace is beyond this, as a logarithm: exp(6) is 400 seconds a word.
local MOST_PACE = 6

-- What the numbers of a state may be: what updates can lead to, and little more.
-- A variance can't be 0. `late` has an upper limit too, in checked_copy.
local COUNT = { 0, 2 ^ 53 }
local GROUP = {
    usual = { -MOST_PACE, MOST_PACE }, usual_var = { 1e-30, LARGEST }, noise = { 0, MOST_NOISE },
    late = { LEAST_LATE, LARGEST }, spread = { 0, LARGEST },
    words = COUNT, learned_words = COUNT, learned_pages = COUNT,
}
local BOOK = {
    own = { -2 * MOST_PACE, 2 * MOST_PACE }, follows = { 0, 1 }, var = { 1e-30, LARGEST },
    trend = { -2 * MOST_PACE, 2 * MOST_PACE }, seen_at = COUNT, moved = { 0, 1 },
    odd_words = { -LARGEST, LARGEST }, odd_off = { -2 * MOST_PACE, 2 * MOST_PACE },
}

-- Copies the numbers that `ranges` names, or returns nil if one is missing or impossible.
local function copy_numbers(from, ranges)
    if type(from) ~= "table" then return nil end
    local copy = {}
    for name, range in pairs(ranges) do
        copy[name] = within(from[name], range[1], range[2])
        if not copy[name] then return nil end
    end
    return copy
end

-- The same for a whole state.
local function checked_copy(state, C)
    if type(state.groups) ~= "table" or type(state.languages) ~= "table" or type(state.books) ~= "table" then
        return nil
    end
    local copy = { groups = {}, languages = {}, books = {} }
    for name, group in pairs(state.groups) do
        local g = copy_numbers(group, GROUP)
        if not g or type(group.learned) ~= "boolean" or g.late > C.PAUSE_CAP_FACTOR
            or name ~= NONE and group_name(name) ~= name then
            return nil
        end
        g.learned, copy.groups[name] = group.learned, g
    end
    for id, name in pairs(state.languages) do
        if type(id) ~= "string" or name == NONE or group_name(name) ~= name then return nil end
        copy.languages[id] = name
    end
    for id, book in pairs(state.books) do
        local b, group = copy_numbers(book, BOOK), copy.groups[copy.languages[id] or NONE]
        if type(id) ~= "string" or not b or not group or b.seen_at > group.words then return nil end
        copy.books[id] = b
    end
    return copy
end

local function sane_pace(pace)
    return math.max(-MOST_PACE, math.min(MOST_PACE, pace))
end

function speedmodel.new(state, params, C)
    C = C or constants.defaults
    if not speedmodel.check(params) then params = nil end
    local m = setmetatable({ C = C, weights_version = params and params.weights_version, typical = {} }, Model)
    for name, param in pairs(PARAMS) do
        m[name] = params and params.params[name] or C[param[1]]
    end
    for lang, wpm in pairs(TYPICAL_WPM) do m.typical[lang] = wpm end
    for name, wpm in pairs(params and params.params or {}) do
        local lang = typical_param(name)
        if lang then m.typical[lang] = wpm end
    end

    local kept = type(state) == "table" and state.model_version == speedmodel.VERSION
        and state.weights_version == m.weights_version and checked_copy(state, C) or nil
    -- groups: by language. languages: of each book that has one. books: those with pages read.
    m.s = kept or { groups = {}, languages = {}, books = {} }
    return m, state ~= nil and not kept
end

local function copy_table(from)
    local copy = {}
    for key, value in pairs(from) do
        copy[key] = type(value) == "table" and copy_table(value) or value
    end
    return copy
end

-- Judges nothing: new() does that when the state comes back.
function Model:state()
    local copy = copy_table(self.s)
    copy.model_version, copy.weights_version = speedmodel.VERSION, self.weights_version
    return copy
end

-- Beliefs ----------------------------------------------------------------------

-- Variance that the drift of the pace adds over this many words.
function Model:drift(words)
    return self.speed_drift_sd ^ 2 * words / 1000
end

-- Variance of the average of this many words, if a page of speed_noise_words has `var`.
function Model:per_page(var, words)
    return var * self.speed_noise_words / words
end

-- Log seconds per word of a typical reader.
function Model:typical_pace(name)
    return math.log(60 / (self.typical[name] or self.first_speed_wpm))
end

-- A language nobody has read in yet. It starts from the typical pace, moved by
-- how far this reader is from typical in the languages already learned. One of
-- those moves it by half: how someone reads is taken to be half the reader and
-- half the language. Two move it by 2/3 of their average, and so on, as if a
-- typical reader without pauses were counted in. `late` starts the same way.
-- The pace is as unsure as that of the very first language.
function Model:new_group(name)
    local moved, late, count = 0, 0, 1
    for other, group in pairs(self.s.groups) do
        if group.learned and other ~= NONE and other ~= name then
            moved = moved + group.usual + group.noise / 2 - self:typical_pace(other)
            late = late + group.late
            count = count + 1
        end
    end
    local noise = self.speed_noise_sd ^ 2
    return {
        -- Such that the *mean* time, exp(usual + noise / 2), is the one wanted.
        usual = sane_pace(self:typical_pace(name) + moved / count - noise / 2),
        usual_var = self.first_speed_sd ^ 2, noise = noise, late = late / count, spread = noise,
        words = 0, learned_words = 0, learned_pages = 0, learned = false,
    }
end

-- How unsure the pace of a new book is, given the usual one. That start is worth
-- new_book_prior_words: as sure as a page of that length would make it.
function Model:new_book_var()
    return self:per_page(self.speed_noise_sd ^ 2, self.new_book_prior_words)
end

-- A book that nobody has read in yet: it starts from the usual pace.
function Model:new_book(group)
    -- odd_words: of the odd pages in a row, below 0 for fast ones. odd_off: how far off they
    -- are on average. moved: 1 once it has changed its language.
    return { own = 0, follows = 1, var = self:new_book_var(), trend = 0, seen_at = group.words,
        odd_words = 0, odd_off = 0, moved = 0 }
end

-- The group of a book, and the book as it is now. Both may be new, and then
-- they aren't part of the state yet. The book is a copy, a known group is not.
function Model:find(book_id)
    local s, id = self.s, tostring(book_id)
    local name = book_id ~= nil and s.languages[id] or NONE
    local group = s.groups[name] or self:new_group(name)
    local known = book_id ~= nil and s.books[id]
    local book = known and copy_table(known) or self:new_book(group)
    -- While other books were read in this language, the pace of this one may have
    -- drifted. But being away never makes it less sure than a new book is.
    local drifted = book.var + self:drift(group.words - book.seen_at)
    book.var = math.max(book.var, math.min(drifted, self:new_book_var()))
    book.seen_at = group.words
    return book, group, name
end

-- Mean and variance of a book's pace: those of own + follows x usual.
local function pace_of(book, group)
    return book.own + book.follows * group.usual, book.var + book.follows ^ 2 * group.usual_var
end

-- Clean seconds per word. The filter follows the logarithm; the mean of a value
-- whose logarithm scatters by `noise` is exp(mean + noise / 2).
local function clean_s_per_word(book, group)
    return math.exp((pace_of(book, group)) + group.noise / 2)
end

-- Learning ---------------------------------------------------------------------

-- How much of a page's error enters the running averages: lateness_rate for a
-- page of speed_noise_words, less for a shorter one.
function Model:share(words, weight)
    return math.min(1, self.lateness_rate * weight * words / self.speed_noise_words)
end

-- The variance that a running average with our rate keeps of what it averages.
function Model:kept_var(var)
    return var * self.lateness_rate / (2 - self.lateness_rate)
end

-- The filter, step 1: the reader's pace drifted a little while reading `words`,
-- in this book and in this language alike.
function Model:predict_step(book, group, words)
    local drift, before = self:drift(words), group.usual_var
    -- Both paces get the same extra variance, so they move together more.
    group.usual_var = before + drift
    local follows = (book.follows * before + drift) / group.usual_var
    -- The variance of the book's pace grows by `drift` too; this is what `follows` leaves of it.
    book.var = book.var + (1 - book.follows) ^ 2 * before * drift / group.usual_var
    -- The mean of the book's pace stays.
    book.own = book.own + (book.follows - follows) * group.usual
    book.follows = math.min(1, follows)
end

-- The filter, step 2: has the pace changed for good? Errors of single pages
-- cancel out in `trend`. What is left beyond chance is how far the pace moved,
-- so the book becomes that much less sure, until the errors cancel out again.
function Model:notice_change(book, group, seen, words, weight)
    local limit = self.speed_outlier_sd * math.sqrt(group.noise)
    local off = math.max(-limit, math.min(limit, seen - (pace_of(book, group))))
    -- A long page counts as one of speed_noise_words: kept_var, what chance leaves
    -- in the average, is worked out for such a share.
    local share = self:share(math.min(words, self.speed_noise_words), weight)
    book.trend = book.trend + share * (off - book.trend)
    local moved = math.max(0, book.trend ^ 2 - self:kept_var(group.noise))
    book.var = book.var + moved * weight * math.min(1, words / self.speed_noise_words)
end

-- The filter, step 3: the book's pace was `seen`, give or take seen_var.
local function correct_step(book, group, seen, seen_var)
    local pace, pace_var = pace_of(book, group)
    -- Gain of the usual pace: its share of the variance of what was seen.
    local gain = book.follows * group.usual_var / (pace_var + seen_var)
    group.usual = sane_pace(group.usual + gain * (seen - pace))
    group.usual_var = group.usual_var * (1 - gain * book.follows)
    -- Gain of the book itself, given the usual pace: it takes over what it saw,
    -- and leans on the usual pace that much less.
    gain = book.var / (book.var + seen_var)
    book.own = book.own + gain * (seen - book.own)
    book.follows = book.follows * (1 - gain)
    book.var = book.var * (1 - gain)
end

-- How far a page is from all that this reader is known to do; 0 if it isn't odd.
function Model:oddness(book, group, name, seen, words)
    local pace, pace_var = pace_of(book, group)
    local off = seen - pace
    -- How slow a reader is nobody knows at first. But hardly anyone is far faster than typical.
    -- In an unknown language not even that is certain: letters go by faster than words.
    if not group.learned and (off > 0 or name == NONE) then return 0 end
    local scatter = math.max(LEAST_SCATTER ^ 2, math.min(MOST_SCATTER ^ 2, group.noise))
    -- Slow and fast stretches are longer than a page, so a long page scatters no less.
    local page_var = self:per_page(scatter, math.min(words, self.speed_noise_words))
    local function is_near(other, var)
        return math.abs(seen - other) <= self.C.ODD_PAGE_SD * math.sqrt(page_var + var)
    end
    if is_near(pace, pace_var) or is_near(group.usual, group.usual_var)
        or group.words < YOUNG_WORDS and is_near(self:typical_pace(name), 0) then
        return 0
    end
    return off
end

-- How many units of odd pages in a row it takes before they are believed.
function Model:enough(odd_words)
    return odd_words > 0 and self.C.ODD_SLOW_WORDS or self.C.ODD_FAST_WORDS
end

-- Whether to believe a page, from 0 to 1, and whether it goes on a row of odd ones.
-- is_sure: it was read. A pause may be a slow page, but it is no reason to give up a pace.
function Model:believe(book, group, name, seen, words, is_sure)
    local off = self:oddness(book, group, name, seen, words)
    -- One long page is still only one.
    words = math.min(words, self.speed_noise_words)
    local before = book.odd_words
    if off == 0 then
        local rest = math.max(0, math.abs(before) - 2 * words)
        book.odd_words = before < 0 and -rest or rest
        return 1, false
    end
    if off * before <= 0 then before, book.odd_off = 0, 0 end
    book.odd_words = math.max(-LARGEST, math.min(LARGEST, before + (off > 0 and words or -words)))
    local count, enough = math.abs(book.odd_words), self:enough(book.odd_words)
    book.odd_off = book.odd_off + words / count * (off - book.odd_off)
    local belief = math.max(0, math.min(1, count / enough - 1))
    if is_sure then book.var = math.max(book.var, belief * NEW_PACE_SHARE * off ^ 2) end
    return belief, before ~= 0
end

-- A page read at `seen`, in log seconds per word, goes through the filter.
function Model:learn_pace(book, group, seen, words, weight)
    self:notice_change(book, group, seen, words, weight)
    local pace, pace_var = pace_of(book, group)
    -- A page scatters less the longer it is, and counts less the lower its weight.
    local page_var = self:per_page(self.speed_noise_sd ^ 2, words) / weight
    -- How far off, against how far off is normal. Beyond the limit the page counts less.
    local surprise = math.abs(seen - pace) / math.sqrt(pace_var + page_var)
    correct_step(book, group, seen, page_var * math.max(1, surprise / self.speed_outlier_sd))

    -- Scatter around the corrected pace, never more than the outlier limit.
    local off = math.min(math.abs(seen - (pace_of(book, group))), self.speed_outlier_sd * self.speed_noise_sd,
        math.sqrt(MOST_NOISE))
    -- At first a plain average over all pages, in which the starting value counts
    -- as two of them; a running average once that would be slower.
    local plain = weight * words / (group.words + words + 2 * self.speed_noise_words)
    group.noise = group.noise + math.max(plain, self:share(words, weight)) * (off ^ 2 - group.noise)
end

-- What reading this page in session_s says about pauses. clean_s is what the
-- filter saw of it, or nil.
function Model:learn_lateness(book, group, session_s, clean_s, words, weight)
    -- Page time was capped at this many times the expected time.
    local expected_s = words * clean_s_per_word(book, group)
    local longer = math.min(session_s / expected_s, self.C.PAUSE_CAP_FACTOR)
    -- The time a page should have taken. For a page the filter saw, that is its
    -- own time up to the outlier limit: the filter answers for that much, and
    -- the tail beyond it is a pause.
    local reading = 1
    if clean_s then
        local limit = self.speed_outlier_sd * math.sqrt(self:per_page(self.speed_noise_sd ^ 2, words))
        local off = math.log(clean_s / expected_s) + group.noise / 2
        reading = math.exp(math.max(-limit, math.min(limit, off)) - group.noise / 2)
    end
    -- A long page counts as one of speed_noise_words, or a single pause on it
    -- would move `late` by half.
    local share = self:share(math.min(words, self.speed_noise_words), weight)
    local miss = longer - 1 - group.late
    group.late = math.max(LEAST_LATE, group.late + share * (longer - reading - group.late))
    group.spread = group.spread + share * (miss ^ 2 * words / self.speed_noise_words - group.spread)
end

-- Seconds of reading in a page time: the fixed cost of the turn is taken off,
-- but never more than nine tenths. nil if no page can have such a pace.
function Model:reading_s(seconds, words)
    if not positive(seconds) or not words then return nil end
    seconds = math.max(seconds - self.C.TURN_COST_S, seconds / 10)
    return within(seconds / words, 0.01, 100) and seconds
end

function Model:update(obs)
    if type(obs) ~= "table" then return end
    local s, words = self.s, positive(obs.words)
    local clean_s, session_s = self:reading_s(obs.clean_s, words), self:reading_s(obs.session_s, words)
    local weight, session_weight = positive(obs.weight), positive(obs.session_weight)
    clean_s, session_s = weight and clean_s, session_weight and session_s
    if not (clean_s or session_s) then return end

    local book, group, name = self:find(obs.book_id)
    self:predict_step(book, group, words)
    if obs.kind == "pause" and session_s and group.learned then clean_s, weight = session_s, PAUSE_WEIGHT end
    local goes_on = false
    if clean_s then
        local seen, belief = math.log(clean_s / words), nil
        weight = math.min(1, weight)
        belief, goes_on = self:believe(book, group, name, seen, words, obs.kind == "read")
        if belief > 0 then
            self:learn_pace(book, group, seen, words, weight * belief)
        else
            clean_s = nil -- the filter hasn't seen it
        end
    end
    -- While learning, the start from a typical speed would pass for lateness. Odd pages
    -- in a row are one interruption, not many.
    if session_s and group.learned and not (goes_on and not clean_s) then
        self:learn_lateness(book, group, session_s, clean_s, words, math.min(1, session_weight))
    end

    group.words = group.words + words
    s.groups[name] = group
    if obs.book_id ~= nil then
        book.seen_at = group.words
        s.books[tostring(obs.book_id)] = book
    end
    if clean_s and obs.kind == "read" and not group.learned then
        group.learned_words, group.learned_pages = group.learned_words + words, group.learned_pages + 1
        group.learned = group.learned_words >= self.C.LEARNING_WORDS
            and group.learned_pages >= self.C.LEARNING_TURNS
    end
end

function Model:set_language(book_id, lang)
    if book_id == nil then return end
    local s, id, name = self.s, tostring(book_id), group_name(lang)
    if name == (s.languages[id] or NONE) then return end

    local read = s.books[id] and { self:find(book_id) }
    s.languages[id] = name ~= NONE and name or nil
    if not read then return end
    -- The book moves with what is known about it: its mean pace becomes the
    -- first thing seen in the new group, as sure as it was. What it taught the
    -- old group stays there.
    local old_book, old_group = read[1], read[2]
    local pace, pace_var = pace_of(old_book, old_group)
    local group = s.groups[name] or self:new_group(name)
    local book = self:new_book(group)
    pace = pace + (old_group.noise - group.noise) / 2
    if old_book.moved == 0 then
        correct_step(book, group, pace, pace_var)
    else
        -- It taught its new group when it moved before. Now only the book itself moves.
        book.own, book.follows, book.var = pace, 0, pace_var
    end
    book.moved, book.odd_words, book.odd_off = 1, old_book.odd_words, old_book.odd_off
    s.groups[name], s.books[id] = group, book
end

-- Answers ----------------------------------------------------------------------

function Model:learning(book_id)
    local _, group = self:find(book_id)
    return not group.learned
end

-- Half-width of a range as a factor, used both ways so that the low end can't reach 0.
function Model:range_factor(var)
    return 1 + self.range_sd * math.sqrt(var)
end

function Model:expected_page_s(book_id, words)
    return (positive(words) or 0) * clean_s_per_word(self:find(book_id)) + self.C.TURN_COST_S
end

function Model:clean_wpm(book_id)
    local book, group = self:find(book_id)
    local wpm = 60 / clean_s_per_word(book, group)
    local _, pace_var = pace_of(book, group)
    local factor = self:range_factor(pace_var)
    return wpm, wpm / factor, wpm * factor
end

function Model:predict(book_id, words, pages)
    words = positive(words)
    if not words then return { mid_s = 0, low_s = 0, high_s = 0 } end
    local book, group = self:find(book_id)
    local late = group.late
    local turns_s = (positive(pages) or 0) * self.C.TURN_COST_S
    local reading_s = words * clean_s_per_word(book, group) * (1 + late)
    -- Unsure of the pace now, and of its drift on the way (a third of it, as it
    -- builds up slowly).
    local _, pace_var = pace_of(book, group)
    pace_var = pace_var + self:drift(words) / 3
    -- Unsure of the pages to come, and of `late`, which is an average of such pages.
    local late_var = self:per_page(group.spread, words) + self:kept_var(group.spread)
    local var = pace_var + late_var / (1 + late) ^ 2
    -- Odd pages in a row may be how it goes on: up to an even chance, on their side only.
    local chance = math.min(0.5, math.abs(book.odd_words) / self:enough(book.odd_words) / 2)
    local odd_var = var + chance * (1 - chance) * book.odd_off ^ 2
    return { mid_s = reading_s + turns_s,
        low_s = reading_s / self:range_factor(book.odd_words < 0 and odd_var or var) + turns_s,
        high_s = reading_s * self:range_factor(book.odd_words > 0 and odd_var or var) + turns_s }
end

return speedmodel
