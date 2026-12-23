-- SPDX-License-Identifier: AGPL-3.0-or-later
return {
    ["KOReader can load the plugin's description"] = function()
        local meta = dofile(TEST_ROOT .. "/_meta.lua")
        assert_eq(meta.name, nil, "KOReader takes the name from main.lua and warns about this one")
        assert_eq(meta.version:match("^%d+%.%d+%.%d+$"), meta.version)
        assert_eq(type(meta.fullname), "string")
        assert_eq(type(meta.description), "string")
    end,
}
