# Long books

Whole books of 32,000 to 610,000 words, read from cover to cover in KOReader. Not a part of the normal tests: a
run takes from half a minute to two and a half minutes. Run it before a release, and after a change to counting, to
the line or to the history.

**1. Make the books,** once. The texts are plain ones from Project Gutenberg, which you need to have; the books
don't belong into the repository, and the tool refuses to put them there.

```sh
python tools/long_books.py TEXTS OUT          # all; or add names from the list in the tool
```

**2. Read one,** in the folder of KOReader, with an empty folder as home and on a **copy** of the book, because
KOReader writes beside it. `PLUGIN` is the plugin's folder.

```sh
cd "$KOREADER_DIR"
ulimit -f 600000
KO_HOME=$(mktemp -d) timeout -k 5 250 ./luajit "$PLUGIN/tests/long/read.lua" "$PLUGIN" book.epub story=1
KO_HOME=$(mktemp -d) timeout -k 5 250 ./luajit "$PLUGIN/tests/long/read.lua" "$PLUGIN" book.epub plugin=0 pages=300
```

The options are at the top of `read.lua`: how many pages, from where, size of the letters, two columns, speed of the
reader. Books that are too long for one run are read in parts (`from=0.5 pages=600`).

**What the reader does:** opens the book six times, reads at a steady speed with some noise and a few long pauses,
puts the device to sleep overnight, sometimes for two, turns back three pages, looks at a later chapter and comes
back, changes the size of the letters, and opens the profile every 60 pages.

**What comes out**

- Times on the device: the CPU time of this process times 20. The plugin sees that clock too, so it cuts its work into
  slices as it would there. Times 20 is a guess, and the disk isn't in it. Sending the picture to the PC's window is
  left out; the number of refreshes is counted instead. The times still differ by a third or so from run to run
  when the PC is busy: to compare two versions, let them take turns, three times each.
- Every part of the plugin: how often, median, 99 %, worst. The medians of the four quarters of the run show what
  grows with the reading.
- What the line said on every page, against what this reader needs on average for the pages up to the end
  of the chapter.
- The time left in the book, the finish day, the texts of the page, the size of the history and the memory.
- `counting rests` when the pages take too long to count; until it goes on the line says a rough time, and everything KOReader wrote as a warning.

Nothing here passes or fails by itself: somebody has to read it.
