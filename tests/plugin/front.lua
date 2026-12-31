-- SPDX-License-Identifier: AGPL-3.0-or-later
-- A book with a title page, thanks and a note before its first chapter: none of these is one.
local DataStorage = require("datastorage")
local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

return {
    ["the line counts pages to the text, then names a part a part, and only chapters count as chapters"] = function()
        reader.start_plugin(false, function()
            -- A reader whose speed is known: a fifth of a second for a word.
            package.loaded["readingprofile_speedmodel"] = { NAME = "speed", VERSION = "speed-test", new = function()
                return { set_language = function() end, expected_page_s = function() return 30 end, learning = function() return false end,
                    update = function() end, state = function() return { model_version = "speed-test" } end,
                    predict = function(_, _, words)
                        words = words or 0
                        return { mid_s = words / 5, low_s = words / 6, high_s = words / 4 }
                    end }
            end }
        end)
        G_reader_settings:saveSetting("readingprofile", { line_hint = true, line_no_page = true, installed = true, opening = false,
            line = "page" })
        local ui = reader.open_new(books.path(DataStorage:getDataDir(), "front"))
        local function settle() for _ = 1, 30 do reader.run_timers(1) end end
        local display, first = ui.readingprofile.display, {}
        settle()
        for _, item in ipairs(ui.toc.toc) do first[item.title] = item.page end
        local function at(page)
            -- A page jumped to is counted first; its time is said from the next visit on.
            for _, to in ipairs({ page, 1, page }) do
                require("ui/uimanager"):broadcastEvent(require("ui/event"):new("GotoPage", to))
                settle()
            end
            return display.text or ""
        end
        local note, story, one = first["Note from the author"], first["Before the Tide"], first["CHAPTER 1: Ropes"]
        local function live(page)
            at(page)
            local now = require("readingprofile_profile").live(ui, 1)
            return { now.chapter_no, #now.chapter_pages }
        end
        assert_eq(at(first["Copyright"]), "The book begins in " .. note - first["Copyright"] .. " pages")
        assert_eq({ ui.readingprofile.recorder.view.patch.chapter_pages_left, display:chapter_left() }, {})
        assert_eq(at(first["The Harbour Cycle"]), "", "the last of them")
        for page, want in pairs({ [note] = "in this part", [story] = "in chapter", [one] = "in chapter",
            [first["Acknowledgments"]] = "in this part" }) do
            local text = at(page)
            assert_eq(text:find("left " .. want, 1, true) ~= nil or text, true, "page " .. page)
        end
        assert_eq(at(story - 1), "Last page of this part")
        assert_eq({ live(1), live(note), live(story), live(one) }, { { 0, 3 }, { 0, 3 }, { 1, 3 }, { 2, 3 } })
        reader.close()
        for _, row in ipairs(reader.stop_plugin().prediction) do
            assert_eq((row.shown_text or ""):find("begins", 1, true), nil)
        end
    end,
}
