-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Puts one of our own full copies (docs/contracts.md, "Export") in the place of the history
on this device, as long as there is little in it: on a new device nearly everybody opens a
book before they look for this. Nothing is merged. Row ids stay as they are.

Pure, for one line at a time:
    import.lines(read) -> next_line        read() gives the file in pieces, nil at its end
    import.check(header) -> true | nil, err
    import.rows(lines) -> next_row, state  next_row() -> table name, row | nil at the end | nil, err
                                           state.header, state.found

With a database, in slices:
    local job, err = import.open(backup, history, sqlite, opts)
    job:step(ms) -> state | nil, err       works for about ms milliseconds
                                           state: "looking", "ready", "writing", "saving", "done"
    job:write() -> true | nil, err         after "ready": from now on it writes
    job:cancel()                           any time before "done": nothing has changed
    job.plan                               { found = { [table] = rows }, first_ts, last_ts,
                                             books, days = with a page, first_day, last_day = days since 1970,
                                             is_other = from another install, is_unsure,
                                             here = as below, what would be replaced }
    job.progress                           0 to 1, of the part it is in
    opts = { states = { names of the model states to throw away }, now_ms = function(), now_ts }

    import.here(history, sqlite) -> { books, pages, days = with reading, read_s, is_little } | nil, err
                                           quick, however long the history is

    import.ask(backup, env)                the whole way with KOReader's windows, see there

The first reading only looks, and a file that is broken anywhere is refused there. The
second one writes, into a NEW file beside the history. Only when that is whole and safe on
the disk is it renamed, which puts it in the place of the old one in one go. So a full
disk, a cancelled import, a killed KOReader or an empty battery leave the history as it
was: there is no moment at which half of anything has its name. A new file that is left
behind is thrown away by the next import or start (import.clean). The store must be
closed meanwhile, as it hands out ids from memory.

The file is untrusted. It is only parsed, every value has to fit its column, and errors
are fixed codes that hold nothing from it:
    not_a_backup, share_safe, newer_version, broken, cut_off, cannot_read, changed    the copy
    too_much, meanwhile, no_history, old_history                                      this device
    full, busy, readonly, ioerr, damaged ...                                          SQLite
]]

local constants = require("readingprofile_constants")
local ffi = require("ffi")
local jsonl = require("readingprofile_jsonl")
local schema = require("readingprofile_schema")

local import = {}

local CHUNK = 64 * 1024
-- The longest line has a book's whole table of contents.
local MOST_LINE = 4 * 1024 * 1024
local MOST_TEXT = 64 * 1024
-- Larger ids come from a damaged digit. This device goes on counting from the highest,
-- and the tally takes none of 1e14 and more.
local MOST_ID = 1e12
local LAST_TS = 2 ^ 33
local BUSY_TIMEOUT_MS = 500
-- As in the tally: a day begins at 4 am.
local DAY_S, DAY_START_S = 86400, 4 * 3600
-- What may be replaced: less than LITTLE_DAYS days with reading. More pages than these on
-- so few days are no little either, and with the limit a long history is known at once.
local LITTLE_DAYS, LITTLE_PAGES = 3, 1000
-- Nobody has read this many. A made-up file could fill the memory with them.
local MOST_BOOKS = 100000
local SIDE_FILES = { "-journal", "-wal", "-shm" }
-- An empty history still knows when KOReader ran. That is kept, behind the imported rows.
local KEPT = { "coverage", "perf" }

-- Columns -----------------------------------------------------------------------------------

