-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The history file when everything works: rows, lookups, migration, export.
-- What happens when it doesn't: store_failures.lua. store_wal.lua runs both
-- files a second time, with the other journal mode.
local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local jsonl = require("readingprofile_jsonl")
local schema = require("readingprofile_schema")
local store = require("readingprofile_store")

local WAL = ... == "wal"
local TS = 1767225600.25 -- 2026-01-01, just after midnight UTC
local VERSIONS = { plugin_version = "0.1.0", feature_version = 1 }

-- Other names in the second run: the data folder is the same in one process.
local files = 0
local function new_path()
    files = files + 1
    return DataStorage:getDataDir() .. (WAL and "/store_wal" or "/store") .. files .. ".sqlite3"
end

local function options(extra)
    local opts = { now = function() return TS, 330 end, wal = WAL }
    for name, value in pairs(VERSIONS) do opts[name] = value end
    for name, value in pairs(extra or {}) do opts[name] = value end
    return opts
end

local function open(path, extra)
    local s, err = store.open(path, SQ3, options(extra))
    assert_eq(err, nil, "open")
    return s
end

-- Reads one value past the store.
local function peek(path, sql)
    local conn = SQ3.open(path, "ro")
    local value = conn:rowexec(sql)
    conn:close()
    return type(value) == "cdata" and tonumber(value) or value
end

