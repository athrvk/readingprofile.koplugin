-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The plugin's own translations: l10n/<language>.po, in the place of KOReader's gettext,
whose files don't know our texts.

    local _ = require("readingprofile_l10n")
    _("Delete")   _.ngettext("%1 page", "%1 pages", n)     as KOReader's
    _.whole({ "%1 min", "%1 left" }) -> _ if all of these have a translation, else a
        function that leaves them in English: for a sentence made of several
    _.env(more)   what readingprofile_phrases needs, together with `more`

First our file, then KOReader's own translations, then English. The file is that of
KOReader's language (l10n/de.po), or of the language without its country (pt.po for
pt_PT). It is read once, at the first text; in English nothing is read.

A file may be damaged, half done or edited by hand: what can't be used counts as not
translated. It is only ever read as text, its plural rule too.

    l10n.parse(text) -> { strings, plurals, plural_form, count, errors, entries }
        errors  { { line, what }, ... }, for tools/make_pot.lua, as is entries
    l10n.plural_rule(header) -> function(n) -> form, number of forms | nil
    l10n.names_problem(text, one, translation, form, plural_form) -> nil | what is wrong
    l10n.new({ dir, koreader, read }) -> another one, for tests
]]

local l10n = {}

local DIR = (debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or ".") .. "/l10n"
local NBSP = "\194\160"
local BOM = "\239\187\191"
-- The largest there could be is a tenth of it.
local MOST_BYTES = 2000000

-- The plural rule ----------------------------------------------------------------

--[[
"nplurals=3; plural=(n%10==1 && n%100!=11 ? 0 : 1);" is C. Made into functions here,
so that a file can't run anything.
]]
local MOST_RULE, MOST_DEPTH = 1000, 40
local LEVELS = { { "||" }, { "&&" }, { "==", "!=" }, { "<=", ">=", "<", ">" }, { "+", "-" }, { "*", "/", "%" } }
local function truth(x) return x and 1 or 0 end
local OPERATE = {
    ["||"] = function(a, b, n) return truth(a(n) ~= 0 or b(n) ~= 0) end,
    ["&&"] = function(a, b, n) return truth(a(n) ~= 0 and b(n) ~= 0) end,
    ["=="] = function(a, b, n) return truth(a(n) == b(n)) end,
    ["!="] = function(a, b, n) return truth(a(n) ~= b(n)) end,
    ["<="] = function(a, b, n) return truth(a(n) <= b(n)) end,
    [">="] = function(a, b, n) return truth(a(n) >= b(n)) end,
    ["<"] = function(a, b, n) return truth(a(n) < b(n)) end,
    [">"] = function(a, b, n) return truth(a(n) > b(n)) end,
    ["+"] = function(a, b, n) return a(n) + b(n) end,
    ["-"] = function(a, b, n) return a(n) - b(n) end,
    ["*"] = function(a, b, n) return a(n) * b(n) end,
    ["/"] = function(a, b, n) return math.floor(a(n) / b(n)) end,
    ["%"] = function(a, b, n) return a(n) % b(n) end,
}

