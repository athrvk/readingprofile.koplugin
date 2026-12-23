-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The lists of common words in data/, as textstats uses them.
local textstats = require("readingprofile_textstats")

-- size: how many words, 8,000 unless given. common: everyday words of today.
-- text: made up for this test. most: the highest share of uncommon words in it.
local LISTS = {
    en = { size = 5277, common = "the and is phone computer today",
        text = "She put her phone on the table and asked if we wanted coffee. It was late, but nobody wanted to go home." },
    fr = { common = "aujourd'hui c'est être était où ça téléphone ordinateur voiture demain",
        text = "Elle a posé son téléphone sur la table et nous a demandé si on voulait un café. C’était tard, mais personne n’avait envie de rentrer à la maison." },
    de = { common = "dass muss ist heute Haus Zeit Computer Auto müssen für",
        text = "Sie legte ihr Handy auf den Tisch und fragte, ob wir noch einen Kaffee wollten. Es war spät, aber niemand wollte nach Hause gehen. Ich glaube, dass sie heute viel Zeit hat." },
    es = { common = "está más también qué teléfono ordenador coche mañana",
        text = "Puso el teléfono sobre la mesa y nos preguntó si queríamos un café. Era tarde, pero nadie quería volver a casa." },
    it = { common = "è perché più c'è telefono computer macchina oggi",
        text = "Ha messo il telefono sul tavolo e ci ha chiesto se volevamo un caffè. Era tardi, ma nessuno voleva tornare a casa. L’acqua dell’altro bicchiere era fredda." },
    pt = { common = "não está você também telefone computador carro hoje",
        text = "Ela colocou o telefone na mesa e perguntou se queríamos um café. Era tarde, mas ninguém queria voltar para casa." },
    nl = { common = "het zijn niet computer vandaag zo'n foto's auto",
        text = "Ze legde haar telefoon op tafel en vroeg of we nog koffie wilden. Het was laat, maar niemand wilde naar huis gaan." },
    fi = { common = "on ei että myös puhelin auto tänään minä",
        text = "Hän pani puhelimen pöydälle ja kysyi, haluammeko kahvia. Oli myöhä, mutta kukaan ei halunnut mennä kotiin." },
    sv = { common = "är och inte också på dator bil idag",
        text = "Hon lade sin telefon på bordet och frågade om vi ville ha kaffe. Det var sent, men ingen ville gå hem." },
    da = { common = "så også år på være computer bil både",
        text = "Hun lagde sin telefon på bordet og spurgte, om vi ville have kaffe. Det var sent, men ingen ville gå hjem." },
    nb = { size = 4901, common = "så også ikke jeg på være bil hva",
        text = "Hun spurte om vi ville ha kaffe. Det var sent, men ingen ville gå hjem. Jeg vet ikke hva jeg skal gjøre." },
    el = { common = "είναι και δεν σήμερα τηλέφωνο υπολογιστή αυτοκίνητο ΕΙΝΑΙ",
        text = "Έβαλε το τηλέφωνο στο τραπέζι και μας ρώτησε αν θέλουμε καφέ. Ήταν αργά, αλλά κανείς δεν ήθελε να πάει σπίτι." },
    hu = { common = "és nem hogy van ma autó számítógép telefon",
        text = "Letette a telefont az asztalra, és megkérdezte, kérünk-e kávét. Késő volt, de senki sem akart haza menni." },
    hi = { size = 3721, common = "है हैं और नहीं में मेरी बड़ा लड़का फ़ोन फिल्म",
        text = "मेरी बहन आज घर पर है। वह बहुत अच्छी किताब पढ़ रही है। क्या तुम मेरे साथ बाज़ार जाना चाहते हो?" },
    ru = { common = "это не что ещё телефон компьютер машина сегодня её",
        text = "Она положила телефон на стол и спросила, хотим ли мы кофе. Было уже поздно, но никто не хотел идти домой." },
    tr = { common = "bir ve değil için bugün telefon bilgisayar araba ışık İyi",
        text = "Telefonunu masaya koydu ve kahve isteyip istemediğimizi sordu. Saat geç olmuştu ama kimse eve gitmek istemiyordu." },
    pl = { common = "jest nie się że dziś telefon komputer samochód być",
        text = "Położyła telefon na stole i zapytała, czy chcemy kawy. Było późno, ale nikt nie chciał wracać do domu." },
    uk = { common = "це не що є п'ять п’ять сьогодні телефон комп'ютер її",
        text = "Вона поклала телефон на стіл і запитала, чи хочемо ми кави. Було пізно, але ніхто не хотів йти додому." },
    cs = { common = "je není že dnes telefon počítač auto být",
        text = "Položila telefon na stůl a zeptala se, jestli chceme kávu. Bylo pozdě, ale nikdo nechtěl jít domů." },
}
local SHARE = 0.10

