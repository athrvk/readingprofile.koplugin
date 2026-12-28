-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The reader's history: one SQLite file, written in batches, and its export.
Interface: docs/contracts.md, "readingprofile_store.lua".

    local s, err = store.open(path, require("lua-ljsqlite3/init"), opts)

What keeps the history safe:

- No call raises. Failures return nil or false and a short fixed code, never
  SQLite's own message: that one holds paths.
- Rows wait in memory until a COMMIT succeeded. A failed flush keeps them all.
- Nothing is deleted or replaced unless the reader asks for it (delete_book,
  delete_all). A damaged file is renamed, and only after SQLite's integrity
  check has confirmed the damage.
- A file from a newer plugin, or one that isn't ours, is not opened at all.

With opts.wal the file has a write-ahead log. A plain flush then only appends
to "-wal" and waits for nothing, so an empty battery can cost what came after
the last durable flush, but never damages the file. A durable flush moves the
log into the main file (a checkpoint), which alone is complete afterwards.
Without opts.wal, or where the log doesn't work, it is a rollback journal
(TRUNCATE) with synchronous=FULL: every flush waits for the disk.

SQLite applies a "-wal" to whatever database lies beside it, and deletes one
without a database. So the main file is never replaced, moved or created
without looking after its log.

Everything needed to hand out ids is read once, at open. So one file has one
store: opening a path that is already open here gives a second handle to it.
]]

local constants = require("readingprofile_constants")
local ffi = require("ffi")
local ffi_util = require("ffi/util")
local jsonl = require("readingprofile_jsonl")
local lfs = require("libs/libkoreader-lfs")
local md5 = require("ffi/sha2").md5
local schema = require("readingprofile_schema")

local store = {}

-- How long SQLite waits for another program's lock. The screen waits too.
local BUSY_TIMEOUT_MS = 500
local MAX_ID = 2 ^ 53
-- An export is written in pieces of about this many bytes.
local EXPORT_CHUNK = 256 * 1024
-- When nothing durable comes, the log is moved into the main file at the flush
-- that makes it longer than this, in pages of 4 KB. That flush waits for the disk.
local CHECKPOINT_PAGES = 1000

-- SQLite's codes for a file that may be broken, and for one bad row.
local DAMAGED = { corrupt = true, notadb = true }
-- What SQLite says where it can't have the shared memory of a write-ahead log.
-- "readonly" can also mean what it says: see attach_without_wal.
local NO_WAL = { ioerr = true, cantopen = true, protocol = true, nolfs = true, readonly = true }
local ROW_REFUSED = { constraint = true, mismatch = true, toobig = true, range = true }
-- Ours: the file isn't the one that was loaded, or another program added to
-- it. What waits can never be written there.
local LOST_TOUCH = { other_file = true, out_of_step = true }

-- These tables are never dropped from the buffer: other rows refer to them.
local KEPT = { book = true, layout = true }
-- What a row is found by. Lookups rely on it, so it can't be changed later.
local IDENTITY = {
    book = { md5 = true },
    layout = { hash = true },
    toc_snapshot = { book_id = true, toc_hash = true },
    book_event = { book_id = true, kind = true },
}

-- What is recorded about one book, next to its own row.
local OF_BOOK = { "page_view", "reader_event", "prediction", "book_event", "toc_snapshot" }

-- "Set this column to NULL", where a plain nil means "not mentioned".
local NULL = {}

local is_column, column_list = {}, {}
for name, columns in pairs(schema.tables) do
    is_column[name] = {}
    for _, column in ipairs(columns) do is_column[name][column] = true end
    column_list[name] = table.concat(columns, ", ")
end

-- Errors ----------------------------------------------------------------------

local function fail(code)
    error({ code = code }, 0)
end

local function code_of(err)
    if type(err) == "table" and err.code then return err.code end
    local text = tostring(err)
    local line = text:match("^[^\n]-readingprofile_store%.lua:(%d+)")
    return text:match("ljsqlite3%[(%l+)%]") or (line and "internal:" .. line) or "internal"
end

-- Values ----------------------------------------------------------------------

-- What goes into the database for a Lua value; nil is NULL.
local function clean(table_name, column, value)
    if value == nil then return nil end
    local kind = type(value)
    if schema.json_columns[table_name .. "." .. column] then
        local text = kind == "table" and jsonl.encode(value)
        return text or fail("bad_value")
    end
    if kind == "boolean" then return value and 1 or 0 end
    if kind == "cdata" then
        value = tonumber(value)
        kind = type(value)
    end
    if kind == "number" then
        if value ~= value or math.abs(value) == math.huge then return nil end
        return value
    end
    return kind == "string" and value or fail("bad_value")
end

-- The wrapper binds Lua numbers as floats: a text column would keep 80 as "80.0".
local function to_sql(value)
    if type(value) == "number" and value % 1 == 0 and math.abs(value) < MAX_ID then
        return ffi.new("int64_t", value)
    end
    if value ~= NULL then return value end
end

local function from_sql(value)
    if type(value) == "cdata" then return tonumber(value) end
    if type(value) ~= "table" then return value end -- a table is a blob: never ours
end

local function from_row(table_name, raw)
    local row = {}
    for i, column in ipairs(schema.tables[table_name]) do
        local value = from_sql(raw[i])
        if value ~= nil and schema.json_columns[table_name .. "." .. column] then
            value = type(value) == "string" and jsonl.decode(value) or nil
        end
        row[column] = value
    end
    return row
end

local function is_id(value)
    return type(value) == "number" and value >= 1 and value < MAX_ID and value % 1 == 0
end

local function random_bytes(count)
    local file = io.open("/dev/urandom", "rb")
    local bytes = file and file:read(count)
    if file then file:close() end
    if not bytes or #bytes ~= count then fail("no_random") end
    return bytes
end

local function system_now()
    local ts = os.time()
    local utc = os.date("!*t", ts)
    utc.isdst = os.date("*t", ts).isdst
    return ts, (ts - os.time(utc)) / 60
end

-- Files -----------------------------------------------------------------------
--
-- A database file must not be opened here while SQLite has it open: closing our
-- handle would drop SQLite's locks. So these ask for attributes only. (Not true
-- of "-wal", which has no locks on it.)

local function is_missing(path)
    local mode, _, errno = lfs.attributes(path, "mode")
    return mode == nil and errno == 2 -- ENOENT
end

-- True for no file, and for the empty one that a failed creation leaves.
local function is_gone(path)
    return is_missing(path) or lfs.attributes(path, "size") == 0
end

local function has_log(path)
    return (lfs.attributes(path .. "-wal", "size") or 0) > 0
end

local function can_open(path, how)
    local file = io.open(path, how)
    if file then file:close() end
    return file ~= nil
end

-- Whether the database and its log can be written. Only for when no connection
-- is open.
local function are_files_writable(path)
    for _, name in ipairs({ path, path .. "-wal" }) do
        if not is_missing(name) and not can_open(name, "r+b") then return false end
    end
    return true
end

