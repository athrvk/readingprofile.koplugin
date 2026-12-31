-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The made-up readers of tools/simreader.lua: their files in fixtures/ can be made again.
local jsonl = require("readingprofile_jsonl")
local simreader = require("tools.simreader")
local C = require("readingprofile_constants").defaults

local FIXTURES = TEST_ROOT .. "/tests/fixtures/readers/"

local function read(path)
    local file = assert(io.open(path, "rb"))
    local text = file:read("*a")
    file:close()
    return text
end

local function units(view)
    return view.counted == 1 and view.words + view.cjk_chars or 0
end

-- Nothing in the row says the reading was disturbed. Uses the row alone.
local function undisturbed(view)
    local n = units(view)
    if n == 0 or view.touched ~= 1 or view.layout_changed ~= 0 or view.covered_s > 0 or view.sleep_count > 0
        or view.left_by ~= "forward" or not (view.entered_by == "forward" or view.entered_by == "open") then
        return false
    end
    local expected = n * 60 / C.FIRST_SPEED_WPM + C.TURN_COST_S
    return n * 60 / view.awake_s <= C.MAX_READING_WPM
        and view.awake_s <= math.min(C.PAUSE_CAP_MAX_S, C.PAUSE_CAP_FACTOR * expected)
end

local function measured_wpm(views, filter)
    local n, seconds, pages = 0, 0, 0
    for _, view in ipairs(views) do
        if undisturbed(view) and (not filter or filter(view)) then
            n, seconds, pages = n + units(view), seconds + view.awake_s - C.TURN_COST_S, pages + 1
        end
    end
    return n * 60 / seconds, pages
end

return {
    ["the fixtures are what the noted commands make, and hold the true speed"] = function()
        local seen = 0
        for command in read(FIXTURES .. "README.md"):gmatch("luajit tools/simreader%.lua ([^\r\n]+)") do
            local args, name, path = {}, nil, os.tmpname()
            for word in command:gmatch("%S+") do
                name = word:match("^tests/fixtures/readers/([%w_]+%.jsonl)$") or name
                args[#args + 1] = word:find("^tests/") and path or word
            end
            assert(simreader.main(args))
            local made = read(path)
            os.remove(path)
            assert_eq(made == read(FIXTURES .. name), true, name .. " differs from its command")
            seen = seen + 1
            if name == "steady.jsonl" then
                local views, header = {}, nil
                for line in made:gmatch("[^\n]+") do
                    local row = assert(jsonl.decode(line))
                    header = header or row
                    if row.type == "page_view" then views[#views + 1] = row end
                end
                assert_near(measured_wpm(views) / header.truth.clean_wpm, 1, 0.02)
            end
        end
        assert_eq(seen, 6)
    end,
}
