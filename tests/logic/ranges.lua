-- SPDX-License-Identifier: AGPL-3.0-or-later
local ranges = require("readingprofile_ranges")

local function generator(seed)
    return function()
        seed = seed * 48271 % 2147483647
        return seed / 2147483647
    end
end

-- { reader, spread of the truth as a logarithm, how far it is off }. The model always says 1.35 times either way.
local READERS = {
    { "as the model thinks", 0.23, 0 },
    { "very even", 0.08, 0 },
    { "many pauses", 0.5, 0 },
    { "slower than the model thinks", 0.2, 0.15 },
    { "faster than the model thinks", 0.2, -0.15 },
}

return {
    ["80 % holds for every reader and length"] = function()
        for n, reader in ipairs(READERS) do
            local m, random = ranges.new(), generator(n)
            local inside, all, now = {}, {}, 0
            for i = 1, 3000 do
                local horizon_s = ({ 300, 900, 1800, 3600 })[1 + i % 4]
                local real_s = horizon_s * math.exp(reader[3] + reader[2] * math.sqrt(-2 * math.log(random()))
                    * math.cos(2 * math.pi * random()))
                local low, high = m:fit(horizon_s, horizon_s / 1.35, horizon_s * 1.35)
                assert(low <= horizon_s and horizon_s <= high)
                if i > 600 then
                    all[horizon_s] = (all[horizon_s] or 0) + 1
                    if real_s >= low and real_s <= high then inside[horizon_s] = (inside[horizon_s] or 0) + 1 end
                    now = now + 1
                end
                m:update(horizon_s, horizon_s / 1.35, horizon_s, horizon_s * 1.35, real_s)
            end
            for horizon_s, count in pairs(all) do
                assert_near(inside[horizon_s] / count, 0.8, 0.06, reader[1] .. ", " .. horizon_s .. " s")
            end
        end
    end,

    ["questions: when the place was reached"] = function()
        local function answer(units) return { mid_s = units, low_s = units / 1.3, high_s = units * 1.3 } end
        -- Pages of 100 words in a book of 1,000 pages.
        local function page(number, seconds, changes)
            local row = { book_id = 7, page = number, page_count = 1000, progress = (number - 1) / 1000,
                total_s = seconds, words = 100, cjk_chars = 0, entered_by = "forward", left_by = "forward" }
            for name, value in pairs(changes or {}) do row[name] = value end
            return row
        end
        -- One second a unit: the places are 300, 900, 1,800 and 3,600 units away.
        -- steps = { { row, units, has_ended } ... }; real_s = when the first place was reached, or false
        local cases = {
            { "page by page", { { page(1, 90), 100 }, { page(2, 110), 100 }, { page(3, 120), 100 } }, 320 },
            { "in the middle of a page", { { page(1, 90), 100 }, { page(2, 50), 50 }, { page(3, 160), 200 } }, 260 },
            { "a menu, a picture", { { page(1, 90), 100 }, { page(2, 30, { left_by = "rerender" }) },
                { page(3, 9, { words = 0 }) }, { page(4, 200), 200 } }, 329 },
            { "a look back, and forward again", { { page(1, 100), 100 }, { page(2, 100), 100 },
                { page(3, 5, { left_by = "back" }) }, { page(2, 20, { entered_by = "back" }) },
                { page(3, 100), 100 } }, 325 },
            { "a page read again adds time, not text", { { page(1, 100), 100 }, { page(2, 100), 100 },
                { page(1, 60), 100 }, { page(2, 60), 100 }, { page(3, 100), 100 } }, 420 },
            { "two pages in view", { { page(1, 200), 200 }, { page(3, 200), 200 } }, 300 },
            { "a page flipped past", { { page(1, 100), 100 }, { page(2, 1) }, { page(3, 100), 100 } }, false },
            { "a jump ahead", { { page(1, 100), 100 }, { page(40, 300), 300 } }, false },
            { "another book", { { page(1, 100), 100 }, { page(9, 300, { book_id = 8 }), 300 } }, false },
            { "asleep", { { page(1, 100), 100 }, { page(2, 900), 100, true }, { page(3, 100), 300 } }, false },
            { "no time", { { page(1, 100), 100 }, { page(2, 0 / 0), 100 }, { page(3, 100), 300 } }, false },
        }
        for _, case in ipairs(cases) do
            local m, real_s = ranges.new(), false
            m:ask(7, 1, answer)
            for _, step in ipairs(case[2]) do
                for _, one in ipairs(m:passed(unpack(step, 1, 3))) do
                    if one.horizon_s == 300 then
                        assert_eq(one.answer, answer(300))
                        real_s = one.real_s
                    end
                end
            end
            assert_eq(real_s, case[3], case[1])
        end
    end,

    ["the state comes back, and a broken one doesn't"] = function()
        local m = ranges.new()
        for _ = 1, 50 do m:update(900, 800, 900, 1000, 1500) end
        local again, discarded = ranges.new(m:state())
        assert_eq(discarded, false)
        assert_eq({ again:fit(900, 800, 1000) }, { m:fit(900, 800, 1000) })
        for _, breaks in ipairs({ function(s) s.model_version = "ranges-0" end, function(s) s.low = nil end,
            function(s) s.high[2] = 0 / 0 end, function(s) s.low[4] = 9 end, function(s) s.count[1] = "3" end,
            function(s) s.count[3] = nil end }) do
            local state = m:state()
            breaks(state)
            again, discarded = ranges.new(state)
            assert_eq(discarded, true)
            assert_eq(again:state(), ranges.new():state())
        end
        assert_eq(select(2, ranges.new(3)), true)
        assert_eq(ranges.check({}), nil)
    end,

    ["broken input changes nothing"] = function()
        local m = ranges.new()
        local before = m:state()
        for _, bad in ipairs({ 0 / 0, math.huge, -1, "x", false }) do
            m:update(bad, 200, 300, 400, 300)
            m:update(300, bad, 300, 400, 300)
            m:update(300, 200, bad, 400, 300)
            m:update(300, 200, 300, bad, 300)
            m:update(300, 200, 300, 400, bad)
            m:ask(1, bad, error)
            m:ask(1, 1, function() return { mid_s = bad, low_s = 1, high_s = 2 } end)
            m:passed(bad, 100)
            m:passed({ book_id = 1, total_s = bad, progress = bad, page_count = bad }, bad)
        end
        m:update(300, 400, 300, 200, 300)
        m:ask(1, 1, function() return nil end)
        assert_eq(m:state(), before)
        assert_eq({ m:fit(0, 0, 0) }, { 0, 0 })
        assert_eq({ m:fit(300, nil, nil) }, {})
    end,
}
