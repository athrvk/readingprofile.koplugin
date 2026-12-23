-- SPDX-License-Identifier: AGPL-3.0-or-later
-- A week with next to nothing, after a month of reading.
local build = dofile(TEST_ROOT .. "/tests/fixtures/profile/build.lua")
local sittings = {}
for _, item in ipairs(build.SITTINGS) do sittings[#sittings + 1] = item end
sittings[#sittings + 1] = { 38, 21, 30, 8, 3 }
sittings[#sittings + 1] = { 41, 22, 0, 14, 6 }
return build.fixture(43, { sittings = sittings, live = false,
    parts = { form = { score = 16, band = "quiet", part = "T", n = 35, young = false,
        this = { read_s = 1320, days = 2, sitting_s = 480 }, usual = { read_s = 12480, days = 5, sitting_s = 1740 } },
        type = { adjective = "steady", noun = "owl", scores = {}, is_new = false, proof = { days = 42,
            noun = { percent = 92, band = "n" }, adjective = { days = 24, recorded = 42 },
            shares = { m = 0, d = 0.06, e = 0.02, n = 0.92 },
            weekdays = { 0.09, 0.10, 0.11, 0.17, 0.05, 0.18, 0.30 } } } },
    kept = { adjective = "steady", noun = "owl", since_day = build.FIRST_DAY + 27, past = {} },
    screens = {
        { "week", "quiet.big", "quiet.s1", "quiet.s2" }, { "type", "type.steady_owl", "noun.owl", "adjective.steady" },
        { "best", "best.big", "best.s1", "best.s2" }, { "last", "last.big" },
    } })
