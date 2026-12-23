-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The history file with a write-ahead log (opts.wal). First everything in
-- store.lua and store_failures.lua again, then what only this mode can get
-- wrong: the newest rows are in a second file, "-wal", that SQLite applies to
-- whatever database it finds beside it.
local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local ffi_util = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local store = require("readingprofile_store")

local spec = {}
local function load_spec(name)
    return assert(loadfile(TEST_ROOT .. "/tests/plugin/" .. name .. ".lua"))("wal")
end
local failures, t = load_spec("store_failures")

-- The same rules in the other mode. If one fails, its name is said.
for name, tests in pairs({ ["all that store.lua asks for"] = load_spec("store"),
    ["all the trouble of store_failures.lua"] = failures }) do
    spec[name] = function()
        for what, test in pairs(tests) do
            if what ~= "30,000 rows are exported with bounded memory" then
                local ok, err = xpcall(test, debug.traceback)
                if not ok then error(what .. ": " .. tostring(err), 0) end
            end
        end
    end
end

local DIR = DataStorage:getDataDir()
local open, sql, count, start, read_file, quote = t.open, t.sql, t.count, t.start, t.read_file, t.quote

local function size(path)
    return lfs.attributes(path, "size") or 0
end

local function sh(command)
    assert_eq(os.execute(command) == 0, true, command)
end

-- What a crash at this moment would leave under `to`. By another program:
-- closing a database file here would drop SQLite's locks.
local function snapshot(path, to)
    sh("cp " .. quote(path) .. " " .. quote(to))
    os.remove(to .. "-wal")
    if lfs.attributes(path .. "-wal") then
        sh("cp " .. quote(path .. "-wal") .. " " .. quote(to .. "-wal"))
    end
end

-- A history as after a crash: one row in the file, one only in the log.
local function crashed(prepare)
    local path, copy = t.new_path(), t.new_path()
    local s = open(path)
    start(s)
    s:flush(true)
    if prepare then prepare(path, s) end
    start(s)
    s:flush()
    snapshot(path, copy)
    s:close()
    assert_eq(size(copy .. "-wal") > 0, true, "there is a log")
    return copy
end

