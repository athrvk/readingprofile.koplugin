[← Back to the README](../README.md)

# Design

How the plugin works, and why. Numbers marked *(tune)* are starting guesses that testing will change. KOReader behaviour was read from the v2026.07.1 source.

## Goals

1. **A glance is enough.** Nothing to operate, no goals, streaks or reminders.
2. **Smart, and able to prove it.** A model is used only if it does better than something simpler, and what the plugin said is written down, so that it can be checked against what really happened.
3. **Private.** The history stays on the device. Nothing is sent. If sharing is ever added, it is off until you turn it on (see *Sharing, later*).
4. **For any device that runs KOReader**, with almost no setup.

## What you see

### While reading

| Situation | Text |
|---|---|
| The first book ever, for about 1,000 words over at least 5 page turns *(tune)* | `Learning your reading speed` |
| In a chapter | `13 min left in chapter`, `1 h 25 min left in chapter` |
| In a chapter, while the time is still uncertain | `About 30 min left in chapter`. If it is very uncertain, `Learning your reading speed` again |
| The last page of a chapter | `Last page of the chapter` |
| The book has no chapters | `2 h left in book` |

- **One grammar, no clock time.** "Done at 11:40" made readers wonder what was done, and whose clock it was. How long is left needs no thinking.
- **It is our own line, in our own typeface,** in the bottom margin that the page has anyway, right under the text: left, center or right, along the edges of the text. Left is the default, right where the interface is written from right to left. With two pages side by side, left and center are under the left page, where the counted time begins, right is under the right page.
- **KOReader's status bar is never touched** by it: not its settings, not its height, not the layout of the page. The line stands above a visible bar, and stays where it is when the bar is tapped away.
- **No room, no line.** With a very small bottom margin, in a PDF or in continuous view (KOReader's scroll mode) nothing is drawn. That is said once, with the status bar as the other place. There the same words are one of KOReader's items, in KOReader's font.
- Whole minutes up to an hour, steps of 5 minutes up to three hours, half hours above. It updates on page turns and on wake, and once on the page a book opens on, as soon as there is something to say. Drawn with the page, it costs no refresh of its own.
- If it isn't certain that a page is the last one, the time is shown.
- **A good place to stop,** in a long chapter: `32 min left in chapter, good place to stop in 6 min`, then `… good place to stop on this page`. Only under the text, not in the status bar, and only if the chapter goes on for 10 minutes or more after it: else its end is the better place. If it doesn't fit beside the time in letters of the same size, it isn't said. On by default, one tick in the menu. See *Good places to stop*.
- **A tap on the line** opens a small card right above it: when the chapter ends by the clock, the way there with one good place to stop on it, how long the next chapter is, and when the book is finished. In the evening also when the reader usually stops, and whether the chapter fits before that. What isn’t known is left out. Any touch closes it.
- **A long press** asks “Read until…”: the next good place to stop, the end of this chapter, the end of the next, or about 20 minutes from now (left out if one of the others is within 5 minutes of that). The line then counts down, `12 min to your stop`, says `Your stop is on this page` there, and is the chapter’s again after it. No alarm and no window. The choice holds for this book until the reading day ends at 4 in the morning, also when the letters change or the book is opened again.
- **Only the words** and a little around them can be touched, and only under the text. What the reader has set for a corner of the screen in KOReader comes first.

### When you open a book

One line that closes by itself, with a second, smaller one under it:

| Situation | Text |
|---|---|
| A book that is new here, on its first day | About 9 of your usual evenings. Under it, only if it is clearly so: Longer sentences than in your last books: about 29 words, not 17. Or: More uncommon words … |
| The end of the book isn’t known yet, but that of the chapter is | You’ll finish this chapter around 9:35 |
| Too little is known about the reader | Getting to know you. Once a day, until there is a first real line |
| Not opened for a week or more | Back after 12 days |
| Less left than one usual sitting | You could finish tonight, or today |
| At most a week to go | Done around 9 January |
| Otherwise | About 3 hours left |

The first that fits is shown, every time a book is opened, unless it was closed less than five minutes ago. Books of pages without text, such as scans and comics, get none.

**Where the scene began.** After three days or more without a book, its opening says where the scene, or the chapter, began, and a tap goes there. It is quiet when it isn't sure. The rules: [contracts-profile.md](contracts-profile.md#where-the-scene-began).

**Drifted off.** If the device fell asleep by itself over pages that had become clearly slower than usual, the next opening or wake after an hour says so, once: "You may have drifted off around page 212". A tap on the line leads back there; any other touch closes it. It is a guess and says "may". It is never counted, and never said after the button or the cover. In doubt nothing is said. The rules: [contracts-profile.md](contracts-profile.md#drifted-off).

**A new book** was never read here before today, and is open at its start. Its size comes from 32 of its pages, spread over the story and counted one at a time while the page is still, after the chapter's time; so the line can take some seconds longer. Evenings, or days for who reads by day, are this reader's usual reading days: there have to be 7 of them in the last 4 weeks, and a settled speed. The text is only compared with the reader's own last 3 to 5 books in the same language. No grade, and never "too hard". The next day the usual line comes.

### The profile: a story, not a dashboard

One idea per screen: a huge number or phrase, one short sentence, lots of empty space. Turn the page to go on, as in a book. At most 7 screens:

1. **Your week:** Reading form; before that, what you have read so far
2. **This book:** its chapters, and around when you'll be done
3. **One telling, sometimes two:** something true about how you read, a different one each day
4. **Who you are:** the reader type
5. **Your best moment:** the longest sitting of the last 90 days
6. **How close** the chapter times came
7. **Last page:** all details, pictures, a copy of the history

- A new type, or a book finished today, comes first on that day.
- **The heartbeat of a book:** on the day it is finished, one picture of your pace along it, against your own average in that book. It names the stretch that flew by only if that is more than chance, else the longest sitting. Later it is in the book's details.
- **Every bold line has its proof under it**, from the reader's own data: the figure the rule itself used. No proof, no line.
- Screens without enough data are skipped. Until the number and the type exist, "More to come" says when they will.
- **It should feel written for you.** What you meet often has several wordings, and the one that says more goes first: a weekday, a title, your own usual. They are chosen by fixed rules. The same day always gives the same page.
- Black on white, no animation, one redraw per screen.
- Saved pictures never show a title.

### All details: most of what KOReader's statistics show

A reader should rarely have to open two places:

- **This book:** time and pages this session, today and in total; days read; average time per day and per page; start date, last read date, estimated time left and finish date; highlights and notes together; words looked up.
- **A new book** also has how many evenings it will take. Every book says so if its sentences are longer than in the books before it, or its uncommon words more.
- **Any book:** the same, for every book in the history. Only the open book has a time left and a finish date.
- **Over time:** by day and month, with a calendar, and the sittings of each of the last 100 days.
- **Totals** across all books.

Counted from the day this plugin is installed, by its own rules, so numbers can differ from KOReader's, which caps each page at a set time. The page says so. KOReader's plugin is left alone: both can run side by side, and its sync and reset stay its own. From its file, and only by reading it, comes the reading on other devices that a sync has brought there: it counts for looking back, never for the time left. This plugin has its own "delete a book's history" and "delete everything".

### Things worth telling you

About 40 small tellings. Each has its minimum of data and shows its proof; it appears only while it is true. News comes before rare things, and rare things before what is always true. None comes back within two weeks while another one holds. The full list is in [contracts-profile.md](contracts-profile.md#tellings).

| When | Examples |
|---|---|
| Something just happened | Past the middle of a book · The first book finished here · Back after 12 days · A month ago today |
| Now and then | 14% of a book in one day · 40 days until page one · Two books at once · The screen slept 9 times mid-page |
| How you read | Chapter by chapter · Sunday comes first · Often at much the same time · One page in 20, read again · Two languages, two paces |

Only once the history has proven them, which it never does for many: the first pages of a sitting take longer · uncommon words take their time · books begin with a long read · larger letters in one book, or in the evening · how long a tenth of the battery lasts.

Looked into, and left out, because a year of reading can't prove them: pages with many words, pace by font size, long or short chapters, whether books that begin fast get finished.

**Never shown:** focus, attention or comprehension scores; vocabulary size or reading level; getting faster as progress; you against other readers; the chance you'll drop this book; mood, tiredness or eye strain; time "lost" in menus; books-per-year forecasts; taste guessed from titles; the sleep cause as a fact. They would be unprovable, wrong or unkind.

### Font and feel

The plugin has a look of its own: calm, soothing, relaxing. Opening the profile should feel like sitting down with a book, not like checking a report.

- **Our own typeface pairing**, shipped with the plugin: Fraunces, a warm, soft serif, for the big lines and numbers, and Figtree, a quiet companion, for the small proof lines. Both under the Open Font License, unmodified, with the licence files in `fonts/`.
- **Space is the main ingredient.** Wide margins, generous line spacing, one focal point per screen, everything on the same few alignments.
- **Soft, not loud.** Regular weights, all text in black, thin rules or none, no boxes, badges, icons or exclamation marks.
- **A gentle voice.** Short, unhurried sentences. Never urgent, never a warning about your reading.
- **Quiet on e-ink.** No flashing where a plain refresh is enough, and nothing moves by itself.
- **Works for everyone.** A page with a script the typeface doesn't cover uses KOReader's fonts throughout, and sizes follow the screen.
- The line under the text and the opening line use our look. Only in KOReader's status bar our text has KOReader's font, because it shares that line with other items.

### Reading form, 0 to 100

Your last 7 complete days against **your own** normal, never against other people. 50 is your normal, and your normal means your last two months.

- **Inputs:** minutes read (T), days read (D), median length of a sitting (S). Speed is left out: faster isn't better. A day starts at 4 am.
- **Baseline:** the same three figures for the 7-day windows ending 7 to 63 days ago, with a 4-week half-life. Windows with a recording gap or no reading at all are left out, so a holiday distorts nothing.
- **Score:** each part is this week's weighted mid-rank percentile in the baseline. `raw = 0.4 T + 0.3 D + 0.3 S`.
- **Early weeks:** `50 + (raw - 50) * n / (n + 14)`, where `n` is the number of days, among the last 63, covered by at least one window that counts (56 at most). Shown after 2 weeks with 5 reading days.
- Updated once a day. One line says why. Below 20 it says "A quiet week", without the number.
- It is a summary, not a measurement, and is never presented as one.

### Reader types

An adjective for **how** you read and a noun for **when**, such as *The Patient Night Owl*.

| Adjective | Behaviour |
|---|---|
| Steady | reads on most days |
| Patient | long sittings |
| Nimble | many short sittings |
| Hungry | finishes books within days; needs finished books in the period |
| Loyal | one book at a time, to the end; needs at least 2 finished books |
| Curious | several books open at once |

- If no adjective fits, there is none: *The Night Owl*.
- Each adjective has a fixed 0 to 1 scale. The highest wins if it leads clearly. Without a clear lead the current type stays; the first time, the order above decides.
- **Nouns:** Weekend Wanderer if at least 60% of the time is on weekend days (Saturday and Sunday, or Friday and Saturday). Otherwise Early Bird, Teatime Reader, Evening Reader or Night Owl if at least half the time falls in that band. Otherwise Reader.
- Looks at 90 days. Needs about 4 weeks and 10 reading days; until then, "More to come" says so. Changes at most once a month, or as soon as the figures no longer support it at all. Past types are kept.
- No type is an insult.
- All 36 combinations, and the 6 without an adjective, are translated as whole phrases, since many languages can't join the parts.
- Fixed rules, not machine learning: finding groups of readers needs many readers' data, and the plugin collects none.

**Later, books get a label too:** Page-turner (more and more words a day), Slow burner (slow start, then took off), Deep dive (slow and steady), Long companion (long gaps). Provisional from one third of the way in, settled at about 60%. Only Long companion is on, as a telling: on made-up readers the other three came up as often by chance.

## The recorder

It saves **raw facts for every page view and decides nothing on the spot**, so better models can re-read the whole history later. It keeps counts, never the book's text or page pictures. What isn't recorded can never be recovered, so the full set is there from the first version.

- **Install:** random install ID, versions of plugin, data format and features. Row IDs are unique per install, so two devices can be merged.
- **Coverage:** when KOReader started and stopped, and when the plugin was on. Without this, "not reading" and "not recording" look the same.
- **Book:** KOReader's partial hash, title, authors, language, series, tags, format, status changes, star rating, series number, file date and size, number of highlights and notes, opened and closed, first place seen, and the table of contents (titles, depth, positions, ignored levels).
- **Place:** KOReader's page number and page count, the printed page label if the book has one, start and end xpointer, and the engine's DOM version.
- **Time:** wall-clock start, UTC offset, seconds awake, asleep and covered, seconds untouched before sleep, the auto-suspend setting, charging state at sleep.
- **Movement:** how the page was entered and left (forward, back, jump, open, close, sleep, re-render), and whether anyone touched the device.
- **Why it slept and woke:** power button, cover, KOReader itself (auto-suspend or menu), or unknown. See *Sleep cause* below.
- **What you did on the page,** each with its time and how long it stayed open: dictionary, Wikipedia and translation lookups, highlights, notes, bookmarks, top and bottom menus, table of contents, search, links followed, footnote popups (kept apart from links, so reading a footnote isn't jumping around), other windows. Highlights keep their length. Only that it happened: **the looked-up word and note text are never saved**.
- **Surroundings, when they change:** status bar shown or hidden, night mode, battery level, charging, Wi-Fi on or off. Frontlight and warmth at open, at wake and at most once per page, since auto-brightness can change them constantly. Room light at open and wake, on devices with a sensor.
- **How the page was turned:** tap, swipe, key or automatic, where KOReader lets us see it.
- **Typography:** font weight, word spacing, hyphenation and embedded styles, saved with the layout.
- **How the plugin itself is doing:** time spent counting a page and running each model, size of the history file, errors, and the versions of KOReader and the device's firmware.
- **Layout:** font size, view mode, pages shown, screen size, DPI, rotation, device model.
- **Text counts:** words, characters, sentences, paragraphs, punctuation, capitals, quotes, digits, pictures, histograms of word and sentence length, and the number of uncommon words. That last one needs a list of common words per language. There are 19, from public-domain books and Tatoeba's sentences; other languages stay empty. The share is only compared within a language.
- **Pages without text:** only that they have none. Nothing about the picture is kept.
- **Prepared, but always empty:** the total words and the real end of a book, a page's word offset, its tables, and a summary of its ink. The file has columns for them.
- **Predictions:** everything shown, with the model version, the weights version and inputs, whether it was visible, and KOReader's own estimate at each chapter start.

The history is one SQLite file in KOReader's settings folder, written in batches and on sleep or close. A recorder failure never interrupts reading: it logs the error and shows nothing.

## Definitions

- **Awake time:** one clock (`time.boottime_or_realtime_coarse`) read at page start, sleep, wake and page end. Awake is the total minus the sleeps.
- **Covered time:** time with a menu, dictionary or other window on top. KOReader has no event for this, so it is checked on each touch.
- **Sleep cause:** KOReader sends plugins one plain event for every sleep, so the cause comes from watching one step earlier, and only as far as the device allows. Kindles say button or cover, but an automatic sleep can look like a button press there. Kobos report the button and the cover separately. A sleep KOReader asked for itself is marked as such. Anything else is *unknown*. The cause is a hint; the *uncertain page* rule still decides.
- **Read page:** entered by a forward turn or by opening the book, left by a forward turn, with words on it and no layout change on the way, and a plausible time: no faster than 900 words a minute and no longer than the pause cap *(tune)*. Only these teach speed.
- **Automatic turn:** the page changed and nobody touched the device. Doesn't teach speed.
- **Sitting:** page views in any book with no gap of more than 10 minutes away *(tune)*.
- **Pause cap:** `min(5 minutes, 4 × expected)`, but never below `2 × expected` *(tune)*, so slow readers and long pages aren't taken for pauses. While the speed is still being learned, the expected time allows for a reader of 80 words a minute. Time on a page counts toward session pace up to the cap. A page over the cap teaches nothing about clean speed.
- **Uncertain page:** untouched before sleep for more than `max(60 s, 3 × the time still expected on the page)` *(tune)*. Teaches little about speed.
- **Chapter:** what KOReader's `ReaderToc:getNextChapter` says, so it honours the reader's ignored levels. Without chapters, the end of the book.
- **Progress:** the furthest place reached by reading forward.

## The menu

**Tools**, **Reading profile**:

- Open my profile
- Time left in this book (only in a book)
- Time left in the chapter: left, center, right, status bar or off
  - Under the text, left / center / right
  - In KOReader's status bar
  - In KOReader's top bar
  - Off
  - Tap or long-press it for more
  - Also show good places to stop
- Show when I'll finish, when I open a book
- My reading history
  - Record my reading
  - What is recorded
  - Use the built-in models (only while a model file of your own is in use)
  - Copy for backup
  - Copy to share, without titles
  - Save as a spreadsheet
  - Bring back a saved copy… (only while there is little history)
  - Delete this book's history… (only in a book)
  - Delete another book's history…
  - Delete all history…

## Settings that affect the numbers

- **Auto-suspend:** plugins get the same event for auto-suspend and the power button, so the cause is only a hint (see *Sleep cause*). The *uncertain page* rule handles it. The setting is recorded but never used to decide, so changing it can't change your speed.
- **Auto-suspend off, or on a charger:** no sleep comes. The pause cap catches a device left on a table.
- **Font, size, margins, spacing, rotation, two pages:** everything is stored by words and position, so learned speed survives. Changing the layout mid-page drops that page only.
- **Small pages:** pages weigh by their words, plus a small fixed cost per turn, 1 second *(tune)*.
- **Scroll mode:** the same times, in the status bar, for there is no margin on the screen. Counted is what is new on the screen; what is left goes from there to the end of the chapter, with parts of pages. While a finger moves the page nothing changes; the time is new when it rests, with KOReader's own refresh. The first page of the next chapter may be on the screen already: the time is about the chapter that is being read.
- **Hidden sections** don't count toward the words left.
- **Languages without spaces** count characters. **Pages without text** (scans, comics) go by the time that this book's last pages took, after five of them. They never touch your words a minute.

## How it predicts

- **Two speeds.** *Clean speed* is pure reading, for the profile. *Session pace* includes normal short pauses, for the chapter time.
- **A new book** starts from your usual speed and adapts within about 2,000 words. The first book ever starts from a typical speed for its language, 240 words a minute for English.
- **Every language has its own usual speed.** Someone may read English fast and Hindi slowly, and neither may spoil the other. The first book in a new language starts from that language's typical speed, moved partway toward how fast this reader is in the languages already known, and says `Learning your reading speed` again for its first pages. Typical speeds come from MECO, where people read English at about 255 words a minute and Hindi at 106 to 158.
- **Comparisons stay within a language.** Reading form, slow start, dense pages, fastest hour and the like measure a book against the usual speed in its own language.
- **The language is checked against the text.** Many files state the wrong one, so if the script of the text doesn't fit the stated language, the script decides.
- **Finish day:** many simulated futures drawn from your own past days, with days off counted and time shared between open books. Needs a week and 3 reading days; until 2 weeks and 5 reading days it is called a first guess. Shown only up to 7 days ahead, because dates further off are mostly wrong. Beyond that the page says how many of your usual weeks of reading are left.
- **The usual end of an evening:** the middle of when the last sitting ended, on the evenings of the last 4 weeks. Needs 10 of them, and half of the ends within an hour. The chapter fits if it would still do so when it takes a third longer than thought, on nearly all evenings that lasted at least until now. For the next chapter that was right too seldom, so nothing is said about it.
- **Slow start:** days taken to read this many words, against your median book at the same word count. Needs 5 other books that got that far, dropped ones included. Slow means at least twice as long and at least a day more. After 15,000 words it says "slower than usual".
- **Back matter** (index, notes, glossary, previews) is spotted by title, in the languages of our word lists: the last entries of the first level, as many in a row as have such a title as a whole. A licence at the very end counts at any level. An epilogue, an afterword or an appendix stays in the book. It isn't left to read, and whoever read the story to its end has finished the book. Reading on there goes on as usual.
- **Front matter** is spotted by title too: first-level entries near the start, up to the last one with a known name. On what is only leafed through (cover, copyright, contents, dedication, praise) the line counts the pages to the text. A preface, a foreword, an introduction or an author's note is “this part”, as are the notes and thanks behind the story. A short entry with the book's own name is its title page, and up to 11 pages before the first entry are front matter. None of them counts as a chapter. “1. Introduction” is a chapter, and so is a prologue.
- **Other letters and back:** what was counted for a layout is kept, for the last six (the text ahead for the last three), and found again when the pages begin at the same places as before. The number of pages read is kept for eight layouts a book, for good.
- **Lookups and menus** never count as reading time. Pages with many lookups are marked, so a page full of new words isn't mistaken for slow reading.
- **Lateness:** leans slightly late, by an amount learned from pauses. A change of pace, or a slower book, belongs to the pace and must not end up here.

### The models

In use:

| Model | Job | What it brings |
|---|---|---|
| Speed (robust Kalman filter on log seconds per word) | Your pace now, and how sure it is, with level, book effect and drift | The time left. An hour ahead KOReader's seconds per page is off by 56 % more, the average of the last 50 pages by 5 % more |
| Page time | Pages without text: scans, PDFs of pictures, comics. The pages left times this book's own time per page, odd pages held back. Says "Learning" for five pages | Median error of the time left after five pages, on simulated readers: 13 % in scans and 11 % in comics; seconds per page as KOReader counts them 21 and 11 %. So it helps in scans, not in comics. **Weak:** many blank pages, several pages left open for minutes, uneven books, and text with only a few scanned pages in it, where counting seconds per page was a little better |
| Adaptive ranges | Makes "80% sure" mean 80%, separately for 5, 15, 30 and 60 minutes ahead | 79, 79, 79 and 81 % over all made-up readers. The aim, 80 % ± 5 for every kind of reader, was **missed**, see below |
| Session end (survival model) | Will you stop before the chapter ends? Written down, not shown | Brier score 0.173 at chapter starts, a reader's own average 0.211 |
| Good places to stop (a small net that reads the text) | Where a scene ends in the chapter ahead | See below |
| Habits | Which days you read, and how much | Finish day off by 4 days instead of 6 (median, dates up to 60 days ahead). Of those near enough to be shown, by 2 instead of 3 |

**Where the ranges don't hold.** Meant to hold the truth in 80 of 100 cases, they held it for students in 70 at 15 minutes and 64 at 30, and for the one young reader in 73 at 15 minutes and 58 at 60. They are used all the same, because nearly every kind of reader came nearer to 80. In scans the range held only 57 to 72 of 100 on books it wasn't tuned on. You never see the range itself; it decides whether a time is said with "About", or not at all.

All these numbers come from made-up readers, but for the good places to stop.

Tried and left out, nearly always because something simpler was as good:

| Model | Result |
|---|---|
| Page state (hidden Markov model: reading, skimming or away) | Chapter time after 20 skimmed pages off by 28.9 %, with the rule for odd pages in the speed model 21.1 %. On 180 real people worse than plain rules at sorting pages (Brier 0.113 against 0.099) |
| "You'll likely finish this chapter", from the session end model | Where the time left doesn't already say so (10 minutes or more, and a quarter or more of your usual sitting): right in 84 % of the few chapter beginnings (2 %) it would have been said at. On the first page of a sitting right in 89 %, but said only about once in ten sittings, and how real sittings vary is not known yet. To be looked at again with real ones |
| Quantile model (predicts the range directly) | Pinball loss 0.7 to 2.2 % under speed plus ranges; 3 % was asked |
| Referee (trusts whichever was right lately) | Error at most 1.3 % lower than the speed model alone; 2 % was asked |
| Text difficulty (dense pages take longer) | A plain sum of three inputs: error on a page 5.8 % lower, a small net 5.3 %. The chapter's median only fell from 9.2 to 9.0 %, and most languages without training got worse |
| Page image (how many words a picture of a page shows) | A rule that counts lines is off by 3.9 % on unseen scanned books, small nets by 16 to 18 % where the rule has 4 %. But the time left after five pages is off by 19.3 % with the rule and 19.6 % with the mean time of the pages seen, and in comics the rule is worse. Not worth measuring every page |
| Time of day in the finish day (what you usually still read after this hour) | Seven ways, on 59 made-up readers. The right day was hit in 26 % of cases without it, in 23 to 26 % with it, and the date moved more often within a sitting. What was read today is already taken off. To be looked at again with real readers |
| Good places to stop, nets for other languages | Asked: 12 points better than the plain rule at finding a hidden break. German +7, Italian +7, Spanish +6, Hungarian +4, Finnish +3, French +1. Too few books with printed breaks to say in Swedish, Dutch, Portuguese and Hindi |
| Page image, tried again on far more books (a small net that counts the words and panels of the page ahead) | On 92 unseen US comics from before about 1960 the time left after five pages was off by 19.9 % instead of 28.0 %. On manga (one artist) nothing could be shown, and Japanese volumes got worse; it failed on webcomics and scans. A device can't tell these kinds apart, a guard that was to stop the harm didn't, and drawing the page ahead would need a background process. The times were worked out from words and panels, not measured on readers |

A model reaches the screen only by beating what is there, measured by replaying saved history. KOReader's own estimate is one of the benchmarks. Whether you'll drop a book is shown as history, not predicted: one person gives too few examples.

**On the device:** pure Lua, no network. Small work runs in slices under 50 ms after a page turn. Nothing runs in a background process. If counting the words of a book's pages takes too long, only every tenth page is tried.

**Models are plain Lua modules with no KOReader imports**, so the device and the PC replay tool run the same code.

### Model files, updated on their own

Trained weights and starting values are **data files, separate from the plugin's code**, so better models can reach readers without a new plugin version.

- **Each file says what it is:** model name, weights version, file format version, the feature version it was trained on, the languages it covers, training data credits, licence and a checksum.
- **Compatibility is by format and features, never by plugin version.** A file the plugin can't use is ignored, and the one before it stays.
- **Two places:** files shipped with the plugin (one: the net for good places to stop), and a `readingprofile/models` folder in KOReader's data folder, which plugin updates don't touch. The newest compatible file wins.
- **Data only, never code.** Files are parsed, size-limited and checked (checksum, shapes, no broken numbers) before use. Nothing in them is ever run.
- **A new file has to earn its place.** It is tried on this reader's own history, bit by bit, and isn't used if it does clearly worse than the one before or than what everyone starts with. One tap goes back to what came with the plugin.
- **What the plugin learned about you survives.** The personal layer is kept apart from the weights and tied to their version. After an update it is learned again from the saved history.
- **Getting an update:** put the file in the folder. The plugin downloads nothing.
- **The net for good places to stop** knows nothing about the reader, so it isn't tried on the history: the newest file that fits is used. Its files lie in a folder of their own, `text`, inside both places.

### Good places to stop

The end of a chapter is one, and KOReader knows it. In a long chapter there are others:

1. **A break that is printed in the book,** such as a row of stars. Found in any language. In a book that has them the net isn't asked.
2. **The end of a scene, in English books without printed breaks.** A net with 272,000 weights looks at the gaps between paragraphs, 40 words before and 56 after, together with 23 plain facts: is there talk on both sides, does the next paragraph begin with a time, are there new names. It speaks up only when it is sure.

**How it was made.** 866 novels in English from Project Gutenberg, picked from 1,299 and split by author: 703 to train, 38 to choose, 125 for one last look. The authors' own breaks were hidden, and the net had to find them. Before that it learned its words from the same books, and to tell a real next paragraph from one of elsewhere in the book.

**How good it is,** on books it had never seen, looked at once, against the best plain rule from the same 23 facts:

| | Net | Plain rule | Any gap |
|---|---|---|---|
| Finds the one hidden break in 2,500 words, exactly (496 places, 54 books) | 28 % | 16 % | 3 % |
| In books without breaks (28): places that a blind judge called poor, two judges | 1 and 2 of 30 | 13 and 12 of 30 | 18 and 16 of 20 |

- **Missed:** at first it was asked to find the exact break in 70 % of the cases where it is sure. It finds about 40 %. The author's break is not the only good place, so the blind judging took its place, before the last look.
- **The judges were language models,** not people, and they saw 30 places for each method, half of what was planned.
- **Most of the time it is silent:** it was sure in a quarter of the stretches of 2,500 words.
- **On recent prose it helps less.** Nearly all the books were written before about 1965. On 104 web stories from 2010 to 2025 (225 places, 78 writers) it found the hidden break in 25 %, the plain rule in 17 %. That lead of 8 points (95 % range 0 to 17) is under the 12 it had on older novels. One judge, a language model, saw too few places to tell the two apart.
- **Not known:** how it does on recent novels and on non-fiction.
- The test took the best place of a stretch. The plugin names the next one that is good enough, so that it doesn't change its mind on the way. On the books for choosing both were as good.

**On the device** the text of the chapter is read ahead and looked at in small steps after a page turn, once the chapter's time is known. Nothing of it is written down. In the Lua of KOReader on a PC it takes a tenth of a second for the first page of a book and a hundredth for each page after it, in steps of about 3 ms; a slow e-reader may need twenty times as long. Only a paragraph of many pages makes a longer step, and one of half a second ends it for that book. In a book in which counting pages takes long it stays off.

### Nets that were left out

Other small nets lost to plain rules, or won on one kind of book only and did harm on others (above). They guessed times; what a net is good for here is the text itself. What is missing for comics and manga are modern books by many artists under a free licence, and real page times. The code that ran them is in the repository, not in the package. `page_view.ink_summary`, meant for the page image, stays empty.

The data below was used to check and to try models. No texts and no measurements of single people are in the plugin. Its table of typical speeds holds rounded medians from MECO, one for each language.

| Data set | What | Licence | Used for |
|---|---|---|---|
| [OneStop](https://github.com/lacclab/OneStop-Eye-Movements) | 360 people, English articles by paragraph | CC BY 4.0; its texts CC BY-SA 4.0 | Text difficulty, page state, ranges |
| [MECO](https://osf.io/3527a/) | Short texts in many languages | CC BY 4.0 | Typical speeds, text difficulty |
| [Provo](https://osf.io/sjefs/) | Short English passages | CC BY 4.0 | Check of text difficulty |
| [CopCo](https://osf.io/ud8s5/) | Danish speeches, also read by people with dyslexia | CC BY 4.0 | Check of text difficulty |
| [EMTeC](https://osf.io/ajqze/) | English texts written by language models | CC BY 4.0 | Check of text difficulty, looked at once |
| [Internet Archive](https://archive.org) | Pages of 18 scanned books and comics | Public domain | Page image, page time |
| [Project Gutenberg](https://www.gutenberg.org) | Books in many languages | Public domain | Drawn pages, long books, good places to stop |

Not used: Natural Stories (non-commercial terms), CELER (restricted texts), GECO (no licence stated). A model file trained with features of OneStop's texts would have to be released under CC BY-SA 4.0 and name all sources.

## Export

From the last page of the profile, and from the plugin's menu. Files stay on the device; nothing is uploaded.

| Export | For |
|---|---|
| Pictures (PNG) of all the story screens | Sharing. No titles: "this book" stands in their place |
| JSON, one row per line | Backup, and the replay tool. It can be brought back, on this or a new device |
| The same without titles | Sharing |
| CSV, one file of days and one of books | Spreadsheets. With titles |

**Full exports are personal.** Even without titles, a book's hash and its word counts can identify the book, and timestamps show your daily routine. The **share-safe** option uses salted hashes and days only, and leaves titles, chapters, places and text counts out. It isn't anonymous, see [privacy.md](privacy.md).

## Sharing, later

There is no sharing in the plugin and no server, and none is planned for a certain date. Should readers ever be able to send measurements that help to improve the times, these rules come first:

- **Off by default.** Asked once, in plain words, and never again after a no. It can be turned off at any time.
- **Never the history.** Only a few rough measurements, made for the purpose. No titles, authors, chapter names, positions, word counts or times of day.
- **You see it first:** the exact text, on screen, before anything is sent.
- **Only from then on,** not what was recorded before.
- **You can have it deleted.** For that, files of one person have to carry the same random number. So they are not anonymous, and the text has to say so.
- **The public text comes first:** who receives it, what the server and its host can see, where it is kept and for how long.

## Related plugins

- **KOReader's own Reading statistics:** time, pages, calendar, time left, and an estimated finish date from average time per page and per day. No word counts, no clock time for the chapter, no range.
- [koreader-wpmstats](https://github.com/FPsamuraiG/koreader-wpmstats): careful words-per-minute timing in the status bar.
- [wpmstats.koplugin](https://github.com/jandamm/wpmstats.koplugin): words per minute from Calibre's counts.
- [KoInsight](https://github.com/Ko-Insight/KoInsight): a web dashboard for KOReader's statistics.

This plugin is about when you'll finish, how a book compares with your others, and who you are as a reader.

## Not planned

Language models on the device, goals, streaks, reminders, importing KOReader's older statistics, or a sync of our own: KOReader's cloud sync and Readest's plugin already bring the reading of all devices together.

## Build order

1. **Record and predict**
   - 1a. Recorder with the complete data format, JSON export, and a timing check of word counting
   - 1b. Replay tool and made-up readers
   - 1c. Speed model, chapter time, prediction log
2. Session end, habits, finish day, opening line, back matter
3. Adaptive ranges, slow start, profile story, Reading form, types and labels, other exports, import
4. The time of pages without text
5. Release: translations, screenshots, testers on other devices

Made-up readers (steady, distracted, weekend-only) prove the logic, **not** the accuracy. Only real reading can do that.

## Open questions

- Time and battery cost of word counting on slow devices. If counting is too slow, only every tenth page is counted.
- How the text looks beside other interface plugins.