local function is_folder_writable(path)
    local scratch = path .. ".test"
    local is_ours = is_missing(scratch)
    if not can_open(scratch, "ab") then return false end
    if is_ours then os.remove(scratch) end
    return true
end

-- One name for a file, however its folder is spelled.
local function real_name(path)
    local folder, name = path:match("^(.*/)([^/]*)$")
    local real = ffi_util.realpath(folder or ".")
    return real and real .. "/" .. (name or path) or path
end

-- Tells whether a name still stands for the same file.
local function file_id(path)
    local a = lfs.attributes(path)
    return a and a.dev .. " " .. a.ino
end

-- Changes when the file or its log does, or when others take their place.
local function fingerprint(path)
    local parts = {}
    for i, name in ipairs({ path, path .. "-wal" }) do
        local a = lfs.attributes(name)
        parts[i] = a and table.concat({ a.dev, a.ino, a.size, a.modification, a.change }, " ") or "-"
    end
    return parts[1] ~= "-" and table.concat(parts, "/") or nil
end

local SIDE_FILES = { "", "-wal", "-shm", "-journal" }

-- Renames the database and what belongs to it to names that are free. With
-- `log_only`, just the log: the main file is gone, or another one.
local function move_aside(path, ts, log_only)
    local base = path .. ".corrupt-" .. os.date("!%Y%m%d-%H%M%S", ts)
    local target, count = base, 1
    local function taken()
        for _, side in ipairs(SIDE_FILES) do
            if not is_missing(target .. side) then return true end
        end
    end
    while taken() do
        count = count + 1
        -- An unusable name looks taken as well, and so would all the others.
        if count > 1000 then fail("move_failed") end
        target = base .. "-" .. count
    end
    -- The log first: SQLite would apply it to the next database here.
    local log_moved = os.rename(path .. "-wal", target .. "-wal")
    if not log_moved and not is_missing(path .. "-wal") then fail("move_failed") end
    if not log_only then
        if not os.rename(path, target) then
            if log_moved then os.rename(target .. "-wal", path .. "-wal") end
            fail("move_failed")
        end
        -- SQLite ignores a journal left beside a new, empty file: this may fail.
        os.rename(path .. "-journal", target .. "-journal")
    end
    os.rename(path .. "-shm", target .. "-shm") -- SQLite can make it again
end

-- SQL -------------------------------------------------------------------------

-- Runs one statement and closes it whatever happens. `each` gets every row, in
-- a table that is reused; NULL is nil.
local function run(conn, sql, values, count, each)
    local stmt = conn:prepare(sql)
    local ok, err = pcall(function()
        for i = 1, count or 0 do stmt:bind1(i, to_sql(values[i])) end
        local row = stmt:step({})
        while row do
            if each then each(row) end
            row = stmt:step(row)
        end
    end)
    stmt:close()
    if not ok then error(err, 0) end
end

local function open_conn(sqlite, path, mode)
    local conn = sqlite.open(path, mode)
    conn:set_busy_timeout(BUSY_TIMEOUT_MS)
    -- Else what is deleted, or was only moved to another page, stays readable in the
    -- file until its place is needed.
    run(conn, "PRAGMA secure_delete = ON")
    return conn
end

-- The first value of a statement's last row.
local function ask(conn, sql)
    local value
    run(conn, sql, nil, 0, function(row) value = from_sql(row[1]) end)
    return value
end

-- For looking without touching: closing the last connection that may write
-- would move the log into the file.
local function open_to_look(sqlite, path)
    return open_conn(sqlite, path, has_log(path) and "ro" or "rw")
end

-- Runs fn in a transaction. Raises what went wrong, after the rollback.
local function transaction(conn, how, fn)
    run(conn, "BEGIN " .. how)
    local ok, err = pcall(function()
        fn()
        run(conn, "COMMIT")
    end)
    if not ok then
        pcall(run, conn, "ROLLBACK")
        error(err, 0)
    end
end

local function put_meta(conn, key, value)
    run(conn, "INSERT INTO meta (key, value) VALUES (?, ?) "
        .. "ON CONFLICT (key) DO UPDATE SET value = excluded.value", { key, value }, 2)
end

local function put_state(conn, state)
    run(conn, "INSERT INTO model_state (" .. column_list.model_state .. ") VALUES (?, ?, ?, ?, ?) "
        .. "ON CONFLICT (key) DO UPDATE SET model_version = excluded.model_version, "
        .. "weights_version = excluded.weights_version, json = excluded.json, "
        .. "updated_ts = excluded.updated_ts", state, 5)
end

-- The store object ------------------------------------------------------------
--
-- path, key, sqlite, now, max_rows, plugin_version, feature_version   from open;
--             key is the real name of the file
-- users       how many handles are open
-- conn        nil after a failure, until the next use
-- wal         a write-ahead log is wanted and hasn't been refused
-- has_failed  it was refused at the last open, by this version
-- refusal     the key in meta that says so: wal_failed once, then no_wal
-- in_wal      the file has one
-- file, log   which files conn has open, by file_id
-- next_id     table = the next free id
-- books, layouts     md5 or hash = id
-- tocs        book id = { id, hash } of the latest snapshot
-- events      book id = { kind = { id, value } } of the latest event
-- Waiting to be written:
-- kept        ops on book and layout, at most one per row; kept_by finds them
-- queue       the other ops, from `first` to `last`
-- states, meta, problems     by key; problems become recorder_error rows
-- An op is { table_name, id, cols, insert, tried }. tried: it was in a COMMIT
--             that reported an error, so it may be in the file already
-- live        books and layouts used since open, to start a new file with
-- checked     the last answer of the integrity check, and for which file
-- suspect     damage was reported; nothing is written before that is cleared up

local Store = {}
Store.__index = Store

-- What store.open returns: the public methods, at the end of this file. Each
-- opener has its own, so closing one twice can't close the store for another.
local Handle = {}
Handle.__index = Handle

local open_stores = {}
-- Files for which a store had to give up rows: the next one notes it there.
local rows_lost = {}

function Store:clock()
    local ok, ts, offset = pcall(self.now)
    if ok and type(ts) == "number" and math.abs(ts) < MAX_ID then
        return ts, type(offset) == "number" and offset or nil
    end
    return system_now()
end

function Store:take_id(table_name)
    local id = self.next_id[table_name]
    self.next_id[table_name] = id + 1
    return id
end

-- One row per kind of trouble until it could be written.
function Store:problem(code)
    if self.problems[code] then return end
    local ts, offset = self:clock()
    self.problems[code] = { table_name = "coverage", id = self:take_id("coverage"), insert = true,
        cols = { ts = ts, utc_offset_min = offset, kind = "recorder_error", value = code } }
end

function Store:disconnect()
    if self.conn then pcall(self.conn.close, self.conn) end
    self.conn = nil
end