-- Names of what was put aside.
local function set_aside(path)
    local list = {}
    local pipe = io.popen("ls -d " .. quote(path) .. ".corrupt-* 2>/dev/null")
    for name in pipe:lines() do list[#list + 1] = name:sub(#path + 1) end
    pipe:close()
    return list
end

local function good(path)
    assert_eq(sql(path, "PRAGMA integrity_check")[1], "ok")
end

-- The connection the store uses, and hooks: fail[pattern] = error text.
local function spy()
    local seen = { fail = {}, texts = {} }
    seen.sqlite = t.wrapped(function(conn) seen.conn = conn end, function(text)
        -- The last thing before a close is a checkpoint, if there is a log.
        if text:find("wal_checkpoint", 1, true) then seen.mode_at_close = seen.mode() end
        seen.texts[#seen.texts + 1] = text
        for pattern, err in pairs(seen.fail) do
            if text:find(pattern) then error(err) end
        end
    end)
    function seen.mode()
        return { seen.conn:rowexec("PRAGMA journal_mode"), tonumber((seen.conn:rowexec("PRAGMA synchronous"))) }
    end
    function seen.count(pattern)
        local n = 0
        for _, text in ipairs(seen.texts) do
            if text:find(pattern) then n = n + 1 end
        end
        return n
    end
    return seen
end
local IOERR = "ljsqlite3[ioerr] disk I/O error"

-- Durable flushes -------------------------------------------------------------

spec["checkpoints: what a flush leaves where"] = function()
    -- A plain flush leaves the rows in the log, a durable one completes the main file.
    do
        local path, copy = t.new_path(), t.new_path()
        local s = open(path)
        s:flush(true)
        start(s)
        s:flush()
        assert_eq(size(path .. "-wal") > 0, true)
        assert_eq(s:flush(true), true, "nothing waits, but the log isn't empty")
        assert_eq(size(path .. "-wal"), 0)
        start(s)
        assert_eq(s:flush(true), true)
        sh("cp " .. quote(path) .. " " .. quote(copy)) -- the main file alone
        assert_eq(count(copy, "coverage"), 2)

        local second = open(path)
        start(second)
        assert_eq(second:close(), true)
        assert_eq(size(path .. "-wal"), 0, "also when someone else goes on")
        start(s)
        assert_eq(s:close(), true)
        for _, side in ipairs({ "-wal", "-shm" }) do
            assert_eq(lfs.attributes(path .. side, "mode"), nil, "nothing is left beside it")
        end
        assert_eq(count(path, "coverage"), 4)
    end
    -- A checkpoint that fails is reported, and no row is written twice or lost.
    do
        local path, seen = t.new_path(), spy()
        local s = open(path, nil, seen.sqlite)
        start(s)
        seen.fail["wal_checkpoint"] = IOERR
        assert_eq({ s:flush(true) }, { false, "ioerr" })
        assert_eq(s:flush(), true, "the rows are written all the same")
        start(s)
        assert_eq({ s:close(), s:close() }, { true, true }, "written, so there is nothing to keep")
        seen.fail = {}
        s = open(path)
        assert_eq(#s:rows("coverage", 0, 9), 2)
        assert_eq(t.errors_in(s), {})
        s:close()
    end
    -- A durable flush while someone reads: true, and the log is on the disk.
    do
        local path = t.new_path()
        local s = open(path)
        start(s)
        s:flush(true)
        local reader = SQ3.open(path)
        reader:exec("BEGIN; SELECT * FROM coverage")
        start(s)
        s:flush()
        local real, synced = ffi_util.fsyncOpenedFile, 0
        ffi_util.fsyncOpenedFile = function(...)
            synced = synced + 1
            return real(...)
        end
        local results = { { s:flush(true) } }
        ffi_util.fsyncOpenedFile = function() return false, "Input/output error" end
        results[2] = { s:flush(true) }
        ffi_util.fsyncOpenedFile = real
        assert_eq({ results, synced }, { { { true }, { false, "ioerr" } }, 1 })
        assert_eq(size(path .. "-wal") > 0, true, "the reader still needs it")
        assert_eq(tonumber(reader:exec("SELECT count(*) FROM coverage")[1][1]), 1)
        reader:exec("COMMIT")
        reader:close()
        assert_eq(s:flush(true), true)
        assert_eq(size(path .. "-wal"), 0)
        assert_eq(#s:rows("coverage", 0, 9), 2)
        s:close()
    end
    -- The log doesn't grow without limit when no durable flush comes.
    do
        local path = t.new_path()
        local s = open(path)
        local largest = 0
        for n = 1, 400 do
            for _ = 1, 20 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = ("x"):rep(500) }) end
            assert_eq(s:flush(), true)
            largest = math.max(largest, size(path .. "-wal"))
        end
        assert_eq(largest > 1e6 and largest < 6e6, true, "largest log: " .. largest)
        assert_eq(size(path) > 1e6, true, "the rows moved into the main file")
        s:close()
        good(path)
        assert_eq(count(path, "page_view"), 8000)
    end
end

-- From one mode to the other --------------------------------------------------

spec["a history goes on in either mode, also after a crash"] = function()
    local path, seen = crashed(), spy()
    for n, wal in ipairs({ false, true, false, true }) do
        local s = open(path, { wal = wal }, seen.sqlite)
        assert_eq(seen.mode(), wal and { "wal", 1 } or { "truncate", 2 })
        start(s)
        assert_eq(#s:rows("coverage", 0, 9), 2 + n)
        assert_eq(s:close(), true)
        good(path)
    end
end

spec["a lock is not a refusal"] = function()
    local path, seen = t.new_path(), spy()
    open(path, { wal = false }):close()
    local other = SQ3.open(path)
    other:exec("BEGIN IMMEDIATE")
    open(path):close()
    other:exec("ROLLBACK")
    other:close()
    local s = open(path, nil, seen.sqlite)
    assert_eq(seen.mode(), { "wal", 1 })
    s:close()
end

spec["deleted while nothing waits: a durable flush makes a new file"] = function()
    local path = t.new_path()
    local s = open(path)
    s:book("aa", { title = "T" })
    s:flush()
    os.remove(path)
    assert_eq(s:flush(true), true)
    assert_eq(count(path, "book"), 1)
    s:close()
end

spec["replaced while someone reads the old one: rows wait"] = function()
    local path, backup = t.new_path(), t.new_path()
    open(backup):close()
    local s = open(path)
    start(s)
    s:flush()
    local reader = SQ3.open(path)
    reader:exec("BEGIN; SELECT * FROM coverage")
    start(s)
    s:flush()
    os.rename(backup, path)
    start(s)
    assert_eq({ s:flush() }, { false, "busy" })
    reader:exec("COMMIT")
    reader:close()
    assert_eq({ s:flush() }, { false, "other_file" })
    s:close()
    assert_eq(count(path, "coverage"), 0)
    good(path)
end

-- No write-ahead log possible -------------------------------------------------

-- Ways to keep SQLite from the memory it shares with other programs. It doesn't
-- follow a link there and says "cantopen"; a folder makes it say "readonly",
-- just as if the history itself couldn't be written.
local REFUSE = {
    link = function(path) sh("ln -s /nowhere/x " .. quote(path .. "-shm")) end,
    folder = function(path) sh("mkdir " .. quote(path .. "-shm")) end,
}

local function allow(path)
    sh("rm -rf " .. quote(path .. "-shm"))
end

spec["refused only while in use: the rows get through after all"] = function()
    for how, refuse in pairs(REFUSE) do
        local path, seen = t.new_path(), spy()
        local s = open(path, nil, seen.sqlite)
        start(s)
        s:flush()
        seen.fail["^BEGIN"] = IOERR -- so that the store has to connect again
        start(s)
        assert_eq(s:flush(), false, how)
        seen.fail = {}
        refuse(path)
        assert_eq(s:flush(), true, how)
        assert_eq(seen.mode(), { "truncate", 2 }, how)
        s:close()
        assert_eq(count(path, "coverage"), 2, how)
    end
end

spec["a refused log: another mode, remembered until the plugin is updated, and no row lost"] = function()
    -- Where the log is refused, the other mode is used, without a word.
    do
        for how, refuse in pairs(REFUSE) do
            local cases = {
                new = t.new_path(),
                begun_without = t.new_path(),
                begun_with = t.new_path(),
                after_a_crash = crashed(),
            }
            open(cases.begun_without, { wal = false }):close()
            open(cases.begun_with):close()
            for name, path in pairs(cases) do
                local what = how .. ", " .. name
                refuse(path)
                local seen = spy()
                local s = open(path, nil, seen.sqlite)
                assert_eq(seen.mode(), { "truncate", 2 }, what)
                start(s)
                assert_eq(s:flush(), true, what)
                assert_eq(s:flush(true), true, what)
                assert_eq(#s:rows("coverage", 0, 9), name == "after_a_crash" and 3 or 1, what)
                assert_eq(t.errors_in(s), {}, what)
                assert_eq(s:close(), true)
                good(path)
                assert_eq(set_aside(path), {}, what)
                assert_eq(lfs.attributes(path .. ".test", "mode"), nil, what)
            end
        end
    end
    -- A refusal counts after the second open, until the plugin is updated.
    -- One failure may be a passing one, so it takes two before nobody tries again.
    do
        for how, refuse in pairs(REFUSE) do
            local path, tries = t.new_path(), {}
            refuse(path)
            for n = 1, 4 do
                local seen = spy()
                open(path, nil, seen.sqlite):close()
                tries[n] = seen.count("journal_mode = WAL")
            end
            assert_eq(tries, { 1, 1, 0, 0 }, how)
            allow(path)
            local seen = spy()
            open(path, { plugin_version = "0.2.0" }, seen.sqlite):close()
            assert_eq(seen.mode_at_close, { "wal", 1 }, how)
        end
    end
    -- A refusal is remembered in the new file after damage as well.
    do
        for opens = 1, 2 do
            local path = t.new_path()
            REFUSE.link(path)
            local first = spy()
            local s = open(path, nil, first.sqlite)
            for n = 1, 600 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = ("x"):rep(100) }) end
            s:flush(true)
            if opens == 2 then
                s:close()
                s = open(path)
            else -- a new connection, or no page would be read from the file
                first.fail["^BEGIN"] = IOERR
                start(s)
                s:flush()
                first.fail = {}
            end
            t.damage(path, 3)
            start(s)
            assert_eq(s:flush(), true)
            assert_eq(t.errors_in(s), { "corrupt_file" })
            s:close()
            REFUSE.link(path) -- the other one was moved along
            local seen = spy()
            open(path, nil, seen.sqlite):close()
            open(path, nil, seen.sqlite):close()
            assert_eq(seen.count("journal_mode = WAL"), 2 - opens, "refused " .. opens .. " times before")
        end
    end
    -- Refused also where no log is wanted: the rows in it are kept.
    do
        for how, refuse in pairs(REFUSE) do
            local path, seen = crashed(), spy()
            refuse(path)
            local s = open(path, { wal = false }, seen.sqlite)
            assert_eq(seen.mode(), { "truncate", 2 }, how)
            start(s)
            assert_eq(s:flush(), true, how)
            assert_eq(#s:rows("coverage", 0, 9), 3, how)
            s:close()
        end
    end
    -- Refused while another program has the file: busy, and nothing is changed.
    do
        local path, seen = crashed(), spy()
        REFUSE.folder(path)
        t.write_file(path .. ".test", "someone's")
        local bytes, log = read_file(path), read_file(path .. "-wal")
        seen.fail["locking_mode = EXCLUSIVE"] = "ljsqlite3[busy] database is locked"
        local s, err = t.try_open(path, nil, seen.sqlite)
        assert_eq({ s or false, err }, { false, "busy" })
        assert_eq({ read_file(path) == bytes, read_file(path .. "-wal") == log }, { true, true })
        assert_eq(read_file(path .. ".test"), "someone's")
    end
    -- Damaged where the log is refused: moved aside like any other.
    do
        for how, refuse in pairs(REFUSE) do
            for _, log in ipairs({ false, true }) do
                local path = log and crashed() or t.new_path()
                if not log then open(path):close() end
                local text = read_file(path)
                t.write_file(path, text:sub(1, 100) .. ("\255"):rep(#text - 100)) -- still marked for a log
                refuse(path)
                local s = open(path)
                assert_eq(t.errors_in(s), { "corrupt_file" }, how)
                start(s)
                assert_eq(s:close(), true, how)
                good(path)
                assert_eq(#set_aside(path) >= 1, true, how)
            end
        end
    end
    -- A mode that can't be changed now is used as it is, and safely.
    do
        for _, wal in ipairs({ true, false }) do
            local path, seen = t.new_path(), spy()
            open(path, { wal = not wal }):close()
            local reader = SQ3.open(path)
            reader:exec("BEGIN; SELECT * FROM meta")
            local s = open(path, { wal = wal }, seen.sqlite)
            assert_eq(seen.mode(), { wal and "delete" or "wal", 2 }, "every flush waits for the disk")
            reader:exec("COMMIT")
            reader:close()
            start(s)
            assert_eq(s:flush(true), true)
            s:close()
            assert_eq(count(path, "coverage"), 1)
        end
    end
end

spec["read-only: rows wait, nothing is changed"] = function()
    -- Read-only folder: can't be opened for now, and nothing is changed.
    do
        local dir = t.new_path() .. ".d"
        sh("mkdir " .. quote(dir))
        local path = dir .. "/history.sqlite3"
        local s = open(path)
        start(s)
        s:close()
        local before = read_file(path)
        sh("chmod 500 " .. quote(dir) .. " && chmod 400 " .. quote(path))
        local writable = io.open(dir .. "/probe", "wb")
        local opened, err = t.try_open(path)
        sh("chmod 700 " .. quote(dir) .. " && chmod 600 " .. quote(path))
        assert_eq(writable, nil, "this test needs a user who isn't root")
        assert_eq({ opened or false, err }, { false, "readonly" })
        assert_eq(read_file(path) == before, true, "same bytes")
        local seen = spy()
        s = open(path, nil, seen.sqlite)
        assert_eq(seen.mode(), { "wal", 1 }, "not taken for a refusal")
        assert_eq(#s:rows("coverage", 0, 9), 1)
        s:close()
    end
    -- A folder that becomes read-only while in use: nothing is lost.
    do
        local dir = t.new_path() .. ".d"
        sh("mkdir " .. quote(dir))
        local path = dir .. "/history.sqlite3"
        local s = open(path)
        start(s)
        s:flush()
        sh("chmod 500 " .. quote(dir) .. " && chmod 400 " .. quote(path))
        for _ = 1, 3 do
            start(s)
            s:flush(true)
        end
        sh("chmod 700 " .. quote(dir) .. " && chmod 600 " .. quote(path))
        assert_eq(s:flush(true), true)
        s:close()
        assert_eq(count(path, "coverage"), 4)
    end
    -- A read-only file in a folder that isn't: rows wait, the mode stays.
    do
        for _, side in ipairs({ "", "-wal" }) do
            local path = crashed()
            sh("chmod 400 " .. quote(path .. side))
            local s, err = t.try_open(path)
            assert_eq(err, nil, side)
            start(s)
            assert_eq({ s:flush() }, { false, "readonly" }, side)
            assert_eq(#s:rows("coverage", 0, 9), 2, side)
            sh("chmod 600 " .. quote(path .. side))
            assert_eq(s:flush(), true, side)
            s:close()
            local seen = spy()
            s = open(path, nil, seen.sqlite)
            assert_eq(seen.mode(), { "wal", 1 }, side)
            assert_eq(#s:rows("coverage", 0, 9), 3, side)
            s:close()
        end
    end
end

-- Moved and replaced files ----------------------------------------------------

spec["the log and its file: moved, replaced, deleted, alone"] = function()
    -- Moved away while in use: the old file is complete, the new one goes on.
    do
        local path = t.new_path()
        local s = open(path)
        start(s)
        s:flush() -- only in the log
        os.rename(path, path .. ".moved")
        start(s)
        assert_eq(s:flush(), true)
        assert_eq(#s:rows("coverage", 0, 9), 1)
        s:close()
        assert_eq({ count(path .. ".moved", "coverage"), count(path, "coverage") }, { 1, 1 })
        good(path)
        good(path .. ".moved")
    end
    -- Replaced while in use: the log never gets into the other file.
    do
        for _, broken in ipairs({ false, true }) do
            local path, backup, seen = t.new_path(), t.new_path(), spy()
            local b = open(backup)
            b:book("bb", { title = "Other" })
            b:close()
            local before = read_file(backup)
            local s = open(path, nil, seen.sqlite)
            s:book("aa", { title = "T" })
            for n = 1, 50 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = ("x"):rep(500) }) end
            s:flush() -- only in the log
            os.execute("ln " .. quote(path) .. " " .. quote(path .. ".old"))
            os.rename(backup, path)
            start(s)
            if broken then seen.fail["wal_checkpoint"] = IOERR end
            assert_eq({ s:flush() }, { false, "other_file" })
            assert_eq({ s:close() }, { false, "other_file" })
            assert_eq(read_file(path) == before, true, "same bytes")
            good(path)
            if broken then
                assert_eq(#set_aside(path) >= 1, true, "the log is kept beside it")
            else
                assert_eq(count(path .. ".old", "page_view"), 50, "the rows are in the file they belong to")
            end
            s = open(path)
            assert_eq(s:rows("book", 0, 9)[1].title, "Other")
            s:close()
        end
    end
    -- A log deleted while in use costs nothing.
    do
        local path, copy = t.new_path(), t.new_path()
        local s = open(path)
        start(s)
        s:flush()
        os.remove(path .. "-wal")
        start(s)
        assert_eq(s:flush(), true)
        snapshot(path, copy) -- as a crash right now would leave it
        s:close()
        assert_eq({ count(copy, "coverage"), count(path, "coverage") }, { 2, 2 })
    end
    -- A log without its main file is kept, and doesn't get into the new one.
    do
        local path = crashed()
        local log = read_file(path .. "-wal")
        os.remove(path)
        local s = open(path)
        assert_eq(s:rows("book", 0, 9), {})
        assert_eq(t.errors_in(s), { "corrupt_file" }, "noted")
        s:close()
        assert_eq(count(path, "coverage"), 1)
        assert_eq(set_aside(path), { ".corrupt-20260101-000000-wal" })
        assert_eq(read_file(path .. ".corrupt-20260101-000000-wal") == log, true, "same bytes")
    end
end

-- Damaged and foreign files ---------------------------------------------------

spec["damaged and foreign files with a log"] = function()
    -- A damaged file and its log are moved together, or not at all.
    do
        local path = crashed()
        local bytes, log = "not a database" .. ("."):rep(8000), read_file(path .. "-wal")
        t.write_file(path, bytes)
        local real = os.rename
        for _, stuck in ipairs({ path, path .. "-wal" }) do
            os.rename = function(from, to)
                if from == stuck then return nil, "Input/output error", 5 end
                return real(from, to)
            end
            local s, err = t.try_open(path)
            os.rename = real
            assert_eq({ s or false, err }, { false, "move_failed" })
            assert_eq({ size(path), size(path .. "-wal") }, { #bytes, #log }, stuck)
            assert_eq(set_aside(path), {}, stuck)
        end
        local s = open(path)
        assert_eq(t.errors_in(s), { "corrupt_file" })
        s:close()
        local base = path .. ".corrupt-20260101-000000"
        assert_eq(read_file(base) == bytes, true)
        assert_eq(read_file(base .. "-wal") == log, true, "the log goes along")
    end
    -- A damaged file that can't be moved is checked once, until its log changes.
    do
        local path, seen = t.new_path(), spy()
        local s = open(path, nil, seen.sqlite)
        for n = 1, 600 do s:add("page_view", { book_id = 1, start_ts = n, start_xp = ("x"):rep(300) }) end
        s:close()
        t.damage(path, 40)
        s = open(path, nil, seen.sqlite)
        s:export_jsonl(path .. ".jsonl")
        start(s)
        local real = os.rename
        os.rename = function() return nil, "Input/output error", 5 end
        local results = {}
        for n = 1, 4 do results[n] = { s:flush() } end
        local checks = seen.count("integrity_check")
        t.write_file(path .. "-wal", ("x"):rep(100))
        s:flush()
        os.rename = real
        for n = 1, 4 do assert_eq(results[n], { false, "move_failed" }) end
        assert_eq({ checks, seen.count("integrity_check") }, { 1, 2 })
        assert_eq(s:flush(), true)
        assert_eq(t.errors_in(s), { "corrupt_file" })
        s:close()
    end
    -- A refused file and its log keep every byte.
    do
        local newer = crashed(function(path) sql(path, "UPDATE meta SET value = 99 WHERE key = 'schema_version'") end)
        local foreign = t.new_path()
        local conn = SQ3.open(foreign .. "x")
        conn:exec("PRAGMA journal_mode = WAL; CREATE TABLE book (id, title); INSERT INTO book VALUES (1, 'x')")
        snapshot(foreign .. "x", foreign)
        conn:close()
        for path, want in pairs({ [newer] = "newer_version", [foreign] = "not_a_history" }) do
            local bytes, log = read_file(path), read_file(path .. "-wal")
            local s, err = t.try_open(path)
            assert_eq({ s or false, err }, { false, want })
            assert_eq({ read_file(path) == bytes, read_file(path .. "-wal") == log }, { true, true }, want)
        end
    end
    -- A log that can't be read is an error, and nothing is changed.
    do
        for how, refuse in pairs({ link = REFUSE.link, folder = REFUSE.folder, fine = function() end }) do
            local path = crashed()
            local bytes, log = read_file(path), read_file(path .. "-wal")
            refuse(path)
            sh("chmod 000 " .. quote(path .. "-wal"))
            local s, err = t.try_open(path)
            sh("chmod 600 " .. quote(path .. "-wal"))
            assert_eq({ s or false, err }, { false, "log_unusable" }, how)
            assert_eq({ read_file(path) == bytes, read_file(path .. "-wal") == log }, { true, true }, how)
            s = open(path)
            assert_eq(#s:rows("coverage", 0, 9), 2, how)
            s:close()
        end
    end
end

spec["an export never replaces what belongs to the history"] = function()
    local path = t.new_path()
    local s = open(path)
    start(s)
    s:flush()
    for _, side in ipairs({ "", "-wal", "-shm", "-journal" }) do
        assert_eq({ s:export_jsonl(path .. side) }, { false, "bad_path" }, side)
        assert_eq({ s:export_jsonl(DIR .. "/./" .. path:match("[^/]+$") .. side) }, { false, "bad_path" }, side)
    end
    s:close()
    assert_eq(count(path, "coverage"), 1)
end

-- Power cuts ------------------------------------------------------------------
--
-- What SQLite guarantees with synchronous=NORMAL: before a checkpoint writes to
-- the main file, the log is on the disk; before the log is used again from its
-- beginning, the main file is, and so is the log's new header. All other writes
-- may be missing, in any order, block by block. The copies below are made so.

local BLOCK = 512
local seed = 20260101
local function random(n) -- 1..n, the same in every run
    seed = (seed * 16807) % 2147483647
    return seed % n + 1
end

-- Every block from one of the versions, or zeros where none has any.
local function mixed(versions, from, length)
    local parts = { versions[#versions]:sub(1, from) }
    for at = from, length - 1, BLOCK do
        local block = versions[random(#versions)]:sub(at + 1, math.min(at + BLOCK, length))
        parts[#parts + 1] = block .. ("\0"):rep(math.min(BLOCK, length - at) - #block)
    end
    return table.concat(parts)
end

-- Opens what the cut left. Whole batches, in order, none missing before the
-- last, and at least those up to `safe`.
local function check_cut(main, log, safe, newest, what)
    local path = t.new_path()
    t.write_file(path, main)
    t.write_file(path .. "-wal", log)
    local s = open(path)
    assert_eq(t.errors_in(s), {}, what)
    s:close()
    good(path)
    local result = sql(path, "SELECT group_concat(n) FROM (SELECT value || ':' || count(*) AS n "
        .. "FROM reader_event GROUP BY value ORDER BY value)")
    local last = 0
    for batch, rows in tostring(result[1]):gmatch("(%d+):(%d+)") do
        assert_eq({ tonumber(batch), tonumber(rows) }, { last + 1, 7 }, what)
        last = last + 1
    end
    assert_eq(last >= safe and last <= newest, true, ("%s: %d of %d..%d"):format(what, last, safe, newest))
    os.remove(path)
    return last
end

spec["a power cut costs at most what came after the last durable flush"] = function()
    local path, copy = t.new_path(), t.new_path()
    local s = open(path)
    local batch = 0
    local function flush(durable)
        batch = batch + 1
        for _ = 1, 7 do s:add("reader_event", { ts = 1, kind = "battery", value = batch }) end
        assert_eq(s:flush(durable), true)
        snapshot(path, copy)
        return read_file(copy), read_file(copy .. "-wal")
    end
    flush()
    local before = flush(true)
    local safe = batch
    local main, log
    for _ = 1, 8 do main, log = flush() end
    assert_eq(main == before, true, "the main file isn't touched between checkpoints")

    local found = {}
    for n = 1, 14 do -- the log is cut off anywhere, or has holes
        found[check_cut(main, log:sub(1, random(#log)), safe, batch, "cut off")] = true
        check_cut(main, mixed({ "", log, log, log, log, log }, 32, #log), safe, batch, "holes " .. n)
    end
    local different = 0
    for _ in pairs(found) do different = different + 1 end
    assert_eq(different >= 4, true, "the cuts fell into different batches")

    -- During the checkpoint: all of the log is there, and some of the main file.
    local after = flush(true)
    snapshot(path, copy)
    -- The same batches once more, with the log still there.
    local other = SQ3.open(path)
    main, log = flush()
    local newest = batch
    other:exec("PRAGMA wal_checkpoint(PASSIVE)")
    snapshot(path, copy)
    local done = read_file(copy)
    assert_eq(#after > 0 and done ~= main, true, "the checkpoint wrote something")
    for n = 1, 10 do
        assert_eq(check_cut(mixed({ main, done }, 0, #done), log, newest, newest, "checkpoint " .. n), newest)
        assert_eq(check_cut(mixed({ main, done }, 0, #main), log, newest, newest, "short " .. n), newest)
    end

    -- The log is used again from its beginning: old and new blocks in it.
    local _, reused = flush()
    other:close()
    assert_eq(#reused >= #log and reused:sub(1, 32) ~= log:sub(1, 32), true, "a new header over the old one")
    for n = 1, 10 do
        check_cut(done, mixed({ log, reused }, 32, #reused), newest, batch, "used again " .. n)
        check_cut(done, mixed({ log, "", reused }, 32, #reused), newest, batch, "used again, holes " .. n)
    end
    s:close()
end

return spec
