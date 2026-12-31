-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
What in a book isn't a chapter, if the list of chapters names it: its notes, index and
glossary behind the story, and the title page, contents and preface before it. Pure: no
KOReader imports.

    backmatter.page(items) -> page|nil        items: { { depth, title, page } ... }, as KOReader has them
    backmatter.share(page, page_count) -> the end of the story as a part of the book, 0 to 1; 1: no such part
    backmatter.parts(items, page_count, book_title|nil) -> { front = { { page, is_read } ... }, story = page|nil, back = page|nil }
    backmatter.at(parts, page) -> "chapter" | "part" | "skip", page where the skipped ones end
    backmatter.of(ui), backmatter.here(ui, page) -> both for the open book, whose parts are kept

"skip" is what nobody reads for long, such as a title page; "part" is read, such as a preface
or the notes. What comes first in the book is told by the last entry near its start that is
named below. A short one with another name before that is a series page or the like, and one
with the book's own name is its title page. The few pages before the first entry are front, too.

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
        .. "suggestions for further reading|recommended reading|glossary|glossary of terms|acknowledgments|acknowledgment|acknowledgement|"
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

-- What stands before the story and is only leafed through, besides all of the above.
local LEAFED = {
    "cover|front cover|title|title page|titlepage|half title|half title page|half-title|half-title page|dedication|epigraph|"
        .. "contents|table of contents|toc|praise|advance praise|map|maps|list of maps|list of figures|list of tables|"
        .. "frontispiece|imprint|by the same author|series page|cast of characters|dramatis personae|about the book|about this book",
    "cubierta|portada|portadilla|dedicatoria|epígrafe|contenido|contenidos|mapa",
    "couverture|page de titre|dédicace|épigraphe|sommaire|carte|cartes",
    "umschlag|titel|titelseite|titelblatt|widmung|motto|inhalt|karte|karten",
    "copertina|frontespizio|dedica|epigrafe|sommario|mappa",
    "capa|folha de rosto|dedicatória|sumário", "omslag|titelpagina|opdracht|inhoud|inhoudsopgave|kaart",
    "titelsida|dedikation|innehåll|innehållsförteckning|karta", "titelblad|indhold|indholdsfortegnelse",
    "tittelside|dedikasjon|innhold|innholdsfortegnelse", "kansi|nimiö|nimiösivu|omistuskirjoitus|sisällys|sisällysluettelo",
    "okładka|strona tytułowa|dedykacja", "obálka|titulní strana|věnování", "borító|címlap|címoldal|ajánlás|mottó",
    "kapak|iç kapak|ithaf|harita", "обложка|титульная страница|титульный лист|посвящение|эпиграф|карта",
    "обкладинка|титульна сторінка|присвята|епіграф", "εξώφυλλο|σελίδα τίτλου|αφιέρωση",
    "الغلاف|صفحة العنوان|الإهداء|إهداء", "صفحه عنوان|تقدیم به", "כריכה|שער|הקדשה",
    "आवरण|मुखपृष्ठ|शीर्षक पृष्ठ|समर्पण|विषय सूची|विषय-सूची|अनुक्रम",
    "封面|扉页|书名页|版权|版权页|版权信息|目录|献词|致谢|題詞|目錄|版權頁", "表紙|扉|目次|献辞", "표지|속표지|차례|목차|판권|헌사",
}
-- What stands there and is read. No prologue: that is the story, and in some languages a preface too.
local PREFACES = {
    "preface|foreword|forward|introduction|general introduction|author's note|authors' note|note from the author|"
        .. "a note from the author|translator's note|translator's introduction|translator's preface|editor's note|"
        .. "editor's introduction|publisher's note|author's preface|note to the reader|a note to the reader|to the reader|"
        .. "a note on the text|note on the text|a note on the translation|note on the translation",
    "prefacio|introducción|presentación|nota del autor|nota de la autora|nota del traductor",
    "préface|avant-propos|note de l'auteur|note du traducteur|avertissement",
    "vorwort|geleitwort|einleitung|einführung|vorbemerkung", "prefazione|introduzione|premessa|nota dell'autore|nota del traduttore",
    "prefácio|introdução|apresentação|nota do autor|nota da autora|nota do tradutor",
    "voorwoord|woord vooraf|inleiding|ten geleide", "förord|inledning|introduktion", "forord|indledning|innledning|introduksjon",
    "esipuhe|johdanto|alkusanat", "przedmowa|wstęp|wprowadzenie|słowo wstępne|od autora|od tłumacza",
    "předmluva|úvod|slovo úvodem", "előszó|bevezetés|bevezető", "önsöz|giriş|sunuş",
    "предисловие|введение|вступление|от автора|от переводчика", "передмова|вступ|від автора|від перекладача", "εισαγωγή",
    "مقدمة|المقدمة|تمهيد|تقديم", "مقدمه|پیشگفتار|دیباچه", "הקדמה|מבוא|פתח דבר", "प्रस्तावना|भूमिका|प्राक्कथन|आमुख|दो शब्द",
    "序|序言|前言|自序|引言|导言|导论|译者序|推荐序|導言|導論|譯者序", "はじめに|まえがき|前書き|序文", "머리말|서문|들어가며|들어가는 말|작가의 말",
}
-- "Introduction to" would be the first chapter of a textbook.
local PREFACE_BEGINNINGS = "foreword by|introduction by|preface by|preface to|vorwort von|vorwort zu|préface de|prefazione di"

