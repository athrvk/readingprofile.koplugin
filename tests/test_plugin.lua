-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Runner for the specs that need KOReader's Lua environment and libraries.
Start it from inside a KOReader folder, with KOReader's own LuaJIT and an
empty scratch folder as KO_HOME:

    cd "$KOREADER_DIR"
    KO_HOME=$(mktemp -d) ./luajit /path/to/readingprofile.koplugin/tests/test_plugin.lua

It takes spec names like tests/test_logic.lua and offers the same globals,
plus G_defaults and G_reader_settings, as KOReader sets them at start.
It does not start the user interface.
]]

io.stdout:setvbuf("line")
os.setlocale("C", "numeric")

local root = arg[0]:match("^(.*)/tests/[^/]+$")
if not root then
    print("test_plugin: start it from the KOReader folder, with the full path of this file")
    os.exit(1)
end

local probe = io.open("setupkoenv.lua")
if not probe then
    print("test_plugin: the current folder is not a KOReader folder (no setupkoenv.lua)")
    os.exit(1)
end
probe:close()

-- Without KO_HOME, KOReader would create its folders in its own install or in
-- the user's real settings.
local home = os.getenv("KO_HOME")
if not home or home == "" or home:find("/.config/koreader", 1, true) then
    print("test_plugin: set KO_HOME to an empty scratch folder first")
    os.exit(1)
end

require("setupkoenv")
rawset(_G, "G_defaults", require("luadefaults"):open())
local DataStorage = require("datastorage")
rawset(_G, "G_reader_settings",
    require("luasettings"):open(DataStorage:getDataDir() .. "/settings.reader.lua"))

local harness = assert(loadfile(root .. "/tests/test_logic.lua"))("harness")
os.exit(harness.run(root, "plugin", { ... }))