local place, rules, inserts = {}, {}, {}
for i, name in ipairs(schema.export_order) do place[name] = i end
for _, sql in ipairs(schema.statements) do
    local name, inside = sql:match("^CREATE TABLE IF NOT EXISTS ([%l_]+) %((.*)%)$")
    if name and place[name] then
        rules[name] = {}
        for part in (inside .. ", "):gmatch("(.-), ") do
            local column, kind = part:match("^(%S+) ?(%u*)")
            rules[name][column] = { is_needed = part:find("NOT NULL", 1, true) ~= nil,
                is_id = column == "id" or column:find("_id$") ~= nil, is_ts = column:find("ts$") ~= nil,
                kind = schema.json_columns[name .. "." .. column] and "table"
                    or (kind == "INTEGER" or kind == "REAL") and "number" or kind == "TEXT" and "string" or nil }
        end
        inserts[name] = "INSERT INTO " .. name .. " (" .. table.concat(schema.tables[name], ", ") .. ") VALUES (?"
            .. string.rep(", ?", #schema.tables[name] - 1) .. ")"
    end
end

local function is_whole(value, low, high)
    return type(value) == "number" and value >= low and value <= high and value % 1 == 0
end

-- The row with the columns we know, or nil if a value doesn't fit.
local function fitted(name, row)
    local good = {}
    for column, rule in pairs(rules[name]) do
        local value = row[column]
        local kind = type(value)
        if value == nil then
            if rule.is_needed then return nil end
        elseif kind ~= (rule.kind or kind == "string" and kind or "number") or kind == "string" and #value > MOST_TEXT
                or kind == "number" and (value ~= value or math.abs(value) == math.huge) then
            return nil
        elseif rule.is_id and not is_whole(value, 1, MOST_ID) then
            return nil
        elseif rule.is_ts and (value < 0 or value > LAST_TS) then
            return nil
        end
        good[column] = value
    end
    return good.id and good or nil
end

-- Lines and rows --------------------------------------------------------------------------------

function import.lines(read)
    local list, at, rest, is_over, err = {}, 1, {}, false, nil
    local rest_size = 0
    return function()
        while not list[at] do
            if is_over then return nil, err end
            local chunk, read_err = read()
            list, at = {}, 1
            if chunk then
                local from = 1
                while true do
                    local to = chunk:find("\n", from, true)
                    if not to then break end
                    rest[#rest + 1] = chunk:sub(from, to - 1)
                    list[#list + 1] = table.concat(rest)
                    rest, rest_size, from = {}, 0, to + 1
                end
                rest[#rest + 1] = chunk:sub(from)
                rest_size = rest_size + #chunk - from + 1
                if rest_size > MOST_LINE then is_over, err = true, "broken" end
            else
                -- Every line of a whole copy ends with a line break.
                is_over, err = true, read_err and "cannot_read" or rest_size > 0 and "cut_off" or nil
            end
        end
        at = at + 1
        return list[at - 1]
    end
end

function import.check(header)
    if type(header) ~= "table" or header.type ~= "header" or not is_whole(header.format, 1, 1e6)
            or not is_whole(header.schema, 1, 1e6) then
        return nil, "not_a_backup"
    end
    if header.format > 1 or header.schema > schema.version then return nil, "newer_version" end
    if header.share_safe ~= false then
        return nil, header.share_safe == true and "share_safe" or "not_a_backup"
    end
    return true
end

function import.rows(lines)
    local state = { found = {} }
    for name in pairs(place) do state.found[name] = 0 end
    local last_place, last_id, is_over = 0, 0, false

    local function stop(err)
        is_over = true
        return nil, err
    end
    local function finish(err)
        if err then return stop(err) end
        -- A file that was cut off after a whole line looks fine without this.
        for name, count in pairs(type(state.header.rows) == "table" and state.header.rows or {}) do
            if place[name] and state.found[name] ~= count then
                return stop(is_whole(count, state.found[name], math.huge) and "cut_off" or "broken")
            end
        end
        return stop()
    end
    local function take_header()
        local line, err = lines()
        if not line then return err == "cannot_read" and err or "not_a_backup" end
        local header = jsonl.decode((line:gsub("^\239\187\191", "")))
        local ok, why = import.check(header)
        if not ok then return why end
        state.header = header
    end

    return function()
        if is_over then return nil end
        if not state.header then
            local err = take_header()
            if err then return stop(err) end
        end
        while true do
            local line, err = lines()
            if not line then return finish(err) end
            local row = jsonl.decode(line)
            if not row or type(row.type) ~= "string" then return stop("broken") end
            local name = row.type
            -- Tables we don't know are passed over, like columns.
            if place[name] then
                row = fitted(name, row)
                if not row or place[name] < last_place or place[name] == last_place and row.id <= last_id then
                    return stop("broken")
                end
                last_place, last_id = place[name], row.id
                state.found[name] = state.found[name] + 1
                return name, row
            end
        end
    end, state
end

-- SQL ----------------------------------------------------------------------------------------------

local function fail(code) error({ code = code }, 0) end

local function code_of(err)
    if type(err) == "table" and err.code then return err.code end
    local text = tostring(err)
    local code = text:match("ljsqlite3%[(%l+)%]")
    if code == "corrupt" or code == "notadb" then return "damaged" end
    -- The same book twice, for example.
    if code == "constraint" or code == "mismatch" or code == "toobig" then return "broken" end
    local line = text:match("readingprofile_import%.lua:(%d+)")
    return code or line and "internal:" .. line or "internal"
end

-- The wrapper binds Lua numbers as floats: an untyped column would keep 80 as 80.0.
local function to_sql(value)
    if type(value) == "number" and value % 1 == 0 and math.abs(value) < 2 ^ 53 then return ffi.new("int64_t", value) end
    if type(value) == "table" then return jsonl.encode(value) or fail("broken") end
    return value
end

local function from_sql(value)
    if type(value) == "cdata" then return tonumber(value) end
    return value
end

local Job = {}
Job.__index = Job

-- Runs a statement and gives its first row, or nil.
function Job:run(sql, values, count)
    local stmt = self.statements[sql]
    if not stmt then
        stmt = self.conn:prepare(sql)
        self.statements[sql] = stmt
    end
    local ok, row = pcall(function()
        for i = 1, count or 0 do stmt:bind1(i, to_sql(values[i])) end
        return stmt:step({})
    end)
    -- Else it would stay in the middle of its answer. After an error reset raises it again.
    pcall(stmt.reset, stmt)
    if not ok then error(row, 0) end
    return row
end

function Job:value(sql, value)
    local row = self:run(sql, { value }, value ~= nil and 1 or 0)
    return row and from_sql(row[1])
end

function Job:close_statements()
    for _, stmt in pairs(self.statements) do pcall(stmt.close, stmt) end
    self.statements = {}
end

function Job:close()
    self:close_statements()
    if self.conn then
        if self.is_in_transaction then pcall(self.conn.exec, self.conn, "ROLLBACK") end
        pcall(self.conn.close, self.conn)
    end
    if self.file then self.file:close() end
    self.conn, self.file, self.is_in_transaction = nil, nil, nil
    import.clean(self.history)
end

function Job:insert(name, row)
    local values = {}
    for i, column in ipairs(schema.tables[name]) do values[i] = row[column] end
    self:run(inserts[name], values, #schema.tables[name])
end

-- The job --------------------------------------------------------------------------------------------

-- The new file, if one is left. Never the history itself.
function import.clean(history)
    for _, side in ipairs(SIDE_FILES) do os.remove(history .. ".new" .. side) end
    os.remove(history .. ".new")
end

local function open_conn(sqlite, path)
    local conn = sqlite.open(path, "rw")
    conn:set_busy_timeout(BUSY_TIMEOUT_MS)
    return conn
end

-- What is in the history now. As in the tally: how long a page counts, and from how much
-- reading on a day is a day with reading.
local HERE = ([[SELECT count(*), total(n), total(read_s), total(read_s >= %d) FROM (
    SELECT count(*) AS n, total(read_s) AS read_s FROM (
        SELECT CAST((start_ts + 60 * coalesce(utc_offset_min, 0) - %d) / %d AS INTEGER) AS day,
            min(max(coalesce(awake_s, 0) - coalesce(covered_s, 0), 0), %d) AS read_s
        FROM page_view ORDER BY id LIMIT %d) GROUP BY day)]]):format(constants.defaults.PROFILE_MIN_DAY_S,
    DAY_START_S, DAY_S, constants.defaults.PAUSE_CAP_MAX_S, LITTLE_PAGES + 1)

function Job:look_here()
    if self:value("SELECT count(*) FROM sqlite_master WHERE name = 'meta'") ~= 1 then fail("no_history") end
    local version = self:value("SELECT value FROM meta WHERE key = 'schema_version'")
    if version ~= schema.version then
        fail(type(version) == "number" and version < schema.version and "old_history" or "no_history")
    end
    local row = self:run(HERE, nil, 0)
    local here = { books = self:value("SELECT count(*) FROM book"), pages = from_sql(row[2]),
        read_s = from_sql(row[3]), days = from_sql(row[4]) }
    here.is_little = here.days < LITTLE_DAYS and here.pages <= LITTLE_PAGES
    return here
end

function import.here(history, sqlite)
    local look = setmetatable({ statements = {} }, Job)
    local ok, result = pcall(function()
        look.conn = open_conn(sqlite, history)
        return look:look_here()
    end)
    look:close_statements()
    if look.conn then pcall(look.conn.close, look.conn) end
    if ok then return result end
    return nil, code_of(result)
end

local function mark_of(path)
    local a = require("libs/libkoreader-lfs").attributes(path)
    return a and a.mode == "file" and a.size .. " " .. a.modification or nil, a and a.size
end

-- The history can't be renamed over while something of it lies in a file beside it: SQLite
-- would take that for a part of the new one.
local function is_in_one_file(path)
    for _, side in ipairs({ "-journal", "-wal" }) do
        if (require("libs/libkoreader-lfs").attributes(path .. side, "size") or 0) > 0 then return false end
    end
    return true
end

-- A new file with the id of this device and all tables, as the old one has them.
local function copy_file(from, to)
    local source = io.open(from, "rb") or fail("cannot_read_here")
    local target = io.open(to, "wb")
    local ok, err, number = target ~= nil, nil, nil
    while ok do
        local chunk
        chunk, err = source:read(CHUNK)
        if not chunk then
            ok = err == nil
            break
        end
        ok, err, number = target:write(chunk)
    end
    source:close()
    local is_closed, _, close_number
    if target then is_closed, _, close_number = target:close() end
    if not ok or not is_closed then fail((number or close_number) == 28 and "full" or "ioerr") end
end

function Job:start_reading()
    if self.file then self.file:close() end
    self.file = io.open(self.backup, "rb") or fail("cannot_read")
    self.at, self.progress = 0, 0
    self.next_row, self.reading = import.rows(import.lines(function()
        local chunk, err = self.file:read(CHUNK)
        self.at = self.at + (chunk and #chunk or 0)
        return chunk, err
    end))
end

function Job:start_writing()
    if mark_of(self.backup) ~= self.mark then fail("changed") end
    local here, err = import.here(self.history, self.sqlite)
    if not here then fail(err) end
    -- Who was asked about an empty history hasn't agreed to lose one.
    if not here.is_little or here.books > 0 and self.plan.here.books == 0 then fail("meanwhile") end
    if not is_in_one_file(self.history) then fail("busy") end
    self.here_mark, self.here_before = mark_of(self.history), here
    import.clean(self.history)
    copy_file(self.history, self.history .. ".new")
    self.conn = open_conn(self.sqlite, self.history .. ".new")
    -- One file, that is whole and on the disk after COMMIT. And nothing of the old rows
    -- stays readable in it.
    self:value("PRAGMA journal_mode = DELETE")
    self.conn:exec("PRAGMA synchronous = FULL")
    self:value("PRAGMA secure_delete = ON")
    self:close_statements()
    self.conn:exec("BEGIN IMMEDIATE")
    self.is_in_transaction = true
    self.kept = {}
    -- With a history that goes, all goes that was learned from it or belongs to its days.
    if here.books > 0 then self.conn:exec("DELETE FROM model_state") end
    for _, name in ipairs(here.books == 0 and KEPT or {}) do
        local stmt = self.conn:prepare("SELECT " .. table.concat(schema.tables[name], ", ") .. " FROM " .. name
            .. " ORDER BY id")
        local raw = stmt:step({})
        while raw do
            local row = {}
            for i, column in ipairs(schema.tables[name]) do row[column] = from_sql(raw[i]) end
            row.id = nil -- SQLite gives the next free one
            self.kept[#self.kept + 1] = { name, row }
            raw = stmt:step({})
        end
        stmt:close()
    end
    for name in pairs(rules) do self.conn:exec("DELETE FROM " .. name) end
    self:start_reading()
end

function Job:finish()
    for name, count in pairs(self.plan.found) do
        if self.reading.found[name] ~= count or self:value("SELECT count(*) FROM " .. name) ~= count then
            fail("changed")
        end
    end
    -- Nothing was recorded from the day of the copy until now. Else those would be days on
    -- which nobody read. That it goes on is written by the recorder.
    -- The later one, should a clock have been wrong.
    local made_ts = math.max(tonumber(self.reading.header.exported_ts) or 0, self.plan.last_ts or 0)
    if made_ts > 0 and self.now_ts - made_ts >= DAY_S then
        self:insert("coverage", { ts = made_ts + 1, utc_offset_min = self.plan.offset or 0, kind = "plugin_off" })
    end
    for _, item in ipairs(self.kept) do self:insert(item[1], item[2]) end
    for _, key in ipairs(self.states) do self:run("DELETE FROM model_state WHERE key = ?", { key }, 1) end
    self:run("INSERT INTO meta (key, value) VALUES ('imported_ts', ?) "
        .. "ON CONFLICT (key) DO UPDATE SET value = excluded.value", { self.now_ts }, 1)
    self:close_statements() -- an open one stands in the way of COMMIT
    self.conn:exec("COMMIT")
    self.is_in_transaction = nil
    self.conn:close()
    self.conn = nil
    self:swap()
end

-- From one moment to the next, for whoever looks and whenever the power goes.
function Job:swap()
    if not is_in_one_file(self.history .. ".new") then fail("ioerr") end
    local here, before = import.here(self.history, self.sqlite), self.here_before
    if not here or here.books ~= before.books or here.pages ~= before.pages or here.read_s ~= before.read_s
            or mark_of(self.history) ~= self.here_mark or not is_in_one_file(self.history) then
        fail("meanwhile")
    end
    if not os.rename(self.history .. ".new", self.history) then fail("ioerr") end
    pcall(require("ffi/util").fsyncDirectory, self.history)
end

function Job:look_at(name, row)
    if name ~= "page_view" then return end
    local plan, ts = self.plan, row.start_ts
    plan.first_ts, plan.last_ts = math.min(plan.first_ts or ts, ts), math.max(plan.last_ts or ts, ts)
    local day = math.floor((ts + 60 * (row.utc_offset_min or 0) - DAY_START_S) / DAY_S)
    plan.first_day, plan.last_day = math.min(plan.first_day or day, day), math.max(plan.last_day or day, day)
    for what, key in pairs({ days = day, books = row.book_id }) do
        local seen = self.seen[what]
        if not seen[key] then seen[key], plan[what] = true, plan[what] + 1 end
    end
    if plan.books > MOST_BOOKS or plan.days > MOST_BOOKS then fail("broken") end
    plan.offset = row.utc_offset_min
end

function Job:end_reading()
    self.progress = 1
    if self.state == "writing" then
        self.state = "saving"
        return
    end
    self.plan.found = self.reading.found
    self.plan.is_other = self.reading.header.install_id ~= self.install_id
    self.plan.is_unsure = type(self.reading.header.rows) ~= "table"
    self.state = "ready"
end

function Job:work(until_ms)
    if self.state == "saving" then
        self:finish()
        self.state = "done"
        return self:close()
    elseif self.state == "starting" then
        self:start_writing()
        self.state = "writing"
    end
    repeat
        local name, row = self.next_row()
        if not name then
            if row then fail(row) end
            return self:end_reading()
        end
        if self.state == "writing" then
            -- Since schema 3 a book says that it wasn't read here.
            if rules[name].imported then row.imported = 1 end
            self:insert(name, row)
        else
            self:look_at(name, row)
        end
    until self.now_ms() >= until_ms
    self.progress = math.min(1, self.at / self.size)
end

function Job:step(ms)
    if self.err then return nil, self.err end
    if self.state == "ready" or self.state == "done" then return self.state end
    local ok, err = pcall(self.work, self, self.now_ms() + (ms or 40))
    if ok then return self.state end
    self.err = code_of(err)
    self:close()
    return nil, self.err
end

function Job:write()
    if self.err or self.state ~= "ready" then return nil, self.err or "not_ready" end
    self.state, self.progress = "starting", 0
    return true
end

function Job:cancel()
    if self.state == "done" or self.err then return end
    self.err = "cancelled"
    self:close()
end

function import.open(backup, history, sqlite, opts)
    opts = opts or {}
    local job = setmetatable({ backup = backup, history = history, sqlite = sqlite, states = opts.states or {}, statements = {}, state = "looking",
        now_ms = opts.now_ms or function() return os.clock() * 1000 end, now_ts = opts.now_ts or os.time(),
        plan = { days = 0, books = 0 }, seen = { days = {}, books = {} } }, Job)
    local ok, err = pcall(function()
        job.mark, job.size = mark_of(backup)
        if not job.mark then fail("cannot_read") end
        if job.size == 0 then fail("not_a_backup") end
        if not mark_of(history) then fail("no_history") end
        job.conn = open_conn(sqlite, history)
        job.plan.here = job:look_here()
        if not job.plan.here.is_little then fail("too_much") end
        job.install_id = job:value("SELECT value FROM meta WHERE key = 'install_id'")
        -- It is looked at again before anything is written.
        job:close_statements()
        job.conn:close()
        job.conn = nil
        job:start_reading()
    end)
    if ok then return job end
    job:close()
    return nil, code_of(err)
end

-- With KOReader's windows ----------------------------------------------------------------------------------

-- Between two slices KOReader takes what was tapped meanwhile.
local SLICE_MS, PAUSE_S = 40, 0.02

--[[
Looks, asks, writes, and says what came of it. Gives the job, or nil. The device stays
awake while it works, but not while the question waits.

    env = { history = path, sqlite, now_ms, now_ts, states,
            say = function(key, values) -> text | nil     keys "import.*"
            release = function() -> true, kept | false, err     lets go of the history file.
                                                          Nothing may record until `resume`.
                                                          kept: the name of the file that has
                                                          what will be replaced, as a text
            resume = function(has_changed) }              after every release, also a failed one
]]
function import.ask(backup, env)
    local ConfirmBox = require("ui/widget/confirmbox")
    local InfoMessage = require("ui/widget/infomessage")
    local PluginShare = require("pluginshare")
    local UIManager = require("ui/uimanager")
    local say = env.say
    local job, window, shown, run, kept
    local is_released, is_awake, paused_before = false, false, nil

    -- Standby comes between two slices, KOReader's own suspend after some minutes without a touch.
    local function stay_awake(is_wanted)
        if is_wanted == is_awake then return end
        is_awake = is_wanted
        if is_wanted then
            UIManager:preventStandby()
            paused_before = PluginShare.pause_auto_suspend
            PluginShare.pause_auto_suspend = true
        else
            UIManager:allowStandby()
            PluginShare.pause_auto_suspend = paused_before
        end
    end
    local function close_window()
        if window then UIManager:close(window) end
        window = nil
    end
    -- The end, however it came. Once the new history is in its place it stays there, and so
    -- does the file with the old one, whatever goes wrong after that.
    local function finish(text)
        close_window()
        stay_awake(false)
        if is_released then
            is_released = false
            env.resume(job ~= nil and job.state == "done")
        end
        UIManager:show(InfoMessage:new{ text = text })
    end
    local function with_kept(text)
        return kept and text .. "\n\n" .. say("import.kept") .. "\n" .. kept or text
    end
    local function stop(err)
        finish(say("import.error." .. err:match("^[%l_]*")) or say("import.error.other"))
    end
    local function cancel()
        window = nil -- the button closes it
        job:cancel()
        finish(say("import.cancelled"))
    end
    local function go_on() UIManager:scheduleIn(PAUSE_S, run) end
    -- Every redraw is seen on these screens: only one at each quarter.
    local function show_progress(state)
        local quarter = math.floor((job.progress or 0) * 4)
        if state .. quarter == shown then return end
        shown = state .. quarter
        close_window()
        window = ConfirmBox:new{ text = say("import." .. state, { percent = quarter * 25 }), no_ok_button = true,
            cancel_text = say("import.cancel"), cancel_callback = cancel, dismissable = false }
        UIManager:show(window)
    end
    local function write()
        stay_awake(true)
        is_released = true
        local ok, result = env.release()
        if not ok then
            job:cancel()
            return stop(result or "busy")
        end
        kept = result
        job:write()
        show_progress("starting")
        go_on()
    end
    local function ask()
        close_window()
        stay_awake(false)
        local plan = job.plan
        if plan.days == 0 then
            job:cancel()
            return stop("nothing")
        end
        local is_replaced = plan.here.books > 0
        local lines = { say(is_replaced and "import.replace" or "import.ask"), "", say("import.books", plan),
            say("import.days", plan), say("import.dates", plan) }
        if plan.is_unsure then lines[#lines + 1] = "\n" .. say("import.unsure") end
        if is_replaced then lines[#lines + 1] = "\n" .. say("import.gone", plan.here) end
        -- Cancel is what a tap beside it does, too, and Back.
        UIManager:show(ConfirmBox:new{ text = table.concat(lines, "\n"),
            ok_text = say(is_replaced and "import.replace_ok" or "import.ok"), ok_callback = write,
            cancel_text = say("import.cancel"), cancel_callback = function() job:cancel() end })
    end
    local function work()
        if job.err == "cancelled" then return end
        local state, err = job:step(SLICE_MS)
        if not state then return stop(err) end
        if state == "ready" then return ask() end
        if state == "done" then
            return finish(with_kept(say("import.done", job.plan)))
        end
        show_progress(state)
        go_on()
    end
    -- An error in a timer would end KOReader.
    run = function()
        if pcall(work) then return end
        if job.state == "done" then return finish(with_kept(say("import.back"))) end
        job:cancel()
        stop("internal")
    end

    local err
    job, err = import.open(backup, env.history, env.sqlite, env)
    if not job then return stop(err) end
    stay_awake(true)
    show_progress("looking")
    go_on()
    return job
end

return import
