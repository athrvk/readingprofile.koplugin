-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
What other plugins may show of the profile. Read-only. The description for them:
docs/api.md.

    api.VERSION
    api.facts(callback) -> facts | nil, "not_ready"
        callback() is called once, when there are facts. Only if there are none now.
    api.clear()    forgets what it knows: something was deleted
    api.on_clear   set by readingprofile_simpleui.lua

It says what the page would say, with the page's own calculation, and never saves
what was said: only the page itself uses up its tellings.

Asking costs nothing. The calculation runs later, in a moment of its own, and only
once the saved sums are loaded. Its result stays until the day changes, a book was
opened, or a page is turned.
]]

local UIManager = require("ui/uimanager")
local util = require("util")
local constants = require("readingprofile_constants")
local recorder = require("readingprofile_recorder")

local C = constants.defaults
local DAY_S, DAY_START_S = 86400, 4 * 3600
-- Between the last question and the calculation. Someone who flips through pages
-- never gets that far.
local REST_S = 0.3
-- While the history is being caught up with.
local RETRY_S, MOST_RETRIES = 2, 30
-- A closed book has no pages we could count: a place in it in thousandths.
local WHOLE = 1000

local api = { VERSION = 1 }

--[[
    known      { key, facts } of the last calculation; facts nil if it failed: it
               isn't tried again for that key
    waiting    [callback] = true
    retries    how often the history was busy
]]
local known
local waiting, retries = {}, 0

local function reader()
    local class = package.loaded["apps/reader/readerui"]
    local ui = class and class.instance
    return ui and ui.document and ui or nil
end

-- What the facts depend on. KOReader's list of books knows when one was opened, also
-- if nobody asked us meanwhile.
local function key_now(ui)
    local ts, offset = recorder.wall()
    local last = require("readhistory").hist[1] or {}
    return table.concat({ math.floor((ts + 60 * offset - DAY_START_S) / DAY_S), ui and ui:getCurrentPage() or "",
        ui and ui.document.file or "", last.time or "", last.file or "" }, "\n")
end

-- The calculation --------------------------------------------------------------------

-- The page's screens, the most interesting first. A new type isn't first here: until
-- the page is opened it would be new every day.
local ORDER = { "done", "tell", "type", "best", "week" }
local WEEK_DAYS = 7

-- The book that is open, or the last one, in the words the page has for a book.
local function last_book(data, words)
    local id, left, day, live = data.book_id, data.parts.left, data.parts.day, data.live
    local is_guess
    if not live then
        local _file, found = require("readingprofile_other").last(data.history)
        if not found or not found.id or not found.left_s then return nil end
        id, left, day, is_guess = found.id, found, found.day, found.is_guess
        -- Where it was left. Its chapters aren't known while it is closed.
        live = { book_id = id, page = math.floor(found.share * WHOLE) + 1, page_count = WHOLE, chapter_pages = {},
            chapter_no = 0, chapter_share = 0, pages_left = math.ceil((1 - found.share) * WHOLE) }
    end
    if not left then return nil end
    local item = require("readingprofile_story").book(data.snap, { left = left, day = day }, live)
    if not item then return nil end
    local text, title = words(item), data.snap.books[id].title
    return { left_s = left.left_s, around_day = day and day.around_day, weekend = day and day.weekend, title = title ~= "" and title or nil,
        is_guess = is_guess, big = text.big, say = text.say }
end

-- What was left of the chapter when the last book was closed. Not for a book that was opened since
-- without a line, or that is finished.
local function last_chapter(data)
    local settings = G_reader_settings:readSetting("readingprofile")
    local kept = type(settings) == "table" and settings.last_chapter
    if data.live or type(kept) ~= "table" or type(kept.left_s) ~= "number" then return nil end
    local id = data.history.find and data.history.find(kept.book)
    local _file, found = require("readingprofile_other").last(data.history)
    local book = id and found and found.id == id and not found.finished_day and data.snap.books[id]
    return book and { left_s = kept.left_s, title = book.title ~= "" and book.title or nil } or nil
end

