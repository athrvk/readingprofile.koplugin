<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->

[← Back to the README](../README.md)

# Privacy

**Everything stays on your device.** The plugin doesn't use the network. It has no account, no server and no address to send anything to. What it records leaves the device only if you, or something else on the device, copy the files.

## What is kept

- **When you read:** the time each page was opened, by the device's clock, with its time zone, how long it was open, and when the device slept and woke.
- **The book:** title, author, series, tags, language, list of chapters, file type, size and date, your star rating, whether you finished it, and a fingerprint (KOReader's own checksum) to know the book again.
- **The page:** its number and place in the book, and counts: words, sentences, pictures, punctuation and the like. For how the counts are made, the text is read and forgotten at once.
- **Good places to stop:** that one was named, when, and how far away it was. To find it the text of the chapter ahead is read. It stays in memory until another part is read, you switch this off or the book is closed, and is never written down.
- **What you did there:** that you looked something up, searched, marked a passage and how long it was, wrote a note, set a bookmark, followed a link, opened a menu, and how you turned the page.
- **The device:** model, versions of KOReader and of the system, font and screen settings, light, room light if there is a sensor, battery, charging, and Wi-Fi on or off.
- **The plugin itself:** the times it showed you, how long its work took, errors, and what it learned about your speed and habits.
- **A random number** for this history. It is made on the device and says nothing about you.

- **Your reading on other devices,** if KOReader knows of it: with **Count reading on other devices** ticked, the plugin looks into KOReader's own reading statistics on this device, and keeps from it when, how long and in which books you read elsewhere. It never changes that file, and doesn't fetch anything itself: KOReader's cloud sync or another plugin, such as Readest's, has to put it there.

## What is never kept

The text of a book, pictures of its pages, the words you look up or search for, what you mark, what your notes say, the names of Wi-Fi networks, or where you are. The time zone does hint at a part of the world.

## Where it is

| File | What |
|---|---|
| `readingprofile.sqlite3` in KOReader's settings folder, and beside it the same name ending in `-wal`, `-shm` or `-journal` while it is in use | The history |
| The same name with `.corrupt-` and a date | A damaged history that was put aside. Rare |
| `settings.reader.lua`, KOReader's own settings, under `readingprofile` | The plugin's settings, such as where the line stands, and the last line it showed, with that book's fingerprint and page. The time that was left of the chapter when you closed the last book, with its fingerprint. The same for the place where you chose to stop, until you pass it or choose none |
| Files named `reading-…`, in your books folder | Copies and spreadsheets you saved. Also `reading-history-replaced-…`: what was here before you brought a copy back |
| `reading-profile_….png`, in KOReader's folder for screenshots | Pictures you saved |

None of it is encrypted. Whoever has the device in hand, or its files, can read it. So can other KOReader plugins; there is a [small interface](api.md) that gives them a few facts, such as the open book's title and the time left.

## Stop and delete

All of this is in **Tools**, **Reading profile**, **My reading history**.

- **Stop:** untick **Record my reading**. What was recorded stays until you delete it.
- **Delete** the open book, another book, or everything. It is removed from the history, not only hidden, and can't be undone. KOReader's own statistics are not touched, and what they have of a deleted book from before is not counted again; for that, a scrambled mark of the book is kept until you delete everything. If an old file can't be cleaned up at that moment, the plugin says so.
- **Not deleted with it:** the copies, spreadsheets and pictures you saved. Delete those files yourself. Backups that you or another program made of KOReader's folder stay, too.
- **Removing the plugin** leaves the history where it is. Delete all history first.

## Take it with you

| In the menu | What is in the file |
|---|---|
| **Copy for backup** | The full history, with titles and exact times. Private |
| **Save as a spreadsheet** | One file with your days, at most the last 400, and one with your books and their titles. Private |
| **Copy to share, without titles** | See below |

**Pictures** of your profile have no titles, but they do show your times and days.

### "Copy to share, without titles"

**Left out:** titles, authors, series, tags, chapters, the size and date of the file, page numbers, places in the book (only a rounded percentage stays), counts of words and the like, the time of day, and the time zone. The fingerprints of books and the number of your history are scrambled anew for every copy.

**Still in it:** one line for every page you had open, in order, with the day and the seconds it was open, awake and asleep; that something was looked up or marked, and how long the marked passage was; language, file type and your rating of each book; the device's model, font and screen settings, light and battery.

**So it isn't anonymous.** It has no name in it, but it shows your days of reading, and the long run of times lets someone work out roughly at what hours you read. The number of pages hints at how long a book is. Two copies made by the same person can be recognized as such. Give it only to someone you trust with that.
