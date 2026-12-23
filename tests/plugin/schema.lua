-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Example plugin spec: the whole schema on the SQLite that KOReader ships.
local SQ3 = require("lua-ljsqlite3/init")
local schema = require("readingprofile_schema")

local function create()
    local conn = SQ3.open(":memory:")
    for _, sql in ipairs(schema.statements) do conn:exec(sql) end
    return conn
end

return {
    ["columns match the lists, in order"] = function()
        local conn = create()
        for name, columns in pairs(schema.tables) do
            local info = conn:exec("PRAGMA table_info('" .. name .. "')")
            assert_eq(info and info.name, columns, name)
        end
        conn:close()
    end,

    ["running it twice is harmless"] = function()
        local conn = create()
        for _, sql in ipairs(schema.statements) do conn:exec(sql) end
        conn:close()
    end,

    ["a page view with only its essentials is accepted"] = function()
        local conn = create()
        local stmt = conn:prepare("INSERT INTO page_view (id, book_id, start_ts, words) VALUES (?, ?, ?, ?)")
        stmt:bind(7, 1, 1000.25, nil):step()
        stmt:close()
        local id, ts, words, label = conn:rowexec("SELECT id, start_ts, words, page_label FROM page_view")
        assert_eq(tonumber(id), 7)
        assert_eq(ts, 1000.25)
        assert_eq(words, nil)
        assert_eq(label, nil)
        conn:close()
    end,
    ["ids are not reused after a delete"] = function()
        local conn = create()
        conn:exec("INSERT INTO coverage (ts, kind) VALUES (1, 'app_start')")
        conn:exec("DELETE FROM coverage")
        conn:exec("INSERT INTO coverage (ts, kind) VALUES (2, 'app_start')")
        assert_eq(tonumber((conn:rowexec("SELECT id FROM coverage"))), 2)
        conn:close()
    end,
}
