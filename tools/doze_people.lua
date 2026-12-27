-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
How often "You may have drifted off" is right about the made-up readers.

    luajit tools/doze_people.lua file.jsonl ...

Asks at the end of every sitting, as the next opening would. The truth lies in
truth/<name>.truth.jsonl next to each file. Prints sums for all files, one a line:
ordinary sittings, those of them ended by the sleep timer, false alarms, dozes, dozes
that were found; then for each one found how many pages the way back leads before (or,
below 0, after) the last page that wasn't drowsy.
]]

package.path = (arg[0]:match("^(.*)/tools/[^/]+$") or ".") .. "/?.lua;" .. package.path

local constants = require("readingprofile_constants")
local classify = require("readingprofile_classify")
local doze = require("readingprofile_doze")
local jsonl = require("readingprofile_jsonl")

local C = constants.defaults
local ordinary, timed, false_alarms, dozes, found, offs = 0, 0, 0, 0, 0, {}

for _, path in ipairs(arg) do
    local views, truth = {}, {}
    for line in io.lines(path) do
        if line:find('^{"type":"page_view"') then views[#views + 1] = assert(jsonl.decode(line)) end
    end
    local folder, name = path:match("^(.*)/([^/]+)%.jsonl$")
    for line in io.lines(folder .. "/truth/" .. name .. ".truth.jsonl") do
        local row = assert(jsonl.decode(line))
        local what = {}
        for _, word in ipairs(row.what) do what[word] = true end
        truth[row.id] = what
    end
    for _, sitting in ipairs(classify.sittings(views, nil, C)) do
        local last, rows = views[sitting.last], {}
        for i = math.max(1, sitting.last - C.DOZE_VIEWS), sitting.last do rows[#rows + 1] = views[i] end
        local answer = doze.find(last, rows, last.start_ts + (last.awake_before_sleep_s or 0) + 8 * 3600, C)
        if truth[last.id].asleep then
            dozes = dozes + 1
            if answer then
                found = found + 1
                -- The drowsy ones are read twice, in a row.
                local first = sitting.last
                while first > sitting.first and truth[views[first - 1].id].reread do first = first - 1 end
                offs[#offs + 1] = views[first].page - 1 - answer.page
            end
        else
            ordinary = ordinary + 1
            if last.sleep_cause == "software" then timed = timed + 1 end
            if answer then false_alarms = false_alarms + 1 end
        end
    end
end

print("ordinary", ordinary)
print("ended by the timer", timed)
print("false alarms", false_alarms)
print("dozes", dozes)
print("found", found)
for _, off in ipairs(offs) do print("off by", off) end
