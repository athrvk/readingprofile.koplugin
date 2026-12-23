-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The page of every made-up person, opened daily from day 1 to 60: is each screen
whole, does nothing appear before its time, is nothing said twice?

    RP_PEOPLE_DIR=folder [RP_PEOPLE_PART=1/2] luajit tests/test_logic.lua story_people

To read pages: tools/profile_people.lua.
]]

local people = assert(loadfile(TEST_ROOT .. "/tests/logic/snapshot_people.lua"))("builder")
local phrases = require("readingprofile_phrases")
local story = require("readingprofile_story")
local tool = assert(loadfile(TEST_ROOT .. "/tools/profile_people.lua"))("tools.profile_people")

local LAST_DAY = 60
local first_day = {}
for _, entry in ipairs(phrases.list) do first_day[entry.key] = entry end

local function parts_of(screen)
    local list = { screen.big, screen.label, screen.cap, screen.foot, screen.says[1], screen.says[2] }
    local out = {}
    for i = 1, 6 do out[#out + 1] = list[i] end
    for _, row in ipairs(screen.rows or {}) do
        for _, item in ipairs(row) do out[#out + 1] = item end
    end
    return out
end

local function check(page, before, where)
    local env, lengths, ids = tool.env(page), {}, {}
    assert(#page.screens >= 2 and #page.screens <= 7, where .. ": " .. #page.screens .. " screens")
    for _, screen in ipairs(page.screens) do
        assert(not ids[screen.id], where .. ": " .. screen.id .. " twice")
        ids[screen.id] = true
        local mine = {}
        for _, item in ipairs(parts_of(screen)) do
            local text, at = tool.text(item, page, env), where .. " " .. item[1]
            assert(text and text ~= "", at .. ": no text")
            assert(not text:find("[{}]") and not text:find("nil") and not text:find("  ", 1, true)
                and not text:find("nan", 1, true) and not text:find("inf", 1, true), at .. ": " .. text)
            local variant = first_day[item[1]][item[3]]
            assert(page.day_no >= (variant.day or first_day[item[1]].day), at .. " comes too early")
            -- An exact length stands on one screen only.
            for name in variant[1]:gmatch("{([%w_]+):length}") do
                mine[math.floor(item[2][name] / 60 + 0.5)] = item[1]
            end
        end
        for minutes, key in pairs(mine) do
            -- A finished book may have been read this week only: both are true, neither can go.
            if not (lengths[minutes] and (screen.id == "week" or lengths[minutes]:match("^done"))) then
                assert(not lengths[minutes], where .. ": " .. minutes .. " minutes in " .. key .. " and "
                    .. tostring(lengths[minutes]))
            end
            lengths[minutes] = key
        end
    end
    -- Yesterday's wording only if it is the only one that fits.
    for key, item in pairs(page.memory.said or {}) do
        local old = before and before[key]
        if old and item[1] == page.snap.today and old[1] == item[1] - 1 and old[2] == item[2] then
            for _, screen in ipairs(page.screens) do
                for _, part in ipairs(parts_of(screen)) do
                    if part[1] == key then
                        for i = 1, #first_day[key] do
                            assert(i == part[3] or not phrases.fits(key, i, part[2]), where .. ": " .. key .. " again")
                        end
                    end
                end
            end
        end
    end
    assert_eq((story.screens(page.snap, page.parts, page.live, page.memory)), page.screens, where .. ": second look")
end

return {
    ["sixty days of every person"] = function()
        local files = people.files()
        if not files then return end
        local pages, screens = 0, {}
        for _, path in ipairs(files) do
            local before
            tool.walk(path, { last_day = LAST_DAY, speed = true }, function(page)
                check(page, before, path:match("([^/]+)%.jsonl$") .. " day " .. page.day_no)
                before = page.memory.said
                pages = pages + 1
                screens[#page.screens] = (screens[#page.screens] or 0) + 1
            end)
        end
        for n = 1, 7 do print(string.format("PAGES with %d screens: %d of %d", n, screens[n] or 0, pages)) end
    end,
}
