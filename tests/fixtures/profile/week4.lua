-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The twenty-ninth day. `changes`: is_new for the day the type arrives.
local build = dofile(TEST_ROOT .. "/tests/fixtures/profile/build.lua")
local promises = {}
for i, err_s in ipairs({ 30, -50, 80, 100, -110, 20, 115, 300, -240, 60, 90, -30, 400, 10, 70, 260, -20, 500, 45, 330, 190 }) do
    promises[i] = { day = build.FIRST_DAY + 2 + i, err_s = err_s }
end
local type_screen = { "type", "type.steady_owl", "noun.owl", "adjective.steady" }
local fixture = build.fixture(29, {
    parts = { left = true, day_why = "far",
        form = { score = 66, band = "full", part = "T", n = 21, young = false,
            this = { read_s = 17760, days = 6, sitting_s = 1740 }, usual = { read_s = 12360, days = 5, sitting_s = 2100 } },
        tells = { { id = "stop", key = "stop", tier = 3, figure = "stop", values = { k = 15, n = 20 } },
            { id = "begin", key = "begin", tier = 3, figure = "begin", values = { k = 17, n = 20, from = 21, to = 23 } } },
        type = { adjective = "steady", noun = "owl", scores = {}, is_new = false, proof = { days = 28,
            noun = { percent = 92, band = "n" }, adjective = { days = 21, recorded = 28 },
            shares = { m = 0, d = 0.06, e = 0.02, n = 0.92 },
            weekdays = { 0.09, 0.08, 0.11, 0.17, 0.05, 0.19, 0.31 } } } },
    kept = { adjective = "steady", noun = "owl", since_day = build.FIRST_DAY + 27, past = {} },
    -- On this day the telling is number 20809 % 2 + 1 = 2.
    screens = {
        { "week", "form.big", "form.full", "form.T" }, { "book", "book.left", "book.where" },
        { "tell", "tell.begin.big", "tell.begin.s1" }, type_screen,
        { "best", "best.big", "best.s1", "best.s2" }, { "close", "close.big", "close.s1" }, { "last", "last.big" },
    } })
fixture.snap.promises = promises
return fixture
