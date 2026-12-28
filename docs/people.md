[← Contracts](contracts.md)

# Made-up readers

`tools/people.lua` holds 100 readers who don't exist. They are there to test reading-time estimates on something closer to real people than the six readers of `tools/simreader.lua`. This file says what every trait means and how it acts, so that a generator can turn a person into an export file.

- Nobody in the file is a real person. The descriptions are invented.
- The traits were drawn once from the distributions below and then fixed. The Lua file is the authority; the distributions describe it.
- `set = "tune"` (70 people) may be used to choose and tune a model. `set = "test"` (30 people) only judges a finished model. Never tune on them.
- *Measured* means: worked out from one of the three data sets under [Credits](#credits). *Assumed* means general knowledge, not checked against data here.

## Who they are

The mixture is meant to look like the readers of a free e-reader app: mostly adults who read for pleasure, many of them not in English, a good number in two languages. This is assumed; no usage data of such an app was available.

| Group (`group`) | People | Who |
|---|---|---|
| `ordinary` | 36 | One language, novels and some non-fiction: bedtime, commute, sofa, weekend, lunch break |
| `bilingual` | 22 | Two or three languages; 6 of them are learning one |
| `study` | 10 | Students, textbooks, notes, readers who jump around non-fiction |
| `heavy` | 8 | Hours a day, binges, web novels |
| `young` | 6 | Aged 10 to 17 |
| `old` | 8 | Aged 66 to 83, most with large print |
| `script` | 10 | Chinese, Japanese, Thai, Arabic, Hebrew, Persian, Greek, Ukrainian |

Traits cut across the groups. Counted over all 100:

| Trait | People |
|---|---|
| Two or more languages | 23 |
| Under 18; 65 and over | 7; 9 |
| A script counted in characters; right-to-left | 8; 4 |
| Scroll mode; automatic turns | 4; 2 |
| A shared device (three pairs) | 6 |
| A clock change or a trip | 10 |
| Falls asleep in one sitting of ten or more | 8 |
| Interrupted 2.5 times an hour or more; interruptions that come in runs | 4; 17 |
| Skims often; re-reads often; takes notes | 9; 15; 13 |
| Textbooks | 9 |
| One book in six or more is much harder than the rest | 38 |
| Takes a book up again after weeks with other books | 61 |
| 750 units or more on a page | 4 |
| Breaks of a month or more; under 60 days of history | 13; 7 |

### What the population looks like

A generator can be checked against these. They come from the traits alone, before any chance. "As English" divides a speed by the `ratio` of its language.

| | Median | 10% to 90% | Smallest to largest |
|---|---|---|---|
| Speed in the first language, as English, units a minute | 248 | 152 to 350 | 124 to 458 |
| The same, aged 18 to 64 | 252 | 162 to 351 | |
| Second language against the first, as English | 0.72 | 0.40 to 0.88 | 0.38 to 1.00 |
| Sittings a week | 5.9 | 3.2 to 12.6 | 0.6 to 30.7 |
| Minutes a sitting (median of the plan) | 33 | 18 to 60 | 9 to 117 |
| Hours a week | 3.2 | 1.5 to 6.8 | 0.4 to 24.4 |
| Pages a sitting | 33 | 15 to 88 | 7 to 147 |
| Seconds a page, undisturbed | 57 | 33 to 97 | 21 to 278 |
| `noise_sd` | 0.18 | 0.13 to 0.25 | 0.10 to 0.39 |
| Days of history | 180 | 60 to 365 | 21 to 540 |

The two sets agree: median speed 247 (tune) and 250 (test), sittings a week 5.7 and 6.5, minutes a sitting 33 and 32, and every group has 20% to 40% of its people in the test set. The spread of speed, as a standard deviation of the logarithm, is about 0.33.

In the generated histories, expect on top of this: a sitting's real length is spread widely around its plan (`minutes_sigma`); real time per page is longer than the undisturbed time by pauses and re-reading, typically 10% to 25%; about one book in five is not finished.

## The file

`people.lua` returns one table:

- `base_wpm`: 245, the speed of a native adult reading a plain novel in English, in units a minute.
- `languages[code]`: `ratio` (median speed against English), `script`, `unit` (`word` or `char`), `page_x` (units on a page against English).
- `devices[name]`: screen and `page_units`, the units on a full page of English at font size 22.
- `book_kinds[name]`: see [Books](#books).
- `people`: the list. Each person has `id`, `set`, `group`, `about` and the traits below.

Conventions in this file:

- A **unit** is a word, or a character in a script without spaces, as in the contracts.
- **Lengths in units are given for English.** For a language with `unit = "char"`, multiply every such length by its `ratio` (a Chinese novel has 1.6 times as many units as the same novel in English). This covers book and chapter lengths and the constants 250, 1,500 and 3,000 below. `u_e` is a page's units divided by that ratio: its size as English.
- `_per_100` is a count for 100 pages of 250 units read forward. On a page it happens with probability value / 100 × `u_e` / 250, so a page with four times the text sees four times as much. Above 1, it happens more than once.
- `_pct` is a percentage; "slower by p%" means the speed is divided by `1 + p/100`.
- `_share` is a probability from 0 to 1.
- LN(m, s) is a log-normal value with median m and standard deviation s of its logarithm. N(m, s) is normal. U(a, b) is uniform.
- Days count from 0, the first day of the history. Hours are local wall-clock hours, 0 to 24.

## Time on one page

A page with `u` units, read from top to bottom without anything else happening, takes

    seconds = u × 60 / v + TURN_COST_S
    ln v = ln wpm                                  the language's speed on day 0
         + ln(1 + growth_pct_y / 100) × day / 365  growth
         + W(week) + B(book) + S(sitting)          drift, this book, this sitting
         - difficulty_sens × (D(book) + C(chapter) + T(page))
         + 0.12 × q                                dialogue on the page
         + start and end of the book
         - warm-up - tiredness - sleepiness - back from a break
         + noise

| Term | Rule | Source |
|---|---|---|
| `wpm` | Per language, in `langs`. For a native adult it was drawn as 245 × `ratio` × age factor × exp(0.30 × z + N(0, 0.075)), z being the person's own N(0, 1), shared by all their languages | Spread: measured, 0.28 to 0.32. Level: assumed, see [Sources](#where-the-numbers-come-from) |
| Age factor | 0.55 at 10, 0.68 at 12, 0.82 at 14, 0.93 at 16, 1 from 18 to 55, 0.93 at 65, 0.85 at 75, 0.75 at 85, straight lines between | Assumed |
| `growth_pct_y` | Per language. Children 14% a year at 10 down to 2% at 17; a learner's language 10% to 30%; a fluent second language 0% to 5%; from 75 on, -2% | Assumed |
| W | A random walk: every week adds N(0, `drift_sd_week`). Kept within ±0.35 by reflection. One walk for all languages | Assumed |
| B | N(0, `book_sd`), once per book. A book read before (`rebook_share`) adds 0.11 | Measured in part: 0.095 between articles for one reader |
| S | N(0, `sitting_sd`), once per sitting | Assumed |
| D | `difficulty` of the book's kind + N(0, `difficulty_sd`), once per book. A share `hard_book_share` of the books is much harder: D gets U(0.35, 0.7) more | Assumed, see [Books](#books) |
| C, T | N(0, 0.04) per chapter and N(0, 0.07) per page. The page's text counts should move with T: see [Text counts](#text-counts) | Measured: 0.09 between paragraphs |
| q | The share of the page that is dialogue, see [Books](#books) | Assumed |
| Start | In the first 3,000 units: slower by `start_slow_pct` of the kind at unit 0, falling in a straight line to nothing | Assumed |
| End | In the last 8% of the book: faster by `end_fast_pct`, rising in a straight line from nothing | Assumed |
| Warm-up | Slower by `warmup_pct` × exp(-r / 1,500), r being the units read so far in the sitting | Measured in part: 9% over the first 1,000 words of a lab session |
| Tiredness | Slower by `tired_pct_h` for every hour of reading in the sitting beyond the first half hour. May be negative | Assumed |
| Sleepiness | Slower by `sleepy_pct` while the local hour is within 6 hours after `sleepy_from_h` | Assumed |
| Break | Slower by 5% in the first sitting after 14 days or more without reading, or without this book | Assumed |

**Noise.** With `u_e` never under 20:

    s      = noise_sd × (250 / u_e) ^ 0.25
    noise  = a + f
    a      a chain within the sitting: the first is N(0, s_a), then a' = φ × a + N(0, s_a × sqrt(1 - φ²)),
           with s_a = s × sqrt(noise_slow_share) and φ = noise_corr ^ (u_e / 250)
    f      N(0, s_f) with probability 1 - tail_share, else N(0, tail_factor × s_f),
           with s_f = s × sqrt((1 - noise_slow_share) / (1 - tail_share + tail_share × tail_factor²))

So `noise_sd` is the whole spread of one 250-unit page, `noise_slow_share` the part of its variance that carries over to the next pages, and `noise_corr` how much of that part is left 250 units later. Short pages are noisier, but far less than independent words would be (the exponent would be 0.5).

| Trait | Drawn from | Source |
|---|---|---|
| `noise_sd` | LN(0.18, 0.28), within 0.09 and 0.40; skimmers × 1.25 | Measured: 0.234 for 107 words, which is 0.19 at 250; from person to person it varies with a log spread of 0.28 |
| Exponent 0.25 | fixed | Measured: 0.252, 0.229, 0.219 at 77, 107, 140 words |
| `noise_slow_share`, `noise_corr` | U(0.15, 0.40), U(0.35, 0.70) | Measured in a lab: about 0.18 and 0.43. Assumed wider at home |
| `tail_share`, `tail_factor` | U(0.02, 0.07), U(2, 3) | Measured: 2% of paragraphs beyond 2.5 standard deviations where a normal curve has 1.2%, more of them slow than fast |

## On the page

Each of these is decided for every page that is read forward. Several can fall on one page.

| Trait | What happens | Drawn from |
|---|---|---|
| `reread_per_100` | Part of the page is read again: add 0.67 × U(0.2, 1.0) of the page's reading time | LN(3, 0.7); careful readers × 3, students × 2, skimmers × 0.4 |
| `skim_per_100` | Only a part U(0.15, 0.5) of the page is read: the reading time is multiplied by it. For people with a value of 8 or more the chance on each page is multiplied by 2 × (1 - q), so description is skimmed and dialogue is not | LN(0.8, 0.9); skimmers × 15, jumpers × 8; at most 40 |
| `skip_per_100` | 1 + a geometric number (mean 3) of pages are flipped forward unread, U(0.6, 2.5) seconds each | LN(0.5, 0.8); skimmers × 6, jumpers × 6 |
| `back_per_100` | Half the time *early*: U(1, 4) s after the page appears the reader turns back one page, stays U(8, 25) s, turns forward and reads the page in full. Otherwise *late*: after a part U(0.3, 1) of the page the reader turns back 1 to 3 pages (U(0.7, 2) s on each page in between), stays U(5, 40) s, returns the same way and reads the rest of the page, plus 2 s to find the place | LN(1.5, 0.7); careful × 3, students × 2 |
| `jump_per_100`, `jump_return_share` | The reader leaves for another chapter: through the contents (covered U(3, 15) s, 70%), a link (20%) or a search (covered U(8, 40) s, 10%). With probability `jump_return_share` they look for U(4, 60) s and jump back to finish the page. Otherwise they stay and read on from there | LN(0.4, 0.8), jumpers × 20, students × 4; return 0.8, jumpers 0.3 |
| `lookups_per_1000` (per language) | Per 1,000 units read, multiplied by 1 + 2 × max(0, D): a dictionary window, covered LN(8, 0.6) s; one in ten is followed by Wikipedia or a translation, covered LN(30, 0.6) s; then U(1, 4) s more on the page. From 8 per 1,000 on, 30% of lookups end in a highlight | Native: none for 30%, else LN(0.3, 1.0); children under 13 LN(1.5, 0.6); fluent LN(2, 0.7); learner LN(20, 0.5) |
| `highlight_per_100` | A highlight of LN(120, 0.8) characters; add U(3, 8) s | None for 55%, else LN(2, 1); students × 5 |
| `note_per_100` | The note editor, covered LN(40, 0.8) s | None for 85%, else LN(0.5, 0.8); students LN(3, 0.6) |
| `menu_per_100` | The top or bottom menu, covered U(3, 20) s | LN(1, 0.6) |
| Footnotes | `footnotes_per_100` of the book's kind: a footnote window, covered LN(10, 0.6) s | |
| `micro_per_100` | A glance away: add LN(6, 0.7) s without a touch. No recorder can see it | LN(12, 0.5) |
| `pause_per_100`, `pause_median_s`, `pause_sigma` | The reader stops at a random place on the page for LN(`pause_median_s`, `pause_sigma`) s, at most 4 hours. Before a pause of over 2 minutes they press the button or close the cover with the probabilities in `end`; otherwise the device sleeps by itself when `suspend_s` runs out. After more than 10 minutes, 30% start the page again: add 0.67 × the part already read | LN(3, 0.6), LN(50, 0.4), U(1.0, 1.5); students × 1.5 |
| `interrupt_per_h`, `interrupt_end_share`, `interrupt_run` | Someone interrupts, at this rate per hour of reading: a pause of LN(120, 1.3) s. With probability `interrupt_end_share` the reader doesn't come back: the sitting ends in the middle of the page. `interrupt_run` is the mean length of a run: after an interruption, each following page is interrupted again with probability 1 - 1 / `interrupt_run`, by a pause of LN(40, 1.0) s, until one page escapes | LN(0.3, 0.7), 0.25, run 1 to 2; parents LN(4.5, 0.3), 0.35, run 3 to 5; an open-plan office 3 an hour, run 3 |

A sitting that begins on a half-read page: half the time the reader starts the page again (the part seen before takes 0.85 of its time), otherwise they read only the rest.

All the "0.67" come from one measurement: a paragraph read a second time is read 1.49 times as fast. The rates and lengths in this table are assumed.

## Sittings

| Trait | Meaning |
|---|---|
| `slots` | The times of day this person reads. Each has `hour` and `sd_h` (a sitting starts at N(`hour`, `sd_h`), local time), `per_week` (mean number of sittings a week), `minutes` (median planned length) and `weekend_x` |
| `weekend_x` | How much likelier a sitting is on Saturday or Sunday than on a weekday. The week's mean stays `per_week`: a weekday has weight 7 / (5 + 2 × `weekend_x`), a weekend day `weekend_x` times that |
| `week_sigma` | Some weeks are busier: every week has a factor exp(N(-σ²/2, σ)) on all rates |
| `minutes_sigma` | Planned length = LN(`minutes`, `minutes_sigma`), within 1 minute and 5 hours |
| `chapter_stop_share` | When the planned time is up, with this probability the reader goes on to the end of the chapter, if that is no further than the larger of 5 minutes and 40% of the plan. In the last 5% of a book, 80% read on to the end if it is under 45 minutes away |
| `asleep_share` | Of the sittings that touch the sleepy hours, this share ends with the reader asleep: see below |
| `gap_per_y`, `gap_median_d` | Breaks without any reading: this many a year, each LN(`gap_median_d`, 0.8) days. After a break of over 30 days, 40% never open the book again; the others flip back U(2, 6) pages and read those again |
| `binge_per_y`, `binge_days`, `binge_x` | Holidays: this many a year, each `binge_days` long. All rates × `binge_x`, planned lengths × 1.5, no wait between books |
| `end` | How a sitting ends: `button`, `cover` (the device sleeps at once), `timeout` (the reader walks away and the device sleeps after `suspend_s`) or `close` (the book is closed) |

The number of sittings in a slot on a day is a Poisson number with mean `per_week` / 7 × day weight × week factor × binge factor, and 0 during a break. Sittings that overlap become one.

**Falling asleep.** The last U(3, 10) pages slow down in steps from 1.1 to 2 times the normal time, each with a re-read. The last page is never finished: no touch, and the device sleeps after `suspend_s` (if that is 0, it stays awake for U(5, 9) hours). With automatic turns on, pages go on turning unread for U(5, 40) minutes first. At the next sitting the reader flips back U(1, 4) pages, or all the unread ones, and reads them again 1.25 times as fast.

How the traits were drawn: `per_week` and `minutes` come from 16 day patterns (bedtime, commute, sofa, weekend, lunch, night owl, early, retired, student, parent, child, irregular, binge, many short sittings, rare), each person's rates times LN(1, 0.3) and lengths times LN(1, 0.25). `minutes_sigma` U(0.45, 0.8), `week_sigma` U(0.3, 0.7), `chapter_stop_share` U(0.2, 0.8). `asleep_share`: LN(0.15, 0.4) for those described as dozing, a small value for half of the other bedtime readers, else 0. `gap_per_y` LN(1.5, 0.7), `gap_median_d` LN(12, 0.5), both larger for lapsed readers. All assumed.

## Books

A new book: the language by `share` in `langs`; the kind is that language's `kind` if it has one, else drawn by the weights in `kinds`.

| Kind | Units | Chapter | Difficulty | Dialogue | Slow start | Fast end | Footnotes per 100 | Pictures | Abandon × |
|---|---|---|---|---|---|---|---|---|---|
| `fic` genre fiction | 90,000 | 3,500 | 0 | 0.40 | 6% | 10% | 0.2 | 0.005 | 1 |
| `lit` literary fiction | 85,000 | 5,000 | 0.12 | 0.25 | 10% | 5% | 1 | 0.005 | 1.3 |
| `classic` | 120,000 | 4,500 | 0.22 | 0.30 | 12% | 5% | 3 | 0.01 | 1.6 |
| `web` web novel, serial | 600,000 | 2,200 | -0.05 | 0.45 | 3% | 3% | 0 | 0 | 0.8 |
| `nonfic` popular non-fiction | 75,000 | 6,000 | 0.15 | 0.05 | 5% | 0 | 8 | 0.03 | 1.5 |
| `text` textbook, technical | 150,000 | 9,000 | 0.45 | 0.02 | 5% | 0 | 5 | 0.12 | 1 |
| `kid` children's chapter book | 30,000 | 1,800 | -0.20 | 0.45 | 5% | 8% | 0 | 0.08 | 0.8 |
| `ya` young adult, light novel | 70,000 | 3,000 | -0.08 | 0.45 | 5% | 10% | 0 | 0.005 | 0.9 |
| `short` stories, essays | 60,000 | 5,000 | 0.05 | 0.30 | 8% | 3% | 1 | 0.005 | 1.4 |

- **Length:** LN(`units`, `units_sigma`); each chapter LN(`chapter_units`, `chapter_sigma`).
- **Difficulty** is on a log scale: 0.45 makes a reader with `difficulty_sens` 1 read at exp(-0.45) = 0.64 of their speed. `difficulty_sens` is N(1, 0.2) within 0.5 and 1.6, plus 0.2 for people with a second language. The only measured point: the same news text in a hard and an easy version differed by 5% in speed. The rest is assumed.
- **A much harder book** (`hard_book_share` of a person's books): D is U(0.35, 0.7) higher, so every page of it is 30% to 50% slower for a reader with `difficulty_sens` 1, lookups double or more, and it is abandoned twice as often. The share is at least U(0.15, 0.35) for readers of classics and textbooks and for learners; for the others it is 0 for 55%, else U(0.05, 0.25).
- **Dialogue:** the book is a row of scenes of LN(1,500, 0.6) units. A scene is dialogue with probability `dialogue_share` / 0.7, and then q = U(0.5, 0.9) on its pages; otherwise q = U(0, 0.15). A page with dialogue holds 1 - 0.25 × q of the usual units.
- **Pictures:** `image_share` of the pages hold a picture and half the text.
- **Abandoning:** a book is given up with probability `abandon_share` × `abandon_x`, at most 0.9, at a place drawn from Beta(1.2, 4): on average after 23%. Only 30% of those get the status `abandoned`; the others are simply not opened. `abandon_share` is drawn from Beta(1.6, 7), within 0.02 and 0.6.
- **Taking a book up again** (`resume_share`, `resume_median_d`): this share of the books given up without a status is opened again LN(`resume_median_d`, 0.8) days later, at least 14, with other books read in between. Half the readers then flip back U(2, 6) pages and read them again; the rest read on from the bookmark. The first sitting is 5% slower, and the slow start of the book applies again at half its size over the next 3,000 units. B and D of the book stay as they were; W has moved on. The book can be given up again. `resume_share` is 0 for 40% of people, else U(0.1, 0.6); `resume_median_d` LN(45, 0.5), within 14 and 200.
- **Textbooks** are never read through: the reader takes U(0.15, 0.6) of the chapters, in any order, and the book is never `complete`.
- **Non-fiction** ends early: the main text stops at U(0.82, 0.95) of the file. The reader stops there; half of them mark the book complete, and `end_reached` is not written.
- **Web novels** are usually not finished within the history.
- **The first pages:** a cover, then U(2, 8) pages of front matter that 60% of readers flip through at 1 to 4 s each.
- `parallel_books`: how many books the reader has going at once. A sitting continues the last book with probability 0.7, else another open one.
- `rebook_share`: the share of books the reader has read before. These are never abandoned.
- `between_books_d`: after finishing a book, LN(`between_books_d`, 0.8) days pass before the next one starts; the sittings in between don't happen.

All of this section is assumed.

### Text counts

The generator should make a page's counts fit its text, since a model may use them. With x = D + C + T of the page: the share of uncommon words about 0.05 + 0.10 × x (never under 0.01), the mean word length about 4.6 + 1.5 × x letters, the mean sentence about 14 + 12 × x words and shorter by 40% × q; quotes about q × units / 6. These are starting values, assumed.

## Languages and scripts

Each entry of `langs` has `lang`, `level` (`native`, `fluent` or `learner`), `share` (of the books), `wpm`, `growth_pct_y`, `lookups_per_1000` and sometimes `kind`. A fluent second language was drawn at 0.66 to 0.88 of what the person would read as a native of it, a learner's at 0.33 to 0.55; both assumed.

| Ratio to English | Languages | Source |
|---|---|---|
| 1.02, 1.01, 0.94, 0.90, 0.88, 0.87, 0.87, 0.85 | `ko`, `ru`, `es`, `pt`, `it`, `nl`, `el`, `he` | Measured (MECO) |
| 0.81, 0.75, 0.70, 0.53 | `de`, `fi`, `tr`, `hi` | Measured (MECO) |
| 0.97, 0.92, 0.88, 0.85, 0.85, 0.78 | `uk`, `ca`, `fr`, `sv`, `id`, `pl` | Assumed |
| 0.65, 0.62, 0.48, 0.45 | `fa`, `ar`, `mr`, `ta` | Assumed |
| 1.60 (characters) | `zh` | Measured in words (1.17), turned into characters at an assumed 1.5 characters a word, less the eye-movement share |
| 2.00, 3.50 (characters) | `ja`, `th` | Assumed: about 490 and 860 characters a minute |

- **Scripts without spaces** (`unit = "char"`): the text is in `cjk_chars`, with a few words in Latin letters in between. A page holds `page_x` times the units of an English page.
- **Right-to-left** (`ar`, `he`, `fa`): nothing differs in the rows. `forward` is the reading direction, whichever side of the screen is tapped.
- **Hindi** has two measured groups, 104 and 159 words a minute; the ratio is their mean. Words a minute are low in Hindi for everyone, so a reader of Hindi and English may well be faster in English even when Hindi is the first language.

## Device

| Trait | Meaning |
|---|---|
| `device_kind` | An entry of `devices`: screen size and `page_units` at font size 22 |
| `font_size` | KOReader's font size. Children and older readers have larger ones |
| `page_units` | Units on a full screen for this person's first language and font: `devices.page_units` × (22 / `font_size`)² × `page_x`, rounded to 5. A page holds this ±12%; the last page of a chapter holds what is left. For a book in another language, use that language's `page_x` |
| `visible_pages` | 2: two columns, held sideways. `page_units` is still the whole screen |
| `view_mode` | `scroll`: the reader moves on by U(0.5, 0.95) of a screen at a time. Only the new part is read, and the time is the time for that part |
| `suspend_s` | Automatic sleep after this long without a touch. 0 = off. Drawn from 300 (15%), 600 (35%), 900 (25%), 1,800 (10%), 3,600 (10%), off (5%) |
| `status_bar` | 1 for 70% |
| `turn` | Shares of `tap`, `swipe` and `key` for a page turn |
| `auto_turn_share` | Share of sittings with automatic turns. The interval is the person's usual page time × 1.15, rounded to 5 s. On 8% of pages the reader taps forward early; on 4% they tap back and forward again. The other turns are untouched |
| `layout_changes_per_100_sittings` | In a sitting, at a random page: the bottom menu, covered U(5, 40) s, then a new layout. 70% font size by 1 or 2 either way, 15% line spacing, 10% margins, 5% font or rotation. 40% are undone within 3 pages. Drawn from LN(3, 0.9) |
| `settle_days` | If present: the rate above and `menu_per_100` hold for this many days, and a tenth of them afterwards |
| `utc_offset_min` | At home |

All assumed.

**A shared device.** Two people with the same `device` (and each other's id in `shares_with`) use one install: one export file, one `install_id`, rows mixed by time. They have their own books and their own font size, which KOReader keeps per book. One book in ten is read by both; then whoever picks it up jumps to their own place first.

## Clock changes and trips

`events` is a list in order of `day`.

| `kind` | Rule |
|---|---|
| `dst` | At 02:00 on that day `utc_offset_min` changes by `shift_min`. The person keeps to the wall clock, but for 3 days the body lags: slot hours are off by half the shift on the first day, fading to nothing |
| `trip` | For `days` days the person is `shift_min` minutes east of home. With `device_follows = 1` the offset of the rows changes on arrival and on return. With 0 the device knows no time zones: it keeps home time for 3 days, then the reader moves the clock by hand, which gives a `clock_jump` of `shift_min` × 60 s and no change of offset; the same backwards U(0, 4) days after the return. Slot hours follow the body, which adjusts by one hour a day. The first and last day have one more sitting of LN(120, 0.5) minutes with 3 more interruptions an hour |
| `clock_jump` | The wall clock moves by `jump_s` seconds against the boot clock: a `coverage` row, and every later `ts` follows the wrong clock. Durations are not touched |

## Four situations, and how they show in the page times

**Several interrupted pages in a row.** A parent with a small child, a desk in an open office, a nurse on shift: `interrupt_per_h` of 2.5 or more for 4 people, and `interrupt_run` of 2 or more for 17. In the rows: three to five page views in a row, each with tens of seconds to minutes more than the text needs, often with a sleep in them (button, cover, or the timer when `suspend_s` is short), and no slow drift before or after. The pages before the run and after it are at the normal speed. One sitting in three or four ends inside the run, on a page left half read; the next sitting then starts with a page that is too fast (only the rest was read) or about normal (read again). A model that takes the last few pages as the new speed is wrong for exactly as long as the run lasts.

**Slow on every page of one much harder book.** `hard_book_share`, 15% of the books or more for 38 people, a smaller share for another 22, none for 40. In the rows: from the first page of that book to its last, every page takes 30% to 50% longer than the same reader's other books, with the same noise around it, no more pauses and no more sleeps than usual. Dictionary windows are at least twice as frequent, and the text counts show it too (longer words, more uncommon ones). Other books read in the same weeks are at the normal speed, so this is not drift. The difference from interruptions: it is steady, moderate, and on every page.

**A book taken up again after weeks or months.** `resume_share` above 0 for 61 people: of their unfinished books, 10% to 60% come back after a median of 3 to 29 weeks, with other books in between. In the rows: `page_view` rows of one `book_id` stop, without a status; rows of other books follow; then an `open` of the old book. Half the time a few `back` turns come first and pages seen long ago are read again, forward, at the speed of a first reading. The first sitting is 5% slower and the book's slow start applies once more at half size. The speed of the book otherwise is what it was (the same B and D), moved by whatever the reader's level did meanwhile (W, growth): for a child or a learner after three months that is 3% to 7% faster.

**Very much text on a page.** Four people have 750 to 1,040 units on a page: Thai counted by the letter on a seven-inch screen, Chinese in small type, and two readers of English with small type on a ten-inch screen, one of them slow and with a textbook. In the rows: a page takes 1 to 3 minutes undisturbed, and 4 to 7 minutes for the slow reader, which is longer than a sleep timer of 300 s allows and around the pause cap of the contracts. (None of the four has that timer; theirs are 600 s to an hour.) Everything counted per 100 pages happens four times as often per page, so most pages carry a glance away, a lookup or a pause, and few are clean. Noise per page is smaller (the exponent 0.25: about 0.7 of the spread of a 250-unit page), but there are few pages: 7 to 15 in a sitting, 4 or 5 in a chapter. The rule for any reader: if the timer runs out while they are still reading, the device sleeps in mid-page; the reader wakes it within U(2, 12) s and reads on.

## Where the numbers come from

Measured on lab readers, mostly students, reading short texts once, with questions afterwards. Scripts and full output are kept with the project's private reports.

| What | Figure | Data |
|---|---|---|
| Speed differs between people | Spread of the log: 0.28 within a language (1,103 people, 29 groups); 0.32 (180 people); 0.28 (84 people) | MECO; OneStop; Provo |
| Median speed, English | 254 and 251 words a minute counting only time the eyes rest on the text; 256 on the wall clock with a question after each paragraph | MECO; OneStop |
| Eyes on text against wall clock | 0.81 of the time a paragraph is on screen | OneStop |
| Languages | Group medians from 104 (Hindi) and 121 (Basque) to 257 (Korean), 261 (Russian) and 321 (Chinese, in words) | MECO |
| One person, from text to text | Spread of the log 0.234 for 107 words (OneStop, wall clock), 0.133 for about 170 words (MECO), 0.176 for 50 words (Provo), both eyes-on-text | all three |
| That spread differs between people | 0.157 to 0.305 from the 10th to the 90th percentile | OneStop |
| Heavy tails | 2.1% of paragraphs beyond 2.5 standard deviations, 0.64% beyond 3; a normal curve has 1.2% and 0.27%. Excess kurtosis 0.85 (OneStop), 6.4 (MECO), 5.1 (Provo) | all three |
| From one text to the next | Correlation 0.21 at a distance of one paragraph, 0.17 at two, 0.11 at five, 0.04 at ten. With each reader's trend over the session removed: 0.09, 0.06, 0.00, or about 0.13, 0.09 and 0.04 after allowing for the bias of the method | OneStop |
| | Sentences within a passage: -0.005 where chance alone gives -0.13, so a little is there | MECO |
| Over a session | Readers get faster: 9% slower than their average in the first 9 paragraphs, 6% faster in the last 9 of 54. The change over 50 paragraphs has median +14%, and from -6% to +52% between the 10th and 90th percentile | OneStop |
| Text difficulty | The hard version of a text is read 5% slower than the easy one. Between paragraphs the spread of the log is 0.09 | OneStop |
| Second reading | 1.49 times as fast (median of 1,944 paragraphs), whether 4 or 20 paragraphs later | OneStop |
| Looking back | 10% of words start a jump back in the text (5.7% to 15.8%); a quarter of reading time is re-reading within the passage (15% to 42%). Slow readers do more of it: correlation -0.55 and -0.61 with speed | Provo; MECO |

What these can't show, and is therefore assumed throughout: everything about days and sittings, pauses at home, tiredness, abandoned books, device habits, children and old readers, second languages, and how a whole book differs from a 100-word text. The level of 245 units a minute is a judgement between the lab figures (207 to 256 on the wall clock) and the 240 to 260 usually quoted for adults reading for pleasure.

## What isn't modelled

- PDFs, comics and other documents without reflow; audiobooks and text read aloud by the device.
- The same book on two devices, with progress carried over.
- A change of taste, health or eyesight; seasons, beyond the breaks and holidays above.
- Any effect of font, light, night mode or screen size on speed. Only the number of page turns changes.
- Furigana and vertical text in Japanese; mixed-language pages.
- Which book suits which time of day: a reader with a textbook and a novel picks between them without regard to the hour.
- Reading aloud to someone else.
- Children and learners improve steadily, without jumps.

## More readers, and real books

`tools/newcomers.lua` mixes as many more readers as wanted out of these: the pages of one, the hours and the shelf of another. Their habits also change over the months. `tools/peoplesim.lua --more 150` writes them, and `--books shelf.lua` lets readers read books of given lengths and chapters instead of made-up ones.

`tests/logic/weekend_people.lua` asks them whether "this weekend" came true. The rule was fixed on the readers marked "tune" and then judged once on 250 new ones: "likely" came true in 78% of 569 cases with made-up books, and in 82% of 328 with the lengths of 30 real books. "Could" came true in 64% and 65%. All of them are made up; no real reader has been checked.

## Credits

The measurements use three data sets, all under CC BY 4.0. Their files are not in this repository. What is here was worked out from them: the figures on this page, and rounded median speeds for each language in `readingprofile_speedmodel.lua`.

- **MECO**, the Multilingual Eye-movement Corpus, release 2.0, version 2.1: Siegelman, N., Schroeder, S., Acartürk, C., et al. (2022). Expanding horizons of cross-linguistic research on reading: The Multilingual Eye-movement Corpus (MECO). *Behavior Research Methods*, 54, 2843–2863, and its second wave. CC BY 4.0.
- **Provo Corpus**: Luke, S. G., & Christianson, K. (2018). The Provo Corpus: A large eye-tracking corpus with predictability norms. *Behavior Research Methods*, 50, 826–833. CC BY 4.0.
- **OneStop Eye Movements**: Berzak, Y., Malmaud, J., Shubi, O., Meiri, Y., Lion, E., & Levy, R. (2025). OneStop: A 360-participant English eye tracking dataset with different reading regimes. CC BY 4.0.

Two more data sets were used to try out models that were then left out ([design.md](design.md), "Nets that were left out"). Nothing of them is in the plugin:

- **CopCo**, <https://osf.io/ud8s5/>: Hollenstein, N., Barrett, M., & Björnsdóttir, M. (2022). The Copenhagen Corpus of Eye Tracking Recordings from Natural Reading of Danish Texts. *Proceedings of the Thirteenth Language Resources and Evaluation Conference*, 1712–1720. CC BY 4.0.
- **EMTeC**, <https://osf.io/ajqze/>: Bolliger, L. S., Haller, P., Cretton, I. C. R., Reich, D. R., Kew, T., & Jäger, L. A. EMTeC: A corpus of eye movements on machine-generated texts. [arXiv:2408.04289](https://arxiv.org/abs/2408.04289). CC BY 4.0.

Links: MECO <https://osf.io/3527a/>, Provo <https://osf.io/sjefs/>, OneStop <https://github.com/lacclab/OneStop-Eye-Movements>. The texts that OneStop's participants read are under CC BY-SA 4.0; none of them is here.

The typical speeds in `readingprofile_speedmodel.lua` for languages that MECO doesn't have are assumptions, set near the average over the 17 languages of the IReST study of reading speed: Trauzettel-Klosinski, S., & Dietz, K. (2012). Standardized assessment of reading performance: The new International Reading Speed Texts IReST. *Investigative Ophthalmology & Visual Science*, 53(9), 5452–5461.

Where the lists of common words come from: [wordlist.md](wordlist.md).
