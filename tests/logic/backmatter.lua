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
}