-- A title page may be called after what stands on it.
local TITLE_PAGE_BEGINNINGS = "translated by|illustrated by|edited by|the project gutenberg ebook of"
-- A book's name of fewer bytes says nothing at the beginning of a longer one.
local LEAST_NAME = 4

-- The last of them begins on one of the first pages, or in this first part of the book.
local FRONT_PAGES, FRONT_SHARE = 12, 0.1
-- One with another name is no chapter if it is this short: pages, or a part of the book.
local SHORT_PAGES, SHORT_SHARE = 3, 0.01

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
local is_leafed, is_preface, preface_beginnings, title_page_beginnings = {}, {}, {}, {}
for lists, known in pairs({ [LEAFED] = is_leafed, [PREFACES] = is_preface }) do
    for _, list in ipairs(lists) do
        for title in list:gmatch("[^|]+") do known[plainly(title)] = true end
    end
end
for phrase in PREFACE_BEGINNINGS:gmatch("[^|]+") do preface_beginnings[#preface_beginnings + 1] = plainly(phrase) end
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

-- "I.", "12": however short, a chapter.
local function is_number(title)
    return type(title) ~= "string" or #title > LONGEST_TITLE or plainly(title):find("^[ivxlc]*$") ~= nil
end

-- true: a preface or the like; false: only leafed through; nil: anything else.
local function front_kind(title)
    if type(title) ~= "string" or #title > LONGEST_TITLE then return nil end
    -- "1. Introduction" is a chapter.
    if title:find("^[%s%p]*%d") then return nil end
    -- "Introduction: The Long Road"
    for _, one in ipairs({ title, title:match("^([^:]+):") }) do
        local text = plainly(one)
        if is_preface[text] then return true end
        if is_leafed[text] then return false end
    end
    if is_back(title) then return false end
    return is_back(title, preface_beginnings) or nil
end

for phrase in TITLE_PAGE_BEGINNINGS:gmatch("[^|]+") do title_page_beginnings[#title_page_beginnings + 1] = plainly(phrase) end

local function name_of(title)
    local text = plainly(title):gsub("[%s%p]+", " "):gsub("^the ", ""):gsub("^an? ", "")
    return text
end

-- "Metamorphosis" in "The Metamorphosis (Legend Classics)", and the other way round.
local function is_title_page(title, book_title)
    if type(title) ~= "string" or #title > LONGEST_TITLE then return false end
    if is_back(title, title_page_beginnings) then return true end
    if type(book_title) ~= "string" or #book_title > LONGEST_TITLE then return false end
    local one, other = name_of(title), name_of(book_title)
    if #one > #other then one, other = other, one end
    return one == other and one ~= "" or #one >= LEAST_NAME and other:sub(1, #one + 1) == one .. " "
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

function backmatter.parts(items, page_count, book_title)
    local back = backmatter.page(items)
    local parts = { front = {}, back = backmatter.share(back, page_count) < 1 and back or nil }
    local top, first = math.huge, {}
    for _, item in ipairs(type(items) == "table" and items or {}) do
        if type(item) ~= "table" or not tonumber(item.page) then return parts end
        top = math.min(top, tonumber(item.depth) or 1)
    end
    for _, item in ipairs(type(items) == "table" and items or {}) do
        if (tonumber(item.depth) or 1) == top then first[#first + 1] = item end
    end
    local latest = math.max(FRONT_PAGES, FRONT_SHARE * page_count)
    local short = math.max(SHORT_PAGES, SHORT_SHARE * page_count)
    local last, kinds = 0, {}
    for i = 1, #first - 1 do
        local page = tonumber(first[i].page)
        if page > latest then break end
        local length = first[i + 1].page - page
        kinds[i] = front_kind(first[i].title)
        -- A longer one is a story that gave the book its name.
        if kinds[i] == nil and length <= short and is_title_page(first[i].title, book_title) then kinds[i] = false end
        -- With chapters below it, as under "Contents" in some files.
        if kinds[i] == false and length > latest then break end
        if kinds[i] ~= nil then last = i elseif length > short or is_number(first[i].title) then break end
    end
    local story = first[last + 1] and tonumber(first[last + 1].page)
    if not story or last == 0 and (story == 1 or story > FRONT_PAGES) then return parts end
    if story > (parts.back or page_count + 1) or story - 1 > (1 - LEAST_STORY) * page_count then return parts end
    parts.story = story
    for i = 1, last do parts.front[i] = { page = tonumber(first[i].page), is_read = kinds[i] == true } end
    return parts
end

function backmatter.at(parts, page)
    if parts.back and page >= parts.back then return "part" end
    if not parts.story or page >= parts.story then return "chapter" end
    local is_read, stop = false, parts.story
    for _, one in ipairs(parts.front) do
        if one.page <= page then
            is_read = one.is_read
        elseif one.is_read then
            stop = one.page
            break
        end
    end
    if is_read then return "part" end
    return "skip", stop
end

-- By KOReader's list, which is another table once the book is laid out again.
local kept = setmetatable({}, { __mode = "k" })

function backmatter.of(ui)
    local items, count = ui.toc and ui.toc.toc, ui.document:getPageCount()
    if type(items) ~= "table" then return { front = {} } end
    local known = kept[items]
    if not known or known.count ~= count then
        known = { count = count, parts = backmatter.parts(items, count, (ui.doc_props or {}).title) }
        kept[items] = known
    end
    return known.parts
end

function backmatter.here(ui, page) return backmatter.at(backmatter.of(ui), page) end

return backmatter