-- Sets how the file is written. Not before the version is known: a file we
-- refuse must stay as it was. With `as_it_is`, a log that can't be written now
-- is no error: rows wait then.
function Store:set_journal(conn, as_it_is)
    local ok, mode = pcall(ask, conn, "PRAGMA journal_mode = " .. (self.wal and "WAL" or "TRUNCATE"))
    if not ok then
        -- Someone else is using the file, or it can't be written now: it stays
        -- as it is until the next open.
        local code = code_of(mode)
        if code ~= "busy" and code ~= "readonly" then error(mode, 0) end
        mode = ask(conn, "PRAGMA journal_mode")
    elseif self.wal and mode ~= "wal" then
        self:give_up_wal()
        return self:set_journal(conn, as_it_is)
    end
    self.in_wal = mode == "wal"
    run(conn, "PRAGMA synchronous = " .. (self.wal and self.in_wal and "NORMAL" or "FULL"))
    if self.in_wal then
        run(conn, "PRAGMA wal_autocheckpoint = " .. CHECKPOINT_PAGES)
        -- "wal" is only the file's mark. Whether it works shows here.
        local works, err = pcall(function()
            run(conn, "BEGIN IMMEDIATE")
            run(conn, "ROLLBACK")
        end)
        if not works and NO_WAL[code_of(err)] and not as_it_is then error(err, 0) end
    end
end

-- Trying costs time and the disk, so the answer is kept until an update. But the
-- first failure may be a passing one: then the next open tries once more.
function Store:give_up_wal()
    if not self.wal then return end
    self.wal = false
    self.refusal = self.has_failed and "no_wal" or "wal_failed"
    self.meta[self.refusal] = self.plugin_version or ""
end

-- Takes the log away from a file that is marked for one but can't have it here.
-- In exclusive mode, set before anything is read, SQLite needs no shared memory.
function Store:leave_wal(look)
    local conn = open_conn(self.sqlite, self.path, "rw")
    local ok, err = pcall(function()
        run(conn, "PRAGMA locking_mode = EXCLUSIVE")
        if look then look(conn) end
        run(conn, "PRAGMA journal_mode = TRUNCATE")
    end)
    pcall(conn.close, conn)
    if not ok then error(err, 0) end
    -- Made while the file was read-only, it is read-only as well, and would
    -- stand in the way of the next try. Nobody uses it now.
    local shm = self.path .. "-shm"
    if lfs.attributes(shm, "mode") == "file" then os.remove(shm) end
end

local function is_marked_wal(path)
    local file = io.open(path, "rb")
    local head = file and file:read(20)
    if file then file:close() end
    return head ~= nil and #head == 20 and head:byte(19) == 2
end

-- After `err`: tries again without a log if that was the reason, or raises.
function Store:attach_without_wal(try, look, err)
    local code = code_of(err)
    if not NO_WAL[code] or not is_marked_wal(self.path) then error(err, 0) end
    -- Then nothing was refused: SQLite just can't make its files here, which it
    -- says in several ways.
    if not is_folder_writable(self.path) then fail("readonly") end
    if code == "readonly" and not are_files_writable(self.path) then return try(true) end
    local left, left_err = pcall(self.leave_wal, self, look)
    if not left then
        local left_code = code_of(left_err)
        -- What `look` found, a lock and damage are answers of their own.
        if type(left_err) == "table" or left_code == "busy" or DAMAGED[left_code] then error(left_err, 0) end
        -- The newest rows are in the log. Without it the file would look fine,
        -- and be wrong.
        if has_log(self.path) and (code == "readonly" or not can_open(self.path .. "-wal", "rb")) then
            fail("log_unusable")
        end
        error(err, 0)
    end
    self:give_up_wal()
    return try()
end

-- Opens the file. `look` gets the connection before anything is changed, and
-- raises if this is not a file for us. It may be called more than once.
function Store:attach(mode, look)
    local function try(as_it_is)
        local conn = open_conn(self.sqlite, self.path, mode)
        local ok, err = pcall(function()
            if look then look(conn) end
            self:set_journal(conn, as_it_is)
        end)
        if not ok then
            pcall(conn.close, conn)
            error(err, 0)
        end
        return conn
    end
    local ok, conn = pcall(try)
    if not ok then
        conn = self:attach_without_wal(try, look, conn)
    end
    self.conn = conn
    self.file, self.log = file_id(self.path), self.in_wal and file_id(self.path .. "-wal") or nil
    return conn
end

-- The connection to the file that was loaded, opened again after a failure.
function Store:connect()
    return self.conn or self:attach("rw", function(conn)
        if ask(conn, "SELECT value FROM meta WHERE key = 'install_id'") ~= self.install_id then
            fail("other_file")
        end
    end)
end

-- Moves the log into the main file and waits for the disk.
function Store:checkpoint()
    if not self.in_wal then return end -- there every COMMIT has waited
    local conn = self:connect()
    local ok, busy = pcall(ask, conn, "PRAGMA wal_checkpoint(TRUNCATE)")
    if not ok and code_of(busy) ~= "busy" then error(busy, 0) end
    return ok and busy == 0
end

-- The same as far as it goes. While someone reads, the rest stays in the log,
-- and SQLite may not have waited for that.
function Store:make_durable()
    if self:checkpoint() ~= false then return end
    local file = io.open(self.path .. "-wal", "rb")
    local ok = file and ffi_util.fsyncOpenedFile(file)
    if file then file:close() end
    if not ok then fail("ioerr") end
end

-- SQLite goes on writing to a file that was moved, deleted or replaced, and
-- reports nothing. Then what it wrote goes into that file, wherever it is, and
-- its log must not stay beside the next one. Raises "busy" if someone reads.
function Store:let_go_if_moved()
    if not self.file then return end
    local is_moved = file_id(self.path) ~= self.file
    local log = self.path .. "-wal"
    if not is_moved and not (self.conn and self.log and file_id(log) ~= self.log) then return end
    if self.conn then
        local ok, done = pcall(self.checkpoint, self)
        if ok and done == false then fail("busy") end
    end
    self:disconnect()
    if is_moved and self.log and file_id(log) == self.log and has_log(self.path) then
        move_aside(self.path, (self:clock()), true)
    end
    self.file, self.log = nil, nil
end

-- SQLite deletes a log without a main file. It may hold rows, so it is kept.
function Store:keep_lone_log()
    if is_gone(self.path) and has_log(self.path) then
        move_aside(self.path, (self:clock()), true)
        self:problem("corrupt_file")
    end
end

-- Opening ---------------------------------------------------------------------

function Store:create(conn)
    local install_id = md5(random_bytes(16))
    local ts = self:clock()
    transaction(conn, "IMMEDIATE", function()
        for _, sql in ipairs(schema.statements) do run(conn, sql) end
        put_meta(conn, "schema_version", schema.version)
        put_meta(conn, "install_id", install_id)
        put_meta(conn, "created_ts", ts)
        put_meta(conn, "plugin_version", self.plugin_version)
        put_meta(conn, "feature_version", self.feature_version)
    end)
    self.install_id = install_id
end

local function migrate(conn, version)
    transaction(conn, "IMMEDIATE", function()
        for n = version, schema.version - 1 do
            for _, sql in ipairs(schema.migrations[n] or fail("no_migration")) do run(conn, sql) end
        end
        -- Harmless for what exists; adds new tables and indexes.
        for _, sql in ipairs(schema.statements) do run(conn, sql) end
        put_meta(conn, "schema_version", schema.version)
    end)
