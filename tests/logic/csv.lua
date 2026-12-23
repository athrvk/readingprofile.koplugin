-- SPDX-License-Identifier: AGPL-3.0-or-later
local csv = require("readingprofile_csv")

-- A strict RFC 4180 reader, apart from the code under test.
local function parse(text)
    assert_eq(text:sub(1, 3), "\239\187\191", "byte order mark")
    local rows, row, at = {}, {}, 4
    while at <= #text do
        local value
        if text:sub(at, at) == '"' then
            local out = {}
            at = at + 1
            while true do
                local stop = assert(text:find('"', at, true), "an open quote")
                out[#out + 1] = text:sub(at, stop - 1)
                at = stop + 1
                if text:sub(at, at) ~= '"' then break end
                out[#out + 1] = '"'
                at = at + 1
            end
            value = table.concat(out)
        else
            value = text:match('^[^,\r\n"]*', at)
            at = at + #value
        end
        row[#row + 1] = value
        if text:sub(at, at) == "," then
            at = at + 1
        else
            assert_eq(text:sub(at, at + 1), "\r\n", "end of a row")
            rows[#rows + 1], row, at = row, {}, at + 2
        end
    end
    return rows
end

local TITLES = { -- title, and what the cell must be
    { "मेरी किताब, भाग १" },
    { 'The "Long" Way; Home' },
    { "=HYPERLINK(\"http://x\",\"y\")", "'=HYPERLINK(\"http://x\",\"y\")" },
    { "+1", "'+1" }, { "-5 Degrees", "'-5 Degrees" }, { "@home", "'@home" },
    { "\t=1+1", "'=1+1" }, { "\r\n@x", "'@x" }, { "  =2", "'=2" }, { "＝1", "'＝1" },
    { "Two\r\nlines\0", "Two lines" }, { "'Tis", "'Tis" }, { "", "" }, { nil, "" }, { "三体" },
}

local function snapshot()
    local books = {}
    for i, title in pairs(TITLES) do
        books[i] = { title = title[1], lang = "en", first_day = 20454 + i, last_day = 20500, reading_days = 3,
            read_s = 5430, pages = 70, units = 12345, furthest = 0.426, lookups = 1, highlights = 0, notes = 2 }
    end
    books[2].finished_day = 20512 -- 2026-02-28
    return { books = books, days = {
        [19782] = { read_s = 90, pages = 2, units = 400, sittings = 1, recorded = true, books = { [1] = {} },
            band_s = { m = 90, d = 0, e = 0, n = 0 } },
        [20513] = { read_s = 0, pages = 0, units = 0, sittings = 0, recorded = false, books = {},
            band_s = { m = 0, d = 0, e = 0, n = 0 } },
        [11016] = { read_s = 0 / 0, pages = 1, units = 0, sittings = 0, books = {}, band_s = {} },
    } }
end

return {
    ["every title comes back as itself, and none as a formula"] = function()
        local rows = parse(csv.books(snapshot()))
        assert_eq(#rows, #TITLES + 1)
        for i, title in pairs(TITLES) do
            local row = rows[i + 1]
            assert_eq({ #row, row[1], row[2] }, { #rows[1], tostring(i), title[2] or title[1] })
        end
        assert_eq({ rows[3][4], rows[3][6], rows[3][8], rows[3][11] }, { "2026-01-03", "2026-02-28", "91", "43" })
    end,
    ["days: in order, right over leap days, damaged values left empty"] = function()
        local rows = parse(csv.days(snapshot()))
        assert_eq({ rows[2][1], rows[2][2], rows[3][1], rows[4][1] }, { "2000-02-29", "", "2024-02-29", "2026-03-01" })
        assert_eq({ rows[3][2], rows[3][11], rows[4][11] }, { "2", "on", "off" })
        assert_eq(#parse(csv.days({ days = {}, books = {} })), 1, "headings only")
    end,
    ["share-safe: no title, no count of words, nothing finer than a day"] = function()
        local text = csv.books(snapshot(), { share_safe = true }) .. csv.days(snapshot(), { share_safe = true })
        for _, never in ipairs({ "Title", "Words,", "12345", "Long", "किताब", "Morning", "Sittings" }) do
            assert_eq(text:find(never, 1, true), nil, never)
        end
        local heading = parse(csv.days(snapshot(), { heading = function(name) return "=" .. name end }))[1][1]
        assert_eq(heading, "'=Date")
    end,
}
