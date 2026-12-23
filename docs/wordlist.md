[← Design](design.md) · [Contracts](contracts.md)

# Common words lists

`data/common_words_<language>.txt` holds the everyday words of a language, one per line. A word on a page that isn't in the list counts as *uncommon*, a sign of a harder page. There are 19 lists, made by `tools/wordlist.lua`.

Changing a list changes what `uncommon_words` means. So once the plugin has been released, a changed list raises `textstats.FEATURE_VERSION`.

## What the lists are made from

| Language | Books | Sentences of today |
|---|---|---|
| English | 44, [listed below](#english) | None. A short list of modern words, `tools/wordlist_modern_en.txt`, was written by hand for this project |
| French, German, Spanish, Italian, Portuguese, Dutch, Finnish, Swedish, Danish, Greek, Hungarian | 27 to 30 each, [listed here](wordlist_sources.md) | Tatoeba |
| Hindi, Russian, Turkish, Polish, Ukrainian, Czech, Norwegian (Bokmål) | None | Tatoeba |

- **Books** come from [Project Gutenberg](https://www.gutenberg.org/). For the 11 languages a script picked them from its catalogue, by authors who died long ago: the latest year of death that the catalogue gives is 1955. The books are not in this repository; only word counts were taken from them.
- **Sentences** come from [Tatoeba](https://tatoeba.org/), a collection of everyday sentences written by volunteers, under [CC BY 2.0](https://creativecommons.org/licenses/by/2.0/). Downloaded on 2026-12-22. They are not in this repository either; only word counts were taken from them.

The books are old and miss modern words and spellings, such as Danish *så* and German *dass*. The sentences are modern but short and simple. So each counts for half.

## How a list is made

- **Score:** half the word's mean share in the books, plus half its share in Tatoeba. Without books, its share in Tatoeba. The 8,000 best are in the list.
- **What counts:** in books, a word has to be in at least 3 of them and in a sixth of them. In Tatoeba, it has to occur 5 times. If that gives too few words (Hindi, Norwegian and Czech), words used at least twice fill the list up, the most used first. So few uses can't tell a name, so such a word must also be seen with a small letter inside a sentence, unless the script has no capitals. Hindi and Norwegian still have fewer than 8,000 words.
- **The tool finds words with `readingprofile_textstats.lua` itself**, so a list holds exactly what is looked up later. That is why the Greek list has no accents, the Russian one no *ё*, and the Hindi one no nukta (the dot below).
- **Names are left out:** words that have a capital in 90% or more of their uses inside a sentence. This also leaves out places and, depending on the language, the words for peoples and languages, the months and the days of the week.
    - **German** nouns have a capital as well. There, a word is a name only if it also rarely follows an article or a similar word, and is a name in at least two other languages. A few names stay in, such as *Deutschland*.
    - **Old Danish books** write nouns with a capital, too. They aren't used to tell names. A word found only in them is left out if it is a name in at least two other languages. A few names stay in.
    - **Hindi** has no capitals. Its common first names are listed in the tool. Places stay in.

Old words stay in the lists (*thou*, *hearth*), so they don't count as uncommon.

## Check

- **Other books:** the share of uncommon words in every fifth book, with a list made without those books. The middle book, and the range.
- **Modern text:** the share in the reading texts of [MECO](https://osf.io/3527a/), short encyclopedia-like texts of today, with the list as it is here. They were never used to make a list. A dash means there was no such text or book to check.

| Language | File | Words | Other books | Modern text |
|---|---|---|---|---|
| English | `en` | 5,277 | 7.0% (3.9 to 10.0) | 23.7% |
| French | `fr` | 8,000 | 9.9% (7.2 to 13.0) | – |
| German | `de` | 8,000 | 16.4% (14.1 to 22.5) | 25.3% |
| Spanish | `es` | 8,000 | 13.3% (9.4 to 17.1) | 15.8% |
| Italian | `it` | 8,000 | 13.8% (11.3 to 19.6) | 20.4% |
| Portuguese | `pt` | 8,000 | 15.3% (13.3 to 19.7) | 17.5% |
| Dutch | `nl` | 8,000 | 11.0% (7.9 to 16.0) | 17.4% |
| Swedish | `sv` | 8,000 | 13.0% (10.1 to 16.9) | – |
| Danish | `da` | 8,000 | 6.0% (3.7 to 7.9) | 26.5% |
| Norwegian (Bokmål) | `nb` | 4,901 | – | 30.1% |
| Finnish | `fi` | 8,000 | 28.5% (24.8 to 30.3) | 49.7% |
| Hungarian | `hu` | 8,000 | 24.5% (19.9 to 27.9) | – |
| Greek | `el` | 8,000 | 21.7% (18.2 to 24.1) | 31.2% |
| Hindi | `hi` | 3,721 | – | 24.6% |
| Russian | `ru` | 8,000 | – | 38.9% |
| Turkish | `tr` | 8,000 | – | 41.1% |
| Polish | `pl` | 8,000 | – | – |
| Ukrainian | `uk` | 8,000 | – | – |
| Czech | `cs` | 8,000 | – | – |

**Compare these numbers only within one language.** Languages with many forms of each word, such as Finnish, Turkish and Russian, score higher, because a list holds each form separately. Other reasons they differ:

- In German, names and all nouns are looked up. In other languages, a word with a capital inside a sentence is skipped. In old Danish books that skips most nouns, so the Danish number for books is low.
- The Hindi and Norwegian lists are short, so more words count as uncommon.

## Commands

Run them from the repository's folder. The Gutenberg texts are in `books/<language>/`, the English ones (`pg*.txt`) directly in the folder you run this from, and Tatoeba's sentences, unpacked, in `tatoeba/<three-letter code>.tsv`: number, language, sentence, with tabs between.

```sh
# English
luajit tools/wordlist.lua --count 5000 --extra tools/wordlist_modern_en.txt --out data/common_words_en.txt pg*.txt

# With books: fr fra, es spa, it ita, pt por, nl nld, fi fin, sv swe, el ell, hu hun
luajit tools/wordlist.lua --lang fr --sentences tatoeba/fra.tsv --out data/common_words_fr.txt books/fr/pg*.txt

# German and Danish need other languages to tell names from nouns
luajit tools/wordlist.lua --lang de --sentences tatoeba/deu.tsv --names-from tatoeba/dan.tsv --names-from tatoeba/nld.tsv \
    --names-from tatoeba/swe.tsv --names-from tatoeba/fra.tsv --out data/common_words_de.txt books/de/pg*.txt
luajit tools/wordlist.lua --lang da --sentences tatoeba/dan.tsv --names-from tatoeba/swe.tsv --names-from tatoeba/nob.tsv \
    --names-from tatoeba/nld.tsv --names-from tatoeba/fra.tsv --out data/common_words_da.txt books/da/pg*.txt

# Without books: hi hin, ru rus, tr tur, pl pol, uk ukr, cs ces, nb nob
luajit tools/wordlist.lua --lang hi --sentences tatoeba/hin.tsv --out data/common_words_hi.txt
```

For the check, add `--holdout` and leave out `--out`; `--check text.txt` prints the share for a text.

## English

The English list was made first, in a simpler way: only from words that start with a small letter, in at least a quarter of the books. The books are in the public domain in the United States, and their authors died before 1955.

A list made without these six books gave this share of uncommon words in them:

| Book | Uncommon |
|---|---|
| The Wonderful Wizard of Oz | 3.4% |
| Alice's Adventures in Wonderland | 4.1% |
| Three Men in a Boat | 6.8% |
| Walden | 10.8% |
| Babbitt | 11.4% |
| On the Origin of Species | 15.2% |

| Gutenberg no. | Title | Author |
|---|---|---|
| 11 | Alice's Adventures in Wonderland | Lewis Carroll |
| 16 | Peter Pan | J. M. Barrie |
| 35 | The Time Machine | H. G. Wells |
| 36 | The war of the worlds | H. G. Wells |
| 45 | Anne of Green Gables | L. M. Montgomery |
| 55 | The Wonderful Wizard of Oz | L. Frank Baum |
| 74 | The Adventures of Tom Sawyer, Complete | Mark Twain |
| 76 | Adventures of Huckleberry Finn | Mark Twain |
| 84 | Frankenstein; or, The modern Prometheus | Mary Wollstonecraft Shelley |
| 98 | A Tale of Two Cities | Charles Dickens |
| 113 | The Secret Garden | Frances Hodgson Burnett |
| 120 | Treasure Island | Robert Louis Stevenson |
| 159 | The island of Doctor Moreau | H. G. Wells |
| 174 | The Picture of Dorian Gray | Oscar Wilde |
| 205 | Walden, and On The Duty Of Civil Disobedience | Henry David Thoreau |
| 215 | The call of the wild | Jack London |
| 217 | Sons and Lovers | D. H. Lawrence |
| 219 | Heart of Darkness | Joseph Conrad |
| 233 | Sister Carrie: A Novel | Theodore Dreiser |
| 236 | The Jungle Book | Rudyard Kipling |
| 242 | My Ántonia | Willa Cather |
| 289 | The Wind in the Willows | Kenneth Grahame |
| 308 | Three men in a boat (to say nothing of the dog) | Jerome K. Jerome |
| 345 | Dracula | Bram Stoker |
| 416 | Winesburg, Ohio: A Group of Tales of Ohio Small Town Life | Sherwood Anderson |
| 514 | Little Women | Louisa May Alcott |
| 541 | The Age of Innocence | Edith Wharton |
| 543 | Main Street | Sinclair Lewis |
| 558 | The Thirty-Nine Steps | John Buchan |
| 778 | Five Children and It | E. Nesbit |
| 1156 | Babbitt | Sinclair Lewis |
| 1228 | On the Origin of Species By Means of Natural Selection | Charles Darwin |
| 1342 | Pride and Prejudice | Jane Austen |
| 1400 | Great Expectations | Charles Dickens |
| 1661 | The Adventures of Sherlock Holmes | Arthur Conan Doyle |
| 1695 | The Man Who Was Thursday: A Nightmare | G. K. Chesterton |
| 1874 | The Railway Children | E. Nesbit |
| 2814 | Dubliners | James Joyce |
| 2852 | The Hound of the Baskervilles | Arthur Conan Doyle |
| 5230 | The Invisible Man: A Grotesque Romance | H. G. Wells |
| 16287 | Talks To Teachers On Psychology; And To Students On Some Of Life's Ideals | William James |
| 64317 | The Great Gatsby | F. Scott Fitzgerald |
| 67979 | The Blue Castle: a novel | L. M. Montgomery |
| 71865 | Mrs. Dalloway | Virginia Woolf |
