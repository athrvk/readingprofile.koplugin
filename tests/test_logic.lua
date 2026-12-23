-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Runner for the pure-logic specs. Needs nothing but LuaJIT.

    luajit tests/test_logic.lua                  every tests/logic/*.lua
    luajit tests/test_logic.lua eta speedmodel   only these specs
    luajit tests/test_logic.lua path/to/spec.lua a spec kept somewhere else

A spec returns a table of named test functions. It can use the globals
assert_eq, assert_near, assert_error, each_case and TEST_ROOT (the repository folder).
Exit code: 0 when everything passed, 1 otherwise.

tests/test_plugin.lua loads this file too, to share the harness.
]]

local harness = {}

local function show(v, depth)
    depth = depth or 0
    if type(v) == "string" then return string.format("%q", v) end
    if type(v) ~= "table" then return tostring(v) end
    if depth > 3 then return "{...}" end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
        if type(a) == type(b) and (type(a) == "number" or type(a) == "string") then return a < b end
        return tostring(a) < tostring(b)
    end)
    local out = {}
    for i, k in ipairs(keys) do
        if i > 20 then out[i] = "..." break end
        out[i] = tostring(k) .. "=" .. show(v[k], depth + 1)
    end
    return "{" .. table.concat(out, ", ") .. "}"
end

-- Tables are compared by content. 1 and "1" differ. NaN equals NaN.
local function same(a, b)
    if a == b then return true end
    if a ~= a and b ~= b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    for k, v in pairs(a) do
        if not same(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

local function fail(msg, text)
    error((msg and (msg .. ": ") or "") .. text, 3)
end

function harness.assert_eq(got, want, msg)
    if not same(got, want) then
        fail(msg, "got " .. show(got) .. ", want " .. show(want))
    end
end

function harness.assert_near(got, want, tolerance, msg)
    if type(got) ~= "number" or not (math.abs(got - want) <= tolerance) then
        fail(msg, "got " .. show(got) .. ", want " .. show(want) .. " +/- " .. show(tolerance))
    end
end

-- Passes when fn raises. With `pattern`, the message must match it too.
function harness.assert_error(fn, pattern, msg)
    local ok, err = pcall(fn)
    if ok then fail(msg, "expected an error, got none") end
    if pattern and not tostring(err):find(pattern) then
        fail(msg, "error " .. show(tostring(err)) .. " does not match " .. show(pattern))
    end
end

-- One rule, many cases: all rows run, and the error names every bad one. A row is
-- data, its first field says what is special about it.
--   each_case({ { "short", 1, 2 }, { "long", 3, 4 } }, function(row) ... end)
function harness.each_case(rows, check)
    if #rows == 0 then fail(nil, "a table without rows") end
    local bad = {}
    for _, row in ipairs(rows) do
        local ok, err = pcall(check, row)
        if not ok then bad[#bad + 1] = "[" .. tostring(row[1]) .. "] " .. tostring(err) end
    end
    if #bad > 0 then
        error(#bad .. " of " .. #rows .. " rows:\n     " .. table.concat(bad, "\n     "), 0)
    end
end

local function specs_in(dir)
    local files = {}
    local pipe = io.popen("ls '" .. dir .. "' 2>/dev/null")
    for name in pipe:lines() do
        if name:match("%.lua$") then files[#files + 1] = dir .. "/" .. name end
    end
    pipe:close()
    table.sort(files)
    return files
end

-- Runs the specs and returns the exit code.
function harness.run(root, kind, names)
    package.path = root .. "/?.lua;" .. package.path
    rawset(_G, "TEST_ROOT", root)
    for _, name in ipairs({ "assert_eq", "assert_near", "assert_error", "each_case" }) do
        rawset(_G, name, harness[name])
    end

    local files = {}
    for _, name in ipairs(names) do
        if name:find("/", 1, true) then
            files[#files + 1] = name
        else
            files[#files + 1] = root .. "/tests/" .. kind .. "/" .. name:gsub("%.lua$", "") .. ".lua"
        end
    end
    if #names == 0 then files = specs_in(root .. "/tests/" .. kind) end

    local limits = dofile(root .. "/tests/limits.lua")
    local passed, failed = 0, 0
    local function failure(where, err)
        failed = failed + 1
        print("FAIL " .. where .. "\n     " .. tostring(err))
    end

    for _, file in ipairs(files) do
        local label = file:match("([^/]+)%.lua$") or file
        -- Every spec gets fresh copies of the plugin's modules.
        for name in pairs(package.loaded) do
            if type(name) == "string" and name:match("^readingprofile_") then
                package.loaded[name] = nil
            end
        end
        local spec, err
        local chunk, load_err = loadfile(file)
        if chunk then
            local ok, result = xpcall(chunk, debug.traceback)
            if not ok then
                err = result
            elseif type(result) ~= "table" or next(result) == nil then
                err = "a spec must return a table with at least one test function"
            else
                spec = result
            end
        else
            err = load_err
        end
        if not spec then
            failure(label .. " (did not load)", err)
        else
            local tests = {}
            for name in pairs(spec) do tests[#tests + 1] = name end
            table.sort(tests, function(a, b) return tostring(a) < tostring(b) end)
            local most = limits[kind .. "/" .. label] or limits.most
            if #tests > most then
                failure(label, #tests .. " tests, at most " .. most .. ". Put cases of one rule into one table: tests/README.md")
            end
            for _, name in ipairs(tests) do
                local where = label .. ": " .. tostring(name)
                if type(spec[name]) ~= "function" then
                    failure(where, "not a function")
                else
                    local ok, test_err = xpcall(spec[name], debug.traceback)
                    if ok then passed = passed + 1 else failure(where, test_err) end
                end
            end
        end
    end

    if #files == 0 then failure(kind, "no spec files found") end
    print(string.format("%s: %d passed, %d failed, %d spec files", kind, passed, failed, #files))
    return failed == 0 and 0 or 1
end

if ... == "harness" then return harness end

local root = arg[0]:match("^(.*)/tests/[^/]+$") or (arg[0]:match("^tests/") and ".") or ".."
os.exit(harness.run(root, "logic", { ... }))
