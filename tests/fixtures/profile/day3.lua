-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Three evenings: the time left is known, the finish day is not.
local build = dofile(TEST_ROOT .. "/tests/fixtures/profile/build.lua")
return build.fixture(3, { parts = { left = true, day_why = "early" }, screens = {
    { "week", "sofar.big", "sofar.s1" }, { "book", "book.left", "book.where", "book.wait" },
    { "more", "more.big" }, { "last", "last.big" },
} })
