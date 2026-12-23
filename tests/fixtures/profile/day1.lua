-- SPDX-License-Identifier: AGPL-3.0-or-later
-- After the first evening. The speed is not settled.
local build = dofile(TEST_ROOT .. "/tests/fixtures/profile/build.lua")
return build.fixture(1, { screens = {
    { "week", "first.big", "first.s1", "first.s2" }, { "more", "more.big" }, { "last", "last.big" },
} })
