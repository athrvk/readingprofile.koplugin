-- SPDX-License-Identifier: AGPL-3.0-or-later
local eta = require("readingprofile_eta")

return {
    ["every length of time, rounded so that it says no more than we know"] = function()
        for _, case in ipairs({
            { 1, 1 }, { 60, 1 }, { 89, 1 }, { 90, 2 }, { 780, 13 }, { 1229, 20 }, { 3569, 59 }, { 3600, 60 },
            -- Above an hour steps of 5 minutes, above three hours of 30.
            { 3601, 60 }, { 3749, 60 }, { 3750, 65 }, { 5400, 90 }, { 10800, 180 }, { 10801, 180 }, { 11700, 210 },
            { 13200, 210 }, { 86400, 1440 },
        }) do
            assert_eq(eta.chapter_line({ mid_s = case[1], learning = false, is_last_page = false }),
                { key = "left", minutes = case[2] }, case[1])
        end
    end,
    ["a wide range: said roughly, or not at all"] = function()
        for _, case in ipairs({
            -- Minutes: low, middle, high; what is said, and whether it is a rough time.
            { 40, 53, 71, 55, true }, { 42, 58, 74, 60, true }, { 30, 44, 66, 45, true }, { 18, 27, 40, 25, true },
            { 75, 101, 140, 105, true }, { 91, 123, 186, 120, true }, { 112, 170, 250, 180, true },
            -- Narrow enough, by the ratio or in minutes.
            { 44, 53, 63, 53 }, { 5, 9, 18, 9 }, { 100, 125, 149, 125 },
            { 26, 55, 79, "learning" },
        }) do
            local line = eta.chapter_line({ low_s = 60 * case[1], mid_s = 60 * case[2], high_s = 60 * case[3] })
            assert_eq(line, case[4] == "learning" and { key = "learning" }
                or { key = "left", minutes = case[4], about = case[5] }, case[2])
        end
        assert_eq(eta.chapter_line({ low_s = 60, mid_s = 3000, high_s = 9000, is_last_page = true }),
            { key = "last_page", minutes = 50 })
        local C = require("readingprofile_constants").with({ ROUGH_RATIO = 5, UNKNOWN_RATIO = 9 })
        assert_eq(eta.chapter_line({ low_s = 1800, mid_s = 3180, high_s = 7200 }, C), { key = "left", minutes = 53 })
    end,
    ["the last page is named, and still has its minutes"] = function()
        assert_eq(eta.chapter_line({ mid_s = 50, is_last_page = true }), { key = "last_page", minutes = 1 })
        assert_eq(eta.chapter_line({ mid_s = 50, is_last_page = "yes" }), { key = "left", minutes = 1 })
    end,
    ["while the speed is learned nothing else counts"] = function()
        assert_eq(eta.chapter_line({ learning = true }), { key = "learning" })
        assert_eq(eta.chapter_line({ learning = true, mid_s = 600, is_last_page = true }), { key = "learning" })
    end,
    ["nothing without a time that can be true"] = function()
        for _, mid_s in ipairs({ 0, -1, -1e300, 0 / 0, 1 / 0, -1 / 0, 86401, 1e300, "600", true, {} }) do
            assert_eq(eta.chapter_line({ mid_s = mid_s, is_last_page = true }), { key = "none" }, tostring(mid_s))
        end
        assert_eq(eta.chapter_line({}), { key = "none" })
        assert_eq(eta.chapter_line(), { key = "none" })
    end,
    ["it never goes up while the estimate goes down"] = function()
        local before = 1 / 0
        for mid_s = 86400, 1, -7 do
            local minutes = eta.chapter_line({ mid_s = mid_s }).minutes
            assert_eq(minutes <= before and minutes >= 1, true, mid_s)
            before = minutes
        end
        before = 1 / 0
        for mid_s = 86400, 1800, -7 do
            local minutes = eta.chapter_line({ mid_s = mid_s, low_s = mid_s / 1.5, high_s = mid_s * 1.5 }).minutes
            assert_eq(minutes <= before, true, mid_s)
            before = minutes
        end
    end,
}
