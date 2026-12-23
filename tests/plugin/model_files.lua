-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Model files in the running plugin: they are read, tried on the reader's own history and
-- used, while somebody reads. No page may wait for them, and none may get lost.
local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local constants = require("readingprofile_constants")
local jsonl = require("readingprofile_jsonl")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local sha256 = require("ffi/sha2").sha256

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local C = constants.defaults
local DIR = DataStorage:getDataDir()
local OWN = DIR .. "/readingprofile/models"
-- One after the other they are somebody with a history that is long enough for a trial.
local LIVES = { "weekend", "distracted", "bilingual", "steady", "sleepy", "speeding" }

local function speed_file(version, changed)
    local params = {}
    for name, constant in pairs({ first_speed_wpm = "FIRST_SPEED_WPM", first_speed_sd = "FIRST_SPEED_SD",
        new_book_prior_words = "NEW_BOOK_PRIOR_WORDS", speed_noise_sd = "SPEED_NOISE_SD",
        speed_noise_words = "SPEED_NOISE_WORDS", speed_drift_sd = "SPEED_DRIFT_SD", speed_outlier_sd = "SPEED_OUTLIER_SD",
        range_sd = "RANGE_SD", lateness_rate = "LATENESS_RATE" }) do
        params[name] = changed and changed[name] or C[constant]
    end
    local body = jsonl.encode({ format = 1, model = "speed", weights_version = version, feature_version = 1,
        languages = { "*" }, credits = {}, licence = "CC0-1.0", params = params, tensors = {} }) .. "\n"
    return "RPMODEL 1 " .. sha256(body) .. "\n" .. body
end

-- Almost the built-in values, and values that never learn.
local GOOD = speed_file(3, { new_book_prior_words = 0.9 * C.NEW_BOOK_PRIOR_WORDS })
local NEVER_LEARNS = { first_speed_wpm = 30, first_speed_sd = 0.001, new_book_prior_words = 1e6,
    speed_noise_sd = 1, speed_noise_words = 10000, speed_drift_sd = 1e-6 }
local BAD = speed_file(4, NEVER_LEARNS)

local function put_files(files)
    lfs.mkdir(DIR .. "/readingprofile")
    lfs.mkdir(OWN)
    for name in lfs.dir(OWN) do
        if name:sub(1, 1) ~= "." then os.remove(OWN .. "/" .. name) end
    end
    for name, bytes in pairs(files) do
        local file = assert(io.open(OWN .. "/" .. name, "wb"))
        file:write(bytes)
        file:close()
    end
end

local function open_store()
    return assert(require("readingprofile_store").open(reader.db_path, SQ3, {}))
end

local function long_history()
    reader.start_plugin()
    reader.stop_plugin()
    os.remove(reader.db_path)
    local s, later = open_store(), 0
    for _, name in ipairs(LIVES) do
        local ids, last = {}, 0
        for line in io.lines(TEST_ROOT .. "/tests/fixtures/readers/" .. name .. ".jsonl") do
            local row = assert(jsonl.decode(line))
            local kind, id = row.type, row.id
            row.type, row.id = nil, nil
            if kind == "book" then
                ids[id] = s:book(name .. id, row)
            elseif kind == "page_view" then
                last = row.start_ts
                row.book_id, row.start_ts = ids[row.book_id], row.start_ts + later
                row.layout_id = s:layout({ page_count = 100 })
                s:add("page_view", row)
            end
        end
        later = later + last - 1.7e9 + 1e6
        s:flush()
    end
    -- And a scan: these pages have no place in a text, which tells them from pictures in a novel.
    local scan = s:book("scan", { title = "A scan" })
    for i = 1, 6 do
        s:add("page_view", { book_id = scan, layout_id = s:layout({ page_count = 100 }), start_ts = 1.7e9 + later + i * 50,
            utc_offset_min = 0, page = i, awake_s = 40, total_s = 40, words = 0, counted = 1, entered_by = "forward",
            left_by = "forward", touched = 1 })
    end
    s:close()
end

local direction = "west"
local function read(n)
    for _ = 1, n do
        local ui = require("apps/reader/readerui").instance
        local page = ui.rolling.current_page
        if page <= 2 then direction = "west" elseif page >= 14 then direction = "east" end
        reader.wait(31 + page)
        reader.swipe(direction)
        assert(ui.rolling.current_page ~= page, "the page didn't turn")
    end
end

local function open(name) return reader.open_new(books.path(DIR, name)) end
local function now(ui) return ui.readingprofile.recorder:now() end

