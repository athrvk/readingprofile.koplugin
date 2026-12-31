-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Makes the made-up books of the tests. Everything in them is invented.
Needs KOReader's Lua environment (its zip writer).

    local make = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
    make.novel(path)      make.path("novel") says how the file is called

The shelf, as people have it:
    novel         8 long chapters of prose and talk, then notes and an index, a part of a series
    stories       9 short stories of very different length
    textbook      a cover, a preface, then chapters of 60 pages with figures, tables,
                  code and formulas, and notes outside the reading order
    poems         short lines, a new page for each, several in a cycle on one page
    nested        parts, chapters and sections, up to three of them on one page
    long_title    a title of 300 letters with quotes and markup, and long chapter names
    no_title      without a title or an author, its chapters without names
    no_toc        one long text without a chapter list (.fb2)
    hindi         Hindi, stated as such
    mixed         Hindi and English in turns, stated as English
    arabic        right to left, with a first page in English
    pdf           five pages with text, one without

For single questions:
    main          three chapters, a footnote, links, a picture
    hidden        the same with a chapter outside the reading order
    hidden_inside a hidden part inside a chapter
    flowing       three chapters that begin in the middle of a page
    many          eight chapters: a short one, a long one, one of a page
    unsaid        the novel, but the file doesn't say its language
    front         six pages to leaf through, a note from the author, an opening, two chapters, thanks
    scenes        one long chapter, then a short one. In its middle a scene ends (fixtures/scenes/story.txt)
    printed       the same with a row of stars there
    printed_de    the same, stated as German
    djvu          one empty page whose hidden text is broken
    scanned_pdf   one page with text, five without
    part_scanned  24 pages of a PDF, every third one without text
    stray_words   24 pages of a PDF with a sentence on two of three, as a machine reads them into a picture book
    thin_start    24 pages of a PDF, a sentence on each of the first six, then full ones
    comic         twelve pictures (.cbz)
]]

local Archiver = require("ffi/archiver")

local make = {
    SHELF = { "novel", "stories", "textbook", "poems", "nested", "long_title", "no_title", "no_toc", "hindi",
        "mixed", "arabic", "pdf" },
}

local EXTENSIONS = { no_toc = ".fb2", pdf = ".pdf", scanned_pdf = ".pdf", part_scanned = ".pdf", stray_words = ".pdf", thin_start = ".pdf",
    comic = ".cbz", djvu = ".djvu" }

-- Makes the book in this folder, if it isn't there yet.
function make.path(dir, name)
    local path = dir .. "/" .. name .. (EXTENSIONS[name] or ".epub")
    local file = io.open(path, "rb")
    if file then file:close() else make[name](path) end
    return path
end

local SUBJECTS = { "The miller", "Old Berrin", "A grey heron", "The youngest rower", "Her aunt",
    "The ferry", "Somebody", "The harbour bell" }
local VERBS = { "carried", "painted", "forgot", "counted", "followed", "mended", "traded", "watched" }
local OBJECTS = { "the paper boats", "a jar of nails", "seven lanterns", "the wrong letter",
    "a borrowed coat", "the low bridge", "two loaves of bread", "a map of the marsh" }
local ENDS = { "before the rain came", "without a word", "until the lamps went out",
    "as if nothing had happened", "and then walked home", "on the longest day of the year",
    "while the tide was turning", "for the third time that week" }