local function read_file(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local text = file:read("*a")
    file:close()
    return text
end

local function decode_lines(path)
    local list = {}
    for line in io.lines(path) do
        local row, err = jsonl.decode(line)
        assert_eq(err, nil, "line " .. #list + 1)
        list[#list + 1] = row
    end
    return list
end

local function page_view(book_id, layout_id, n)
    return {
        book_id = book_id, layout_id = layout_id, start_ts = TS + 60 * n, utc_offset_min = 330,
        page = n, page_count = 300, page_label = "80", start_xp = "/body/DocFragment[3]/p[" .. n .. "]/text().0",
        progress = n / 300, total_s = 60.5, awake_s = 60.5, asleep_s = 0, covered_s = 0, sleep_count = 0,
        entered_by = "forward", left_by = "forward", touched = 1, layout_changed = 0, counted = 1,
        words = 250, chars = 1200, cjk_chars = 0,
        wl_hist = { 5, 30, 60, 50, 40, 25, 15, 10, 5, 4, 3, 2, 1, 0, 0, 0 },
        sl_hist = { 1, 2, 3, 4, 2, 1, 0, 0 }, feature_version = 1,
    }
end

local function with_id(row, id)
    row.id = id
    return row
end

local spec = {}

-- Create and reopen -----------------------------------------------------------

spec["a new file gets its tables, meta and settings"] = function()
    local path = new_path()
    local s = open(path)
    assert_eq(s:close(), true)
    assert_eq(peek(path, "SELECT value FROM meta WHERE key = 'schema_version'"), schema.version)
    assert_eq(peek(path, "SELECT value FROM meta WHERE key = 'plugin_version'"), "0.1.0")
    assert_eq(peek(path, "SELECT value FROM meta WHERE key = 'feature_version'"), 1)
    assert_eq(peek(path, "SELECT value FROM meta WHERE key = 'created_ts'"), TS)
    assert_eq(#peek(path, "SELECT value FROM meta WHERE key = 'install_id'"), 32)
    assert_eq(peek(path, "PRAGMA journal_mode") == "wal", WAL)
end

spec["opened twice, opened again"] = function()
    -- Opening a path twice gives one store, open until both have closed it.
    do
        local path = new_path()
        local first, second = open(path), open(path)
        local a = first:add("coverage", { ts = 1, kind = "app_start" })
        local b = second:add("coverage", { ts = 2, kind = "app_stop" })
        assert_eq(b, a + 1)
        assert_eq(first:close(), true)
        assert_eq(first:close(), true, "twice, by the same opener")
        assert_eq(#second:rows("coverage", 0, 10), 2)
        assert_eq(second:close(), true)
        assert_eq(select(2, second:rows("coverage", 0, 10)), "closed")
    end
    -- Reopening keeps the install id and updates the versions.
    do
        local path = new_path()
        open(path):close()
        local id = peek(path, "SELECT value FROM meta WHERE key = 'install_id'")
        open(path, { plugin_version = "0.2.0", feature_version = 2 }):close()
        assert_eq(peek(path, "SELECT value FROM meta WHERE key = 'install_id'"), id)
        assert_eq(peek(path, "SELECT value FROM meta WHERE key = 'plugin_version'"), "0.2.0")
        assert_eq(peek(path, "SELECT value FROM meta WHERE key = 'feature_version'"), 2)
        assert_eq(peek(path, "SELECT value FROM meta WHERE key = 'created_ts'"), TS)
    end
end

-- Rows ------------------------------------------------------------------------

spec["every column of every table survives the round trip"] = function()
    local s = open(new_path())
    for _, name in ipairs(schema.export_order) do
        local row = {}
        for i, column in ipairs(schema.tables[name]) do
            if schema.json_columns[name .. "." .. column] then
                row[column] = { 1, 2, i }
            elseif column ~= "id" then
                row[column] = i
            end
        end
        if name == "book" then row.md5 = "all" end
        if name == "layout" then row.hash = "all" end
        local id, err = s:add(name, row)
        assert_eq(err, nil, name)
        local got = s:rows(name, 0, 10)[1]
        for column, value in pairs(row) do
            -- A number in a text column comes back as text, without ".0".
            if type(got[column]) == "string" then value = tostring(value) end
            assert_eq(got[column], value, name .. "." .. column)
        end
        assert_eq(got.id, id, name)
    end
    s:close()
end

-- Ids -------------------------------------------------------------------------

spec["ids are never given twice"] = function()
    -- Ids are unique and never reused, also after a reopen and a delete.
    do
        local path = new_path()
        local s = open(path)
        assert_eq(s:new_id("page_view"), 1)
        assert_eq(s:add("page_view", page_view(1, 1, 1)), 2)
        assert_eq(s:add("page_view", with_id(page_view(1, 1, 2), 1)), 1)
        assert_eq(s:add("page_view", with_id(page_view(1, 1, 3), 50)), 50)
        assert_eq(s:new_id("page_view"), 51)
        assert_eq(s:add("coverage", { ts = 1, kind = "app_start" }), 1, "each table counts alone")
        s:close()
        local conn = SQ3.open(path)
        conn:exec("DELETE FROM page_view")
        conn:close()
        s = open(path)
        assert_eq(s:new_id("page_view"), 51)
        assert_eq(select(2, s:new_id("model_state")), "unknown_table")
        s:close()
    end
    -- An id reserved before a crash is not given away again.
    do
        for _, name in ipairs({ "reader_event", "prediction" }) do
            local path = new_path()
            local s = open(path)
            local id
            for _ = 1, 9 do id = s:new_id("page_view") end
            local kind = name == "prediction" and "chapter_eta" or "sleep"
            s:add(name, { ts = 1, kind = kind, page_view_id = id })
            s:close() -- the view itself was never added
            s = open(path)
            assert_eq(s:new_id("page_view"), 10, name)
            s:close()
        end
    end
end

-- Updates ---------------------------------------------------------------------

spec["update reaches buffered and written rows, in order"] = function()
    local s = open(new_path())
    local id = s:toc(1, { ts = 1, toc_hash = "h", ignored_levels = {}, items_json = { { depth = 1 } } })
    assert_eq(s:update("toc_snapshot", id, { items_json = { { depth = 1, words = 5 } } }), true)
    assert_eq(s:rows("toc_snapshot", 0, 1)[1].items_json, { { depth = 1, words = 5 } }, "buffered")
    s:update("toc_snapshot", id, { items_json = { { depth = 1, words = 6 } } })
    s:update("toc_snapshot", id, { items_json = { { depth = 1, words = 7 } } })
    local row = s:rows("toc_snapshot", 0, 1)[1]
    assert_eq(row.items_json, { { depth = 1, words = 7 } }, "written")
    assert_eq({ row.toc_hash, row.ts }, { "h", 1 }, "other columns stay")

    local book_id = s:book("aa", { title = "T" })
    s:update("book", book_id, { total_words = 9000 })
    row = s:rows("book", 0, 1)[1]
    assert_eq({ row.title, row.total_words }, { "T", 9000 })
    s:close()
end

-- Books, layouts, tables of contents, events ----------------------------------

spec["what doesn't fit is refused or made storable"] = function()
    -- Bad books are refused.
    do
        local s = open(new_path())
        assert_eq({ s:book(nil, {}) }, { nil, "bad_value" })
        assert_eq({ s:book("", {}) }, { nil, "bad_value" })
        assert_eq({ s:book("aa", { nonsense = 1 }) }, { nil, "unknown_column" })
        assert_eq({ s:book("aa", "text") }, { nil, "bad_row" })
        assert_eq(s:rows("book", 0, 9), {})
        s:close()
    end
    -- Add refuses what doesn't fit and stores nothing.
    do
        local s = open(new_path())
        local function refuse(want, ...)
            local id, err = s:add(...)
            assert_eq({ id, err }, { nil, want })
        end
        refuse("unknown_table", "nonsense", {})
        refuse("unknown_table", nil, {})
        refuse("unknown_table", "meta", { key = "schema_version", value = 9 })
        refuse("unknown_table", "model_state", { key = "speed" })
        refuse("unknown_column", "coverage", { ts = 1, kind = "app_start", Secret = 1 })
        refuse("bad_row", "coverage", nil)
        refuse("bad_value", "coverage", { ts = 1, kind = {} })
        refuse("bad_value", "page_view", { book_id = 1, start_ts = 1, wl_hist = "[1]" })
        refuse("bad_value", "page_view", { book_id = 1, start_ts = 1, wl_hist = { 1, x = 2 } })
        refuse("bad_id", "coverage", { id = 1.5, ts = 1, kind = "app_start" })
        refuse("bad_id", "coverage", { id = "7", ts = 1, kind = "app_start" })
        refuse("bad_id", "coverage", { id = 0 / 0, ts = 1, kind = "app_start" })
        refuse("bad_value", "book", { title = "no checksum" })
        for _, name in ipairs(schema.export_order) do assert_eq(s:rows(name, 0, 9), {}, name) end
        s:close()
    end
    -- Update refuses what doesn't fit.
    do
        local s = open(new_path())
        local id = s:book("aa", {})
        local function refuse(want, ...)
            local ok, err = s:update(...)
            assert_eq({ ok, err }, { false, want })
        end
        refuse("unknown_table", "nonsense", 1, {})
        refuse("bad_id", "book", id + 1, { title = "x" })
        refuse("bad_id", "book", nil, { title = "x" })
        refuse("bad_row", "book", id, nil)
        refuse("unknown_column", "book", id, { nonsense = 1 })
        refuse("fixed_column", "book", id, { md5 = "bb" })
        refuse("fixed_column", "book", id, { id = 7 })
        s:close()
    end
    -- Booleans, NaN and infinity are made storable.
    do
        local s = open(new_path())
        s:add("page_view", { book_id = 1, start_ts = 1, touched = true, counted = false,
            awake_s = 0 / 0, total_s = math.huge, asleep_s = -math.huge })
        local row = s:rows("page_view", 0, 1)[1]
        assert_eq(row, { id = 1, book_id = 1, start_ts = 1, touched = 1, counted = 0 })
        s:close()
    end
end

spec["layouts, contents and events: a new row only for something new"] = function()
    -- A layout is stored once, under the hash of the contract.
    do
        local path = new_path()
        local s = open(path)
        local props = { font_face = "Serif", font_size = 22.5, font_weight = 0, embedded_styles = true,
            view_mode = "page", rotation = 0, screen_w = 1236 }
        local id = s:layout(props)
        assert_eq(s:layout(props), id)
        props.rotation = 1
        assert_eq(s:layout(props), id + 1)
        s:close()
        s = open(path)
        assert_eq(s:layout(props), id + 1, "after reopening")
        local rows = s:rows("layout", 0, 9)
        assert_eq(#rows, 2)
        -- face, size, weight, spacing, hyphenation, styles, line, margins, mode, pages, rotation, w, h, dpi, model
        local text = table.concat({ "Serif", "22.5", "0", "", "", "1", "", "", "page", "", "0", "1236", "", "", "" }, "\31")
        assert_eq(rows[1].hash, require("ffi/sha2").md5(text))
        assert_eq({ s:layout({ nonsense = 1 }) }, { nil, "unknown_column" })
        s:close()
    end
    -- A table of contents gets a new row only when it changed.
    do
        local path = new_path()
        local s = open(path)
        local function toc(book_id, hash)
            return s:toc(book_id, { ts = 1, utc_offset_min = 0, toc_hash = hash, ignored_levels = { 3 }, items_json = {} })
        end
        local id = toc(1, "h1")
        assert_eq(toc(1, "h1"), id)
        assert_eq(toc(2, "h1"), id + 1, "another book")
        assert_eq(toc(1, "h2"), id + 2)
        s:close()
        s = open(path)
        assert_eq(toc(1, "h2"), id + 2, "after reopening")
        assert_eq(toc(1, "h1"), id + 3, "only the latest counts")
        assert_eq(s:rows("toc_snapshot", 0, 1)[1].ignored_levels, { 3 })
        assert_eq({ s:toc(1, { ts = 1 }) }, { nil, "bad_value" })
        s:close()
    end
    -- The last event of a book is known, buffered or written.
    do
        local path = new_path()
        local s = open(path)
        s:add("book_event", { book_id = 1, ts = 1, kind = "highlights", value = 3 })
        s:add("book_event", { book_id = 1, ts = 2, kind = "status", value = "reading" })
        s:add("book_event", { book_id = 2, ts = 2, kind = "highlights", value = 8 })
        local id = s:add("book_event", { book_id = 1, ts = 3, kind = "highlights", value = 4 })
        for _, when in ipairs({ "buffered", "reopened" }) do
            assert_eq(s:last_book_event(1, "highlights"), 4, when)
            assert_eq(s:last_book_event(1, "status"), "reading", when)
            assert_eq(s:last_book_event(2, "highlights"), 8, when)
            assert_eq(s:last_book_event(2, "status"), nil, when)
            assert_eq(s:last_book_event(3, "status"), nil, when)
            s:close()
            s = open(path)
        end
        s:update("book_event", id, { value = 5 })
        assert_eq(s:last_book_event(1, "highlights"), 5)
        s:close()
    end
end

-- Model state -----------------------------------------------------------------

spec["a model state comes back as it was given"] = function()
    local path = new_path()
    local s = open(path)
    local state = { model_version = "speed-1", weights_version = 3, level = -1.25, books = { ["7"] = { 0.5, 2 } } }
    assert_eq(s:get_state("speed"), nil)
    assert_eq(s:set_state("speed", state), true)
    local got = s:get_state("speed")
    assert_eq(got, state, "waiting")
    got.level = 9
    assert_eq(s:get_state("speed").level, -1.25, "a copy")
    s:close()
    s = open(path)
    assert_eq(s:get_state("speed"), state, "after reopening")
    assert_eq(peek(path, "SELECT model_version || ' ' || weights_version FROM model_state"), "speed-1 3")
    assert_eq(peek(path, "SELECT updated_ts FROM model_state"), TS)
    s:set_state("speed", { level = 1 })
    s:flush()
    assert_eq(s:get_state("speed"), { level = 1 })
    assert_eq(peek(path, "SELECT count(*) FROM model_state WHERE weights_version IS NULL"), 1)
    assert_eq({ s:set_state("speed", nil) }, { false, "bad_value" })
    assert_eq({ s:set_state("speed", { [2] = 1, x = 1 }) }, { false, "bad_value" })
    s:close()
end

-- Migration -------------------------------------------------------------------

-- The real ones: migration.lua. Here fn runs with a schema that is one version ahead.
local function with_next_version(migration, fn)
    local version = schema.version
    schema.version, schema.migrations[version] = version + 1, migration
    local ok, err = pcall(fn)
    schema.version, schema.migrations[version] = version, nil
    if not ok then error(err, 0) end
end

spec["an older file is brought up to date and keeps its rows, or stays as it was"] = function()
    -- An older file is migrated and keeps its rows.
    do
        local path = new_path()
        local s = open(path)
        s:book("aa", { title = "T" })
        s:close()
        with_next_version({ "ALTER TABLE book ADD COLUMN extra", "UPDATE book SET extra = 'x'" }, function()
            open(path):close()
            open(path):close() -- and not twice
        end)
        assert_eq(peek(path, "SELECT title || extra FROM book"), "Tx")
        assert_eq(peek(path, "SELECT value FROM meta WHERE key = 'schema_version'"), schema.version + 1)
    end
    -- A migration that fails changes nothing.
    do
        local path = new_path()
        open(path):close()
        local before = read_file(path)
        with_next_version({ "ALTER TABLE book ADD COLUMN extra", "UPDATE nonsense SET extra = 'x'" }, function()
            assert_eq({ store.open(path, SQ3, options()) }, { nil, "error" })
        end)
        with_next_version(nil, function()
            assert_eq({ store.open(path, SQ3, options()) }, { nil, "no_migration" })
        end)
        assert_eq(read_file(path) == before, true, "same bytes")
        open(path):close()
    end
end

-- Export ----------------------------------------------------------------------

spec["an export holds the header and every row, in order"] = function()
    local path = new_path()
    local s = open(path)
    local book_id = s:book("aa", { title = 'Quote " and \n line', authors = "A\nB" })
    local layout_id = s:layout({ font_face = "Serif" })
    s:toc(book_id, { ts = 1, toc_hash = "h", ignored_levels = {}, items_json = { { depth = 1, title = "One" } } })
    s:add("book_event", { book_id = book_id, ts = 1, kind = "open" })
    s:add("coverage", { ts = 1, kind = "app_start" })
    for n = 1, 600 do s:add("page_view", page_view(book_id, layout_id, n)) end
    s:add("reader_event", { ts = 1, kind = "battery", value = 80 })
    s:add("prediction", { ts = 1, kind = "chapter_eta", mid_s = 12.5 })
    s:add("perf", { ts = 1, kind = "flush", value_ms = 3 })
    s:set_state("speed", { level = 1 })

    local out = path .. ".jsonl"
    local ok, err, count = s:export_jsonl(out)
    assert_eq({ ok, err, count }, { true, nil, 608 })
    local lines = decode_lines(out)
    assert_eq(#lines, 609)
    assert_eq(lines[1], { type = "header", format = 1, schema = schema.version, share_safe = false, exported_ts = TS,
        plugin_version = "0.1.0", install_id = peek(path, "SELECT value FROM meta WHERE key = 'install_id'"),
        rows = { book = 1, layout = 1, toc_snapshot = 1, book_event = 1, coverage = 1, page_view = 600,
            reader_event = 1, prediction = 1, perf = 1 } })
    local at = 2
    for _, name in ipairs(schema.export_order) do
        for _, row in ipairs(s:rows(name, 0, 1000)) do
            row.type = name
            assert_eq(lines[at], row, "line " .. at)
            at = at + 1
        end
    end
    assert_eq(at, 610)
    assert_eq(read_file(out):sub(-1), "\n")
    assert_eq(read_file(out .. ".part"), nil)
    s:close()
end

-- Every column of every table filled with something that can be recognised.
local function fill_with_marks(s)
    local marks, number = {}, 730000
    for _, name in ipairs(schema.export_order) do
        local row = {}
        for _, column in ipairs(schema.tables[name]) do
            local key = name .. "." .. column
            number = number + 1
            if column ~= "id" and column ~= "utc_offset_min" and column ~= "first_seen_utc_offset_min" then
                local text = "MARK" .. number .. "x"
                if key == "toc_snapshot.items_json" then
                    row[column] = { { depth = 1, title = text, xp = text, words = number } }
                    marks[#marks + 1] = { key = key, text = tostring(number), rule = schema.share_safe[key] }
                elseif schema.json_columns[key] then
                    row[column] = { number }
                    text = tostring(number)
                elseif schema.share_safe[key] == "day" then
                    row[column] = 1767225600 + number / 10
                    text = string.format("%.14g", row[column])
                elseif schema.share_safe[key] == "round" then
                    row[column] = number / 1e6
                    text = tostring(number)
                elseif column == "md5" or column:find("hash") or number % 2 == 0 then
                    row[column] = text
                else
                    row[column] = number
                    text = tostring(number)
                end
                marks[#marks + 1] = { key = key, text = text, rule = schema.share_safe[key] }
            else
                row[column] = column ~= "id" and -754 or nil
            end
        end
        local id, err = s:add(name, row)
        assert_eq(err, nil, name)
        assert_eq(id, 1)
    end
    return marks
end

spec["the copy to share gives nothing away"] = function()
    -- A share-safe export gives nothing away.
    do
        local path = new_path()
        local s = open(path)
        local marks = fill_with_marks(s)
        local install_id = peek(path, "SELECT value FROM meta WHERE key = 'install_id'")
        local full, safe, safe2 = path .. ".full", path .. ".safe", path .. ".safe2"
        assert_eq(s:export_jsonl(full, { share_safe = false }), true)
        assert_eq(s:export_jsonl(safe, { share_safe = true }), true)
        assert_eq(s:export_jsonl(safe2, { share_safe = true }), true)
        local all, shared = read_file(full), read_file(safe)

        local hidden = 0
        for _, mark in ipairs(marks) do
            assert_eq(all:find(mark.text, 1, true) ~= nil, true, mark.key .. " is in the full export")
            assert_eq(shared:find(mark.text, 1, true) ~= nil, mark.rule == "keep", mark.key)
            if mark.rule ~= "keep" then hidden = hidden + 1 end
        end
        local rules = 1 -- toc_snapshot.items_json has two marks
        for _, name in ipairs(schema.export_order) do
            for _, column in ipairs(schema.tables[name]) do
                local rule = schema.share_safe[name .. "." .. column]
                if rule ~= "keep" and not column:find("utc_offset_min") then rules = rules + 1 end
            end
        end
        assert_eq(hidden, rules, "every column that is not kept was checked")
        assert_eq(shared:find("-754", 1, true), nil, "no UTC offset")
        assert_eq(shared:find(install_id, 1, true), nil, "no install id")

        local rows, again = decode_lines(safe), decode_lines(safe2)
        local by_type = {}
        for i, row in ipairs(rows) do
            by_type[row.type] = row
            for column in pairs(row) do
                assert_eq(schema.share_safe[row.type .. "." .. column] ~= "drop", true, row.type .. "." .. column)
            end
            if row.type == "book" then assert_eq(again[i].md5 ~= row.md5, true, "a new salt each time") end
        end
        assert_eq(rows[1].share_safe, true)
        assert_eq(rows[1].install_id ~= again[1].install_id, true)
        assert_eq(rows[1].exported_ts, 1767225600, "05:30 on 1 January, local time")
        local md5 = require("ffi/sha2").md5
        local true_md5 = s:rows("book", 0, 1)[1].md5
        assert_eq(#by_type.book.md5, 32)
        assert_eq(by_type.book.md5 ~= md5(true_md5) and by_type.book.md5 ~= true_md5, true, "salted")
        assert_eq(by_type.book.first_seen_progress, 0.73)
        assert_eq(by_type.page_view.start_ts % 86400, 0)
        s:close()
    end
    -- A share-safe export leaves out a column without a rule.
    do
        local s = open(new_path())
        s:add("coverage", { ts = 1, kind = "app_start" })
        local out = new_path()
        for _, rule in ipairs({ "none", "nonsense" }) do
            schema.share_safe["coverage.kind"] = rule ~= "none" and rule or nil
            s:export_jsonl(out, { share_safe = true })
            schema.share_safe["coverage.kind"] = "keep"
            assert_eq(decode_lines(out)[2], { type = "coverage", id = 1, ts = 0 }, rule)
        end
        s:close()
    end
    -- Share-safe days follow the reader's own midnight.
    do
        local s = open(new_path())
        local midnight = 1767225600
        s:book("aa", { first_seen_ts = midnight - 3600, first_seen_utc_offset_min = 120 })
        s:add("coverage", { ts = midnight - 3600, utc_offset_min = 120, kind = "app_start" })
        s:add("coverage", { ts = midnight + 3600, utc_offset_min = -120, kind = "app_start" })
        s:add("coverage", { ts = midnight + 3600, kind = "app_start" })
        local out = new_path()
        s:export_jsonl(out, { share_safe = true })
        local rows = decode_lines(out)
        assert_eq({ rows[2].first_seen_ts, rows[3].ts, rows[4].ts, rows[5].ts },
            { midnight, midnight, midnight - 86400, midnight })
        s:close()
    end
end

spec["an export never replaces the history itself"] = function()
    local path = new_path()
    local s = open(path)
    s:book("aa", { title = "T" })
    local other = path:gsub("/([^/]+)$", "/./%1")
    for _, target in ipairs({ path, other, "" }) do
        assert_eq({ s:export_jsonl(target) }, { false, "bad_path" })
    end
    assert_eq({ s:export_jsonl(nil) }, { false, "bad_path" })
    assert_eq(#s:rows("book", 0, 9), 1)
    s:close()
end

spec["30,000 rows are exported with bounded memory"] = function()
    local path = new_path()
    local s = open(path)
    s:add("page_view", page_view(1, 1, 1))
    s:flush()
    local conn = SQ3.open(path)
    local columns = table.concat(schema.tables.page_view, ", "):gsub("^id, ", "")
    conn:exec("WITH RECURSIVE n(i) AS (SELECT 2 UNION ALL SELECT i + 1 FROM n WHERE i < 30000) "
        .. "INSERT INTO page_view (" .. columns .. ") SELECT " .. columns .. " FROM page_view, n WHERE id = 1")
    conn:close()

    collectgarbage()
    collectgarbage()
    local before, peak = collectgarbage("count"), 0
    local encode, calls = jsonl.encode, 0
    jsonl.encode = function(row)
        calls = calls + 1
        if calls % 3000 == 0 then
            -- What is held, not what is yet to be thrown away: that depends on the specs before.
            collectgarbage()
            peak = math.max(peak, collectgarbage("count") - before)
        end
        return encode(row)
    end
    local out = path .. ".jsonl"
    local ok, err, count = s:export_jsonl(out)
    jsonl.encode = encode
    assert_eq({ ok, err, count }, { true, nil, 30000 })
    local lines = 0
    for _ in io.lines(out) do lines = lines + 1 end
    assert_eq(lines, 30001)
    assert_eq(peak < 20 * 1024, true, "peak memory in KB: " .. peak)
    s:close()
    os.remove(out)
end

return spec
