-- SPDX-License-Identifier: AGPL-3.0-or-later
local l10n = require("readingprofile_l10n")
local phrases = require("readingprofile_phrases")

local N = "\194\160"
local GERMAN, FRENCH = "nplurals=2; plural=(n != 1);", "nplurals=2; plural=(n > 1);"
local RUSSIAN = "nplurals=3; plural=(n%10==1 && n%100!=11 ? 0 : n%10>=2 && n%10<=4 && (n%100<12 || n%100>14) ? 1 : 2);"
local ARABIC = "nplurals=6; plural=(n==0 ? 0 : n==1 ? 1 : n==2 ? 2 : n%100>=3 && n%100<=10 ? 3 : n%100>=11 ? 4 : 5);"

local function head(rule) return 'msgid ""\nmsgstr ""\n"Plural-Forms: ' .. rule .. '\\n"\n\n' end

-- { [text] = translation }, { [text] = { one, forms... } }, "ctx|text" for one with a context.
local function po(rule, texts)
    local out = { head(rule) }
    for id, to in pairs(texts) do
        local ctx, text = id:match("^([^|]*)|(.*)$")
        out[#out + 1] = (ctx and ('msgctxt "%s"\n'):format(ctx) or "")
        if type(to) == "table" then
            out[#out + 1] = ('msgid "%s"\nmsgid_plural "%s"\n'):format(to.one, text or id)
            for i, form in ipairs(to) do out[#out + 1] = ('msgstr[%d] "%s"\n'):format(i - 1, form) end
        else
            out[#out + 1] = ('msgid "%s"\nmsgstr "%s"\n'):format(text or id, to)
        end
        out[#out + 1] = "\n"
    end
    return table.concat(out)
end

-- files = { de = text }; KOReader's own texts, if any. Counts what is read.
local function make(lang, files, own)
    local asked = {}
    local koreader = setmetatable({ current_lang = lang,
        wrapUntranslated = function(text) return "<" .. text .. ">" end,
        ngettext = function(one, many, n) return "<" .. (n == 1 and one or many) .. ">" end },
        { __call = function(_, text) return own and own[text] or "<" .. text .. ">" end })
    return l10n.new({ dir = "l10n", koreader = function() return koreader end, read = function(path)
        asked[#asked + 1] = path
        return files[path:match("([^/]+)%.po$")]
    end }), asked
end

local tests = {}

tests["the plural rule of a file: every language's, and nothing that isn't a rule"] = function()
    -- { what, rule, { [n] = form } or nil }
    each_case({
        { "German", GERMAN, { [0] = 1, [1] = 0, [2] = 1 } },
        { "French, 0 as 1", FRENCH, { [0] = 0, [1] = 0, [2] = 1 } },
        { "Japanese", "nplurals=1; plural=0;", { [1] = 0, [5] = 0 } },
        { "Russian", RUSSIAN, { [1] = 0, [2] = 1, [5] = 2, [11] = 2, [21] = 0, [112] = 2 } },
        { "Arabic", ARABIC, { [0] = 0, [1] = 1, [2] = 2, [7] = 3, [11] = 4, [100] = 5 } },
        { "a bare condition", "nplurals=2; plural=n==1 || n%10==1 ? 0 : 1;", { [21] = 0, [2] = 1 } },
        { "code", "nplurals=2; plural=os.exit(1);" },
        { "code behind a rule", "nplurals=2; plural=n != 1) os.exit(1;" },
        { "a form there isn't", "nplurals=2; plural=n;" },
        { "divided by nothing", "nplurals=2; plural=n%0;" },
        { "half a rule", "nplurals=2; plural=(n==1 ? 0;" },
        { "too deep", "nplurals=2; plural=" .. ("("):rep(500) .. "n" .. (")"):rep(400) .. ";" },
        { "too many forms", "nplurals=99; plural=0;" },
        { "nothing", "" },
    }, function(row)
        local rule = l10n.plural_rule(row[2])
        assert_eq(rule ~= nil, row[3] ~= nil)
        for n, form in pairs(row[3] or {}) do assert_eq(rule(n), form, n) end
    end)
end

tests["a file edited by hand: what is sound counts, the rest is as if it weren't there"] = function()
    local good = 'msgid "Good"\nmsgstr "Gut"\n'
    -- { what, text after the head, translation of "Text" or nil }
    each_case({
        { "on several lines", 'msgid ""\n"Te"\n"xt"\nmsgstr "a\\n"\n"\\"b\\""\n', 'a\n"b"' },
        { "no empty line between", 'msgid "Text"\nmsgstr "a"\nmsgid "Other"\nmsgstr "b"\n', "a" },
        { "unsure", '#, fuzzy\nmsgid "Text"\nmsgstr "a"\n' },
        { "after an unsure one", '#, fuzzy\nmsgid "Other"\nmsgstr "b"\n\nmsgid "Text"\nmsgstr "a"\n', "a" },
        { "an old one", '#~ msgid "Text"\n#~ msgstr "a"\n' },
        { "left empty", 'msgid "Text"\nmsgstr ""\n' },
        { "a sign missing at the end", 'msgid "Text"\nmsgstr "a\n' },
        { "a \" too many", 'msgid "Text"\nmsgstr "a"b"\n' },
        { "rubbish", 'msgid "Text"\n\1\2\3\nmsgstr "a"\n' },
        { "it ends in the middle", 'msgid "Text"\n' },
        { "a second head without a rule", 'msgid ""\nmsgstr "x"\n\nmsgid "Text"\nmsgstr "a"\n', "a" },
    }, function(row)
        for _, text in ipairs({ row[2] .. "\n" .. good, good .. "\n" .. row[2] }) do
            for _, whole in ipairs({ head(GERMAN) .. text, "\239\187\191" .. (head(GERMAN) .. text):gsub("\n", "\r\n") }) do
                local made = l10n.parse(whole)
                assert_eq(made.strings.Text, row[3])
                assert_eq(made.forms, 2)
                if not row[1]:find("middle") then assert_eq(made.strings.Good, "Gut") end
            end
        end
    end)
    assert_eq(l10n.parse(head(RUSSIAN) .. 'msgid "a"\nmsgid_plural "b"\nmsgstr[0] "x"\nmsgstr[1] "y"\n').count, 0,
        "a plural with a form missing")
end

tests["one file is read, once, for KOReader's language; none in English"] = function()
    local files = { de = po(GERMAN, { Text = "de" }), pt_BR = po(FRENCH, { Text = "br" }), fr = "\0\1rubbish",
        it_IT = "", it = po(GERMAN, { Text = "it" }) }
    -- { KOReader's language, what "Text" is, the files asked for }
    each_case({
        { "C", "Text", {} }, { "en_GB", "Text", {} }, { "en_US.utf8", "Text", {} },
        { "de", "de", { "l10n/de.po" } }, { "de_AT.utf8", "de", { "l10n/de_AT.po", "l10n/de.po" } },
        { "pt_BR", "br", { "l10n/pt_BR.po" } }, { "pt_PT", "<Text>", { "l10n/pt_PT.po", "l10n/pt.po" } },
        { "fr", "<Text>", { "l10n/fr.po" } }, { "it_IT", "it", { "l10n/it_IT.po", "l10n/it.po" } },
        { "../../x", "<Text>", { "l10n/.po" } },
    }, function(row)
        local _, asked = make(row[1], files)
        assert_eq({ _("Text"), _("Text") }, { row[2], row[2] })
        if row[1] ~= "../../x" then assert_eq(asked, row[3]) else assert_eq(asked[1]:find("..", 1, true), nil) end
    end)
end

tests["ours first, then KOReader's, then English"] = function()
    local _ = make("de", { de = po(GERMAN, { Ours = "Unser", ["use|Done"] = "Fertig um", ["%1 left"] = "noch %1",
        ["%1 pages"] = { one = "%1 page", "%1 Seite", "%1 Seiten" }, ["%1 of %2"] = "%1 von" }) },
        { Ours = "falsch", Cancel = "Abbrechen", Done = "Fertig", Shown = "Gezeigt" })
    assert_eq({ _("Ours"), _("Cancel"), _("New") }, { "Unser", "Abbrechen", "<New>" })
    assert_eq({ _.ngettext("%1 page", "%1 pages", 1), _.ngettext("%1 page", "%1 pages", 7) }, { "%1 Seite", "%1 Seiten" })
    assert_eq(_("%1 of %2"), "<%1 of %2>", "a number lost in translation")
    assert_eq(_.find("use", "Done"), "Fertig um")
    assert_eq(_.find("another use", "Cancel"), nil, "KOReader can't know which use is meant")
    assert_eq(_.whole({ "Ours", "%1 left" })("%1 left"), "noch %1")
    assert_eq(_.whole({ "Ours", "New" })("Ours"), "<Ours>", "a line of parts is in one language")
end

tests["what a translation may leave out"] = function()
    local one, many = "{n} page of {title:of}", "{n} pages of {title:of}"
    -- { what, rule, form, translation, is it good }
    each_case({
        { "all there", GERMAN, 1, "{n} Seiten von {title:of}", true },
        { "one day", GERMAN, 0, "eine Seite von {title:of}", true },
        { "the number of many", GERMAN, 1, "Seiten von {title:of}", false },
        { "Russian 1, 21, 31", RUSSIAN, 0, "страница {title:of}", false },
        { "French 0 and 1", FRENCH, 0, "une page de {title:of}", false },
        { "the two of Arabic", ARABIC, 2, "صفحتان من {title:of}", true },
        { "a name of its own", GERMAN, 1, "{n} Seiten von {titel}", false },
        { "two missing", GERMAN, 0, "eine Seite", false },
    }, function(row)
        assert_eq(l10n.names_problem(many, one, row[4], row[3], (l10n.plural_rule(row[2]))) == nil, row[5])
    end)
    assert_eq(l10n.names_problem("{a} {b}", nil, "{a}") ~= nil, true)
end

local SENTENCE = "You read for {read_s:length_for}, on {days} days."
local function german(more, without)
    local texts = {
        [SENTENCE] = { one = "You read for {read_s:length_for}, on one day.", "{read_s:length_for} gelesen, an einem Tag.",
            "{read_s:length_for} gelesen, an {days} Tagen." },
        ["for how long|{n} hours"] = { one = "{n} hour", "{n} Stunde", "{n} Stunden" },
        ["for how long|{n} minutes"] = { one = "{n} minute", "{n} Minute", "{n} Minuten" },
        ["{hours} {minutes}"] = "{hours} und {minutes}",
    }
    for id, to in pairs(more or {}) do texts[id] = to end
    if without then texts[without] = nil end
    return make("de", { de = po(GERMAN, texts) }, { Monday = "Montag" }).env({ is_24h = true })
end

tests["a sentence is all in one language, and never half there"] = function()
    local ENGLISH = "<You read for 2 hours 5 minutes, on 3 days.>"
    -- { what, texts changed, text left out, the sentence }
    each_case({
        { "all there", {}, nil, "2 Stunden und 5 Minuten gelesen, an 3 Tagen." },
        { "without the word for minutes", {}, "for how long|{n} minutes", ENGLISH },
        { "without the way they are joined", {}, "{hours} {minutes}", ENGLISH },
        { "without the sentence", {}, SENTENCE, ENGLISH },
        { "a kind there isn't", { [SENTENCE] = { one = "You read for {read_s:length_for}, on one day.",
            "{read_s:lang} gelesen, an einem Tag.", "{read_s:lang} gelesen, an {days} Tagen." } }, nil, ENGLISH },
        { "a kind for other values", { [SENTENCE] = { one = "You read for {read_s:length_for}, on one day.",
            "{read_s:date} gelesen, an einem Tag.", "{read_s:date} gelesen, an {days} Tagen." } }, nil, ENGLISH },
        { "a name in the plugin's words translated", { ["for how long|{n} hours"] = { one = "{n} hour", "{n} Stunde",
            "{Zahl} Stunden" } }, nil, ENGLISH },
    }, function(row)
        local text = phrases.text("quiet.s1", { read_s = 7500, days = 3 }, german(row[2], row[3]), 2)
        assert_eq((text:gsub(N, " ")), row[4])
    end)
    -- Without a file of ours KOReader may know a word of the sentence.
    assert_eq(phrases.text("tell.weekday.big", { day = 20787 }, german()), "<Monday comes first>")
end

tests["what other languages need: cases, halves, the first of a month, 21 as 1, other full stops"] = function()
    local russian = make("ru", { ru = po(RUSSIAN, {
        ["About {left_s:rough} left"] = "Осталось около {left_s:rough}",
        ["about|{n} hours"] = { one = "{n} hour", "{n} часа", "{n} часов", "{n} часов" },
        ["about|{n} minutes"] = { one = "{n} minute", "{n} минуты", "{n} минут", "{n} минут" },
        ["about|{n} and a half hours"] = { one = "{n} and a half hours", "{n},5 часа", "{n},5 часа", "{n},5 часа" },
        ["That is about {weeks:weeks} of your usual reading."] = "Это около {weeks:weeks} обычного чтения.",
        ["about|{n} weeks"] = { one = "{n} week", "{n} недели", "{n} недель", "{n} недель" },
        ["about|{n} and a half weeks"] = { one = "{n} and a half weeks", "{n},5 недели", "{n},5 недели", "{n},5 недели" },
        ["You finished {title:object}"] = "Вы закончили {title:object}",
        ["what you read|this book"] = "эту книгу", ["“{title}”"] = "« {title} »",
        ["{title:start}. You are in the last chapter."] = "{title:start}。 Последняя глава.", ["This book"] = "Эта книга",
        ["You read on {days} of the last 7 days. Usually it’s {usual_days}."] = "{days} из 7 дней. Обычно {usual_days:days}.",
        ["{n} days"] = { one = "{n} day", "{n} день", "{n} дня", "{n} дней" },
        ["Since {day:date}. The last one was {title}."] = "С {day:date}. Последняя: {title}.",
        ["{d} {month}"] = "{d} {month}", ["first of the month|{d} {month}"] = "{d}-го {month}", ["December"] = "декабря",
        ["Still reading at {at:clock}"] = "Чтение в {at:clock}", ["{h}:{m}"] = "{h} ч {m}",
    }) }).env({ is_24h = true, today = 20800 })
    each_case({
        { "Осталось около 1 часа", "book.left", { left_s = 3600 } },
        { "Осталось около 3,5 часа", "book.left", { left_s = 12600 } },
        { "Осталось около 21 часа", "book.left", { left_s = 75600 } },
        { "Это около 21 недели обычного чтения.", "book.weeks", { weeks = 21 } },
        { "Это около 1,5 недели обычного чтения.", "book.weeks", { weeks = 1.5 } },
        { "Вы закончили эту книгу", "done.big", {} },
        { "Вы закончили « Кто? »", "done.big", { title = "Кто?" } },
        { "Кто? Последняя глава.", "book.where", { title = "Кто?", todo = 1 }, 3 },
        { "Дом。 Последняя глава.", "book.where", { title = "Дом", todo = 1 }, 3 },
        { "4 из 7 дней. Обычно 2 дня.", "form.D", { days = 4, usual_days = 2 }, 1 },
        { "С 6 декабря. Последняя: « Дом ».", "tell.finished.s1", { day = 20793, title = "Дом" } },
        { "С 1-го декабря. Последняя: « Дом ».", "tell.finished.s1", { day = 20788, title = "Дом" } },
        { "Чтение в 1 ч 05", "tell.late.big", { at = 65 } },
    }, function(row)
        assert_eq((phrases.text(row[2], row[3], russian, row[4]):gsub(N, " ")), row[1])
    end)
end

tests["12 hours: a word for each part of the day; where a headline breaks; spaces that hold"] = function()
    local BREAK = "\u{200B}"
    local function hour(part) return "12-hour clock, " .. part end
    local chinese = make("zh_CN", { zh_CN = po("nplurals=1; plural=0;", {
        ["{percent}% of your reading happens after {from:hour}."] = "你有 {percent} % 的阅读在 {from:hour} 之后。",
        [hour("1 to 3 at night") .. "|{h} am"] = "凌晨 {h} 点", [hour("4 and 5 in the morning") .. "|{h} am"] = "清晨 {h} 点",
        [hour("6 to 11 in the morning") .. "|{h} am"] = "上午 {h} 点",
        [hour("1 to 3 in the afternoon") .. "|{h} pm"] = "午后 {h} 点", [hour("4 and 5 in the afternoon") .. "|{h} pm"] = "下午 {h} 点", [hour("6 and 7 in the evening") .. "|{h} pm"] = "傍晚 {h} 点",
        [hour("8 to 11 in the evening") .. "|{h} pm"] = "晚上 {h} 点", [hour("midnight") .. "|12 am"] = "午夜",
        [hour("noon") .. "|12 pm"] = "中午", ["Still reading at {at:clock}"] = "{at:clock} |还在读", ["{time} pm"] = "下午{time}",
        ["You finished {title:object}"] = "你读完了 : |{title:object}", ["“{title}”"] = "« {title} »",
    }) })
    local function text(more, ...) return (phrases.text(select(1, ...), select(2, ...), chinese.env(more), select(3, ...))) end
    each_case({ { 0, "午夜" }, { 3, "凌晨 3 点" }, { 4, "清晨 4 点" }, { 6, "上午 6 点" }, { 11, "上午 11 点" }, { 12, "中午" }, { 13, "午后 1 点" }, { 16, "下午 4 点" },
        { 17, "下午 5 点" }, { 18, "傍晚 6 点" }, { 20, "晚上 8 点" }, { 23, "晚上 11 点" } }, function(row)
        assert_eq((text({}, "noun.owl", { percent = 55, from = row[1] }, 1) or ""):gsub(N, " "),
            "你有 55 % 的阅读在" .. row[2] .. "之后。")
    end)
    -- A title is never touched, and only a headline has the places where it may break.
    assert_eq(text({ breaks = true }, "done.big", { title = "a | b ?" }), "你读完了" .. N .. ": " .. BREAK .. "«" .. N .. "a | b ?" .. N .. "»")
    assert_eq(text({}, "tell.late.big", { at = 1300 }), "下午9:40 还在读")
    assert_eq(phrases.text("tell.late.big", { at = 1300 }, {}):gsub(N, " "), "Still reading at 9:40 pm")
end

return tests
