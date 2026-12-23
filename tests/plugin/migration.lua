-- SPDX-License-Identifier: AGPL-3.0-or-later
-- A new version of the plugin opens an older history. Whatever happens on the way, every
-- row is still there, and the file is either as it was or wholly new.
local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local constants = require("readingprofile_constants")
local ffi_util = require("ffi/util")
local schema = require("readingprofile_schema")
local store = require("readingprofile_store")

local TS = 1767225600
local DIR = DataStorage:getDataDir()

-- [version] = the columns that came after it.
local LATER = {
    { { "page_view", "chapter_pages_left" }, { "prediction", "source" }, { "prediction", "p_stop" }, { "book", "imported" }, { "page_view", "page_share" } },
    { { "prediction", "source" }, { "prediction", "p_stop" }, { "book", "imported" }, { "page_view", "page_share" } },
    { { "page_view", "page_share" } },
}

local BOOKS = { { "मेरी किताब", "hi", 9000 }, { "=SUM(1)", "en", 64000 }, { "三体", "zh", 200000 },
    { "Zwölf\nZeilen", "de", 1200 }, { "قارب", "ar" } }

local files = 0

local function open(path, sqlite, wal)
    return store.open(path, sqlite or SQ3, { plugin_version = "9", wal = wal, now = function() return TS, 330 end,
        C = constants.with({ BUFFER_MAX_ROWS = 10000 }) })
end

-- A filled history as the given version would have left it.
local function old_history(version)
    files = files + 1
    local path = DIR .. "/migration" .. files .. ".sqlite3"
    local s = assert(open(path))
    for i, book in ipairs(BOOKS) do
        local id = s:book("md5" .. i, { title = book[1], text_language = book[2], total_words = book[3], rating = i })
        local layout = s:layout({ font_size = 18 + i })
        s:toc(id, { ts = TS, toc_hash = "h" .. i, ignored_levels = { 2 }, items_json = { { title = book[1] } } })
        for n = 1, 150 do
            local view = s:add("page_view", { book_id = id, layout_id = layout, start_ts = TS + n * 40.5, words = 200 + n,
                page_label = "80", wl_hist = { n, i }, start_xp = ("/body/p[%d]"):format(n):rep(6) })
            s:add("prediction", { book_id = id, page_view_id = view, ts = TS + n, kind = "chapter_eta", mid_s = n / 3,
                shown_text = "≈ 5 min" })
            s:add("reader_event", { book_id = id, page_view_id = view, ts = TS + n, kind = "battery", value = 80 })
        end
        s:add("book_event", { book_id = id, ts = TS, kind = "open" })
    end
    s:add("coverage", { ts = TS, kind = "app_start" })
    s:set_state("speed", { model_version = "speed-2", books = { ["1"] = { 0.5 } } })
    assert(s:close())
    local conn = SQ3.open(path)
    for _, column in ipairs(LATER[version]) do conn:exec(("ALTER TABLE %s DROP COLUMN %s"):format(column[1], column[2])) end
    if version < 3 then conn:exec("ALTER TABLE page_view RENAME COLUMN ink_summary TO ink_grid") end
    conn:exec("UPDATE meta SET value = " .. version .. " WHERE key = 'schema_version'")
    conn:close()
    return path
end

local function put(from, to)
    for _, side in ipairs({ "", "-wal", "-shm", "-journal" }) do os.remove(to .. side) end
    assert_eq(ffi_util.copyFile(from, to), nil)
end

