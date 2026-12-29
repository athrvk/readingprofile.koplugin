-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The template for translators, and what a translation must keep to. docs/translating.md
says how to translate.

    luajit tools/make_pot.lua --write       writes l10n/readingprofile.pot: after every
                                            change of a text
    luajit tools/make_pot.lua --check       is it up to date, and every l10n/*.po sound?
    luajit tools/make_pot.lua --check de    only that one, with what is still missing
    luajit tools/make_pot.lua --new de      prints an empty file for a language
    luajit tools/make_pot.lua --pseudo      prints a file with longer, accented English,
                                            to see what doesn't fit; with "cyrillic" behind
                                            it, in those letters
]]

local root = arg[0]:match("^(.*)/tools/[^/]+$") or "."
package.path = root .. "/?.lua;" .. package.path

local l10n = require("readingprofile_l10n")
local phrases = require("readingprofile_phrases")
local samples = dofile(root .. "/tests/fixtures/profile/samples.lua")

local POT = root .. "/l10n/readingprofile.pot"

-- As in KOReader's own files, without forms that only fractions have.
local ONE_OR_MANY, FRENCH, NONE = "nplurals=2; plural=n != 1;", "nplurals=2; plural=n > 1;", "nplurals=1; plural=0;"
local SLAVIC = "nplurals=3; plural=(n%10==1 && n%100!=11 ? 0 : n%10>=2 && n%10<=4 && (n%100<12 || n%100>14) ? 1 : 2);"
local CZECH = "nplurals=3; plural=(n==1 ? 0 : n>=2 && n<=4 ? 1 : 2);"
local ROMANIAN = "nplurals=3; plural=(n==1 ? 0 : n==0 || n%100>0 && n%100<20 ? 1 : 2);"
local PLURALS = {
    ar = "nplurals=6; plural=(n==0 ? 0 : n==1 ? 1 : n==2 ? 2 : n%100>=3 && n%100<=10 ? 3 : n%100>=11 ? 4 : 5);",
    bg_BG = ONE_OR_MANY, ca = ONE_OR_MANY, cs = CZECH, de = ONE_OR_MANY, el = ONE_OR_MANY, eo = ONE_OR_MANY,
    es = ONE_OR_MANY, eu = ONE_OR_MANY, fa = FRENCH, fi = ONE_OR_MANY, fr = FRENCH,
    ga = "nplurals=5; plural=(n==1 ? 0 : n==2 ? 1 : n>2 && n<7 ? 2 : n>6 && n<11 ? 3 : 4);",
    gl = ONE_OR_MANY,
    he = "nplurals=4; plural=(n==1 ? 0 : n==2 ? 1 : n>10 && n%10==0 ? 2 : 3);",
    hi = FRENCH, hr = SLAVIC, hu = ONE_OR_MANY, id = NONE, it_IT = ONE_OR_MANY, ja = NONE, ka = ONE_OR_MANY,
    ko_KR = NONE,
    lt_LT = "nplurals=3; plural=(n%10==1 && (n%100>19 || n%100<11) ? 0 : n%10>=2 && (n%100>19 || n%100<11) ? 1 : 2);",
    lv = "nplurals=3; plural=(n%10==0 || n%100>=11 && n%100<=19 ? 0 : n%10==1 && n%100!=11 ? 1 : 2);",
    nb_NO = ONE_OR_MANY, nl_NL = ONE_OR_MANY,
    pl = "nplurals=3; plural=(n==1 ? 0 : n%10>=2 && n%10<=4 && (n%100<12 || n%100>14) ? 1 : 2);",
    pt_BR = FRENCH, pt_PT = ONE_OR_MANY, ro = ROMANIAN, ro_MD = ROMANIAN, ru = SLAVIC, sk = CZECH,
    sl = "nplurals=4; plural=(n%100==1 ? 0 : n%100==2 ? 1 : n%100==3 || n%100==4 ? 2 : 3);",
    sr = SLAVIC, sv = ONE_OR_MANY, tr = FRENCH, uk = SLAVIC, vi = NONE, zh_CN = NONE, zh_TW = NONE,
}

-- What the {names} are. A new one belongs in here, or the template can't be made.
local NAMES = {
    page = "a page number, or another label of a page",
    at = "a time of the day", before = "a number of days", best_day = "the day with the most reading",
    best_s = "how long that was", book_words = "the words of the well-known book", books = "a number of books",
    d = "the day of the month, as a number", day = "a day", day_no = "the days since the start",
    days = "a number of days", done = "the chapters read", first_day = "the first day", from = "a time of the day, or a place in the book, 0 to 100",
    gap = "a number of days", h = "hours", here = "lookups in this book", hours = "“1 hour”, with its word",
    k = "how many of them", known = "the title of a well-known book", lang = "a language", lang2 = "another language",
    last_day = "the last day", left_s = "the time left", less_s = "a length of time", m = "minutes",
    minutes = "a number of minutes", today_s = "how long was read today", month = "the name of the month", more_s = "a length of time",
    most = "a font size",
    n = "the number", one_in = "a number of pages: one in 20", others = "the same number in the books before", pages = "a number of pages", percent = "0 to 100",
    per_week = "a number of days", pages_number = "a number of pages", read_s = "a length of time read",
    recorded = "the days on which reading was recorded", rest = "the last three digits", s = "seconds",
    elsewhere_s = "the reading time on other devices", score = "the number of the week, 0 to 100", sittings = "a number of sittings", sitting_s = "the length of a sitting",
    size = "a font size",
    tenths = "a number of hours, 2 to 9", this = "a number in this book", this_s = "the reading time of this week", thousands = "the digits before them",
    time = "a time of the day, in digits", times = "a number", title = "the title of a book",
    title2 = "the title of another book", to = "a time of the day, or a place in the book, 0 to 100", todo = "the chapters still to read",
    used_h = "a number of hours", usual = "lookups in the other books", usual_days = "a number of days", usual_s = "a usual length of time",
    usual_sitting_s = "the usual length of a sitting", week_s = "the reading time of a usual week",
    weeks = "a number of weeks", words = "a number of words", wpm = "words a minute", wpm2 = "words a minute",
    year = "the year",
}

-- Where a text is seen, by the beginning of its key; the first that fits.
local PLACES = {
    { "^type%.", "What kind of reader this is: a large headline. An adjective and a kind of reader, friendly, a little "
        .. "playful. The reader can be a woman or a man: a word that suits both, if your language has one." },
    { "^more%.big", "Headline" }, { "^more%.[wr]", "Left column of a table: when. Short" },
    { "^more%.", "Right column of a table: what there will be then" },
    { "^last%.foot", "Small text" }, { "^last%.big", "Headline" }, { "^last%.", "A line to tap" },
    { "%.big$", "Headline: large letters, better short" }, { "^cap%.", "Small text under a picture" },
    { "^label%.", "Small text over the headline" }, { "^band%.", "Beside a chart: one short word, a part of the day" },
    { "^open%.[btl]", "Headline of a strip shown when a book is opened" }, { "^open%.around", "Headline of a strip shown when a book is opened" },
    { "^open%.weekend", "Headline of a strip shown when a book is opened" },
    { "^open%.evenings", "Headline of a strip shown when a book is opened" }, { "^open%.days", "Headline of a strip shown when a book is opened" },
    { "^scene%.s1", "Small text in a strip shown when a book is opened" }, { "^scene%.", "Headline of a strip shown when a book is opened" },
    { "^details%.evenings", "The value on the right in a list" }, { "^details%.some_days", "The value on the right in a list" },
    { "^details%.than", "The value on the right in a list: a number, and the same number for other books" },
    { "^road%.finish", "Headline of a small card" }, { "^road%.", "In a small card, short" },
    { "^until%.title", "Headline of a small card. The lines below it are places in the book" },
    { "^until%.", "Under the headline “Read until…”: a line to tap, short" },
    { "^open%.", "Small text in a strip shown when a book is opened" }, { "^details%.foot", "Small text at the end of a page" },
    { "^details%.time", "The value on the right in a list" }, { "^details%.a[br]o", "The value on the right in a list" },
    { "^details%.", "On the left in a list, or the title of one: short" },
    { "^menu%.", "Entry of a menu: short" }, { "^action%.", "Name of an action, in KOReader's list for gestures" },
    { "^file%.new$", "Button in the menu of a book: short" }, { "^file%.left$", "Button in the menu of a book: short" },
    { "^file%.done$", "Button in the menu of a book: short" }, { "^file%.known$", "Button in the menu of a book: short" },
    { "^file%.ask$", "Button in the menu of a book: short" }, { "^file%.", "Message about a book" }, { "^home%.", "On a home screen" }, { "^quiz%.", "Headline on a home screen: a question to the reader about their own reading, with answers to choose from" }, { "^bar%.", "Short message" }, { "^left%.", "Message" }, { "^ask%.installed", "Message" },
    { "^ask%.delete_", "Question before deleting" }, { "^ask%.no_", "Message" }, { "^ask%.stop_", "Question" },
    { "^ask%..*bar", "Question or its button" }, { "^ask%.", "Button: one or two words" },
    { "^import%.o?k?c?a?n?c?e?l?$", "Button: one or two words" }, { "^import%.replace_ok", "Button: one word" },
    { "^import%.", "Message while a saved copy is brought back" }, { "^what%.%a+$", "Heading" },
    { "^what%.", "Small text: what is recorded, exactly" }, { "^title%.", "In place of a book's title" },
    { "", "Sentence under a headline" },
}

local function fail(text, ...) error(select("#", ...) > 0 and text:format(...) or text, 0) end

local function read(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local text = file:read("*a"):gsub("\r\n", "\n")
    file:close()
    return text
end

-- Collecting ---------------------------------------------------------------------

local list, by_id = {}, {}

local function add(entry)
    local id = (entry.ctx or "") .. "\4" .. (entry.one or entry.text)
    local old = by_id[id]
    if not old then
        entry.notes, entry.from = { entry.note }, { entry.where }
        list[#list + 1], by_id[id] = entry, entry
        return
    end
    if old.one ~= entry.one or old.text ~= entry.text then
        fail("two texts begin the same, but have other plurals, give one a ctx: %s", entry.text)
    end
    -- A text of another module may reach a window of KOReader, which would show the mark.
    old.can_break = old.can_break ~= nil and entry.can_break ~= nil and (old.can_break or entry.can_break) or nil
    old.notes[#old.notes + 1], old.from[#old.from + 1] = entry.note, entry.where
end

local function names_note(text)
    local out, seen = {}, {}
    for name in text:gmatch("{([%w_]+)") do
        if not NAMES[name] then fail("{%s} is new: say in NAMES of tools/make_pot.lua what it is", name) end
        if not seen[name] then out[#out + 1] = "{" .. name .. "}: " .. NAMES[name] .. "." end
        seen[name] = true
    end
    return table.concat(out, " ")
end

local function values_for(key, variant)
    local values = {}
    for _, from in ipairs({ samples.common, (samples.keys[key] or {})[variant] or {} }) do
        for name, value in pairs(from) do values[name] = value end
    end
    return values
end

local function add_phrases()
    local headlines = {}
    for _, entry in ipairs(phrases.list) do
        local name = entry.key:match("^(.*)%.big$")
        if name and not phrases.is_bare(entry[1][1]) then
            headlines[name] = phrases.text(entry.key, values_for(entry.key, 1), { today = 20793 }, 1):gsub("\194\160", " ")
        end
    end
    for _, entry in ipairs(phrases.list) do
        for i, item in ipairs(entry) do
            if not phrases.is_bare(item[1]) then
                local place
                for _, one in ipairs(PLACES) do
                    if entry.key:find(one[1]) then place = one[2] break end
                end
                -- "You reached it on Sunday": it stands in the headline.
                local above = headlines[entry.key:match("^(.*)%.s%d$")]
                if above and place:find("^Sentence") then place = "Sentence under the headline “" .. above .. "”" end
                local note = { place .. (place:find("[.]$") and "" or ".") }
                if item.when then note[#note + 1] = "Shown when: " .. item.when .. "." end
                if item[1]:find("{", 1, true) then
                    note[#note + 1] = names_note(item[1])
                    note[#note + 1] = "Example: " .. (phrases.text(entry.key, values_for(entry.key, i), { today = 20793 }, i)
                        or fail("no example for %s %d: tests/fixtures/profile/samples.lua", entry.key, i)):gsub("\194\160", " ")
                end
                note[#note + 1] = item.note
                add({ text = item[1], one = item.one, count = item.count, ctx = item.ctx, where = entry.key,
                    can_break = place:find("eadline") and not place:find("^S") or place:find("^What kind") and true or false,
                    note = table.concat(note, "\n") })
            end
        end
    end
    for _, item in ipairs(phrases.pieces) do
        local names = item[1]:find("{", 1, true) and names_note(item[1]) or nil
        add({ text = item[1], one = item.one, count = item.count, ctx = item.ctx, where = "words inside the sentences",
            can_break = true,
            note = item.note .. (names and "\n" .. names or "") })
    end
end

-- The _("…") of the other modules. Whoever calls it with something else than a text
-- must give the text somewhere that is found.
local function literal(code, at)
    at = code:find("%S", at)
    local long, after = code:match("^%[%[(.-)%]%]()", at)
    if long then return long, after end
    if code:sub(at, at) ~= '"' then return nil end
    local to = at
    repeat to = code:find('"', to + 1, true) until not to or select(2, code:sub(at, to - 1):match("(\\*)$"):gsub("\\", "")) % 2 == 0
    local make = to and loadstring("return " .. code:sub(at, to))
    return make and make(), to and to + 1
end

local function add_calls(path, code)
    local file = path:match("[^/]+$")
    -- Comments don't call anything; the notes for translators are looked up in the original.
    local plain = code:gsub("%-%-%[%[.-%]%]", function(text) return (text:gsub("[^\n]", " ")) end)
        :gsub("%f[^\n%z]%s*%-%-[^\n]*", function(text) return (text:gsub("[^\n]", " ")) end)
    local at = 1
    while true do
        local from, to, plural = plain:find("%f[%w_]_(%.?n?g?e?t?t?e?x?t?)%(", at)
        if not from then return end
        at = to + 1
        if plural == "" or plural == ".ngettext" then
            local text, after = literal(plain, at)
            if not text then fail("%s: _() is called with something else than a text, near: %s", file, plain:sub(from, from + 40)) end
            local many
            if plural ~= "" then
                many = literal(plain, plain:find(",", after, true) + 1)
                if not many then fail("%s: a plural without its second text", file) end
            end
            local note = "Message or help text."
            local _, _, said = code:sub(1, from):find("@translators ([^\n]*)\n[^\n]*$")
            if said then note = said end
            add({ text = many or text, one = many and text or nil, count = many and "%1" or nil, where = file, note = note })
        end
    end
end

local function collect()
    add_phrases()
    local files = {}
    for line in io.popen("ls '" .. root .. "'/*.lua"):lines() do files[#files + 1] = line end
    table.sort(files)
    for _, path in ipairs(files) do
        local name = path:match("[^/]+$")
        if name ~= "readingprofile_phrases.lua" and name ~= "readingprofile_l10n.lua" then add_calls(path, read(path)) end
    end
end

-- Writing -------------------------------------------------------------------------

local function quote(text)
    return '"' .. text:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n") .. '"'
end

-- translate(entry, form) -> text, "" if left out
local function make(lang, rule, translate)
    local out = {}
    local function put(...) out[#out + 1] = table.concat({ ... }) end
    put("# Reading profile, a plugin for KOReader. Licence: AGPL-3.0-or-later.")
    put("# How to translate: docs/translating.md. The lines with #. are for you, the translator.")
    put('msgid ""')
    put('msgstr ""')
    put('"Project-Id-Version: readingprofile.koplugin\\n"')
    put('"Language: ', lang, '\\n"')
    put('"MIME-Version: 1.0\\n"')
    put('"Content-Type: text/plain; charset=UTF-8\\n"')
    put('"Content-Transfer-Encoding: 8bit\\n"')
    put('"Plural-Forms: ', rule, '\\n"')
    local count = tonumber(rule:match("nplurals=(%d+)")) or 2
    for _, entry in ipairs(list) do
        put("")
        local seen = {}
        for i, note in ipairs(entry.notes) do
            -- The same words used in many places: a few of them say enough.
            if not seen[note] and i <= 3 then
                for line in note:gmatch("[^\n]+") do put("#. ", line) end
            end
            seen[note] = true
        end
        put("#: ", table.concat(entry.from, ", ", 1, math.min(#entry.from, 6)))
        if entry.ctx then put("msgctxt ", quote(entry.ctx)) end
        put("msgid ", quote(entry.one or entry.text))
        if entry.one then
            put("msgid_plural ", quote(entry.text))
            for form = 0, count - 1 do put("msgstr[", form, "] ", quote(translate(entry, form))) end
        else
            put("msgstr ", quote(translate(entry)))
        end
    end
    return table.concat(out, "\n") .. "\n"
end

local function nothing() return "" end

-- Longer than any translation should be, with a word that can't be broken.
local ACCENTS = { a = "á", e = "ë", i = "ï", o = "ö", u = "ü", c = "ç", n = "ñ", A = "Å", E = "É", I = "Î", O = "Ø", U = "Ü" }
local CYRILLIC = { a = "а", b = "б", c = "ц", d = "д", e = "е", f = "ф", g = "г", h = "х", i = "и", j = "й", k = "к",
    l = "л", m = "м", n = "н", o = "о", p = "п", q = "щ", r = "р", s = "с", t = "т", u = "у", v = "в", w = "ш", x = "ж",
    y = "ы", z = "з" }
local function pseudo(letters)
    return function(entry, form)
        local text = form == 0 and entry.one or entry.text
        local out, count = {}, 0
        -- Not what is in {} or behind %.
        for before, name in (text .. "{}"):gmatch("(.-)({[^}]*})") do
            out[#out + 1] = before:gsub("%a+", function(word)
                count = count + #word
                -- Every third word half as long again: about 35 % in all with the end.
                if #word > 4 then word = word .. word:sub(2, 1 + math.floor(#word * .35 + .5)):lower() end
                return (word:gsub("%a", function(letter)
                    return letters[letter] or letters[letter:lower()] or letter
                end))
            end)
            out[#out + 1] = name ~= "{}" and name or ""
        end
        return table.concat(out)
    end
end

-- Checking -------------------------------------------------------------------------

local function check_file(path, is_wordy)
    local problems, missing = {}, {}
    local function wrong(line, what, ...) problems[#problems + 1] = ("%s:%d: %s"):format(path:match("[^/]+$"), line, what:format(...)) end
    local lang = path:match("([^/]+)%.po$")
    if not PLURALS[lang] and not lang:match("^%l%l%l?$") and not lang:match("^%l%l%l?_%u%u$") then
        wrong(1, "the name of the file isn't a language of KOReader")
    end
    local made = l10n.parse(read(path))
    for _, item in ipairs(made.errors) do wrong(item[1], "%s", item[2]) end
    if not made.plural_form then
        wrong(1, "no Plural-Forms in the head, or one that can't be used%s",
            PLURALS[lang] and ". For this language: " .. PLURALS[lang] or "")
        return problems, missing, 0
    end
    local own = PLURALS[lang] and l10n.plural_rule(PLURALS[lang])
    for n = 0, 200 do
        if own and own(n) ~= made.plural_form(n) then
            wrong(1, "KOReader has another plural rule for this language: %s", PLURALS[lang])
            break
        end
    end
    local has = {}
    for _, item in ipairs(made.entries) do
        local id = (item.msgctxt or "") .. "\4" .. item.msgid
        local entry = by_id[id]
        local known = entry and (item.msgid_plural == nil) == (entry.one == nil)
            and (not entry.one or item.msgid_plural == entry.text)
        if not known then
            wrong(item.line, "the plugin has no such text (any more): %s", item.msgid)
        elseif not item.is_fuzzy then
            local texts, is_whole = {}, true
            if entry.one then
                for form = 0, made.forms - 1 do
                    if (item[form] or "") ~= "" then texts[#texts + 1] = { item[form], form } else is_whole = false end
                end
                if #texts > 0 and not is_whole then wrong(item.line, "%d forms are needed: %s", made.forms, item.msgid) end
                for form = made.forms, 9 do
                    if item[form] then wrong(item.line, "only %d forms are used: %s", made.forms, item.msgid) end
                end
            elseif item.msgstr ~= "" then
                texts[1] = { item.msgstr }
            else
                is_whole = false
            end
            for _, text in ipairs(texts) do
                local what = l10n.names_problem(entry.text, entry.one, text[1], text[2], made.plural_form)
                    or entry.text:find("{", 1, true) and phrases.kinds_problem(entry.text, text[1])
                if not what and entry.count then
                    -- Only the number may be left out.
                    for name in entry.text:gmatch("{([%w_]+)") do
                        if name ~= entry.count and not text[1]:find("{" .. name .. "%f[^%w_]") then what = name .. " is missing" end
                    end
                end
                if not what and select(2, text[1]:gsub("\n", "")) ~= select(2, entry.text:gsub("\n", "")) then
                    what = "the line breaks (\\n) differ"
                end
                if not what and text[1]:find("|", 1, true) then
                    if not entry.can_break then what = "the mark | is only for large headlines"
                    elseif text[1]:find("^|") or text[1]:find("|$") or text[1]:find("||", 1, true)
                        or text[1]:find("{[^}]*|") then what = "a mark | in the wrong place" end
                end
                if not what and text[1]:find("^%s") or text[1]:find("%s$") then what = "a space at an end" end
                if what then wrong(item.line, "%s, in: %s", what, text[1]) end
            end
            has[id] = is_whole
        end
    end
    local count = 0
    for _, entry in ipairs(list) do
        if has[(entry.ctx or "") .. "\4" .. (entry.one or entry.text)] then count = count + 1
        else missing[#missing + 1] = entry.one or entry.text end
    end
    if is_wordy then for _, text in ipairs(missing) do print("missing: " .. text) end end
    return problems, missing, count
end

local function check(only)
    local is_bad = false
    if not only and read(POT) ~= make("", "nplurals=INTEGER; plural=EXPRESSION;", nothing) then
        print("l10n/readingprofile.pot is not up to date. Run: luajit tools/make_pot.lua --write")
        is_bad = true
    end
    for path in io.popen("ls '" .. root .. "'/l10n/*.po 2>/dev/null"):lines() do
        local lang = path:match("([^/]+)%.po$")
        if not only or lang == only then
            local problems, missing, count = check_file(path, only)
            for _, problem in ipairs(problems) do print(problem) end
            is_bad = is_bad or #problems > 0
            print(("%s: %d of %d texts%s"):format(lang, count, #list, #missing > 0 and ", the others stay English" or ""))
        end
    end
    return not is_bad
end

local function run()
    collect()
    local what, lang = arg[1], arg[2]
    if what == "--write" then
        local file = assert(io.open(POT, "wb"))
        file:write(make("", "nplurals=INTEGER; plural=EXPRESSION;", nothing))
        file:close()
        print(#list .. " texts")
    elseif what == "--check" then
        return check(lang)
    elseif what == "--new" and lang then
        io.write(make(lang, PLURALS[lang] or fail("not a language of KOReader's menu: " .. lang), nothing))
    elseif what == "--pseudo" then
        io.write(make("de", PLURALS.de, pseudo(lang == "cyrillic" and CYRILLIC or ACCENTS)))
    else
        fail("--write, --check [language], --new <language> or --pseudo [cyrillic]")
    end
    return true
end

local ok, result = pcall(run)
if not ok then io.stderr:write("make_pot: ", tostring(result), "\n") end
os.exit(ok and result and 0 or 1)
