-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Keeps the two contracts in step with the design, the schema, the constants and the phrases.
local constants = require("readingprofile_constants")
local schema = require("readingprofile_schema")

local function read(path)
    local file = assert(io.open(TEST_ROOT .. "/" .. path))
    local text = file:read("*a")
    file:close()
    return (text:gsub("\r", ""))
end

local function definitions(path)
    return read(path):match("\n## Definitions\n\n(.-)\n\n")
end

-- What the profile page added is described in its own file.
local function contracts()
    return read("docs/contracts.md") .. "\n" .. read("docs/contracts-profile.md")
end

return {
    ["definitions are the design's, word for word"] = function()
        local want = definitions("docs/design.md")
        assert_eq(type(want), "string")
        assert_eq(definitions("docs/contracts.md"), want)
    end,
    ["every constant is documented"] = function()
        local text = contracts()
        for name in pairs(constants.defaults) do
            assert_eq(text:find("`" .. name .. "`", 1, true) ~= nil, true, name)
        end
    end,
    ["every column is documented under its table"] = function()
        local text = contracts()
        for name, columns in pairs(schema.tables) do
            local section = ""
            for part in text:gmatch("\n### `" .. name .. "`\n(.-)\n##") do section = section .. part end
            for _, column in ipairs(columns) do
                assert_eq(section:find("`" .. column .. "`", 1, true) ~= nil, true, name .. "." .. column)
            end
        end
    end,
    ["every enum value is documented"] = function()
        local text = contracts()
        for path, values in pairs(schema.enums) do
            for _, value in ipairs(values) do
                assert_eq(text:find("`" .. value .. "`", 1, true) ~= nil, true, path .. " " .. value)
            end
        end
    end,
}