local function pick(list, n) return list[n % #list + 1] end

-- The same text for the same number, always.
local function sentence(n)
    return string.format("%s %s %s %s.", pick(SUBJECTS, n * 7 + 3), pick(VERBS, n * 5 + 1),
        pick(OBJECTS, n * 3 + math.floor(n / 8)), pick(ENDS, n + math.floor(n / 5)))
end

local function paragraphs(first, count)
    local out = {}
    for p = 1, count do
        local parts = {}
        for s = 1, 5 do parts[s] = sentence(first + p * 5 + s) end
        out[p] = "<p>" .. table.concat(parts, " ") .. "</p>"
    end
    return table.concat(out, "\n")
end

local function page_of(title, body, css)
    return '<?xml version="1.0" encoding="utf-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml"><head><title>'
        .. title .. "</title>" .. (css and "<style>" .. css .. "</style>" or "") .. "</head><body>" .. body .. "</body></html>"
end

-- A black square as an SVG picture.
local SQUARE = '<svg xmlns="http://www.w3.org/2000/svg" width="120" height="120">'
    .. '<rect width="120" height="120" fill="black"/></svg>'

local function escaped(text)
    return (text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub('"', "&quot;"))
end

-- book = { title, author, language, series, css, toc, items = { { id, title, html, hidden, no_toc } } }
-- toc: a list of { title, "file.html#anchor", its own list }, in place of one entry an item.
local function write_epub(path, book)
    local epub = Archiver.Writer:new{}
    assert(epub:open(path, "epub"), "can't write " .. path)
    local mtime = 1700000000
    epub:setZipCompression("store")
    epub:addFileFromMemory("mimetype", "application/epub+zip", mtime)
    epub:setZipCompression("deflate")
    epub:addFileFromMemory("META-INF/container.xml", [[<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>
<rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>]], mtime)

    local manifest, spine, points = {}, {}, {}
    for i, item in ipairs(book.items) do
        manifest[i] = string.format('<item id="%s" href="%s.html" media-type="application/xhtml+xml"/>',
            item.id, item.id)
        spine[i] = string.format('<itemref idref="%s"%s/>', item.id, item.hidden and ' linear="no"' or "")
        for a, anchor in ipairs(item.anchors or {}) do
            points[#points + 1] = string.format('<navPoint id="a%d" playOrder="%d"><navLabel><text>%s'
                .. '</text></navLabel><content src="%s.html#%s"/></navPoint>', a, a, anchor, item.id, anchor)
        end
        if not item.no_toc then
            points[#points + 1] = string.format('<navPoint id="n%d" playOrder="%d"><navLabel><text>%s'
                .. '</text></navLabel><content src="%s.html"/></navPoint>', i, i, escaped(item.title), item.id)
        end
        epub:addFileFromMemory(item.id .. ".html", page_of(escaped(item.title), item.html, book.css), mtime)
    end
    if book.toc then
        local n = 0
        local function add(list)
            local out = {}
            for i, entry in ipairs(list) do
                n = n + 1
                out[i] = string.format('<navPoint id="t%d" playOrder="%d"><navLabel><text>%s</text></navLabel>'
                    .. '<content src="%s"/>', n, n, escaped(entry[1]), entry[2]) .. add(entry[3] or {}) .. "</navPoint>"
            end
            return table.concat(out)
        end
        points = { add(book.toc) }
    end
    epub:addFileFromMemory("square.svg", SQUARE, mtime)
    epub:addFileFromMemory("toc.ncx", '<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"'
        .. ' version="2005-1"><head/><docTitle><text>x</text></docTitle><navMap>'
        .. table.concat(points) .. "</navMap></ncx>", mtime)
    epub:addFileFromMemory("book.opf", string.format([[<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="i">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
%s<dc:language>%s</dc:language>
<dc:identifier id="i">%s</dc:identifier><dc:subject>Invented</dc:subject>%s</metadata>
<manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
<item id="sq" href="square.svg" media-type="image/svg+xml"/>%s</manifest>
<spine toc="ncx">%s</spine></package>]], (book.title and "<dc:title>" .. escaped(book.title) .. "</dc:title>" or "")
            .. (book.author and "<dc:creator>" .. book.author .. "</dc:creator>" or ""),
        book.language, book.id or book.title,
        book.series or "", table.concat(manifest), table.concat(spine)), mtime)
    epub:close()
end

-- Other sentences in the second book: KOReader tells books apart by a few samples
-- of the file.
local function chapters(hidden)
    local first = hidden and 1003 or 0
    return {
        { id = "one", title = "Low Water", html = "<h1>Low Water</h1>"
            .. '<p>The note<a id="ref1" href="notes.html#fn1"><sup>1</sup></a> was short, and '
            .. '<a href="three.html">the last chapter</a> is far, like <a href="https://example.org/">'
            .. "the sea</a>.</p>" .. paragraphs(first, 24) },
        { id = "two", title = "High Water", hidden = hidden, html = "<h1>High Water</h1>"
            .. '<p><img src="square.svg" alt=""/></p>' .. paragraphs(first + 200, 24) },
        { id = "three", title = "Slack Water", html = "<h1>Slack Water</h1>" .. paragraphs(first + 400, 24) },
        { id = "notes", title = "Notes", no_toc = true, html =
            '<aside id="fn1"><p><a href="one.html#ref1">1</a> An invented footnote about boats.</p></aside>' },
    }
end

local SERIES = '<meta name="calibre:series" content="Marsh Tales"/>'
    .. '<meta name="calibre:series_index" content="2"/>'

function make.main(path)
    write_epub(path, { title = "The Paper Boats", author = "Ada Example", language = "en-GB",
        series = SERIES, items = chapters(false) })
end

function make.hidden(path)
    write_epub(path, { title = "The Hidden Boats", author = "Ada Example", language = "en",
        items = chapters(true) })
end

-- A hidden part in the middle of a chapter, such as notes.
function make.hidden_inside(path)
    local items = chapters(true)
    items[2].no_toc = true
    write_epub(path, { title = "The Inner Boats", author = "Ada Example", language = "en", items = items })
end

function make.many(path)
    local items = {}
    for i, length in ipairs({ 24, 6, 70, 24, 1, 24, 24, 24 }) do
        local name = "Tide " .. i
        items[i] = { id = "c" .. i, title = name, html = "<h1>" .. name .. "</h1>"
            .. paragraphs(3000 + 400 * i, length) }
    end
    write_epub(path, { title = "Eight Tides", author = "Ada Example", language = "en", items = items })
end

-- Chapters that begin in the middle of a page.
function make.flowing(path)
    local parts = {}
    for i, name in ipairs({ "Dawn", "Noon", "Dusk" }) do
        parts[i] = '<h4 id="' .. name .. '">' .. name .. "</h4>" .. paragraphs(700 + 50 * i, 10)
    end
    write_epub(path, { title = "One Long Day", author = "Ada Example", language = "en",
        items = { { id = "all", title = "All", html = table.concat(parts), no_toc = true, anchors = { "Dawn", "Noon", "Dusk" } } } })
end

-- An EPUB always gets at least one chapter from KOReader; this format doesn't.
function make.no_toc(path)
    local file = assert(io.open(path, "wb"))
    file:write('<?xml version="1.0" encoding="utf-8"?>\n<FictionBook '
        .. 'xmlns="http://www.gribuser.ru/xml/fictionbook/2.0"><description><title-info><author>'
        .. "<first-name>Ada</first-name><last-name>Example</last-name></author><book-title>One Long Row"
        .. "</book-title><lang>en</lang></title-info></description><body>"
        .. paragraphs(600, 40) .. "</body></FictionBook>")
    file:close()
end

function make.hindi(path)
    local line = "नदी के किनारे एक छोटी नाव थी। बच्चे ने काग़ज़ की नाव बनाई और पानी में छोड़ दी। "
    local body = {}
    for i = 1, 60 do body[i] = "<p>" .. line:rep(4) .. "</p>" end
    write_epub(path, { title = "Kagaz ki Naav", author = "Ada Example", language = "hi",
        items = { { id = "all", title = "All", html = table.concat(body) } } })
end

-- has_text(page): whether there is text on it, or how many sentences; the first five, if nothing is said.
function make.pdf(path, has_text, count)
    has_text, count = has_text or function(page) return page <= 5 end, count or 6
    local objects = { "<< /Type /Catalog /Pages 2 0 R >>", false,
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>" }
    local kids = {}
    for page = 1, count do
        local lines = {}
        if has_text(page) then
            local sentences = tonumber(has_text(page)) or 30
            for i = 1, sentences do lines[i] = "(" .. sentence(page * 40 + i) .. ") Tj T*" end
        end
        local stream = "BT /F1 11 Tf 14 TL 50 740 Td " .. table.concat(lines, "\n") .. " ET"
        if not has_text(page) then stream = "100 100 200 200 re f" end
        objects[#objects + 1] = string.format("<< /Length %d >>\nstream\n%s\nendstream", #stream, stream)
        objects[#objects + 1] = string.format("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800]"
            .. " /Contents %d 0 R /Resources << /Font << /F1 3 0 R >> >> >>", #objects)
        kids[page] = #objects .. " 0 R"
    end
    objects[2] = "<< /Type /Pages /Count " .. count .. " /Kids [" .. table.concat(kids, " ") .. "] >>"
    local parts, offsets, size = { "%PDF-1.4\n" }, {}, 9
    for i, object in ipairs(objects) do
        offsets[i] = size
        local text = i .. " 0 obj\n" .. object .. "\nendobj\n"
        parts[#parts + 1] = text
        size = size + #text
    end
    parts[#parts + 1] = "xref\n0 " .. #objects + 1 .. "\n0000000000 65535 f \n"
    for _, offset in ipairs(offsets) do
        parts[#parts + 1] = string.format("%010d 00000 n \n", offset)
    end
    parts[#parts + 1] = "trailer\n<< /Size " .. #objects + 1 .. " /Root 1 0 R >>\nstartxref\n"
        .. size .. "\n%%EOF\n"
    local file = assert(io.open(path, "wb"))
    file:write(table.concat(parts))
    file:close()
end

-- A title page with text, the rest are pictures.
function make.scanned_pdf(path)
    make.pdf(path, function(page) return page == 1 end)
end

function make.part_scanned(path)
    make.pdf(path, function(page) return page % 3 ~= 0 end, 24)
end

function make.stray_words(path)
    make.pdf(path, function(page) return page % 3 ~= 0 and 1 end, 24)
end

function make.thin_start(path)
    make.pdf(path, function(page) return page <= 6 and 1 or 30 end, 24)
end

function make.comic(path)
    local comic = Archiver.Writer:new{}
    assert(comic:open(path, "zip"), "can't write " .. path)
    for page = 1, 12 do
        comic:addFileFromMemory(("%02d.pgm"):format(page), "P5 60 80 255\n" .. string.char(100 + page):rep(4800), 1700000000)
    end
    comic:close()
end

-- The shelf ---------------------------------------------------------------------------

-- Prose with long and short sentences, and some talk.
local NAMES = { "Ilse", "the pilot", "Mr Tamm", "her brother", "the girl from the lock", "Captain Oru" }
local DID = { "waited", "looked across the estuary", "said nothing for a while", "put the lamp down",
    "read the letter again, slowly this time", "laughed", "thought of the winter when the ice had held",
    "went back to the boathouse, where the ropes were kept, and counted them" }
local SAID = { "Not tonight,", "You could have written,", "It was never about the boat,", "Listen,",
    "Then we go without a chart,", "And who told you that?" }

local function told(first, count)
    local out, n = {}, first
    for p = 1, count do
        local parts = {}
        for _ = 1, 2 + (first + p * 5) % 6 do
            n = n + 1
            local who = NAMES[n * 5 % #NAMES + 1]
            who = who:sub(1, 1):upper() .. who:sub(2)
            parts[#parts + 1] = n % 4 == 0
                and "\u{201C}" .. SAID[n % #SAID + 1] .. "\u{201D} " .. NAMES[n * 7 % #NAMES + 1] .. " said."
                or n % 7 == 3 and who .. " " .. DID[n % #DID + 1] .. ", and " .. NAMES[n % #NAMES + 1] .. " "
                    .. DID[(n * 3 + 1) % #DID + 1] .. ", because " .. sentence(n):gsub("^%u", string.lower)
                or who .. " " .. DID[(n * 3 + math.floor(n / 6)) % #DID + 1] .. "."
        end
        out[p] = "<p>" .. table.concat(parts, " ") .. "</p>"
    end
    return table.concat(out, "\n")
end

function make.novel(path, language)
    local items = {}
    for i, name in ipairs({ "The Lock", "Ice", "A Letter from the North", "Low Lamps", "The Pilot's Daughter",
        "Nine Fathoms", "What the Tide Kept", "Home" }) do
        items[i] = { id = "c" .. i, title = name, html = "<h2>" .. i .. "</h2><h3>" .. name .. "</h3>"
            .. told(5000 + 700 * i, 150 + i * 37 % 60) }
    end
    for i, name in ipairs({ "Notes", "Index" }) do
        items[#items + 1] = { id = "b" .. i, title = name, html = "<h2>" .. name .. "</h2>" .. paragraphs(90 * i, 70) }
    end
    write_epub(path, { title = "The Estuary", author = "Bo Beispiel", language = language or "en-US",
        series = '<meta name="calibre:series" content="The Lock Keepers"/><meta name="calibre:series_index" content="1"/>',
        items = items })
end

function make.unsaid(path) make.novel(path, "") end

-- What has to be found is between "no more lamps to count." and "THE NEXT MORNING".
local function write_scenes(path, language, mark)
    local file = assert(io.open(TEST_ROOT .. "/tests/fixtures/scenes/story.txt", "rb"))
    local story, n = {}, 0
    for text in file:lines() do
        n = n + 1
        if n == 7 and mark then story[#story + 1] = "<p>* * *</p>" end
        story[#story + 1] = "<p>" .. text .. "</p>"
    end
    file:close()
    write_epub(path, { title = "The Lower Lock " .. language, author = "Bo Beispiel", language = language, items = {
        { id = "one", title = "The Barge", html = "<h2>The Barge</h2>" .. told(9100, 40) .. table.concat(story, "\n")
            .. told(9700, 110) },
        { id = "two", title = "After", html = "<h2>After</h2>" .. told(9900, 12) } } })
end

function make.scenes(path) write_scenes(path, "en") end
function make.printed(path) write_scenes(path, "en", true) end
function make.printed_de(path) write_scenes(path, "de", true) end

-- DjVu is made of named pieces with their length in front. The text says that a paragraph of
-- the kind 255 follows, which there isn't.
function make.djvu(path)
    local function piece(name, data) return name .. "\0\0\0" .. string.char(#data) .. data .. ("\0"):rep(#data % 2) end
    local page = "DJVU" .. piece("INFO", "\0\100\0\140\24\0\100\0\22\1")
        .. piece("TXTa", "\0\0\5boats\1\255" .. ("\0"):rep(8))
    local file = assert(io.open(path, "wb"))
    file:write("AT&T", piece("FORM", page))
    file:close()
end

function make.stories(path)
    local items = {}
    for i, length in ipairs({ 42, 12, 75, 20, 3, 58, 30, 16, 48 }) do
        local name = pick(SUBJECTS, i) .. " and " .. pick(OBJECTS, i * 3)
        items[i] = { id = "s" .. i, title = name, html = "<h1>" .. name .. "</h1>" .. told(20000 + 90 * i, length) }
    end
    write_epub(path, { title = "Nine Small Harbours", author = "Several Hands", language = "en", items = items })
end

-- The same picture in many sizes, tables, and code whose lines are no sentences.
local function lesson(chapter, sections)
    local out = {}
    for s = 1, sections do
        local n = chapter * 1000 + s * 20
        out[#out + 1] = string.format('<h2 id="s%d">%d.%d Loads and levers</h2>', s, chapter, s) .. paragraphs(n, 3)
        if s % 2 == 0 then
            out[#out + 1] = string.format('<div class="f"><img src="square.svg" width="%d%%" alt=""/>'
                .. "<p>Figure %d.%d. A beam on two supports.</p></div>", 40 + s % 5 * 12, chapter, s)
        end
        if s % 3 == 0 then
            local rows = {}
            for r = 1, 8 do
                rows[r] = string.format("<tr><td>%d</td><td>%.2f kN</td><td>%.3f</td></tr>", r, r * 1.75, 1 / (r + s))
            end
            out[#out + 1] = "<table><tr><th>No.</th><th>Load</th><th>Ratio</th></tr>" .. table.concat(rows) .. "</table>"
        end
        if s % 4 == 1 then
            out[#out + 1] = "<pre>local function moment(load, arm)\n    -- newton metres\n"
                .. ("    if arm &lt;= 0 then return nil end\n"):rep(6) .. "    return load * arm\nend</pre>"
                .. "<p>M<sub>" .. s .. "</sub> = F &#183; l<sup>2</sup> / 8 &#8776; 3.14</p>"
        end
    end
    return table.concat(out, "\n")
end

function make.textbook(path)
    local items = {
        { id = "cover", title = "Cover", no_toc = true, html = '<div><img src="square.svg" width="100%" alt=""/></div>' },
        { id = "rights", title = "Rights", no_toc = true, html = "<p>Printed nowhere. 2nd edition.</p>" },
        { id = "preface", title = "Preface", html = "<h1>Preface</h1>" .. paragraphs(900, 9) },
    }
    for i, sections in ipairs({ 40, 43, 6 }) do
        local name = ({ "Beams", "Arches", "Summary" })[i]
        items[#items + 1] = { id = "c" .. i, title = i .. " " .. name, html = "<h1>" .. name .. "</h1>" .. lesson(i, sections) }
    end
    items[#items + 1] = { id = "notes", title = "Notes", no_toc = true, hidden = true, html = "<h1>Notes</h1>" .. paragraphs(1700, 8) }
    write_epub(path, { title = "Statics for Beginners", author = "C. Muster", language = "en", items = items,
        css = ".f { text-align: center; page-break-inside: avoid } pre { font-size: 80% }" })
end

function make.front(path)
    local items = {}
    for i, one in ipairs({ { "Cover", 1 }, { "Praise for The Lower Harbour", 4 }, { "Copyright", 1 }, { "Contents", 1 },
        { "Acknowledgements", 2 }, { "The Harbour Cycle", 1 }, { "Note from the author", 24 }, { "Before the Tide", 12 },
        { "CHAPTER 1: Ropes", 60 }, { "CHAPTER 2: Nets", 60 }, { "Acknowledgments", 14 } }) do
        items[i] = { id = "f" .. i, title = one[1], html = "<h1>" .. one[1] .. "</h1>" .. paragraphs(i * 500, one[2]) }
    end
    write_epub(path, { title = "The Lower Harbour", author = "Ada Example", language = "en", items = items })
end

function make.poems(path)
    local items = {}
    for i = 1, 24 do
        -- Every sixth is a cycle of tiny ones under one name.
        local lines = {}
        for stanza = 1, i % 6 == 0 and 3 or 2 + i % 5 do
            for l = 1, i % 6 == 0 and 3 or 4 do
                local n = i * 31 + stanza * 7 + l
                lines[#lines + 1] = pick(OBJECTS, n):gsub("^%l", string.upper) .. (l == 4 and "." or ",") .. "<br/>"
            end
            lines[#lines + 1] = "<br/>"
        end
        local name = pick(ENDS, i):gsub("^%l", string.upper)
        items[i] = { id = "p" .. i, title = name, html = "<h3>" .. name .. "</h3><p>" .. table.concat(lines) .. "</p>" }
    end
    write_epub(path, { title = "Tide Tables", author = "Dee Przyk&#322;ad", language = "en", items = items })
end

function make.nested(path)
    local items, toc, n = {}, {}, 0
    for part = 1, 3 do
        local id = "part" .. part
        items[#items + 1] = { id = id, title = "Part " .. part, html = "<h1>Part " .. part .. "</h1><p>" .. sentence(part) .. "</p>" }
        local chapters_of = {}
        for chapter = 1, 3 do
            n = n + 1
            local file, html, sections = "n" .. n, "<h2>Chapter " .. n .. "</h2>", {}
            for section = 1, 4 do
                -- Short sections: several begin on one page.
                html = html .. string.format('<h4 id="x%d">%d.%d</h4>', section, n, section)
                    .. paragraphs(6000 + n * 100 + section * 10, section == 2 and 1 or 5)
                sections[section] = { n .. "." .. section, file .. ".html#x" .. section }
            end
            items[#items + 1] = { id = file, title = "Chapter " .. n, html = html }
            chapters_of[chapter] = { "Chapter " .. n, file .. ".html", sections }
        end
        toc[part] = { "Part " .. part, id .. ".html", chapters_of }
    end
    write_epub(path, { title = "A History of Ropes", author = "Ada Example", language = "en", items = items, toc = toc })
end

make.LONG_TITLE = 'The "Complete" & <Unabridged> Account of a Voyage Around Four Small Islands, '
    .. ("With Remarks on Weather, Soup and the Repair of Sails; "):rep(4)
    .. "Written Down by One Who Was There_and_in_one_unbreakable_word_of_no_use_to_anybody_at_all"

function make.long_title(path)
    local items = {}
    for i = 1, 4 do
        local name = i .. ". " .. ("In Which the Wind Turns and Nobody Is Told; "):rep(5)
        items[i] = { id = "l" .. i, title = name, html = "<h3>" .. name .. "</h3>" .. told(30000 + 200 * i, 25) }
    end
    write_epub(path, { title = make.LONG_TITLE, id = "long", author = ("Ada Example, "):rep(12) .. "and others",
        language = "en", items = items })
end

function make.no_title(path)
    local items = {}
    for i = 1, 3 do items[i] = { id = "u" .. i, title = "", html = told(40000 + 200 * i, 25) } end
    write_epub(path, { id = "none", language = "", items = items })
end

function make.mixed(path)
    local items = {}
    for i = 1, 3 do
        local parts = {}
        -- More Hindi than English, whatever the file says.
        for p = 1, 12 do
            local english = paragraphs(8000 + i * 50 + p, 1):gsub("%. [^.]+%. [^.]+%.</p>$", ".</p>")
            parts[p] = "<p>" .. ("नाव धीरे-धीरे किनारे से दूर चली गई। किसी ने आवाज़ नहीं दी। "):rep(10) .. "</p>" .. english
        end
        items[i] = { id = "m" .. i, title = "भाग " .. i, html = "<h2>भाग " .. i .. "</h2>" .. table.concat(parts) }
    end
    write_epub(path, { title = "नाव और The Boat", author = "Ada Example", language = "en", items = items })
end

function make.arabic(path)
    local items = {}
    for i, name in ipairs({ "القارب", "النهر", "المدينة" }) do
        local parts = {}
        for p = 1, 22 do
            parts[p] = "<p>" .. ("جلس الولد قرب النهر ونظر إلى القارب الصغير. قال له أبوه: هل نذهب الآن؟ "):rep(2 + p % 3) .. "</p>"
        end
        items[i] = { id = "a" .. i, title = name, html = '<div dir="rtl"><h2>' .. name .. "</h2>" .. table.concat(parts) .. "</div>" }
    end
    -- What a library puts in front of its books, a page long.
    items[1].html = '<div dir="ltr">' .. paragraphs(45000, 4) .. "</div>" .. items[1].html
    write_epub(path, { title = "قارب من ورق", author = "آدا مثال", language = "ar", items = items })
end

return make
