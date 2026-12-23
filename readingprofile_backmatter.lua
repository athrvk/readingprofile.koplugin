-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Where the story of a book ends: before its notes, index, glossary, previews and the
like, if the list of chapters names them. Pure: no KOReader imports.

    backmatter.page(items) -> page|nil        items: { { depth, title, page } ... }, as KOReader has them
    backmatter.share(page, page_count) -> the end of the story as a part of the book, 0 to 1; 1: no such part

Only the last entries of the first level count, as many in a row as are named below. A
title has to be one of these as a whole, or begin with one of a few fixed phrases: a
chapter called "Notes from the Harbour" is a chapter. What belongs to the story isn't
in the lists: an epilogue, an afterword, an appendix, an author's note.

Being wrong costs little. Whoever reads on there is recorded as ever, and the chapter
line goes on.
]]

local backmatter = {}

-- A book that would be mostly back matter is something else, such as a book of notes.
local LEAST_STORY = 0.5
-- In bytes. No name of such a part is longer, and an odd one could take minutes to look at.
local LONGEST_TITLE = 200

-- Whole titles, by language: those of data/common_words_*.txt. Capitals and accents don't
-- matter, nor numbers and full stops around them.
local TITLES = {
    en = "index|general index|subject index|index of names|name index|notes|endnotes|end notes|footnotes|chapter notes|"
        .. "source notes|notes and references|notes and sources|references|sources|bibliography|"
        .. "select bibliography|selected bibliography|works cited|further reading|suggested reading|"
        .. "suggestions for further reading|recommended reading|glossary|glossary of terms|acknowledgments|"
        .. "acknowledgements|about the author|about the authors|about the translator|about the publisher|"
        .. "about the type|a note on the type|copyright|copyright page|copyright notice|credits|photo credits|"
        .. "picture credits|image credits|illustration credits|permissions|colophon|discussion questions|"
        .. "questions for discussion|reading group guide|reading group questions|transcriber's note|"
        .. "transcriber's notes|advertisements|newsletter|preview|list of illustrations|uncopyright|"
        .. "license|licence",
    es = "índice|índice alfabético|índice analítico|índice onomástico|índice de nombres|notas|notas finales|"
        .. "notas al pie|referencias|fuentes|bibliografía|glosario|agradecimientos|sobre el autor|sobre la autora|"
        .. "acerca del autor|acerca de la autora|créditos|derechos de autor|colofón|lecturas recomendadas",
    fr = "index|index des noms|notes|notes de fin|notes de bas de page|références|sources|bibliographie|glossaire|"
        .. "remerciements|à propos de l'auteur|à propos de l'autrice|l'auteur|du même auteur|de la même autrice|"
        .. "table des matières|crédits|copyright|colophon|achevé d'imprimer",
    de = "register|index|personenregister|sachregister|namensregister|namenregister|stichwortverzeichnis|anmerkungen|"
        .. "endnoten|fußnoten|quellen|quellenverzeichnis|quellennachweis|literatur|literaturverzeichnis|"
        .. "bibliografie|bibliographie|glossar|danksagung|danksagungen|dank|über den autor|über die autorin|"
        .. "über den verfasser|über die verfasserin|bildnachweis|impressum|leseprobe|inhaltsverzeichnis",
    it = "indice|indice analitico|indice dei nomi|note|note a piè di pagina|riferimenti|fonti|bibliografia|"
        .. "glossario|ringraziamenti|l'autore|l'autrice|sull'autore|sull'autrice|dello stesso autore|crediti|colophon",
    pt = "índice|índice remissivo|índice onomástico|notas|notas de rodapé|notas finais|referências|"
        .. "referências bibliográficas|fontes|bibliografia|glossário|agradecimentos|sobre o autor|sobre a autora|"
        .. "créditos|ficha técnica|direitos autorais|colofão",
    nl = "register|index|personenregister|zakenregister|noten|voetnoten|eindnoten|aantekeningen|bronnen|"
        .. "literatuur|literatuurlijst|bibliografie|verklarende woordenlijst|woordenlijst|dankwoord|over de auteur|"
        .. "colofon|van dezelfde auteur",
    sv = "register|index|personregister|sakregister|noter|slutnoter|fotnoter|anmärkningar|källor|"
        .. "källförteckning|litteratur|litteraturförteckning|bibliografi|ordlista|ordförklaringar|tack|författarens tack|"
        .. "om författaren|kolofon",
    da = "register|indeks|personregister|stikordsregister|noter|slutnoter|fodnoter|kilder|litteratur|"
        .. "litteraturliste|bibliografi|ordliste|ordforklaringer|tak|forfatterens tak|om forfatteren|kolofon",
    nb = "register|indeks|personregister|stikkordregister|noter|sluttnoter|fotnoter|kilder|litteratur|"
        .. "litteraturliste|bibliografi|ordliste|ordforklaringer|takk|forfatterens takk|om forfatteren|kolofon",
    fi = "hakemisto|henkilöhakemisto|asiahakemisto|viitteet|loppuviitteet|alaviitteet|lähteet|lähdeluettelo|"
        .. "kirjallisuus|kirjallisuusluettelo|sanasto|kiitokset|kirjailijasta|tietoja kirjailijasta",
    pl = "indeks|indeks nazwisk|indeks osób|skorowidz|przypisy|przypisy końcowe|źródła|bibliografia|słownik|"
        .. "słowniczek|glosariusz|podziękowania|o autorze|o autorce|spis treści|strona redakcyjna|stopka redakcyjna",
    cs = "rejstřík|jmenný rejstřík|věcný rejstřík|poznámky|vysvětlivky|prameny|zdroje|literatura|použitá literatura|"
        .. "bibliografie|slovníček|slovníček pojmů|poděkování|o autorovi|o autorce|tiráž|obsah",
    hu = "tárgymutató|névmutató|mutató|jegyzetek|végjegyzetek|lábjegyzetek|források|irodalom|irodalomjegyzék|"
        .. "bibliográfia|szójegyzék|szószedet|köszönetnyilvánítás|köszönet|a szerzőről|kolofon|impresszum|tartalom|"
        .. "tartalomjegyzék",
    tr = "dizin|notlar|son notlar|dipnotlar|kaynaklar|kaynakça|bibliyografya|sözlük|sözlükçe|teşekkür|teşekkürler|"
        .. "yazar hakkında|künye|içindekiler",
    ru = "указатель|именной указатель|предметный указатель|алфавитный указатель|примечания|сноски|комментарии|"
        .. "источники|литература|список литературы|библиография|глоссарий|словарь|благодарности|об авторе|"
        .. "выходные данные|оглавление|содержание",
    uk = "покажчик|іменний покажчик|предметний покажчик|алфавітний покажчик|примітки|виноски|коментарі|джерела|"
        .. "література|список літератури|бібліографія|глосарій|словник|подяки|подяка|про автора|про авторку|"
        .. "вихідні дані|зміст",
    el = "ευρετήριο|ευρετήριο ονομάτων|σημειώσεις|υποσημειώσεις|πηγές|βιβλιογραφία|γλωσσάρι|γλωσσάριο|λεξιλόγιο|"
        .. "ευχαριστίες|σχετικά με τον συγγραφέα|για τον συγγραφέα|ο συγγραφέας|η συγγραφέας|περιεχόμενα",
    -- These three: as they stand in books on Wikisource.
    ar = "فهرس|الفهرس|الفهرس العام|فهارس|المحتويات|جدول المحتويات|المراجع|بعض المراجع|أسماء المصادر|بعض المصادر والمراجع|"
        .. "فهرس الكتب والمراجع|فهرس المواضع والأماكن",
    fa = "فهرست|فهرست اسامی|فهرست نامها|فهرست نامهای خاص|فهرست اعلام|فهرست اسامی رجال|فهرست اسامی کتب|فهرست اسامی اماکن|"
        .. "فهرست اختصارات|فهرست مطالب کتاب|واژه‌نامه|نسخ بدل",
    he = "מפתח|מפתחות|לוח מפתחות|מפתח המקורות|מפתח אלפביתי|תוכן|תוכן העניינים|תוכן הספר|ביבליוגרפיה|הערות|הערות נוסח|"
        .. "מקורות נוספים",
    hi = "अनुक्रमणिका|शब्दानुक्रमणिका|सूची|टिप्पणियाँ|टिप्पणियां|पाद टिप्पणियाँ|संदर्भ|सन्दर्भ|संदर्भ सूची|संदर्भ ग्रंथ|"
        .. "ग्रंथ सूची|शब्दावली|शब्दार्थ|आभार|लेखक परिचय|लेखक के बारे में",
}

