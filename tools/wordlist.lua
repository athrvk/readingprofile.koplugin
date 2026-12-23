-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Makes the lists of common words that readingprofile_textstats.lua uses to count
uncommon ones. Runs on a PC, once per language and only when a list changes.
Run it from the repository's folder. The commands: docs/wordlist.md.

    luajit tools/wordlist.lua --count 5000 --extra words.txt --out list.txt book.txt ...
    luajit tools/wordlist.lua --lang fr --sentences fra.tsv --out list.txt book.txt ...

The books are plain text in the public domain. A word's score is the mean of
its share in each book, so one long book can't push its own words up, and a
word must be in several of the books.

Without --lang it makes the English list: only words that start with a small
letter count, which leaves names out. Hyphenated words count as their parts, as
textstats looks at them the same way.

With --lang, textstats itself finds the words, so that the list holds what it
will look up. The score is half the share in the books and half the share in
the sentences (Tatoeba's: number, language, sentence, with tabs between), or
the share in the sentences alone if there are no books. If too few words are
used often enough, rarer ones from the sentences fill the list up.

Options:
    --count N       how many words (5000, or 8000 with --lang)
    --out FILE      where the list goes
    --extra FILE    more words, always in the list
    --holdout       make the list without every fifth book, and print the share
                    of uncommon words in those
    --check FILE    print the share of uncommon words in this text; can be repeated
    --names-from F  sentences in another language, to tell names from nouns with
                    a capital (German, old Danish); two or more
    --dropped FILE  write the words left out as names, the most common first
]]

