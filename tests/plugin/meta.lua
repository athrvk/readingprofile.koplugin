-- SPDX-License-Identifier: AGPL-3.0-or-later
return {
    ["KOReader can load the plugin's description"] = function()
        local meta = dofile(TEST_ROOT .. "/_meta.lua")
        assert_eq(meta.name, nil, "KOReader takes the name from main.lua and warns about this one")
        local final = meta.version:gsub("%-beta%.%d+$", "")
        assert_eq(final:match("^%d+%.%d+%.%d+$"), final, "like 0.3.0 or 0.3.0-beta.2, as the tag says")
        assert_eq(type(meta.fullname), "string")
        assert_eq(type(meta.description), "string")
    end,
}
