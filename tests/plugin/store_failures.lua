-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The history file when something goes wrong: nothing may raise, and nothing
-- that was read may be lost. The failures are real ones where a PC can make
-- them: SQLite's own locks and limits, damaged bytes, killed processes.
-- store_wal.lua runs all of this again with the other journal mode.
local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local constants = require("readingprofile_constants")
local ffi_util = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local store = require("readingprofile_store")

local WAL = ... == "wal"
local TS = 1767225600
local DIR = DataStorage:getDataDir()
local PRIVATE = "Secret Title"
-- For batches larger than the buffer usually is.
local ROOMY = constants.with({ BUFFER_MAX_ROWS = 5000 })

local files = 0
local function new_path()
    files = files + 1
    return DIR .. (WAL and "/failures_wal" or "/failures") .. files .. ".sqlite3" -- as in store.lua
end

local function try_open(path, extra, sqlite)
    local opts = { plugin_version = "0.1.0", now = function() return TS, 60 end, wal = WAL }
    for name, value in pairs(extra or {}) do opts[name] = value end
    return store.open(path, sqlite or SQ3, opts)
end

local function open(...)
    local s, err = try_open(...)
    assert_eq(err, nil, "open")
    return s
end

local function sql(path, statement)
    local conn = SQ3.open(path, "rw")
    local result = conn:exec(statement)
    conn:close()
    return result and result[1]
end

local function count(path, table_name)
    return tonumber(sql(path, "SELECT count(*) FROM " .. table_name)[1])
end

local function quote(text)
    return "'" .. text:gsub("'", "'\\''") .. "'"
end

-- By another program: closing a database file here would drop SQLite's locks.
local function read_file(path)
    if not lfs.attributes(path) then return nil end
    local pipe = io.popen("cat " .. quote(path) .. " 2>/dev/null")
    local text = pipe:read("*a")
    pipe:close()
    return text
end

local function write_file(path, text)
    local file = assert(io.open(path, "wb"))
    file:write(text)
    file:close()
end