local count, books, checks, name_sources = nil, {}, {}, {}
local lang, extra_path, out_path, sentences_path, dropped_path, holdout
do
    local i = 1
    while arg[i] do
        local value = arg[i + 1]
        if arg[i] == "--holdout" then holdout = true
        elseif arg[i]:sub(1, 2) == "--" then
            assert(value, arg[i] .. " needs a value")
            if arg[i] == "--count" then count = assert(tonumber(value), "--count needs a number")
            elseif arg[i] == "--lang" then lang = value
            elseif arg[i] == "--extra" then extra_path = value
            elseif arg[i] == "--out" then out_path = value
            elseif arg[i] == "--sentences" then sentences_path = value
            elseif arg[i] == "--names-from" then name_sources[#name_sources + 1] = value
            elseif arg[i] == "--dropped" then dropped_path = value
            elseif arg[i] == "--check" then checks[#checks + 1] = value
            else error("unknown option " .. arg[i]) end
            i = i + 1
        else books[#books + 1] = arg[i] end
        i = i + 1
    end
    assert((out_path or holdout or #checks > 0) and (#books > 0 or sentences_path),
        "usage: --out list.txt book.txt ...")
    count = count or (lang and 8000 or 5000)
end

local NAMES = { fr = "French", de = "German", es = "Spanish", it = "Italian", pt = "Portuguese",
    nl = "Dutch", fi = "Finnish", sv = "Swedish", da = "Danish", el = "Greek", hu = "Hungarian",
    hi = "Hindi", ru = "Russian", tr = "Turkish", pl = "Polish", uk = "Ukrainian", cs = "Czech",
    nb = "Norwegian" }
assert(not lang or NAMES[lang], "unknown language")
assert(lang ~= "de" or #name_sources >= 2, "German needs --names-from twice or more")

-- What a word of the language is written with. Leaves out words of other
-- scripts. The bytes from 128 to 191 go on with a character.
local LETTERS = {
    el = "^[\206\207\128-\191]+$",
    ru = "^[\208\209\128-\191]+$",
    uk = "^[\208-\210\128-\191']+$",
    hi = "^[\224\128-\191]+$",
}
local LATIN = "^[a-z\195-\200\128-\191]+$"

-- German nouns have a capital like names. So a word is only taken for a name if
-- it rarely follows one of these, which come before nouns, and if it is a name
-- in other languages too (--names-from). Either test alone also catches nouns.
local BEFORE_NOUN = {}
for word in ([[
    der die das den dem des ein eine einen einem einer eines
    kein keine keinen keinem keiner keines am im zum zur vom beim ins ans
    mein meine meinen meinem meiner meines dein deine deinen deinem deiner deines
    sein seine seinen seinem seiner seines ihr ihre ihren ihrem ihrer ihres
    unser unsere unseren unserem unserer unseres euer eure euren eurem eurer
    dieser diese dieses diesen diesem jeder jede jedes jeden jedem
    viel viele vielen wenig wenige mehr alle allen aller einige einigen mehrere
    zwei drei vier fünf sechs sieben acht neun zehn zwanzig hundert
]]):gmatch("%S+") do BEFORE_NOUN[word] = true end

-- Hindi has no capitals, so the first names among the common words of its
-- sentences are listed here. Places stay in: nothing marks them as names.
local HINDI_NAMES = [[
    टॉम टौम मैरी मॅरी जॉन जिम जैक केट केन डिक बॉब टोनी यान्नी लैला सामी रामू फादिल मेन्नाद जिरी रिमा स्कुरा
    अली अहमद अॅन अॅन्डर्सन आकिको एंथनी एमिली ऐन कान्जी कार्दशियन कार्ल किम केनी कैथी कैरल गंगाधर चार्ल्स जिमी जेन जेम्स जेरी
    जैक्सन टेरेसा डॅन तनिन्ना दानिया दुर्रानी फरशाद माइक माईक मारिका मारिया मासाओ मीणा यामादा यास्मिन यिदिर यूमी
    रीमा रेक्स लिंडा लौरी वांग साचिको सिलया सैली हाशिमोतो हितोमी हिरोशी
]]

local function read(path)
    local file = assert(io.open(path, "rb"))
    local text = file:read("*a")
    file:close()
    return text
end

-- Project Gutenberg puts its own text around the book.
local function body(text)
    local _, from = text:find("%*%*%* ?START OF TH[^\n]*\n")
    local to = text:find("%*%*%* ?END OF TH")
    return text:sub((from or 0) + 1, (to or #text + 1) - 1)
end

-- One line per paragraph, as in an e-book. textstats ends a sentence at the
-- end of a line.
local function unwrap(text)
    return (text:gsub("\r", ""):gsub("([^\n])\n([^\n])", "%1 %2"))
end

local function is_held_out(i) return holdout and i % 5 == 1 end

-- The English way ------------------------------------------------------------

local score, seen_in, used = {}, {}, 0
local spare = {}    -- word -> score, to fill up a list that would be too short

local function gather_english()
    for i, path in ipairs(books) do
        if not is_held_out(i) then
            local text = body(read(path)):gsub("\226\128\153", "'")
            local own, total = {}, 0
            for word in text:gmatch("[%a\128-\255][%a'\128-\255]*") do
                word = word:gsub("'+$", ""):gsub("'s$", "")
                if word:find("^%l[%l']*$") or word == "I" or word:find("^I'%l+$") then
                    word = word:lower()
                    own[word] = (own[word] or 0) + 1
                    total = total + 1
                end
            end
            assert(total > 1000, path .. ": too little text")
            used = used + 1
            for word, n in pairs(own) do
                score[word] = (score[word] or 0) + n / total
                seen_in[word] = (seen_in[word] or 0) + 1
            end
        end
    end
    for word in pairs(score) do
        if seen_in[word] * 4 < used then score[word] = nil end
    end
end

-- The other languages: textstats finds the words -------------------------------

package.path = "./?.lua;" .. package.path
local textstats = require("readingprofile_textstats")

local MIN_BOOK_WORDS = 6000     -- a shorter book has too few to give shares
local MIN_SENTENCE_USES = 5
local MIN_SPARE_USES = 2        -- if the list would be too short otherwise
local NAME_SHARE = 0.9          -- of the uses inside a sentence, with a capital

-- Counts of one source. Only a word after a plain space, inside a sentence,
-- says something about its capital.
local function new_counts()
    return { total = 0, uses = {}, capital = {}, small = {}, after = {}, capitals = 0, smalls = 0 }
end

local letters = LETTERS[lang] or LATIN

local function add_text(counts, text)
    local uses, capital, small, after = counts.uses, counts.capital, counts.small, counts.after
    local last_word, last_end = nil, 0
    textstats.count(text, lang, function(parts, has_capital, first_in_sentence, first, last)
        for i = 1, #parts do
            local word = parts[i]
            if word:find(letters) then uses[word] = (uses[word] or 0) + 1 end
        end
        counts.total = counts.total + #parts
        if not first_in_sentence and first == last_end + 2 and text:byte(first - 1) == 32 then
            if not has_capital then
                for i = 1, #parts do small[parts[i]] = (small[parts[i]] or 0) + 1 end
                counts.smalls = counts.smalls + 1
            elseif #parts == 1 then     -- in d'Artagnan, only one part is a name
                local word = parts[1]
                capital[word] = (capital[word] or 0) + 1
                counts.capitals = counts.capitals + 1
                if BEFORE_NOUN[last_word] then after[word] = (after[word] or 0) + 1 end
            end
        end
        last_word, last_end = parts[#parts], last
    end)
end

local function read_sentences(path)
    local counts = new_counts()
    local batch = {}
    for line in io.lines(path) do
        batch[#batch + 1] = line:match("^[^\t]*\t[^\t]*\t([^\t\r]*)")
        if #batch == 2000 then
            add_text(counts, table.concat(batch, "\n"))
            batch = {}
        end
    end
    add_text(counts, table.concat(batch, "\n"))
    return counts
end

local function is_name(counts, word, min_uses)
    local capitals = counts.capital[word] or 0
    local uses = capitals + (counts.small[word] or 0)
    return uses >= min_uses and capitals >= NAME_SHARE * uses
end

local function gather()
    local all = {}
    for i, path in ipairs(books) do
        if not is_held_out(i) then
            local counts = new_counts()
            add_text(counts, unwrap(body(read(path))))
            if counts.total >= MIN_BOOK_WORDS then
                all[#all + 1] = counts
            else
                print(path .. ": left out, too short")
            end
        end
    end
    used = #all
    local book_share = {}
    for _, counts in ipairs(all) do
        for word, n in pairs(counts.uses) do
            book_share[word] = (book_share[word] or 0) + n / counts.total / used
            seen_in[word] = (seen_in[word] or 0) + 1
        end
    end
    local sentences = sentences_path and read_sentences(sentences_path) or new_counts()
    local weight = used > 0 and sentences_path and 0.5 or 1
    for word, share in pairs(book_share) do
        if seen_in[word] >= math.max(3, used / 6) then score[word] = weight * share end
    end
    for word, n in pairs(sentences.uses) do
        if n >= MIN_SENTENCE_USES then
            score[word] = (score[word] or 0) + weight * n / sentences.total
        elseif n >= MIN_SPARE_USES and not score[word]
                -- So few uses can't tell a name, so it must be seen with a small letter.
                and (sentences.capitals == 0 or sentences.small[word]) then
            spare[word] = weight * n / sentences.total
        end
    end

    -- Names. The sentences decide if they have the word often enough. If not,
    -- the books do, except those from when Danish nouns had a capital too.
    local plain, nouns = new_counts(), 0
    for _, counts in ipairs(all) do
        if lang == "de" or counts.capitals < 0.1 * (counts.capitals + counts.smalls) then
            for _, field in ipairs({ "capital", "small", "after" }) do
                for word, n in pairs(counts[field]) do plain[field][word] = (plain[field][word] or 0) + n end
            end
        else
            nouns = nouns + 1
        end
    end
    if nouns > 0 then print(nouns .. " books have too many capitals to tell names by") end
    local others = {}
    for i, path in ipairs(name_sources) do others[i] = read_sentences(path) end
    local function name_elsewhere(word)
        local n = 0
        for _, counts in ipairs(others) do
            if is_name(counts, word, 2) then n = n + 1 end
        end
        return n >= 2
    end
    local function should_drop(word)
        local from = sentences
        if (from.capital[word] or 0) + (from.small[word] or 0) < MIN_SENTENCE_USES
                and (seen_in[word] or 0) > 0 then
            from = plain
        end
        if not from.capital[word] and not from.small[word] then return name_elsewhere(word) end
        return is_name(from, word, 1) and (lang ~= "de"
            or (from.after[word] or 0) < 0.1 * from.capital[word] and name_elsewhere(word))
    end
    local dropped = {}
    for word in pairs(score) do
        if should_drop(word) then dropped[#dropped + 1] = word end
    end
    for word in pairs(spare) do
        if should_drop(word) then spare[word] = nil end
    end
    if lang == "hi" then
        for word in HINDI_NAMES:gmatch("%S+") do
            if score[word] then dropped[#dropped + 1] = word end
            spare[word] = nil
        end
    end
    table.sort(dropped, function(a, b)
        if score[a] ~= score[b] then return score[a] > score[b] end
        return a < b
    end)
    for _, word in ipairs(dropped) do score[word] = nil end
    print(#dropped .. " names left out")
    if dropped_path then
        local file = assert(io.open(dropped_path, "wb"))
        file:write(table.concat(dropped, "\n"), "\n")
        file:close()
    end
end

if lang then gather() else gather_english() end

-- The list -------------------------------------------------------------------

-- The words of a table, the highest score first.
local function by_score(scores)
    local ranked = {}
    for word in pairs(scores) do ranked[#ranked + 1] = word end
    table.sort(ranked, function(a, b)
        if scores[a] ~= scores[b] then return scores[a] > scores[b] end
        return a < b
    end)
    return ranked
end
local ranked = by_score(score)
local candidates = #ranked
if candidates < count then
    for _, word in ipairs(by_score(spare)) do ranked[#ranked + 1] = word end
end

local chosen, list = {}, {}
local function choose(word)
    if not chosen[word] then
        chosen[word] = true
        list[#list + 1] = word
    end
end
for i = 1, math.min(count, #ranked) do choose(ranked[i]) end
if extra_path then
    for line in read(extra_path):gmatch("[^\r\n]+") do
        if line:sub(1, 1) ~= "#" then
            for word in line:gmatch("%S+") do choose(word) end
        end
    end
end
table.sort(list)

if out_path then
    local file = assert(io.open(out_path, "wb"))
    file:write("# Common ", lang and NAMES[lang] or "English",
        " words, one per line. Made by tools/wordlist.lua; sources: docs/wordlist.md\n")
    if sentences_path then
        file:write("# Word counts ", used > 0 and "partly " or "", "from the sentences of tatoeba.org (CC BY 2.0)\n")
    end
    file:write(table.concat(list, "\n"), "\n")
    file:close()
end
print(("%d words from %d books (%d candidates)"):format(#list, used, candidates))

-- How many words of a text aren't in the list --------------------------------

local function uncommon_share(text)
    local counts = textstats.count(text, lang or "en")
    return 100 * counts.uncommon_words / counts.words
end

textstats.set_common_words(lang or "en", chosen)
if holdout then
    local shares = {}
    for i, path in ipairs(books) do
        if is_held_out(i) then shares[#shares + 1] = uncommon_share(unwrap(body(read(path)))) end
    end
    if #shares > 0 then
        table.sort(shares)
        local middle = (shares[math.floor((#shares + 1) / 2)] + shares[math.ceil((#shares + 1) / 2)]) / 2
        print(("uncommon in %d other books: %.1f%%, from %.1f%% to %.1f%%"):format(
            #shares, middle, shares[1], shares[#shares]))
    end
end
for _, path in ipairs(checks) do
    print(("uncommon in %s: %.1f%%"):format(path:match("[^/]+$"), uncommon_share(read(path))))
end
