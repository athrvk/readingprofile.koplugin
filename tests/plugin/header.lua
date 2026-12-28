-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The chapter line in KOReader's top bar, which its renderer draws with the page.
local DataStorage = require("datastorage")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")
local UIManager = require("ui/uimanager")

local DIR = DataStorage:getDataDir() .. "/header"

local function settle() for _ = 1, 30 do reader.run_timers(1) end end

local function start(place)
    reader.start_plugin()
    G_reader_settings:saveSetting("readingprofile", { line = place, installed = true, opening = false })
end

-- What the top bar was told last, and what it is told from now on.
local function listen(ui)
    local told = {}
    local real = ui.document.setPageInfoOverride
    ui.document.setPageInfoOverride = function(self, text)
        told.text = text:gsub("\u{00A0}", " ")
        return real(self, text)
    end
    return told
end

local function open(file, is_on)
    G_reader_settings:saveSetting("copt_status_line", is_on and 0 or 1)
    local ui = reader.open_new(file)
    assert_eq(not ui.rolling or ui.document.configurable.status_line == (is_on and 0 or 1), true)
    return ui, listen(ui)
end

local function message()
    local window = UIManager:getTopmostVisibleWidget()
    return window and window.text and tostring(window.text) or ""
end

return {
    ["the line is in the top bar on every page, and gone when it moves elsewhere"] = function()
        local file = DIR .. ".epub"
        books.novel(file)
        start("header")
        local ui, told = open(file, true)
        for _ = 1, 3 do
            reader.wait(40)
            reader.swipe("west")
            settle()
        end
        local line = ui.readingprofile.display
        assert_eq(line.text ~= nil, true)
        assert_eq(told.text and told.text:find(line.text, 1, true) ~= nil, true, tostring(told.text) .. " / " .. line.text)
        assert_eq({ line:is_visible(), line:obstacle() }, { true })
        assert_eq(#ui.crelistener.additional_header_content, 1)
        ui.view.footer:onUpdateFooter()
        assert_eq((ui.view.footer.footer_text.text or ""):find(line.text, 1, true), nil, "only there")

        reader.input(function() ui.readingprofile:setPlace("page") end)
        assert_eq({ #ui.crelistener.additional_header_content, told.text:find(line.text, 1, true) }, { 0 })
        reader.input(function() ui.readingprofile:setPlace("header") end)
        assert_eq(told.text:find(line.text, 1, true) ~= nil, true, "and back")
        reader.input(function() ui.readingprofile:switch(false) end)
        assert_eq(#ui.crelistener.additional_header_content, 0, "recording off")
        G_reader_settings:delSetting("copt_status_line")
        reader.stop_plugin()
    end,

    ["where there is no top bar it says so when it is chosen"] = function()
        local novel, pdf = DIR .. "2.epub", DIR .. ".pdf"
        books.novel(novel)
        books.pdf(pdf)
        each_case({
            { "the bar is off", novel, false },
            { "a PDF", pdf, false },
        }, function(case)
            start("page")
            local ui = open(case[2], case[3])
            settle()
            reader.input(function() ui.readingprofile:setPlace("header") end)
            settle()
            assert_eq(message():find("top bar", 1, true) ~= nil, true, message())
            assert_eq(ui.readingprofile.display:is_visible(), false)
            reader.stop_plugin()
        end)
    end,
}
