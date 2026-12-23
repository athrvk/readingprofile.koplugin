-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Everything at once: the type is new today, two books, the best wordings.
local week4 = dofile(TEST_ROOT .. "/tests/fixtures/profile/week4.lua")
week4.parts.type.is_new = true
week4.kept.since_day = week4.snap.today
table.insert(week4.screens, 1, table.remove(week4.screens, 4))
return week4
