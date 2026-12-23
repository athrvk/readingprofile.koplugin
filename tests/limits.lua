-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The most tests a spec may have. The runner fails above it. tests/README.md says why.
return {
    most = 12,

    -- Older specs. These numbers may go down, never up; at 12 the line goes.
    ["logic/pageview"] = 13,
    ["logic/peoplesim"] = 14,
    ["logic/replay"] = 20,
    ["logic/speedmodel"] = 17,
    ["logic/story"] = 13,
    ["logic/tally"] = 16,
    ["plugin/display"] = 20,
    ["plugin/line"] = 15,
    ["plugin/profile"] = 19,
    ["plugin/profile_feed"] = 13,
    ["plugin/recorder"] = 17,
    ["plugin/replay"] = 22, -- logic/replay.lua with KOReader's database
    ["plugin/recorder_failures"] = 14,
    ["plugin/screen"] = 14,
    ["plugin/store"] = 13,
    ["plugin/store_failures"] = 19,
    ["plugin/store_wal"] = 14,
}
