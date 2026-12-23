-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Installed, nothing read yet.
local build = dofile(TEST_ROOT .. "/tests/fixtures/profile/build.lua")
return build.fixture(1, { sittings = {}, live = false, screens = {
    { "day0", "day0.big", "day0.s1" }, { "more", "more.big" }, { "last", "last.big" },
} })