-- Every value of the columns that the old version had, and whether SQLite finds the file sound.
local function content(path, version)
    local later = {}
    for _, column in ipairs(LATER[version]) do later[column[1] .. "." .. column[2]] = true end
    local conn = SQ3.open(path, "rw")
    local list = { conn:rowexec("PRAGMA integrity_check") }
    for name, columns in pairs(schema.tables) do
        local kept = {}
        for _, column in ipairs(columns) do
            if not later[name .. "." .. column] and column ~= "ink_summary" then kept[#kept + 1] = "quote(" .. column .. ")" end
        end
        local stmt = conn:prepare("SELECT " .. table.concat(kept, " || '|' || ") .. " FROM " .. name)
        local row = stmt:step({})
        while row do
            if not row[1]:find("^'schema_version'") and not row[1]:find("^'plugin_version'") then
                list[#list + 1] = name .. "|" .. row[1]
            end
            row = stmt:step({})
        end
        stmt:close()
    end
    local at = tonumber((conn:rowexec("SELECT value FROM meta WHERE key = 'schema_version'")))
    conn:close()
    table.sort(list)
    return table.concat(list, "\n"), at
end

-- SQLite, with `before(sql)` called ahead of every statement that is run.
local function watched(before)
    return { open = function(...)
        local real = SQ3.open(...)
        return setmetatable({}, { __index = function(_, name)
            return function(_, ...)
                if name == "prepare" then before((...)) end
                return real[name](real, ...)
            end
        end })
    end }
end

local spec = {}

spec["from every version: all rows, the new columns empty, and only once"] = function()
    for version = 1, schema.version - 1 do
        local path = old_history(version)
        local before = content(path, version)
        for _ = 1, 2 do assert(open(path)):close() end
        local after, at = content(path, version)
        assert_eq(after == before, true, "from " .. version)
        assert_eq(at, schema.version)
        local conn = SQ3.open(path)
        for name, columns in pairs(schema.tables) do
            assert_eq(conn:exec("PRAGMA table_info('" .. name .. "')").name, columns, name)
        end
        for _, column in ipairs(LATER[version]) do
            assert_eq(tonumber((conn:rowexec(("SELECT count(%s) FROM %s"):format(column[2], column[1])))), 0, column[2])
        end
        conn:close()
    end
end

-- The disk is full at each step in turn, the COMMIT too: nothing has changed, and once
-- there is room it goes on.
spec["no room at any step: as it was"] = function()
    for version = 1, schema.version - 1 do
        local old = old_history(version)
        local path = old .. ".copy"
        local before = content(old, version)
        local steps, fails_at, is_on = 0, nil, false
        local sqlite = watched(function(sql)
            if sql:find("^BEGIN") then is_on = true end
            if not is_on or sql == "ROLLBACK" then return end
            steps = steps + 1
            if sql == "COMMIT" then is_on = false end
            if steps == fails_at then error("ljsqlite3[full] database or disk is full", 0) end
        end)
        put(old, path)
        assert(open(path, sqlite)):close()
        local all = steps
        assert_eq(all > 20, true, "steps " .. all)
        for at = 1, 40 do
            put(old, path)
            steps, fails_at, is_on = 0, at, false
            local s, err = open(path, sqlite)
            if s then
                -- The migration is through: what failed is a later flush, or nothing.
                assert_eq(at > 20, true)
                s:close()
                break
            end
            assert_eq(err, "full", "step " .. at)
            local now, version_now = content(path, version)
            assert_eq({ now == before, version_now }, { true, version }, "step " .. at)
        end
        fails_at = nil
        put(old, path)
        assert(open(path, sqlite)):close()
        assert_eq(content(path, version) == before, true)
    end
end

-- Another process does it and is killed, before each kind of statement and inside VACUUM,
-- which rewrites the whole file.
spec["killed on the way: every row is there, and the next start finishes it"] = function()
    local cases = {}
    for _, sql in ipairs({ "ALTER TABLE prediction ADD COLUMN p_stop", "ALTER TABLE book", "CREATE INDEX", "INSERT INTO meta",
        "COMMIT" }) do
        for version = 1, 2 do cases[#cases + 1] = { version, sql, version == 1 } end
    end
    for _, delay in ipairs({ "0", "0.002", "0.006" }) do cases[#cases + 1] = { 1, "VACUUM", delay == "0", delay } end
    local killed = { [1] = 0, [2] = 0, [3] = 0 }
    for i, case in ipairs(cases) do
        local version, sql, wal, delay = case[1], case[2], case[3], case[4]
        local path = old_history(version)
        local before = content(path, version)
        local script = path .. ".child.lua"
        local file = assert(io.open(script, "wb"))
        file:write(([[
            require("setupkoenv")
            package.path = %q .. package.path
            local ffi = require("ffi")
            pcall(ffi.cdef, "int getpid(void);")
            local SQ3 = require("lua-ljsqlite3/init")
            local has_begun = false
            local sqlite = { open = function(...)
                local real = SQ3.open(...)
                -- So that half of it is in the file, not only in memory.
                real:exec("PRAGMA cache_size = 2")
                return setmetatable({}, { __index = function(_, name)
                    return function(_, sql, ...)
                        if name == "prepare" and has_begun and sql:find(%q, 1, true) == 1 then
                            local delay, pid = %q, ffi.C.getpid()
                            if delay == "" then os.execute("kill -9 " .. pid) end
                            os.execute("(sleep " .. delay .. "; kill -9 " .. pid .. ") &")
                        end
                        if name == "prepare" and sql:find("^BEGIN") then has_begun = true end
                        return real[name](real, sql, ...)
                    end
                end })
            end }
            require("readingprofile_store").open(%q, sqlite, { plugin_version = "9", wal = %s })
            require("ffi/util").sleep(2)
        ]]):format(TEST_ROOT .. "/?.lua;", sql, delay or "", path, tostring(wal)))
        file:close()
        os.execute("KO_HOME='" .. DIR .. "' ./luajit '" .. script .. "' > '" .. path .. ".log' 2>&1")
        local s = assert(open(path, nil, wal))
        s:close()
        local after, at = content(path, version)
        assert_eq({ after == before, at }, { true, schema.version }, "case " .. i .. ": " .. sql)
        local log = assert(io.open(path .. ".log", "rb"))
        assert_eq(log:read("*a"):find("%.lua:%d+:"), nil, "the child was killed, it didn't fail")
        log:close()
        killed[version] = killed[version] + 1
    end
    print(("  killed %d times"):format(killed[1] + killed[2]))
end

return spec
