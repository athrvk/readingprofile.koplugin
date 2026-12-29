-- SPDX-License-Identifier: AGPL-3.0-or-later
-- What other plugins may show: the same as the page on the same day, never in the way,
-- and nothing remembered. And the module for SimpleUI, against a stand-in for its
-- contract; its real home screen is tried by hand.
local DataStorage = require("datastorage")
local logger = require("logger")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local BOOK = DataStorage:getDataDir() .. "/api.epub"
books.long_title(BOOK)

local function plain(text)
    return text and (text:gsub("\194\160", " "):gsub("\226\129[\166-\169]", ""))
end

local calls, kept

-- The recorder with this made-up history. The file has to be there: without one the
-- api doesn't wait for anything.
local function start(name, changes)
    local recorder = reader.start_plugin()
    G_reader_settings:saveSetting("readingprofile", { line_hint = true, installed = true, opening = false })
    package.loaded["screens/sui_homescreen"] = nil
    calls, kept = 0, 0
    local f = name and dofile(TEST_ROOT .. "/tests/fixtures/profile/" .. name .. ".lua")
    recorder.start("0.0.1-test")
    if f then
        reader.utc_offset_min = 0
        reader.wall = f.snap.today * 86400 + 21 * 3600
        recorder.profile = function()
            calls = calls + 1
            if changes and changes.busy and calls <= changes.busy then return nil, "busy" end
            return { snap = f.snap, kept = f.kept or {}, speeds = {}, book_id = nil, is_recording = true }
        end
        recorder.when_ready = changes and changes.when_ready or function(callback) callback() return true end
        io.open(reader.db_path, "a"):close()
    end
    recorder.keep = function() kept = kept + 1 return true end
    return require("readingprofile_api"), f
end

local function facts_of(api)
    api.facts()
    reader.run_timers(1)
    return api.facts()
end

-- The page's own words today, by screen.
local function page_words()
    local profile = require("readingprofile_profile")
    local data = assert(profile.load({}))
    local screens = require("readingprofile_story").screens(data.snap, data.parts, data.live, data.kept,
        require("readingprofile_constants").defaults)
    local words = {}
    for _, item in ipairs(screens) do
        words[item.id] = { big = profile.text(item.big, data.env), say = profile.text(item.says[1], data.env) }
    end
    return words, data
end

