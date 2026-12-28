-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
How long is a book that isn't open? A look into its file, without KOReader's renderer.

    peek.size(file) -> nil | { units, lang|nil }

Only EPUB: its text lies there in files whose sizes are known. One of middle size is
unpacked, the units in a part of it are counted, and the rest is taken to be like it.
On 30 books bought and free this was off by 5 % (median), by 10 % at most. Nothing is
kept but the two values, and those only while KOReader runs.
]]

local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local classify = require("readingprofile_classify")
local language = require("readingprofile_language")
local textstats = require("readingprofile_textstats")

local peek = {}

-- What is counted of the file, and the largest one that is unpacked for it.
local PART_BYTES, MOST_BYTES = 60000, 1500000
-- Title pages and the like are much smaller than the chapters, and say little about them.
local LEAST_SHARE = 1 / 4
-- A part with less in it is no text to go by.
local LEAST_UNITS = 200
local MOST_KNOWN = 100

local known, count = {}, 0

local function plain(html)
    -- From one tag to another, so that none is cut in two.
    html = html:gsub("^[^<]*", "", 1):gsub("<[^>]*$", "", 1)
    html = html:gsub("<!%-%-.-%-%->", " "):gsub("<[sS][tT][yY][lL][eE].-</[sS][tT][yY][lL][eE]>", " ")
        :gsub("<[sS][cC][rR][iI][pP][tT].-</[sS][cC][rR][iI][pP][tT]>", " ")
    return util.htmlEntitiesToUtf8((html:gsub("<[^>]*>", " ")))
end

local function look(file)
    local Archiver = require("ffi/archiver")
    local archive = Archiver.Reader:new()
    if not archive:open(file) then return nil end
    local ok, found = pcall(function()
        local texts, bytes, book = {}, 0, nil
        for entry in archive:iterate() do
            local name = entry.mode == "file" and entry.path:lower() or ""
            if name:find("%.x?html?$") then
                texts[#texts + 1] = { index = entry.index, size = tonumber(entry.size) }
                bytes = bytes + texts[#texts].size
            elseif name:find("%.opf$") and tonumber(entry.size) < MOST_BYTES then
                -- Read in passing: to come back to it the file would be opened again.
                book = book or archive:extractToMemory(entry.index)
            end
        end
        table.sort(texts, function(a, b) return a.size > b.size end)
        while texts[1] and texts[#texts].size < texts[1].size * LEAST_SHARE do table.remove(texts) end
        local pick = math.floor(#texts / 2) + 1
        while texts[pick] and texts[pick].size > MOST_BYTES do pick = pick + 1 end
        if not texts[pick] then return nil end

        local html = archive:extractToMemory(texts[pick].index)
        if not html then return nil end
        if #html > PART_BYTES then
            local from = math.floor((#html - PART_BYTES) / 2)
            html = html:sub(from + 1, from + PART_BYTES)
        end
        local text = plain(html)
        local lang = language.of(book and book:match("<dc:language[^>]*>%s*([^<%s]+)"), text)
        local units = classify.units(textstats.count(text, lang)) or 0
        if units < LEAST_UNITS then return nil end
        return { units = math.floor(units * bytes / #html + 0.5), lang = lang }
    end)
    archive:close()
    if not ok then error(found, 0) end
    return found
end

function peek.size(file)
    if type(file) ~= "string" or not file:lower():find("%.epub$") then return nil end
    local size, changed = lfs.attributes(file, "size"), lfs.attributes(file, "modification")
    if not size then return nil end
    local key = table.concat({ file, size, changed or "" }, "\n")
    if known[key] == nil then
        if count >= MOST_KNOWN then known, count = {}, 0 end
        -- A file that can't be read isn't tried again either.
        known[key], count = false, count + 1
        known[key] = look(file) or false
    end
    return known[key] or nil
end

return peek
