-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Turns what happens on a page into one raw page_view row. It measures and
decides nothing: what a row means is up to readingprofile_classify.lua.
Pure: no KOReader imports, no clock.

    pv = pageview.new(C)              one object per open document
    pv:open(page, t) -> row|nil       a row only if a view was still open
    pv:input(t, covered)              before KOReader handles the input
    pv:cover(t, covered)              after it did
    pv:suspend(t, info) -> { cause, idle_s }|nil
    pv:resume(t, cause) -> { cause, asleep_s }|nil
    pv:layout_changed(t)
    pv:update(fields)                 facts that came later
    pv:elapsed(t) -> { awake_s, since_wake }|nil
    pv:turn(page, t, turn_method) -> row|nil
    pv:close(t, left_by) -> row|nil

Every t is the boot clock in seconds. Exact rules: docs/contracts.md.
]]

local constants = require("readingprofile_constants")
local schema = require("readingprofile_schema")

local pageview = {}

-- Facts copied from `page`, and those of them that update() may fill in later.
local PAGE_FACTS = { "id", "book_id", "layout_id", "start_ts", "utc_offset_min", "page",
    "page_count", "page_label", "start_xp", "end_xp", "progress", "word_offset", "images", "tables",
    "ink_summary", "feature_version", "chapter_pages_left", "page_share" }
local LATE_FACTS = { "images", "tables", "ink_summary", "page_label", "word_offset" }

local COUNTS = { "words", "chars", "sentences", "paragraphs", "quotes", "digits", "punct",
    "capitals", "cjk_chars", "uncommon_words" }
local HISTOGRAMS = { "wl_hist", "sl_hist" }

local function set_of(list)
    local set = {}
    for _, value in ipairs(list) do set[value] = true end
    return set
end

local MOVES = set_of(schema.enums["page_view.left_by"])
local METHODS = set_of(schema.enums["page_view.turn_method"])
local CAUSES = set_of(schema.enums["page_view.sleep_cause"])

-- Moves made by turning; only these have a turn_method.
local TURNS = { forward = true, back = true, jump = true }

local function one_of(set, value)
    if value ~= nil and set[value] then return value end
    return nil
end

-- A finite number, at least 0. Anything else is missing.
local function amount(value)
    if type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then return nil end
    return math.max(0, value)
end

local function flag(value)
    if value == true or value == 1 then return 1 end
    if value == false or value == 0 then return 0 end
    return nil
end

local function copy_facts(names, from, to)
    for _, name in ipairs(names) do
        local value = from[name]
        local finite = type(value) == "number" and value == value and math.abs(value) < math.huge
        if finite or type(value) == "string" then to[name] = value end
    end
end

local function copy_stats(stats, row)
    if type(stats) ~= "table" then return end
    -- An earlier count may have had a field that this one lacks.
    for _, name in ipairs(COUNTS) do row[name] = nil end
    copy_facts(COUNTS, stats, row)
    for _, name in ipairs(HISTOGRAMS) do
        local copy
        if type(stats[name]) == "table" then
            copy = {}
            for i, n in ipairs(stats[name]) do copy[i] = n end
        end
        row[name] = copy
    end
    row.counted = 1
end

local PageView = {}
PageView.__index = PageView

function pageview.new(C)
    return setmetatable({ C = C or constants.defaults }, PageView)
end

--[[
The open view, self.view. All moments in it are awake time on this page, so
they never run backwards, whatever the clock does.

    row          the row being filled
    awake, asleep, covered_time
    covered      something is on top now
    asleep_now   true between suspend and resume
    this_sleep   length of the current sleep so far
    idle_since   last input that surely wasn't part of a sleep, or the last
                 wake, or 0
    recent       inputs that a sleep may still claim (SLEEP_INPUT_GUARD_S)
    wake_base    the last wake after a sleep longer than SITTING_GAP_S
]]
function PageView:_begin(page, t)
    self.last_t = amount(t) or self.last_t
    if type(page) ~= "table" then return end
    local row = { sleep_count = 0, touched = 0, layout_changed = 0, counted = 0 }
    copy_facts(PAGE_FACTS, page, row)
    copy_stats(page.stats, row)
    row.entered_by = one_of(MOVES, page.entered_by)
    self.view = { row = row, awake = 0, asleep = 0, covered_time = 0, covered = false,
        asleep_now = false, this_sleep = 0, idle_since = 0, recent = {} }
end

-- Books the time since the previous call.
function PageView:_advance(t)
    t = amount(t)
    if not t then return end
    local view = self.view
    local step = self.last_t and math.max(0, t - self.last_t) or 0
    self.last_t = t
    if view.asleep_now then
        view.asleep = view.asleep + step
        view.this_sleep = view.this_sleep + step
    else
        view.awake = view.awake + step
        if view.covered then view.covered_time = view.covered_time + step end
    end
end

