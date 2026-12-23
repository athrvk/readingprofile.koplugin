-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Time left and the finish day on the made-up people. Needs RP_PEOPLE_DIR; see
snapshot_people.lua. Asked at every opening of a book, and again wherever a
sitting begins without one (the device woke with the book still open): the page
can be looked at there too. Only what was read before is known.

With RP_ROWS=file each of them is also written there, one line each:

    reader book earlier_ones today guess|sure|early|far has_time_left
    days_left days_shown by_shown left_s true_left_s read_s ended_at others opening
]]

local classify = require("readingprofile_classify")
local finish = require("readingprofile_finish")
local jsonl = require("readingprofile_jsonl")
local speedmodel = require("readingprofile_speedmodel")
local people = assert(loadfile(TEST_ROOT .. "/tests/logic/snapshot_people.lua"))("builder")

local C = people.constants({ BAND_MIDDAY_H = 11, BAND_EVENING_H = 18, BAND_NIGHT_H = 21 })
-- Every date is worked out, so that the ones the page leaves out can be judged too.
local SHOW_DAYS = C.FINISH_SHOW_DAYS
C.FINISH_SHOW_DAYS = 60

local function truth_of(path)
    local read_s = {}
    for line in io.lines((path:gsub("([^/]+)%.jsonl$", "truth/%1.truth.jsonl"))) do
        local row = assert(jsonl.decode(line))
        read_s[row.id] = row.read_s
    end
    return read_s
end

-- Everything an opening said, and what came true.
local function openings(path)
    local history, truth = people.read(path), truth_of(path)
    local b, model, found, opened = people.builder(C), speedmodel.new(nil, nil, C), {}, {}
    for _, item in ipairs(history.rows) do
        local kind, row = item[1], item[2]
        if kind == "book" then
            model:set_language(row.id, row.text_language)
        elseif kind == "page_view" then
            local book = b.books[row.book_id]
            local opening = row.entered_by == "open"
            local previous = b.previous
            local starts = b.slept or previous
                and row.start_ts - (previous.start_ts + (previous.total_s or 0)) > C.SITTING_GAP_S
            if (opening or starts) and book.first_day and not book.finished_day then
                local snap = b:snapshot(row.start_ts, row.utc_offset_min)
                local layout = history.layouts[row.layout_id] or {}
                local live = { book_id = row.book_id, is_scrolling = layout.view_mode == "scroll",
                    screens_left = math.ceil((row.page_count - row.page + 1) / history.steps[row.layout_id]) }
                local wpm, low, high = model:clean_wpm(row.book_id)
                local speed = { lang = book.lang, wpm = wpm, low = low, high = high,
                    learning = model:learning(row.book_id) }
                local settled = finish.settled(snap, speed, C)
                local left = finish.left(live, snap, settled and function(units, turns)
                    return model:predict(row.book_id, units, turns).mid_s
                end or nil)
                -- The day doesn't need the speed: worked out without it too, but only shown with it.
                local units_left = book.units_per_page and live.screens_left * book.units_per_page
                local day, why = finish.day(snap, row.book_id, units_left, C)
                local others = 0
                for id, other in pairs(snap.books) do
                    if id ~= row.book_id and not other.finished_day and (other.last_day or 0) >= snap.today - 7 then
                        others = others + 1
                    end
                end
                opened[row.book_id] = (opened[row.book_id] or 0) + 1
                found[#found + 1] = { reader = history.header.truth.reader, book = row.book_id,
                    before = opened[row.book_id] - 1, today = snap.today, day = day, why = why, left = left,
                    opening = opening, read_before = book.read_s, true_before = book.true_s or 0, others = others }
            end
            local units = classify.units(row)
            local expected = units and units > 0 and model:expected_page_s(row.book_id, units) or nil
            local obs = classify.observation(row, expected, C, model:learning(row.book_id))
            if obs then model:update(obs) end
            book.true_s = (book.true_s or 0) + (truth[row.id] or 0)
        end
        b:add(kind, row)
        if kind == "book_event" then
            local book = b.books[row.book_id]
            if book.finished_day and not book.finished_read_s then
                book.finished_read_s, book.finished_true_s = book.read_s, book.true_s or 0
                book.ended_at = book.furthest
            elseif not book.finished_day then
                book.finished_read_s = nil
            end
        end
    end
    for _, one in ipairs(found) do
        local book = b.books[one.book]
        if book.finished_day then
            one.days_left = book.finished_day - one.today
            one.read_s = book.finished_read_s - one.read_before
            one.true_s = book.finished_true_s - one.true_before
            one.ended_at = book.ended_at
        end
    end
    return found