-- What comes after `path` in the names of all files that begin with it.
-- Without "-journal", which SQLite leaves behind, empty, and without what
-- belongs to an open database with a write-ahead log.
local function files_like(path)
    local list = {}
    local pipe = io.popen("ls -d " .. quote(path) .. "* 2>/dev/null")
    for name in pipe:lines() do
        local rest = name:sub(#path + 1)
        local in_use = WAL and (rest:find("%-wal$") or rest:find("%-shm$"))
        if not in_use and not rest:find("-journal", 1, true) then list[#list + 1] = rest end
    end
    pipe:close()
    return list
end

local function start(s)
    return s:add("coverage", { ts = TS, utc_offset_min = 60, kind = "app_start" })
end

-- The values of all recorder_error rows.
local function errors_in(s)
    local list = {}
    for _, row in ipairs(assert(s:rows("coverage", 0, 100000))) do
        if row.kind == "recorder_error" then list[#list + 1] = row.value end
    end
    return list
end

-- An error text is one short code: no path, no SQL, no reader's data.
local function assert_code(ok, err, want)
    assert_eq({ ok or false, err }, { false, want })
    assert_eq(err:match("^[%l_]+$") ~= nil, true)
end

-- The SQLite module with a hook on every connection and every statement text.
local function wrapped(on_open, on_prepare)
    return { open = function(...)
        local conn = SQ3.open(...)
        if on_open then on_open(conn) end
        return {
            prepare = function(_, text)
                if on_prepare then on_prepare(text, conn) end
                return conn:prepare(text)
            end,
            set_busy_timeout = function(_, ms) conn:set_busy_timeout(ms) end,
            close = function() conn:close() end,
        }
    end }
end

-- Overwrites all pages after the first `keep`.
local function damage(path, keep)
    local text = read_file(path)
    assert_eq(#text > (keep + 5) * 4096, true, "enough pages to damage")
    write_file(path, text:sub(1, keep * 4096) .. ("\255"):rep(#text - keep * 4096))
end

-- A store that knows nothing of the others, as in another program.
local function other_program(path)
    local mine = package.loaded["readingprofile_store"]
    package.loaded["readingprofile_store"] = nil
    local module = require("readingprofile_store")
    package.loaded["readingprofile_store"] = mine
    local function open_there()
        return assert(module.open(path, SQ3, { now = function() return TS, 60 end }))
    end
    return open_there(), open_there
end

local spec = {}

-- Locked ----------------------------------------------------------------------

spec["locked: nothing is lost, and nothing written twice"] = function()
    -- Locked: ids are given, rows wait, the next flush writes them.
    do
        local path = new_path()
        local s = open(path)
        local old_book = s:book("aa", { title = "T" })
        local old_layout = s:layout({ font_size = 20 })
        local old_toc = s:toc(old_book, { ts = 1, toc_hash = "h", ignored_levels = {}, items_json = {} })
        s:close()
        s = open(path)

        local other = SQ3.open(path)
        other:exec("BEGIN EXCLUSIVE")
        assert_eq(s:book("aa", { rating = 5 }), old_book)
        assert_eq(s:layout({ font_size = 20 }), old_layout)
        assert_eq(s:toc(old_book, { ts = 2, toc_hash = "h", ignored_levels = {}, items_json = {} }), old_toc)
        assert_eq(s:book("bb", { title = "U" }), old_book + 1)
        local view = s:new_id("page_view")
        s:add("page_view", { id = view, book_id = old_book, start_ts = 1 })
        s:set_state("speed", { level = 2 })
        assert_eq(s:get_state("speed"), { level = 2 })
        assert_code(s:flush(), select(2, s:flush()), "busy")
        if WAL then
            assert_eq(s:rows("page_view", 0, 9), {}, "reading goes on")
        else
            assert_code(s:rows("page_view", 0, 9), select(2, s:rows("page_view", 0, 9)), "busy")
        end
        assert_code(s:export_jsonl(path .. ".jsonl"), select(2, s:export_jsonl(path .. ".jsonl")), "busy")
        assert_eq(read_file(path .. ".jsonl"), nil, "no half export")
        other:exec("ROLLBACK")
        other:close()

        assert_eq(s:flush(), true)
        assert_eq(s:rows("page_view", 0, 9), { { id = view, book_id = old_book, start_ts = 1 } })
        assert_eq(s:rows("book", 0, 1)[1].rating, 5)
        assert_eq({ count(path, "book"), count(path, "layout"), count(path, "toc_snapshot") }, { 2, 1, 1 })
        assert_eq(errors_in(s), {}, "a lock that went away is no error")
        s:close()
    end
    -- Locked at close: the next open still has the rows.
    do
        local path = new_path()
        local s = open(path)
        start(s)
        local other = SQ3.open(path)
        other:exec("BEGIN EXCLUSIVE")
        local ok, err = s:close()
        assert_code(ok, err, "busy")
        assert_eq({ s:add("coverage", {}) }, { nil, "closed" })
        assert_eq({ s:close() }, { false, "closed" }, "not to be read as written")
        other:exec("ROLLBACK")
        other:close()
        s = open(path)
        local rows = s:rows("coverage", 0, 9)
        assert_eq({ #rows, rows[1].kind }, { 1, "app_start" })
        s:close()
        assert_eq(count(path, "coverage"), 1)
    end
    -- Locked at open: refused, and possible later.
    do
        local path = new_path()
        open(path):close()
        local other = SQ3.open(path)
        other:exec("BEGIN EXCLUSIVE")
        local s, err = try_open(path)
        if WAL then
            start(s)
            assert_code(s:flush(), select(2, s:flush()), "busy")
        else
            assert_code(s, err, "busy")
        end
        other:exec("ROLLBACK")
        other:close()
        if s then s:close() end
        open(path):close()
        assert_eq(count(path, "coverage"), WAL and 1 or 0)
    end
    -- Locked by a reader: nothing is written twice.
    do
        local path = new_path()
        local s = open(path)
        start(s)
        s:flush()
        local other = SQ3.open(path)
        other:exec("BEGIN; SELECT * FROM coverage")
        start(s)
        local ok, err = s:flush()
        if WAL then
            assert_eq(ok, true, "a reader is no obstacle")
        else
            assert_code(ok, err, "busy")
        end
        other:exec("COMMIT")
        other:close()
        assert_eq(s:flush(), true)
        assert_eq(count(path, "coverage"), 2)
        s:close()
    end
end

-- Full disk, read-only --------------------------------------------------------

spec["no room: everything waits"] = function()
    -- Full disk: everything waits, and is written once there is room.
    do
        local path = new_path()
        local limit
        local sqlite = wrapped(function(conn)
            if limit then conn:exec("PRAGMA max_page_count = " .. limit) end
        end)
        local s = open(path, nil, sqlite)
        s:close()
        limit = 1 -- SQLite takes the size the file already has
        s = open(path, nil, sqlite)
        local text = ("x"):rep(1000)
        for n = 1, 200 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = text }) end
        for _ = 1, 3 do
            local ok, err = s:flush()
            assert_code(ok, err, "full")
        end
        assert_eq(count(path, "page_view"), 0, "all or nothing")
        limit = 100000
        assert_eq(s:flush(), true)
        local rows = s:rows("page_view", 0, 1000)
        assert_eq({ #rows, rows[1].start_ts, rows[200].start_ts }, { 200, 1, 200 })
        s:close()
    end
    -- No room for the new file after damage: rows wait until there is.
    do
        local path = new_path()
        local limit
        local sqlite = wrapped(function(conn)
            if limit then conn:exec("PRAGMA max_page_count = " .. limit) end
        end)
        local s = open(path, nil, sqlite)
        local book_id = s:book("aa", { title = "T" })
        for n = 1, 600 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = ("x"):rep(100) }) end
        s:close()
        s = open(path, nil, sqlite) -- so that no page comes from memory
        s:book("aa", { title = "T" })
        damage(path, 3)
        local view = s:add("page_view", { book_id = book_id, start_ts = 1000 })
        limit = 1
        for _ = 1, 3 do
            local ok, err = s:flush()
            assert_code(ok, err, "full")
        end
        limit = 100000
        assert_eq(s:flush(), true)
        assert_eq(s:rows("page_view", 0, 9), { { id = view, book_id = book_id, start_ts = 1000 } })
        assert_eq(s:rows("book", 0, 9)[1].title, "T")
        assert_eq(errors_in(s), { "corrupt_file" })
        assert_eq(files_like(path), { "", ".corrupt-20260101-000000" }, "moved once")
        s:close()
    end
end

spec["buffer overflow: oldest rows go, books and state stay, one note is left"] = function()
    local path = new_path()
    local blocked = true
    local sqlite = wrapped(nil, function(text)
        if blocked and text:find("^BEGIN") then error("write error in " .. path) end
    end)
    blocked = false
    local s = open(path, { C = constants.with({ BUFFER_MAX_ROWS = 10 }) }, sqlite)
    blocked = true
    local book_id = s:book("aa", { title = "T" })
    local layout_id = s:layout({ font_size = 20 })
    local toc = { ts = 1, toc_hash = "h", ignored_levels = {}, items_json = {} }
    local toc_id = s:toc(book_id, toc)
    s:add("book_event", { book_id = book_id, ts = 1, kind = "highlights", value = 3 })
    s:set_state("speed", { level = 1 })
    for n = 1, 25 do
        s:add("page_view", { book_id = book_id, layout_id = layout_id, start_ts = n })
        s:book("aa", { total_words = n })
        if n % 5 == 0 then assert_eq(s:flush(), false) end
    end
    assert_eq(s:last_book_event(book_id, "highlights"), nil, "a dropped event is not the last one")
    blocked = false
    assert_eq(s:flush(), true)
    local rows = s:rows("page_view", 0, 100)
    assert_eq({ #rows, rows[1].start_ts, rows[10].start_ts }, { 10, 16, 25 })
    assert_eq(s:rows("book", 0, 9), { { id = book_id, md5 = "aa", title = "T", total_words = 25 } })
    assert_eq(#s:rows("layout", 0, 9), 1)
    assert_eq(s:get_state("speed"), { level = 1 })
    assert_eq(errors_in(s), { "rows_dropped" })
    assert_eq(s:toc(book_id, toc) > toc_id, true, "a dropped table of contents is stored again")
    s:close()
end

spec["the same with an update of the row in the batch: no note, no second row"] = function()
    local path = new_path()
    local lie = false
    local sqlite = wrapped(nil, function(text, conn)
        if lie and text == "COMMIT" then
            lie = false
            conn:exec("COMMIT")
            error("ljsqlite3[ioerr] disk I/O error")
        end
    end)
    local s = open(path, nil, sqlite)
    local toc = { ts = 1, toc_hash = "h", ignored_levels = {}, items_json = {} }
    local id = s:toc(1, toc)
    s:update("toc_snapshot", id, { items_json = { { words = 5 } } })
    lie = true
    assert_eq(s:flush(), false)
    assert_eq(s:flush(), true)
    assert_eq(errors_in(s), {})
    assert_eq(s:toc(1, toc), id)
    assert_eq(s:rows("toc_snapshot", 0, 9)[1].items_json, { { words = 5 } })
    s:close()
end

spec["a corrupt file that can't be moved is left alone, and nothing hangs"] = function()
    -- The name fits, but not with ".corrupt-…" behind it.
    local path = DIR .. "/" .. (WAL and "w" or "n"):rep(240)
    local text = "not a database" .. ("."):rep(2000)
    write_file(path, text)
    local s, err = try_open(path)
    assert_code(s, err, "move_failed")
    assert_eq(read_file(path) == text, true, "same bytes")
end

-- With a write-ahead log SQLite can't even read there: see store_wal.lua.
if not WAL then
    spec["read-only folder: an existing history opens, rows wait"] = function()
        local dir = new_path() .. ".d"
        os.execute("mkdir " .. quote(dir))
        local path = dir .. "/history.sqlite3"
        local s = open(path)
        start(s)
        s:close()
        os.execute("chmod 500 " .. quote(dir) .. " && chmod 400 " .. quote(path))
        local writable = io.open(dir .. "/probe", "wb")
        s = open(path, { plugin_version = "0.2.0" })
        start(s)
        local ok, err = s:flush()
        local rows = s:rows("coverage", 0, 9)
        local new, new_err = try_open(dir .. "/new.sqlite3")
        os.execute("chmod 700 " .. quote(dir) .. " && chmod 600 " .. quote(path))
        assert_eq(writable, nil, "this test needs a user who isn't root")
        assert_code(ok, err, "readonly")
        assert_eq(#rows, 1)
        assert_code(new, new_err, "cantopen")
        assert_eq(s:flush(), true, "writable again")
        assert_eq(count(path, "coverage"), 2)
        assert_eq(sql(path, "SELECT value FROM meta WHERE key = 'plugin_version'")[1], "0.2.0")
        s:close()
    end
end

-- One bad row -----------------------------------------------------------------

spec["rows that can't be written: dropped and noted, the others stay"] = function()
    -- One bad row is dropped and noted, the rest is written.
    do
        local path = new_path()
        local s = open(path)
        start(s)
        s:add("coverage", { ts = nil, kind = PRIVATE }) -- ts is NOT NULL
        s:add("page_view", { id = 3, book_id = 1, start_ts = 1, words = 5 })
        s:add("page_view", { id = 3, book_id = 1, start_ts = 2, words = 6 }) -- id taken
        s:add("page_view", { book_id = 1, start_ts = 3 })
        assert_eq(s:flush(), true)
        local rows = s:rows("page_view", 0, 9)
        assert_eq({ #rows, rows[1].words, rows[2].start_ts }, { 2, 5, 3 }, "the first with an id wins")
        assert_eq(errors_in(s), { "row_refused" }, "noted once")
        assert_eq(count(path, "coverage"), 2)
        s:close()
        assert_eq(read_file(path):find(PRIVATE, 1, true), nil)
    end
    -- A row whose id is taken is noted, not taken for written.
    do
        local s = open(new_path())
        s:add("page_view", { id = 3, book_id = 1, start_ts = 1 })
        s:flush()
        s:add("page_view", { id = 3, book_id = 1, start_ts = 2 })
        assert_eq(s:flush(), true)
        assert_eq(errors_in(s), { "row_refused" })
        assert_eq(s:rows("page_view", 0, 9), { { id = 3, book_id = 1, start_ts = 1 } })
        s:close()
    end
    -- A book or layout can't be added under an id that is taken.
    do
        local s = open(new_path())
        local book_id, layout_id = s:book("aa", {}), s:layout({ font_size = 20 })
        assert_eq({ s:add("book", { id = book_id, md5 = "bb" }) }, { nil, "bad_id" })
        assert_eq({ s:add("layout", { id = layout_id, hash = "bb" }) }, { nil, "bad_id" })
        assert_eq(s:add("book", { id = book_id + 5, md5 = "bb" }), book_id + 5)
        assert_eq(s:flush(), true)
        s:close()
    end
end

spec["one history: under several names, by two programs, replaced by another"] = function()
    -- One file under several spellings is one store.
    do
        local dir = new_path() .. ".d"
        os.execute("mkdir " .. quote(dir) .. " && ln -s " .. quote(dir) .. " " .. quote(dir .. ".link"))
        local s = open(dir .. "/history.sqlite3")
        local first = s:book("aa", {})
        local others = {}
        for i, path in ipairs({ dir .. "/./history.sqlite3", dir .. ".link/history.sqlite3" }) do
            others[i] = open(path)
            assert_eq(others[i]:book("b" .. i, {}), first + i, path)
        end
        for _, other in ipairs(others) do assert_eq(other:close(), true) end
        assert_eq(#s:rows("book", 0, 9), 3)
        s:close()
    end
    -- Two programs on one history: no page view goes to the other one's book.
    do
        local path = new_path()
        local s = open(path)
        local other, open_there = other_program(path)
        local mine = s:book("aa", { title = "Mine" })
        s:add("page_view", { book_id = mine, start_ts = 1 })
        assert_eq(s:flush(), true)

        local theirs = other:book("bb", { title = "Theirs" })
        assert_eq(theirs, mine, "both counted on from the same id")
        for n = 1, 3 do other:add("page_view", { book_id = theirs, start_ts = 100 + n }) end
        for _ = 1, 2 do
            local ok, err = other:flush()
            assert_code(ok, err, "out_of_step")
        end
        assert_eq(count(path, "page_view"), 1, "nothing is written under the wrong book")
        local ok, err = other:close()
        assert_code(ok, err, "out_of_step")

        other = open_there() -- reads what is really there
        assert_eq(other:book("bb", { title = "Theirs" }), mine + 1)
        assert_eq(other:close(), true)
        assert_eq(errors_in(s), { "rows_dropped" }, "the lost rows are noted")
        assert_eq(#s:rows("book", 0, 9), 2)
        s:close()
    end
    -- Another history in its place: left alone, and used from the next open on.
    do
        local path, backup = new_path(), new_path()
        open(backup):close()
        local s = open(path)
        s:flush()
        os.rename(backup, path)
        start(s)
        s:flush() -- the old connection still has the old file, or notices
        local ok, err = s:flush()
        if ok then
            start(s)
            ok, err = s:flush()
        end
        assert_code(ok, err, "other_file")
        ok, err = s:close()
        assert_code(ok, err, "other_file")
        assert_eq(count(path, "coverage"), 0)
        s = open(path)
        start(s)
        assert_eq(s:flush(), true)
        assert_eq(errors_in(s), { "rows_dropped" })
        assert_eq(s:close(), true)
    end
    -- A history deleted or replaced while in use.
    do
        local path = new_path()
        local s = open(path)
        local book_id = s:book("aa", { title = "T" })
        s:flush()
        os.rename(path, path .. ".moved")
        local id = s:add("page_view", { book_id = book_id, start_ts = 1 })
        assert_eq(s:flush(), true)
        assert_eq(s:rows("page_view", 0, 9)[1].id, id)
        assert_eq(s:rows("book", 0, 9)[1].title, "T")
        s:close()
        assert_eq(count(path .. ".moved", "book"), 1)
    end
end

-- Damaged and foreign files ---------------------------------------------------

spec["damage: moved aside once, and never written into"] = function()
    -- A corrupt file is moved aside, never over an earlier one.
    do
        local path = new_path()
        open(path):close()
        local first_id = sql(path, "SELECT value FROM meta WHERE key = 'install_id'")[1]
        local texts = {}
        for n = 1, 3 do
            texts[n] = "not a database " .. n .. ("."):rep(2000)
            write_file(path, texts[n])
            write_file(path .. "-journal", "old journal " .. n)
            write_file(path .. "-shm", "side file " .. n)
            local s = open(path)
            assert_eq(errors_in(s), { "corrupt_file" })
            assert_eq(s:book("aa", {}), 1, "ids start over")
            s:close()
        end
        local base = path .. ".corrupt-20260101-000000"
        for n, name in ipairs({ base, base .. "-2", base .. "-3" }) do
            assert_eq(read_file(name) == texts[n], true, "same bytes " .. n)
            assert_eq(read_file(name .. "-shm"), "side file " .. n, "what belongs to it goes along")
        end
        assert_eq(sql(path, "SELECT value FROM meta WHERE key = 'install_id'")[1] ~= first_id, true)
        assert_eq(sql(path, "PRAGMA integrity_check")[1], "ok")
    end
    -- Damage found by a read moves nothing until the next flush.
    do
        local path = new_path()
        local s = open(path, { C = ROOMY })
        local book_id = s:book("aa", { title = "T", first_seen_ts = 5 })
        s:flush()
        for n = 1, 2000 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = ("x"):rep(100) }) end
        s:close()
        damage(path, 50) -- far behind all that is read at open
        s = open(path)
        assert_eq(files_like(path), { "" })
        assert_eq(s:book("aa", { rating = 5 }), book_id)
        s:flush()
        local ok, err = s:export_jsonl(path .. ".jsonl")
        assert_code(ok, err, "corrupt")
        assert_eq(files_like(path), { "" })
        start(s)
        assert_eq(s:flush(), true)
        assert_eq(files_like(path), { "", ".corrupt-20260101-000000" })
        assert_eq(errors_in(s), { "corrupt_file" })
        assert_eq(s:rows("book", 0, 9), { { id = book_id, md5 = "aa", title = "T", first_seen_ts = 5, rating = 5 } },
            "the book in use is completed from the old file")
        s:close()
    end
    -- A healthy file is not moved because of one wrong report.
    do
        local path = new_path()
        local lie = false
        local sqlite = wrapped(nil, function(text)
            if lie and text:find("^BEGIN") then
                lie = false
                error("ljsqlite3[corrupt] database disk image is malformed")
            end
        end)
        local s = open(path, nil, sqlite)
        start(s)
        lie = true
        local ok, err = s:flush()
        assert_code(ok, err, "corrupt")
        assert_eq(s:flush(), true)
        assert_eq(files_like(path), { "" })
        assert_eq(#s:rows("coverage", 0, 9), 1)
        s:close()
    end
end

if not WAL then -- a folder without write access, again
    spec["damage that was reported is never written into"] = function()
        local dir = new_path() .. ".d"
        os.execute("mkdir " .. quote(dir))
        local path = dir .. "/history.sqlite3"
        local s = open(path, { C = ROOMY })
        for n = 1, 2000 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = ("x"):rep(100) }) end
        s:close()
        damage(path, 50)
        s = open(path)
        local bytes = read_file(path)
        assert_eq(s:export_jsonl(path .. ".jsonl"), false)
        start(s) -- goes into a page that is fine
        os.execute("chmod 500 " .. quote(dir))
        local results = {}
        for n = 1, 3 do results[n] = { s:flush() } end
        os.execute("chmod 700 " .. quote(dir))
        for n = 1, 3 do assert_eq(results[n], { false, "move_failed" }) end
        assert_eq(read_file(path) == bytes, true, "same bytes")
        assert_eq(s:flush(), true)
        assert_eq(errors_in(s), { "corrupt_file" })
        assert_eq(count(path, "coverage"), 2)
        s:close()
    end
end

if not WAL then -- a folder without write access, again
    spec["a damaged file is checked once, and again if another one takes its place"] = function()
        local dir = new_path() .. ".d"
        os.execute("mkdir " .. quote(dir))
        local path, good = dir .. "/history.sqlite3", dir .. "/good.sqlite3"
        open(good):close()
        local checks = 0
        local sqlite = wrapped(nil, function(text)
            if text:find("integrity_check", 1, true) then checks = checks + 1 end
        end)
        local s = open(path, { C = ROOMY }, sqlite)
        for n = 1, 2000 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = ("x"):rep(100) }) end
        s:close()
        damage(path, 50)
        s = open(path, nil, sqlite)
        s:export_jsonl(path .. ".jsonl")
        start(s)
        os.execute("chmod 500 " .. quote(dir))
        for _ = 1, 4 do s:flush() end
        os.execute("chmod 700 " .. quote(dir))
        assert_eq(checks, 1)

        local bytes = read_file(good)
        os.rename(good, path)
        local ok, err = s:flush()
        assert_code(ok, err, "other_file")
        assert_eq(checks, 2)
        assert_eq(files_like(path), { "" }, "a good file is not moved on an old verdict")
        assert_eq(read_file(path) == bytes, true)
        s:close()
    end
end

spec["damage found while reading: new file, same ids, waiting rows kept"] = function()
    local path = new_path()
    local s = open(path)
    s:book("other", { title = "Not in use" })
    for n = 1, 600 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = ("x"):rep(100) }) end
    s:close()

    s = open(path)
    local book_id = s:book("aa", { title = "T", first_seen_ts = 5 })
    local layout_id = s:layout({ font_size = 20 })
    s:add("book_event", { book_id = book_id, ts = 1, kind = "highlights", value = 3 })
    s:flush(true)
    local install_id = sql(path, "SELECT value FROM meta WHERE key = 'install_id'")[1]
    damage(path, 3)
    local bytes = read_file(path)
    local view = s:add("page_view", { book_id = book_id, layout_id = layout_id, start_ts = 1000 })
    s:set_state("speed", { level = 1 })
    assert_eq(s:flush(), true)

    assert_eq(s:rows("page_view", 0, 9),
        { { id = view, book_id = book_id, layout_id = layout_id, start_ts = 1000 } })
    assert_eq(s:rows("book", 0, 9), { { id = book_id, md5 = "aa", title = "T", first_seen_ts = 5 } })
    assert_eq(s:rows("layout", 0, 9)[1].id, layout_id)
    assert_eq(s:book("aa", {}), book_id)
    assert_eq(s:new_id("page_view"), view + 1)
    assert_eq(s:last_book_event(book_id, "highlights"), nil, "it is in the old file")
    assert_eq(s:get_state("speed"), { level = 1 })
    assert_eq(errors_in(s), { "corrupt_file" })
    assert_eq(sql(path, "SELECT value FROM meta WHERE key = 'install_id'")[1] ~= install_id, true)
    local names = files_like(path)
    assert_eq(names, { "", ".corrupt-20260101-000000" })
    assert_eq(read_file(path .. names[2]) == bytes, true, "the damaged file is kept as it was")
    s:close()
end

spec["files that aren't ours to change: newer, foreign"] = function()
    -- A file from a newer version is refused and left alone.
    do
        local path = new_path()
        open(path):close()
        sql(path, "UPDATE meta SET value = 99 WHERE key = 'schema_version'")
        -- The newer version may have made the other choice.
        sql(path, "PRAGMA journal_mode = " .. (WAL and "TRUNCATE" or "WAL"))
        local before = read_file(path)
        local s, err = try_open(path, { plugin_version = "0.2.0" })
        assert_code(s, err, "newer_version")
        assert_eq(read_file(path) == before, true, "same bytes")
        assert_eq(files_like(path), { "" })
    end
    -- Someone else's database is refused and left alone.
    do
        for _, statement in ipairs({ "CREATE TABLE book (id, title)", "CREATE TABLE meta (key, value)" }) do
            local path = new_path()
            local conn = SQ3.open(path)
            conn:exec(statement)
            conn:close()
            local before = read_file(path)
            local s, err = try_open(path)
            assert_code(s, err, "not_a_history")
            assert_eq(read_file(path) == before, true, "same bytes")
            assert_eq(files_like(path), { "" })
        end
    end
end

spec["written rows survive an empty battery, as far as SQLite can promise"] = function()
    local path, conn = new_path(), nil
    local sqlite = wrapped(function(c) conn = c end)
    local function check(when)
        assert_eq(tonumber((conn:rowexec("PRAGMA synchronous"))), WAL and 1 or 2, when)
        assert_eq(conn:rowexec("PRAGMA journal_mode"), WAL and "wal" or "truncate", when)
    end
    local s = open(path, nil, sqlite)
    check("new")
    s:close()
    sql(path, "PRAGMA journal_mode = " .. (WAL and "TRUNCATE" or "WAL"))
    s = open(path, nil, sqlite)
    check("reopened, after another program changed it")
    s:close()
end

-- Killed ----------------------------------------------------------------------

-- Starts a KOReader Lua process with the store as `s` and returns its pid.
local function child(path, body)
    local script = path .. ".child.lua"
    write_file(script, [[
        require("setupkoenv")
        package.path = ]] .. string.format("%q", TEST_ROOT .. "/?.lua;") .. [[ .. package.path
        local SQ3 = require("lua-ljsqlite3/init")
        local store = require("readingprofile_store")
        local opts = { wal = ]] .. tostring(WAL) .. [[,
            C = require("readingprofile_constants").with({ BUFFER_MAX_ROWS = 5000 }) }
        local path = ]] .. string.format("%q", path) .. "\n" .. body)
    local pipe = io.popen("KO_HOME=" .. quote(DIR) .. " ./luajit " .. quote(script)
        .. " > " .. quote(path .. ".log") .. " 2>&1 & echo $!")
    local pid = pipe:read("*l")
    pipe:close()
    return assert(pid:match("^%d+$"))
end

local function wait_for(path, pid)
    for _ = 1, 1000 do
        local text = read_file(path)
        if text and text ~= "" then return end
        ffi_util.usleep(10000)
    end
    os.execute("kill -9 " .. pid)
    error("the child process did not start: " .. tostring(read_file(path:gsub("%.%a+$", ".log"))))
end

local function kill(pid)
    os.execute("kill -9 " .. pid)
    -- Gone, or a zombie that nobody has collected yet: its locks are free.
    for _ = 1, 500 do
        local stat = read_file("/proc/" .. pid .. "/stat")
        if not stat or stat:find(") Z ", 1, true) then return end
        ffi_util.usleep(10000)
    end
    error("the child process did not stop")
end

spec["killed: before the COMMIT, or after one that reported an error"] = function()
    -- Killed before the COMMIT, with half the batch in the file: nothing of it stays.
    do
        local path = new_path()
        local s = open(path)
        start(s)
        s:close()
        local pid = child(path, [[
        -- With almost no cache, SQLite writes pages to the file before the COMMIT.
        local sqlite = { open = function(...)
            local conn = SQ3.open(...)
            conn:exec("PRAGMA cache_size = 2")
            return {
                prepare = function(_, text)
                    if text == "COMMIT" and conn:rowexec("SELECT count(*) FROM page_view") > 0 then
                        local file = io.open(path .. ".ready", "wb")
                        file:write("ready")
                        file:close()
                        require("ffi/util").sleep(20)
                    end
                    return conn:prepare(text)
                end,
                set_busy_timeout = function(_, ms) conn:set_busy_timeout(ms) end,
                close = function() conn:close() end,
            }
        end }
        local s = assert(store.open(path, sqlite, opts))
        for n = 1, 2000 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = ("x"):rep(200) }) end
        s:flush()
    ]])
        local size = #read_file(path)
        wait_for(path .. ".ready", pid)
        kill(pid)
        if WAL then
            assert_eq(#read_file(path .. "-wal") > 100000, true, "rows had reached the log")
        else
            assert_eq(#read_file(path) > size + 100000, true, "rows had reached the file")
            assert_eq(#read_file(path .. "-journal") > 0, true, "and the journal is needed")
        end
        s = open(path)
        assert_eq(s:rows("page_view", 0, 9), {})
        assert_eq(#s:rows("coverage", 0, 9), 1, "what was there before is still there")
        assert_eq(sql(path, "PRAGMA integrity_check")[1], "ok")
        s:close()
    end
    -- A COMMIT that worked but reported an error is not repeated.
    do
        local path = new_path()
        local lie = false
        local sqlite = wrapped(nil, function(text, conn)
            if lie and text == "COMMIT" then
                lie = false
                conn:exec("COMMIT")
                error("ljsqlite3[ioerr] disk I/O error")
            end
        end)
        local s = open(path, nil, sqlite)
        s:book("aa", { title = "T" })
        s:add("page_view", { book_id = 1, start_ts = 1.5, page_label = "7", wl_hist = { 1, 2 }, touched = true })
        lie = true
        local ok, err = s:flush()
        assert_code(ok, err, "ioerr")
        s:book("aa", { rating = 4 })
        assert_eq(s:flush(), true)
        assert_eq(count(path, "page_view"), 1)
        assert_eq(s:rows("book", 0, 9), { { id = 1, md5 = "aa", title = "T", rating = 4 } })
        assert_eq(errors_in(s), {}, "nothing was lost, so there is no note")
        s:close()
    end
end

spec["killed at any moment: whole batches only, and none that was confirmed is lost"] = function()
    local path = new_path()
    open(path):close()
    local confirmed = {}
    for round = 1, 8 do
        os.remove(path .. ".ready")
        local pid = child(path, [[
            local s = assert(store.open(path, SQ3, opts))
            local file = io.open(path .. ".ready", "wb")
            local stop = os.time() + 20 -- should nobody kill it
            for batch = ]] .. round .. [[ * 1000000, math.huge do
                if os.time() > stop then break end
                for _ = 1, 50 do s:add("reader_event", { ts = 1, kind = "battery", value = batch }) end
                if s:flush() then
                    file:write(batch, "\n")
                    file:flush()
                end
            end
        ]])
        wait_for(path .. ".ready", pid)
        ffi_util.usleep(20000 + 23000 * round)
        kill(pid)
        for line in read_file(path .. ".ready"):gmatch("(%d+)\n") do
            confirmed[#confirmed + 1] = tonumber(line)
        end
        local s = open(path)
        s:close()
        assert_eq(sql(path, "PRAGMA integrity_check")[1], "ok")
    end
    assert_eq(files_like(path .. ".corrupt"), {})
    local stored = {}
    local conn = SQ3.open(path, "ro")
    local result = conn:exec("SELECT value, count(*) FROM reader_event GROUP BY value")
    conn:close()
    for i, batch in ipairs(result[1]) do
        stored[tonumber(batch)] = true
        assert_eq(tonumber(result[2][i]), 50, "batch " .. tonumber(batch))
    end
    assert_eq(#confirmed >= 8, true)
    for _, batch in ipairs(confirmed) do assert_eq(stored[batch], true, "batch " .. batch) end
    print(string.format("  killed 8 times: %d confirmed batches, all there", #confirmed))
end

-- Export ----------------------------------------------------------------------

spec["an export that fails leaves the earlier one alone"] = function()
    local path = new_path()
    local s = open(path)
    for n = 1, 500 do s:add("page_view", { book_id = 1, start_ts = n }) end
    local out = path .. ".jsonl"
    assert_eq(s:export_jsonl(out), true)
    local good = read_file(out)
    -- /dev/full gives the real "no space left on device".
    os.execute("ln -s /dev/full " .. quote(out .. ".part"))
    local ok, err, rows = s:export_jsonl(out)
    assert_code(ok, err, "write_failed")
    assert_eq(rows, nil)
    assert_eq(read_file(out) == good, true)
    assert_eq(read_file(out .. ".part"), nil, "no half export")
    -- A small export fits into the buffer of the C library, so that only
    -- emptying it shows the full disk.
    local small = open(new_path())
    start(small)
    os.execute("ln -s /dev/full " .. quote(out .. ".part"))
    ok, err = small:export_jsonl(out)
    assert_code(ok, err, "write_failed")
    assert_eq(read_file(out) == good, true)
    small:close()
    ok, err = s:export_jsonl(DIR .. "/missing/out.jsonl")
    assert_code(ok, err, "write_failed")
    assert_eq(s:export_jsonl(out), true)
    s:close()
end

-- Nothing raises --------------------------------------------------------------

spec["no call raises, whatever it is given"] = function()
    local path = new_path()
    local bad = { false, true, -1, 0 / 0, math.huge, "", "book", {}, { 1 }, function() end }
    local calls = { "book", "layout", "toc", "new_id", "add", "update", "last_book_event", "rows",
        "set_state", "get_state", "export_jsonl", "flush", "close" }
    local s = open(path, { now = function() error(PRIVATE) end })
    local function all(...)
        for _, name in ipairs(calls) do
            if name ~= "close" then
                local ok, err = pcall(s[name], s, ...)
                assert_eq(ok, true, name .. ": " .. tostring(err))
            end
        end
    end
    all()
    for _, a in ipairs(bad) do
        -- A name with a slash, so that no export lands in KOReader's folder.
        if type(a) ~= "string" or a == "" then all(a) end
        for _, name in ipairs({ "book", "page_view", "toc_snapshot" }) do
            for _, method in ipairs({ "add", "update", "rows", "new_id" }) do
                assert_eq(pcall(s[method], s, name, a, a), true, method)
            end
        end
    end
    s:flush()
    assert_eq(s:close(), true)
    assert_eq(s:close(), true, "twice is fine")
    for _, name in ipairs(calls) do
        if name ~= "close" then
            local result, err = s[name](s, "book", {})
            assert_eq({ result or false, err }, { false, "closed" }, name)
        end
    end
    for _, a in ipairs(bad) do
        local ok, opened = pcall(store.open, a, a, a)
        assert_eq({ ok, opened }, { true, nil })
    end
end

spec["errors hold no path, title or SQL"] = function()
    local path = DIR .. "/" .. PRIVATE .. (WAL and " 2" or "") .. ".sqlite3"
    local mode
    local sqlite = wrapped(nil, function(text)
        if mode and text:find(mode) then error("cannot open " .. path .. ": " .. PRIVATE) end
    end)
    local s = open(path, nil, sqlite)
    for _, pattern in ipairs({ "^BEGIN", "^INSERT", "^COMMIT", "^SELECT", "^PRAGMA" }) do
        s:book("aa", { title = PRIVATE })
        s:add("coverage", { ts = 1, kind = "app_start" })
        mode = pattern
        for _, result in ipairs({ { s:flush() }, { s:rows("book", 0, 1) }, { s:get_state("x") },
            { s:export_jsonl(path .. ".jsonl") } }) do
            if result[2] then assert_eq(result[2]:match("^[%l_]+$") or result[2], "internal", pattern) end
        end
        mode = nil
        assert_eq(s:flush(), true, pattern)
    end
    assert_eq(errors_in(s), {})
    assert_eq(#s:rows("coverage", 0, 99), 5, "and nothing was lost")
    s:close()
end

return spec, {
    child = child, count = count, damage = damage, errors_in = errors_in, kill = kill, new_path = new_path,
    open = open, quote = quote, read_file = read_file, sql = sql, start = start, try_open = try_open,
    wait_for = wait_for, wrapped = wrapped, write_file = write_file,
}