-- Inputs too old to belong to a sleep that starts now are the reader's.
local function settle_inputs(view, guard_s)
    while view.recent[1] and view.awake - view.recent[1] > guard_s do
        view.idle_since = table.remove(view.recent, 1)
        view.row.touched = 1
    end
end

local function end_sleep(view, cause)
    view.asleep_now = false
    view.row.wake_cause = cause
    view.row.longest_sleep_s = math.max(view.row.longest_sleep_s, view.this_sleep)
end

-- Ends the open view and returns its row.
function PageView:_finish(t, left_by, turn_method)
    self:_advance(t)
    local view = self.view
    local row = view.row
    self.view = nil
    if view.asleep_now then end_sleep(view, left_by ~= "sleep" and "unknown" or nil) end
    if view.recent[1] then row.touched = 1 end
    row.awake_s, row.asleep_s = view.awake, view.asleep
    row.total_s = view.awake + view.asleep
    row.covered_s = view.covered_time
    row.left_by = left_by
    if left_by == "forward" and row.touched == 0 then
        row.turn_method = "auto"
    elseif TURNS[left_by] then
        row.turn_method = one_of(METHODS, turn_method)
    end
    return row
end

function PageView:open(page, t)
    return self:turn(page, t)
end

function PageView:turn(page, t, turn_method)
    local row
    if self.view then
        local entered_by = type(page) == "table" and page.entered_by or nil
        row = self:_finish(t, one_of(MOVES, entered_by), turn_method)
    else
        -- Time without an open view belongs to no page.
        self.last_t = nil
    end
    self:_begin(page, t)
    return row
end

function PageView:close(t, left_by)
    if not self.view then return nil end
    left_by = self.view.asleep_now and "sleep" or one_of(MOVES, left_by) or "close"
    return self:_finish(t, left_by)
end

function PageView:input(t, covered)
    local view = self.view
    if not view then return end
    if view.asleep_now then return self:_advance(t) end
    -- The hook fires before the input is handled, so `covered` is what the
    -- reader had in front of them until now.
    view.covered = covered == true
    self:_advance(t)
    settle_inputs(view, self.C.SLEEP_INPUT_GUARD_S)
    if view.recent[#view.recent] ~= view.awake then view.recent[#view.recent + 1] = view.awake end
end

function PageView:cover(t, covered)
    local view = self.view
    if not view then return end
    self:_advance(t)
    if not view.asleep_now then view.covered = covered == true end
end

function PageView:suspend(t, info)
    local view = self.view
    if not view then return nil end
    self:_advance(t)
    if view.asleep_now then return nil end
    if type(info) ~= "table" then info = {} end

    settle_inputs(view, self.C.SLEEP_INPUT_GUARD_S)
    view.recent = {}
    local row = view.row
    local idle_s = view.awake - view.idle_since
    if not row.idle_before_sleep_s or idle_s > row.idle_before_sleep_s then
        row.idle_before_sleep_s = idle_s
        row.awake_before_sleep_s = view.awake
    end

    -- These describe the last sleep, so nothing of an earlier one may stay.
    -- wake_cause follows in end_sleep, which every way out of a sleep takes.
    row.sleep_cause = one_of(CAUSES, info.cause) or "unknown"
    row.suspend_setting_s = amount(info.suspend_setting_s)
    row.charging_at_sleep = flag(info.charging)

    row.sleep_count = row.sleep_count + 1
    row.longest_sleep_s = row.longest_sleep_s or 0
    view.asleep_now = true
    view.this_sleep = 0
    return { cause = row.sleep_cause, idle_s = idle_s }
end

function PageView:resume(t, cause)
    local view = self.view
    if not view then return nil end
    self:_advance(t)
    if not view.asleep_now then return nil end
    end_sleep(view, one_of(CAUSES, cause) or "unknown")
    view.idle_since = view.awake
    if view.this_sleep > self.C.SITTING_GAP_S then view.wake_base = view.awake end
    return { cause = view.row.wake_cause, asleep_s = view.this_sleep }
end

function PageView:layout_changed(t)
    if not self.view then return end
    self:_advance(t)
    self.view.row.layout_changed = 1
end

function PageView:update(fields)
    if not self.view or type(fields) ~= "table" then return end
    copy_facts(LATE_FACTS, fields, self.view.row)
    copy_stats(fields.stats, self.view.row)
end

-- Only looks: neither the view nor the remembered time changes.
function PageView:elapsed(t)
    local view = self.view
    if not view then return nil end
    t = amount(t)
    local awake = view.awake
    if t and self.last_t and not view.asleep_now then awake = awake + math.max(0, t - self.last_t) end
    return { awake_s = awake - (view.wake_base or 0), since_wake = view.wake_base ~= nil }
end

-- Seconds awake since the last touch, or since the page came. nil without a page.
function PageView:idle(t)
    local view = self.view
    if not view then return nil end
    t = amount(t)
    local awake = view.awake
    if t and self.last_t and not view.asleep_now then awake = awake + math.max(0, t - self.last_t) end
    return awake - (view.recent[#view.recent] or view.idle_since)
end

return pageview
