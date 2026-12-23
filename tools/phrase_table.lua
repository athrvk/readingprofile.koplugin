-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Prints the table of all sentences for docs/contracts-profile.md.

    luajit tools/phrase_table.lua              the table
    luajit tools/phrase_table.lua --write      puts it into the document
]]

local as_module = ... == "tools.phrase_table"
local root = not as_module and arg[0]:match("^(.*)/tools/[^/]+$") or "."
if not as_module then package.path = root .. "/?.lua;" .. package.path end

local phrases = require("readingprofile_phrases")

local FROM, TO = "<!-- phrases -->\n", "<!-- /phrases -->"

local function make()
    local out = { "| Key | | Sentence | Condition | Day |", "|---|---|---|---|---|" }
    local types = {}
    for _, entry in ipairs(phrases.list) do
        if entry.key:match("^type%.") then types[#types + 1] = entry[1][1] end
    end
    for _, entry in ipairs(phrases.list) do
        if entry.key == "type.steady_weekend" then
            out[#out + 1] = ("| `type.<adjective>_<noun>`, `type.<noun>` | | %s | | 29 |"):format(table.concat(types, " · "))
        elseif not entry.key:match("^type%.") then
            for i, item in ipairs(entry) do
                local text = item[1] .. (item.one and " / *" .. item.count .. " = 1:* " .. item.one or "")
                out[#out + 1] = ("| %s | %s | %s | %s | %d |"):format(i == 1 and "`" .. entry.key .. "`" or "",
                    #entry > 1 and i or "", text, item.when or "", item.day or entry.day)
            end
        end
    end
    return table.concat(out, "\n") .. "\n"
end

if as_module then return make end

if arg[1] ~= "--write" then
    io.write(make())
    return
end
local path = root .. "/docs/contracts-profile.md"
local file = assert(io.open(path, "rb"))
local text = file:read("*a")
file:close()
local _, from = text:find(FROM, 1, true)
local to = text:find(TO, 1, true)
file = assert(io.open(path, "wb"))
file:write(text:sub(1, from), make(), text:sub(to))
file:close()
