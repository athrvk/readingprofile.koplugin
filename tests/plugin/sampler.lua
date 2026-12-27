-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The size of a book from a few of its pages: how near it comes, and when nothing is counted.
local DataStorage = require("datastorage")
local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()

-- Opens a book and samples it. prepare(ui, sampler) runs before that.
local function sampled(name, prepare)
    reader.start_plugin()
    G_reader_settings:saveSetting("readingprofile", { line_hint = true, installed = true, opening = false })
    local ui = reader.open_new(books.path(DIR, name))
    local sampler = require("readingprofile_sampler").new(ui, ui.readingprofile.recorder)
    -- Whether it takes long depends on what else is running, so only one row asks.
    sampler.is_slow = function() return false end
    if prepare then prepare(ui, sampler) end
    sampler:start()
    for _ = 1, 150 do reader.run_timers(1.1) end
    return ui, sampler
end

return {
    ["the size of the story is near the count of all its pages, without the notes behind it"] = function()
        each_case({ { "chapters, notes, an index", "novel" }, { "a hidden part", "hidden_inside" } }, function(row)
            local ui, sampler = sampled(row[2])
            local doc, items = ui.document, ui.toc.toc
            local size = require("readingprofile_fit").size(sampler:sample())
            local last = (require("readingprofile_backmatter").page(items) or doc:getPageCount() + 1) - 1
            local all, predictor = 0, ui.readingprofile.display.predictor
            for page = 1, math.min(last, doc:getPageCount() - 1) do
                if doc:getPageFlow(page) == 0 then all = all + predictor:count_page(page, "en") end
            end
            assert_near(size.units / all, 1, 0.1)
            reader.stop_plugin()
        end)
    end,

    ["the pages counted are no part of what the chapter's time is made of"] = function()
        local ui, sampler = sampled("novel")
        local units, far = ui.readingprofile.display.predictor.units, 0
        for page in pairs(units) do if page > ui.document:getPageCount() / 2 then far = far + 1 end end
        assert_eq({ #sampler:sample().sizes > 20, far }, { true, 0 })
        reader.stop_plugin()
    end,

    ["nothing is counted where it can't be, or would be in the way"] = function()
        each_case({
            { "a PDF", "pdf" },
            { "a page that scrolls", "novel", function(ui) ui.view.view_mode = "scroll" end },
            { "laid out in parts", "novel", function(ui) ui.document.getPartialRerenderingsCount = function() return 1 end end },
            { "the chapter isn't counted yet", "novel", function(ui)
                local predictor = ui.readingprofile.display.predictor
                local chain = predictor.chain
                predictor.chain = function(...)
                    local found = chain(...)
                    found.suffix = nil
                    return found
                end
            end, true },
            { "asleep", "novel", function(ui) ui.readingprofile.recorder.asleep_at = 1 end },
            { "it takes long here", "novel", function(_ui, sampler)
                sampler.is_slow = nil
                local count = sampler.count
                sampler.count = function(...)
                    reader.spend(80)
                    return count(...)
                end
            end },
        }, function(row)
            local _, sampler = sampled(row[2], row[3])
            assert_eq({ sampler:sample(), sampler:is_working() }, { nil, row[4] or false })
            reader.stop_plugin()
        end)
    end,

    ["other letters have other pages: they are counted anew"] = function()
        local ui, sampler = sampled("novel")
        local before = sampler:sample()
        ui.readingprofile.recorder.signature = "another"
        sampler:turned()
        assert_eq(sampler:sample(), nil)
        for _ = 1, 100 do reader.run_timers(1.1) end
        assert_eq({ sampler:sample() ~= nil, sampler:sample() ~= before }, { true, true })
        reader.stop_plugin()
    end,
}