-- These end a file at whatever level they are; notes at a deeper one may be those of a chapter.
local LICENCES = "the full project gutenberg license|project gutenberg license|pg license|pg licence"

-- Phrases a title may begin with; something follows, such as a name or another title.
local BEGINNINGS = "also by|other books by|more books by|about the author|praise for|excerpt from|"
    .. "an excerpt from|a preview of|preview of|a sneak peek|sneak peek|"
    .. LICENCES .. "|otros libros de|otras obras de|du même auteur|"
    .. "leseprobe aus|leseprobe zu|weitere bücher von|weitere titel von|dello stesso autore|outros livros de|"
    .. "andere boeken van|другие книги|інші книги"

-- One spelling for a title --------------------------------------------------------------

-- Small letters with and without a mark, by what they are written as here.
local PLAIN = {}
for plain, marked in ([[
a àáâãäåāăą  ae æ  c çćĉċč  d ďđð  e èéêëēĕėęě  g ĝğġģ  h ĥħ  i ìíîïĩīĭįı  j ĵ  k ķ  l ĺļľŀł  n ñńņň
o òóôõöøōŏő  oe œ  r ŕŗř  s śŝşšș  ss ß  t ţťŧț  u ùúûüũūŭůűų  w ŵ  y ýÿŷ  z źżž
α ά  ε έ  η ή  ι ίϊΐ  ο ό  υ ύϋΰ  ω ώ  σ ς  е ё  и й  і ї
]]):gmatch("(%S+)%s+(%S+)") do
    for letter in marked:gmatch("[\194-\244][\128-\191]*") do PLAIN[letter] = plain end
