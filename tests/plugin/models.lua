-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Model files in their two folders, with KOReader's own checksum, and the tool that
-- makes them. The rules for one file: tests/logic/models.lua.
local DataStorage = require("datastorage")
local jsonl = require("readingprofile_jsonl")
local lfs = require("libs/libkoreader-lfs")
local models = require("readingprofile_models")
local nn = require("readingprofile_nn")
local sha256 = require("ffi/sha2").sha256

local spec = {}

local ROOT = DataStorage:getDataDir() .. "/model_files"
local count = 0

local function new_folders()
    count = count + 1
    lfs.mkdir(ROOT)
    local folder = ROOT .. "/" .. count
    lfs.mkdir(folder)
    lfs.mkdir(folder .. "/shipped")
    lfs.mkdir(folder .. "/own")
    return folder .. "/shipped", folder .. "/own"
end

local function write(path, bytes, mtime)
    local file = assert(io.open(path, "wb"))
    file:write(bytes)
    file:close()
    lfs.touch(path, mtime or 1700000000, mtime or 1700000000)
end

local function model_file(version, value, name)
    local body = jsonl.encode({ format = 1, model = name or "toy", weights_version = version, feature_version = 1,
        languages = { "*" }, credits = {}, licence = "CC0-1.0", params = { value = value or version }, tensors = {} })
        .. "\n"
    return "RPMODEL 1 " .. sha256(body) .. "\n" .. body
end

local MODULES = { toy = { module = { VERSION = "toy-1", check = function(p) return p.params.value ~= 13 end } } }

