-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
How often "this weekend" comes true for the made-up people. Needs RP_PEOPLE_DIR; see
snapshot_people.lua. Asked whenever a sitting begins, with what was known then. A book that is
never finished counts as not finished; a weekend after the end of a history isn't asked for.

With RP_ROWS=file each is also written there:
    reader book today days_to_sunday share_by_sunday around_in_days true_days|- left_s first_guess
]]

local finish = require("readingprofile_finish")
local speedmodel = require("readingprofile_speedmodel")
local classify = require("readingprofile_classify")
local people = assert(loadfile(TEST_ROOT .. "/tests/logic/snapshot_people.lua"))("builder")
local C = people.constants({ BAND_MIDDAY_H = 11, BAND_EVENING_H = 18, BAND_NIGHT_H = 21 })

local function asked(path)
    local history = people.read(path)
    local b, model, found = people.builder(C), speedmodel.new(nil, nil, C), {}
    local last_day
    for _, item in ipairs(history.rows) do
        local kind, row = item[1], item[2]
        if kind == "book" then
            model:set_language(row.id, row.text_language)
        elseif kind == "page_view" then
            local book, previous = b.books[row.book_id], b.previous
            local starts = row.entered_by == "open" or b.slept or previous
                and row.start_ts - (previous.start_ts + (previous.total_s or 0)) > C.SITTING_GAP_S
            if starts and book.first_day and not book.finished_day then
                local snap = b:snapshot(row.start_ts, row.utc_offset_min)
                local layout = history.layouts[row.layout_id] or {}
                local live = { book_id = row.book_id, is_scrolling = layout.view_mode == "scroll",
                    screens_left = math.ceil((row.page_count - row.page + 1) / history.steps[row.layout_id]) }
                local wpm, low, high = model:clean_wpm(row.book_id)
                local settled = finish.settled(snap, { lang = book.lang, wpm = wpm, low = low, high = high,
                    learning = model:learning(row.book_id) }, C)
                local left = settled and finish.left(live, snap, function(units, turns)
                    return model:predict(row.book_id, units, turns).mid_s
                end)
                local day = left and finish.day(snap, row.book_id, left.units_left, C)
                if day then
                    found[#found + 1] = { book = row.book_id, today = snap.today, day = day, left_s = left.left_s }
                end
                last_day = snap.today
            end
            local units = classify.units(row)
            local expected = units and units > 0 and model:expected_page_s(row.book_id, units) or nil
            local obs = classify.observation(row, expected, C, model:learning(row.book_id))
            if obs then model:update(obs) end
        end
        b:add(kind, row)
    end
    for _, one in ipairs(found) do
        one.reader, one.finished = history.header.truth.reader, b.books[one.book].finished_day
        one.to_sunday = (3 - one.today) % 7
        one.is_over = one.today + one.to_sunday <= last_day
    end
    return found
end

return {
    ["a weekend that is called likely mostly comes true"] = function()
        local files = people.files()
        if not files then return end
        local out = os.getenv("RP_ROWS") and assert(io.open(os.getenv("RP_ROWS"), "w"))
        local said, kept = 0, 0
        for _, path in ipairs(files) do
            for _, one in ipairs(asked(path)) do
                local days = one.finished and one.finished - one.today
                if one.is_over then
                    if one.day.weekend == "likely" then
                        said = said + 1
                        if days and days <= one.to_sunday then kept = kept + 1 end
                    end
                    if out then
                        out:write(table.concat({ one.reader, one.book, one.today, one.to_sunday, one.day.by_sunday,
                            one.day.around_day - one.today, days or "-", math.floor(one.left_s),
                            one.day.first_guess and 1 or 0 }, "\t"), "\n")
                    end
                end
            end
        end
        if out then out:close() end
        print(("WEEKEND likely: said %d times, came true %.0f%%"):format(said, 100 * kept / math.max(1, said)))
    end,
}
