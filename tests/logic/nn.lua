-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The forward pass of small nets.
local ffi = require("ffi")
local nn = require("readingprofile_nn")

local spec = {}

local function numbers(...)
    local list = { ... }
    local array = ffi.new("float[?]", #list)
    for i, value in ipairs(list) do array[i - 1] = value end
    return array
end

local function list(array, count)
    local out = {}
    for i = 1, count do out[i] = array[i - 1] end
    return out
end

-- Numbers that look random and are the same every time.
local function noise(count, seed, as_int8)
    local array = ffi.new(as_int8 and "int8_t[?]" or "float[?]", count)
    for i = 0, count - 1 do
        seed = (seed * 1103515245 % 2 ^ 31 + 12345) % 2 ^ 31
        array[i] = as_int8 and seed % 255 - 127 or seed / 2 ^ 30 - 1
    end
    return array
end

-- Tensors for a net, some int8, by asking for the shapes that `layers` states.
local function tensors_of(shapes)
    local tensors, seed = {}, 7
    for name, shape in pairs(shapes) do
        local count = 1
        for _, n in ipairs(shape) do count = count * n end
        seed = #name * 31 + count
        local as_int8 = count % 2 == 0
        tensors[name] = { shape = shape, data = noise(count, seed, as_int8), scale = as_int8 and 1 / 127 or nil }
    end
    return tensors
end

function spec.numbers_worked_out_by_hand()
    -- 3 x 3 picture. Kernel { 1 2 / 3 4 }, plus 10.
    local picture = numbers(1, 2, 3, 4, 5, 6, 7, 8, 9)
    local kernel = { shape = { 1, 1, 2, 2 }, data = numbers(1, 2, 3, 4) }
    local bias = { shape = { 1 }, data = numbers(10) }
    for name, case in pairs({
        plain = { { size = 2 }, { 47, 57, 77, 87 } },
        -- Zeros all around, every second place: the corners of the padded picture.
        stride_and_pad = { { size = 2, stride = 2, pad = 1 }, { 14, 28, 46, 87 } },
    }) do
        local layer = case[1]
        layer[1], layer[2], layer[3] = "conv", "c", 1
        local net = assert(nn.new({ input = { 1, 3, 3 }, layer }, { c_weight = kernel, c_bias = bias }))
        assert_eq(list(net:run(picture), 4), case[2], name)
    end

    for name, case in pairs({
        maxpool = { { { "maxpool", size = 2, stride = 1 } }, { 5, 6, 8, 9 } },
        avgpool = { { { "avgpool", size = 2, stride = 1 } }, { 3, 4, 6, 7 } },
        an_edge_is_left_out = { { { "maxpool", size = 2 } }, { 5 } },
        dense_int8 = { { { "dense", "d", 2, bias = false } }, { 0.5, -4.5 },
            { d_weight = { shape = { 2, 9 }, scale = 0.5,
                data = ffi.new("int8_t[18]", { 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -1 }) } } },
        relu_and_sigmoid = { { { "dense", "d", 2, bias = false }, { "relu" }, { "sigmoid" } }, { 0.5, 0.5 },
            { d_weight = { shape = { 2, 9 }, data = numbers(-1, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0) } } },
    }) do
        local layers = case[1]
        layers.input = { 1, 3, 3 }
        local net = assert(nn.new(layers, case[3] or {}))
        assert_eq(list(net:run(picture), #case[2]), case[2], name)
    end
end

-- The textbook way: one output at a time, everything outside the picture is 0.
local function slow_conv(x, c, h, w, weight, bias, out, k, stride, pad)
    local y, n = {}, 0
    local function real(t, i) return t.data[i] * (t.scale or 1) end
    for o = 0, out - 1 do
        for row = -pad, h + pad - k, stride do
            for column = -pad, w + pad - k, stride do
                local sum = real(bias, o)
                for i = 0, c - 1 do
                    for ky = 0, k - 1 do
                        for kx = 0, k - 1 do
                            local r, s = row + ky, column + kx
                            if r >= 0 and r < h and s >= 0 and s < w then
                                sum = sum + real(weight, ((o * c + i) * k + ky) * k + kx) * x[(i * h + r) * w + s]
                            end
                        end
                    end
                end
                y[n], n = sum, n + 1
            end
        end
    end
    return y, n
end

function spec.a_conv_of_any_size_is_the_textbook_one()
    for _, case in ipairs({ { 1, 16, 16, 8, 3, 2, 1 }, { 3, 7, 11, 5, 4, 3, 2 }, { 2, 5, 4, 3, 5, 1, 4 },
        { 4, 9, 9, 2, 1, 1, 0 }, { 2, 3, 12, 6, 2, 5, 1 } }) do
        local c, h, w, out, k, stride, pad = unpack(case)
        local tensors = tensors_of({ c1_weight = { out, c, k, k }, c1_bias = { out } })
        local net = assert(nn.new({ input = { c, h, w },
            { "conv", "c1", out, size = k, stride = stride, pad = pad } }, tensors))
        local x = noise(c * h * w, 5)
        local want, count = slow_conv(x, c, h, w, tensors.c1_weight, tensors.c1_bias, out, k, stride, pad)
        assert_eq(net.info.outputs, count)
        local got = net:run(x)
        for i = 0, count - 1 do assert_near(got[i], want[i], 1e-4) end
    end
end

local GRID = { input = { 1, 16, 16 }, { "conv", "c1", 8, size = 3, stride = 2, pad = 1 }, { "relu" },
    { "maxpool", size = 2 }, { "conv", "c2", 12, size = 3 }, { "relu" }, { "avgpool", size = 2 },
    { "dense", "d1", 10 }, { "relu" }, { "dense", "d2", 3 }, { "sigmoid" } }
local GRID_SHAPES = { c1_weight = { 8, 1, 3, 3 }, c1_bias = { 8 }, c2_weight = { 12, 8, 3, 3 }, c2_bias = { 12 },
    d1_weight = { 10, 12 }, d1_bias = { 10 }, d2_weight = { 3, 10 }, d2_bias = { 3 } }

function spec.in_slices_of_any_size_the_answer_is_the_same()
    local net = assert(nn.new(GRID, tensors_of(GRID_SHAPES)))
    local x = noise(256, 3)
    local want = list(net:run(x), 3)
    assert_eq(net.info.multiplications, 8 * 9 * 64 + 12 * 8 * 9 * 4 + 120 + 30)
    for _, budget in ipairs({ 1, 100, 777, 5000, 1e9 }) do
        assert_eq(net:start(x), true)
        local steps = 1
        assert_eq(net:result(), nil, "nothing before the end")
        while not net:step(budget) do steps = steps + 1 end
        assert_eq(list(net:result(), 3), want, "budget " .. budget)
        if budget == 777 then assert_eq(steps > 5 and steps < 30, true, "steps " .. steps) end
    end
    -- Broken off half way and begun again with another picture, then the first one.
    net:start(noise(256, 99))
    net:step(3000)
    assert_eq(list(net:run(x), 3), want)
end

function spec.what_does_not_fit_is_refused()
    local function changed(name, tensor)
        local tensors = tensors_of(GRID_SHAPES)
        tensors[name] = tensor
        return tensors
    end
    local data = noise(200, 1)
    for name, tensors in pairs({
        ["a wrong shape"] = changed("d1_weight", { shape = { 12, 10 }, data = data }),
        ["a missing dimension"] = changed("d1_weight", { shape = { 120 }, data = data }),
        ["no data"] = changed("d1_bias", { shape = { 10 } }),
        ["no tensor"] = changed("d1_bias", 5),
        ["one too many"] = changed("other", { shape = { 1 }, data = data }),
        ["a scale of 0"] = changed("d1_bias", { shape = { 10 }, data = data, scale = 0 }),
        ["none at all"] = {},
    }) do
        assert_eq(nn.check(GRID, tensors), nil, name)
        assert_eq(nn.new(GRID, tensors), nil, name)
    end
    for name, layers in pairs({
        ["no input"] = {}, ["no layers"] = { input = { 4 } }, ["unknown"] = { input = { 4 }, { "load" } },
        ["a conv without rows"] = { input = { 4 }, { "maxpool", size = 2 } },
        ["a kernel larger than the picture"] = { input = { 1, 2, 2 }, { "maxpool", size = 3 } },
        ["stride 0"] = { input = { 1, 2, 2 }, { "maxpool", size = 2, stride = 0 } },
        ["endless"] = { input = { math.huge }, { "relu" } }, ["half"] = { input = { 1.5 }, { "relu" } },
    }) do
        assert_eq(nn.check(layers, {}), nil, name)
    end

    local net = assert(nn.new(GRID, tensors_of(GRID_SHAPES)))
    for name, value in pairs({ ["not a number"] = 0 / 0, endless = -math.huge, missing = false }) do
        local x = {}
        for i = 0, 255 do x[i] = 1 end
        x[200] = value or nil
        assert_eq(net:start(x), nil, name)
        assert_eq(net:step(), true, "nothing to do")
        assert_eq(net:result(), nil)
    end
    -- Weights within a float whose product isn't.
    net = assert(nn.new({ input = { 1 }, { "dense", "d", 1, bias = false } },
        { d_weight = { shape = { 1, 1 }, data = numbers(3e38) } }))
    assert_eq(net:run({ [0] = 100 }), nil)
end

return spec