end

local function median(values)
    table.sort(values)
    return values[math.floor((#values + 1) / 2)] or 0
end

local function percent(n, all)
    return 100 * n / math.max(1, all)
end

-- One line of figures about shown dates.
local function report(label, list)
    local n, never, errors, within, held = 0, 0, {}, { 0, 0, 0 }, 0
    for _, one in ipairs(list) do
        if not one.days_left then
            never = never + 1
        else
            n = n + 1
            local off = math.abs(one.day.around_day - one.today - one.days_left)
            errors[n] = off
            for i, limit in ipairs({ 2, 4, 7 }) do
                if off <= limit then within[i] = within[i] + 1 end
            end
            if not one.day.by_day or one.today + one.days_left <= one.day.by_day then held = held + 1 end
        end
    end
    print(string.format("FINISH %-34s n=%5d  off by %2d days (median)  within 2: %3.0f%%  4: %3.0f%%  7: %3.0f%%"
        .. "  done by by_day: %3.0f%%  never finished: %d", label, n, median(errors), percent(within[1], n),
        percent(within[2], n), percent(within[3], n), percent(held, n), never))
end

return {
    ["the finish day and the time left"] = function()
        local files = people.files()
        if not files then return end
        local all = {}
        for _, path in ipairs(files) do
            for _, one in ipairs(openings(path)) do all[#all + 1] = one end
        end
        local out = os.getenv("RP_ROWS") and io.open(os.getenv("RP_ROWS"), "w")
        local shown, firsts = { guess = {}, sure = {}, guess_any = {} }, { guess = {}, sure = {}, guess_any = {} }
        local seen, none, ratios, opened = {}, { early = 0, far = 0 }, {}, 0
        local near, far, near_guess, near_first = {}, {}, {}, {}
        local function keep(kind, one)
            table.insert(shown[kind], one)
            local key = kind .. " " .. one.reader .. " " .. one.book
            if not seen[key] then
                seen[key] = true
                table.insert(firsts[kind], one)
            end
        end
        for _, one in ipairs(all) do
            local day = one.day
            if day then
                assert(day.around_day >= one.today)
                assert(not day.by_day or day.by_day >= day.around_day)
                if one.left then
                    local is_near = day.around_day - one.today <= SHOW_DAYS
                    if day.first_guess then keep("guess_any", one) end
                    table.insert(is_near and near or far, one)
                    if is_near and day.first_guess then table.insert(near_guess, one) end
                    local key = "near " .. one.reader .. " " .. one.book
                    if is_near and not seen[key] then
                        seen[key] = true
                        table.insert(near_first, one)
                    end
                    if one.opening then
                        keep(day.first_guess and "guess" or "sure", one)
                    end
                end
            elseif one.opening then
                none[one.why] = none[one.why] + 1
            end
            if one.opening then opened = opened + 1 end
            if one.opening and one.left and one.days_left and one.read_s > 600 then
                ratios[#ratios + 1] = one.left.left_s / one.read_s
            end
            if out then
                local function text(value) return value == nil and "-" or tostring(value) end
                out:write(table.concat({ one.reader, one.book, one.before, one.today,
                    day and (day.first_guess and "guess" or "sure") or one.why, one.left and 1 or 0,
                    text(one.days_left), day and day.around_day - one.today or "-",
                    day and day.by_day and day.by_day - one.today or "-", text(one.left and one.left.left_s),
                    text(one.true_s), text(one.read_s), text(one.ended_at), one.others,
                    one.opening and 1 or 0 }, "\t") .. "\n")
            end
        end
        if out then out:close() end
        report("first guess, every opening", shown.guess)
        report("first guess, once per book", firsts.guess)
        report("first guess, every sitting", shown.guess_any)
        report("first guess, first sitting of a book", firsts.guess_any)
        report("later, every opening", shown.sure)
        report("later, once per book", firsts.sure)
        report("shown, every sitting", near)
        report("shown, first date of a book", near_first)
        report("shown first guess, every sitting", near_guess)
        report("left out as too far, every sitting", far)
        print(string.format("FINISH %d openings: %d too early for a day, %d further than 60 days", opened, none.early,
            none.far))
        table.sort(ratios)
        if #ratios > 0 then
            print(string.format("FINISH time left against the reading time it took: %.2f (median), "
                .. "80%% from %.2f to %.2f, n=%d", median(ratios), ratios[math.ceil(#ratios * 0.1)],
                ratios[math.ceil(#ratios * 0.9)], #ratios))
        end
    end,
}
