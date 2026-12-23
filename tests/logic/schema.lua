-- SPDX-License-Identifier: AGPL-3.0-or-later
local schema = require("readingprofile_schema")

local TABLES = { "meta", "book", "book_event", "toc_snapshot", "layout", "page_view",
    "reader_event", "coverage", "prediction", "perf", "model_state" }

local function set(list)
    local s = {}
    for _, v in ipairs(list) do
        assert_eq(s[v], nil, "listed twice: " .. v)
        s[v] = true
    end
    return s
end

-- "table.column" must exist.
local function check_column(path)
    local t, c = path:match("^([%w_]+)%.([%w_]+)$")
    assert_eq(schema.tables[t] ~= nil and set(schema.tables[t])[c] == true, true, path)
end

return {
    ["version and tables"] = function()
        assert_eq(schema.version, 4)
        for n = 1, schema.version - 1 do assert_eq(type(schema.migrations[n]), "table", "to " .. n + 1) end
        assert_eq(#schema.migrations, schema.version - 1)
        local n = 0
        for _ in pairs(schema.tables) do n = n + 1 end
        assert_eq(n, #TABLES)
        for _, name in ipairs(TABLES) do
            assert_eq(type(schema.tables[name]), "table", name)
            set(schema.tables[name])
        end
    end,
    -- KOReader's SQLite wrapper splits statements on every semicolon.
    ["statements hold no semicolons or comments"] = function()
        local all = { unpack(schema.statements) }
        for _, migration in ipairs(schema.migrations) do
            for _, sql in ipairs(migration) do all[#all + 1] = sql end
        end
        for _, sql in ipairs(all) do
            assert_eq(sql:find(";", 1, true), nil, sql)
            assert_eq(sql:find("--", 1, true), nil, sql)
        end
    end,
    ["tables: ids that are never reused, all exported but the two private ones"] = function()
        -- Every row table has an id that is never reused.
        do
            local created = {}
            for _, sql in ipairs(schema.statements) do
                local name = sql:match("^CREATE TABLE IF NOT EXISTS ([%w_]+)")
                if name then created[name] = sql end
            end
            for _, name in ipairs(TABLES) do
                if name ~= "meta" and name ~= "model_state" then
                    assert_eq(schema.tables[name][1], "id", name)
                    assert_eq(created[name]:find("id INTEGER PRIMARY KEY AUTOINCREMENT", 1, true) ~= nil,
                        true, name)
                end
            end
        end
        -- Export order covers every table but the two private ones.
        do
            assert_eq(schema.export_order, { "book", "layout", "toc_snapshot", "book_event", "coverage",
                "page_view", "reader_event", "prediction", "perf" })
        end
        -- Json, enum and share-safe entries name real columns.
        do
            for path in pairs(schema.json_columns) do check_column(path) end
            for path in pairs(schema.enums) do check_column(path) end
            for path, rule in pairs(schema.share_safe) do
                check_column(path)
                assert_eq(set({ "keep", "drop", "hash", "day", "round" })[rule], true, path)
            end
        end
    end,
    ["every column: a share-safe rule, an offset for a time, a model for a prediction"] = function()
        -- Every column has a share-safe rule.
        -- A new column must not slip into a share-safe export undecided.
        do
            for name, columns in pairs(schema.tables) do
                for _, column in ipairs(columns) do
                    local path = name .. "." .. column
                    assert_eq(schema.share_safe[path] ~= nil, true, path)
                end
            end
            for _, name in ipairs({ "meta", "model_state" }) do
                for _, column in ipairs(schema.tables[name]) do
                    assert_eq(schema.share_safe[name .. "." .. column], "drop", "never exported: " .. name)
                end
            end
        end
        -- Share-safe rules cover everything that names a book or a time.
        do
            local rules = schema.share_safe
            for _, path in ipairs({ "book.title", "book.authors", "book.series", "book.keywords",
                "book.total_words", "page_view.chapter_pages_left", "page_view.words", "page_view.wl_hist", "page_view.start_xp",
                "page_view.ink_summary", "prediction.words_left", "prediction.shown_text",
                "prediction.shown_value", "prediction.pace_s_per_word", "perf.value" }) do
                assert_eq(rules[path], "drop", path)
            end
            -- An exact fraction would give the dropped page count back.
            assert_eq(rules["page_view.progress"], "round")
            assert_eq(rules["book.first_seen_progress"], "round")
            assert_eq(rules["prediction.p_stop"], "round")
            assert_eq(rules["book.md5"], "hash")
            assert_eq(rules["toc_snapshot.toc_hash"], "hash")
            assert_eq(rules["toc_snapshot.items_json"], "drop")
            for _, name in ipairs(schema.export_order) do
                for _, column in ipairs(schema.tables[name]) do
                    local path = name .. "." .. column
                    if column == "ts" or column:match("_ts$") then assert_eq(rules[path], "day", path) end
                    if column:match("utc_offset_min$") then assert_eq(rules[path], "drop", path) end
                    if column:match("_xp$") then assert_eq(rules[path], "drop", path) end
                end
            end
        end
        -- Every ts has a utc offset.
        do
            for name, columns in pairs(schema.tables) do
                local s = set(columns)
                if s.ts or s.start_ts then assert_eq(s.utc_offset_min, true, name) end
            end
        end
        -- Predictions and saved state name the model and its weights.
        do
            for _, name in ipairs({ "prediction", "model_state" }) do
                local s = set(schema.tables[name])
                assert_eq(s.model_version, true, name)
                assert_eq(s.weights_version, true, name)
            end
        end
    end,
    ["enum values"] = function()
        assert_eq(schema.enums["page_view.entered_by"],
            { "forward", "back", "jump", "open", "close", "sleep", "rerender" })
        assert_eq(schema.enums["page_view.left_by"], schema.enums["page_view.entered_by"])
        assert_eq(schema.enums["page_view.turn_method"], { "tap", "swipe", "key", "auto" })
        assert_eq(schema.enums["page_view.sleep_cause"], { "button", "cover", "software", "unknown" })
        assert_eq(schema.enums["page_view.wake_cause"], schema.enums["page_view.sleep_cause"])
        assert_eq(schema.enums["prediction.shown_key"], { "learning", "ends_at", "left", "none", "last_page",
            "short", "long_ends_at", "long_left", "here" })
    end,
}
