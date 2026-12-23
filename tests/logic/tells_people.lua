-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Tellings on the made-up people who open their page every day, day 1 to 60, a
second one on the same day included: how
many different ones they meet, how often each comes, how often there is none.

    RP_PEOPLE_DIR=folder [RP_PEOPLE_PART=1/2] luajit tests/test_logic.lua tells_people
    RP_TELLS="begin.tier=2 words.units=50000"    other minimums, to compare
    RP_ROWS=file    one line per person and day: reader, day, told, held, headlines
]]

local people = assert(loadfile(TEST_ROOT .. "/tests/logic/snapshot_people.lua"))("builder")
local tells = require("readingprofile_tells")
local tool = assert(loadfile(TEST_ROOT .. "/tools/profile_people.lua"))("tools.profile_people")

local LAST_DAY, FROM_DAY, WEEK = 60, 8, 7

for key, name, value in (os.getenv("RP_TELLS") or ""):gmatch("(%w+)%.([%w_]+)=([%d.]+)") do
    local found
    for _, item in ipairs(tells.LIST) do
        if item.key == key then
            found = true
            if name == "tier" or name == "day" then item[name] = tonumber(value) else item.min[name] = tonumber(value) end
        end
    end
    assert(found, "no telling " .. key)
end

local function count(set)
    local n = 0
    for _ in pairs(set) do n = n + 1 end
    return n
end

local function percent(n, all)
    return 100 * n / math.max(1, all)
end

