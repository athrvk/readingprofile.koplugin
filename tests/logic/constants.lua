-- SPDX-License-Identifier: AGPL-3.0-or-later
local constants = require("readingprofile_constants")

return {
    ["design values"] = function()
        local C = constants.defaults
        assert_eq(C.SITTING_GAP_S, 600)
        assert_eq(C.PAUSE_CAP_MAX_S, 300)
        assert_eq(C.PAUSE_CAP_FACTOR, 4)
        assert_eq(C.UNCERTAIN_MIN_S, 60)
        assert_eq(C.UNCERTAIN_FACTOR, 3)
        assert_eq(C.MAX_READING_WPM, 900)
        assert_eq(C.MAX_READING_CPM, 2500)
        assert_eq(C.TURN_COST_S, 1)
        assert_eq(C.FIRST_SPEED_WPM, 240)
        assert_eq(C.NEW_BOOK_PRIOR_WORDS, 2000)
        assert_eq(C.LEARNING_WORDS, 1000)
        assert_eq(C.LEARNING_TURNS, 5)
    end,
    ["every constant is a finite number with an upper-case name"] = function()
        local n = 0
        for name, value in pairs(constants.defaults) do
            n = n + 1
            assert_eq(name:match("^[A-Z][A-Z0-9_]*$"), name)
            assert_eq(type(value), "number", name)
            assert_eq(value == value and math.abs(value) < math.huge, true, name)
        end
        assert_eq(n > 14, true)
    end,
    ["with() changes a copy only"] = function()
        local C = constants.with({ SITTING_GAP_S = 900 })
        assert_eq(C.SITTING_GAP_S, 900)
        assert_eq(C.TURN_COST_S, 1)
        assert_eq(constants.defaults.SITTING_GAP_S, 600)
        assert_eq(constants.with().SITTING_GAP_S, 600)
    end,
    ["with() rejects unknown names and values that are not numbers"] = function()
        assert_error(function() constants.with({ SITING_GAP_S = 1 }) end, "SITING_GAP_S")
        assert_error(function() constants.with({ SITTING_GAP_S = "900" }) end, "SITTING_GAP_S")
        assert_error(function() constants.with({ SITTING_GAP_S = 0 / 0 }) end, "SITTING_GAP_S")
        assert_error(function() constants.with({ SITTING_GAP_S = math.huge }) end, "SITTING_GAP_S")
    end,
    ["a misspelt or new name is an error, not nil"] = function()
        assert_error(function() return constants.defaults.NOPE end, "NOPE")
        assert_error(function() return constants.with({}).NOPE end, "NOPE")
        assert_error(function() constants.defaults.NOPE = 1 end, "NOPE")
    end,
}
