-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The history for a spreadsheet: one table of days, one of books. Pure: from the tally's
snapshot, so the days are those it still has one by one (PROFILE_KEEP_DAYS).

    csv.days(snap, opts) -> text
    csv.books(snap, opts) -> text
    opts = { share_safe = true,           by the rules of the export without titles
             heading = function(english) -> text }

UTF-8 with a byte order mark, or Excel shows other scripts as gibberish. Commas, CRLF and
quotes as in RFC 4180. Times are whole minutes and shares whole percents: a decimal point
is read as a date or as thousands where people write a comma.

Share-safe leaves out what the export leaves out: titles, counts of words, and anything
finer than a day (parts of the day, sittings). Books keep their number, as they do there.
]]

local csv = {}

local BOM = "\239\187\191"
-- A cell that begins like this is run as a formula, also after spaces, and in some
-- programs with the wide signs of Chinese and Japanese too.
local FORMULA = { "^[=+%-@|]", "^\239\188\157", "^\239\188\139", "^\239\188\141", "^\239\188\160" }

local function cell(value)
    if value == nil then return "" end
    if type(value) == "number" then
        -- Not finite only in a damaged history.
        if value ~= value or math.abs(value) >= 1e15 then return "" end
        return ("%d"):format(math.floor(value + 0.5))
    end
    -- Line breaks inside a cell are allowed, but few people expect them.
    local text = tostring(value):gsub("[%z\1-\31\127]+", " "):gsub("^ +", ""):gsub(" +$", "")
    for _, pattern in ipairs(FORMULA) do
        if text:find(pattern) then
            text = "'" .. text
            break
        end
    end
    if text:find('[,;"\']') then text = '"' .. text:gsub('"', '""') .. '"' end
    return text
end

-- Days since 1970 to 2026-01-31, without os.date, which follows the time zone.
local function date(day)
    if type(day) ~= "number" or day ~= day or math.abs(day) > 1e6 then return nil end
    local z = math.floor(day) + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local month = mp < 10 and mp + 3 or mp - 9
    return ("%04d-%02d-%02d"):format(yoe + era * 400 + (month <= 2 and 1 or 0), month,
        doy - math.floor((153 * mp + 2) / 5) + 1)
end

local function minutes(seconds) return seconds and seconds / 60 end
local function percent(share) return share and 100 * share end

-- { heading, how to get it from (key, entry), true = left out when shared }
local DAYS = {
    { "Date", function(day) return date(day) end },
    { "Reading time (minutes)", function(_, d) return minutes(d.read_s) end },
    { "Pages", function(_, d) return d.pages end },
    { "Words", function(_, d) return d.units end, true },
    { "Books", function(_, d)
        local count = 0
        for _ in pairs(d.books) do count = count + 1 end
        return count
    end },
    { "Sittings", function(_, d) return d.sittings end, true },
    { "Morning (minutes)", function(_, d) return minutes(d.band_s.m) end, true },
    { "Midday (minutes)", function(_, d) return minutes(d.band_s.d) end, true },
    { "Evening (minutes)", function(_, d) return minutes(d.band_s.e) end, true },
    { "Night (minutes)", function(_, d) return minutes(d.band_s.n) end, true },
    -- A day without a page is not the same as a day without the plugin.
    { "Recording", function(_, d) return d.recorded and "on" or "off" end },
}

local BOOKS = {
    { "Number", function(id) return id end },
    { "Title", function(_, b) return b.title end, true },
    { "Language", function(_, b) return b.lang end },
    { "First read", function(_, b) return date(b.first_day) end },
    { "Last read", function(_, b) return date(b.last_day) end },
    { "Finished", function(_, b) return date(b.finished_day) end },
    { "Days with reading", function(_, b) return b.reading_days end },
    { "Reading time (minutes)", function(_, b) return minutes(b.read_s) end },
    { "Pages", function(_, b) return b.pages end },
    { "Words", function(_, b) return b.units end, true },
    { "Furthest point (percent)", function(_, b) return percent(b.furthest) end },
    { "Words looked up", function(_, b) return b.lookups end },
    { "Highlights", function(_, b) return b.highlights end },
    { "Notes", function(_, b) return b.notes end },
}

local function write(columns, keys, entries, opts)
    opts = opts or {}
    local used, lines, cells = {}, {}, {}
    for _, column in ipairs(columns) do
        if not (opts.share_safe and column[3]) then used[#used + 1] = column end
    end
    for i, column in ipairs(used) do cells[i] = cell(opts.heading and opts.heading(column[1]) or column[1]) end
    lines[1] = BOM .. table.concat(cells, ",")
    for _, key in ipairs(keys) do
        for i, column in ipairs(used) do cells[i] = cell(column[2](key, entries[key])) end
        lines[#lines + 1] = table.concat(cells, ",")
    end
    lines[#lines + 1] = ""
    return table.concat(lines, "\r\n")
end

function csv.days(snap, opts)
    local keys = {}
    for day in pairs(snap.days) do keys[#keys + 1] = day end
    table.sort(keys)
    return write(DAYS, keys, snap.days, opts)
end

-- In the order they were begun.
function csv.books(snap, opts)
    local keys, books = {}, snap.books
    for id in pairs(books) do keys[#keys + 1] = id end
    table.sort(keys, function(a, b)
        local first, second = books[a].first_day or 0, books[b].first_day or 0
        if first ~= second then return first < second end
        return a < b
    end)
    return write(BOOKS, keys, books, opts)
end

return csv