local function middle(values)
    table.sort(values)
    return values[1], values[math.floor((#values + 1) / 2)], values[#values]
end

-- Whether this line was there on one of the 7 days before; remembers it.
local function came_back(shown, line, day)
    local before = shown[line]
    shown[line] = day
    return before ~= nil and day - before <= WEEK
end

return {
    ["what people meet in 60 days"] = function()
        local files = people.files()
        if not files then return end
        local rows = os.getenv("RP_ROWS") and assert(io.open(os.getenv("RP_ROWS"), "w"))
        local by_key, kinds, lines, sum = {}, {}, {}, { days = 0, late = 0, none_early = 0, none = 0, hidden = 0,
            told = 0, second = 0, back = 0, first = 0, first_back = 0, big = 0, big_back = 0, crowded = 0 }
        for _, item in ipairs(tells.LIST) do by_key[item.key] = { held = 0, told = 0, late = 0, who = {} } end
        local by_screen = {}
        for _, path in ipairs(files) do
            local mine, keys, texts, days, none = {}, {}, {}, 0, 0
            local shown_tell, shown_first, shown_big, reader = {}, {}, {}, path:match("([^/]+)%.jsonl$")
            local data = tool.walk(path, { last_day = LAST_DAY, speed = true }, function(page)
                if page.day_no < 2 then return end
                local late, env, told = page.day_no >= FROM_DAY, tool.env(page), {}
                days, sum.days, sum.late = days + 1, sum.days + 1, sum.late + (late and 1 or 0)
                local held = {}
                for _, tell in ipairs(page.parts.tells) do
                    held[#held + 1] = tell.key
                    by_key[tell.key].held = by_key[tell.key].held + 1
                end
                local bigs = {}
                for i, screen in ipairs(page.screens) do
                    local big = tool.text(screen.big, page, env)
                    if screen.tell then
                        told[#told + 1] = screen.tell
                        sum.second = sum.second + (screen.id == "tell2" and 1 or 0)
                        texts[big .. tool.text(screen.says[1], page, env)] = true
                        sum.told = sum.told + 1
                        if came_back(shown_tell, big, page.day_no) then sum.back = sum.back + 1 end
                    end
                    if i == 1 then
                        sum.first = sum.first + 1
                        if came_back(shown_first, big, page.day_no) then sum.first_back = sum.first_back + 1 end
                    end
                    -- "More to come" and the last page are fixed.
                    if screen.id ~= "more" and screen.id ~= "last" then
                        bigs[#bigs + 1] = big
                        local id = screen.tell and "tell" or screen.id
                        local one = by_screen[id] or { n = 0, back = 0 }
                        by_screen[id] = one
                        sum.big, one.n = sum.big + 1, one.n + 1
                        if came_back(shown_big, id .. big, page.day_no) then
                            sum.big_back, one.back = sum.big_back + 1, one.back + 1
                        end
                    end
                end
                for _, id in ipairs(told) do
                    local key = id:match("^%w+")
                    mine[id], keys[key] = true, (keys[key] or 0) + 1
                    by_key[key].told, by_key[key].who[reader] = by_key[key].told + 1, true
                    if late then by_key[key].late = by_key[key].late + 1 end
                end
                if #told > 0 then
                    sum.any = (sum.any or 0) + 1
                elseif late then
                    sum.none, none = sum.none + 1, none + 1
                    if #held > 0 then sum.hidden = sum.hidden + 1 end
                else
                    sum.none_early = sum.none_early + 1
                end
                if rows then
                    rows:write(table.concat({ reader, page.day_no, told[1] and table.concat(told, ",") or "-", table.concat(held, ","),
                        table.concat(bigs, " | ") }, "\t"), "\n")
                end
            end)
            if days >= FROM_DAY then
                local most, top = 0, "-"
                for key, n in pairs(keys) do
                    if n > most or n == most and key < top then most, top = n, key end
                end
                if percent(most, days) > 20 then sum.crowded = sum.crowded + 1 end
                kinds[#kinds + 1], lines[#lines + 1] = count(keys), count(texts)
                local traits = people.traits(data)[1] or {}
                print(string.format("WHO %s days %2d kinds %2d ids %2d texts %2d none %2d most %s %.0f%%  stop %s trait %.2f"
                    .. "  again %s trait %.1f", reader, days, count(keys), count(mine), count(texts), none, top,
                    percent(most, days), by_key.stop.who[reader] and "yes" or "-", traits.chapter_stop_share or -1,
                    by_key.again.who[reader] and "yes" or "-", (traits.reread_per_100 or 0) + (traits.back_per_100 or 0)))
            end
        end
        if rows then rows:close() end
        print("KEY        tier  holds%  shown%  from8%  people  of " .. #files)
        for _, item in ipairs(tells.LIST) do
            local one = by_key[item.key]
            print(string.format("KEY %-10s %d  %5.1f  %6.1f  %6.1f  %4d", item.key, item.tier, percent(one.held, sum.days),
                percent(one.told, sum.days), percent(one.late, sum.late), count(one.who)))
        end
        for id, one in pairs(by_screen) do
            print(string.format("SCREEN %-6s shown %5d, the same headline within a week %.0f%%", id, one.n,
                percent(one.back, one.n)))
        end
        print(string.format("SUM people %d with %d days; kinds of tellings min %d median %d max %d; texts min %d median %d max %d",
            #kinds, sum.days, middle(kinds), select(2, middle(kinds)), select(3, middle(kinds)), middle(lines)))
        print(string.format("SUM none: day 2 to 7 %d days; from day 8 %.1f%% of %d (%.1f%% although one held)",
            sum.none_early, percent(sum.none, sum.late), sum.late, percent(sum.hidden, sum.late)))
        print(string.format("SUM the same big line within a week: telling %.1f%%, first screen %.1f%%, all screens %.1f%%",
            percent(sum.back, sum.told), percent(sum.first_back, sum.first), percent(sum.big_back, sum.big)))
        print(string.format("SUM a second telling on %.1f%% of the days, %.1f screens a day without the fixed ones",
            percent(sum.second, sum.days), sum.big / sum.days))
        print("SUM people with one key on more than a fifth of their days: " .. sum.crowded)
        if not os.getenv("RP_TELLS") then
            assert(percent(sum.none, sum.late) <= 10, "too many days without a telling")
        end
    end,
}