local function with_warnings(fn)
    local real, lines = logger.warn, {}
    logger.warn = function(...) lines[#lines + 1] = table.concat({ ... }, " ") end
    local ok, err = pcall(fn)
    logger.warn = real
    if not ok then error(err, 0) end
    return lines
end

-- A stand-in for SimpleUI's registry and what a module needs to be made.
local THEIRS = { "modules/moduleregistry", "infra/sui_config", "infra/sui_core", "infra/sui_store",
    "features/sui_style", "features/sui_module_chrome", "screens/sui_homescreen" }
local function with_simpleui(parts, fn)
    for _, name in ipairs(THEIRS) do package.loaded[name] = parts[name] end
    local ok, err = pcall(fn)
    for _, name in ipairs(THEIRS) do package.loaded[name] = nil end
    if not ok then error(err, 0) end
end

local BLACK, WHITE = require("ffi/blitbuffer").COLOR_BLACK, require("ffi/blitbuffer").COLOR_WHITE

-- SimpleUI's side: its settings and styles as far as our module asks for them, and a
-- home screen that builds the module when it is redrawn.
local function stand_in()
    local home = { redraws = 0, modules = {} }
    local style = { scale = 1 }
    local ctx = { pfx = "x_" }
    function home.show() home.content = home.module.build(600, ctx) end
    function home.refreshNow()
        home.redraws = home.redraws + 1
        home.show()
    end
    function home.text() return plain(home.content.rp_words.big .. "\n" .. home.content.rp_words.say) end
    return home, {
        ["modules/moduleregistry"] = { register = function(module)
            home.modules[module.id], home.module = module, module.id == "readingprofile_week" and module or home.module
        end },
        ["infra/sui_config"] = { getModuleScale = function() return 1 end, getAlignment = function() return "center" end,
            resolveTextStyles = function() return { headline = style, sentence = style } end },
        ["infra/sui_core"] = { PAD2 = 8, makeTextBox = function(options) return require("ui/widget/textboxwidget"):new(options) end },
        ["infra/sui_store"] = { readSetting = function() end },
        ["features/sui_style"] = { FS_TITLE = 24, FS_DETAIL = 16, textColor = function(_, _, color) return color end,
            getTextFace = function(_, size) return require("ui/font"):getFace("cfont", size), false end },
        ["features/sui_module_chrome"] = { PLAIN_INK = { blk = BLACK, sub = BLACK } },
        ["screens/sui_homescreen"] = home,
    }
end

return {
    ["a real history: said without a book, redrawn only for new words, gone after deleting or when we are switched off"] = function()
        reader.start_plugin()
        G_reader_settings:saveSetting("readingprofile", { line_hint = true, installed = true, opening = false })
        for _ = 1, 3 do
            reader.open_new(BOOK)
            for _ = 1, 10 do
                reader.wait(40)
                reader.swipe("west")
            end
            reader.close()
            reader.wait(86400 - 400)
        end
        reader.stop_plugin()

        local recorder = reader.start_plugin(true)
        G_reader_settings:saveSetting("readingprofile", { line_hint = true, installed = true, opening = false })
        recorder.start("0.0.1-test")
        local api, simpleui = require("readingprofile_api"), require("readingprofile_simpleui")
        local home, parts = stand_in()
        local function rest() for _ = 1, 8 do reader.run_timers(3) end end
        local OPEN = "How do you read?\nTap to open your profile."
        with_simpleui(parts, function()
            simpleui.register({})
            home.show()
            assert_eq(home.text(), OPEN)
            rest()
            local facts = assert(api.facts())
            local title = assert(recorder.profile()).snap.books[1].title
            assert_eq({ home.text():match("\n(In the last 7 days)"), home.redraws }, { "In the last 7 days", 1 })
            -- A title of 300 letters: only its beginning.
            local line = plain(facts.line.big .. "\n" .. facts.line.say)
            assert_eq(line:find(title:sub(1, 50), 1, true) ~= nil, true, line .. " / " .. title)

            -- KOReader's list of books changed, the words didn't.
            local hist = require("readhistory").hist
            table.insert(hist, 1, { time = reader.wall, file = "other" })
            home.show()
            assert_eq(api.facts(), nil)
            rest()
            assert_eq({ api.facts() ~= nil, home.redraws }, { true, 1 }, "no redraw")
            table.remove(hist, 1)

            assert_eq(recorder.forget(1), true)
            api.clear()
            assert_eq({ api.facts() }, { nil, "not_ready" })
            assert_eq({ home.text(), home.redraws }, { OPEN, 2 }, "at once")
            rest()
            facts = assert(api.facts())
            assert_eq({ facts.line, facts.telling, facts.book }, {})
            assert_eq({ home.text():match("^[^\n]*"), home.redraws }, { "Learning how you read", 3 })

            require("readingprofile_recorder").switch_off()
            simpleui.refresh()
            assert_eq({ home.content, home.redraws }, { nil, 4 }, "switched off in Plugin management: no block")
        end)
        reader.stop_plugin()
    end,

    ["the home screen: what to go on with, the last seven days, and a question or nothing"] = function()
        local NO_BOOK = { "The time left will be here", "Once you have read a little in an EPUB." }
        local LEFT = "About 2 hours left in the book."
        local CHAPTER = "12 minutes to the end of the chapter"
        each_case({
            { "in the evening", "week4", at = 20.6, kept = 720, day = 4, want = { CHAPTER, "^Fits before you usually stop, around 10:25 pm%.\nAbout 2 hours left in the book%. Done around %d+ %a+%.$" } },
            { "too long for the evening", "week4", at = 20.6, kept = 7200, want = { "2 hours to the end of the chapter", "^" .. LEFT } },
            { "in the morning", "week4", at = 9, kept = 720, day = 1, want = { CHAPTER, "^About 2 hours left in the book%. Done in a day or two%.$" } },
            { "the first days", "day3", at = 20.6, kept = 720, want = { CHAPTER, "^" .. LEFT .. "$" }, is_quiet = true },
            { "the chapter is of another book", "week4", at = 9, kept = 720, is_other = true, want = { "About 2 hours left", "^This is a first guess%.$" }, is_guess = true },
            { "a scan or a comic", "week4", at = 9, kept = 720, has_no_time = true, want = { CHAPTER, "^$" } },
            { "no book", "week4", at = 9, has_no_time = true, want = { NO_BOOK[1], NO_BOOK[2] } },
        }, function(case)
            local api, f = start(case[2])
            local other, id = require("readingprofile_other"), next(f.snap.books)
            f.snap.books[id].finished_day = nil
            -- On the shelf: a full day, a finished book, one that is half read.
            local many = {}
            for i = 1, 40 do
                many[i], f.snap.books[1000 + i] = { read_s = 60 * i, place = i / 40 }, { title = "Made-up Book " .. i }
            end
            f.snap.books[1040].finished_day = f.snap.today - 1
            for ago, books in pairs({ [0] = { [1001] = { read_s = 1800, place = 0.5 } }, [1] = { [1040] = { read_s = 3000 } } }) do
                f.snap.days[f.snap.today - ago].books = books
            end
            f.snap.days[f.snap.today - 2].books = {}
            for i, book in ipairs(many) do f.snap.days[f.snap.today - 2].books[1000 + i] = book end
            reader.wall = f.snap.today * 86400 + case.at * 3600
            local profile = reader.recorder.profile
            reader.recorder.profile = function()
                local history = profile()
                history.find = function(checksum) return checksum == "mine" and id or nil end
                return history
            end
            G_reader_settings:readSetting("readingprofile").last_chapter = case.kept
                and { book = case.is_other and "other" or "mine", left_s = case.kept } or nil
            local was, hist = other.last, require("readhistory").hist
            other.last = function()
                return "book.epub", { id = id, left_s = not case.has_no_time and 7200 or nil, units_left = 9000, share = 0.4,
                    is_guess = case.is_guess, day = case.day and { around_day = f.snap.today + case.day } or nil }
            end
            require("readhistory").hist = { { file = "book.epub", time = 1 } }
            local home, parts = stand_in()
            local ok, err = pcall(with_simpleui, parts, function()
                require("readingprofile_simpleui").register({})
                facts_of(api)
                local opened
                local ctx = { pfx = "x_", open_fn = function(file) opened = file end }
                local function build(name) return home.modules["readingprofile" .. name].build(600, ctx) end
                local book = build("_book")
                assert_eq(plain(book.rp_words.big), case.want[1])
                assert_eq(plain(book.rp_words.say or ""):match(case.want[2]) ~= nil, true, book.rp_words.say)
                book:onTapProfile()
                assert_eq(opened, "book.epub")

                local week, sum = build("_week").rp_words, 0
                assert_eq(#build("_shelf").rp_words.days, 7)
                for _, name in ipairs({ "_week", "_shelf", "" }) do
                    local screen = require("ffi/blitbuffer").new(600, 600)
                    build(name):paintTo(screen, 0, 0)
                    -- On a dark tile the ink is white.
                    ctx.ink = { blk = WHITE, sub = WHITE }
                    screen:fill(BLACK)
                    build(name):paintTo(screen, 0, 0)
                    ctx.ink = nil
                    screen:free()
                end
                assert_eq({ #week.days, week.days[7].day }, { 7, f.snap.today })
                for _, day in ipairs(week.days) do sum = sum + day.read_s end
                local want = 0
                for day = f.snap.today - 6, f.snap.today do want = want + (f.snap.days[day] and f.snap.days[day].read_s or 0) end
                assert_eq(math.abs(sum - want) < 1, true, "the days add up")

                local seen = {}
                for name in pairs(require("readingprofile_quiz").KINDS) do seen[name] = f.snap.today - 1 end
                G_reader_settings:readSetting("readingprofile").quiz = case.is_quiet and { seen = seen } or nil
                local asked = build("")
                assert_eq(asked == nil, case.is_quiet == true, "no question takes no place")
                if asked then
                    local question, buttons = asked.rp_words, asked[1].rp_buttons
                    assert_eq({ question.guess, #buttons, build("").rp_words.big }, { nil, #question.answers, question.big })
                    buttons[2]:onTapAnswer()
                    local told = build("")
                    assert_eq({ told.rp_words.guess, #told[1].rp_buttons }, { 2, 0 }, "answered once")
                    assert_eq(told.rp_words.big ~= question.big, true, "the answer instead of the question")
                    assert_eq(told[1]:getSize().h, asked[1]:getSize().h, "nothing below it moves")
                    api.on_clear()
                    local kept = G_reader_settings:readSetting("readingprofile").quiz
                    assert_eq(kept and kept.guess, nil, "forgotten with the history")
                end
                for name, module in pairs(home.modules) do assert_eq(module.default_on, false, name) end
            end)
            other.last, require("readhistory").hist = was, hist
            reader.stop_plugin()
            if not ok then error(err, 0) end
        end)
    end,

    ["the block for today from before becomes the week, once"] = function()
        each_case({
            { "never had it", {}, today = false },
            { "had it alone", { x_readingprofile_today_enabled = true }, today = true },
            { "had both", { x_readingprofile_today_enabled = true, x_readingprofile_week_enabled = true }, today = false },
        }, function(case)
            local api = start("week4")
            local home, parts = stand_in()
            parts["infra/sui_store"] = { readSetting = function(_, key) return case[2][key] end,
                iterateKeys = function() return next, case[2], nil end }
            with_simpleui(parts, function()
                require("readingprofile_simpleui").register({})
                facts_of(api)
                local module = home.modules.readingprofile_today
                assert_eq({ module ~= nil, module ~= nil and module.build(600, { pfx = "x_" }) ~= nil },
                    { next(case[2]) ~= nil, case.today })
            end)
            reader.stop_plugin()
        end)
    end,

    ["the same words as the page, on every kind of day"] = function()
        for _, name in ipairs({ "day1", "day3", "week1", "week2", "week4", "quiet", "done", "full" }) do
            local api = start(name)
            local facts = facts_of(api)
            local words, data = page_words()
            assert_eq(facts.is_recording, true, name)
            local any = false
            for _, id in ipairs({ "done", "tell", "type", "best", "week" }) do
                any = any or words[id] and words[id].big == facts.line.big and words[id].say == facts.line.say
            end
            assert_eq(any or facts.line == nil, true, name .. ": the line is on the page")
            assert_eq({ facts.telling and facts.telling.big, facts.telling and facts.telling.say },
                { words.tell and words.tell.big, words.tell and words.tell.say }, name)
            assert_eq(facts.type ~= nil, data.parts.type ~= nil, name .. ": type")
            if facts.week then assert_eq(plain(words.week.big), tostring(facts.week.score), name) end
            assert_eq(kept, 0, name .. ": nothing remembered")
            reader.stop_plugin()
        end
    end,

    ["the seven days before today, and today"] = function()
        local api, f = start("week4")
        local sum = 0
        for day = f.snap.today - 7, f.snap.today - 1 do sum = sum + (f.snap.days[day] and f.snap.days[day].read_s or 0) end
        local facts = facts_of(api)
        assert_eq({ facts.last_7_days_s, facts.today_s }, { sum, f.snap.days[f.snap.today].read_s })
        reader.stop_plugin()
    end,

    ["asking is free: worked out once, later, and the callback comes once"] = function()
        local api = start("week4")
        local called = 0
        local function callback() called = called + 1 end
        assert_eq({ api.facts(callback) }, { nil, "not_ready" })
        assert_eq({ select(2, api.facts(callback)), calls }, { "not_ready", 0 })
        reader.run_timers(1)
        assert_eq({ calls, called }, { 1, 1 })
        for _ = 1, 20 do assert_eq(api.facts(callback) ~= nil, true) end
        reader.run_timers(1)
        assert_eq({ calls, called }, { 1, 1 })
        reader.wall = reader.wall + 86400
        assert_eq(api.facts(), nil, "another day")
        reader.stop_plugin()
    end,

    ["a busy history is asked again, a broken one isn't"] = function()
        local api = start("week4", { busy = 2 })
        api.facts()
        for _ = 1, 3 do reader.run_timers(3) end
        assert_eq({ calls, api.facts() ~= nil }, { 3, true })
        reader.stop_plugin()

        api = start("week4")
        reader.recorder.profile = function() calls = calls + 1 error("broken") end
        local lines = with_warnings(function()
            for _ = 1, 5 do
                assert_eq({ api.facts() }, { nil, "not_ready" })
                reader.run_timers(3)
            end
        end)
        assert_eq({ calls, #lines }, { 1, 1 })
        reader.stop_plugin()
    end,

    ["what others do with the answer changes nothing"] = function()
        local api = start("week4")
        local facts = facts_of(api)
        local big = facts.line.big
        facts.line.big, facts.week = "x", nil
        assert_eq({ api.facts().line.big, api.facts().week ~= nil }, { big, true })
        reader.stop_plugin()
    end,

    ["another plugin's broken callback costs nobody theirs"] = function()
        local api = start("week4")
        local came = false
        api.facts(function() error("theirs") end)
        api.facts(function() came = true end)
        local lines = with_warnings(function() reader.run_timers(1) end)
        assert_eq({ came, #lines }, { true, 1 })
        reader.stop_plugin()
    end,

    ["nothing to say yet, and recording off"] = function()
        -- Before anything was read there is no line, and no waiting for a book.
        do
            local api = start()
            os.remove(reader.db_path)
            local facts = facts_of(api)
            assert_eq({ facts and facts.is_recording, facts and facts.line, facts and facts.telling }, { true, nil, nil })
            reader.stop_plugin()
        end
        -- Recording off: only that.
        do
            local api = start("week4")
            facts_of(api)
            reader.recorder.is_running = function() return false end
            assert_eq(api.facts(), { is_recording = false })
            reader.stop_plugin()
        end
    end,

    ["forgotten after something was deleted"] = function()
        local api = start("week4")
        facts_of(api)
        api.clear()
        assert_eq({ api.facts() }, { nil, "not_ready" })
        reader.run_timers(1)
        assert_eq(calls, 2)
        reader.stop_plugin()
    end,

    ["SimpleUI: registered once, off by default, without it nothing happens"] = function()
        -- Registered once, off by default, and what fails in it stays in it.
        do
            start("week4")
            local simpleui = require("readingprofile_simpleui")
            local got, times = nil, 0
            local broken = { getModuleScale = function() error("changed") end }
            with_simpleui({ ["modules/moduleregistry"] = { register = function(module) got, times = got or module, times + 1 end },
                ["infra/sui_config"] = broken, ["infra/sui_core"] = {}, ["infra/sui_store"] = { readSetting = function() end },
                ["features/sui_style"] = {}, ["features/sui_module_chrome"] = {} }, function()
                simpleui.register({})
                simpleui.register({})
                assert_eq({ times, got.id, got.default_on, got.enabled_key }, { 4, "readingprofile_book", false, "readingprofile_book_enabled" })
                local lines = with_warnings(function()
                    assert_eq({ got.build(500, { pfx = "x_" }), got.getHeight({ pfx = "x_" }) }, { nil, 0 })
                end)
                assert_eq(#lines, 2)
            end)
            reader.stop_plugin()
        end
        -- Without SimpleUI, or with another contract, nothing happens.
        do
            start("week4")
            local simpleui = require("readingprofile_simpleui")
            local function register(parts)
                return with_warnings(function() with_simpleui(parts, function() simpleui.register({}) end) end)
            end
            assert_eq(#register({}), 0)
            assert_eq(#register({ ["modules/moduleregistry"] = true }), 0)
            assert_eq(#register({ ["modules/moduleregistry"] = {} }), 0)
            local got
            local registry = { register = function(module) got = module end }
            assert_eq(#register({ ["modules/moduleregistry"] = registry }), 1, "no helpers: one line in the log")
            assert_eq(got, nil)
            reader.stop_plugin()
        end
    end,
}
