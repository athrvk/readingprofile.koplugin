-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The line when a book is opened: which words, when not, and that it is never in the way.
local DataStorage = require("datastorage")
local Event = require("ui/event")
local Key = require("device/key")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local BOOK = DataStorage:getDataDir() .. "/opening.epub"
books.nested(BOOK)

local function start(on)
    local recorder = reader.start_plugin()
    G_reader_settings:saveSetting("readingprofile", { line_hint = true, installed = true, opening = on })
    return recorder
end

local function band()
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == "readingprofile_opening" then return widget end
    end
end

-- A history as of four weeks, and a book that takes `left_s` more.
local function history_of(changes)
    changes = changes or {}
    local f = dofile(TEST_ROOT .. "/tests/fixtures/profile/week4.lua")
    local snap, book = f.snap, f.snap.books[1]
    -- Now: 9 pm of the next day, not read yet.
    snap.today = snap.today + 1
    snap.days[snap.today] = { read_s = 0, pages = 0, units = 0, sittings = 0, books = {}, hours = {}, reading = false, recorded = true,
        band_s = { m = 0, d = 0, e = 0, n = 0 }, again = 0, slept = 0, text_pages = 0, end_pages = 0 }
    reader.utc_offset_min = 0
    reader.wall = snap.today * 86400 + (changes.hour or 21) * 3600
    book.last_day = snap.today - (changes.away or 1)
    book.finished_day = changes.finished_day
    if changes.snap then changes.snap(snap) end
    return { snap = snap, kept = changes.kept or {}, speeds = {}, book_id = 1, is_recording = true,
        new_book = changes.new_book and function()
            return { lang = "en", predict = function(units) return units / 4 end }
        end,
        predict = not changes.unknown and function() return changes.left_s or 5 * 3600 end or nil }
end

-- Two seconds without input: the recorder loads the sums, and the line may come.
local function rest()
    if band() then return end
    reader.run_timers(2.5)
    reader.run_timers(0.1)
end

-- Opens the book with this history. Returns ui, the words, what was kept.
local function open(changes)
    local recorder, kept, words = reader.recorder, nil, nil
    local screen = require("readingprofile_screen")
    local real_band, real_profile, real_keep = screen.band, recorder.profile, recorder.keep
    screen.band = function(spec, ...)
        words = ((spec.big .. "\n" .. (spec.say or "")):gsub("\194\160", " ")
            :gsub("\226\128[\142-\143]", ""):gsub("\226\129[\166-\169]", ""))
        return real_band(spec, ...)
    end
    recorder.profile = changes and changes.profile or function() return history_of(changes) end
    recorder.keep = function(value) kept = value return true end
    if changes and changes.before then changes.before() end
    local ui = reader.open_new(BOOK)
    if changes and changes.at_first then changes.at_first(ui) end
    for _ = 1, changes and changes.rests or 1 do rest() end
    screen.band, recorder.profile, recorder.keep = real_band, real_profile, real_keep
    return ui, words, kept
end

local function expect(changes, pattern)
    local _, words = open(changes)
    assert_eq(words ~= nil and words:find(pattern) ~= nil, true, tostring(words) .. " / " .. pattern)
    assert_eq(band() ~= nil, true)
    reader.close()
end

-- As a finger does it.
local function touch(x, y)
    reader.gesture({ ges = "touch", pos = { x = x, y = y } })
    reader.tap(x, y)
end

