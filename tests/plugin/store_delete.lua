-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Deleting a book, or everything: nothing of it is left, all else is as it was,
-- and a delete that fails changes nothing.
local DataStorage = require("datastorage")
local Event = require("ui/event")
local SQ3 = require("lua-ljsqlite3/init")
local lfs = require("libs/libkoreader-lfs")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()
local TS = 1767225600.25
local BOOK_TABLES = { "page_view", "reader_event", "prediction", "book_event", "toc_snapshot" }

local files = 0
local function new_path()
    files = files + 1
    return DIR .. "/delete" .. files .. ".sqlite3"
end

local function open_store(path, wal)
    local s, err = require("readingprofile_store").open(path, SQ3, { now = function() return TS, 330 end, wal = wal })
    assert_eq(err, nil)
    return s
end

local function sql(path, statement)
    local conn = SQ3.open(path, "rw")
    conn:set_busy_timeout(500)
    local result = conn:exec(statement)
    conn:close()
    return result and result[1]
end

local function count(path, from)
    return tonumber(sql(path, "SELECT count(*) FROM " .. from)[1])
end

local function read_all(path)
    local file = io.open(path, "rb")
    local text = file and file:read("*a") or ""
    if file then file:close() end
    return text
end

-- Whether these letters are anywhere in the files of the history.
local function is_in_files(path, text)
    for _, side in ipairs({ "", "-wal", "-journal" }) do
        if read_all(path .. side):find(text, 1, true) then return true end
    end
    return false
end

local function fill(s, checksum, title, views)
    local id = s:book(checksum, { title = title, authors = title .. " Author" })
    s:toc(id, { ts = TS, toc_hash = "h" .. checksum, items_json = { { title = title .. " Chapter" } } })
    s:add("book_event", { book_id = id, ts = TS, kind = "status", value = "reading" })
    for i = 1, views do
        if i % 100 == 0 then s:flush() end -- only so many rows may wait
        local view = s:add("page_view", { book_id = id, start_ts = TS, start_xp = title .. " Place" })
        s:add("reader_event", { book_id = id, page_view_id = view, ts = TS, kind = "dictionary" })
        s:add("prediction", { book_id = id, page_view_id = view, ts = TS, kind = "chapter_eta",
            shown_text = title .. " Text" })
    end
    return id
end

local function dump(s)
    local all = {}
    for name in pairs(require("readingprofile_schema").tables) do
        if name ~= "meta" and name ~= "model_state" then all[name] = assert(s:rows(name, 0, 1e6)) end
    end
    return all
end

local function without_book(all, id)
    local rest = {}
    for name, rows in pairs(all) do
        rest[name] = {}
        for _, row in ipairs(rows) do
            if row.book_id ~= id and not (name == "book" and row.id == id) then table.insert(rest[name], row) end
        end
    end
    return rest
end

local spec = {}

local both = {} -- without a log and with one

