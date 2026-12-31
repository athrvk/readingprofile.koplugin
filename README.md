# Reading profile for KOReader

[![Downloads](https://img.shields.io/github/downloads/athrvk/readingprofile.koplugin/readingprofile.koplugin.zip?displayAssetName=false&label=downloads&color=black)](https://github.com/athrvk/readingprofile.koplugin/releases)

**Know how long the chapter will take you, and what kind of reader you are.**

![Ten minutes left in the chapter, "The Steady Night Owl", and about four and a half hours left in the book](https://raw.githubusercontent.com/athrvk/readingprofile.koplugin/main/docs/screenshots/hero.png)

- **While you read:** `10 min left in chapter`, from your own pace.
- **When you open a book:** `About 4 hours left`, or `You could finish tonight`.
- **When you're curious:** a few calm pages about how you read, with the proof under every line.

No goals, no streaks, no account. Your history stays on your device.

**Install it right on your e-reader** with [Storefront](https://github.com/ultimatejimmy/storefront.koplugin) or the [App Store plugin](https://github.com/omer-faruq/appstore.koplugin): search for "readingprofile". Or [download it](https://github.com/athrvk/readingprofile.koplugin/releases/latest), unzip it, and copy the folder to `koreader/plugins/`. Then restart KOReader.

> **This plugin is new.** The first times appear after a few pages, and get better as it learns your pace. If something is wrong, please [open an issue](https://github.com/athrvk/readingprofile.koplugin/issues).

## What it does

- **The time left in the chapter:** `13 min left in chapter`, from your own pace, in the bottom margin of the page, on the left, in the center or on the right. KOReader's status bar stays as it is. With a very small bottom margin, in a PDF, in a comic or in continuous view there is no room for it; there it can stand in the status bar instead. In books such as EPUB it can also stand in KOReader's top bar ("Alt status bar").
- **Good places to stop,** in long chapters: `32 min left in chapter, good place to stop in 6 min`. Breaks that are printed in the book are found in every language. In English novels a small neural net, right on your device, also finds the ends of scenes. It was trained on older novels and speaks up only when it is sure. You can switch it off.
- **Tap the line** to see what lies ahead: when you’ll finish the chapter, the next good place to stop, the next chapter and the book. **Long-press it** to choose where to stop, and it counts down to there: `12 min to your stop`.
- **One line when you open a book:** `About 4 hours left`, or `You could finish tonight`. Late in the week: `You’ll likely finish this weekend`. In a new book: `About 9 of your usual evenings`. And if you fell asleep over it: `You may have drifted off around page 212`, with a tap to go back there. After a few days away: `This scene began 2 pages ago`, and a tap starts there.
- **Your reading profile:** a few calm pages about you, such as *The Patient Night Owl*, with the proof under every line. The small facts change from day to day.
- **The heartbeat of a book you finished:** your pace from its first page to its last.
- **All details:** every book, month by month, day by day.
- **Pictures** of your pages to share, without book titles.
- **A copy of your history** in one file: complete, for backup, or without titles, to share. Also as a spreadsheet.

No goals, no streaks, no reminders. It only says what it can show.

## On your home screen

With [SimpleUI](https://github.com/doctorhetfield-cmd/simpleui.koplugin) you can also put it on your home screen. There are four modules to add when you arrange them:

- **Can you guess?** asks one question a day about your own reading, such as which day you read the most. Tap an answer to see the right one.
- **Your week** draws the last seven days, lighter for the morning and darker for the evening.
- **Continue** says how long it is to the end of the chapter you stopped in, and in the evening whether that fits before you usually stop. A tap opens the book.
- **Your shelf** puts the books of these days on a shelf: each fills up as you read it, and is thicker the longer you read that day.

![Can you guess? asks which day you read the most. After a tap, bars show that it is Sunday. Below it, Your week](https://raw.githubusercontent.com/athrvk/readingprofile.koplugin/main/docs/screenshots/home-guess.png)

![Continue says 12 minutes to the end of the chapter. Below it, Your shelf with a book that fills up day by day](https://raw.githubusercontent.com/athrvk/readingprofile.koplugin/main/docs/screenshots/home-shelf.png)

The pictures show made-up reading. Other plugins can show these things too, see [docs/api.md](https://github.com/athrvk/readingprofile.koplugin/blob/main/docs/api.md).

## When you see what

It needs some reading before it can say something true.

| From | |
|---|---|
| The first pages | `Learning your reading speed`, then the time left in the chapter |
| Day 1 | Your day, your first days |
| 1 week | When you'll finish a book, once that is at most a week away. Dates further off are mostly wrong, so it shows the hours left instead |
| 2 weeks | The number of your week. 50 is your normal |
| 4 weeks | What kind of reader you are |

And now and then, once your own reading has proven it: the first pages of a sitting take longer, uncommon words take their time, or how long a tenth of the battery lasts.

When you read a chapter to its end in one sitting, the first time it gave you is checked against what really happened. The profile shows how close it was.

## Install

On your e-reader: search for "readingprofile" in [Storefront](https://github.com/ultimatejimmy/storefront.koplugin) or the [App Store plugin](https://github.com/omer-faruq/appstore.koplugin). By hand:

1. Download `readingprofile.koplugin.zip` from the [latest release](https://github.com/athrvk/readingprofile.koplugin/releases/latest) and unzip it.
2. Copy the folder `readingprofile.koplugin` to `koreader/plugins/` on your device.
3. Restart KOReader. The plugin tells you once what it records.

Open it from **Tools**, **Reading profile**, right below Reading statistics.

**Books you haven't opened:** a long press on a book in the file browser, the history, a collection or a search shows `About 6 hours to read at your pace`, or how much is left of one you began. A tap opens your history with that book, or says how many of your evenings a new one is. It works with EPUB and never leaves the device. In the first days it is a first guess, and a tap says so.

There are six actions for gestures, hotkeys, KOReader's profiles and buttons: open my profile, this book, my last sittings, save a copy of my history, and in a book time left in this book, and time left in the chapter, on or off.

## Privacy

**Your history stays on your device. The plugin doesn't use the network.** It has no account.

It keeps when you read, which pages, and for how long, together with what a book says about itself: title, author, chapters. It never keeps the text of your books, the words you look up, or your notes. The menu has a short list under **What is recorded**, and [docs/privacy.md](https://github.com/athrvk/readingprofile.koplugin/blob/main/docs/privacy.md) has the full one.

- **Stop recording:** untick **Record my reading** in **My reading history**.
- **Delete** one book or everything, at the end of **My reading history**. It asks first, and it can't be undone. Copies and pictures you saved are files of your own: delete those yourself.
- **A complete copy is personal:** it holds titles and exact times. **Copy to share, without titles** has no titles, authors or chapter names, and days instead of times of day. It isn't anonymous: it still says how long each page was open.
- **A new device:** make a **Copy for backup** on the old one, put the file on the new one, and choose **Bring back a saved copy…** in **My reading history** there. The entry is there while the new device has fewer than 3 days of reading. The copy replaces them, and they are saved as a file first. After that, delete all history to bring a copy back.

The history is the file `readingprofile.sqlite3` in KOReader's settings folder. If you back it up by hand while KOReader runs, take the files ending in `-wal` and `-shm` along. **Copy for backup** is the easier way.

## Good to know

- Times can differ from KOReader's own reading statistics, because a page counts for at most 5 minutes here. Neither changes the other's data.
- Do you read on several devices? Sync KOReader's reading statistics, with KOReader's own cloud sync or with the KOReader plugin of [Readest](https://github.com/readest/readest). Your profile then counts that reading, too, and says how much of it was on other devices. The time left still follows how you read on this one. To leave it out, untick **Count reading on other devices** under **My reading history**.
- Books with real text (EPUB and the like) work best. Pages without text, such as scans and comics, and all DjVu files go by the time that this book's last pages took. For those you get the time left in the chapter, but not the time left in the book or a finish day.
- The times are estimates. In scans and comics they are rougher, most of all if a book has many blank pages.
- It has its own typeface. Scripts that the typeface lacks, such as Hindi or Chinese, use KOReader's fonts.

## Languages

Reading profile speaks KOReader's language if there is a translation, otherwise English. So far: Chinese (simplified), Dutch, French, German, Hindi, Italian, Japanese, Korean, Polish, Portuguese (Brazil), Russian, Spanish and Turkish. They were made with a machine. Apart from a few pages in Hindi, no speaker of the language has read them yet, so corrections are very welcome. To correct or add one, see [docs/translating.md](https://github.com/athrvk/readingprofile.koplugin/blob/main/docs/translating.md). You don't need to program.

## Tested devices

Kindle Paperwhite Signature Edition (11th generation) with KOReader v2026.07.2, so far only for short sittings. It is meant for any device that runs KOReader. If you use it on another one, please say in an issue whether it works.

## Development

Why it works the way it does: [docs/design.md](https://github.com/athrvk/readingprofile.koplugin/blob/main/docs/design.md). What the parts promise each other: [docs/contracts.md](https://github.com/athrvk/readingprofile.koplugin/blob/main/docs/contracts.md) and [docs/contracts-profile.md](https://github.com/athrvk/readingprofile.koplugin/blob/main/docs/contracts-profile.md).

```sh
sh tests/check_all.sh                                     # without KOReader
KOREADER_DIR=/path/to/koreader sh tests/check_all.sh      # everything
sh tools/make_release.sh                                  # the zip, in dist/
```

How tests are written here, and why there are few: [tests/README.md](https://github.com/athrvk/readingprofile.koplugin/blob/main/tests/README.md).

It was tuned and tested on about a hundred [made-up readers](https://github.com/athrvk/readingprofile.koplugin/blob/main/docs/people.md). They show that the rules hold together. How close the times are for you, only your own reading can tell.

## Credits

- The net for good places to stop was trained on 703 public-domain novels from [Project Gutenberg](https://www.gutenberg.org); [how, and how good it is](https://github.com/athrvk/readingprofile.koplugin/blob/main/docs/design.md#good-places-to-stop).
- Typical reading speeds per language: [MECO](https://osf.io/3527a/), the Multilingual Eye-movement Corpus (CC BY 4.0).
- Lists of common words: public-domain books of Project Gutenberg and sentences of [Tatoeba](https://tatoeba.org) (CC BY 2.0); [sources](https://github.com/athrvk/readingprofile.koplugin/blob/main/docs/wordlist.md).
- The page in the first picture is from *Great Expectations* by Charles Dickens, in the public domain.
- Typefaces: [Fraunces](https://github.com/undercasetype/Fraunces) (1.000) and [Figtree](https://github.com/erikdkennedy/figtree) (2.002), both under the SIL Open Font License 1.1, which lies beside each font.

## Licence

[GNU AGPL](https://github.com/athrvk/readingprofile.koplugin/blob/main/LICENSE), version 3 or (at your option) any later version. KOReader uses the AGPL version 3 too. The fonts have their own licence, see above.
