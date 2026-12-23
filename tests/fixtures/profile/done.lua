-- SPDX-License-Identifier: AGPL-3.0-or-later
-- A book finished today: that comes first, in place of "this book".
local week4 = dofile(TEST_ROOT .. "/tests/fixtures/profile/week4.lua")
week4.snap.books[1].finished_day = week4.snap.today
week4.snap.totals.finished = 1
week4.parts.left, week4.parts.day = nil, nil
table.remove(week4.screens, 2)
table.insert(week4.screens, 1, { "done", "done.big", "done.s1" })
return week4