both["one of two books: no row, no letter of it is left"] = function(wal)
    local path = new_path()
    local s = open_store(path, wal)
    local first, second = fill(s, "aa", "Secretone", 300), fill(s, "bb", "Keptone", 200)
    s:set_state("speed", { note = "Secretone was fast" })
    s:set_state("other", { a = 1 })
    s:flush(true)
    local before = dump(s)
    assert_eq({ #before.page_view, #before.prediction, #before.book_event }, { 500, 500, 2 })
    assert_eq(is_in_files(path, "Secretone"), true)
    -- Also what still waits to be written.
    s:add("page_view", { book_id = first, start_ts = TS, start_xp = "Secretone waits" })
    s:book("aa", { series = "Secretone series" })
    assert_eq(s:last_book_event(first, "status"), "reading")

    assert_eq({ s:delete_book(first, { speed = false, kept = { b = 2 } }) }, { true })
    assert_eq(is_in_files(path, "Secretone"), false)
    assert_eq(is_in_files(path, "Keptone"), true)
    assert_eq(dump(s), without_book(before, first))
    for _, name in ipairs(BOOK_TABLES) do assert_eq(count(path, name .. " WHERE book_id = " .. first), 0, name) end
    assert_eq({ s:get_state("speed"), s:get_state("other"), s:get_state("kept") }, { nil, { a = 1 }, { b = 2 } })
    local out = path .. ".jsonl"
    assert_eq(s:export_jsonl(out), true)
    assert_eq(read_all(out):find("Secretone", 1, true), nil)

    -- It is a new book when it is opened again, and no id comes twice.
    assert_eq(s:last_book_event(first, "status"), nil)
    assert_eq(s:last_book_event(second, "status"), "reading")
    local again = fill(s, "aa", "Secretone", 1)
    assert_eq(again, 3)
    assert_eq(s:rows("page_view", 0, 1e6)[201].id > 501, true)
    assert_eq(s:close(), true)
    s = open_store(path, wal)
    assert_eq(#s:rows("book", 0, 10), 2)
    s:close()
    assert_eq(sql(path, "PRAGMA integrity_check")[1], "ok")
end

both["everything: only the file itself stays the same"] = function(wal)
    local path = new_path()
    local s = open_store(path, wal)
    local layout = { font_face = "Serif" }
    s:layout(layout)
    fill(s, "aa", "Secretone", 300)
    s:add("coverage", { ts = TS, kind = "app_start" })
    s:add("perf", { ts = TS, kind = "flush", value_ms = 1 })
    s:set_state("speed", { note = "Secretone was fast" })
    s:flush(true)
    local install = sql(path, "SELECT value FROM meta WHERE key = 'install_id'")[1]
    local size = #read_all(path)
    assert_eq({ s:delete_all() }, { true })
    for name in pairs(require("readingprofile_schema").tables) do
        if name ~= "meta" then assert_eq(count(path, name), 0, name) end
    end
    assert_eq(is_in_files(path, "Secretone"), false)
    assert_eq(sql(path, "SELECT value FROM meta WHERE key = 'install_id'")[1], install)
    assert_eq(#read_all(path) < size, true, "smaller")
    -- And it goes on.
    assert_eq(s:layout(layout), 2)
    fill(s, "aa", "Secretone", 1)
    assert_eq({ s:flush(true) }, { true })
    assert_eq(count(path, "layout"), 1)
    assert_eq(count(path, "book WHERE title = 'Secretone'"), 1)
    s:close()
    assert_eq(sql(path, "PRAGMA integrity_check")[1], "ok")
end

-- Every byte of every file in the folder.
both["everything, with damaged files beside it: no title in the whole folder"] = function(wal)
    files = files + 1
    local dir = DIR .. "/folder" .. files
    lfs.mkdir(dir)
    local path = dir .. "/history.sqlite3"
    local function with_title()
        local list = {}
        for name in lfs.dir(dir) do
            if read_all(dir .. "/" .. name):find("Secretone", 1, true) then list[#list + 1] = name end
        end
        table.sort(list)
        return list
    end
    for _ = 1, 2 do
        local s = open_store(path, wal)
        fill(s, "aa", "Secretone", 300)
        s:close()
        local file = io.open(path, "r+b")
        file:write(("broken "):rep(10))
        file:close()
    end
    local s = open_store(path, wal)
    fill(s, "aa", "Secretone", 300)
    s:set_state("speed", { note = "Secretone was fast" })
    s:flush() -- in the log, if there is one
    -- What the reader saved stays, and so does what belongs to others.
    assert_eq(s:export_jsonl(dir .. "/saved.jsonl"), true)
    local other = io.open(dir .. "/other.sqlite3.corrupt-1", "wb")
    other:write("Secretone")
    other:close()
    assert_eq(#with_title() >= 5, true, "two damaged ones, the history and these two")
    assert_eq({ s:delete_all() }, { true })
    assert_eq(with_title(), { "other.sqlite3.corrupt-1", "saved.jsonl" })
    for name in lfs.dir(dir) do assert_eq(name:find("history.sqlite3.corrupt", 1, true), nil, name) end
    s:close()
    assert_eq(with_title(), { "other.sqlite3.corrupt-1", "saved.jsonl" })
end

both["a delete that fails changes nothing"] = function(wal)
    local path = new_path()
    local s = open_store(path, wal)
    local first = fill(s, "aa", "One", 30)
    fill(s, "bb", "Two", 20)
    s:set_state("speed", { a = 1 })
    s:flush(true)
    local before = dump(s)
    local function is_unchanged(what)
        assert_eq(dump(s), before, what)
        assert_eq(s:get_state("speed"), { a = 1 }, what)
        assert_eq(s:book("aa"), first, what)
        assert_eq(s:last_book_event(first, "status"), "reading", what)
    end
    -- Half way: the last statement is refused.
    local conn = SQ3.open(path, "rw") -- exec would split it at the semicolon
    conn:prepare("CREATE TRIGGER no BEFORE DELETE ON book BEGIN SELECT RAISE(ABORT, 'no'); END"):step({})
    conn:close()
    assert_eq((s:delete_book(first, { speed = false })), false)
    is_unchanged("refused")
    assert_eq((s:delete_all()), false)
    is_unchanged("all refused")
    sql(path, "DROP TRIGGER no")
    -- Someone else is writing.
    local other = SQ3.open(path, "rw")
    other:exec("BEGIN IMMEDIATE")
    assert_eq({ s:delete_book(first) }, { false, "busy" })
    assert_eq({ s:delete_all() }, { false, "busy" })
    other:exec("ROLLBACK")
    other:close()
    is_unchanged("busy")
    assert_eq({ s:delete_book(0) }, { false, "bad_id" })
    assert_eq({ s:delete_book("1") }, { false, "bad_id" })
    assert_eq((s:delete_book(first, { speed = "nonsense" })), false)
    is_unchanged("nonsense")
    assert_eq({ s:delete_book(first) }, { true })
    assert_eq({ s:delete_book(first) }, { true }, "twice does no harm")
    s:close()
    assert_eq({ s:delete_book(first) }, { false, "closed" })
    assert_eq({ s:delete_all() }, { false, "closed" })
end

for name, test in pairs(both) do
    spec[name] = function()
        for _, wal in ipairs({ false, true }) do
            local ok, err = xpcall(function() test(wal) end, debug.traceback)
            if not ok then error((wal and "with a log: " or "without a log: ") .. tostring(err), 0) end
        end
    end
end

spec["files that can't be cleaned now: it is said, and done later"] = function()
    -- A damaged file that can't be removed: it is said.
    do
        local path = new_path()
        local s = open_store(path)
        fill(s, "aa", "Secretone", 3)
        lfs.mkdir(path .. ".corrupt-1")
        io.open(path .. ".corrupt-1/in the way", "w"):close()
        assert_eq({ s:delete_all() }, { true, "files_left" })
        assert_eq(count(path, "book"), 0)
        s:close()
    end
    -- Another program reads the log: it is said, and the next flush empties it.
    do
        local path = new_path()
        local s = open_store(path, true)
        local id = fill(s, "aa", "Secretone", 3)
        s:flush()
        local other = SQ3.open(path, "ro")
        other:exec("BEGIN")
        other:exec("SELECT count(*) FROM book")
        assert_eq({ s:delete_book(id) }, { true, "files_left" })
        other:exec("ROLLBACK")
        other:close()
        s:book("bb")
        assert_eq(s:flush(true), true)
        assert_eq(is_in_files(path, "Secretone"), false)
        s:close()
    end
end

spec["a file from before deleting was thorough: cleaned when it is brought up to date"] = function()
    local path = new_path()
    local s = open_store(path)
    fill(s, "bb", "Keptone", 30)
    s:close()
    -- As the old version would have left it.
    local conn = SQ3.open(path, "rw")
    conn:exec("PRAGMA secure_delete = OFF")
    conn:exec("CREATE TABLE junk (words TEXT)")
    conn:exec("INSERT INTO junk VALUES ('" .. ("Secretone "):rep(2000) .. "')")
    conn:exec("DROP TABLE junk")
    for _, column in ipairs({ "page_view DROP COLUMN chapter_pages_left", "page_view DROP COLUMN page_share", "prediction DROP COLUMN source",
        "prediction DROP COLUMN p_stop", "book DROP COLUMN imported",
        "page_view RENAME COLUMN ink_summary TO ink_grid" }) do
        conn:exec("ALTER TABLE " .. column)
    end
    conn:exec("UPDATE meta SET value = 1 WHERE key = 'schema_version'")
    conn:close()
    assert_eq(is_in_files(path, "Secretone"), true)
    s = open_store(path)
    assert_eq(is_in_files(path, "Secretone"), false)
    assert_eq(#s:rows("page_view", 0, 100), 30)
    s:close()
end

-- With a reader ----------------------------------------------------------------------

local made = {}
local function path_of(name)
    if not made[name] then
        made[name] = DIR .. "/delete_" .. name .. ".epub"
        books[name](made[name])
    end
    return made[name]
end

local function open(name)
    return reader.open_new(path_of(name))
end

local function read(n)
    for _ = 1, n do
        reader.wait(30)
        reader.swipe("west")
    end
end

local function profile()
    for _ = 1, 500 do
        local answer, why = reader.recorder.profile()
        if answer then return answer end
        assert_eq(why, "busy")
        reader.run_timers(0.2)
    end
    error("it is never ready")
end

local function state_of(key)
    local s = open_store(reader.db_path)
    local state = s:get_state(key)
    s:close()
    return state
end

local function views_of(id)
    return count(reader.db_path, "page_view WHERE book_id = " .. id)
end

spec["a closed book: the profile and the speed are those of the other one"] = function()
    -- The other book alone, for comparison.
    reader.start_plugin()
    reader.wait(3000)
    local start = { reader.boot, reader.wall }
    open("main")
    read(15)
    reader.close()
    local alone = profile()
    local wpm = alone.speeds[1].wpm
    reader.stop_plugin()

    reader.start_plugin()
    reader.boot, reader.wall = start[1] - 3000, start[2] - 3000
    open("many")
    read(25)
    reader.close()
    reader.boot, reader.wall = start[1], start[2]
    open("main")
    read(15)
    reader.close()
    profile()
    reader.recorder.keep({ noun = "owl", dozed = 1767225600, said = { ["best.big"] = { 9, 1 } },
        still = { day = 9, now = { best = 42, close = 3 }, before = { best = 40 }, shown = { best = 9 } }, opened = { day = 9, ["1"] = true, ["2"] = true }, told = { day = 9, id = "share:1",
        seen = { ["share:1"] = 9, ["half:11"] = 8, ["share:2"] = 7, begin = 6 } } })
    assert_eq({ reader.recorder.forget(1) }, { true })
    local answer = profile()
    assert_eq(answer.kept, { noun = "owl", said = { ["best.big"] = { 9, 1 } }, opened = { day = 9, ["2"] = true }, told = { seen = { ["half:11"] = 8, ["share:2"] = 7, begin = 6 } } })
    assert_eq({ answer.snap.books[1], answer.snap.books[2].pages, answer.snap.totals },
        { nil, alone.snap.books[1].pages, alone.snap.totals })
    assert_eq(answer.snap.days, (function()
        for _, day in pairs(alone.snap.days) do
            day.books = day.books[1] and { [2] = day.books[1] } or day.books
        end
        return alone.snap.days
    end)())
    assert_near(answer.speeds[1].wpm, wpm, 1e-6)
    reader.stop_plugin()
    assert_eq(views_of(1), 0)
    assert_eq(is_in_files(reader.db_path, "Eight Tides"), false)
    assert_eq(state_of("speed").books["1"], nil)
    local sums = state_of("profile")
    assert_eq(sums and sums.books["1"], nil)
end

spec["the open book: recording stops until it is opened again, and the bar is given back"] = function()
    reader.start_plugin()
    local ui = open("many")
    read(25)
    local told
    local listener = ui.readingprofile.recorder.listener
    local stopped = listener.stopped
    listener.stopped = function(self, ...)
        told = true
        self.unlogged = { book_id = 1, ts = 1, kind = "chapter_eta" } -- a line that waits for the log
        return stopped(self, ...)
    end
    assert_eq({ reader.recorder.forget(1) }, { true })
    assert_eq(told, true)
    read(5)
    reader.device(Event:new("Suspend"))
    reader.wait(60)
    reader.device(Event:new("Resume"))
    read(3)
    local answer = profile()
    assert_eq({ answer.snap.totals.read_s, answer.book_id }, { 0, nil })
    reader.close()
    for _, name in ipairs(BOOK_TABLES) do assert_eq(count(reader.db_path, name), 0, name) end
    assert_eq(count(reader.db_path, "book"), 0)
    ui = reader.open(path_of("many"))
    read(4)
    assert_eq(ui.readingprofile.recorder.book_id, 2)
    assert_eq(profile().snap.books[2].title, "Eight Tides")
    local rows = reader.stop_plugin()
    assert_eq({ #rows.book, #rows.page_view }, { 1, 5 })
end

spec["another book than the open one: this one goes on"] = function()
    reader.start_plugin()
    open("many")
    read(5)
    reader.close()
    open("main")
    read(5)
    assert_eq({ reader.recorder.forget(1) }, { true })
    read(5)
    assert_eq(profile().book_id, 2)
    local rows = reader.stop_plugin()
    assert_eq({ #rows.book, #rows.page_view }, { 1, 11 })
    for i = 2, #rows.page_view do
        assert_eq(rows.page_view[i].entered_by, rows.page_view[i - 1].left_by, "no gap")
    end
end

spec["everything, with a book open: the next page is day 1"] = function()
    reader.start_plugin()
    open("many")
    read(25)
    reader.wait(5 * 86400)
    read(2)
    profile()
    reader.recorder.keep({ noun = "owl" })
    assert_eq({ reader.recorder.forget() }, { true })
    local answer = profile()
    assert_eq({ answer.snap.day_no, answer.snap.first_day, answer.speeds, answer.kept, answer.is_recording },
        { 0, nil, {}, {}, true })
    reader.wait(86400)
    read(6)
    answer = profile()
    assert_eq({ answer.snap.day_no, answer.snap.books[2].title, answer.snap.books[1] }, { 1, "Eight Tides", nil })
    local rows = reader.stop_plugin()
    -- The first turn began it.
    assert_eq({ #rows.book, #rows.page_view, rows.page_view[1].entered_by, rows.page_view[1].awake_s },
        { 1, 6, "open", 30 })
    assert_eq(#rows.perf > 0, true, "the versions are noted again")
end

spec["everything, from the list of books, and while recording is off"] = function()
    reader.start_plugin()
    open("many")
    read(5)
    reader.close()
    reader.recorder.set_on(false)
    assert_eq({ reader.recorder.forget() }, { true })
    assert_eq(profile().snap.day_no, 0)
    reader.recorder.set_on(true)
    local rows = reader.stop_plugin()
    assert_eq({ #rows.book, #rows.page_view, #rows.layout }, { 0, 0, 0 })
end

spec["a delete that fails: recording goes on, and nothing is missing"] = function()
    reader.start_plugin()
    open("many")
    read(25)
    local before = profile()
    local other = SQ3.open(reader.db_path, "rw")
    other:exec("BEGIN IMMEDIATE")
    assert_eq({ reader.recorder.forget(1) }, { false, "busy" })
    assert_eq({ reader.recorder.forget() }, { false, "busy" })
    other:exec("ROLLBACK")
    other:close()
    assert_eq(profile().snap, before.snap)
    read(5)
    local rows = reader.stop_plugin()
    assert_eq(#rows.page_view, 31)
end

return spec
