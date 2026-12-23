-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Every model behind one door. The recorder tells the panel which pages were read and asks
it for times; which models answer is the panel's business. Pure: no KOReader imports, no
clock. What each model is for: docs/design.md, "The models".

    p, missing = panel.new(states, files, C)
        states[key]       what p:states() gave last time, for every key of panel.KEYS
        files[NAME]       the params of a model file; none: the built-in values
        missing           "all": it knows nothing of the pages read before. They have to be
                          learned again, by id, before it is asked anything
    p:set_language(book_id, lang)          before the book's first use
    p:learn(row)                           one finished page view, by id
    p:predict(book_id, left, now) -> { all, rest, learning, version, weights_version, source,
                                       p_stop }
        left              what the predictor says. Without words_after there is no `rest`;
                          without `blank` all pages have text
        all, rest         { mid_s, low_s, high_s }
        source            NAME of the model that answered
        now               { start_ts, has_slept } of the open page; without it, or after a
                          long sleep on the page, there is no p_stop
        p_stop            the chance that the sitting ends before the words do. Only logged
    p:expected_page_s(book_id, units), p:clean_wpm(book_id), p:learning(book_id)
    p:states() -> { [key] = state }        JSON-safe
    p.needs_sittings                       true: only the session end has to learn again. It is
                                           not asked until then, and all else goes on:
    p:learn_sittings(row)                  every saved page view by id, also those learned
                                           from meanwhile
    p:sittings_are_learned()               that was the last one
    p.off                                  { [NAME] = error } of members left out in this run
    p.upto                                 id of the last page view learned; nil: not known
    panel.pass_over(kept, id, version) -> state      kept: the panel's state in the file. The same,
                                           but page view `id`, which broke the model, is left out
    panel.contestant(files, C, like)       a new panel in the shape that readingprofile_trial and
                                           tools/replay.lua ask questions to; c.panel is it. It
                                           passes over the pages that `like`, another panel, does
    panel.takes_files() -> modules         the members that can use a model file, as
                                           readingprofile_models wants them

THE MEMBERS. The speed model: without it there is no panel, and its errors go to the caller,
who then goes on without any. The ranges, which widen or narrow the speed model's range
until it is right 80 % of the time for this reader; the time itself stays. The page time,
for pages without text: it learns from them alone, and the others never do. In a book with
both kinds of pages the two times are added up. And the session end, whose guess is only
written down.
The ranges are judged on what the speed model said at the time, so they learn on the way
when it learns, and whoever has none from before learns everything again, once. So it is
with the page time. Their states are a part of the panel's, so that all know the same pages.

An error of theirs must stay here: after a few the member is left out until KOReader starts
again, and the panel is what it was without it.
]]

local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")

local panel = { NAME = "panel", VERSION = "panel-1" }

-- Everything learned from the pages. Whoever deletes pages deletes these, too.
panel.KEYS = { "panel", "speed", "sessionend" }

local MOST_PASSED_OVER = 20
-- A smaller share of a chapter has no say in whether its time is still being learned: a
-- title page in a scan, or a few plates in a PDF. Such plates count once their time is known.
local SMALL_SHARE = 0.25

local Panel = {}
Panel.__index = Panel

local function amount(value)
    if type(value) ~= "number" or value - value ~= 0 then return nil end
    return math.max(0, value)
end

local function whole(value)
    return type(value) == "number" and value >= 1 and value < 2 ^ 53 and value % 1 == 0 and value or nil
end

-- Else that page would break it again at every start. The rest of what is in the file fits
-- the speed model's state there, so it stays.
function panel.pass_over(kept, id, version)
    kept = type(kept) == "table" and kept or { model_version = panel.VERSION }
    if kept.version_passed ~= version or type(kept.passed_over) ~= "table" then
        kept.version_passed, kept.passed_over = version, {}
    end
    table.insert(kept.passed_over, id)
    if #kept.passed_over > MOST_PASSED_OVER then table.remove(kept.passed_over, 1) end
    return kept
end

-- What a member does wrong is its own loss: it is left out until KOReader starts again.
-- Its state isn't saved then, so it learns anew the next time.
function Panel:ask(name, method, ...)
    local member = self.members[name]
    if not member then return nil end
    local ok, result, second = pcall(member[method], member, ...)
    if ok then return result, second end
    self.members[name], self.off[name] = nil, tostring(result)
    self.needs_sittings = self.needs_sittings and name ~= "sessionend"
    return nil
end

-- A member that may be missing. Second result: it has to start over.
function Panel:add_member(name, load, state)
    local ok, member, discarded = pcall(function() return load().new(state, nil, self.C) end)
    if ok then
        self.members[name] = member
    else
        self.off[name] = tostring(member)
    end
    return ok and (discarded or not state)
end

