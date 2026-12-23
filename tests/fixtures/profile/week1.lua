-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The eighth day: the first week is over, the finish day is a first guess.
local build = dofile(TEST_ROOT .. "/tests/fixtures/profile/build.lua")
return build.fixture(8, {
    parts = { left = true, day = { around_day = build.FIRST_DAY + 46, by_day = build.FIRST_DAY + 55, first_guess = true } },
    screens = {
        { "week", "firstweek.big", "firstweek.s1" }, { "book", "book.big", "book.s1", "book.guess" },
        { "best", "best.big", "best.s1", "best.s2" }, { "more", "more.big" }, { "last", "last.big" },
    } })