local function compile(rule)
    local at, depth = 1, 0
    local expression
    local function next_is(sign)
        at = rule:find("%S", at) or #rule + 1
        if rule:sub(at, at + #sign - 1) ~= sign then return false end
        at = at + #sign
        return true
    end
    local function atom()
        depth = depth + 1
        if depth > MOST_DEPTH then error("too deep") end
        local made
        if next_is("(") then
            made = expression()
            if not next_is(")") then error("a bracket is missing") end
        elseif next_is("!") then
            local inner = atom()
            made = function(n) return truth(inner(n) == 0) end
        elseif next_is("n") then
            made = function(n) return n end
        else
            local digits = rule:match("^%d+", at)
            if not digits or #digits > 9 then error("a number is missing") end
            at = at + #digits
            local number = tonumber(digits)
            made = function() return number end
        end
        depth = depth - 1
        return made
    end
    local function level(no)
        if not LEVELS[no] then return atom() end
        local left = level(no + 1)
        while true do
            local sign
            for _i, one in ipairs(LEVELS[no]) do
                if next_is(one) then sign = one break end
            end
            if not sign then return left end
            local a, b, operate = left, level(no + 1), OPERATE[sign]
            left = function(n) return operate(a, b, n) end
        end
    end
    function expression()
        depth = depth + 1
        if depth > MOST_DEPTH then error("too deep") end
        local condition = level(1)
        if next_is("?") then
            local is_so = expression()
            if not next_is(":") then error("a : is missing") end
            local test, yes, no = condition, is_so, expression()
            condition = function(n) if test(n) ~= 0 then return yes(n) end return no(n) end
        end
        depth = depth - 1
        return condition
    end
    local made = expression()
    if rule:find("%S", at) then error("not understood: " .. rule:sub(at)) end
    return made
end

function l10n.plural_rule(header)
    local count, rule = header:match("nplurals%s*=%s*(%d+)%s*;%s*plural%s*=%s*([^;\n]+)")
    count = tonumber(count)
    if not count or count < 1 or count > 6 or #rule > MOST_RULE then return nil end
    local ok, form = pcall(compile, rule)
    if not ok then return nil end
    -- Every number must have a form that there is.
    for n = 0, 200 do
        local no = form(n)
        if not (no >= 0 and no < count and no % 1 == 0) then return nil end
    end
    return form, count
end

-- Reading a file -------------------------------------------------------------------

local ESCAPES = { n = "\n", t = "\t", r = "\r", ['"'] = '"', ["\\"] = "\\" }

local WORDS = { msgctxt = true, msgid = true, msgid_plural = true, msgstr = true }

local function key_of(ctx, id) return ctx and ctx .. "\4" .. id or id end

function l10n.parse(text)
    local made = { strings = {}, plurals = {}, count = 0, errors = {}, entries = {} }
    local entry, field, is_fuzzy, line_no = {}, nil, false, 0
    local function wrong(what, at) made.errors[#made.errors + 1] = { at or line_no, what } end

    local function finish()
        local done, fuzzy = entry, is_fuzzy
        entry, field, is_fuzzy = {}, nil, false
        if not done.line then return end
        if done.is_bad then return end
        if not done.msgid or not (done.msgstr or done[0]) then return wrong("half an entry", done.line) end
        if done.msgid == "" and not done.msgctxt then
            -- Two files joined to one have two: the first counts.
            if made.header then return wrong("a second head", done.line) end
            made.header = done.msgstr or ""
            made.plural_form, made.forms = l10n.plural_rule(made.header:match("Plural%-Forms:([^\n]*)") or "")
            return
        end
        done.is_fuzzy = fuzzy
        made.entries[#made.entries + 1] = done
        if fuzzy then return end
        local key = key_of(done.msgctxt, done.msgid)
        if made.strings[key] or made.plurals[key] then return wrong("the same text twice", done.line) end
        if not done.msgid_plural then
            if done.msgstr and done.msgstr ~= "" then
                made.strings[key], made.count = done.msgstr, made.count + 1
            end
            return
        end
        -- With one form missing, a sentence would be there for some numbers only.
        local forms = {}
        for form = 0, (made.forms or 0) - 1 do
            if (done[form] or "") == "" then return end
            forms[form] = done[form]
        end
        if forms[0] then made.plurals[key], made.count = forms, made.count + 1 end
    end

    text = text:gsub("^" .. BOM, "")
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        line_no = line_no + 1
        local first = line:byte()
        if first == 35 then -- "#"
            if entry.line then finish() end
            if line:byte(2) == 44 and line:find("fuzzy", 1, true) then is_fuzzy = true end
        elseif first == 109 or first == 34 or first == 32 or first == 9 or first == 13 then -- m, ", blank
            local word, form, quoted = line:match('^%s*([%a_]*)%[?(%d*)%]?%s*"(.*)"%s*$')
            if not word then
                if line:find("%S") then
                    wrong("not understood")
                    entry.is_bad, entry.line = true, entry.line or line_no
                end
            else
                if quoted:find("\\", 1, true) then
                    if quoted:gsub("\\.", ""):find('["\\]') then
                        wrong("a \\ or \" too many")
                        entry.is_bad = true
                    end
                    quoted = quoted:gsub("\\(.)", ESCAPES)
                elseif quoted:find('"', 1, true) then
                    wrong('a " inside the text needs a \\ before it')
                    entry.is_bad = true
                end
                if word == "" then
                    if field then entry[field] = entry[field] .. quoted else wrong("a text without msgid or msgstr") end
                else
                    if entry.line and (word == "msgctxt" or word == "msgid" and (field ~= "msgctxt" or entry.is_bad)) then
                        finish()
                    end
                    if not WORDS[word] then
                        wrong("not understood")
                        entry.is_bad = true
                    end
                    field = word == "msgstr" and form ~= "" and tonumber(form) or word
                    entry.line = entry.line or line_no
                    if entry[field] then wrong(word .. " twice") end
                    entry[field] = quoted
                end
            end
        elseif first then
            wrong("not understood")
            entry.is_bad, entry.line = true, entry.line or line_no
        end
    end
    finish()
    return made
end

-- What a translation must have -----------------------------------------------------

local function names_in(text)
    local names = {}
    for name in text:gmatch("{([%w_]+)") do names[name] = true end
    for name in text:gmatch("%%(%d)") do names["%" .. name] = true end
    return names
end

-- one, form, plural_form: only for a text with plurals. A form that is only for one
-- number may leave it out: "one day", or the dual of Arabic.
function l10n.names_problem(text, one, translation, form, plural_form)
    local has, wanted = names_in(translation), names_in(text)
    for name in pairs(has) do
        if not wanted[name] then return name .. " isn't in the original" end
    end
    local missing
    for name in pairs(wanted) do
        if not has[name] then
            if missing or not one then return name .. " is missing" end
            missing = name
        end
    end
    if not missing then return nil end
    -- Only the count: what no other text of a plural leaves out is no count.
    local numbers, serves_zero = 0, false
    for n = 0, 200 do
        if plural_form(n) == form then
            if n == 0 then serves_zero = true else numbers = numbers + 1 end
        end
    end
    if numbers > 1 then return missing .. " is missing, and this form is for several numbers" end
    -- French "un jour" would also be said of 0; only where English is sure that 0 can't be.
    if numbers == 1 and serves_zero and names_in(one)[missing] then
        return missing .. " is missing, and this form is for 0 and 1"
    end
    return nil
end

-- One set of translations ------------------------------------------------------------

local function read_file(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local text = file:read(MOST_BYTES)
    file:close()
    return text
end

function l10n.new(options)
    local dir, read = options.dir, options.read or read_file
    local koreader = options.koreader
    local self, language, catalog = {}, nil, nil

    local function load(lang)
        language, catalog = lang, nil
        if lang == "C" or lang:match("^en%f[^%a]") then return end
        lang = lang:match("^[%w_]+") or ""
        for _i, name in ipairs({ lang, lang:match("^(%a+)_") }) do
            local ok, made = pcall(function()
                local text = read(dir .. "/" .. name .. ".po")
                -- The notes for translators are most of the file. No line numbers are needed here.
                return text and l10n.parse((text:gsub("\n#[.:][^\n]*", "")))
            end)
            if ok and made and made.count > 0 then
                -- Not needed any more.
                made.entries, made.errors = nil, nil
                catalog = made
                return
            end
        end
    end

    -- As KOReader has it, without what it puts round English texts.
    local function in_koreader(text, one, n)
        local K = koreader()
        if not K then return nil end
        local out
        if one then out = K.ngettext(one, text, n) else out = K(text) end
        for _i, english in ipairs({ text, one }) do
            if out == english or K.wrapUntranslated and out == K.wrapUntranslated(english) then return nil end
        end
        return out
    end

    local function in_catalog(ctx, text, one, n)
        local key = key_of(ctx, one or text)
        if not one then
            local out = catalog.strings[key]
            if not out then return nil end
            -- Looked at when it is needed, not all at the start.
            if l10n.names_problem(text, nil, out) then
                catalog.strings[key] = nil
                return nil
            end
            return out
        end
        local forms = catalog.plurals[key]
        if not forms or not catalog.plural_form then return nil end
        local form = catalog.plural_form(math.floor(math.abs(n)))
        local out = forms[form]
        if not out or l10n.names_problem(text, one, out, form, catalog.plural_form) then return nil end
        return out
    end

    -- Translators write plain spaces. Those that French has before ":", "?" and "»" and many
    -- languages before "%" must not end a line; KOReader's own windows show these texts, too.
    local function bound(out)
        return (out:gsub(" ([:;?!])", NBSP .. "%1"):gsub(" (\194\187)", NBSP .. "%1"):gsub("(\194\171) ", "%1" .. NBSP)
            :gsub("([%d}]) %%$", "%1" .. NBSP .. "%%"):gsub("([%d}]) %%([^%w{])", "%1" .. NBSP .. "%%%2"))
    end

    -- text: of a plural, the form for many. nil without a translation. In English every
    -- text has one: itself.
    function self.find(ctx, text, one, n)
        local K = koreader()
        local now = K and K.current_lang or "C"
        if now ~= language then load(now) end
        if now == "C" then return one and n == 1 and one or text end
        local out = catalog and in_catalog(ctx, text, one, n)
        if out then return bound(out) end
        -- KOReader doesn't know which of two uses is meant.
        if not ctx then out = in_koreader(text, one, n) end
        if not out and now:match("^en%f[^%a]") then return one and n == 1 and one or text end
        return out
    end

    -- English, in an interface that may run from right to left.
    function self.untranslated(text)
        local K = koreader()
        return K and K.wrapUntranslated and K.wrapUntranslated(text) or text
    end

    function self.gettext(text) return self.find(nil, text) or self.untranslated(text) end

    function self.ngettext(one, many, n)
        return self.find(nil, many, one, n) or self.untranslated(n == 1 and one or many)
    end

    function self.whole(texts)
        for _i, text in ipairs(texts) do
            if not self.find(nil, text) then return self.untranslated end
        end
        return self.gettext
    end

    function self.env(more)
        local env = { gettext = self.gettext, ngettext = self.ngettext, find = self.find,
            untranslated = self.untranslated }
        for name, value in pairs(more or {}) do env[name] = value end
        return env
    end

    return setmetatable(self, { __index = l10n, __call = function(_self, text) return self.gettext(text) end })
end

return l10n.new({ dir = DIR, koreader = function()
    local ok, gettext = pcall(require, "gettext")
    return ok and gettext or nil
end })
