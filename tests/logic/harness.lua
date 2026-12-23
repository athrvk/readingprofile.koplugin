-- SPDX-License-Identifier: AGPL-3.0-or-later
-- If this one is wrong, the tables of all other specs can't be trusted.
return {
    ["a table runs all its rows and names every bad one"] = function()
        local ran = 0
        local ok, err = pcall(each_case, { { "one", 1 }, { "two", 2 }, { "three", 3 } }, function(row)
            ran = ran + 1
            assert_eq(row[2], 2)
        end)
        assert_eq({ ok, ran }, { false, 3 })
        assert_eq({ err:find("2 of 3", 1, true) ~= nil, err:find("[one]", 1, true) ~= nil,
            err:find("[two]", 1, true) ~= nil, err:find("[three]", 1, true) ~= nil }, { true, true, false, true }, err)
        assert_error(function() each_case({}, function() end) end, "without rows")
        each_case({ { "good" } }, function() end)
    end,
}