end

-- Reads what kind of file this is: its meta table, or nil for an empty one.
local function identify(conn)
    local tables, count = {}, 0
    run(conn, "SELECT name FROM sqlite_master WHERE type = 'table'", nil, 0, function(row)
        tables[row[1]] = true
        count = count + 1
    end)
    if count == 0 then return nil end
    if not tables.meta then fail("not_a_history") end
    local meta = {}
    run(conn, "SELECT key, value FROM meta", nil, 0,
        function(row) meta[row[1]] = from_sql(row[2]) end)
    local version = meta.schema_version
    if type(version) ~= "number" or type(meta.install_id) ~= "string" then fail("not_a_history") end
    if version > schema.version then fail("newer_version") end
    return meta
end

-- Opens the file, creates or migrates it, and reads all lookups.
function Store:load()
    self:keep_lone_log()
    if has_log(self.path) then
        -- Left by a crash. If the file isn't for us, its log isn't either.
        local ok, err = pcall(function()
            local conn = open_to_look(self.sqlite, self.path)
            local known, why = pcall(identify, conn)
            pcall(conn.close, conn)
            if not known then error(why, 0) end
        end)
        if not ok and type(err) == "table" then error(err, 0) end
    end

    local meta
    local conn = self:attach("rwc", function(conn)
        meta = identify(conn)
        if not meta or not self.wal then return end
        local version = self.plugin_version or ""
        self.has_failed = meta.wal_failed == version
        if meta.no_wal == version then self.wal, self.refusal = false, "no_wal" end
    end)
    if self.has_failed and self.wal and self.in_wal then self.meta.wal_failed = "" end
    if not meta then
        self:create(conn)
    else
        if meta.schema_version < schema.version then
            migrate(conn, meta.schema_version)
            -- Files of version 1 were written without secure_delete: old copies of rows
            -- may lie about in them, and would outlive the book they are about.
            if meta.schema_version < 2 then pcall(run, conn, "VACUUM") end
        end
        self.install_id = meta.install_id
        for _, key in ipairs({ "plugin_version", "feature_version" }) do
            if self[key] ~= nil and self[key] ~= meta[key] then self.meta[key] = self[key] end
        end
    end

    run(conn, "SELECT name, seq FROM sqlite_sequence", nil, 0, function(row)
        if self.next_id[row[1]] then self.next_id[row[1]] = tonumber(row[2]) + 1 end
    end)
    -- An open page's id is in its events before the page itself is written.
    for _, name in ipairs({ "reader_event", "prediction" }) do
        run(conn, "SELECT max(page_view_id) FROM " .. name, nil, 0, function(row)
            local id = tonumber(row[1])
            if is_id(id) then self.next_id.page_view = math.max(self.next_id.page_view, id + 1) end
        end)
    end
    run(conn, "SELECT md5, id FROM book", nil, 0,
        function(row) self.books[row[1]] = tonumber(row[2]) end)
    run(conn, "SELECT hash, id FROM layout", nil, 0,
        function(row) self.layouts[row[1]] = tonumber(row[2]) end)
    for _, name in ipairs({ "toc_snapshot", "book_event" }) do
        local group = name == "book_event" and "book_id, kind" or "book_id"
        local value = name == "book_event" and "kind, value" or "toc_hash"
        run(conn, "SELECT id, book_id, " .. value .. " FROM " .. name .. " WHERE id IN "
            .. "(SELECT max(id) FROM " .. name .. " GROUP BY " .. group .. ")", nil, 0, function(row)
            local cols = { book_id = from_sql(row[2]) }
            if name == "book_event" then
                cols.kind, cols.value = row[3], from_sql(row[4])
            else
                cols.toc_hash = row[3]
            end
            self:remember({ table_name = name, id = tonumber(row[1]), cols = cols })
        end)
    end
end

-- True for no file, and for one without any table: with a write-ahead log, a
-- creation that failed leaves a page behind.
function Store:has_nothing()
    if is_gone(self.path) then return true end
    local tables
    local ok, conn = pcall(open_to_look, self.sqlite, self.path)
    if not ok then return false end
    pcall(function() tables = ask(conn, "SELECT count(*) FROM sqlite_master") end)
    pcall(conn.close, conn)
    return tables == 0
end

-- True when SQLite itself says that the file is broken. Raises if it can't tell.
-- The check reads the whole file, so its answer is kept until the file changes.
function Store:is_damaged()
    local mark = fingerprint(self.path)
    if mark and self.checked and self.checked.mark == mark then return self.checked.damaged end
    local conn, verdict
    local ok, err = pcall(function()
        conn = open_to_look(self.sqlite, self.path)
        verdict = ask(conn, "PRAGMA integrity_check(1)")
    end)
    if conn then pcall(conn.close, conn) end
    if not ok and NO_WAL[code_of(err)] and is_marked_wal(self.path) then
        -- As in leave_wal: it can be read without shared memory.
        conn = nil
        ok, err = pcall(function()
            conn = open_conn(self.sqlite, self.path, "rw")
            run(conn, "PRAGMA locking_mode = EXCLUSIVE")
            verdict = ask(conn, "PRAGMA integrity_check(1)")
        end)
        if conn then pcall(conn.close, conn) end
    end
    if not ok and not DAMAGED[code_of(err)] then error(err, 0) end
    local damaged = not ok or verdict ~= "ok"
    self.checked = { mark = fingerprint(self.path), damaged = damaged }
    return damaged
end

function Store:reset_lookups()
    self.books, self.layouts, self.tocs, self.events = {}, {}, {}, {}
end

local function new_store(path, sqlite, opts)
    local s = setmetatable({
        path = path,
        key = real_name(path),
        sqlite = sqlite,
        now = opts.now or system_now,
        wal = opts.wal == true,
        max_rows = (opts.C or constants.defaults).BUFFER_MAX_ROWS or constants.defaults.BUFFER_MAX_ROWS,
        plugin_version = opts.plugin_version,
        feature_version = opts.feature_version,
        users = 1,
        next_id = {},
        kept = {},
        kept_by = { book = {}, layout = {} },
        live = { book = {}, layout = {} },
        queue = {},
        first = 1,
        last = 0,
        states = {},
        meta = {},
        problems = {},
    }, Store)
    for name in pairs(schema.tables) do
        if is_column[name].id then s.next_id[name] = 1 end
    end
    s:reset_lookups()
    return s
end