function panel.new(states, files, C)
    states, files = states or {}, files or {}
    C = C or constants.defaults
    -- Not at the top: a test, or a member that is missing, must not cost more than it has to.
    local speedmodel = require("readingprofile_speedmodel")
    local speed, discarded = speedmodel.new(states.speed, files.speed, C)
    local self = setmetatable({ C = C, speed = speed, version = speedmodel.VERSION, passed_over = {},
        members = {}, off = {}, sitting = {}, needs_sittings = false }, Panel)
    local is_missing = discarded or not states.speed

    local own = type(states.panel) == "table" and states.panel or {}
    local function load_ranges() return require("readingprofile_ranges") end
    local starts_over = self:add_member("ranges", load_ranges, not is_missing and own.ranges or nil)
    self.ranges_loaded, self.ranges_broke = self.members.ranges ~= nil, whole(own.ranges_broke) or 0
    if starts_over and not is_missing and self.ranges_broke < 2 then
        -- What the speed model would have said then is gone, so it starts over, too.
        self.speed, is_missing = speedmodel.new(nil, files.speed, C), true
    end
    -- After the ranges: if everything is learned again, each page must be learned once.
    local lacks_pages = self:add_member("pagetime", function() return require("readingprofile_pagetime") end,
        not is_missing and own.pagetime or nil)
    self.picture_version = self.members.pagetime and self.members.pagetime.VERSION
    if lacks_pages and not is_missing then
        self.speed, is_missing = speedmodel.new(nil, files.speed, C), true
        self:add_member("ranges", load_ranges)
    end
    -- Another version may get on with that page.
    if own.version_passed == self.version and type(own.passed_over) == "table" then
        for i = 1, MOST_PASSED_OVER do self.passed_over[i] = whole(own.passed_over[i]) end
    end
    -- Without a panel's state the speed model's own is from before there was one, and had
    -- seen every page.
    if not is_missing then self.upto = whole(own.upto) end

    local sitting = not is_missing and self:known_sitting(own.sitting)
    local is_new = self:add_member("sessionend", function() return require("readingprofile_sessionend") end,
        sitting and states.sessionend or nil)
    if sitting and not is_new then
        self.sitting = sitting
    else
        -- If the speed is learned again, so are the sittings, on the way.
        self.needs_sittings = is_new and not is_missing
    end
    return self, is_missing and "all" or nil
end

function Panel:states()
    local states = { speed = self.speed:state(), panel = { model_version = panel.VERSION, upto = self.upto,
        passed_over = self.passed_over, version_passed = self.version } }
    states.panel.ranges = self:ask("ranges", "state")
    -- If it broke it begins with nothing, or everybody would wait for it at every start.
    states.panel.pagetime = self:ask("pagetime", "state") or { books = {} }
    -- Once they broke, all is learned again at the next start. When that broke them, too, it
    -- isn't tried any more, for nobody sees a time meanwhile: they begin with nothing.
    if not states.panel.ranges then
        states.panel.ranges_broke = math.min(2, self.ranges_broke + (self.ranges_loaded and 1 or 0))
    end
    if not self.needs_sittings then
        states.sessionend = self:ask("sessionend", "state")
        -- Without it the sessionend row in the file is an old one, and is made anew.
        states.panel.sitting = states.sessionend and self.sitting or nil
    end
    return states
end

function Panel:set_language(book_id, lang) self.speed:set_language(book_id, lang) end
function Panel:learning(book_id) return self.speed:learning(book_id) end
function Panel:expected_page_s(book_id, units) return self.speed:expected_page_s(book_id, units) end
function Panel:clean_wpm(book_id) return self.speed:clean_wpm(book_id) end

-- The sitting so far: start_ts, ends_ts (of its last page view), length_s (to the last sign
-- of life), is_over (after a long sleep, or a page covered for long). From a saved state.
function Panel:known_sitting(kept)
    if type(kept) ~= "table" then return nil end
    local sitting = { is_over = kept.is_over == true or nil }
    local count = 0
    for _, name in ipairs({ "start_ts", "ends_ts", "length_s" }) do
        sitting[name] = amount(kept[name])
        count = count + (sitting[name] and 1 or 0)
    end
    -- All of them, or none before the first page.
    return (count == 3 or next(kept) == nil) and sitting or nil
end

-- Sittings are told apart by the rule of classify.sittings. It isn't called, for it needs
-- all rows at once. One is learned from when the next begins: until then it may go on.
function Panel:follow(row)
    local gap_s = self.C.SITTING_GAP_S
    local sitting = self.sitting
    local start_ts = amount(row.start_ts)
    if sitting.is_over or start_ts and sitting.ends_ts and start_ts - sitting.ends_ts > gap_s then
        self:ask("sessionend", "update", { elapsed_s = sitting.length_s })
        sitting = {}
        self.sitting = sitting
    end
    start_ts = start_ts or sitting.ends_ts
    if not start_ts then return end
    sitting.start_ts = sitting.start_ts or start_ts
    sitting.ends_ts = start_ts + (amount(row.total_s) or 0)
    local awake_s = amount(row.awake_s) or 0
    local before_s = amount(row.awake_before_sleep_s)
    if before_s then awake_s = math.min(awake_s, math.max(0, before_s - (amount(row.idle_before_sleep_s) or 0))) end
    sitting.length_s = math.max(1, start_ts + awake_s - sitting.start_ts)
    sitting.is_over = ((amount(row.longest_sleep_s) or 0) > gap_s or (amount(row.covered_s) or 0) > gap_s) or nil
