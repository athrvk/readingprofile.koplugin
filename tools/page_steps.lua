-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
By how many page numbers one turn goes on, for each layout of a history.

    local steps = require("tools.page_steps").of(views)     views: in order of time
    steps[layout_id]        1 if it isn't known

With two pages side by side KOReader gives both one number, or each its own, as the
reader has set it. The history doesn't say which, but the page numbers do.
]]

local page_steps = {}

function page_steps.of(views)
    local steps, before = {}, nil
    for _, row in ipairs(views) do
        if row.entered_by == "forward" and before and row.layout_id and before.layout_id == row.layout_id
                and before.book_id == row.book_id and (tonumber(row.page) or 0) > (tonumber(before.page) or 1e9) then
            -- The smallest: a turn over a hidden part goes further.
            steps[row.layout_id] = math.min(steps[row.layout_id] or math.huge, row.page - before.page)
        end
        before = row
    end
    return setmetatable(steps, { __index = function() return 1 end })
end

return page_steps