function store.open(path, sqlite, opts)
    local s
    local ok, err = pcall(function()
        if type(path) ~= "string" or path == "" then fail("bad_path") end
        s = open_stores[real_name(path)]
        if s then
            s.users = s.users + 1
        else
            s = new_store(path, sqlite, opts or {})
            local loaded, load_err = pcall(s.load, s)
            if not loaded and DAMAGED[code_of(load_err)] then
                s:disconnect()
                if s:is_damaged() then
                    move_aside(path, (s:clock()))
                    s = new_store(path, sqlite, opts or {})
                    s:load()
                    s:problem("corrupt_file")
                    loaded = true
                end
            end
            if not loaded then error(load_err, 0) end
            open_stores[s.key] = s
            if rows_lost[s.key] then s:problem("rows_dropped") end
            rows_lost[s.key] = nil
        end
    end)
    if not ok then
        if s then s:disconnect() end
        return nil, code_of(err)
    end
    pcall(s.save, s) -- versions and notes; if it fails they wait, like any row
    return setmetatable({ shared = s, is_open = true }, Handle)
end

-- Buffering -------------------------------------------------------------------

-- Keeps the latest toc and events of a book at hand.
function Store:remember(op)
    local book_id = op.cols.book_id
    if book_id == nil then return end
    if op.table_name == "toc_snapshot" then
        self.tocs[book_id] = { id = op.id, hash = op.cols.toc_hash }
    elseif op.table_name == "book_event" and op.cols.kind then
        self.events[book_id] = self.events[book_id] or {}
        self.events[book_id][op.cols.kind] = { id = op.id, value = op.cols.value }
    end
end

-- The opposite, for a row that will never be written: it may come again.
function Store:forget(op)
    local cols = op.cols
    if not op.insert or cols.book_id == nil then return end
    local toc, events = self.tocs[cols.book_id], self.events[cols.book_id]
    if op.table_name == "toc_snapshot" and toc and toc.id == op.id then
        self.tocs[cols.book_id] = nil
    elseif op.table_name == "book_event" and events and cols.kind and events[cols.kind]
        and events[cols.kind].id == op.id then
        events[cols.kind] = nil
    end
end

local function merge(into, cols)
    for column, value in pairs(cols) do into[column] = value end
end

