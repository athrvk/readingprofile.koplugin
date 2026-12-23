-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The fifteenth day, before any reading: the number arrives.
local build = dofile(TEST_ROOT .. "/tests/fixtures/profile/build.lua")
local sittings = {}
for _, item in ipairs(build.SITTINGS) do
    if item[1] < 15 then sittings[#sittings + 1] = item end
end
return build.fixture(15, { sittings = sittings,
    parts = { left = true, day = { around_day = build.FIRST_DAY + 45, by_day = build.FIRST_DAY + 52, first_guess = false },
        form = { score = 57, band = "normal", part = "T", young = true, this = { read_s = 14100, days = 4, sitting_s = 2400 },
            usual = { read_s = 13080, days = 6, sitting_s = 1680 } } },
    screens = {
        { "week", "form.big", "form.normal", "form.young" }, { "book", "book.big", "book.s1" },
        { "best", "best.big", "best.s1", "best.s2" }, { "more", "more.big" }, { "last", "last.big" },
    } })