local function let_it_work()
    reader.run_timers(2.5) -- the saved sums are read after two seconds of rest
    for _ = 1, 400 do reader.run_timers(0.2) end
end

-- As the panel would say it, had it learned every saved page in one go.
local function learned_from_all(bytes)
    local panel = require("readingprofile_panel")
    local s = open_store()
    local p = panel.new(nil, { speed = bytes and require("readingprofile_models").read(bytes) }, C)
    for _, book in ipairs(s:rows("book", 0, 1000)) do p:set_language(book.id, book.text_language) end
    for _, row in ipairs(s:rows("page_view", 0, 1e6)) do p:learn(row) end
    local kept = {}
    for _, key in ipairs(panel.KEYS) do kept[key] = s:get_state(key) end
    s:close()
    return kept, p:states()
end

local function is_all_learned(bytes, msg)
    local kept, want = learned_from_all(bytes)
    assert_eq(kept.panel.upto, want.panel.upto, msg)
    want = jsonl.decode(jsonl.encode(want))
    local _, pages = next(want.panel.pagetime.books)
    assert_eq({ #pages, next(want.panel.pagetime.books, (next(want.panel.pagetime.books))) }, { 6 }, "the scan, and no novel")
    assert_eq({ kept.speed, kept.sessionend, kept.panel.sitting, kept.panel.ranges, kept.panel.pagetime },
        { want.speed, want.sessionend, want.panel.sitting, want.panel.ranges, want.panel.pagetime }, msg)
end

-- Files that take for ever to read, until is_held is false.
local is_held = false
local function hold()
    is_held = true
    local models = require("readingprofile_models")
    local real = models.shelf
    models.shelf = function(options)
        local s = real(options)
        local slice = s.slice
        s.slice = function(self) return is_held or slice(self) end
        return s
    end
end

-- The file can't be read, twice: from the nth time on that somebody begins with the first page.
local function fail_reads(nth)
    local store = require("readingprofile_store")
    local real = store.open
    store.open = function(...)
        local s, err = real(...)
        if not s then return s, err end
        local rows = s.rows
        s.rows = function(self, name, after, ...)
            if name == "page_view" and after == 0 then
                nth = nth - 1
                if nth == 0 or nth == -1 then return nil, "busy" end
            end
            return rows(self, name, after, ...)
        end
        return s, err
    end
end

local spec = {}

-- The whole life of a file: tried beside reading, used, there again after a restart, and
-- sent back.
spec["a file of the reader's own is tried, used and given up"] = function()
    put_files({ good = GOOD, bad = BAD })
    long_history()
    -- The first two are relearning and the sums, the next is the trial.
    reader.start_plugin(true, function() fail_reads(3) end)
    local ui = open("novel")
    read(1)
    assert_eq(reader.recorder.uses_own_models(), false)
    for _ = 1, 100 do
        read(1)
        reader.run_timers(2.5)
    end
    let_it_work()
    -- While the trial runs, too, every page is learned from by the model in use.
    assert_eq(now(ui).model.speed.weights_version, 3, "the good one; the newer one is worse")
    assert_eq(reader.recorder.uses_own_models(), true)
    read(3)
    local rows = reader.stop_plugin()
    is_all_learned(GOOD, "the winner knows every page")
    local last = rows.prediction[#rows.prediction]
    assert_eq({ last.source, last.weights_version }, { "speed", 3 })
    assert_eq(last.p_stop >= 0.01 and last.p_stop <= 0.99, true)
    local s = open_store()
    local verdicts = {}
    for _, result in pairs(s:get_state("models").models.speed.tried) do verdicts[result.verdict] = true end
    s:close()
    assert_eq(verdicts, { good_enough = true, worse = true })

    -- The next start: pages are turned, and even written, before the file has been read.
    reader.start_plugin(true, hold)
    ui = open("textbook")
    read(23)
    assert_eq(now(ui).model, nil, "not the built-in values: they would forget what was learned")
    reader.close()
    ui = open("stories")
    read(4)
    is_held = false
    let_it_work()
    assert_eq(now(ui).model.speed.weights_version, 3)
    read(2)
    reader.stop_plugin()
    is_all_learned(GOOD, "pages turned before")
    -- KOReader ends before the file has been read.
    reader.start_plugin(true, hold)
    open("novel")
    read(5)
    reader.stop_plugin()
    -- And the session end comes to a reader who has a history: it learns apart, later.
    local conn = SQ3.open(reader.db_path, "rw")
    conn:exec("DELETE FROM model_state WHERE key = 'sessionend'")
    conn:close()
    reader.start_plugin(true, function() fail_reads(1) end)
    ui = open("novel")
    let_it_work()
    assert_eq(now(ui).model.speed.weights_version, 3)
    read(41)
    let_it_work()
    read(41)
    let_it_work()
    read(41)
    let_it_work()
    read(2)
    reader.stop_plugin()
    is_all_learned(GOOD, "read before the file was, and the sittings")
    reader.start_plugin(true)
    open("novel")
    read(1)
    let_it_work()
    reader.close()

    assert_eq(reader.recorder.use_built_in_models(), true)
    let_it_work()
    assert_eq(reader.recorder.uses_own_models(), false)
    ui = open("novel")
    read(45)
    let_it_work()
    assert_eq(now(ui).model.speed.weights_version, nil, "it isn't tried again")
    reader.stop_plugin()
    is_all_learned(nil, "learned again with the built-in values")
end

-- As if it had come there step by step: the one in use is far from what everyone starts with.
spec["as good as the one in use isn't enough, if that one has drifted"] = function()
    each_case({
        -- a newer file, used in the end
        { "just like it", speed_file(5, NEVER_LEARNS), 4, "worse" },
        { "as good as the built-in values", speed_file(5, { new_book_prior_words = 0.9 * C.NEW_BOOK_PRIOR_WORDS }), 5,
            "good_enough" },
    }, function(case)
        put_files({ used = BAD, new = case[2] })
        long_history()
        local s = open_store()
        s:set_state("models", { models = { speed = { using = BAD:match("^RPMODEL 1 (%x+)") } } })
        s:flush()
        s:close()
        reader.start_plugin(true)
        local ui = open("poems")
        read(1)
        for _ = 1, 100 do
            read(1)
            reader.run_timers(2.5)
        end
        let_it_work()
        assert_eq(now(ui).model.speed.weights_version, case[3])
        reader.stop_plugin()
        s = open_store()
        local result = s:get_state("models").models.speed.tried[case[2]:match("^RPMODEL 1 (%x+)")]
        s:close()
        assert_eq({ result.verdict, result.against }, { case[4], BAD:match("^RPMODEL 1 (%x+)") .. " built_in" })
    end)
end

-- Recording and the rest go on without any of the newer parts, whether one is missing or
-- raises at every call.
spec["every newer part may be missing or broken"] = function()
    local function pages_with(name, stand_in)
        put_files({ good = GOOD })
        long_history()
        local lines, real = 0, logger.warn
        logger.warn = function(...)
            if tostring((...)):find("ReadingProfile", 1, true) then lines = lines + 1 end
        end
        local ok, err = pcall(function()
            reader.start_plugin(true, function()
                if name then package.loaded[name] = stand_in end
                if name and not stand_in then package.preload[name] = function() error("not there") end end
            end)
            open("nested")
            for _ = 1, 45 do
                read(1)
                reader.run_timers(2.5)
            end
            let_it_work()
        end)
        logger.warn = real
        if name then package.preload[name] = nil end
        if not ok then error(name .. ": " .. tostring(err), 0) end
        local rows = reader.stop_plugin()
        local seen = {}
        for i, row in ipairs(rows.page_view) do
            seen[i] = table.concat({ row.id, row.page, row.words or "-", row.awake_s, row.left_by }, " ")
        end
        return seen, lines, #rows.prediction
    end
    local raises = setmetatable({}, { __index = function(_, key)
        return key ~= "VERSION" and function() error("a bug") end or "x"
    end })
    local want, _, predictions = pages_with()
    assert_eq(predictions > 0, true)
    for _, name in ipairs({ "panel", "models", "trial", "sessionend", "ranges" }) do
        -- The last two come, and then fail at everything.
        for _, stand_in in ipairs({ false, raises, (name == "sessionend" or name == "ranges")
            and { new = function() return raises, false end } or nil }) do
            local seen, lines, some = pages_with("readingprofile_" .. name, stand_in or nil)
            assert_eq(seen, want, name)
            assert_eq(lines == 1 or lines == 2, true, name .. ": said, but not at every page: " .. lines)
            assert_eq(some > 0, name ~= "panel", name .. ": times without it")
            -- The part is there again: it catches up.
            reader.start_plugin(true)
            open("nested")
            for _ = 1, 45 do
                read(1)
                reader.run_timers(2.5)
            end
            let_it_work()
            reader.stop_plugin()
            is_all_learned(GOOD, name .. " is there again")
        end
    end
end

-- The specs that come after have no files.
for name, run in pairs(spec) do
    spec[name] = function()
        local ok, err = pcall(run)
        put_files({})
        if not ok then error(err, 0) end
    end
end

return spec