end

local function utf8(cp)
    return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
end

-- Capitals of two bytes, by how far on their small letters are.
local SMALL = { ["\204\128"] = "" }
local function capitals(first, last, further, step)
    for cp = first, last, step or 1 do SMALL[utf8(cp)] = utf8(cp + further) end
end
capitals(0xC0, 0xD6, 32)
capitals(0xD8, 0xDE, 32)
capitals(0x100, 0x136, 1, 2)
capitals(0x139, 0x147, 1, 2)
capitals(0x14A, 0x176, 1, 2)
capitals(0x179, 0x17D, 1, 2)
capitals(0x218, 0x21A, 1, 2)
capitals(0x391, 0x3AB, 32)
capitals(0x410, 0x42F, 32)
capitals(0x400, 0x40F, 80)
capitals(0x490, 0x490, 1)
for capital, small in pairs({ ["Ά"] = "ά", ["Έ"] = "έ", ["Ή"] = "ή", ["Ί"] = "ί", ["Ό"] = "ό", ["Ύ"] = "ύ",
    ["Ώ"] = "ώ", ["Ÿ"] = "ÿ", ["İ"] = "i" }) do
    SMALL[capital] = small
end
-- Marks that stand on their own after a letter.
for cp = 0x300, 0x36F do SMALL[utf8(cp)] = "" end

local function plainly(title)
    local text = title:gsub("\226\128[\152\153]", "'"):gsub("\194\160", " "):gsub("\194\173", "")
        :gsub("\226\132\162", "")
        :gsub("\226\128[\147\148\156-\158]", " "):gsub("\194[\171\187]", " "):lower()
    text = text:gsub("[\195-\212][\128-\191]", function(letter)
        letter = SMALL[letter] or letter
        return PLAIN[letter] or letter
    end)
    -- Numbers and stops around it: "12. Notes", "[Index]".
    text = text:gsub("^[%s%d%p]+", ""):gsub("[%s%d%p]+$", ""):gsub("%s+", " ")
    return text
end

local is_title, beginnings, licences = {}, {}, {}
for _, list in pairs(TITLES) do
    for title in list:gmatch("[^|]+") do is_title[plainly(title)] = true end
end
for phrase in BEGINNINGS:gmatch("[^|]+") do beginnings[#beginnings + 1] = plainly(phrase) end
for phrase in LICENCES:gmatch("[^|]+") do licences[#licences + 1] = plainly(phrase) end

local function is_back(title, phrases)
    if type(title) ~= "string" or #title > LONGEST_TITLE then return false end
    local text = plainly(title)
    if not phrases and is_title[text] then return true end
    for _, phrase in ipairs(phrases or beginnings) do
        if text:sub(1, #phrase) == phrase and (#text == #phrase or text:find("^[%s%p]", #phrase + 1)) then
            return true
        end
    end
    return false
end

-- The answers -----------------------------------------------------------------------------

function backmatter.page(items)
    if type(items) ~= "table" then return nil end
    local top = math.huge
    for _, item in ipairs(items) do
        if type(item) ~= "table" then return nil end
        top = math.min(top, tonumber(item.depth) or 1)
    end
    local page
    local last = items[#items]
    if last and (tonumber(last.depth) or 1) > top and is_back(last.title, licences) then page = tonumber(last.page) end
    for i = #items, 1, -1 do
        local item = items[i]
        if (tonumber(item.depth) or 1) == top then
            if not is_back(item.title) then return page end
            page = tonumber(item.page)
            if not page then return nil end
        end
    end
    -- Nothing else in the list: then it says nothing.
    return nil
end

function backmatter.share(page, page_count)
    if not page or not page_count or page_count <= 0 then return 1 end
    local share = (page - 1) / page_count
    return share >= LEAST_STORY and share < 1 and share or 1
end

return backmatter