local NAMES = { "tom", "mary", "maria", "john", "τομ", "μαιρη", "том", "тома", "мэри", "мері", "टॉम", "मैरी" }

-- "That" in some cases, as in Czech "o tom" and Russian "о том".
local NO_NAME = { cs = "tom", ru = "том" }

local function path_of(lang) return TEST_ROOT .. "/data/common_words_" .. lang .. ".txt" end

-- The words in the order of the file, and as a set.
local function load_list(lang)
    local list, set = {}, {}
    for line in io.lines(path_of(lang)) do
        if line:sub(1, 1) ~= "#" then
            list[#list + 1] = line
            set[line] = true
        end
    end
    return list, set
end

local spec = {
    ["every list in data has a test"] = function()
        local pipe = io.popen("ls '" .. TEST_ROOT .. "/data'")
        local found = {}
        for name in pipe:lines() do
            local lang = name:match("^common_words_(.*)%.txt$")
            if lang then
                found[lang] = true
                assert_eq(LISTS[lang] ~= nil, true, name)
            end
        end
        pipe:close()
        for lang in pairs(LISTS) do assert_eq(found[lang], true, lang) end
    end,
}

local each = {}

each["every list: format and size"] = function(lang, want)
    local file = assert(io.open(path_of(lang), "rb"))
    local text = file:read("*a")
    file:close()
    assert_eq(text:find("^# Common %u%l+ words, one per line%. Made by tools/wordlist%.lua; sources: docs/wordlist%.md\n") ~= nil, true)
    assert_eq(text:sub(-1), "\n")
    assert_eq(text:find("[\r \t]", text:find("\n[^#]")), nil, "white space")
    assert_eq(text:find("\n\n"), nil, "empty line")
    local list = load_list(lang)
    assert_eq(#list, want.size or 8000)
    for i = 2, #list do
        if list[i - 1] >= list[i] then error("not sorted, or twice: " .. list[i]) end
    end
end

each["every list: textstats finds every word as it is written"] = function(lang, want)
    local list, set = load_list(lang)
    local n = 0
    textstats.count(table.concat(list, "\n"), lang, function(parts, capital)
        n = n + 1
        if lang ~= "en" and (#parts ~= 1 or parts[1] ~= list[n] or capital) then
            error(list[n] .. " is looked up as " .. table.concat(parts, "+"))
        end
    end)
    assert_eq(n, #list)
    textstats.set_common_words(lang, set)
    local counts = textstats.count(table.concat(list, "\n"), lang)
    textstats.set_common_words(lang, nil)
    assert_eq(counts.words, #list)
    assert_eq(counts.uncommon_words, 0)
end

each["every list: no names"] = function(lang, want)
    local _, set = load_list(lang)
    for _, name in ipairs(NAMES) do
        if NO_NAME[lang] ~= name then assert_eq(set[name], nil, name) end
    end
end

each["every list: words and text of today"] = function(lang, want)
    local _, set = load_list(lang)
    textstats.set_common_words(lang, set)
    for word in want.common:gmatch("%S+") do
        assert_eq(textstats.count(word, lang).uncommon_words, 0, word)
    end
    local counts = textstats.count(want.text, lang)
    local odd = {}
    textstats.count(want.text, lang, function(parts)
        for _, part in ipairs(parts) do if not set[part] then odd[#odd + 1] = part end end
    end)
    local share = counts.uncommon_words / counts.words
    assert_eq(share <= SHARE, true, ("%.2f uncommon: %s"):format(share, table.concat(odd, " ")))
    assert_eq(textstats.count("xqzv", lang).uncommon_words, 1)
    textstats.set_common_words(lang, nil)
end

for name, check in pairs(each) do
    spec[name] = function()
        for lang, want in pairs(LISTS) do
            local ok, err = pcall(check, lang, want)
            if not ok then error(lang .. ": " .. tostring(err), 0) end
        end
    end
end

return spec
