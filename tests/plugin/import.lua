-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Bringing back a saved copy, in the place of nothing or of a little that was read here.
-- What matters most: whatever goes wrong, the history is afterwards row for row what it
-- was, or the whole copy.
local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local constants = require("readingprofile_constants")
local ffi_util = require("ffi/util")
local import = require("readingprofile_import")
local jsonl = require("readingprofile_jsonl")
local schema = require("readingprofile_schema")
local store = require("readingprofile_store")
local tally = require("readingprofile_tally")

local TS = 1767225600
local DIR = DataStorage:getDataDir()
local ROOMY = constants.with({ BUFFER_MAX_ROWS = 10000 })

local files = 0
local function new_path()
    files = files + 1
    return DIR .. "/import" .. files .. ".sqlite3"
end

local function open(path)
    return assert(store.open(path, SQ3, { plugin_version = "0.1.0", now = function() return TS, 60 end, C = ROOMY }))
end

local function read_file(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local text = file:read("*a")
    file:close()
    return text
end

local function write_file(path, text)
    local file = assert(io.open(path, "wb"))
    file:write(text)
    file:close()
end

local function sql(path, statement)
    local conn = SQ3.open(path, "rw")
    local result = conn:exec(statement)
    conn:close()
    return result and result[1] and tostring(result[1][1]):gsub("LL$", "")
end

-- All rows of all tables, and whether SQLite finds the file sound.
local function content(path)
    local conn = SQ3.open(path, "ro")
    local list = { conn:rowexec("PRAGMA integrity_check") }
    for name, columns in pairs(schema.tables) do
        local stmt = conn:prepare("SELECT " .. table.concat(columns, ", ") .. " FROM " .. name)
        local row = stmt:step({})
        while row do
            local cells = { name }
            for i = 1, #columns do cells[i + 1] = tostring(row[i]) end
            list[#list + 1] = table.concat(cells, "|")
            row = stmt:step({})
        end
        stmt:close()
    end
    conn:close()
    table.sort(list)
    return table.concat(list, "\n")
end

local TITLES = { "मेरी किताब", "=SUM(1)", 'A "quoted", title', "Zwölf\nZeilen", "'); DROP TABLE book; --", "%s%n%1" }

-- A history of several books, read side by side, and its two copies.
local function history(views)
    local path = new_path()
    local s = open(path)
    s:add("coverage", { ts = TS, utc_offset_min = 60, kind = "app_start" })
    local books, layouts = {}, {}
    for i, title in ipairs(TITLES) do
        books[i] = s:book("md5" .. i, { title = title, language = i % 2 == 0 and "en" or "hi", total_words = 40000 * i,
            first_seen_ts = TS + i * 90000.125, first_seen_progress = 0 })
        layouts[i] = s:layout({ font_size = 18 + i, font_face = "Font " .. i })
        s:toc(books[i], { ts = TS + i, toc_hash = "h" .. i, ignored_levels = {},
            items_json = { { title = title } } })
        s:add("book_event", { book_id = books[i], ts = TS + i, kind = "highlights", value = i })
    end
    for n = 1, views do
        local i = math.floor(n / 40) % #books + 1
        assert(s:add("page_view", { book_id = books[i], layout_id = layouts[i], start_ts = TS + n * 700.5,
            total_s = 31.25, awake_s = 31.25, asleep_s = 0, covered_s = 0, touched = 1, counted = 1, words = 210,
            chars = 1100, word_offset = n, utc_offset_min = 60, page = n, page_count = views, progress = n / views,
            page_label = "80", entered_by = "forward", left_by = "forward", start_xp = "/body/p[" .. n .. "]",
            wl_hist = { 1, 2, 3 } }))
        if n % 1000 == 0 then assert_eq(s:flush(), true) end
    end
    s:set_state("profile", { old = true })
    assert_eq(s:export_jsonl(path .. ".jsonl"), true)
    assert_eq(s:export_jsonl(path .. ".safe.jsonl", { share_safe = true }), true)
    s:close()
    return path .. ".jsonl", path .. ".safe.jsonl", path
end

-- An empty history as on a new device: no book, but KOReader ran.
local function empty_history()
    local path = new_path()
    local s = open(path)
    s:add("coverage", { ts = TS + 5, utc_offset_min = 0, kind = "app_start" })
    s:set_state("profile", { new = true })
    s:set_state("kept", { word = 1 })
    s:close()
    return path
end

-- One where somebody read before they looked for the copy: seconds on each of the days.
local function read_history(days, pages)
    local path = empty_history()
    local s = open(path)
    s:book("here", { title = "Read here" })
    for i, seconds in ipairs(days) do
        for n = 1, pages do
            s:add("page_view", { book_id = 1, start_ts = TS + 86400 * i + n, utc_offset_min = 330,
                awake_s = seconds / pages, covered_s = 0 })
        end
    end
    s:set_state("models", { of = "here" })
    s:close()
    return path
end
local function little_history() return read_history({ 700, 900 }, 9) end

local function left_over(path)
    for _, side in ipairs({ "", "-journal", "-wal", "-shm" }) do
        if read_file(path .. ".new" .. side) then return side end
    end
end

local OPTS = { states = { "profile" }, now_ts = TS + 9, now_ms = function() return os.clock() * 1000 end }

-- Runs to the end, or to the state `until_state`. on_step(job, state, steps) may interfere.
local function run(backup, path, until_state, on_step, sqlite)
    local job, err = import.open(backup, path, sqlite or SQ3, OPTS)
    if not job then return nil, err end
    local steps = 0
    while true do
        local state
        state, err = job:step(1)
        steps = steps + 1
        if on_step then on_step(job, state, steps) end
        if not state then return nil, err, job end
        if state == until_state or state == "done" then return job, nil, steps end
        if state == "ready" then assert_eq(job:write(), true) end
        assert_eq(steps < 100000, true, "comes to an end")
    end
end

local function body(path) return (read_file(path):gsub("^[^\n]*\n", "")) end

local spec = {}

spec["a copy comes back whole, ids and all"] = function()
    local backup, _, old = history(2500)
    local path = empty_history()
    local id = sql(path, "SELECT value FROM meta WHERE key = 'install_id'")
    local job = run(backup, path)
    assert_eq({ job.plan.found.book, job.plan.found.page_view, job.plan.is_other }, { #TITLES, 2500, true })
    assert_eq({ job.plan.first_ts, job.plan.last_ts }, { TS + 700.5, TS + 2500 * 700.5 })

    assert_eq(sql(path, "SELECT value FROM meta WHERE key = 'install_id'"), id, "it stays this device")
    assert_eq(tonumber(sql(path, "SELECT value FROM meta WHERE key = 'imported_ts'")), TS + 9)
    assert_eq(sql(path, "SELECT group_concat(key) FROM model_state"), "kept", "sums are made again")
    assert_eq(sql(path, "SELECT typeof(page_label) FROM page_view LIMIT 1"),
        sql(old, "SELECT typeof(page_label) FROM page_view LIMIT 1"))
    local s = open(path)
    local cover = s:rows("coverage", 0, 9)
    assert_eq({ #cover, cover[1].id, cover[1].ts, cover[2].ts }, { 2, 1, TS, TS + 5 }, "this device's own comes behind")
    assert_eq(s:book("md5new", { title = "New" }), #TITLES + 1, "ids go on")
    assert_eq(s:book("md51", {}), 1, "a known book is known")
    assert_eq(s:new_id("page_view"), 2501)
    s:close()

    local before = content(path)
    assert_eq({ run(backup, path) }, { nil, "too_much" }, "never in the place of much")
    assert_eq(content(path), before)

    -- Out and in and out again: the same bytes. After "delete everything" too.
    local fresh = new_path()
    s = open(fresh)
    s:book("gone", { title = "Gone" })
    s:add("page_view", { book_id = 1, start_ts = 5 })
    assert_eq(s:delete_all(), true)
    s:close()
    assert_eq(run(backup, fresh) ~= nil, true)
    s = open(fresh)
    s:export_jsonl(fresh .. ".jsonl")
    s:close()
    local function plain(text) return (text:gsub('"imported":1,?', "")) end
    assert_eq(plain(body(fresh .. ".jsonl")) == plain(body(backup)), true, "the same bytes")
end

spec["only a little gives way, and then nothing of it is left"] = function()
    local backup = history(300)
    each_case({
        -- what is here, days with reading, minutes, gives way
        { "nothing", empty_history(), 0, 0, true },
        { "a book that was only opened", read_history({}, 0), 0, 0, true },
        { "a glance on five days", read_history({ 20, 20, 20, 20, 20 }, 2), 0, 2, true },
        { "two days", little_history(), 2, 27, true },
        { "a page left open all day counts for five minutes", read_history({ 40000 }, 1), 1, 5, true },
        { "three days", read_history({ 700, 700, 700 }, 9), 3, 35, false },
        { "two days, day and night", read_history({ 9000, 9000 }, 501), 2, 300, false },
    }, function(case)
        local path = case[2]
        local here = import.here(path, SQ3)
        assert_eq({ here.days, math.floor(here.read_s / 60 + 0.5), here.is_little }, { case[3], case[4], case[5] })
        local before = content(path)
        local id = sql(path, "SELECT value FROM meta WHERE key = 'install_id'")
        local job, err = run(backup, path)
        assert_eq({ job ~= nil, err }, { case[5], not case[5] and "too_much" or nil })
        assert_eq(left_over(path), nil)
        if not job then return assert_eq(content(path) == before, true) end
        assert_eq(sql(path, "SELECT value FROM meta WHERE key = 'install_id'"), id, "it stays this device")
        assert_eq(read_file(path):find("Read here", 1, true), nil, "not even between the rows")
        assert_eq({ sql(path, "SELECT count(*) FROM page_view"), sql(path, "SELECT count(*) FROM book") },
            { "300", tostring(#TITLES) })
        -- When KOReader ran on days that are gone, and what was learned from them, goes too.
        local is_empty = here.books == 0
        assert_eq({ sql(path, "SELECT count(*) FROM coverage"), sql(path, "SELECT count(*) FROM model_state") },
            { is_empty and "2" or "1", is_empty and "1" or "0" })
    end)
end

spec["the tally learns from it what it had learned from the original"] = function()
    local backup, _, old = history(2500)
    local path = empty_history()
    run(backup, path)
    local function snapshot(of)
        local s = open(of)
        local t = tally.new(nil, constants.defaults)
        for _, name in ipairs({ "book", "book_event", "coverage", "page_view" }) do
            for _, row in ipairs(s:rows(name, 0, 10000)) do
                row.imported = nil
                if not (name == "coverage" and row.ts == TS + 5) then t:add(name, row) end
            end
        end
        s:close()
        return t:snapshot(TS + 2500 * 701, 60)
    end
    local got, want = snapshot(path), snapshot(old)
    assert_eq(want.totals.pages > 2000, true)
    assert_eq(got, want)

    -- Brought back days after it was made: in between nothing was recorded.
    local last_ts = TS + 2500 * 700.5
    OPTS.now_ts = last_ts + 10 * 86400
    path = empty_history()
    run(backup, path)
    OPTS.now_ts = TS + 9
    local s = open(path)
    local t = tally.new(nil, constants.defaults)
    for _, name in ipairs({ "coverage", "page_view" }) do
        for _, row in ipairs(s:rows(name, 0, 10000)) do t:add(name, row) end
    end
    s:close()
    local day = math.floor((last_ts + 3600 - 4 * 3600) / 86400)
    assert_eq({ t:is_recorded(day, 1), t:is_recorded(day + 1, 1), t:is_recorded(day + 9, 1) }, { true, false, false })
end

spec["a file that isn't right is refused whole, and nothing is touched"] = function()
    local backup, safe = history(300)
    local text = read_file(backup)
    local header, rest = text:match("^([^\n]*\n)(.*)$")
    local function head(changes)
        local h = jsonl.decode((header:gsub("\n", "")))
        for name, value in pairs(changes) do h[name] = value end
        return jsonl.encode(h) .. "\n" .. rest
    end
    local function line(add) return text .. add .. "\n" end
    local view = '{"type":"page_view","id":%s,"start_ts":%s,"book_id":1}'
    local cases = {
        { "", "not_a_backup" },
        { "\0\1\2\3", "not_a_backup" },
        { "SQLite format 3\0" .. ("x"):rep(9000), "not_a_backup" },
        { '{"a":1}\n', "not_a_backup" },
        { "[1,2]\n", "not_a_backup" },
        { rest, "not_a_backup" },
        { read_file(safe), "share_safe" },
        { head({ share_safe = "no" }), "not_a_backup" },
        { head({ schema = schema.version + 1 }), "newer_version" },
        { head({ format = 2 }), "newer_version" },
        { head({ schema = "2" }), "not_a_backup" },
        { head({ rows = { page_view = 301 } }), "cut_off" },
        { head({ rows = { page_view = 299 } }), "broken" },
        { text:sub(1, -20), "cut_off" },
        { text:sub(1, -2), "cut_off" },
        { header:sub(1, 30), "not_a_backup" },
        { (text:gsub('"type":"page_view"', '"type":"\255\0', 7)), "broken" },
        { line("{}"), "broken" },
        { line("null"), "broken" },
        { line(""), "broken" },
        { line('{"type":"book","id":99,"md5":"late"}'), "broken" },
        { line(view:format(300, TS)), "broken" },
        { line(view:format(301.5, TS)), "broken" },
        { line(view:format("1e300", TS)), "broken" },
        { line(view:format(-1, TS)), "broken" },
        { line(view:format('"301"', TS)), "broken" },
        { line(view:format(301, '"soon"')), "broken" },
        { line(view:format(301, -5)), "broken" },
        { line('{"type":"page_view","id":301,"start_ts":5,"start_xp":"' .. ("x"):rep(70000) .. '"}'), "broken" },
        { text .. ("x"):rep(5 * 1024 * 1024), "broken" },
        { (text:gsub('"md5":"md52"', '"md5":"md51"')), "broken" }, -- found only by SQLite
    }
    local path = empty_history()
    local before = content(path)
    for i, case in ipairs(cases) do
        local file = path .. ".case"
        write_file(file, case[1])
        local job, err = run(file, path)
        assert_eq({ job, err }, { nil, case[2] }, "case " .. i)
        assert_eq(content(path) == before, true, "untouched after case " .. i)
    end
    assert_eq({ run(path .. ".nowhere", path) }, { nil, "cannot_read" })
    assert_eq({ run(DIR, path) }, { nil, "cannot_read" })
    assert_eq({ run(backup, path .. ".nowhere") }, { nil, "no_history" })
    assert_eq(read_file(path .. ".nowhere"), nil, "and none is made")

    -- Older copies lack columns; tables and columns from elsewhere are passed over.
    write_file(path .. ".case", (head({ schema = 1 }):gsub('"utc_offset_min":60,', "")
        :gsub('"type":"page_view"', '"type":"page_view","odd":{"x":[1]},"ink_grid":"00"')) .. '{"type":"sqlite_master","id":1}\n')
    assert_eq(run(path .. ".case", path) ~= nil, true)
    assert_eq(sql(path, "SELECT count(*) FROM page_view WHERE utc_offset_min IS NULL"), "300")
end

local KINDS = { { "nothing here", empty_history }, { "a little here", little_history } }

spec["stopped at any step, the history is as it was"] = function()
    local backup = history(3000)
    local conn_of
    local sqlite = { open = function(...)
        conn_of = SQ3.open(...)
        return conn_of
    end }
    local _, _, all = run(backup, empty_history())
    assert_eq(all > 5, true, "it does run in slices")

    -- What a step finds: at the nth one that writes, or the last.
    local function at_writing(wanted, fn)
        local seen = 0
        return function(job, state)
            if state == "writing" or state == "saving" then
                seen = seen + 1
                if seen == wanted or state == "saving" and wanted == "saving" then fn(job) end
            end
        end
    end
    -- Lua's own functions, for as long as the job runs.
    local function with(place, name, stand_in)
        return function(path)
            local real = place[name]
            place[name] = function(...) return stand_in(real, path, ...) end
            return function() place[name] = real end
        end
    end
    local function none() return function() end end
    local cases = {
        { "a new file has no room", "full", none, with(io, "open", function(real, path, name, how)
            return real(name == path .. ".new" and how == "wb" and "/dev/full" or name, how)
        end) },
        { "it can't be renamed", "ioerr", none, with(os, "rename", function() return nil, "no" end) },
        { "part of the old one lies beside it", "busy", none, function(path)
            local other = SQ3.open(path)
            other:exec("PRAGMA journal_mode = WAL")
            other:exec("INSERT INTO perf (ts, kind) VALUES (1, 'x')")
            return function() other:close() end
        end },
    }
    for _, stop in ipairs({
        { "cancelled", function(job) job:cancel() end },
        { "full", function() conn_of:exec("PRAGMA max_page_count = 1") end },
        { "readonly", function() conn_of:exec("PRAGMA query_only = 1") end },
        { "cannot_read", function(job)
            local real = job.file
            job.file = { close = function() real:close() end, read = function() return nil, "I/O error" end }
        end },
    }) do
        for _, at in ipairs({ 1, 3, "saving" }) do
            -- By then the copy is read, and nothing more may need room.
            if at ~= "saving" or stop[1] == "cancelled" or stop[1] == "readonly" then
                cases[#cases + 1] = { stop[1] .. " at " .. at, stop[1], function() return at_writing(at, stop[2]) end }
            end
        end
    end
    each_case(cases, function(case)
        for _, kind in ipairs(KINDS) do
            local path = kind[2]()
            local undo = case[4] and case[4](path) or function() end
            local before = content(path)
            local ok, job, err = pcall(run, backup, path, nil, case[3](), sqlite)
            undo()
            assert_eq({ ok, job, err }, { true, nil, case[2] }, kind[1])
            assert_eq({ content(path) == before, left_over(path) }, { true, nil }, kind[1])
            assert_eq(run(backup, path) ~= nil, true, "it can be tried again")
        end
    end)

    -- What others do meanwhile: with the copy, or with the history. That stays, too.
    local function add(path)
        sql(path, "INSERT OR IGNORE INTO book (id, md5) VALUES (1, 'mine')")
        sql(path, "INSERT INTO page_view (book_id, start_ts, awake_s) VALUES (1, 7, 50)")
    end
    each_case({
        { "the copy changed", "ready", "changed", function(_, copy) write_file(copy, read_file(backup):sub(1, 90000)) end },
        { "a book was begun in an empty one", "ready", "meanwhile", add, true },
        { "a page was read before the swap", "saving", "meanwhile", add },
    }, function(case)
        for i = 1, case[5] and 1 or 2 do
            local path = KINDS[i][2]()
            local copy, before = path .. ".copy", nil
            write_file(copy, read_file(backup))
            local job, err = run(copy, path, nil, function(_, state)
                if state == case[2] and not before then
                    case[4](path, copy)
                    before = content(path)
                end
            end)
            assert_eq({ job, err }, { nil, case[3] })
            assert_eq({ content(path) == before, left_over(path) }, { true, nil })
        end
    end)
    local path = empty_history()
    local other = SQ3.open(path)
    other:exec("BEGIN EXCLUSIVE")
    assert_eq({ run(backup, path) }, { nil, "busy" })
    other:exec("ROLLBACK")
    other:close()
end

-- Another process brings the copy back and is killed: by itself at a certain step, or from
-- outside at any moment. With a tiny cache SQLite writes half of it long before the COMMIT.
spec["killed at any moment: as it was, or whole"] = function()
    local backup = history(4000)
    local function killed(path, where, kill_after_ms)
        local script = path .. ".child.lua"
        write_file(script, ([[
            require("setupkoenv")
            package.path = %q .. package.path
            local ffi = require("ffi")
            ffi.cdef("int kill(int pid, int sig); int getpid(void);")
            local where = %q
            local function at(step)
                if step == where then ffi.C.kill(ffi.C.getpid(), 9) end
            end
            local SQ3 = require("lua-ljsqlite3/init")
            local sqlite = { open = function(path, ...)
                if path:find("%%.new$") then at("copied") end
                local conn = SQ3.open(path, ...)
                conn:exec("PRAGMA cache_size = 2")
                return conn
            end }
            local rename = os.rename
            os.rename = function(...)
                at("before the swap")
                local ok = rename(...)
                at("after the swap")
                return ok
            end
            local job = assert(require("readingprofile_import").open(%q, %q, sqlite, { states = { "profile" } }))
            while job:step(5) ~= "ready" do end
            job:write()
            local f = io.open(%q, "wb"); f:write("x"); f:close()
            local state, slices = nil, 0
            repeat
                state = assert(job:step(5))
                slices = slices + 1
                if slices == 1 then at("writing") elseif slices == 4 then at("still writing") end
                if state == "saving" then at("all written") end
            until state == "done"
        ]]):format(TEST_ROOT .. "/?.lua;", where, backup, path, path .. ".sign"))
        local pipe = io.popen("KO_HOME='" .. DIR .. "' ./luajit '" .. script .. "' > '" .. path .. ".log' 2>&1 & echo $!")
        local pid = pipe:read("*l"):match("^%d+$")
        pipe:close()
        for _ = 1, 40000 do
            if read_file(path .. ".sign") == "x" then break end
            ffi_util.usleep(500)
        end
        assert_eq(read_file(path .. ".sign"), "x", tostring(read_file(path .. ".log")))
        if kill_after_ms then
            ffi_util.usleep(kill_after_ms * 1000)
            os.execute("kill -9 " .. pid .. " 2>/dev/null")
        end
        for _ = 1, 4000 do
            local stat = read_file("/proc/" .. pid .. "/stat")
            if not stat or stat:find(") Z ", 1, true) then return end
            ffi_util.usleep(5000)
        end
        error("it lives on")
    end

    local whole = 0
    each_case({
        -- where, in ms from the outside, whole afterwards
        { "copied", nil, false }, { "writing", nil, false }, { "still writing", nil, false },
        { "all written", nil, false }, { "before the swap", nil, false }, { "after the swap", nil, true },
        { "soon", 15 }, { "later", 90 }, { "late", 200 },
    }, function(case)
        for _, kind in ipairs(KINDS) do
            local path = kind[2]()
            local before = content(path)
            killed(path, case[1], case[2])
            open(path):close() -- as KOReader does at its next start
            if content(path) == before then
                assert_eq(case[3] or false, false, kind[1])
            else
                assert_eq({ sql(path, "PRAGMA integrity_check"), sql(path, "SELECT count(*) FROM page_view") },
                    { "ok", "4000" }, kind[1])
                assert_eq(case[3] ~= false, true, kind[1] .. ": too early")
                whole = whole + 1
            end
            if content(path) == before then
                assert_eq(run(backup, path) ~= nil, true, "it can be tried again")
                assert_eq(left_over(path), nil)
            end
        end
    end)
    print(("  killed 18 times: %d whole, the others as they were"):format(whole))
end

spec["with windows: it asks before it writes, and says how it ended"] = function()
    local backup, safe = history(1500)
    local shown, queue, real, awake = {}, {}, {}, 0
    local widget = { new = function(_, w) return w end }
    for name, fake in pairs({ ["ui/widget/confirmbox"] = widget, ["ui/widget/infomessage"] = widget,
        ["ui/uimanager"] = { show = function(_, w) shown[#shown + 1] = w end, close = function() end,
            preventStandby = function() awake = awake + 1 end, allowStandby = function() awake = awake - 1 end,
            scheduleIn = function(_, _, fn) queue[#queue + 1] = fn end } }) do
        real[name] = package.loaded[name] or false
        package.loaded[name] = fake
    end
    local function work()
        while queue[1] do table.remove(queue, 1)() end
        return shown[#shown]
    end
    local ok, err = pcall(function()
        local path, log = empty_history(), {}
        local before = content(path)
        local can_release, reason = true, nil
        local env = { history = path, sqlite = SQ3, states = { "profile" }, now_ts = TS,
            say = function(key) return key ~= "import.error.cannot_read" and key or nil end,
            release = function() log[#log + 1] = "release"; return can_release, reason end,
            resume = function(has_changed) log[#log + 1] = has_changed and "changed" or "same" end }

        import.ask(safe, env)
        assert_eq(work().text, "import.error.share_safe")
        import.ask(path .. ".nowhere", env)
        assert_eq(work().text, "import.error.other")

        import.ask(backup, env)
        assert_eq(shown[#shown].text, "import.looking")
        shown[#shown].cancel_callback()
        assert_eq({ #queue, work().text }, { 1, "import.cancelled" })

        import.ask(backup, env)
        assert_eq({ work().text, awake }, { "import.ask\n\nimport.books\nimport.days\nimport.dates", 0 })
        shown[#shown].cancel_callback()
        assert_eq({ content(path) == before, #log }, { true, 0 }, "a no changes nothing, and nothing was let go")
        env.history = little_history()
        import.ask(backup, env)
        assert_eq({ work().text, shown[#shown].ok_text }, { "import.replace\n\nimport.books\nimport.days\nimport.dates"
            .. "\n\nimport.gone", "import.replace_ok" }, "what goes is said, too")
        shown[#shown].cancel_callback()
        env.history = read_history({ 700, 700, 700 }, 9)
        import.ask(backup, env)
        assert_eq({ work().text, #log }, { "import.error.too_much", 0 })
        env.history = path
        import.ask((history(0)), env)
        assert_eq(work().text, "import.error.nothing", "books, but no page")

        can_release = false
        import.ask(backup, env)
        work().ok_callback()
        assert_eq({ work().text, log, awake }, { "import.error.busy", { "release", "same" }, 0 })
        assert_eq(content(path) == before, true)

        reason, log = "full", {}
        import.ask(backup, env)
        work().ok_callback()
        assert_eq({ work().text, log }, { "import.error.full", { "release", "same" } })

        can_release, reason, log = true, "Books/kept.jsonl", {}
        import.ask(backup, env)
        work().ok_callback()
        table.remove(queue, 1)()
        assert_eq(awake, 1, "awake while it writes")
        shown[#shown].cancel_callback()
        assert_eq({ work().text, log, awake }, { "import.cancelled", { "release", "same" }, 0 })
        assert_eq(content(path) == before, true)

        log = {}
        import.ask(backup, env)
        work().ok_callback()
        assert_eq({ work().text, log, awake }, { "import.done\n\nimport.kept\nBooks/kept.jsonl", { "release", "changed" }, 0 })
        assert_eq(sql(path, "SELECT count(*) FROM page_view"), "1500")

        -- Whatever fails after the swap: the old history is known to be gone from here.
        env.history, log = little_history(), {}
        local real_say = env.say
        env.say = function(key, ...)
            if key == "import.done" then error("a bug") end
            return real_say(key, ...)
        end
        import.ask(backup, env)
        work().ok_callback()
        assert_eq({ work().text, log, awake }, { "import.back\n\nimport.kept\nBooks/kept.jsonl", { "release", "changed" }, 0 })
    end)
    for name, module in pairs(real) do package.loaded[name] = module or nil end
    if not ok then error(err, 0) end
end

return spec