local function open(shipped, own, kept, log, modules)
    -- What the store does to it.
    kept = kept and jsonl.decode(jsonl.encode(kept))
    return models.shelf({ shipped = shipped, own = own, modules = modules or MODULES, kept = kept,
        log = log and function(text) log[#log + 1] = text end })
end

-- No file is read without slice().
local function check_all(s)
    local steps = 0
    if s:look() then
        repeat steps = steps + 1 until not s:slice()
    end
    return steps
end

local function files_of(s, is_new)
    for _ = 1, 100 do
        local files = s:files(is_new)
        if files then return files end
        s:slice()
    end
    error("never read")
end

local function candidate_of(s, pages)
    for _ = 1, 100 do
        local file, is_waiting = s:candidate(pages)
        if not is_waiting then return file end
        s:slice()
    end
    error("never read")
end

-- What is in use, and what would be tried.
local function state_of(s, is_new, pages)
    local files, candidate = files_of(s, is_new), candidate_of(s, pages)
    return { files.toy and files.toy.weights_version or 0, candidate and candidate.version or 0 }
end

function spec.a_new_file_earns_its_place()
    local shipped, own = new_folders()
    local s = open(shipped, own)
    assert_eq(s:look(), false)
    assert_eq(state_of(s), { 0, 0 }, "no files: the built-in values")

    write(shipped .. "/a", model_file(3))
    check_all(s)
    assert_eq(state_of(s, true), { 3, 0 }, "a new reader starts with what is shipped")

    write(own .. "/b", model_file(4))
    write(own .. "/c", model_file(5))
    s = open(shipped, own, s:state())
    check_all(s)
    assert_eq(state_of(s), { 3, 5 })
    assert_eq(s:judged(candidate_of(s), { verdict = "worse" }, 100), false)
    assert_eq(state_of(s), { 3, 4 })
    assert_eq(s:judged(candidate_of(s), { verdict = "undecided" }, 100), false)

    -- Remembered, and no file is opened to find that out.
    s = open(shipped, own, s:state())
    assert_eq(s:look(), false)
    assert_eq(state_of(s, false, 150), { 3, 0 })
    assert_eq(state_of(s, false, 200), { 3, 4 })
    assert_eq(s:uses_own(), false)
    assert_eq(s:judged(candidate_of(s, 200), { verdict = "good_enough" }, 200), true)
    assert_eq(state_of(s), { 4, 5 }, "5 lost against 3, not against 4")
    assert_eq(candidate_of(s).base.params.weights_version, 3, "and has to do as well as what is shipped")
    s:judged(candidate_of(s), { verdict = "worse" }, 200)
    assert_eq(s:uses_own(), true)

    -- One tap back, for good. Only something newer is tried again.
    s:go_back()
    s = open(shipped, own, s:state())
    assert_eq(s:look(), false)
    assert_eq(state_of(s), { 3, 0 })
    assert_eq(s:uses_own(), false)
    write(own .. "/d", model_file(6))
    check_all(s)
    assert_eq(state_of(s), { 3, 6 })
    s:judged(candidate_of(s), { verdict = "good_enough" }, 300)

    -- The file in use is taken away: back to the last good one.
    os.remove(own .. "/d")
    check_all(s)
    assert_eq(state_of(s), { 3, 0 })
    -- And a model for which nothing can be tried takes the newest.
    s = open(shipped, own, nil, nil, { toy = { module = MODULES.toy.module, no_trial = true } })
    check_all(s)
    assert_eq(state_of(s), { 5, 0 })
end

function spec.a_new_plugin_version_loses_nothing()
    local shipped, own = new_folders()
    write(shipped .. "/a", model_file(3))
    local s = open(shipped, own)
    check_all(s)
    files_of(s, true)
    -- The same file, unpacked again, and other code for another model.
    write(shipped .. "/a", model_file(3), 1700009999)
    s = open(shipped, own, s:state(), nil, { toy = MODULES.toy, other = MODULES.toy })
    assert_eq(s:look(), true)
    assert_eq(s:files(), nil, "the one in use isn't checked yet: wait, don't start over")
    while s:slice() do end -- luacheck: ignore
    assert_eq(state_of(s), { 3, 0 })
    -- The new version of the model refuses the file.
    s = open(shipped, own, s:state(), nil, { toy = { module = { VERSION = "toy-2", check = function() end } } })
    assert_eq(check_all(s) > 0, true)
    assert_eq(state_of(s), { 0, 0 })
end

function spec.bad_files_are_left_alone()
    local shipped, own = new_folders()
    write(shipped .. "/good", model_file(3))
    local good = model_file(9)
    write(own .. "/A private title", good:sub(1, -5))
    write(own .. "/changed", (good:gsub("toy", "tox")))
    write(own .. "/other", model_file(9, 1, "unknown"))
    write(own .. "/refused", model_file(9, 13))
    write(own .. "/code.lua", "os.exit(1) " .. (" "):rep(100))
    write(own .. "/empty", "")
    write(own .. "/.hidden", "x")
    lfs.mkdir(own .. "/folder")
    -- 100 MB that take no room. It must not be read.
    local large = assert(io.open(own .. "/large", "wb"))
    large:seek("set", 1e8)
    large:write("x")
    large:close()

    local log = {}
    local s = open(shipped, own, nil, log)
    local steps = check_all(s)
    assert_eq(steps < 40, true, "steps " .. steps)
    assert_eq(#log, 7)
    assert_eq(table.concat(log):find("private") or table.concat(log):find(ROOT, 1, true), nil)
    assert_eq(state_of(s, true), { 3, 0 })
    -- Each is said once, not at every start.
    s = open(shipped, own, s:state(), log)
    assert_eq(s:look(), false)
    assert_eq(#log, 7)

    -- Changed with neither size nor time to show for it: found when it is used.
    write(shipped .. "/good", (model_file(3):gsub('"value":3', '"value":4')))
    assert_eq(s:look(), false)
    assert_eq(state_of(s), { 0, 0 })
    assert_eq(#log, 8)

    -- A saved state that is rubbish is one that isn't there.
    write(shipped .. "/good", model_file(3))
    for _, kept in ipairs({ { models = 1 }, { models = { toy = { tried = 5, using = {} } }, files = { a = 1 } },
        { code = 1, models = { toy = 1 }, files = "x" } }) do
        s = open(shipped, own, kept)
        check_all(s)
        assert_eq(state_of(s), { 0, 3 })
    end
    -- No folders at all.
    s = open(nil, ROOT .. "/nowhere")
    assert_eq(s:look(), false)
    assert_eq(state_of(s), { 0, 0 })
end

function spec.what_the_tool_makes_can_be_read_and_run()
    local folder = new_folders()
    if os.execute("python3 -c 1 2>/dev/null") ~= 0 then
        print("SKIPPED the model file tool: no python3")
        return
    end
    write(folder .. "/w.json", '{"d.weight": [[0.5, -1, 0.25], [2, 0, 1]], "d.bias": [0.125, -1]}')
    write(folder .. "/p.json", '{"rate": 0.1}')
    local function make(options, name)
        return os.execute(("python3 '%s/tools/make_model_file.py' '%s/%s' --model net --weights-version 7"
            .. " --licence CC0-1.0 --languages en --credit 'Zoë' %s >/dev/null 2>&1"):format(TEST_ROOT, folder, name,
            options)) == 0
    end
    local function bytes_of(name)
        local file = assert(io.open(folder .. "/" .. name, "rb"))
        local bytes = file:read("*a")
        file:close()
        return bytes
    end
    local layers = { input = { 3 }, { "dense", "d", 2 } }
    for name, case in pairs({ f32 = { "", 1e-6 }, i8 = { "--int8 all", 0.02 } }) do
        local options = ("--tensors '%s/w.json' --params '%s/p.json' %s"):format(folder, folder, case[1])
        assert_eq(make(options, name), true, name)
        assert_eq(make(options, name), false, "never over another file")
        make(options, name .. "2")
        assert_eq(bytes_of(name), bytes_of(name .. "2"))
        local params = assert(models.read(bytes_of(name)))
        assert_eq({ params.weights_version, params.credits, params.params }, { 7, { "Zoë" }, { rate = 0.1 } })
        local out = assert(nn.new(layers, params.tensors)):run({ [0] = 1, 2, 4 })
        assert_near(out[0], -0.375, case[2], name)
        assert_near(out[1], 5, case[2] * 2, name)
    end
    for name, text in pairs({ nan = '{"a": [NaN]}', ragged = '{"a": [[1], [1, 2]]}', large = '{"a": [1e39]}',
        text = '{"a": ["1"]}' }) do
        write(folder .. "/w.json", text)
        assert_eq(make(("--tensors '%s/w.json'"):format(folder), "bad"), false, name)
    end
end

return spec