-- The last seven days with today, the oldest first: { day, seconds of each sitting ... }.
local function last_days(snap)
    local days = {}
    for i = 1, WEEK_DAYS do days[i] = { day = snap.today - WEEK_DAYS + i } end
    for _i, sitting in ipairs(snap.sittings) do
        local row = days[sitting.day - snap.today + WEEK_DAYS]
        if row then row[#row + 1] = sitting.read_s end
    end
    return days
end

-- As much of the history as readingprofile_tonight needs.
local function evenings(snap)
    local sittings = {}
    for _i, sitting in ipairs(snap.sittings) do
        if sitting.day >= snap.today - C.TONIGHT_DAYS then
            sittings[#sittings + 1] = { day = sitting.day, open = sitting.open, end_ts = sitting.end_ts,
                utc_offset_min = sitting.utc_offset_min }
        end
    end
    return { today = snap.today, sittings = sittings }
end

local function gather(data)
    local profile = require("readingprofile_profile")
    local story = require("readingprofile_story")
    local env, snap, parts = data.env, data.snap, data.parts
    local function words(item)
        return item and { big = profile.text(item.big, env), say = profile.text(item.says[1], env) } or nil
    end

    local facts = {}
    if snap.totals.sittings == 0 then return facts end
    local by_id = {}
    -- What it wants to remember is dropped: nobody has seen the page.
    local screens = story.screens(snap, parts, data.live, data.kept, C)
    for _i, item in ipairs(screens) do by_id[item.id] = item end
    for _i, id in ipairs(ORDER) do facts.line = facts.line or words(by_id[id]) end
    facts.telling = words(by_id.tell)
    -- The same without the week.
    for i = 1, #ORDER - 1 do facts.discovery = facts.discovery or words(by_id[ORDER[i]]) end

    if by_id.week and by_id.week.big[1] == "form.big" then
        local text = words(by_id.week)
        facts.week = { score = parts.form.score, band = parts.form.band, big = text.big, say = text.say }
    end
    if parts.type then
        local type_ = parts.type
        local name = type_.adjective and type_.adjective .. "_" .. type_.noun or type_.noun
        facts.type = profile.text({ "type." .. name, {}, 1 }, env)
    end
    if by_id.book then
        local title = snap.books[data.book_id].title
        facts.book = { left_s = parts.left.left_s, around_day = parts.day and parts.day.around_day,
            weekend = parts.day and parts.day.weekend,
            title = title ~= "" and title or nil }
    end
    -- One that can't be told costs only itself.
    local ok, book = pcall(last_book, data, words)
    if ok then facts.last_book = book else profile.report("the last book", book) end
    local is_fine, chapter = pcall(last_chapter, data)
    if is_fine then facts.last_chapter = chapter else profile.report("the last chapter", chapter) end
    facts.days = last_days(snap)
    local has_shelf, shelf = pcall(require("readingprofile_shelf").of, snap)
    if has_shelf then facts.shelf = shelf else profile.report("the shelf", shelf) end
    local has_quiz, questions = pcall(require("readingprofile_quiz").of, snap)
    if has_quiz then facts.questions = questions else profile.report("the questions", questions) end
    local function read_s(day) return snap.days[day] and snap.days[day].read_s or 0 end
    facts.today_s, facts.last_7_days_s = read_s(snap.today), 0
    for day = snap.today - 7, snap.today - 1 do facts.last_7_days_s = facts.last_7_days_s + read_s(day) end
    return facts
end

local function calculate(ui)
    local data, why = require("readingprofile_profile").load(ui or {})
    if not data then return nil, why end
    return gather(data), nil, evenings(data.own)
end

local function work()
    local ui = reader()
    local key = key_now(ui)
    if known and known.key == key then return end
    local ok, facts, why, evening = pcall(calculate, ui)
    if ok and why == "busy" and retries < MOST_RETRIES then
        retries = retries + 1
        UIManager:scheduleIn(RETRY_S, work)
        return
    end
    if not ok then require("readingprofile_profile").report("the facts for others", facts) end
    retries = 0
    known = { key = key, facts = ok and facts or nil, evening = ok and evening or nil }
    if not known.facts then return end
    local callbacks = waiting
    waiting = {}
    for callback in pairs(callbacks) do
        local is_fine, err = pcall(callback)
        if not is_fine then require("readingprofile_profile").report("another plugin", err) end
    end
end

local function work_soon()
    UIManager:unschedule(work)
    UIManager:scheduleIn(REST_S, work)
end

-- The question -------------------------------------------------------------------------

-- What the line says about the end of the chapter.
local function chapter(ui)
    local display = ui and ui.readingprofile and ui.readingprofile.display
    local line = display and display.text and not display.is_book and not display.is_part and display.line
    if not line then return nil end
    return line.minutes and { left_s = 60 * line.minutes } or nil
end

-- The usual end of the evening, in minutes after midnight, if that much still fits before it now.
local function fits_before(left_s)
    if not known.evening then return nil end
    local ts, offset = recorder.wall()
    local plan = require("readingprofile_tonight").of(known.evening, { ts = ts, utc_offset_min = offset }, left_s, C)
    return plan and plan.fits and plan.at or nil
end

function api.facts(callback)
    local ok, facts = pcall(function()
        if not recorder.is_running() then return { is_recording = false } end
        local ui = reader()
        if known and known.key == key_now(ui) then
            -- A copy: what others do with it is their business.
            local copy = known.facts and util.tableDeepCopy(known.facts)
            if copy then
                copy.is_recording, copy.chapter = true, chapter(ui)
                if copy.last_chapter then copy.last_chapter.fits_before = fits_before(copy.last_chapter.left_s) end
            end
            return copy
        end
        if type(callback) == "function" then waiting[callback] = true end
        recorder.when_ready(work_soon)
        return nil
    end)
    if ok and facts then return facts end
    if not ok then require("readingprofile_profile").report("the facts for others", facts) end
    return nil, "not_ready"
end

function api.clear()
    known = nil
    local files = package.loaded["readingprofile_files"]
    if files then files.forget() end
    if api.on_clear then api.on_clear() end
end

return api
