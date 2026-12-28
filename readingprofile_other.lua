-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
A book that isn't open: how long it still takes this reader.

    other.of(file, history) -> nil | { id, finished_day }
                                   | { id|nil, is_new, is_guess, left_s, units_left, share, day|nil, time|nil }
                                   | { id }          known, but nothing can be said of the rest
        history    from recorder.profile()
        id         the book in the snapshot, nil if it was never read here
        is_guess   the pace isn't settled yet: a first guess
        share      how much of it is read, 0 to 1
        day        as finish.day, only for a book that was begun
        time       as fit.time
    other.last(history) -> file, answer      the book opened last

nil: there is nothing to say; nil, "pace": not before more is read. The rules: docs/contracts-profile.md, "A book that isn't open".
]]

local DocSettings = require("docsettings")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local constants = require("readingprofile_constants")
local finish = require("readingprofile_finish")
local fit = require("readingprofile_fit")
local peek = require("readingprofile_peek")

local C = constants.defaults

local other = {}

-- Words on a page nobody has seen yet. Only for the seconds that turning takes.
local USUAL_PAGE = 250
-- From here on it is as good as read, or only the notes are left.
local NEARLY = 0.97

-- What KOReader keeps beside the book. With many highlights that takes a while to load, so
-- once until the file changes.
local beside = {}

local function saved_of(file)
    local path = DocSettings:findSidecarFile(file)
    if not path then return {} end
    local key = table.concat({ path, lfs.attributes(path, "modification") or "", lfs.attributes(path, "size") or "" }, "\n")
    if not beside[file] or beside[file].key ~= key then
        local saved = DocSettings:open(file)
        local summary = saved:readSetting("summary")
        beside[file] = { key = key, checksum = saved:readSetting("partial_md5_checksum"),
            share = tonumber(saved:readSetting("percent_finished")),
            is_done = type(summary) == "table" and summary.status == "complete" }
    end
    return beside[file]
end

function other.of(file, history)
    if lfs.attributes(file, "mode") ~= "file" then return nil end
    local snap, saved = history.snap, saved_of(file)
    local checksum = saved.checksum or util.partialMD5(file)
    local id = checksum and history.find and history.find(checksum)
    local book = id and snap.books[id]
    if not book then id = nil end
    if book and book.finished_day then return { id = id, finished_day = book.finished_day } end

    -- What was read before the plugin was there counts too.
    local share = math.max(book and book.furthest or 0, saved.share or 0)
    local is_done = share >= NEARLY or saved.is_done
    local known = id and { id = id } or nil
    if is_done or not history.pace then return known end
    local size = peek.size(file)
    if not size then return known end
    local predict, is_guess = history.pace(book and book.lang or size.lang, id)
    if not predict then return known, "pace" end

    local units_left = size.units * (1 - share)
    local left_s = predict(units_left, units_left / (book and book.units_per_page or USUAL_PAGE))
    if not left_s or left_s <= 0 then return known end
    return { id = id, is_new = share == 0, is_guess = is_guess or nil, left_s = left_s, units_left = units_left, share = share,
        day = book and not is_guess and share > 0 and (finish.day(snap, id, units_left, C)) or nil, time = not is_guess and fit.time(snap, left_s, C) or nil }
end

function other.last(history)
    local item = require("readhistory").hist[1]
    local file = item and not item.dim and item.file
    if not file then return nil end
    return file, (other.of(file, history))
end

return other