end

function Panel:learn_sittings(row)
    if self.needs_sittings then self:follow(row) end
end

function Panel:sittings_are_learned() self.needs_sittings = false end

function Panel:chance_to_stop(left_s, now)
    if self.needs_sittings or not now or now.has_slept or not amount(now.start_ts) then return nil end
    local sitting = self.sitting
    local goes_on = sitting.start_ts and not sitting.is_over
        and now.start_ts - sitting.ends_ts <= self.C.SITTING_GAP_S
    return self:ask("sessionend", "predict",
        { elapsed_s = goes_on and now.start_ts - sitting.start_ts or 0, left_s = left_s })
end

function Panel:learn(row)
    if not self.needs_sittings then self:follow(row) end
    for _, id in ipairs(self.passed_over) do
        if id == row.id then return self:ask("ranges", "forget") end
    end
    if self:ask("pagetime", "learn", row) then
        self.upto = row.id or self.upto
        -- Their questions are about text, and time went to something else.
        return self:ask("ranges", "forget")
    end
    local speed = self.speed
    local units = classify.units(row)
    local expected = units and units > 0 and speed:expected_page_s(row.book_id, units) or nil
    local obs = classify.observation(row, expected, self.C, speed:learning(row.book_id))
    -- As functions: what goes wrong in them is then the loss of the ranges alone.
    self:ask("ranges", "learn", row, obs and obs.words,
        function() return 60 / speed:clean_wpm(row.book_id) end,
        function(words, pages) return speed:predict(row.book_id, words, pages) end)
    if obs then speed:update(obs) end
    self.upto = row.id or self.upto
end

-- The guess, with the range that is right for this reader. Without the ranges: as it was.
function Panel:fitted(guess)
    local low_s, high_s = self:ask("ranges", "fit", guess.mid_s, guess.low_s, guess.high_s)
    if amount(low_s) and amount(high_s) and low_s <= guess.mid_s and high_s >= guess.mid_s then
        guess.low_s, guess.high_s = low_s, high_s
    end
    return guess
end

-- The pages with text by the reader's pace, the `blank` ones by this book's time per page.
-- Second result: it is too early to say.
function Panel:time_of(book_id, words, pages, blank, share)
    local text = self:fitted(self.speed:predict(book_id, words, pages))
    if (blank or 0) == 0 then return text, false end
    local pictures, learning = self:ask("pagetime", "predict", book_id, blank)
    if not pictures or learning and share <= SMALL_SHARE then
        -- As if nothing were on them; but nobody can say that of a whole scan.
        return share <= SMALL_SHARE and text or { mid_s = 0, low_s = 0, high_s = 0 }, false
    end
    text = self:fitted(self.speed:predict(book_id, words, pages - blank))
    -- Two mistakes that have nothing to do with each other.
    local mid_s = text.mid_s + pictures.mid_s
    local below = math.sqrt((text.mid_s - text.low_s) ^ 2 + (pictures.mid_s - pictures.low_s) ^ 2)
    local above = math.sqrt((text.high_s - text.mid_s) ^ 2 + (pictures.high_s - pictures.mid_s) ^ 2)
    return { mid_s = mid_s, low_s = math.max(0, mid_s - below), high_s = mid_s + above }, learning
end

function Panel:predict(book_id, left, now)
    local speed = self.speed
    local all, by_picture = self:time_of(book_id, left.words, left.pages, left.blank, left.blank_share)
    local by_text = (left.blank or 0) == 0 or left.words > 0 and left.blank_share <= 1 - SMALL_SHARE
    local is_scan = left.words == 0 and (left.blank or 0) > 0
    return { version = is_scan and self.picture_version or self.version,
        weights_version = not is_scan and speed.weights_version or nil, source = is_scan and "pagetime" or "speed",
        learning = by_picture or by_text and speed:learning(book_id) or false,
        all = all, p_stop = self:chance_to_stop(all.mid_s, now), rest = left.words_after and
            self:time_of(book_id, left.words_after, left.pages_after, left.blank_after, left.blank_share) or nil }
end

local Contestant = {}
Contestant.__index = Contestant

function panel.contestant(files, C, like)
    local p = panel.new(nil, files, C)
    for i, id in ipairs(like and like.passed_over or {}) do p.passed_over[i] = id end
    return setmetatable({ panel = p }, Contestant)
end

-- A member whose guesses don't show in the time left can't be judged by the trial: it gets
-- `no_trial`, or stays out.
function panel.takes_files()
    return { speed = { module = require("readingprofile_speedmodel"), all_languages = true } }
end

function Contestant:set_language(book_id, lang) self.panel:set_language(book_id, lang) end
function Contestant:learning(book_id) return self.panel:learning(book_id) end
function Contestant:learn(row) self.panel:learn(row) end
function Contestant:predict(book_id, words, pages)
    return self.panel:predict(book_id, { words = words, pages = pages }).all
end

return panel