function Store:push(table_name, id, cols, insert)
    local op = { table_name = table_name, id = id, cols = cols, insert = insert }
    if KEPT[table_name] then
        local live = self.live[table_name]
        live[id] = live[id] or {}
        merge(live[id], cols)
        local waiting = self.kept_by[table_name][id]
        if waiting then
            merge(waiting.cols, cols)
        else
            self.kept[#self.kept + 1] = op
            self.kept_by[table_name][id] = op
        end
        return
    end
    self.last = self.last + 1
    self.queue[self.last] = op
    if insert then self:remember(op) end
    if self.last - self.first + 1 > self.max_rows then
        local oldest = self.queue[self.first]
        self.queue[self.first] = nil
        self.first = self.first + 1
        self:forget(oldest)
        self:problem("rows_dropped")
    end
end

local function clean_row(table_name, row)
    if type(row) ~= "table" then fail("bad_row") end
    local cols = {}
    for column, value in pairs(row) do
        if not is_column[table_name][column] then fail("unknown_column") end
        cols[column] = clean(table_name, column, value)
    end
    return cols
end

function Store:check_table(table_name)
    if table_name == nil or not self.next_id[table_name] then fail("unknown_table") end
end

local function add(self, table_name, row)
    self:check_table(table_name)
    local cols = clean_row(table_name, row)
    local id = cols.id
    cols.id = nil
    if id == nil and row.id ~= nil or id ~= nil and not is_id(id) then fail("bad_id") end

    local lookup, key
    if KEPT[table_name] then
        lookup = table_name == "book" and self.books or self.layouts
        key = table_name == "book" and cols.md5 or cols.hash
        if type(key) ~= "string" or key == "" then fail("bad_value") end
        if lookup[key] then fail("exists") end
        for _, taken in pairs(lookup) do
            if taken == id then fail("bad_id") end
        end
    end
    if id then
        self.next_id[table_name] = math.max(self.next_id[table_name], id + 1)
    else
        id = self:take_id(table_name)
    end
    if lookup then lookup[key] = id end
    self:push(table_name, id, cols, true)
    return id
end

local function update(self, table_name, id, fields)
    self:check_table(table_name)
    if not is_id(id) or id >= self.next_id[table_name] then fail("bad_id") end
    local cols = clean_row(table_name, fields)
    for column in pairs(fields) do
        if column == "id" or (IDENTITY[table_name] or {})[column] then fail("fixed_column") end
        if cols[column] == nil then cols[column] = NULL end -- was NaN or infinity
    end
    if next(cols) == nil then return true end
    if table_name == "book_event" and cols.value ~= nil then
        for _, kinds in pairs(self.events) do
            for _, event in pairs(kinds) do
                if event.id == id then event.value = cols.value ~= NULL and cols.value or nil end
            end
        end
    end
    self:push(table_name, id, cols, false)
    return true
end

-- Only looks: the id of a book that was read here, or nil.
local function find_book(self, checksum) return self.books[checksum] end

local function book(self, checksum, props)
    if type(checksum) ~= "string" or checksum == "" then fail("bad_value") end
    if props ~= nil and type(props) ~= "table" then fail("bad_row") end
    local id = self.books[checksum]
    local cols = { md5 = checksum }
    for column, value in pairs(props or {}) do
        if column == "id" or not is_column.book[column] then fail("unknown_column") end
        if column ~= "md5" and not (id and column:find("^first_seen_")) then
            if value == false then
                cols[column] = NULL
            else
                cols[column] = clean("book", column, value)
            end
        end
    end
    local insert = id == nil
    if insert then
        id = self:take_id("book")
        self.books[checksum] = id
    end
    self:push("book", id, cols, insert)
    return id
end

local function layout(self, props)
    local cols = clean_row("layout", props)
    if cols.id ~= nil then fail("unknown_column") end
    local parts = {}
    for i = 3, #schema.tables.layout do -- after id and hash
        local value = cols[schema.tables.layout[i]]
        parts[i - 2] = type(value) == "number" and string.format("%.14g", value) or value or ""
    end
    cols.hash = md5(table.concat(parts, "\31"))
    local id = self.layouts[cols.hash]
    if id then
        self.live.layout[id] = cols
    else
        id = self:take_id("layout")
        self.layouts[cols.hash] = id
        self:push("layout", id, cols, true)
    end
    return id
end

local function toc(self, book_id, props)
    if type(props) ~= "table" then fail("bad_row") end
    if not is_id(book_id) or type(props.toc_hash) ~= "string" then fail("bad_value") end
    local latest = self.tocs[book_id]
    if latest and latest.hash == props.toc_hash then return latest.id end
    local row = { book_id = book_id }
    for column, value in pairs(props) do
        if column == "id" then fail("unknown_column") end
        if column ~= "book_id" then row[column] = value end
    end
    return add(self, "toc_snapshot", row)
end

-- The hash of its latest chapter list.
local function toc_hash(self, book_id)
    local latest = self.tocs[book_id]
    return latest and latest.hash
end

-- The row of a state.
function Store:state_row(key, state)
    if type(key) ~= "string" or key == "" or type(state) ~= "table" then fail("bad_value") end
    local function scalar(value)
        if type(value) == "string" or type(value) == "number" then
            return clean("model_state", "key", value)
        end
    end
    return { key, scalar(state.model_version), scalar(state.weights_version),
        clean("model_state", "json", state), (self:clock()) }
end

local function set_state(self, key, state)
    self.states[key or ""] = self:state_row(key, state)
    return true
end

-- Writing ---------------------------------------------------------------------

function Store:nothing_waits()
    return self.last < self.first and #self.kept == 0 and next(self.states) == nil
        and next(self.meta) == nil and next(self.problems) == nil
end

-- True when the file holds this very book or layout under its id.
local function has_same_key(conn, op)
    local column, found = op.table_name == "book" and "md5" or "hash", false
    run(conn, "SELECT " .. column .. " FROM " .. op.table_name .. " WHERE id = ?", { op.id }, 1,
        function(row) found = row[1] == op.cols[column] end)
    return found
end

local function has_id(conn, op)
    local found = false
    run(conn, "SELECT 1 FROM " .. op.table_name .. " WHERE id = ?", { op.id }, 1, function() found = true end)
    return found
end

function Store:write_op(statement, op)
    local columns, values, n = schema.tables[op.table_name], {}, 0
    local sql
    if op.insert then
        for i, column in ipairs(columns) do values[i] = op.cols[column] end
        n = #columns
        values[1] = op.id -- "id" is the first column of every table that has one
        sql = "INSERT INTO " .. op.table_name .. " (" .. column_list[op.table_name] .. ") VALUES (?"
            .. string.rep(", ?", n - 1) .. ")"
    else
        local sets = {}
        for _, column in ipairs(columns) do
            if op.cols[column] ~= nil then
                n = n + 1
                values[n] = op.cols[column]
                sets[n] = column .. " = ?"
            end
        end
        n = n + 1
        values[n] = op.id
        sql = "UPDATE " .. op.table_name .. " SET " .. table.concat(sets, ", ") .. " WHERE id = ?"
    end
    local stmt = statement(sql)
    stmt:reset()
    for i = 1, n do stmt:bind1(i, to_sql(values[i])) end
    stmt:step()
end

-- One attempt to write everything that waits, in one transaction. Raises.
function Store:write(durable)
    self:let_go_if_moved()
    if not self:nothing_waits() then self:write_batch(self:connect()) end
    if durable then self:make_durable() end
end

function Store:write_batch(conn)
    local statements, refused = {}, {}
    local function statement(sql)
        statements[sql] = statements[sql] or conn:prepare(sql)
        return statements[sql]
    end
    -- A row SQLite refuses must not block the others. Anything else that goes
    -- wrong is not the row's fault, and ends the attempt.
    local function write_op(op)
        local ok, err = pcall(self.write_op, self, statement, op)
        if ok then return end
        if not ROW_REFUSED[code_of(err)] then error(err, 0) end
        if op.insert and KEPT[op.table_name] then
            -- Never dropped: its page views would end up under another book.
            if not has_same_key(conn, op) then fail("out_of_step") end
            -- It is there after all, but may have changed since.
            return self:write_op(statement, { table_name = op.table_name, id = op.id, cols = op.cols })
        end
        if op.insert and op.tried and has_id(conn, op) then return end
        refused[#refused + 1] = op
        if op.cols.kind ~= "recorder_error" then self:problem("row_refused") end
    end

    local at_commit = false
    local ok, err = pcall(transaction, conn, "IMMEDIATE", function()
        local done, done_err = pcall(function()
            for _, op in ipairs(self.kept) do write_op(op) end
            for i = self.first, self.last do write_op(self.queue[i]) end
            for _, state in pairs(self.states) do put_state(conn, state) end
            for key, value in pairs(self.meta) do put_meta(conn, key, value) end
            for _, op in pairs(self.problems) do write_op(op) end
        end)
        for _, stmt in pairs(statements) do stmt:close() end
        if not done then error(done_err, 0) end
        at_commit = true
    end)
    if not ok then
        if at_commit and code_of(err) ~= "busy" then
            for i = self.first, self.last do self.queue[i].tried = true end
            for _, op in pairs(self.problems) do op.tried = true end
        end
        error(err, 0)
    end

    self.kept, self.kept_by = {}, { book = {}, layout = {} }
    self.queue, self.first, self.last = {}, 1, 0
    self.states, self.meta, self.problems = {}, {}, {}
    for _, op in ipairs(refused) do self:forget(op) end
end

-- The file broke, or went away, while it was in use. Starts a new one that
-- goes on with the ids already handed out, so that waiting rows fit into it.
-- Waiting updates of rows in the old file have nothing to change in the new one.
-- True when there is a new file.
function Store:start_over()
    self:let_go_if_moved()
    self:disconnect()
    if not self:has_nothing() then
        if not self:is_damaged() then return false end
        self:rescue_live_rows()
        move_aside(self.path, (self:clock()))
        self:problem("corrupt_file")
    end
    self:keep_lone_log()
    local ok, err = pcall(self.create, self, self:attach("rwc"))
    if not ok then
        self:disconnect()
        error(err, 0)
    end
    if self.refusal then self.meta[self.refusal] = self.plugin_version or "" end

    -- The new file is empty: books and layouts in use have to be added again.
    self:reset_lookups()
    self.kept, self.kept_by = {}, { book = {}, layout = {} }
    for table_name, rows in pairs(self.live) do
        for id, cols in pairs(rows) do
            local key = cols.md5 or cols.hash
            if key then
                self[table_name == "book" and "books" or "layouts"][key] = id
                self:push(table_name, id, cols, true)
            end
        end
    end
    for i = self.first, self.last do
        if self.queue[i].insert then self:remember(self.queue[i]) end
    end
    return true
end

-- Completes the books in use from the damaged file, as far as it can be read.
function Store:rescue_live_rows()
    local ok, conn = pcall(open_to_look, self.sqlite, self.path)
    if not ok then return end
    for id, cols in pairs(self.live.book) do
        pcall(run, conn, "SELECT " .. column_list.book .. " FROM book WHERE id = ?", { id }, 1, function(row)
            for i, column in ipairs(schema.tables.book) do
                if column ~= "id" and cols[column] == nil then cols[column] = from_sql(row[i]) end
            end
        end)
    end
    pcall(conn.close, conn)
end

-- Raises if the rows are still waiting afterwards. With `durable`, also if they
-- are written but may not survive an empty battery.
function Store:save(durable)
    if self.suspect then
        self:start_over()
        self.suspect = nil
    end
    local has_rest = durable and self.in_wal and (self.conn ~= nil or has_log(self.path))
    if self:nothing_waits() and not has_rest then return end
    local ok, err = pcall(self.write, self, durable)
    if not ok and code_of(err) == "readonly" then
        -- Perhaps only this connection is: from when the folder was read-only,
        -- or to a file that was moved away. A new one knows.
        self:disconnect()
        ok, err = pcall(self.write, self, durable)
    end
    if ok then return end
    local code = code_of(err)
    if code ~= "busy" then self:disconnect() end -- a fresh connection next time
    if DAMAGED[code] then self.suspect = true end
    if self.suspect or (code ~= "busy" and self:has_nothing()) then
        local is_new = self:start_over()
        self.suspect = nil
        if is_new then return self:write(durable) end
    end
    error(err, 0)
end

local function flush(self, durable)
    self:save(durable == true)
    return true
end

-- Deleting --------------------------------------------------------------------

-- Runs fn(conn) in one transaction, after everything that waits was written: a row
-- of the book could be among it. If this fails, nothing has changed.
function Store:erase(fn)
    self:save()
    self:let_go_if_moved()
    local ok, err = pcall(function()
        local conn = self:connect()
        transaction(conn, "IMMEDIATE", function() fn(conn) end)
    end)
    if ok then return end
    local code = code_of(err)
    if code ~= "busy" then self:disconnect() end
    if DAMAGED[code] then self.suspect = true end
    error(err, 0)
end

-- The log still has the old pages. If it can't be emptied now, because another
-- program reads, the next durable flush does it. True if it is empty.
function Store:erase_log()
    if not pcall(self.make_durable, self) then self:disconnect() end
    return not has_log(self.path)
end

-- The files that were set aside as damaged. True if none is left.
function Store:erase_damaged()
    local dir, name = self.path:match("^(.*/)([^/]*)$")
    if not dir then dir, name = "./", self.path end
    local start, found = name .. ".corrupt-", {}
    for file in lfs.dir(dir) do
        if file:sub(1, #start) == start then found[#found + 1] = file end
    end
    local all = true
    for _, file in ipairs(found) do
        if not os.remove(dir .. file) then all = false end
    end
    return all
end

-- states: [key] = a table to save, or false to delete that state, together with
-- the book. They are made from the history, so they may know about it.
local function delete_book(self, book_id, states)
    if not is_id(book_id) then fail("bad_id") end
    local put, gone = {}, {}
    for key, state in pairs(states or {}) do
        if state then put[#put + 1] = self:state_row(key, state) else gone[#gone + 1] = key end
    end
    self:erase(function(conn)
        for _, name in ipairs(OF_BOOK) do
            run(conn, "DELETE FROM " .. name .. " WHERE book_id = ?", { book_id }, 1)
        end
        run(conn, "DELETE FROM book WHERE id = ?", { book_id }, 1)
        for _, key in ipairs(gone) do run(conn, "DELETE FROM model_state WHERE key = ?", { key }, 1) end
        for _, state in ipairs(put) do put_state(conn, state) end
    end)
    for checksum, id in pairs(self.books) do
        if id == book_id then self.books[checksum] = nil end
    end
    self.tocs[book_id], self.events[book_id], self.live.book[book_id] = nil, nil, nil
    if not self:erase_log() then return true, "files_left" end
    return true
end

-- Everything but `meta`: the file stays the same one, and goes on with its ids.
-- true, "files_left": the history is empty, but old bytes are still on the disk.
local function delete_all(self)
    self:erase(function(conn)
        for name in pairs(schema.tables) do
            if name ~= "meta" then run(conn, "DELETE FROM " .. name) end
        end
    end)
    self:reset_lookups()
    self.live = { book = {}, layout = {} }
    -- Gives the space back. There is nothing left to copy, so it is quick.
    pcall(function() run(self:connect(), "VACUUM") end)
    local is_empty = self:erase_log()
    local ok, no_damaged = pcall(self.erase_damaged, self)
    if not (is_empty and ok and no_damaged) then return true, "files_left" end
    return true
end

-- Reading ---------------------------------------------------------------------

-- Reading never moves a damaged file: it leaves that to the next flush.
function Store:read(fn)
    local ok, err = pcall(function() fn(self:connect()) end)
    if ok then return end
    local code = code_of(err)
    if code ~= "busy" then self:disconnect() end
    if DAMAGED[code] then self.suspect = true end
    error(err, 0)
end

local function last_book_event(self, book_id, kind)
    local events = self.events[book_id]
    local event = events and events[kind]
    return event and event.value
end

-- is_saved_only: what is in the file now. Else what waits is written there first.
local function rows(self, table_name, after_id, limit, is_saved_only)
    self:check_table(table_name)
    if not is_saved_only then pcall(self.save, self) end
    local list = {}
    self:read(function(conn)
        run(conn, "SELECT " .. column_list[table_name] .. " FROM " .. table_name
            .. " WHERE id > ? ORDER BY id LIMIT ?", { after_id or 0, limit or -1 }, 2,
            function(raw) list[#list + 1] = from_row(table_name, raw) end)
    end)
    return list
end

-- The newest ones, in the same order. Only what is in the file.
local function last_rows(self, table_name, count)
    self:check_table(table_name)
    local list = {}
    self:read(function(conn)
        run(conn, "SELECT " .. column_list[table_name] .. " FROM " .. table_name .. " ORDER BY id DESC LIMIT ?", { count }, 1,
            function(raw) table.insert(list, 1, from_row(table_name, raw)) end)
    end)
    return list
end

-- Whether a line of KOReader's, { start_ts, duration_s, page, pages }, is about a page that
-- was open here. Views don't overlap, so the last one that began in time tells. slack: so
-- many seconds the times may be off. open: { start_ts, page, page_count } of a view that
-- isn't in the file yet.
local function was_open(self, book_id, event, slack, open)
    local from_ts, to_ts = event.start_ts, event.start_ts + event.duration_s
    local view = open and to_ts + slack >= open.start_ts and open or nil
    local ends, is_asleep = view and math.huge, false
    self:read(function(conn)
        if not view then
            run(conn, "SELECT start_ts, start_ts + coalesce(total_s, 0), page, page_count FROM page_view "
                .. "WHERE book_id = ? AND start_ts <= ? ORDER BY start_ts DESC LIMIT 1", { book_id, to_ts + slack }, 2,
                function(raw)
                    view = { start_ts = from_sql(raw[1]), page = from_sql(raw[3]), page_count = from_sql(raw[4]) }
                    ends = from_sql(raw[2])
                end)
        end
        if not ends or ends < from_ts - slack then return end
        -- A page stays open while the device sleeps, and is read on elsewhere meanwhile. But
        -- KOReader counts from the moment the device wakes, we from the one it is unlocked,
        -- and its times are cut at a maximum. So the very same page is ours all the same:
        -- on another screen the book has another number of pages.
        if event.page and event.page == view.page and event.pages == view.page_count then return end
        run(conn, "SELECT kind, ts FROM reader_event WHERE book_id = ? AND ts BETWEEN ? AND ? "
            .. "AND kind IN ('sleep', 'wake') ORDER BY ts DESC, id DESC LIMIT 1",
            { book_id, view.start_ts, from_ts + slack }, 3,
            function(raw) is_asleep = raw[1] == "sleep" and from_sql(raw[2]) <= from_ts end)
    end)
    return ends ~= nil and ends >= from_ts - slack and not is_asleep
end

-- When the first page was read, nil without one, and the times in which nothing was
-- recorded because it was switched off: { { from, to } }, the last one may be open.
local function recorded_since(self)
    local first_ts, off = nil, {}
    self:read(function(conn)
        first_ts = ask(conn, "SELECT min(start_ts) FROM page_view")
        run(conn, "SELECT kind, ts FROM coverage WHERE kind IN ('plugin_off', 'plugin_on') ORDER BY ts, id", nil, 0,
            function(raw)
                local last, ts = off[#off], from_sql(raw[2])
                local is_off = last and not last[2]
                if raw[1] == "plugin_off" and not is_off then off[#off + 1] = { ts } end
                if raw[1] == "plugin_on" and is_off then last[2] = ts end
            end)
    end)
    return first_ts, off
end

-- Stands for a book that was deleted: only good within this history, and nobody can
-- tell from it which book that was.
local function mark_of(self, checksum) return md5(self.install_id .. checksum) end

local function get_state(self, key)
    if type(key) ~= "string" then fail("bad_value") end
    local text = self.states[key] and self.states[key][4]
    if not text then
        self:read(function(conn)
            run(conn, "SELECT json FROM model_state WHERE key = ?", { key }, 1,
                function(row) text = row[1] end)
        end)
    end
    local state = type(text) == "string" and jsonl.decode(text)
    return state or nil
end

-- Export ----------------------------------------------------------------------

local function day_of(ts, offset_min)
    if type(ts) ~= "number" then return nil end
    return math.floor((ts + 60 * (tonumber(offset_min) or 0)) / 86400) * 86400
end

-- Applies the share-safe rules to a decoded row, in place.
local function make_safe(table_name, row, salt)
    local offset = row.utc_offset_min
    if table_name == "book" then offset = row.first_seen_utc_offset_min end
    for column, value in pairs(row) do
        local rule = schema.share_safe[table_name .. "." .. column]
        if rule == "hash" then
            row[column] = md5(salt .. tostring(value))
        elseif rule == "day" then
            row[column] = day_of(value, offset)
        elseif rule == "round" then
            row[column] = type(value) == "number" and math.floor(value * 100 + 0.5) / 100 or nil
        elseif rule ~= "keep" then -- "drop", no rule, or one this code doesn't know
            row[column] = nil
        end
    end
end

local function write_export(self, file, safe)
    local lines, size, count = {}, 0, 0
    local function write_lines()
        lines[#lines + 1] = ""
        if not file:write(table.concat(lines, "\n")) then fail("write_failed") end
        lines, size = {}, 0
    end
    local function put(object)
        local line = jsonl.encode(object) or fail("bad_value")
        lines[#lines + 1] = line
        size = size + #line
        if size >= EXPORT_CHUNK then write_lines() end
    end

    local salt = safe and random_bytes(16)
    local ts, offset = self:clock()
    self:read(function(conn)
        -- One transaction, so that all tables are from the same moment, and the numbers
        -- in the header are those of the rows after it.
        transaction(conn, "DEFERRED", function()
            local found = {}
            for _, name in ipairs(schema.export_order) do
                run(conn, "SELECT count(*) FROM " .. name, nil, 0, function(raw) found[name] = tonumber(raw[1]) end)
            end
            put({
                type = "header", format = 1, schema = schema.version, share_safe = safe,
                install_id = safe and md5(salt .. self.install_id) or self.install_id,
                exported_ts = safe and day_of(ts, offset) or ts,
                plugin_version = self.plugin_version, rows = found,
            })
            for _, name in ipairs(schema.export_order) do
                run(conn, "SELECT " .. column_list[name] .. " FROM " .. name .. " ORDER BY id", nil, 0,
                    function(raw)
                        local row = from_row(name, raw)
                        if safe then make_safe(name, row, salt) end
                        row.type = name
                        put(row)
                        count = count + 1
                    end)
            end
        end)
    end)
    write_lines()
    -- close() doesn't report a disk that is full only now.
    if not file:flush() then fail("write_failed") end
    return count
end

-- Written beside the target and renamed at the end: a failed export must not
-- replace an earlier good one.
local function export_jsonl(self, path, opts)
    if type(path) ~= "string" or path == "" then fail("bad_path") end
    for _, side in ipairs(SIDE_FILES) do
        if real_name(path) == self.key .. side then fail("bad_path") end
    end
    self:save()
    if file_id(path) and file_id(path) == file_id(self.path) then fail("bad_path") end
    local old = io.open(path, "rb")
    local start = old and old:read(15)
    if old then old:close() end
    if start == "SQLite format 3" then fail("bad_path") end

    local part = path .. ".part"
    local file = io.open(part, "wb") or fail("write_failed")
    local ok, count = pcall(write_export, self, file, (opts and opts.share_safe) == true)
    if ok then pcall(ffi_util.fsyncOpenedFile, file) end -- some file systems refuse
    local closed = file:close()
    if ok and closed and os.rename(part, path) then return true, nil, count end
    os.remove(part)
    if not ok then error(count, 0) end
    fail("write_failed")
end

-- Closing ---------------------------------------------------------------------

-- If the last rows can't be written, the store stays in memory with them. The
-- next open of the same path, in this run of KOReader, goes on from there.
--
-- Closing again repeats the answer: true only if everything was written.
function Handle:close()
    if not self.is_open then
        if self.is_written then return true end
        return false, "closed"
    end
    self.is_open = false
    local shared = self.shared
    local ok, err = pcall(shared.save, shared, true)
    -- A checkpoint that failed is no loss: the next open finds the log.
    ok = ok or shared:nothing_waits()
    shared.users = shared.users - 1
    if shared.users == 0 then
        shared:disconnect()
        if ok or LOST_TOUCH[code_of(err)] then
            open_stores[shared.key] = nil
            rows_lost[shared.key] = not ok or nil
        end
    end
    self.is_written = ok
    if ok then return true end
    return false, code_of(err)
end

-- The other public methods: nothing they do can raise into the caller ---------

local function guard(failure, fn)
    local function finish(ok, ...)
        if ok then return ... end
        return failure, code_of((...))
    end
    return function(self, ...)
        if not self.is_open then return failure, "closed" end
        return finish(pcall(fn, self.shared, ...))
    end
end

local function new_id(self, table_name)
    self:check_table(table_name)
    return self:take_id(table_name)
end

Handle.book = guard(nil, book)
Handle.find_book = guard(nil, find_book)
Handle.layout = guard(nil, layout)
Handle.toc = guard(nil, toc)
Handle.toc_hash = guard(nil, toc_hash)
Handle.new_id = guard(nil, new_id)
Handle.add = guard(nil, add)
Handle.update = guard(false, update)
Handle.last_book_event = guard(nil, last_book_event)
Handle.rows = guard(nil, rows)
Handle.last_rows = guard(nil, last_rows)
Handle.was_open = guard(nil, was_open)
Handle.recorded_since = guard(nil, recorded_since)
Handle.mark_of = guard(nil, mark_of)
Handle.flush = guard(false, flush)
Handle.set_state = guard(false, set_state)
Handle.get_state = guard(nil, get_state)
Handle.delete_book = guard(false, delete_book)
Handle.delete_all = guard(false, delete_all)
Handle.export_jsonl = guard(false, export_jsonl)

return store
