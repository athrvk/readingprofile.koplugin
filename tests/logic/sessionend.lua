-- SPDX-License-Identifier: AGPL-3.0-or-later
local sessionend = require("readingprofile_sessionend")

-- Readers by the minutes of their usual sittings, repeated.
local READERS = {
    commuter = { 22, 25, 20, 24 }, weekend = { 150, 120, 180 }, bedtime = { 35, 30, 45 }, peeker = { 3, 5, 4, 6 },
}

local function reader(name, times)
    local m = sessionend.new()
    for i = 1, times do
        m:update({ elapsed_s = READERS[name][(i - 1) % #READERS[name] + 1] * 60 })
    end
    return m
end

local function ask(m, elapsed_min, left_min)
    return m:predict({ elapsed_s = elapsed_min * 60, left_s = left_min * 60 })
end

return {
    ["farther chapter ends are less likely reached"] = function()
        for name in pairs(READERS) do
            for _, sittings in ipairs({ 0, 3, 40 }) do
                local m, before = reader(name, sittings), 0
                for _, left in ipairs({ 0, 1, 5, 15, 30, 60, 240, 1000 }) do
                    local p = ask(m, 10, left)
                    assert_eq(p >= before and p >= 0.01 and p <= 0.99, true, name .. " " .. left)
                    before = p
                end
            end
        end
    end,

    ["it learns the reader"] = function()
        local new = ask(sessionend.new(), 0, 25)
        assert_eq(new > 0.3 and new < 0.7, true)
        for name, likely in pairs({ commuter = true, bedtime = false, weekend = false, peeker = true }) do
            local p = ask(reader(name, 30), 0, name == "bedtime" and 15 or 40)
            assert_eq(p > 0.5, likely, name)
        end
    end,

    ["time already read counts"] = function()
        local m = reader("commuter", 30)
        assert_eq(ask(m, 20, 10) > ask(m, 2, 10) + 0.2, true)
        -- Who is still there after an hour isn't about to stop because others would have.
        assert_eq(ask(m, 60, 5) < 0.5, true)
    end,

    ["old sittings are forgotten"] = function()
        local m = reader("weekend", 60)
        for _ = 1, 60 do m:update({ elapsed_s = 300 }) end
        assert_eq(#m:state().lengths, 60)
        assert_eq(ask(m, 0, 60) > 0.9, true)
    end,

    ["the state comes back, a broken one doesn't"] = function()
        local m = reader("bedtime", 7)
        local again, discarded = sessionend.new(m:state())
        assert_eq(discarded, false)
        assert_eq(again:state(), m:state())
        assert_eq(select(2, sessionend.new(nil)), false)
        for _, change in ipairs({
            function(s) s.model_version = "x" end, function(s) s.weights_version = 2 end,
            function(s) s.lengths = 5 end, function(s) s.lengths[3] = "x" end, function(s) s.lengths[2] = 0 / 0 end,
            function(s) s.lengths[2] = -1 end, function(s) s.lengths.extra = 5 end,
            function(s) for i = 1, 61 do s.lengths[i] = 60 end end,
        }) do
            local state = m:state()
            change(state)
            assert_eq(select(2, sessionend.new(state)), true)
        end
        for _, params in ipairs({ 5, {}, { model = "speed" }, { model = "sessionend", weights_version = 1, params = {} },
            { model = "sessionend", weights_version = 1, params = { nonsense = 1 } } }) do
            assert_eq(sessionend.check(params), nil)
        end
    end,

    ["broken input is no answer and teaches nothing"] = function()
        local m, nan = reader("commuter", 5), 0 / 0
        local before = m:state()
        for _, bad in ipairs({ false, "x", {}, { elapsed_s = nan, left_s = 5 }, { elapsed_s = -1, left_s = 5 },
            { elapsed_s = math.huge, left_s = 5 }, { elapsed_s = "60", left_s = 5 } }) do
            m:update(bad)
            assert_eq(m:predict(bad), nil)
        end
        assert_eq(m:predict({ elapsed_s = 60, left_s = nan }), nil)
        -- So long that nobody ever read on: still an answer.
        assert_eq(m:predict({ elapsed_s = 86400, left_s = 1e9 }), 0.99)
        assert_eq(m:state(), before)
    end,
}
