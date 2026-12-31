-- SPDX-License-Identifier: AGPL-3.0-or-later
local backmatter = require("readingprofile_backmatter")

return {
    ["where the story ends, by the last titles of the first level"] = function()
        -- { what, titles, number of the first one behind the story }. One a page; "-" begins a deeper level.
        each_case({
            { "a usual book", { "One", "Two", "Notes", "Index" }, 3 },
            { "nothing behind it", { "One", "Two" } }, { "no list", {} }, { "nothing but that", { "Notes", "Index" } },
            { "an epilogue belongs to the story", { "One", "Epilogue", "Acknowledgments", "About the Author" }, 3 },
            { "so do these", { "One", "Afterword", "Appendix B", "Author's Note", "Historical Note" } },
            { "only the last run", { "One", "Notes", "Two", "Index" }, 4 },
            { "a story behind the notes", { "One", "Notes", "Epilogue" } },
            { "what lies deeper goes with its chapter", { "One", "-Notes", "Notes", "-To One", "-To Two" }, 3 },
            { "notes of the last chapter", { "One", "Two", "-Notes" } },
            { "chapters that sound like it", { "One", "Notes from the Harbour" } }, { "", { "One", "The Index" } },
            { "", { "One", "Sources of Joy" } }, { "", { "One", "About the Authority" } }, { "", { "One", "Dank und Sorge" } },
            { "an advertisement", { "One", "Also by Ada Example", "Excerpt from “Low Water”" }, 2 },
            { "capitals, numbers, stops", { "One", "12. NOTES", "[Index]", "GLOSSARY:" }, 2 },
            { "German", { "Eins", "ANMERKUNGEN", "Über die Autorin" }, 2 }, { "French", { "Un", "REFERENCES", "À propos de l’auteur" }, 2 },
            { "Spanish", { "Uno", "ÍNDICE", "Notas" }, 2 }, { "Greek", { "Α", "ΣΗΜΕΙΩΣΕΙΣ", "Ευρετήριο" }, 2 },
            { "Russian", { "Один", "ПРИМЕЧАНИЯ", "Содержание" }, 2 }, { "Polish", { "Raz", "PRZYPISY", "Źródła" }, 2 },
            { "Turkish", { "Bir", "TEŞEKKÜR", "İÇİNDEKİLER" }, 2 }, { "Hindi", { "एक", "टिप्पणियाँ", "शब्दावली" }, 2 },
            { "Ukrainian", { "Один", "Примітки", "Про автора" }, 2 }, { "Hungarian", { "Egy", "Jegyzetek", "A szerzőről" }, 2 },
            { "Arabic", { "الأول", "المراجع", "الفهرس" }, 2 }, { "Persian", { "باب هشتم", "نسخ بدل", "فهرست اسامی" }, 2 },
            { "Hebrew", { "א", "הערות:", "מפתח" }, 2 },
            { "a licence one level down, as the notes of a volume", { "One", "-Two", "-Notes", "-The Full Project Gutenberg License" }, 4 },
            { "a volunteers' edition", { "One", "Endnotes", "List of Illustrations", "Colophon", "Uncopyright" }, 2 },
            { "with a trade mark", { "One", "Notes", "THE FULL PROJECT GUTENBERG™ LICENSE" }, 2 },
            { "broken titles", { "One", "\255\128\195", "" } },
        }, function(row)
            local items = {}
            for i, title in ipairs(row[2]) do
                items[i] = { depth = title:sub(1, 1) == "-" and 2 or 1, title = title:gsub("^%-", ""), page = i }
            end
            assert_eq(backmatter.page(items), row[3])
        end)
        for _, items in ipairs({ "x", { { title = "One", page = 1 }, { title = 7 } }, { { page = 1 }, { title = "Notes" } },
            { 1 }, { { title = "One", page = 1 }, true },
            -- Would take minutes if it were looked at.
            { { title = "One", page = 1 }, { title = ("."):rep(3e5) .. "x", page = 2 } } }) do
            assert_eq(backmatter.page(items), nil)
        end
        assert_eq({ backmatter.share(81, 100), backmatter.share(41, 100), backmatter.share(nil, 100),
            backmatter.share(81, 0) }, { 0.8, 1, 1, 1 }, "a book of notes has no such end")
    end,

    ["what comes before the story: leafed through, or read like a preface"] = function()
        -- { what, pages of the book, contents, first page of the story, kinds of some pages, the book's title }. "-" as above.
        local trilogy = { { "Cover", 2 }, { "Praise for The Tide", 4 }, { "Title page", 8 }, { "Copyright", 9 }, { "Dedication", 11 },
            { "Contents", 13 }, { "Acknowledgements", 15 }, { "The Tide Trilogy", 18 }, { "Note from the author", 20 },
            { "Before the Beginning", 22 }, { "CHAPTER 1: Salt", 26 }, { "CHAPTER 2: Sand", 51 }, { "Glossary", 511 } }
        each_case({
            { "a series page between them", 520, trilogy, 22, { [1] = "skip 20", [18] = "skip 20", [21] = "part", [22] = "chapter",
                [510] = "chapter", [511] = "part" } },
            { "a long introduction", 300, { { "Copyright", 2 }, { "INTRODUCTION: The Road", 8 }, { "One", 60 }, { "Two", 90 } }, 60,
                { [2] = "skip 8", [59] = "part", [60] = "chapter" } },
            { "leafed through again", 300, { { "Preface", 2 }, { "Contents", 6 }, { "One", 9 } }, 9, { [5] = "part", [6] = "skip 9" } },
            { "nothing named", 300, { { "Prologue", 1 }, { "One", 9 }, { "Two", 40 } }, nil, { [1] = "chapter" } },
            { "the first chapter of a textbook", 300, { { "1. Introduction", 5 }, { "2. Loads", 40 } }, 5, { [4] = "skip 5", [5] = "chapter" } },
            { "", 300, { { "Introduction to Loads", 5 }, { "Arches", 40 } }, 5, { [5] = "chapter" } },
            { "a chapter that sounds like it", 300, { { "Title Page", 1 }, { "Notes from the Harbour", 3 }, { "Two", 40 } }, 3 },
            { "a chapter before it", 300, { { "One", 1 }, { "Author's Note", 9 }, { "Two", 11 } } },
            { "far into an anthology", 300, { { "One", 1 }, { "Dedication", 120 }, { "Two", 121 } } },
            { "chapters below parts", 300, { { "Copyright", 1 }, { "Preface", 3 }, { "Part One", 9 }, { "-1", 9 }, { "-Preface", 30 },
                { "Part Two", 90 } }, 9, { [30] = "chapter" } },
            { "chapters below the contents", 300, { { "Title Page", 1 }, { "Contents", 1 }, { "-I", 2 }, { "Second Epoch", 100 } } , 1 },
            { "short numbered chapters", 300, { { "I.", 1 }, { "II.", 3 }, { "Preface", 5 }, { "One", 9 } } },
            { "a title page by its name, behind pages without one", 148, { { "Ropes", 4 }, { "Translated by Ada Example", 4 }, { "I", 5 },
                { "II", 43 } }, 5, { [1] = "skip 5", [4] = "skip 5", [5] = "chapter" }, "The Ropes (Harbour Classics)" },
            { "written another way", 300, { { "Ropes: A History", 3 }, { "One", 5 }, { "Two", 40 } }, 5, {}, "Ropes - a history" },
            { "the story that gave the book its name", 300, { { "Ropes", 1 }, { "Nets", 40 } }, nil, {}, "Ropes" },
            { "a chapter that begins like it", 300, { { "I", 1 }, { "II", 3 }, { "III", 40 } }, nil, {}, "I, Rower" },
            { "chapters from the first page", 300, { { "One", 1 }, { "Two", 40 } } },
            { "a part of the story before the list", 300, { { "Two", 30 }, { "Three", 60 } } },
            { "nothing but that", 10, { { "Cover", 1 }, { "Preface", 2 } }, 2 },
            { "German", 300, { { "Widmung", 1 }, { "VORWORT", 3 }, { "Eins", 9 } }, 9, { [1] = "skip 3", [3] = "part" } },
            { "Hindi", 300, { { "समर्पण", 1 }, { "भूमिका", 3 }, { "एक", 9 } }, 9, { [1] = "skip 3", [3] = "part" } },
            { "Chinese", 300, { { "版权信息", 1 }, { "序言", 3 }, { "第一章", 9 } }, 9, { [1] = "skip 3", [3] = "part" } },
            { "no list", 300, {} }, { "a damaged one", 300, { { "Cover", 1 }, { 7 }, { "One", 3 } } },
        }, function(row)
            local items = {}
            for i, one in ipairs(row[3]) do
                local title = one[1]
                items[i] = { depth = type(title) == "string" and title:sub(1, 1) == "-" and 2 or 1, page = one[2],
                    title = type(title) == "string" and title:gsub("^%-", "") or title }
            end
            local parts = backmatter.parts(items, row[2], row[6])
            assert_eq(parts.story, row[4])
            for page, want in pairs(row[5] or {}) do
                local kind, stop = backmatter.at(parts, page)
                assert_eq(stop and kind .. " " .. stop or kind, want, "page " .. page)
            end
        end)
        assert_eq(backmatter.parts(nil, 10), { front = {} })
    end,
}