return {
    ["each of its five sentences"] = function()
        start()
        expect({ left_s = 5 * 3600 }, "^Done around %d+ %a+\n")
        expect({ left_s = 900 }, "^You could finish tonight\n.*15 minutes")
        expect({ left_s = 900, hour = 10 }, "^You could finish today\n")
        expect({ left_s = 900, hour = 3 }, "^You could finish tonight\n")
        -- Too far for a date.
        expect({ left_s = 60 * 3600, snap = function(snap) snap.books[1].units_per_page = 1e5 end }, "^About 60 hours left\n")
        expect({ left_s = 5 * 3600, away = 12 }, "^Back after 12 days\n")
        reader.stop_plugin()
    end,

    ["nothing: unknown, finished, just closed, switched off, busy, error"] = function()
        local function none(what, changes)
            local lines, real = 0, logger.warn
            logger.warn = function(first, ...)
                if tostring(first):find("ReadingProfile", 1, true) then lines = lines + 1 else real(first, ...) end
            end
            local ok, ui, words = pcall(open, changes)
            logger.warn = real
            assert_eq({ ok, words, band() }, { true, nil, nil }, what)
            assert_eq(ui:getCurrentPage(), 1)
            reader.close()
            return lines
        end
        start()
        assert_eq(none("no settled speed, but had a line before", { unknown = true, kept = { opened = { day = 1 } } }), 0)
        none("said today", { unknown = true, kept = { early = history_of().snap.today } })
        none("too little known, finished", { unknown = true, finished_day = 20800 })
        none("finished", { finished_day = 20800 })
        none("closed a moment ago", { snap = function(snap)
            local last = snap.sittings[#snap.sittings]
            last.end_ts = reader.wall - 290
        end })
        none("busy", { profile = function() return nil, "busy" end })
        assert_eq(none("a failing model", { profile = function()
            local history = history_of()
            history.predict = function() error("secret") end
            return history
        end }), 1)
        reader.stop_plugin()
        start(false)
        none("switched off")
        reader.stop_plugin()
    end,

    ["too early: once a day, until the first real one"] = function()
        start()
        local early = "Getting to know you\nAfter a few days of reading, you’ll see here when you’ll finish."
        local _, words, kept = open({ unknown = true, kept = { said = { x = { 1 } } } })
        assert_eq(words, early)
        assert_eq({ kept.early, kept.said, kept.opened }, { history_of().snap.today, { x = { 1 } }, nil })
        reader.close()
        _, words = open({ unknown = true, kept = kept })
        assert_eq(words, nil, "once a day")
        reader.close()
        kept.early = kept.early - 1
        _, words = open({ unknown = true, kept = kept })
        assert_eq(words, early)
        reader.close()
        _, words, kept = open({ kept = kept })
        assert_eq(words:find("^Done around") ~= nil, true, words)
        reader.close()
        _, words = open({ unknown = true, kept = kept })
        assert_eq(words, nil)
        reader.stop_plugin()
    end,

    ["until the end of the book is known, the end of the chapter, each time"] = function()
        start()
        local class = getmetatable(open({ unknown = true }).readingprofile.display).__index
        reader.close()
        local real_left, real_estimate = class.chapter_left, class.estimate
        local asked, reads
        -- facts: of the chapter, or true while it is being counted.
        local function said(facts, kept, rests)
            asked, reads = 0, 0
            function class.chapter_left(self)
                asked = asked + 1
                -- It is still being counted when it is asked first.
                if asked == 1 or facts == true then return true end
                if not facts then return nil end
                class.estimate = function() return facts, facts, false end
                local left = real_left(self)
                class.estimate = real_estimate
                return left
            end
            local _, words, now_kept = open({ rests = rests or 3, profile = function()
                reads = reads + 1
                return history_of({ unknown = true, kept = kept })
            end })
            reader.close()
            return tostring(words), now_kept
        end
        each_case({
            { "a chapter", { mid_s = 35 * 60 }, "^You’ll finish this chapter around 21:35.*\nAbout 35 minutes left%.$" },
            { "a book without chapters", { mid_s = 35 * 60, is_book = true }, "^You’ll reach the end around 21:35" },
            { "nearly over", { mid_s = 59 }, "^Getting to know you" },
            { "longer than anyone reads on", { mid_s = 9 * 3600, is_book = true }, "^Getting to know you" },
            { "too unsure for the line on the page", { low_s = 900, mid_s = 2100, high_s = 3000 }, "^Getting to know you" },
            { "not known", nil, "^Getting to know you" },
        }, function(row)
            local words = said(row[2])
            assert_eq(words:find(row[3]) ~= nil, true, words)
        end)
        local _, kept = said({ mid_s = 2100 })
        assert_eq(reads, 1, "the history is read once, also after waiting")
        assert_eq(said({ mid_s = 2100 }, kept) ~= "nil", true, "again on the same day")
        said(true, nil, 9)
        assert_eq(asked, 5, "it doesn't wait for ever")
        reader.stop_plugin()
    end,

    ["a book that is new here: how many evenings it takes, on its first day"] = function()
        start()
        -- In the first rest its pages begin to be counted, one after the other.
        local function count_pages(ui)
            rest()
            -- As long as its first chapter is being counted, that line isn't lost to another one.
            local sampler = ui.readingprofile.opening.sampler
            if sampler then
                -- Other programs may be busy: that has a test of its own.
                sampler.is_slow = function() return false end
                sampler.has_to_wait = function() return true end
                for _ = 1, 20 do reader.run_timers(2.5) end
                assert_eq(band(), nil)
                sampler.has_to_wait = nil
                -- It looks less and less often.
                reader.run_timers(7)
            end
            for _ = 1, 80 do reader.run_timers(1) end
        end
        local function plain(snap)
            for id, book in pairs(snap.books) do book.text = nil end
            for id = 31, 33 do
                snap.books[id] = { lang = "en", first_day = 1, last_day = 2, finished_day = 2,
                    text = { units = 9000, sentences = 5000, pages = 40, words = 9000, uncommon = 1e4 } }
            end
        end
        local function new(snap) plain(snap) snap.books[1] = nil end
        local kept
        each_case({
            { "new", { new_book = true, unknown = true, snap = new },
                "^About %S+ of your usual evenings\nLonger sentences than in your last books: about %d+ words, not 2%.$" },
            { "read before", { new_book = true, unknown = true, snap = plain }, "^Getting to know you" },
            { "again on that day", { new_book = true, unknown = true, snap = new, again = true }, "^About %S+ of your usual evenings\n" },
        }, function(row)
            row[2].at_first = count_pages
            row[2].rests = 3
            if row[2].again then row[2].kept = kept end
            local ui, words, now_kept = open(row[2])
            kept = kept or now_kept
            if row[1] == "new" then
                local plugin, sampler = ui.readingprofile, ui.readingprofile.opening.sampler
                plugin.recorder.slept_view = function() return {} end
                plugin:afterSleep(7200)
                plugin.recorder.slept_view = nil
                assert_eq(plugin.opening.sampler == sampler and sampler:sample() ~= nil, true, "kept after a long sleep")
            end
            assert_eq(tostring(words):find(row[3]) ~= nil, true, tostring(words))
            reader.close()
        end)
        reader.stop_plugin()
    end,

    ["while pages are turned it waits for two seconds of rest, for five turns"] = function()
        for turns, comes in pairs({ [1] = true, [5] = true, [6] = false }) do
            start()
            local ui = open({ at_first = function()
                for i = 1, turns do
                    reader.swipe("west")
                    reader.run_timers(1)
                    assert_eq(band(), nil, "turn " .. i)
                end
            end })
            assert_eq({ band() ~= nil, ui:getCurrentPage() }, { comes, turns + 1 }, turns .. " turns")
            reader.stop_plugin()
        end
    end,

    ["it never loads the sums: it waits for them, or comes at once"] = function()
        start()
        local is_shown_at_once, asked = nil, 0
        local function profile()
            asked = asked + 1
            return history_of({})
        end
        local function at_first() is_shown_at_once = band() ~= nil end
        open({ profile = profile, at_first = at_first })
        assert_eq({ is_shown_at_once, asked, band() ~= nil }, { false, 1, true }, "after a rest")
        reader.close()
        open({ profile = profile, at_first = at_first })
        assert_eq({ is_shown_at_once, asked }, { true, 2 }, "they are loaded")
        reader.stop_plugin()

        start()
        local ui = open({ profile = profile, at_first = function()
            at_first()
            reader.swipe("west")
        end })
        assert_eq({ is_shown_at_once, asked, band() ~= nil }, { false, 3, true }, "at the next rest")
        assert_eq(ui:getCurrentPage(), 2)
        reader.stop_plugin()
    end,

    ["at every opening, also minutes after it was closed, with new words the next day"] = function()
        start()
        local _, first, kept = open({ left_s = 5 * 3600 })
        assert_eq(first ~= nil, true)
        reader.close()
        local _, again = open({ left_s = 5 * 3600, kept = kept, snap = function(snap)
            snap.sittings[#snap.sittings].end_ts = reader.wall - 310
        end })
        assert_eq(again ~= nil, true)
        reader.close()
        for _, item in pairs(kept.said) do item[1] = item[1] - 1 end
        local _, later = open({ left_s = 5 * 3600, kept = kept })
        assert_eq(later ~= nil and later ~= first, true, tostring(later))
        reader.stop_plugin()
    end,

    ["a tap on it only closes it; a tap elsewhere, a swipe or a key turns the page as well"] = function()
        start()
        each_case({
            -- There KOReader would turn the page, and further down open its menu.
            { "a tap on its upper edge", 1, function(place) touch(place.x + place.w * 0.9, place.y + 5) end },
            { "a tap on it", 1, function(place) touch(place.x + place.w * 0.9, place.y + place.h - 5) end },
            { "a tap above it", 2, function(place) reader.tap(place.x + place.w * 0.8, place.y - 20) end },
            { "a swipe", 2, function() reader.swipe("west") end },
            { "a key", 2, function() reader.input(Event:new("KeyPress", Key:new("RPgFwd", {}))) end },
        }, function(case)
            local ui = open({})
            case[3](band().dimen)
            assert_eq({ band() == nil, ui:getCurrentPage(), UIManager:getTopmostVisibleWidget() == ui }, { true, case[2], true })
            reader.close()
        end)
        reader.stop_plugin()
    end,

    ["asked for: as often as wanted, also right after the book was closed"] = function()
        start(false)
        local ui = open({})
        assert_eq(band(), nil, "switched off")
        local recorder, kept = reader.recorder, {}
        local profile, keep = recorder.profile, recorder.keep
        recorder.profile = function() return history_of({ kept = kept, finished_day = 20800,
            snap = function(snap) snap.sittings[#snap.sittings].end_ts = reader.wall - 60 end }) end
        recorder.keep = function(value) kept = value return true end
        local function ask()
            require("dispatcher"):execute({ readingprofile_left = true })
            reader.pump()
            local count = 0
            for widget in UIManager:topdown_widgets_iter() do
                if widget.name == "readingprofile_opening" then count = count + 1 end
            end
            return count
        end
        assert_eq({ ask(), ask(), kept.opened }, { 1, 1, nil })
        reader.swipe("west")
        assert_eq({ band(), ui:getCurrentPage() }, { nil, 2 })
        recorder.profile = function() return nil, "busy" end
        assert_eq(ask(), 0)
        assert_eq(UIManager:getTopmostVisibleWidget().text ~= nil, true, "a message")
        recorder.profile, recorder.keep = profile, keep
        reader.close()
        reader.stop_plugin()
    end,

    ["it goes after four seconds, and leaves nothing behind"] = function()
        start()
        local ui = open({})
        local it = band()
        reader.run_timers(5)
        assert_eq({ band(), it.sheet, it.timeout }, { nil, nil, nil })
        assert_eq({ UIManager:getTopmostVisibleWidget() == ui, ui:getCurrentPage() }, { true, 1 })
        reader.close()
        -- Closing the book before that.
        open({})
        it = band()
        reader.close()
        assert_eq({ band(), it.sheet, it.timeout }, { nil, nil, nil })
        reader.stop_plugin()
    end,

    ["above the status bar, and never over another window"] = function()
        start()
        local ui = open({})
        local bar = ui.view.footer_visible and ui.view.footer:getHeight() or 0
        assert_eq(band().dimen.y + band().dimen.h, require("device").screen:getHeight() - bar)
        reader.close()
        local InfoMessage = require("ui/widget/infomessage")
        local _, words = open({ before = function()
            UIManager:scheduleIn(0, function() UIManager:show(InfoMessage:new{ text = "Something else" }) end)
        end })
        assert_eq({ band() }, {}, tostring(words))
        reader.stop_plugin()
        -- When that is closed, after two more seconds.
        start()
        local window = InfoMessage:new{ text = "Something else" }
        open({ at_first = function()
            reader.input(function() UIManager:show(window) end)
            reader.run_timers(2.5)
            assert_eq(band(), nil)
            reader.input(function() UIManager:close(window) end)
            assert_eq(band(), nil)
        end })
        assert_eq(band() ~= nil, true)
        reader.stop_plugin()
    end,
}
