[← Design](design.md) · [Contracts](contracts.md)

# Contracts for the profile page

What every module of the profile page may rely on. It continues [contracts.md](contracts.md), whose general rules, units and constants apply here too. A gap or a definition that can't work is reported, not bent.

All day numbers, seconds and names below mean the same in every module. Numbers marked *(tune)* may be changed only by looking at the made-up people marked `tune`.

## Constants

In `readingprofile_constants.lua`, all *(tune)*. The `ramp` limits of the types and the minimums of the tellings stay in tables of their own modules.

| Constant | Value | Meaning |
|---|---|---|
| `PROFILE_MIN_SITTING_S`, `PROFILE_MIN_DAY_S` | 120, 120 | Reading time from which a sitting counts, and a day is a reading day |
| `PROFILE_SPEED_MIN_UNITS`, `PROFILE_SPEED_SPREAD` | 10000, 0.35 | Settled speed |
| `PROFILE_MIN_PROMISES` | 5 | Checked chapter times before the page speaks of them |
| `PROFILE_KEEP_DAYS`, `PROFILE_KEEP_SITTINGS_DAYS`, `PROFILE_KEEP_PROMISES` | 400, 100, 30 | What the tally keeps one by one |
| `BAND_MORNING_H`, `BAND_MIDDAY_H`, `BAND_EVENING_H`, `BAND_NIGHT_H` | 4, 11, 18, 21 | Local hours at which the bands begin |
| `FORM_MIN_DAYS`, `FORM_MIN_READING_DAYS`, `FORM_YOUNG_DAYS` | 14, 5, 21 | The number of the week |
| `FINISH_SHOW_DAYS` | 7 | How far ahead a finish date may lie to be shown |
| `TYPE_MIN_DAYS`, `TYPE_MIN_READING_DAYS`, `TYPE_MIN`, `TYPE_LEAD`, `TYPE_HOLD_DAYS` | 28, 10, 0.3, 0.15, 30 | The reader type |
| `TELL_REPEAT_DAYS` | 14 | Days before a telling may come again |
| `SCALE_DAYS`, `SCALE_MIN_S` | 63, 1800 | One scale for all sittings |
| `SCENE_AWAY_DAYS` | 3 | [Where the scene began](#where-the-scene-began): days without the book |
| `DOZE_VIEWS`, `DOZE_TIMER_OFF_S`, `DOZE_AWAY_S` | 150, 20, 3600 | [Drifted off](#drifted-off): page views looked at, how near the sleep must be to the timer, how long ago |
| `DOZE_KNOWN_PAGES`, `DOZE_PAGE_UNITS` | 20, 60 | Pages needed to know the pace, units a page needs |
| `DOZE_LEAST_PAGES`, `DOZE_MOST_PAGES`, `DOZE_PAGES_BEFORE` | 3, 15, 3 | Slow pages, and pages of the sitting before them |
| `DOZE_TIMES`, `DOZE_MOST_TIMES`, `DOZE_SURE`, `DOZE_LEAST_SPREAD` | 1.5, 3, 4, 0.15 | How slow, the most one page adds, standard errors, least spread |
| `BEAT_PART_UNITS`, `BEAT_PART_SHARE`, `BEAT_LEAST_KNOWN`, `BEAT_LEAST_PAGES`, `BEAT_FAR_OFF` | 60, 0.25, 20, 10, 3 | [The heartbeat](#the-heartbeat-of-a-book): what a part and the picture need, pages left out |
| `BEAT_FAST_KNOWN`, `BEAT_FAST_PAGES`, `BEAT_FAST_LEAST`, `BEAT_FAST_MOST` | 24, 80, 3, 10 | The fastest stretch: parts and pages known, its length in parts |
| `BEAT_FAST_TIMES`, `BEAT_SURE`, `BEAT_LEAST_NOISE` | 1.2, 5, 0.05 | How fast, standard errors, least spread |
| `BEAT_LONG_S`, `BEAT_LONG_LEAST`, `BEAT_LONG_MOST` | 1800, 0.05, 0.7 | The longest sitting: its length, and its share of the book |
| `FIT_PAGES` | 32 | Pages counted of a book that is new here |
| `FIT_DAYS`, `FIT_READING_DAYS`, `FIT_EVENING_SHARE`, `FIT_MOST_DAYS` | 28, 7, 0.67, 100 | How many evenings it takes, and when they are called evenings |
| `FIT_BOOKS`, `FIT_MOST_BOOKS`, `FIT_BOOK_UNITS` | 3, 5, 5000 | Earlier books it is compared with |
| `FIT_LONGER`, `FIT_RARER`, `FIT_OVER_EACH` | 1.2, 1.25, 1.05 | Longer sentences or more uncommon words than the middle one of these, and than each of them |
| `TONIGHT_DAYS`, `TONIGHT_EVENINGS`, `TONIGHT_SPREAD_MIN`, `TONIGHT_AHEAD_MIN` | 28, 10, 60, 240 | When there is a usual end of an evening |
| `TONIGHT_LONGER`, `TONIGHT_SHARE`, `TONIGHT_LASTING` | 1.35, 0.85, 5 | When a chapter fits before it |

## The column

### `page_view`

`chapter_pages_left`, INTEGER, the last column. Pages between this page and the end of its chapter: 0 means that the chapter ends on this page. NULL on a page that is in no chapter, such as a title page or a preface (`backmatter.here`). From `ReaderToc:getChapterPagesLeft(page, true)` when the page appears. With two pages on screen, the value of the right-hand page if it belongs to the same chapter, so that 0 always means "the chapter ends in view". NULL in the last chapter, without chapters, in scroll mode and after any error. Share-safe rule: `drop`.

Schema version 2. `schema.migrations[1]` is one `ALTER TABLE ... ADD COLUMN`. Rows from before have NULL. The export format stays 1.

A chapter that ends half way down the page on which the next one begins counts as ending on the page before.

## Words

| Word | Meaning |
|---|---|
| **Day** | Starts at 4 am local time: `floor((ts + 60 × offset - 14400) / 86400)`, with the row's own offset. Day 1 is the lowest day with a page view. Views from before 2026 have a wrong clock: once there is a later one, their days are left out of `days` and `totals.reading_days` |
| **Calendar day** | `floor((ts + 60 × offset) / 86400)`: what a date in a sentence uses. A sitting that begins at half past midnight belongs to the day before, but its date is the new one |
| **Reading time** of a view | `classify.read_s`: `min(max(0, awake_s - covered_s), PAUSE_CAP_MAX_S)`. If the device slept by its timer, or after a time without a touch that makes a page *uncertain*, that time counts only as long as this reader still needed for the page, by the pace in this book until then. Every view counts, whatever its kind. All details says so |
| **Page read** | A view with units above 0, entered by `forward` or `open`, left by `forward`, with reading time of at least `classify.fastest_s(row)`. A page is what is on screen: two pages side by side are one |
| **Sitting** | As `classify.sittings`. Its length is the sum of reading time. It **counts** from `PROFILE_MIN_SITTING_S` *(tune)*. Its day is the day it began |
| **Reading day** | A day with at least `PROFILE_MIN_DAY_S` of reading time *(tune)* |
| **Recorded day** | A day from day 1 on that doesn't lie wholly between a `plugin_off` and the next `plugin_on`, or the first page view after it if that comes sooner |
| **Furthest** | Per book: the highest `progress` of a page read |
| **Read range** | Per book: the stretches of `progress` that pages read have covered, each page from its `progress` to `progress + 1 / page_count`, joined where they touch or lie within `1.5 / page_count`. At most 150 a book; beyond that the shortest is forgotten |
| **Page read again** | A view with units above 0, without `page_share`, whose middle lies in a read range that ends at least `1.5 / page_count` further on, with reading time from `fastest_s` to `PAUSE_CAP_MAX_S`. Counted only in runs of 2 or more. Scroll mode is recognised by a `progress` that isn't `(page - 1) / page_count` |
| **Page the screen slept on** | `sleep_count >= 1`, `longest_sleep_s <= 30`, `idle_before_sleep_s >= 60`, left by `forward` |
| **Stopped at a chapter end** | Look at the last view V of a counting sitting, and at the time on it before the sitting ended: `awake_before_sleep_s` if it slept longer than `SITTING_GAP_S`, else reading time. **Yes** if V has `chapter_pages_left = 0` and that time is at least `fastest_s`. **Yes** if V was entered `forward` from a page read with `chapter_pages_left = 0` in the same sitting, and that time is below `fastest_s`: the new chapter was seen but not read. **Not known** (nil) if V and the page read before it both have NULL. Otherwise **no** |
| **Band** | Of a moment, by local hour: morning 4 to 11, midday 11 to 18, evening 18 to 21, night 21 to 4 *(tune)*. A view belongs to the band in which it began |
| **Reached by reading** | A place in a book, when a page read lies at or after it and at least half of the way from `first_seen_progress` to it lies in read ranges by then |
| **Finished** | A book with status `complete`, or with `end_reached` after 0.9 was reached by reading; in a book of under 20 pages the last page but one is enough. A `complete` within 60 s of `first_seen_ts` doesn't count: the book was finished before. It is finished here with a new `complete`, or with `end_reached` if the way counts from the start of the book. Where the story ends before the book does, its end takes the place of the book's end, half and 0.9 included, and leaving its last page forward after reading it counts like `end_reached`. `finished_day` is the first day of that; a later status `reading` or `abandoned` clears it |
| **Settled speed** | Not `learning`, at least `PROFILE_SPEED_MIN_UNITS` units of pages read in that language on at least 2 reading days, and `(high - low) / wpm <= PROFILE_SPEED_SPREAD` from `m:clean_wpm` *(tune)* |
| **Usual** | Always a median of the reader's own figures, never an average. Where the count is even, the lower one of the two in the middle |

Nothing in the profile may rely on `book.total_words`, `page_view.word_offset` or `words` in a TOC item: stage 1 doesn't fill them on a device. The made-up people have them; tests must not use them.

## The tally

The screens never read the history. A pure module, `readingprofile_tally.lua`, keeps running sums, fed one row at a time.

```lua
tally.NAME = "profile"   tally.VERSION = "profile-8"
t, discarded = tally.new(state, C)
t:add(table_name, row)        -- page_view, book, book_event, reader_event, prediction, coverage, toc_snapshot, layout. Others are ignored
t:forget_book(book_id)        -- nothing of it stays
t:upto() -> { page_view = id, book_event = id, reader_event = id, prediction = id, coverage = id, toc_snapshot = id, layout = id }
t:state() -> table            -- JSON-safe, keys are strings or 1..n
t:snapshot(now_ts, utc_offset_min) -> snap
```

- **Order.** `page_view` rows come by `id`. A `prediction` row comes before the `page_view` row it points to, as on the device. `book` and `coverage` rows come before the page views that follow them. The other tables may come in any order. Catching up keeps this: before a view with id V, the predictions with `page_view_id <= V`.
- **Saved** as `model_state` key `profile`, only before a durable flush. After a crash the state is behind: `upto()` says from where to feed again. `discarded`, or no state: feed everything, in slices.
- **Size.** Days older than 400 days fold into months; sittings older than 100 days are dropped; books stay. The state of a reader with 3 years and 1,000 books must encode in under 100 ms on the PC.

`snap`, all times in seconds, days as day numbers. `today` is never before the day of the last page view, for a clock that is behind or a flight west. Without any page view `first_day` is nil and `day_no` is 0.

```lua
{ today, first_day, day_no,                       -- day_no = today - first_day + 1
  days = { [day] = { read_s, pages, units, sittings, reading = bool, recorded = bool,
                     band_s = { m, d, e, n }, again = n, slept = n, text_pages = n, end_pages = n } },
  months = { ["2026-12"] = { read_s, pages, reading_days } },
  sittings = { { start_ts, utc_offset_min, day, read_s, pages, units, book_id, books,
                 at_chapter_end = bool|nil,
                 end_ts, gain } ... },            -- new: end_ts, gain. Counting ones, oldest first
                 -- open = true on the last one while it is under way, if a time was handed in
  books = { [id] = { title, lang, first_day, last_day, read_s, pages, units, reading_days,
                     lookups, highlights, notes, finished_day, furthest, first_seen_ts,
                     first_seen_progress, file_mtime, units_per_page,
                     half_day, tenth_day, first_seen_day,                  -- new: these three
                     first_chapter = { units, day }|nil,                   -- new
                     beat|nil,                        -- for heartbeat.of; finished books only
                     text = { pages, units, sentences, words, uncommon }|nil,
                     layout_pages,                    -- new: pages read in the latest layout
                     sizes = { { size, pages } ... } } }, -- font sizes, the one of most pages first
  langs = { [lang] = { units, pages, reading_days } },
  totals = { read_s, pages, units, reading_days, sittings, books, finished,
             recorded_days },                     -- new. Complete days only: today isn't in it
  promises = { { day, err_s } ... },              -- the last 30, oldest first
  first_pages, uncommon = { n, sum, squares },    -- one difference per sitting, see below
  size_days = { both, larger, smaller },          -- days with one book read before and in the evening
  battery = { percent, hours } }                  -- of an hour awake; nil until it is known well
```

- `end_pages` counts pages read with `chapter_pages_left = 0`, `text_pages` those where it isn't NULL. A view with `page_share` counts as so many pages; `pages` goes up when one is complete. `units_per_page` is the mean over pages read in the book's latest layout; the layout before it is remembered too, older ones aren't. `book_id` of a sitting is the book with most reading time in it, `books` how many had a page view.
- `text` of a book sums up its pages read whose sentences were counted; `words` and `uncommon` only of those with a count of uncommon words.
- `sittings`, `langs` and `totals` count from the first page view on; only `snap.sittings` is cut at 100 days. `totals.sittings` counts the counting ones.
- `lookups` counts `dictionary`, `wikipedia` and `translate` events.
- `layout` rows come before the page views that use them; `id` and `font_size` are enough. A page without its row has no size.
- **How it goes** (`readingprofile_compare.lua`). A difference is the mean log of the seconds per unit on some pages of a sitting, minus that on others of the same sitting and book, weighted by units, a second taken off each page for its turn. So language, book, layout and time of day aren't in it. Pages count if they are new ground, not the sitting's first view, within 3 times the book's pace either way, and without a menu, a sleep or a new layout on them. A book gives its pace after 2,000 units; the pace of the 8 books read last is kept.
  - `first_pages`: units 1 to 1,000 of the sitting (400 or more of them) against 1,500 to 5,000 (1,000 or more). Not in the first 3,000 units of a book.
  - `uncommon`: pages with a larger share of uncommon words than the book had so far, against those with a smaller one; 4 or more of each, of 60 units or more, after 3,000 units of the book.
- **`battery`.** The level is known when a book opens and after a wake, so a drop always has a sleep in it. `drop = a × hours awake + b × hours asleep` by least squares, both through zero, older looks fading with a half-life of 60 hours awake. Left out: anything on the charger or over an open, a rise, sleeps of more than 14 hours. nil under 20 hours or 15 looks, or with a standard error above 7%.

| New field | Meaning | Costs |
|---|---|---|
| `end_ts` | Start of the sitting's last view plus the time on it before the sitting ended (see *Stopped at a chapter end*), at most `PAUSE_CAP_MAX_S`. Never before `start_ts` | A number per sitting |
| `gain` | Part of `book_id` that this sitting read for the first time, 0 to 1: how much the read ranges grew | A number per sitting; the ranges, up to 300 numbers per book, usually 2 |
| `half_day`, `tenth_day` | Day on which 0.5 and 0.9 were first reached by reading, if the book was first seen before that place. Else nil | Two numbers per book |
| `first_chapter` | What had been read of the book, and the day, when its first chapter ended: at the first page read with `chapter_pages_left = 0` after 500 units, since title page and dedication may be chapters too. nil if reading went on past a chapter's end without reading it, so that a later chapter isn't taken for the first | Two numbers per book, one more until then |
| `first_seen_day` | `first_seen_ts` as a calendar day, with `first_seen_utc_offset_min` | Worked out from the row |
| `recorded_days` | All of them, also the folded ones | One number |

Sums that P1 keeps besides these (hours of the day, weekdays, longest day) are welcome but nothing here needs them: weekdays and the longest day follow from `days`.

**A promise** is the first `chapter_eta` row with `visible = 1`, a `target_xp` and one of the keys `ends_at`, `long_ends_at` (a clock time) or `left`, `long_left`, `short` (minutes), per sitting and target. Its end is `shown_value`, or `ts + 60 × shown_value` for minutes. It is kept when the page after that end appears: `pages_left` forward turns later, all in the same sitting, same book, no jump, no layout change, no page under `fastest_s`. `err_s` = that page's `start_ts` minus the promised end. Otherwise it is dropped without a score. `pages_left` includes the page in view, so with 1 the next page is the one.

## The heartbeat of a book

`readingprofile_heartbeat.lua`, pure. The reader's pace along a book, against their own average in it.

- **Sums.** The book is cut into 40 parts by `progress`, so a new layout changes nothing. Each part has whole milliseconds and units; a page is shared out over the parts it covers. The tally keeps them for the 24 books read last; what was read before a book fell out of these stays unknown.
- **Which pages:** read pages, a second taken off for the turn. Not with a sleep or a new layout on them, turned without a touch, longer than `PAUSE_CAP_MAX_S`, or more than 3 times off the book's pace once that is known (3,000 units).
- **A part is known** with 60 units and a quarter of what the parts of this book usually have. The picture needs 20 known parts and 10 pages. Parts that aren't known are empty.
- **What is said,** the first of these that holds:
  1. `beat.fast`: 3 to 10 parts in a row, 1.2 times as fast as all the rest and 5 standard errors above it. The spread comes from the differences between neighbours, and is 0.05 at least. Needs 24 known parts and 80 pages. Parts behind the story are left out. A longer fast stretch isn't one that stands out.
  2. `beat.long`: the longest sitting with the book, from 30 minutes, if it went through 5 to 70% of it. A page that doesn't go on from where the sitting was isn't on its way.
  3. `beat.plain`: nothing but the picture.
- **Measured** on the made-up readers, 416 finished books with a picture: 56 have a fastest stretch. With the pages of the same books shuffled, 13 of 4,160 do. Those not used for tuning, looked at once: 15 of 204, and 10 of 2,040 shuffled, so about one such line in 15 may be chance. `tools/heartbeat_people.lua`.

## Drifted off

`readingprofile_doze.lua`, pure: `doze.is_asleep(last, now_ts, C)` and `doze.find(last, rows, now_ts, C) -> { page, page_count, start_xp } | nil`. `last` is the page view on which the device fell asleep, `rows` the newest ones of the history.

- **The device fell asleep by itself:** `sleep_cause` is `software` or `unknown`, there was one sleep on the page, and `idle_before_sleep_s` is within 20 s of `suspend_setting_s`. A full-screen clock that another plugin puts up by itself about then, instead of the sleep, counts as this sleep. Never after `button` or `cover`. A Kindle's own timer looks like the button, so where that is the one that runs, nothing is said.
- **An hour ago or more,** and nothing was read since.
- **The pages had become slower:** the last 3 to 15 pages before it took 1.5 times the reader's median pace in this book or more, on average, and 4 standard errors above it. One page counts for at most 3 times. At least 3 pages of the same sitting come before them, and 20 pages of the book are among the last 150 views.
- **The way back** leads to the last page before the slow ones, by its `start_xp`; in a PDF by its number, if the page count is the same.
- **Shown** at the next opening in place of the opening line, or at a wake with the book open, where no other line comes. Once for each sleep: `kept.dozed`. For 10 seconds. A tap on the band goes back, and the book doesn't get it; KOReader's own "go back" then returns. Any other touch closes it and is the book's. It is switched off together with the opening line.
- It isn't counted, and is in neither the tally nor the profile.
- **Measured** on the made-up readers, `tools/doze_people.lua`. Those for tuning: 10 false alarms in 8,451 ordinary sittings, of which 804 ended by the timer; 69 of 75 dozes found. The others, looked at once: 2 in 3,682, of which 312; 9 of 24, where 13 were by a reader without a sleep timer. Half of the ways back lead to the very page. How real people drift off may differ from how they were made up.

## Where the scene began

`readingprofile_scene.lua`: `scene.new(ui, language)`, `s:slice() -> more`, `s:result() -> { kind, page, pages } | nil`.

- **When:** at the opening of a book whose `last_day` is `SCENE_AWAY_DAYS` or more ago, in place of the opening line, once per book and day (`kept.scene`), and only on the page where the book was opened. Drifted off goes first. Switched off together with the opening line.
- **Where:** the last place before the page in view, at most 10 pages back and in the same chapter, at which a break is printed ("This scene began"), or in an English book the net is sure ("A scene began", because it may miss a later one), or else the beginning of the chapter ("This chapter began"). Nothing if another scene begins on the page in view, in a PDF, in scroll mode, in a book with hidden parts, or while KOReader lays the book out in parts.
- **Shown** for 10 seconds, on a device without touch for 4. A tap on the band goes there; KOReader's own "go back" returns. Only text the reader has passed, and the page in view, is read; none of it is kept.
- **Measured** for the net, in books of authors it had never seen: 1 of 30 places was poor for starting again, of 20 random places 15, by one blind judge, a language model. It speaks up at about one place in nine.

## Reading form

```lua
form.of(snap, C) -> nil | { score, band, part|nil, this = { read_s, days, sitting_s },
                            usual = { read_s, days, sitting_s }, n, young = bool }
```

- This week: the 7 days ending yesterday. T = reading time, D = reading days, S = median length of counting sittings (0 without one).
- Baseline: the 7-day windows ending 7, 8 … 63 days before yesterday, weight `0.5 ^ (k / 28)`. A window is left out if it has a day that isn't recorded, or no reading time.
- Part = `100 × (weight below + half the weight equal) / all weight`. `raw = 0.4 T + 0.3 D + 0.3 S`. `score = 50 + (raw - 50) × n / (n + 14)`, rounded, with `n` = days among the last 63 that lie in a baseline window, at most 56.
- **nil** unless there are `FORM_MIN_DAYS` recorded days before today, `FORM_MIN_READING_DAYS` reading days among them, and one baseline window.
- `band`: `quiet` if T is 0. Else `much` from 80, `full` from 60, `normal` 40 to 59, `light` 20 to 39, `quiet` below 20.
- `usual`: weighted medians of the baseline, each the lowest value at which half the weight is reached.
- `part`: with `much` and `full` the highest of the three, with `light` and `quiet` the lowest, with `normal` the one furthest from 50. Ties go to T, then D, then S. A part is passed over if its two figures would be written alike, or, outside `normal`, if this week's isn't on the side the band says. Written alike: `phrases.rough` for T, whole days for D, whole minutes for S. S is passed over, too, if either figure is under 2 minutes. None left: nil.
- `young`: `n < FORM_YOUNG_DAYS`. `n` is given as it is: the days of history behind the normal.

Every number is of complete days. Today is drawn, but isn't in it.

## Reader type

```lua
types.of(snap, kept, C) -> nil | { adjective|nil, noun, scores, proof, is_new = bool }, kept
```

Looks at the last 90 days. **nil** before `TYPE_MIN_DAYS` recorded days and `TYPE_MIN_READING_DAYS` reading days in those 90. `kept` = `{ adjective, noun, since_day, past = { ... } }`; other fields in it are copied unchanged. `past` keeps the last 20. A `since_day` after today (the clock was ahead) becomes yesterday, so that the hold ends and nothing seems new. The result describes the **kept** type, with today's figures. `is_new` = `kept.since_day == today`. The type is worked out when the page is opened, so its first day is the day it is first seen.

`ramp(x, a, b)` is 0 at a, 1 at b, straight between. The limits below are those of `types.RAMPS`, tuned on the made-up people *(tune)*.

| Adjective | Score | Also needs |
|---|---|---|
| Steady | `ramp(reading days / recorded days, 0.4, 0.85)` | |
| Patient | `ramp(median sitting in minutes, 25, 60)` | |
| Nimble | `ramp(counting sittings per reading day, 1.2, 2)` | median sitting of 20 minutes or less |
| Hungry | `ramp(median days from first to finished, 12, 3)`, both days counted | 2 books finished that the plugin saw from below 10% |
| Loyal | `ramp(share of sittings in the same book as the one before, 0.8, 0.95)` | 2 finished books |
| Curious | `ramp(mean books read per week with reading, 1.3, 2.5)`, weeks being blocks of 7 days back from yesterday | |

- The highest wins if it is at least `TYPE_MIN` and leads the next by `TYPE_LEAD`. Without a clear lead the kept one stays. The first time, among those within the lead of the highest, the order of the table decides. If none reaches `TYPE_MIN` there is no adjective: "The Night Owl".
- **Noun:** `weekend` if 60% of reading time is on Saturday and Sunday, or on Friday and Saturday (the larger pair; no country is known). Else `bird` (morning), `tea` (midday), `evening` or `owl` (night) if that band has half the time; of two halves the earlier. Else `reader`.
- A new type is taken only if `today - since_day >= TYPE_HOLD_DAYS`. The old one goes to `past`.
- **Before that, a kept part goes as soon as it scores under `TYPE_MIN`,** and only that part is chosen anew. The score of a noun is the share of its band, or of its two days; `reader` has none and stays. The result is a new type: `since_day` is today.
- Adjectives are written `steady`, `patient`, `nimble`, `hungry`, `loyal`, `curious`; nouns `weekend`, `bird`, `tea`, `evening`, `owl`, `reader`.

**The proof** is the figure the rule used:

```lua
proof = { days = n,                               -- days looked at: 90, or since day 1
  noun = { percent, band = "m"|"d"|"e"|"n" } | { percent, pair = "sat_sun"|"fri_sat" },
  adjective = nil | { ...values below... },       -- nil too if its figure can't be worked out today
  shares = { m, d, e, n },                        -- of reading time, 0 to 1
  weekdays = { [1] = share, ... [7] } }           -- 1 is Monday
```

The noun's percent is the share of its band; with `reader`, of the largest band. Percent are rounded to whole ones. The adjective's values: steady `{ days, recorded }`, patient `{ minutes }`, nimble `{ times, minutes }`, hungry `{ days }`, loyal `{ percent }`, curious `{ books }`. `times` and `books` are rounded to whole numbers.

The picture has one mark per band, as long as its share. For `weekend` it has one per day of the week, because there the days are the rule.

## Time left and finish day

```lua
finish.settled(snap, speed, C) -> boolean              -- speed = { lang|nil, wpm, low, high, learning, units|nil }; without lang, units are the book's own words
finish.left(live, snap, predict) -> nil | { left_s, chapters_done, chapters_left, units_left }
finish.day(snap, book_id, units_left, C) -> nil, why | { around_day, by_day, first_guess = bool }
finish.weeks(left, form) -> nil | weeks                -- 1, 1.5, 2, 2.5, 3, 4 ... 12
finish.opening(live, snap, left, day, now) -> nil | { key, values }
```

- `live` comes from the open document (P9): `{ book_id, page, page_count, chapter_pages = { n, ... }, chapter_no, pages_left, screens_left, is_scrolling, chapter_share, part_pages|nil, part_no|nil, ahead|nil }`.
  - `chapter_pages`: pages of each chapter, chapters as `ReaderToc:getTocTicksFlattened(true)` gives them, in pages of the current layout. Pages before the first chapter belong to none. Fewer than 2 chapters: `{}`. `chapter_no` is 0 before the first.
  - `pages_left` = `document:getTotalPagesLeft(page) + 1`, the page in view included, without hidden sections and, before the end of the story, without what follows it (`backmatter.page(ui.toc.toc)`). `screens_left` = that divided by the pages on screen, rounded up. In scroll mode both count from the top of the screen, with parts of pages.
  - `chapter_share`: part of the present chapter that lies before this page, 0 to 1. `part_pages`, `part_no`: the same for the entries of depth 1 only.
- `live.ahead = { units, screens }`: what the chapter line has counted from this page to the end of the story, behind it to the last page: `predictor:ahead(page, stop)`. They count as they are, and in the average: `per_page = (layout_pages × units_per_page + ahead.units) / (layout_pages + ahead.screens)`, `units_left = ahead.units + (screens_left - ahead.screens) × per_page`. Without them `units_left = screens_left × units_per_page`. `left_s = predict(units_left, screens_left)`; the caller makes `predict(units, turns)` from `m:predict(book_id, units, turns).mid_s`. nil without settled speed, with `layout_pages` under 20, or if `left_s` isn't above 0. `chapters_done` = `max(0, chapter_no - 1)`, `chapters_left` the rest, the present one included; both nil without chapters.
- **Finish day** (`readingprofile_habits`, called by `finish.day`): 200 futures, drawn from the last 56 recorded days before today. Days off count; days without recording don't. A day counts half after 21 days, and four times if it has the weekday that is drawn for.
  - Today: what is left of a sitting in this book, and the book's share of what a reading day usually has beyond that and beyond what was read today. A sitting is as long as one of the last 14. While one is under way (`open` on the last of `snap.sittings`), it isn't one of the 14, and what is left is the part of the drawn one beyond the units already read; is the drawn one shorter than that, one of the longer ones is drawn, and if there is none, nothing is left. Each later day: the units of a drawn day times the share. A future ends when `units_left` is reached; each has its own level, a factor spread by 0.2 (logarithm), for busy and quiet weeks.
  - `around_day` is the median, `by_day` the 80% point, `by_sunday` the share that is done by the end of this week's Sunday. `weekend` is set from Wednesday to Saturday, if `around_day` is on the coming Saturday or Sunday and isn't a first guess: `"likely"` from a share of 0.7, else `"could"`. The random numbers come from a fixed generator seeded with `book_id` and `today`.
- **There is one date for a book: `around_day`, always worded "around",** on the page and on opening. `by_day` is never shown. It exists for the accuracy check of P5, and is nil beyond 60 days.
- Share: this book's part of the units read since its `first_day`, at most 28 days back; a day counts half after 7 days. Half a usual reading day is added, split evenly between the book and the other unfinished books with a sitting in the last 7 days. A book without a page in that time gets an even part. The sitting under way doesn't count.
- If the module is missing or raises, `finish.day` uses the plain rule in `readingprofile_finish`: the last 28 recorded days, all alike, today drawn like any other; the share is 1 without other books, else the part of the last 14 days, or an even part for a book with under 3 reading days or untouched in that time.
- Needs 7 recorded days with 3 reading days: `first_guess = true`. From 14 with 5: false. `why`: `early` before that, `far` if `around_day` is more than `FINISH_SHOW_DAYS` after today. Then there is no date anywhere, only the time left.
- **In weeks,** for `far`: `left_s` over `usual.read_s` of the form. nil without a form, with `n` under 28, under 0.75 or over 12. Under 1.5 it is 1; under 3 it is rounded to halves, else to whole weeks. The caller puts it into `parts.weeks`.
- **Opening line**, first that fits: no `left` → nil. Last read in this book 7 or more days ago → `back`. `left_s` at most the median sitting of 28 days → `tonight` from 6 pm to 4 am, else `today`. A day → `around`, the first guess too. Else `left`.

## A book that is new here

```lua
fit.start(items, page_count) -> page                   -- where the story begins; items as KOReader's list of chapters
fit.is_new(snap, book_id, at) -> boolean               -- at: where it is open, 0 to 1
fit.size(sample) -> nil | { units, screens }
fit.time(snap, seconds, C) -> nil | { days, is_evening }
fit.compare(snap, text, lang, book_id, C) -> { longer|nil, rarer|nil }   -- each { this, others, books, factor }
fit.of(snap, sample, predict, lang, book_id, C) -> nil | { days, is_evening, longer, rarer }
fit.told(more) -> nil | "longer" | "rarer"
```

- **New:** without a page read in the history, and open in the first 2 % of the book. Or first read today, first seen in the first 2 %, and not finished.
- **Sample** (`readingprofile_sampler`): the middle page of each of `FIT_PAGES` equal parts of the story, from `fit.start` to `backmatter.page`, without hidden sections and without the last page of the book. A page a slice, 0.1 s apart, once the chapter in view is counted and the language is sure; 1 s after a page turn. Its counts are kept apart from the predictor's, whose average is one of the present chapter. Nothing in a PDF, in scroll mode, while KOReader lays the book out in parts, or once the middle one of the pages counted took longer than `COUNT_BUDGET_MS`. The line waits for it as long as no more than 15 pages were turned. Made only for a new book and a reader with enough reading days, and not if the line for opening a book is switched off.
- `fit.start`: the first chapter of at least 1 % of the book and 3 pages, if it begins in the first tenth; else page 1.
- **Size:** mean units of the sample × pages of the story. On the 13 long books of `tests/long`, in two sizes of letters: off by 2.5 % and 1.4 % (median), 18.5 % at most, in a book of songs. The mark was 10 %.
- **Speed:** that of the book read before it in its language, which has to be settled; the new one says nothing about itself yet. `recorder.profile().new_book()` gives `{ lang, predict }`.
- **Evenings:** seconds over the mean `read_s` of the reading days in the last `FIT_DAYS`, at least `FIT_READING_DAYS`; from 20 on to fives, above `FIT_MOST_DAYS` nothing. Evenings if `FIT_EVENING_SHARE` of the time is after 6 pm, else days. Other open books take no share: for 376 books of made-up readers (the ones for tuning) the number was right in the median compared with the days on which the book was read, 1.8 times too high with an even share. Single books are far less sure: 41 % within a quarter, 86 % within a factor of two. Hence "about".
- **Compared** with the last `FIT_MOST_BOOKS`, at least `FIT_BOOKS`, begun no later than it, in the same language, with `FIT_BOOK_UNITS` read in each. Words in a sentence are `units / (sentences - pages)`, as each page cuts one sentence in two; uncommon words are a share of the words. Said if above the middle one by `FIT_LONGER` or `FIT_RARER`, above each by `FIT_OVER_EACH`, and different in whole numbers.

## A book that isn't open

`readingprofile_peek.lua` says how long a book is, `readingprofile_other.lua` how long it takes this reader, `readingprofile_files.lua` puts it into the menu a long press on a book opens (KOReader's `addFileDialogButtons`; file browser, history, collections, search).

- **Its length:** only EPUB. The sizes of its (x)html files are known without unpacking them. One of middle size among the larger ones is unpacked, the units in at most 60,000 bytes from its middle are counted, and the whole is taken to be like it. On 30 books: off by 5 % in the median, 10 % at most. Kept in memory only.
- **What is left:** the length times what isn't read, by the furthest place we or KOReader (`percent_finished`) know. From 97 % on, or marked as finished: no time.
- **The time:** the pace in that book if it is settled, else in the last book in its language, by the same rule as the finish day. Neither: a first guess by the same books, which the message after a tap says (`file.guess`), without evenings or a finish day; and while the pace is still being learned no time.
- **The button:** `file.done`, `file.left`, `file.new`, or `file.known` for a book with a history and no time; none if there is nothing to say, for a folder, or while recording is off or `files` is unticked. While the history isn't loaded, or an EPUB only waits for the pace, it is `file.ask`: the menu never waits, and a tap says what is missing. SimpleUI's menu hands over its own way to close. A tap opens the book's details, or for a new one a message with `file.evenings` or `file.days`.
- **On SimpleUI's home screen** (`readingprofile_simpleui.lua`) four modules, all off until they are added. **Continue:** the book opened last, with the time to the end of its chapter as the line had it when the book was closed (`last_chapter` in the settings; not if the line was off or still learning), whether that fits before the usual end of the evening (the rule of "Tonight"), and the rest of the book; a first guess says that it is one. A tap opens the book. **Your week:** today and the six days before, a row each; its bar goes from light to dark by the time of the day (the bands of the tally), a full one is the longest of these days, at least 30 minutes. A legend names the greys that are there. On a dark tile they are turned round. **Your shelf:** the same days as books on a shelf (`readingprofile_shelf.lua`). A book stands once on each day it was read for a minute or more. It is dark up to where the reader was at the end of that day: behind the last page read, or where it was only opened; read on another device, where it was last known. Its height belongs to the book. Its thickness is the time, on the same scale every day, up to 100 minutes; a day too full for its column is squeezed, and what still has no room lies in a pile with its number. A mark stands above a book on the day it was finished. The headline: the book finished last in these days; else, with one book, from where to where it was read; else how many books. **Can you guess?:** one question a day about the own reading, with two or three answers (`readingprofile_quiz.lua`). Only days that are over count, so nothing read today changes it. It is asked only if the right answer is clearly ahead of the next one, and again after two weeks at the earliest; without a question it takes no place. After a tap the answers become bars in the same places, the right one black, and the chosen one keeps its frame. The day, the question, the guess and when each was asked are in `quiz` in the settings; no score is kept. A forecast of the next evening was tried and left out: on 355 made-up readers it missed by 93 % of a mean day, and the median of the last 28 days by 95 %. The module "today" of 0.8.1 and before is only made for who has it, and shows the week where that isn't shown already.

## Tonight

```lua
tonight.of(snap, now, left_s, C) -> nil | { at, fits }  -- at: minutes after midnight
```

- The end of an evening is the `end_ts` of the last sitting of a day, if that is after 6 pm; days begin at 4 am. Today doesn't count.
- nil before 6 pm, under `TONIGHT_EVENINGS`, with more than `TONIGHT_SPREAD_MIN` between the first and the last quarter of the ends, more than `TONIGHT_AHEAD_MIN` before the median, and from the median on.
- `fits`: now + `TONIGHT_LONGER` × `left_s` is no later than the median, and `TONIGHT_SHARE` of the evenings that lasted until now also lasted until then, of at least `TONIGHT_LASTING`.
- **Measured** at each chapter start and each start of a sitting in the evening, with a chapter under way. On 26 made-up readers looked at once: finished that evening in 87 % (437 times), where "less left than a usual sitting" is right in 85 % of the same evenings (610 times) and in 81 % of all. A thin lead: on those evenings any chapter was finished in 78 %. The mark was 75 %, and better than that rule. On the readers for tuning 84 % against 80 %, and still 83 % if the time left is taken a quarter too short.
- **Left out:** whether the next chapter fits, too. 67 % and 71 %, under the mark.

## Screens as data

```lua
story.screens(snap, parts, live, memory, C) -> { { id, pic|nil, cap|nil, label|nil, big, says = { s1, s2|nil }, rows|nil, size }, ... }, memory
-- parts = { form, type, tells, left, day, day_why, weeks|nil, recording = bool }
-- label, cap, big, says[i], rows[i][1], rows[i][2]: { key, values, variant }
-- size: "num", "big" or "mid"
```

`readingprofile_screen.lua` (P7) gets texts only and knows nothing of phrases. Its header is the authority for the form; P9 turns the one into the other:

```lua
screen.story({ big, size, label, says = { s1, s2 }, rows = { { left, right }, ... }, caption, pic,
               folio = { n, of }, no_close }, w, h)
screen.list({ title, rows = { { label, value =, sub =, go = true } | "gap", ... }, month, foot, page, folio }, w, h)
screen.band({ big, say, bottom }, w, h)           -- the opening line; screen.box is the same
```

| `pic.kind` | Fields | Draws |
|---|---|---|
| `rows` | `rows = { { label =, n, ... , gap = true|nil }, ... }`, `full` = the n of a full line | A label and marks per line. `gap`: a line of extra space before it |
| `book` | `marks = { n, ... }`, `done` = how many are black, `part` = black share of the next one | A paragraph of marks |
| `line` | `from`, `to`: clock times as text | One mark across the line, a time under each end |
| `beat` | `parts = { times|false, ... }` | A bar for each part, up from a thin line if above 1, else down |

In `story.screens` the label of a row is `{ key, values }`, or `{ weekday = day }` for a short weekday, and `from`, `to` are minutes after midnight. All else is the same.

## The story

| # | id | Shown when |
|---|---|---|
| 1 | `week` | Always, see below |
| 2 | `book` | There is `left`, so never in the file browser |
| 3 | `tell`, `tell2` | A telling holds, from day 2. The second only if it is fresh and the page has room |
| 4 | `type` | There is a type, and it is new or its turn |
| 5 | `best` | From day 8, with 3 counting sittings in 90 days, if new or its turn |
| 6 | `close` | From day 2 and `PROFILE_MIN_PROMISES` promises, if new or its turn |
| 7 | `more` | Before 14 recorded and 5 reading days, or before 28 and 10 (`totals`): until form and type exist. Not while recording is off |
| 8 | `last` | Always |

- **The week screen** is the first of these that fits: no counting sitting ever → `day0`. Day 1 → `first`. Days 2 to 7 → `sofar`. Days 8 to 14 → `firstweek`, but on days 9, 11 and 13 `seven`, if the last seven days have a reading day. A form with another band than `quiet` → `form`. No reading day in the last seven → `quiet`. Band `quiet`, and all seven days recorded → `quiet`. Else → `seven`: there is reading, but not enough to compare, or some of the seven days weren't recorded and nobody knows how quiet the week was. So a reader with little history never gets a stale or an empty page.
- **On its day, first:** a book finished today → `done`, before everything, in place of the screen `book`. If several were finished today, the last one. After it `beat`, the heartbeat of that book, if there is a picture; then `best` and `close` wait for another day. Then a type with `is_new`, before the week. All others keep their order.
- **At most 7 screens.** Without `tell2` the table gives no more than 7; `tell2` comes only if there are fewer.
- **In turn.** `best`, `type` and `close` stay the same for weeks. One whose headline differs from that on the last day the page was open is shown. Of the others only one is, the one that waited longest. If it is the only one of the three that there is, it comes every third day. "Headline" is the length of `best` in minutes, the name of the type, the minutes of `close`. One that couldn't be shown in between isn't new when it comes back.
- **No two screens of one visit give the same figure.** `best` is left out if its length equals the headline of the week screen in whole minutes. `best.s1` doesn't name a usual sitting if another screen does: they look at other days and would differ. For the same reason `form.S` becomes `form.none` beside a type that names one. A telling is passed over if its `figure` is on another screen, see [Tellings](#tellings).
- The folio counts the screens that are shown: "2 of 5".
- Every value comes from `snap`, `parts` or `live`. In saved pictures every title is written "this book"; there is no setting for it in version one.
- "On N days" in a sentence counts reading days. Weekday and date of a sitting are those of the calendar day it began.

**Pictures**

- `week` screens: `rows`. `first`: today. `sofar`: day 1 to today. `firstweek`: the first seven days, without today. `form`, `quiet`, `seven`, `day0`: the last seven complete days and, after a gap, today as an eighth line. The label is the short weekday, or "Today". One mark per counting sitting, in order of start. **One scale per reader:** `full` = the longest day in the last `SCALE_DAYS` days, today included, as the sum of its marks, and at least `SCALE_MIN_S`.
- `book`, `done`: `book`. Up to 80 chapters: one mark each. More: the parts of depth 1 if there are 8 to 80. Else k chapters to a mark, k the first of 2, 5, 10, 20, 50, 100 … that gives at most 80 marks. Without chapters: 20 equal marks. The caption says which. On `done` all marks are black, and without `live` for that book there is no picture.
- `beat`: `beat`. Also from the details of any finished book that has one, where it can be saved, too.
- `type`: `rows`, one per band, or one per day of the week for `weekend`; `full` = 1.
- `best`: `line`. `tell`, `close`, `more`, `last`: no picture; the space stays empty.

**Memory** is what makes the same day give the same page. It lives in `kept`, beside the type, as `model_state` key `profile_type`:

```lua
kept.told  = { day, id, seen = { [id] = day } }      -- tellings
kept.said  = { [key] = { day, variant } }            -- wordings
kept.still = { day, now = { best, type, close }, before = { the same }, shown = { [screen] = day } }
                                                     -- headlines on this day, on the one before, last shown
kept.opened = { day }                                -- the day of the last opening line that told a time
kept.scene = "12:20800"                              -- the book and the day of the last line about a scene
kept.dozed = start_ts                                -- of the page view about which "drifted off" was said last
```

The caller saves it with `recorder.keep(kept)` once the page has been drawn. If that fails nothing is lost but the variety. It holds no title, only keys, book ids, day numbers and, in `still`, two numbers of minutes. Deleting a book removes the ids whose part after the colon is its number, its entry in `opened`, `dozed`, `scene`, and `still`, because the longest sitting may have been in that book; deleting everything removes all of `kept`.

## Tellings

```lua
tells.of(snap, extra, C) -> { { id, key, values, tier, figure }, ... }      -- those that hold, in the order of the table
-- extra = { book_id|nil, speeds = { speed, ... }, adjective|nil, noun|nil }
tells.pick(list, told, today, used, C) -> tell|nil, told                     -- used = { [figure] = true }
tells.second(list, told, today, used, C) -> tell|nil, told                   -- one more for the day, after pick
```

`key` is the name in the table; the screen has the phrases `tell.<key>.big` and `tell.<key>.s1`. `id` is `key`, or `key:book_id` for tellings about one book. `figure` is a tag for what is shown, so that no other screen says it again. "The book" is `extra.book_id`, or else the book last read. Days without an offset of their own are complete days before today; `today` counts where the table says so.

| Key | Tier | Holds when | `figure` | First day |
|---|---|---|---|---|
| `half` | 1 | `half_day` of the book is today or one of the 2 days before, and it isn't finished | `place` | 2 |
| `tenth` | 1 | The same with `tenth_day` | `place` | 2 |
| `firstbook` | 1 | `totals.finished` is 1, and that was 1 to 7 days ago | `finished` | 2 |
| `back` | 1 | A reading day in the last 3 days, today included, and the reading day before it at least 8 days earlier, every day between recorded. `days` = the difference | `gap` | 9 |
| `month` | 1 | The same day of last month exists and has a counting sitting. `read_s`: its counting sittings. `books`, `title`: of those | `month` | 29 |
| `year` | 1 | The same date a year ago is a reading day | `year` | 366 |
| `hours` | 1 | All reading time passed 10, 25, 50, 100, 250, 500, 1,000 or 2,500 hours on one of the last 3 days | `hours` | 2 |
| `pages` | 1 | The same with pages read: 1,000, 2,500, 5,000, 10,000, 25,000, 50,000, 100,000 | `pages` | 2 |
| `nth` | 1 | The 10th, 25th, 50th, 100th, 250th, 500th or 1,000th counting sitting was on one of the last 3 days | `nth` | 2 |
| `share` | 2 | On one of the last 7 days the sittings of one book gained at least 0.10 of it: the largest. `percent` = the gain. Not beside `best` if that is of the same day | `share` | 2 |
| `two` | 2 | 2 or more unfinished books with a counting sitting in the last 7 days, today included. The latest first. `at_once`: they were read in turn, that is, at some moment all of them had been begun and each was read then or later | `books` | 2 |
| `slept` | 2 | 7 recorded days, 3 or more pages the screen slept on in the last 7 | `slept` | 8 |
| `longday` | 2 | 14 recorded days; the longest day of the last 90 is one of the last 3, and today isn't longer yet. `so_far`: `day_no <= 90` | `longday` | 15 |
| `finished` | 2 | 2 or more finished books, the last one 1 to 14 days ago. `day` = day 1 | `finished` | 2 |
| `classic` | 2 | All words were read in English, and passed the length of a book in `phrases.known` on one of the last 3 days | `words` | 2 |
| `quickest` | 2 | 3 or more finished books, all read here from `first_seen_progress < 0.02`, none finished today: the one with least reading time, finished in the last 60 days | `quickest` | 2 |
| `longest` | 2 | The same books, all in languages written with words: the one with most units | `longest` | 2 |
| `slowstart` | 2 | The book: read in the last 7 days, not finished, and `labels.slow_start` gives something, see below | `slowstart` | 15 |
| `stop` | 3 | 20 sittings with `at_chapter_end` known in 90 days; at least half of the last 20 ended there; and that share is 3 times `end_pages / text_pages` of the 90 days | `stop` | 8 |
| `again` | 3 | 20,000 units in 90 days; share of pages read again from 3% | `again` | 8 |
| `weekday` | 3 | 28 recorded days; one day of the week has at least 0.2 of the reading time of the last whole weeks (at most 12), and 1.25 times the next one. Not if the noun is `weekend` | `weekday` | 29 |
| `weekend` | 3 | 28 recorded days; mean reading time of a Saturday or Sunday is 1.5 times that of other days, or the other way round, the smaller one at least 150 s. Not if the noun is `weekend` | `weekend` | 29 |
| `begin` | 3 | 10 counting sittings; of the last 20 at most, half or more began in the 2 hours that hold the most (whole hours, the earliest of equals). The last one is at most 7 days old | `begin` | 5 |
| `long` | 3 | 30 counting sittings in 90 days; 7 or more of the 10 longest began in the 2 hours that hold the most | `begin` | 15 |
| `lookups` | 3 | The book, and all others in its language together, have 20,000 units each; at least 1 lookup for every 10,000 on both sides; ratio from 1.5 or up to 0.67, and the rounded figures differ | `lookups` | 5 |
| `pace` | 3 | Two languages with settled speed, both written with words, the faster 1.15 times the slower. The two with the most units | `pace` | 3 |
| `words` | 3 | 20,000 units in languages written with words, rounded down to two digits | `words` | 2 |
| `chapters` | 3 | `end_pages` of the last 7 days is 3 or more | `chapters` | 8 |
| `companion` | 3 | The book: first seen at `progress < 0.02`, not finished, read in the last 7 days, 21 days or more since its `first_day`. With `gap` if `labels.book` calls it a long companion, see below | `companion` | 22 |
| `marks` | 3 | The book has 5 or more highlights | `marks` | 2 |
| `usual` | 3 | 10 reading days in the last 28 days: the lower median of their reading time | `usual` | 11 |
| `asmany` | 3 | All words were read in English, and have passed a book in `phrases.known`: the longest one. `times` = how many times it, rounded down | `words` | 2 |
| `late` | 3 | 10 counting sittings in the last 28 days; the latest end of one, on a day that starts at 4, is 22:00 or later. Not if one began between 4 and 5: up late or up early? Not if one of today already ended later | `late` | 8 |
| `early` | 3 | 10 counting sittings in the last 28 days; the earliest start of one is from 5:00 to before 9:00. Not if one, today's too, began between midnight and 4, or one of today began earlier | `early` | 8 |
| `days30` | 3 | The last 30 days are recorded, 10 or more of them reading days. Not if the adjective is `steady`. `before` = those of the 30 days before, if they are recorded too | `days` | 31 |
| `sitpages` | 3 | 10 counting sittings in the last 28 days: the lower median of their pages, from 3 | `sitpages` | 8 |
| `bookhours` | 3 | 2 books or more in `totals.books`. The book: 3 hours or more, not finished, read in the last 7 days | `bookhours` | 5 |
| `weekago` | 3 | The day 7 days ago is a reading day | `weekago` | 8 |
| `rate` | 3 | The book: 2 hours and 50 pages or more, read in the last 7 days | `rate` | 3 |
| `firstpages` | 3 | `first_pages`: 20 sittings, 4% or more, more than chance (below). Only if the first ones take longer | `firstpages` | 15 |
| `uncommon` | 3 | `uncommon`: 20 sittings, 3% or more, more than chance. Only if they take longer | `uncommon` | 15 |
| `firstdays` | 3 | 8 books begun in their first 2%, each with 5 days of 2 minutes or more besides the last. Units on the first two against the others, as logs, each at most 1.5: 25% more, and more than chance. Fewer isn't told | `firstdays` | 29 |
| `letters` | 3 | The book: 50 pages, 80% in one size, 10% larger than that of every other book in its language; 3 others like that or more, one of them begun later, while this one was read: else it may be a change for good | `letters` | 8 |
| `nightletters` | 3 | 8 days on which one book was read both before the evening and in it; the mean size half a point larger in the evening on 60% of them, smaller on a tenth at most | `letters` | 8 |
| `battery` | 3 | `snap.battery` is there | `battery` | 15 |

**Values.** Days are day numbers as in `snap`; `title` is the book's, from `tells.title(snap, id, open_id)`: without a title nil for the open book, false for another.

| Key | Values |
|---|---|
| `half`, `tenth` | `title`, `day` = `half_day`, `tenth_day` |
| `firstbook` | `title`, `day` = `finished_day` |
| `back` | `days`, `day` = the reading day before the gap |
| `month` | `read_s`, `books`, `title` only if `books` is 1 |
| `year`, `usual` | `read_s` |
| `share` | `percent`, `title`, `day` |
| `two` | `n` = books, `at_once`, `title`, `title2` = the two read last |
| `slept`, `chapters` | `n` |
| `longday` | `read_s`, `day`, `so_far` |
| `finished` | `n`, `title` = the last one, `day` = `snap.first_day` |
| `stop` | `k` of `n` = 20 |
| `again` | `k` = pages read again, `n` = pages read, both in 90 days, `one_in` = `floor(n / k + 0.5)` |
| `weekday` | `day` = any day with that weekday, `percent`, `weeks` looked at |
| `weekend` | `is_weekend` = those two have more, `more_s`, `less_s` = the larger and the smaller mean |
| `begin` | `k` of `n` sittings, `from`, `to` = local hours, 0 to 23 |
| `long` | `k` of the 10, `from`, `to` |
| `lookups` | `title`, `here`, `usual` = lookups for every 10,000 words, rounded |
| `pace` | `lang`, `wpm`, `lang2`, `wpm2`, the faster first, whole numbers |
| `words` | `words`, `day` = `snap.first_day` |
| `companion` | `title`, `day` = `first_day`, `days` = `today - first_day`, `gap` = the most days in a row it wasn't read, only for a long companion |
| `slowstart` | `title`, `days` from the first page to the last, both counted, `usual_days` = the median of the others, `is_chapter` = about the first chapter, `is_past_opening` = more than 15,000 units read |
| `marks` | `n`, `title` |
| `hours`, `pages` | `n` = the number passed, `day` = when, `first_day` = `snap.first_day` |
| `nth` | `n`, `day` = its calendar day, `read_s`, `books`, `title` only if `books` is 1 |
| `classic` | `known` = English title, `words` = its length, `day` = when it was passed |
| `asmany` | `known`, `book_words`, `words` = those read, rounded down to two digits, `times` |
| `quickest`, `longest` | `title`, `n` = finished books, and `read_s` or `words` |
| `late`, `early` | `at` = minutes after midnight, `day` = the calendar day of that moment |
| `days30` | `n`, `before` or nil |
| `sitpages` | `pages` |
| `bookhours` | `read_s`, `title`, `days` = reading days of the book, `week_s` = median of the last whole weeks (4 to 12), nil under half an hour |
| `weekago` | `read_s`, `pages`, `books`, `title` only if `books` is 1 |
| `rate` | `n` = pages for every hour of the book's reading time, `title`, `pages` |
| `firstpages` | `percent`, `n` = sittings, `words` = 1000, nil if anything was read in a language not written with words |
| `uncommon` | `percent`, `n` = sittings |
| `firstdays` | `percent`, to the next 5, `n` = books |
| `letters` | `title`, `size`, `most` = the largest of the others, `n` = others |
| `nightletters` | `k` of `n` days, `from` = `BAND_EVENING_H` |
| `battery` | `read_s` = how long a tenth lasts, `percent` an hour, `used_h` = hours it was worked out from |

- Languages written with words: those in `phrases.languages`. A language that isn't there has no name to show either.
- Nothing here needs a sum besides `snap`; `days[day].books` is used by `classic`. The minimums are *(tune)*.
- **Known books:** twelve, of 27,000 to 185,000 words, counted with `textstats` as pages are, over the English texts of Project Gutenberg without preface and contents, rounded to thousands. A translation has more words or fewer, so they are used only if everything was read in English. The titles are for translators.
- **The longest, latest, earliest.** Today isn't told, but it is looked at: if today beats the one that would be told, there is no such telling.
- **A slow start** (`readingprofile_labels`): this many units took at least twice the median days of the other books, and a day more. The others are books in the same language, begun at their beginning, that got as far; at least 5, dropped ones too, and at most a fifth of them as slow. Not under 2,000 units, nor if the book lay for 14 days, nor with a day in it that wasn't recorded, nor under 24 hours by the clock. Up to 15,000 units it is told of the first chapter, as it was at its end, if that has 2,000 units and was slow. "Usually" is always for as many units, never for other first chapters.
- **A long companion** (`labels.book`): 14 days or more in a row without it, 45 days or more from the first page to the last, a third of the way in, 10,000 units, all days recorded, and 5 others to compare with. The other three labels are written but off: they came up as often by chance.
- **No goals.** A round number is told after it was passed, never before. Nothing counts days without a gap.
- **Left out**, because the snapshot can't prove them cheaply, or because they are weak: pages with many words, pace by font size, the shape of a book, how much of a book the first two days are and whether such books get finished, the busiest hour.
- **More than chance.** The page asks every day, and a usual test would say yes to everyone sooner or later. `compare.proven` uses a limit that holds for all days together (Robbins' normal mixture, 5%).

**Choosing,** `tells.pick`:

1. Take away those whose `figure` is in `used`.
2. If `told.day` is today and its `id` is still there: that one. So a second look shows the same page.
3. Take away the one shown yesterday, even if no other holds: a day without a telling is better than the same one twice.
4. Leave out those whose key was shown in the last 4 days, and outside tier 1 those whose figure was, if any others remain. So "With you for 21 days" doesn't come for two books on two days.
5. **Fresh** ones are those not shown in the last `TELL_REPEAT_DAYS` days (`today - seen[id] >= 14`, or never).
6. If there are fresh ones, keep those of the lowest tier: news before rare things, rare things before what is always true. Among them those never shown, if any. Of the n that remain, in the order of the table, take number `today % n + 1`.
7. If none is fresh, take the one shown longest ago; of equals the first.
8. `told` becomes `{ day = today, id = id, seen = ... }` with `seen[id] = today`. Entries older than 90 days, or later than today, are dropped.

**A second one,** `tells.second`, stands right after the first. It has another key, a figure that isn't on the page yet, is fresh, and passes step 4 without the "if any others remain"; then as in step 6. If there is none, there is no second screen. It is marked in `seen` too; `told.id` stays the first.

Same input, same answer. Two days running never have the same first one.

## The sentences

`readingprofile_phrases.lua` holds every text of the page, the opening line and the settings.

```lua
phrases.text(key, values, env, variant) -> text | nil     -- without variant: the first that fits, those with a condition first
phrases.fits(key, variant, values) -> boolean
phrases.choose(key, values, today, said) -> variant|nil, said
phrases.length(s, env)  phrases.rough(s, env)  phrases.short(s, env)
phrases.date(day, env)  phrases.clock(min, env)  phrases.weekday_short(day, env)
-- env = { find, untranslated, is_24h, today, no_titles, breaks }: on the device readingprofile_l10n.env({ ... }),
--       on a PC nothing, or gettext and ngettext
```

- **A variant fits** if every value it names is there and its condition holds. So story fills in what it knows and leaves the rest nil. A missing title isn't a missing value: nil becomes "this book", which is only right for the open one; `false` becomes "a book without a title".
- **Which wording,** `phrases.choose`: if the key was used today and that variant still fits, the same one. Else leave out the one used last, if others fit. Those with a condition come before the general ones, because they say more. Of the n that remain, number `floor(today / 2) % n + 1`. The answer goes into `said[key] = { today, variant }`; keys with one wording aren't kept. So a wording never comes on two days running while another one fits.
- **Whole sentences.** No sentence is put together from parts. A template has at most one number that needs a plural form, `count`; `ngettext` gets that number, of "3 and a half" the 3. Other languages use the first form for 21, 31 … too, so it keeps the number; where English says "one day" instead, a note for translators says so. What is only true for 1 is a variant of its own. Values that are the same for everyone, such as "After 2 weeks", come from the constants (`fixed`). A second number stands without a noun. Lengths, dates and clock times are values.
- `{name:kind}` in a template says how a value is written, see the head of the module. The caller never formats anything.
- **Translations** are in `l10n/<code>.po`, see [translating.md](translating.md). If one part of a sentence isn't translated, all of it is English.
- **Kinds may be swapped by a translator** within a family, `phrases.kinds_problem`: lengths (`length`, `length_for`, `length_about`, …), days, titles (`title`, `object`, `of`, `with`, `in`, `start`, `other`) and counts (`number`, `days`, `chapters`, `hours`). So a language with cases has the form it needs.
- **About lengths.** `length` is exact to the minute, for what was read. `rough` is for estimates and comparisons and always stands after "about": 5-minute steps under an hour, half hours to 10 hours, then whole hours.
- Days in `date`, `weekday` and `date`-like values are **calendar days**, except for days taken from `snap.days` or `around_day`, whose number is the date already.
- **Titles** stand in quotation marks, by one template for translators. Only a title that is a sentence of its own, "{title:start}.", has none, and no full stop after a `.`, `!`, `?` or `…` of its own. Titles over 60 characters are cut.
- **Weekdays:** `weekday` is "Monday", `on_weekday` "on Monday", `start_weekday` "On Monday": three lists, because other languages change more than the first word. Never "on {day:weekday}".

**Values that aren't in `snap` under the same name**

| Value | |
|---|---|
| `best_day`, `best_s` | The day with most reading time among the days the screen is about. Only if 2 of them are reading days, and it leads by a minute or more |
| `days` | Reading days among the days the screen is about, today only on `first` and `sofar`. `read_s` and `pages` go with it. On `done` and in `ask.delete_book` all three are those of `snap.books[id]`, today included |
| `books`, `title` | How many books had a sitting in those days; the title only if it is one. A sitting with more than one book makes `books` at least 2 |
| `day_no` | Of today |
| `soon` | `around_day <= today + 1` |
| `done`, `todo` | `chapters_done`, `chapters_left` |
| `percent` on `book` | `floor(100 × (page - 1) / page_count)` |
| `sittings` on `book` | `left_s` over the median length of counting sittings of 28 days, rounded |
| `whole` | The book was first seen at `progress < 0.02` |
| `first_day`, `last_day` on `done`, `last_day` on `quiet` | `snap.books[id].first_day`, `.last_day`; on `quiet` of the book last read |
| `tenths` | Percent over 10, rounded |
| `from`, `to` on `noun.*` | First and last hour of the band |
| `per_week`, `no_gap`, `sitting_s` | `days / recorded × 7`, rounded; `recorded` equals `proof.days`; `minutes × 60` |
| `sitting_s`, `usual_sitting_s` on `form` | `this.sitting_s`, `usual.sitting_s` |
| `usual_s` on `best`, `open.s1` | Median length of counting sittings of 90 days, of 28 days. On `best` nil if a usual sitting stands on another screen |
| `so_far` | `day_no <= 90` |
| `has_gap` on `quiet` | One of the seven days wasn't recorded |
| `minutes`, `k`, `n` on `close` | See below |

**The screens and their keys**

| Screen | Label | Big, size | First sentence | Second sentence |
|---|---|---|---|---|
| `day0` | | `day0.big`, big | `day0.s1` | |
| `first` | | `first.big`, big | `first.s1` | `first.s2` |
| `sofar` | | `sofar.big`, big | `sofar.s1` | |
| `firstweek` | | `firstweek.big`, big | `firstweek.s1` | |
| `form` | `label.week` | `form.big`, num | `form.much`, `.full`, `.normal` or `.light`; `.full` for the band `much` if the reading time is under 1.25 times the usual | `form.young` while young, else `form.T`, `.D`, `.S`; without a part, or if none of its wordings fits, `form.none` |
| `quiet` | `label.week` | `quiet.big`, big | `quiet.s1` | `quiet.s2`, unless the book last read is finished, was read today, or `has_gap` |
| `seven` | `label.week` | `seven.big`, big | `seven.s1` | |
| `book` | | `book.big`, mid; without a day `book.left`, mid | `book.s1`; without a day `book.where` | `book.guess` with `first_guess`; `book.wait` if `why` is `early`; `book.weeks` if it is `far` and there are `weeks`; else none |
| `done` | | `done.big`, big | `done.s1` | |
| `type` | | `type.<adjective>_<noun>` or `type.<noun>`, big | `noun.owl`, `noun.band` (bird, tea, evening), `noun.sat_sun`, `noun.fri_sat` or `noun.reader` | `adjective.<adjective>` |
| `best` | | `best.big`, big | `best.s1` | `best.s2`, unless no page was read |
| `tell`, `tell2` | | `tell.<key>.big`, big | `tell.<key>.s1` | |
| `close` | | `close.big`, big | `close.s1` | |
| `more` | | `more.big`, big | rows: `more.week1` and `more.book`, `more.week2` and `more.form`, `more.week4` and `more.type` | |
| `last` | | `last.big`, a list | rows `last.details`, `last.pictures`, `last.copy` | `last.foot` |

- **Captions:** `cap.today` on `form`, `quiet` and `seven`; `cap.sitting` on the other week screens; `cap.band` on `type`; on `book` and `done` what the marks are: `cap.chapter`, `.chapters`, `.part` or `.twentieth`. None elsewhere.
- **More to come.** A row goes when its days are there: 7 recorded and 3 reading days for the book, 14 and 5 for the week, 28 and 10 for the type. If only the reading days are missing, its left side is `more.reading`; of such rows only the first is shown.
- **How close.** `n` = promises kept (at most 30), `minutes` = the smallest whole number from 1 for which `abs(err_s) <= 60 × minutes` holds for at least two thirds of them, `k` = for how many it holds.
- **Opening line:** `open.around`, `.weekend`, `.today`, `.tonight` or `.back` with `open.s1` under it; `open.left` with `open.where`. Wordings are chosen as on the page. `open.early` with `open.early_s` while no speed is settled and no real line has come: at most once a day, kept in `kept.early` as that day. It comes at every opening, unless the book was closed less than five minutes ago. The line waits for 2 s of rest: after a page turn it tries again, up to 5 turns, and also when a window that covered the page goes away.
- **Chapter line:** made at a page turn, drawn with the page. Only on the page a book opens on is it drawn once more by itself: "Learning your reading speed" at once, a time when the chapter is counted. Not under a window (then when it closes), asleep, or after a page turn. Settings: `line` is `bar` or `off`, anything else means the page (also `bottom` and `top` of versions before); `line_align` is `left`, `center` or `right`, else by the direction of the interface.
  - **On the page** (`readingprofile_line.lua`): a view module of KOReader. The letters are .9 em, else .84 or .78 if the margin is low or the text is long, and need 1.12 times their size. Centered in the reader's own bottom margin if it is high enough, else in what is free above the visible bar, else not drawn. A text that is still too long is cut, and then not `visible`. `ask.no_room` is asked once, `ask.no_margin` once in a PDF, for which nothing is counted afterwards; both with `ask.not_now` and `ask.use_bar`.
  - **In the status bar:** spaces are no-break ones, because KOReader's compact bar turns plain spaces into hair spaces. If the bar is off, `ask.bar_is_off` offers once to turn it on, also while learning; KOReader's own setting is given back when the book closes. What a version before left in the bar is taken out once, when the next book opens.
  - **In the top bar:** KOReader's own contract for it (`addAdditionalHeaderContent`), the same words as in the status bar. Only in books its text renderer opens, in page view, with "Alt status bar" on; `ask.no_header` says so when it is chosen and can't be seen. We never switch that bar on or off.
- While recording is off, `cap.today` becomes `cap.sitting`, and `day0.s1` gets `is_off`.

## Recorder, settings and boxes

```lua
recorder.profile() -> { snap, kept, speeds = { { lang, wpm, low, high, learning }, ... },
                        predict = function(units, turns), book_id|nil,
                        new_book = function() -> { lang, predict }|nil, is_recording } | nil, why
recorder.when_ready(callback) -> true | nil   -- calls back once: at once if the saved sums are loaded or there is no history yet, else after the idle load, with or without a book. Several may wait; the same function waits once. Told apart by the book open in KOReader when it asked: closing that book ends those only, recording off ends all. nil if recording is off
recorder.keep(kept) -> ok, err                -- saves model_state "profile_type"
recorder.last_views(count) -> rows, kept | nil, err   -- the newest page views in the file
r:slept_view() -> row | nil                   -- a copy of the open page view, if the device slept on it
r.after_sleep = function(asleep_s)            -- called at every wake with the book open
recorder.forget(book_id|nil) -> ok, err       -- nil: everything
recorder.is_little() -> boolean               -- a saved copy may take the place of what is here. Also with recording off
recorder.file() -> path | nil, err            -- the history's file, made if there is none, with everything in it
recorder.pause(keep) -> true, is_kept | false, "busy"|"full"|"not_kept"   -- lets go of the file until resume. An open book is closed for the history first. keep: name for a full copy, made if any book is in there
recorder.resume(is_other)                     -- is_other: another history has taken its place; an open book begins in it anew
```

- `why` is `busy` while the history is read again (`page.busy`), `error` otherwise. No history isn't an error: `snap` is then empty and the page shows `day0`.
- `speeds`: one per language with a speed. `predict` is for the open book's language, nil without a settled speed or an open book.
- `kept` is a copy. `recorder.keep` doesn't flush by itself: it is saved with the next flush.

**Menu,** in this order: `menu.open` · in a book `menu.left_in_book`, which does what the action `readingprofile_left` does · the line, by what is set (`menu.line_left`, `.line_center`, `.line_right`, `.line_bar`, `.line_header`, `.line_off`, `.line_no_room`), with one list to choose from: `menu.left`, `.center`, `.right`, `.status_bar`, `.header`, `.off`, and `menu.stops`, ticked · `menu.opening`, ticked · `menu.files`, ticked · `menu.history` with `menu.record`, ticked, `.what`, only while a model file of the reader's own is in use `.models_back`, `.copy_all`, `.copy_safe`, `.csv`, only while the history is empty and recording is on `.import`, `.this_book`, `.other_book`, `.everything`. The entry stands in Tools, below KOReader's reading statistics. Actions for gestures and buttons: `readingprofile_open` (`action.open`), and in a book `readingprofile_left` (`action.left`: the opening line when asked for, else `left.early`, `left.not_recorded` or `page.busy`) and `readingprofile_bar` (`action.bar`, answered with `bar.on` or `bar.off`; it comes back where it was); everywhere `readingprofile_book` (`action.book`: the open book's details, else those of the book opened last), `readingprofile_sittings` (`action.sittings`: the last day with any) and `readingprofile_save` (`action.save`: what `menu.copy_all` does).

| Box | Text | Buttons |
|---|---|---|
| Delete everything | `ask.delete_all` | `ask.cancel`, `ask.copy_first`, `ask.delete` |
| Delete a book | `ask.delete_book` | `ask.cancel`, `ask.delete` |
| Switch recording off | `ask.stop_recording` | `ask.cancel`, `ask.stop` |
| After installing, once | `ask.installed` | `menu.what`, `ask.ok` |
| Bring back a copy, nothing here | `import.ask`, under it `.books`, `.days`, `.dates`, and `.unsure` if the copy doesn't say how many rows it has | `import.cancel`, `import.ok` |
| Bring back a copy, a little here | `import.replace`, the same lines under it, then `import.gone` | `import.cancel`, `import.replace_ok` |
| While it works | `import.looking`, `.starting`, `.writing`, `.saving`, drawn anew at each quarter only | `import.cancel` |
| The bar shows something else | `ask.hidden_bar` | `ask.not_now`, `ask.show` |
| No room on the page, once | `ask.no_room`, `ask.no_margin` in a PDF, or `ask.no_page` in an e-book in scroll mode | `ask.not_now`, `ask.use_bar` |

- Nothing is deleted without one of these boxes. `ask.copy_first` saves the complete copy and comes back to the box; if saving fails, nothing is deleted.
- **Bringing back a copy.** `menu.import` stands there while there is little here: fewer than 3 days with reading, and at most 1,000 pages. With a book open, too, and with recording off. The copy takes the place of what is here; nothing is merged. What was here is first saved as a full copy, `reading-history-replaced-….jsonl`, beside the others, and `import.kept` names it at the end. KOReader's own window for choosing a file starts in the folder where copies are saved, and lists `.jsonl` files. The copy is read once to look, then the box asks; only then it is written, into a new file beside the history, which takes its name when it is whole: at any moment there is the old history or the new one. Every way out ends in one sentence: `import.done`, `import.cancelled` or `import.error.*`; only a no to the question is silent. Until then the device doesn't go to sleep by itself, and the recorder leaves the file alone (`recorder.pause`, `recorder.resume`).
- **Spreadsheet.** `menu.csv` writes `reading-days-….csv` and `reading-books-….csv` beside the copies, both or none. With titles.
- What is recorded: a list with the headings `what.kept`, `what.never`, `what.sent` and the lines under them.

## Layout

All sizes in em. 1 em is 1/41.2 of the shorter screen side, at most 1.15 times what it is on a 6.8 inch screen; the rest becomes margin.

| Text | Font | Size | Line spacing |
|---|---|---|---|
| The number | Fraunces | 9 | 1 |
| Every other headline, `big` and `mid` alike | Fraunces | 5.1, then 4.3, then 3.6 | 1.1 |
| Title of a list | Fraunces | 3 | 1.15 |
| Opening line | Fraunces | 2.6 | 1.15 |
| Sentences | Figtree | 1.7 | 1.42 |
| Rows of a list: label Figtree, value Fraunces | | 1.5 | 1 |
| Labels, captions, folio, foot, second line of the opening band | Figtree | 1.4 | 1.3 |

- Clock times stand in Figtree, except in the headlines of `tell.late` and `tell.early`.
- **All text is black.** Nothing is smaller than 1.4 em. Grey is only for marks of what lies ahead. Weight 400, never bold, never faked.
- **Marks** are 0.7 em high with round ends, 0.62 em apart, at least 0.7 em wide. A line of sittings that is too long goes on in a second one, indented to the marks. The paragraph of a book has at most 8 lines; the marks share one scale, set so that they fill about 5, and none is longer than a line. Every picture has its caption under it.
- **Long text.** The headline has at most 3 lines, the sentences at most 4 together, or 6 if the page has the room for them without cutting anything, and the folio is never covered. If it doesn't fit: (1) the headline goes one size down, twice at most; (2) the picture loses height, to half; (3) the second sentence goes; (4) the first is cut with "…". A headline that would still lose its end, or have a word broken, shrinks below 3.6 em, down to 2.7; only then is it cut, which in practice happens to long book titles alone. A single word wider than the screen may go down to the size of the sentences.
- Lines of a headline are balanced: as few as possible, then the longest as short as possible. Never hyphenated. A number stays with its unit.
- Landscape: picture left, text right, same rules. Right to left: everything mirrored.
- **Fonts are decided per page, not per letter.** If Fraunces lacks one character of the page's headlines, the whole page uses KOReader's own serif and sans. In small text a foreign title falls back letter by letter; if more than half of the small text's letters are missing, the page changes too.

## Reading on other devices

`readingprofile_elsewhere.lua` is the arithmetic, `readingprofile_recorder.lua` reads KOReader's `statistics.sqlite3`: opened read-only, in slices, only when the profile is asked for.

- **Ours or not:** a line of KOReader's is ours if the same book (by fingerprint) was on screen here at that time, 2 s either way, with the device awake. After a sleep KOReader counts from the moment the device wakes, we from the unlocking: so a line with the page number and the number of pages of the view that was open is ours, too. Ours is counted already. Everything else was read elsewhere.
- **Left out:** what is older than the first page here, what falls into a time when recording was switched off here, and what is older than the deletion of that book.
- **New lines only,** by rowid. If the number of the lines read before, or the sum of their times, isn't the same any more, a sync has deleted some, and all is read again. A longer time for a line that was read before isn't noticed.
- **Saved** in `model_state` under `elsewhere`, never exported. Visits: one stretch with one book, joined below `SITTING_GAP_S`.
- **Two snapshots:** `data.snap` has both, `data.own` this device alone. Time left, finish day, speed, habits, new books and the lists for deleting use `own`. Reading elsewhere has no words, so `units` never grow. Books that were never opened here have ids below 0 and `only_elsewhere`; sittings have `elsewhere`.
- **If KOReader's file** is missing, busy or unreadable, the profile is as without it.

## Left out of version one

A "Larger text" setting. A comparison with KOReader's own estimate. "Flying through this one". Book labels other than Long companion. Titles in saved pictures. Setting where a book really ends. The opening line isn't logged: `prediction.kind` has no value for it.

## All sentences

Made by `luajit tools/phrase_table.lua` from the module; the tests compare the two. "Day" is the first day on which it can appear. A variant without a condition fits whenever its values are there.

<!-- phrases -->
| Key | | Sentence | Condition | Day |
|---|---|---|---|---|
| `label.week` |  | Your week |  | 0 |
| `label.today` |  | Today |  | 0 |
| `cap.sitting` |  | Each mark is a sitting. |  | 0 |
| `cap.today` |  | Each mark is a sitting. Today is counted once it is over. |  | 0 |
| `day0.big` |  | It starts with a page |  | 0 |
| `day0.s1` | 1 | Read as you always do. Your first sitting will be here when you come back. |  | 0 |
|  | 2 | Recording is off. Switch it on, and your first sitting will be here. | recording is off | 0 |
| `first.big` |  | {read_s:length} |  | 1 |
| `first.s1` | 1 | Your first day here, in {sittings} sittings. / *sittings = 1:* Your first day here, in one sitting. |  | 1 |
|  | 2 | Your first day here: {pages} pages of {title:of}. / *pages = 1:* Your first day here: {pages} page of {title:of}. | one book, 1 page or more | 1 |
| `first.s2` |  | This page fills up as you read. |  | 1 |
| `sofar.big` |  | {read_s:length} |  | 2 |
| `sofar.s1` | 1 | So far, over your first {day_no} days. / *day_no = 1:* So far, over your first {day_no} day. |  | 2 |
|  | 2 | With {title:with} so far, over your first {day_no} days. / *day_no = 1:* With {title:with} so far, over your first {day_no} day. | one book | 2 |
|  | 3 | So far. {best_day:weekday_start} had the most, {best_s:length}. | read on 2 days | 2 |
|  | 4 | So far, in {books} books. / *books = 1:* So far, in {books} book. | 2 books or more | 2 |
| `firstweek.big` |  | Your first week |  | 8 |
| `firstweek.s1` | 1 | {read_s:length}, on {days} days. / *days = 1:* {read_s:length}, on one day. |  | 8 |
|  | 2 | {read_s:length}, on {days} days. {best_day:weekday_start} was the longest. / *days = 1:* {read_s:length}, on {days} day. {best_day:weekday_start} was the longest. | read on 2 days | 8 |
|  | 3 | {read_s:length} with {title:with}, on {days} days. / *days = 1:* {read_s:length} with {title:with}, on one day. | one book | 8 |
| `form.big` |  | {score} |  | 15 |
| `form.much` | 1 | A much fuller week than usual. 50 is your normal. |  | 15 |
|  | 2 | Well above your usual week, which is 50. |  | 15 |
|  | 3 | A much fuller week than usual, fullest {best_day:on_weekday}. 50 is your normal. | read on 2 days | 15 |
| `form.full` | 1 | A fuller week than usual. 50 is your normal. |  | 15 |
|  | 2 | Fuller than your usual week, which is 50. |  | 15 |
|  | 3 | A fuller week than usual, fullest {best_day:on_weekday}. 50 is your normal. | read on 2 days | 15 |
| `form.normal` | 1 | A normal week for you. 50 is your normal. |  | 15 |
|  | 2 | Close to your usual week, which is 50. |  | 15 |
|  | 3 | A week much like your others. 50 is your normal. |  | 15 |
|  | 4 | A normal week for you, fullest {best_day:on_weekday}. 50 is your normal. | read on 2 days | 15 |
| `form.light` | 1 | A lighter week than usual. 50 is your normal. |  | 15 |
|  | 2 | Lighter than your usual week, which is 50. |  | 15 |
|  | 3 | A lighter week than usual, fullest {best_day:on_weekday}. 50 is your normal. | read on 2 days | 15 |
| `form.young` | 1 | This number is still getting to know you. |  | 15 |
|  | 2 | It settles over the next few weeks. |  | 15 |
|  | 3 | It has only a few weeks to compare with so far. |  | 15 |
| `form.T` | 1 | You read for about {this_s:rough}. Usually it’s about {usual_s:rough}. | the two look different | 22 |
|  | 2 | About {this_s:rough} of reading, against about {usual_s:rough} in a usual week. | the two look different | 22 |
|  | 3 | About {this_s:rough} over {days} days. A usual week has about {usual_s:rough}. / *days = 1:* About {this_s:rough} on one day. A usual week has about {usual_s:rough}. | the two look different, read on 1 day | 22 |
|  | 4 | About {this_s:rough} with {title:with}. Usually you read for about {usual_s:rough}. | the two look different, one book | 22 |
| `form.D` | 1 | You read on {days} of the last 7 days. Usually it’s {usual_days}. |  | 22 |
|  | 2 | {days} of the last 7 days had reading in them. Your usual is {usual_days}. |  | 22 |
|  | 3 | You read on {days} days. In a usual week it’s {usual_days}. / *days = 1:* You read on one day. In a usual week it’s {usual_days}. |  | 22 |
| `form.S` | 1 | A typical sitting this week lasted {sitting_s:length_for}. Usually it’s {usual_sitting_s:length_for}. |  | 22 |
|  | 2 | Half of your sittings lasted {sitting_s:length_for} or more. Usually it’s {usual_sitting_s:length_for}. |  | 22 |
|  | 3 | Sittings of about {sitting_s:length_about} this week, against {usual_sitting_s:length_about} in a usual one. |  | 22 |
| `form.none` | 1 | You read for about {this_s:rough}. |  | 22 |
|  | 2 | About {this_s:rough} of reading, on {days} days. / *days = 1:* About {this_s:rough} of reading, on one day. |  | 22 |
| `quiet.big` |  | A quiet week |  | 15 |
| `quiet.s1` | 1 | No sitting in the 7 days before today. | none, all 7 recorded | 15 |
|  | 2 | You read for {read_s:length_for}, on {days} days. / *days = 1:* You read for {read_s:length_for}, on one day. | read on 1 day | 15 |
|  | 3 | {read_s:length} in the 7 days before today. | read on 1 day | 15 |
|  | 4 | Not every day of this week was recorded. | none, some not recorded | 15 |
| `quiet.s2` | 1 | Your book is where you left it. |  | 15 |
|  | 2 | {title:start} is where you left it. | a title | 15 |
|  | 3 | You last read {title:object} on {last_day:date}. |  | 15 |
| `seven.big` |  | {read_s:length} |  | 9 |
| `week.elsewhere` |  | That includes about {elsewhere_s:rough} on other devices. |  | 1 |
| `seven.s1` | 1 | In the last 7 days, on {days} days. / *days = 1:* In the last 7 days, all on one day. |  | 9 |
|  | 2 | In the last 7 days. {best_day:weekday_start} had the most. | read on 2 days | 9 |
|  | 3 | With {title:with}, in the last 7 days. | one book | 9 |
| `cap.chapter` |  | Each mark is a chapter. |  | 1 |
| `cap.chapters` |  | Each mark is up to {n} chapters. / *n = 1:* Each mark is up to {n} chapter. |  | 1 |
| `cap.part` |  | Each mark is a part of the book. |  | 1 |
| `cap.twentieth` |  | Each mark is a twentieth of the book. |  | 1 |
| `book.big` | 1 | Done around {day:date} | later than tomorrow | 8 |
|  | 2 | Done in a day or two | today or tomorrow | 8 |
| `book.left` |  | About {left_s:rough} left |  | 2 |
| `book.s1` | 1 | {title:start}. About {left_s:rough} to go. |  | 8 |
|  | 2 | {title:start}. {done} chapters behind you, {todo} to go: about {left_s:rough}. / *done = 1:* {title:start}. {done} chapter behind you, {todo} to go: about {left_s:rough}. | 1 chapter behind | 8 |
|  | 3 | {title:start}. You are in the last chapter, with about {left_s:rough} to go. | in the last chapter | 8 |
|  | 4 | {title:start}. {percent}% is behind you, about {left_s:rough} to go. | 1 to 99% | 8 |
|  | 5 | {title:start}. About {left_s:rough} to go, or {sittings} of your usual sittings. / *sittings = 1:* {title:start}. About {left_s:rough} to go, or {sittings} of your usual sittings. | 2 to 40 sittings | 8 |
| `book.where` | 1 | {title:start}, from here to the last page. |  | 2 |
|  | 2 | {title:start}. {done} chapters behind you, {todo} to go. / *done = 1:* {title:start}. {done} chapter behind you, {todo} to go. | 1 chapter behind | 2 |
|  | 3 | {title:start}. You are in the last chapter. | in the last chapter | 2 |
|  | 4 | {title:start}. {percent}% is behind you. | 1 to 99% | 2 |
| `book.guess` |  | A first guess, from your first days here. |  | 8 |
| `book.wait` |  | The finish date comes after a week, once you have read on 3 days. |  | 2 |
| `book.weeks` | 1 | That is about a week of your usual reading. | under 1.5 weeks | 36 |
|  | 2 | That is about {weeks:weeks} of your usual reading. | from 1.5 weeks | 36 |
|  | 3 | {weeks:more_weeks} like your usual ones would finish it. | from 1.5 weeks | 36 |
| `done.big` |  | You finished {title:object} |  | 1 |
| `done.s1` | 1 | {read_s:length}, on {days} days. / *days = 1:* {read_s:length}, all on one day. | seen from the start | 1 |
|  | 2 | {read_s:length}, from {first_day:date} to {last_day:date}. | seen from the start, over 2 days | 1 |
|  | 3 | {read_s:length} and {pages} pages. / *pages = 1:* {read_s:length} and {pages} page. | seen from the start, 1 page or more | 1 |
|  | 4 | {read_s:length} here since {first_day:date}, on {days} days. / *days = 1:* {read_s:length} here since {first_day:date}, on {days} day. | not seen from the start, read on 2 days | 1 |
|  | 5 | {read_s:length} here on {first_day:date}. | not seen from the start, read on 1 day | 1 |
| `cap.beat` |  | Above the line: quicker than your average here. Below it: slower. |  | 0 |
| `beat.fast.big` |  | It flew by from {from}% to {to}% |  | 1 |
| `beat.fast.s1` |  | As much text took you about {percent}% less time there than elsewhere in {title:in}. |  | 1 |
| `beat.long.big` |  | {read_s:length} in one sitting |  | 1 |
| `beat.long.s1` |  | Your longest with {title:with}, from {from}% to {to}%. |  | 1 |
| `beat.plain.big` |  | From start to finish |  | 1 |
| `beat.plain.s1` |  | How your pace went in {title:in}. |  | 1 |
| `type.<adjective>_<noun>`, `type.<noun>` | | The Steady Weekend Wanderer · The Steady Early Bird · The Steady Teatime Reader · The Steady Evening Reader · The Steady Night Owl · The Steady Reader · The Patient Weekend Wanderer · The Patient Early Bird · The Patient Teatime Reader · The Patient Evening Reader · The Patient Night Owl · The Patient Reader · The Nimble Weekend Wanderer · The Nimble Early Bird · The Nimble Teatime Reader · The Nimble Evening Reader · The Nimble Night Owl · The Nimble Reader · The Hungry Weekend Wanderer · The Hungry Early Bird · The Hungry Teatime Reader · The Hungry Evening Reader · The Hungry Night Owl · The Hungry Reader · The Loyal Weekend Wanderer · The Loyal Early Bird · The Loyal Teatime Reader · The Loyal Evening Reader · The Loyal Night Owl · The Loyal Reader · The Curious Weekend Wanderer · The Curious Early Bird · The Curious Teatime Reader · The Curious Evening Reader · The Curious Night Owl · The Curious Reader · The Weekend Wanderer · The Early Bird · The Teatime Reader · The Evening Reader · The Night Owl · The Reader | | 29 |
| `band.m` |  | Morning |  | 29 |
| `band.d` |  | Midday |  | 29 |
| `band.e` |  | Evening |  | 29 |
| `band.n` |  | Night |  | 29 |
| `cap.band` |  | Where your reading time fell in the last {days} days. / *days = 1:* Where your reading time fell in the last {days} day. |  | 29 |
| `noun.owl` | 1 | {percent}% of your reading happens after {from:hour}. |  | 29 |
|  | 2 | After {from:hour}: that is when {percent}% of your reading happens. |  | 29 |
|  | 3 | Of every 10 hours you read, about {tenths} come after {from:hour}. | 2 to 9 tenths | 29 |
| `noun.band` | 1 | {percent}% of your reading happens between {from:hour} and {to:hour}. |  | 29 |
|  | 2 | Between {from:hour} and {to:hour}: that is when {percent}% of your reading happens. |  | 29 |
|  | 3 | Of every 10 hours you read, about {tenths} fall between {from:hour} and {to:hour}. | 2 to 9 tenths | 29 |
| `noun.sat_sun` | 1 | {percent}% of your reading happens on Saturdays and Sundays. |  | 29 |
|  | 2 | Saturdays and Sundays hold {percent}% of your reading. |  | 29 |
|  | 3 | Of every 10 hours you read, about {tenths} fall on a Saturday or Sunday. | 2 to 9 tenths | 29 |
| `noun.fri_sat` | 1 | {percent}% of your reading happens on Fridays and Saturdays. |  | 29 |
|  | 2 | Fridays and Saturdays hold {percent}% of your reading. |  | 29 |
|  | 3 | Of every 10 hours you read, about {tenths} fall on a Friday or Saturday. | 2 to 9 tenths | 29 |
| `noun.reader` | 1 | {percent}% of your reading happens between {from:hour} and {to:hour}, more than at any other time. |  | 29 |
|  | 2 | The largest part of your reading, {percent}%, falls between {from:hour} and {to:hour}. |  | 29 |
|  | 3 | Your reading is spread over the day. The most, {percent}%, falls between {from:hour} and {to:hour}. | under 50% | 29 |
| `adjective.steady` | 1 | You read on {days} of {recorded} days. / *recorded = 1:* You read on {days} of {recorded} day. |  | 29 |
|  | 2 | {days} of the last {recorded} days had reading in them. / *recorded = 1:* {days} of the last {recorded} day had reading in them. | recorded without a gap | 29 |
|  | 3 | On average you read on about {per_week} days a week. / *per_week = 1:* On average you read on about one day a week. |  | 29 |
| `adjective.patient` | 1 | Your usual sitting lasts {sitting_s:length_for}. |  | 29 |
|  | 2 | Half of your sittings last {sitting_s:length_for} or longer. |  | 29 |
|  | 3 | Once you sit down to read, it is usually for {sitting_s:length_for}. |  | 29 |
| `adjective.nimble` | 1 | Your sittings are short: usually {sitting_s:length_for}. | 20 minutes or less | 29 |
|  | 2 | Half of your sittings last {sitting_s:length_for} or less. |  | 29 |
|  | 3 | On a day with reading, you sit down to it about {times} times. / *times = 1:* On a day with reading, you sit down to it about {times} time. | 3 times or more | 29 |
|  | 4 | On a day with reading, you sit down to it about twice. | 2 times | 29 |
|  | 5 | About {times} sittings on a day with reading, usually of {sitting_s:length_for}. / *times = 1:* About {times} sitting on a day with reading, usually of {sitting_s:length_for}. | 2 times or more | 29 |
| `adjective.hungry` | 1 | Half of the books you read from start to finish took you {days} days or less. / *days = 1:* Half of the books you read from start to finish took you {days} day or less. |  | 29 |
|  | 2 | From the first page to the last, your usual book takes {days} days. / *days = 1:* From the first page to the last, your usual book takes one day. |  | 29 |
|  | 3 | Your finished books usually took {days} days, counting the day you began and the day you finished. / *days = 1:* Your finished books usually took {days} day, counting the day you began and the day you finished. | 2 days or more | 29 |
| `adjective.loyal` | 1 | {percent}% of your sittings went on with the same book as the one before. |  | 29 |
|  | 2 | You rarely switch: {percent}% of the time you pick up the book you read last. | 80% or more | 29 |
|  | 3 | When you sit down again, it is the same book {percent}% of the time. |  | 29 |
| `adjective.curious` | 1 | In a week with reading, you read about {books} different books. / *books = 1:* In a week with reading, you read about one book. |  | 29 |
|  | 2 | About {books} books share a week of your reading. / *books = 1:* About {books} book share a week of your reading. | 2 books or more | 29 |
|  | 3 | Week by week, you have about {books} books on the go. / *books = 1:* Week by week, you have about one book on the go. |  | 29 |
| `best.big` |  | {read_s:length} |  | 8 |
| `best.s1` | 1 | Your longest sitting so far: {day:weekday}, {day:date}. | to day 90 | 8 |
|  | 2 | Your longest sitting so far, on {day:date}. A usual one lasts {usual_s:length_for}. | to day 90, twice the usual or more | 8 |
|  | 3 | No sitting so far has been longer than this one: {day:weekday}, {day:date}. | to day 90 | 8 |
|  | 4 | Your longest sitting in the last 90 days: {day:weekday}, {day:date}. | after day 90 | 91 |
|  | 5 | Your longest sitting in 90 days, on {day:date}. A usual one lasts {usual_s:length_for}. | after day 90, twice the usual or more | 91 |
|  | 6 | No sitting in the last 90 days has been longer than this one: {day:weekday}, {day:date}. | after day 90 | 91 |
| `best.s2` | 1 | {pages} pages of {title:of}. / *pages = 1:* {pages} page of {title:of}. | one book | 8 |
|  | 2 | {pages} pages, in more than one book. / *pages = 1:* {pages} page, in more than one book. | 2 books or more | 8 |
| `close.big` |  | Within {minutes} minutes / *minutes = 1:* Within {minutes} minute |  | 2 |
| `close.s1` | 1 | For {k} of the last {n} chapters that could be checked, the first estimate was that close. / *n = 1:* For {k} of the last {n} chapter that could be checked, the first estimate was that close. |  | 2 |
|  | 2 | That close, {k} times out of the last {n}: the first estimate for a chapter, against when you reached its end. / *k = 1:* That close, {k} time out of the last {n}: the first estimate for a chapter, against when you reached its end. |  | 2 |
|  | 3 | Of the last {n} chapters that could be checked, {k} ended that close to the time first given. / *n = 1:* Of the last {n} chapter that could be checked, {k} ended that close to the time first given. |  | 2 |
| `tell.half.big` |  | Past the middle |  | 2 |
| `tell.half.s1` | 1 | You passed the middle of {title:of} {day:on_weekday}. |  | 2 |
|  | 2 | {title:start}: {day:on_weekday} you left the first half behind. |  | 2 |
| `tell.tenth.big` |  | The last tenth |  | 2 |
| `tell.tenth.s1` |  | You reached it in {title:in} {day:on_weekday}. |  | 2 |
| `tell.firstbook.big` |  | The first book finished here |  | 2 |
| `tell.firstbook.s1` |  | {title:start}, {day:on_weekday}, {day:date}. |  | 2 |
| `tell.back.big` |  | Back after {days} days / *days = 1:* Back after {days} day |  | 9 |
| `tell.back.s1` |  | Before that, you last read {day:on_weekday}, {day:date}. |  | 9 |
| `tell.month.big` |  | A month ago today |  | 29 |
| `tell.month.s1` | 1 | You read for {read_s:length_for} that day. |  | 29 |
|  | 2 | You were reading {title:object}, for {read_s:length_for}. | one book | 29 |
| `tell.year.big` |  | A year ago today |  | 366 |
| `tell.year.s1` |  | You read for {read_s:length_for} that day. |  | 366 |
| `tell.share.big` | 1 | {percent}% in one day | under 95% | 2 |
|  | 2 | A whole book in one day | 95% or more | 2 |
| `tell.share.s1` | 1 | That much of {title:of}, {day:on_weekday}, {day:date}. | under 95% | 2 |
|  | 2 | {day:start_weekday}, {day:date}, with {title:with}. |  | 2 |
|  | 3 | {title:start}, read {day:on_weekday}, {day:date}. | 95% or more | 2 |
| `tell.longday.big` |  | {read_s:length} in one day |  | 15 |
| `tell.longday.s1` | 1 | Your longest day so far: {day:weekday}, {day:date}. | to day 90 | 15 |
|  | 2 | Your longest day in the last 90: {day:weekday}, {day:date}. | after day 90 | 91 |
| `tell.two.big` | 1 | Two books at once | 2 books, in turn | 2 |
|  | 2 | {n} books at once / *n = 1:* {n} book at once | 3 books or more, in turn | 2 |
|  | 3 | Two books this week | 2 books, one after the other | 2 |
|  | 4 | {n} books this week / *n = 1:* {n} book this week | 3 books or more, not in turn | 2 |
| `tell.two.s1` | 1 | {title:start} and {title2:other}, both in the last 7 days. | 2 books | 2 |
|  | 2 | All of them read in the last 7 days, the latest {title}. | 3 books or more | 2 |
| `tell.slept.big` |  | The screen slept {n} times mid-page / *n = 1:* The screen slept {n} time mid-page |  | 8 |
| `tell.slept.s1` |  | In the last 7 days. Each time you woke it within half a minute. |  | 8 |
| `tell.stop.big` |  | Chapter by chapter |  | 8 |
| `tell.stop.s1` |  | In books with chapters, {k} of your last {n} sittings ended at the end of one. / *n = 1:* In books with chapters, {k} of your last {n} sitting ended at the end of one. |  | 8 |
| `tell.again.big` |  | One page in {one_in}, read again |  | 8 |
| `tell.again.s1` |  | {k} of the last {n} pages you read were ones you had read before. / *n = 1:* {k} of the last {n} page you read were ones you had read before. |  | 8 |
| `tell.weekday.big` |  | {day:weekday_start} comes first |  | 29 |
| `tell.weekday.s1` |  | {percent}% of your reading in the last {weeks} weeks fell on that day. / *weeks = 1:* {percent}% of your reading in the last {weeks} week fell on that day. |  | 29 |
| `tell.begin.big` |  | Often at much the same time |  | 5 |
| `tell.begin.s1` | 1 | {k} of your last {n} sittings began between {from:hour} and {to:hour}. / *n = 1:* {k} of your last {n} sitting began between {from:hour} and {to:hour}. |  | 5 |
|  | 2 | Between {from:hour} and {to:hour}: that is when {k} of your last {n} sittings began. / *n = 1:* Between {from:hour} and {to:hour}: that is when {k} of your last {n} sitting began. |  | 5 |
| `tell.weekend.big` | 1 | More on Saturday and Sunday | those have more | 29 |
|  | 2 | More from Monday to Friday | those have more | 29 |
| `tell.weekend.s1` |  | About {more_s:rough} a day then, against about {less_s:rough} on the other days. |  | 29 |
| `tell.pace.big` |  | Two languages, two paces |  | 3 |
| `tell.pace.s1` |  | About {wpm} words a minute {lang:in_lang}, about {wpm2} {lang2:in_lang}. / *wpm = 1:* About {wpm} word a minute {lang:in_lang}, about {wpm2} {lang2:in_lang}. |  | 3 |
| `tell.words.big` |  | About {words:number} words so far / *words = 1:* About {words:number} word so far |  | 2 |
| `tell.words.s1` | 1 | That is how many words were on the pages you have read here since {day:date}. |  | 2 |
|  | 2 | Counted on the pages you have read here, from {day:date} on. |  | 2 |
| `tell.lookups.big` | 1 | More looked up than usual | half as many again | 5 |
|  | 2 | Less looked up than usual | two thirds or fewer | 5 |
| `tell.lookups.s1` |  | {title:start}: about {here} lookups for every 10,000 words. In your other books, about {usual}. / *here = 1:* {title:start}: about {here} lookup for every 10,000 words. In your other books, about {usual}. |  | 5 |
| `tell.chapters.big` |  | {n} chapters in 7 days / *n = 1:* {n} chapter in 7 days |  | 8 |
| `tell.chapters.s1` | 1 | That is how many times you turned the last page of a chapter. |  | 8 |
|  | 2 | Each counted when you turned its last page. |  | 8 |
| `tell.long.big` |  | Most long sittings begin at much the same time |  | 15 |
| `tell.long.s1` |  | {k} of your 10 longest in the last 90 days began between {from:hour} and {to:hour}. |  | 15 |
| `tell.finished.big` |  | {n} books finished / *n = 1:* {n} book finished |  | 2 |
| `tell.finished.s1` |  | Since {day:date}. The last one was {title}. |  | 2 |
| `tell.companion.big` | 1 | With you for {days} days / *days = 1:* With you for {days} day | no long gap | 22 |
|  | 2 | A long companion | it lay for 2 weeks or more | 46 |
| `tell.companion.s1` | 1 | {title:start}, since {day:date}. | no long gap | 22 |
|  | 2 | You began {title:object} on {day:date}. | no long gap | 22 |
|  | 3 | {title:start}, since {day:date}. It lay for {gap} days, and you came back to it. / *gap = 1:* {title:start}, since {day:date}. It lay for {gap} day, and you came back to it. | it lay for 2 weeks or more | 46 |
|  | 4 | You began {title:object} on {day:date}, put it down for {gap} days, and picked it up again. / *gap = 1:* You began {title:object} on {day:date}, put it down for {gap} day, and picked it up again. | it lay for 2 weeks or more | 46 |
| `tell.marks.big` |  | {n} passages marked / *n = 1:* {n} passage marked |  | 2 |
| `tell.marks.s1` |  | In {title:in}. What they say is never recorded. |  | 2 |
| `tell.usual.big` |  | {read_s:length} on a usual day |  | 11 |
| `tell.usual.s1` | 1 | In the last 4 weeks, half of the days you read on had that much or more. |  | 11 |
|  | 2 | What a day with reading usually holds, going by the last 4 weeks. |  | 11 |
| `tell.hours.big` |  | {n:number} hours of reading / *n = 1:* {n:number} hour of reading |  | 2 |
| `tell.hours.s1` | 1 | You passed that {day:on_weekday}. The first of them began on {first_day:date}. |  | 2 |
|  | 2 | Counted from {first_day:date}, and passed {day:on_weekday}. |  | 2 |
| `tell.pages.big` |  | {n:number} pages read / *n = 1:* {n:number} page read |  | 2 |
| `tell.pages.s1` | 1 | You passed that {day:on_weekday}. The first was on {first_day:date}. |  | 2 |
|  | 2 | Counted from {first_day:date}, and passed {day:on_weekday}. |  | 2 |
| `tell.nth.big` |  | Sitting number {n:number} |  | 2 |
| `tell.nth.s1` | 1 | It was {day:on_weekday}, {day:date}, and lasted {read_s:length_for}. |  | 2 |
|  | 2 | With {title:with}, {day:on_weekday}, for {read_s:length_for}. | one book | 2 |
| `tell.classic.big` |  | As many words as {known:known} |  | 2 |
| `tell.classic.s1` |  | {day:start_weekday}, the words on the pages you have read here passed its count, about {words:number}. |  | 2 |
| `tell.asmany.big` | 1 | More words than {known:known} | less than twice as many | 2 |
|  | 2 | More words than {times} copies of {known:known} / *times = 1:* More words than {times} copy of {known:known} | twice as many or more | 2 |
| `tell.asmany.s1` | 1 | The book has about {book_words:number}. The pages you have read here have about {words:number}. |  | 2 |
|  | 2 | About {words:number} on the pages you have read here, and about {book_words:number} in that book. |  | 2 |
| `tell.late.big` |  | Still reading at {at:clock} |  | 8 |
| `tell.late.s1` | 1 | {day:start_weekday}, {day:date}: the latest end of a sitting in the last 4 weeks. |  | 8 |
|  | 2 | No sitting in the last 4 weeks ended later at night. The date was {day:date}. |  | 8 |
| `tell.early.big` |  | Reading by {at:clock} |  | 8 |
| `tell.early.s1` | 1 | Your earliest start in the last 4 weeks: {day:weekday}, {day:date}. |  | 8 |
|  | 2 | {day:start_weekday}, {day:date}. No sitting in the last 4 weeks began earlier in the morning. |  | 8 |
| `tell.days30.big` |  | {n} of the last 30 days |  | 31 |
| `tell.days30.s1` | 1 | That is how many had reading in them. |  | 31 |
|  | 2 | Those had reading in them. In the 30 days before that, {before} did. | 60 days recorded, some read | 61 |
| `tell.quickest.big` |  | The shortest read so far |  | 2 |
| `tell.quickest.s1` |  | {title:start}. {read_s:length}. Of the {n} books finished here, it took the least time. / *n = 1:* {title:start}. {read_s:length}. Of the {n} book finished here, it took the least time. |  | 2 |
| `tell.slowstart.big` | 1 | A slow start | up to 15,000 words | 15 |
|  | 2 | Taking your time | after 15,000 words | 15 |
| `tell.slowstart.s1` | 1 | The first chapter of {title:of} took you {days} days. Usually you read that much in {usual_days}. / *days = 1:* The first chapter of {title:of} took you {days} day. Usually you read that much in {usual_days}. | the first chapter, usually 2 days or more | 15 |
|  | 2 | The first chapter of {title:of} took you {days} days. Usually you read that much in one. / *days = 1:* The first chapter of {title:of} took you {days} day. Usually you read that much in one. | the first chapter, usually one day | 15 |
|  | 3 | Getting this far in {title:in} took you {days} days. Usually it’s {usual_days}. / *days = 1:* Getting this far in {title:in} took you {days} day. Usually it’s {usual_days}. | usually 2 days or more | 15 |
|  | 4 | Getting this far in {title:in} took you {days} days. Usually it’s one. / *days = 1:* Getting this far in {title:in} took you {days} day. Usually it’s one. | usually one day | 15 |
| `tell.longest.big` |  | The longest book finished here |  | 2 |
| `tell.longest.s1` |  | {title:start}. About {words:number} words. Of the {n} books finished here, it has the most. / *n = 1:* {title:start}. About {words:number} words. Of the {n} book finished here, it has the most. |  | 2 |
| `tell.sitpages.big` |  | {pages} pages in a usual sitting / *pages = 1:* {pages} page in a usual sitting |  | 8 |
| `tell.sitpages.s1` | 1 | In the last 4 weeks, half of your sittings had that many or more. |  | 8 |
|  | 2 | About how far you get when you sit down, going by the last 4 weeks. |  | 8 |
| `tell.bookhours.big` |  | {read_s:length} in one book |  | 5 |
| `tell.bookhours.s1` | 1 | {title:start} so far, on {days} days. / *days = 1:* {title:start} so far, on one day. |  | 5 |
|  | 2 | That much of your reading went into {title:object}. |  | 5 |
|  | 3 | {title:start} so far. A usual week of yours has about {week_s:rough}. | 4 weeks to compare | 29 |
| `tell.weekago.big` |  | A week ago today |  | 8 |
| `tell.weekago.s1` | 1 | You read for {read_s:length_for} that day. |  | 8 |
|  | 2 | {read_s:length}, and {pages:number} pages. / *pages = 1:* {read_s:length}, and {pages:number} page. | 2 pages or more | 8 |
|  | 3 | You were reading {title:object}, for {read_s:length_for}. | one book | 8 |
| `tell.rate.big` |  | About {n} pages an hour / *n = 1:* About {n} page an hour |  | 3 |
| `tell.rate.s1` | 1 | That is {title}, as its pages look on your screen. |  | 3 |
|  | 2 | In {title:in}, over {pages:number} pages so far. / *pages = 1:* In {title:in}, over {pages:number} page so far. |  | 3 |
| `tell.firstpages.big` |  | The first pages take longer |  | 15 |
| `tell.firstpages.s1` | 1 | Word for word, about {percent}% longer than the pages after them, in {n} sittings. / *n = 1:* Word for word, about {percent}% longer than the pages after them, in {n} sitting. |  | 15 |
|  | 2 | The first {words:number} words of a sitting took you about {percent}% longer than the next, over {n} sittings. / *n = 1:* The first {words:number} words of a sitting took you about {percent}% longer than the next, over {n} sitting. | in languages written with words | 15 |
| `tell.uncommon.big` |  | Uncommon words take their time |  | 15 |
| `tell.uncommon.s1` | 1 | Pages with more of them took you about {percent}% longer, word for word, over {n} sittings. / *n = 1:* Pages with more of them took you about {percent}% longer, word for word, over {n} sitting. |  | 15 |
|  | 2 | For as many words, the pages with more of them took about {percent}% longer. That is from {n} sittings. / *n = 1:* For as many words, the pages with more of them took about {percent}% longer. That is from {n} sitting. |  | 15 |
| `tell.firstdays.big` |  | Books begin with a long read |  | 29 |
| `tell.firstdays.s1` | 1 | On your first two days with a book you read about {percent}% more of it than on other days. That is from {n} books. / *n = 1:* On your first two days with a book you read about {percent}% more of it than on other days. That is from {n} book. |  | 29 |
|  | 2 | In {n} books, the first two days had about {percent}% more words than the days with them after that. / *n = 1:* In {n} book, the first two days had about {percent}% more words than the days with it after that. |  | 29 |
| `tell.letters.big` |  | Larger letters in one book |  | 8 |
| `tell.letters.s1` |  | {title:start}: font size {size}. In {n} other books in the same language it was {most} at most. / *n = 1:* {title:start}: font size {size}. In {n} other book in the same language it was {most} at most. |  | 8 |
| `tell.nightletters.big` |  | Larger letters in the evening |  | 8 |
| `tell.nightletters.s1` |  | On {n} days you read in one book before and after {from:hour}. On {k} of them, the letters were larger after. / *n = 1:* On {n} day you read in one book before and after {from:hour}. On {k} of them, the letters were larger after. |  | 8 |
| `tell.battery.big` |  | A tenth of the battery, about {read_s:rough} |  | 15 |
| `tell.battery.s1` | 1 | That is with a book open, worked out from about {used_h} hours of it. Sleep and charging are left out. / *used_h = 1:* That is with a book open, worked out from about {used_h} hour of it. Sleep and charging are left out. |  | 15 |
|  | 2 | An hour with a book open takes about {percent}% of the battery, going by about {used_h} hours of it. / *used_h = 1:* An hour with a book open takes about {percent}% of the battery, going by about {used_h} hour of it. | 2% an hour or more | 15 |
| `more.big` |  | More to come |  | 0 |
| `more.week1` |  | After a week |  | 0 |
| `more.week2` |  | After {weeks} weeks / *weeks = 1:* After {weeks} week |  | 0 |
| `more.week4` |  | After {weeks} weeks / *weeks = 1:* After {weeks} week |  | 0 |
| `more.reading` |  | With more reading |  | 8 |
| `more.book` |  | When you’ll finish, once it’s close |  | 0 |
| `more.form` |  | How your week compares |  | 0 |
| `more.type` |  | What kind of reader you are |  | 0 |
| `last.big` |  | That’s you, for now. |  | 0 |
| `last.details` |  | All details |  | 0 |
| `last.pictures` |  | Save these pages as pictures |  | 0 |
| `last.copy` |  | Copy my history to a file |  | 0 |
| `last.foot` |  | Everything stays on this device. |  | 0 |
| `page.busy` |  | One moment. Your history is being read again. |  | 0 |
| `open.around` | 1 | Done around {day:date} | later than tomorrow | 15 |
|  | 2 | Done in a day or two | today or tomorrow | 15 |
| `open.weekend` | 1 | You could finish this weekend |  | 15 |
|  | 2 | You’ll likely finish this weekend | likely | 15 |
| `open.today` |  | You could finish today |  | 2 |
| `open.tonight` |  | You could finish tonight |  | 2 |
| `open.back` |  | Back after {days} days / *days = 1:* Back after {days} day |  | 8 |
| `open.left` |  | About {left_s:rough} left |  | 2 |
| `open.s1` | 1 | About {left_s:rough} left. |  | 2 |
|  | 2 | {todo} chapters and about {left_s:rough} left. / *todo = 1:* {todo} chapter and about {left_s:rough} left. | 2 chapters or more | 2 |
|  | 3 | You are at {percent}%, with about {left_s:rough} left. | 1 to 99% | 2 |
|  | 4 | About {left_s:rough} left. A usual sitting of yours lasts {usual_s:length_for}. | a usual sitting | 2 |
|  | 5 | The last chapter, and about {left_s:rough} left. | in the last chapter | 2 |
| `open.where` | 1 | To the last page of {title:of}. |  | 2 |
|  | 2 | {todo} chapters to go. / *todo = 1:* {todo} chapter to go. | 2 chapters or more | 2 |
|  | 3 | You are at {percent}%. | 1 to 99% | 2 |
|  | 4 | This is the last chapter. | in the last chapter | 2 |
| `open.evenings` |  | About {days} of your usual evenings / *days = 1:* About one of your usual evenings |  | 15 |
| `open.days` |  | About {days} of your usual reading days / *days = 1:* About one of your usual reading days |  | 15 |
| `open.s_longer` |  | Longer sentences than in your last books: about {this} words, not {others}. / *this = 1:* Longer sentences than in your last books: about {this} word, not {others}. |  | 15 |
| `open.s_rarer` |  | More uncommon words than in your last books: about {this} in 100, not {others}. |  | 15 |
| `road.finish` |  | You’ll finish this chapter around {at:clock} |  | 2 |
| `road.finish_part` |  | You’ll finish this part around {at:clock} |  | 2 |
| `road.finish_book` |  | You’ll reach the end around {at:clock} |  | 2 |
| `road.next` |  | Next chapter |  | 2 |
| `road.today` |  | today |  | 2 |
| `road.usual_stop` |  | You usually stop |  | 15 |
| `road.around` |  | around {at:clock} |  | 15 |
| `road.this_chapter` |  | This chapter |  | 15 |
| `road.fits` |  | fits before that |  | 15 |
| `until.title` |  | Read until… |  | 0 |
| `until.stop` |  | The next good place to stop |  | 0 |
| `until.chapter` |  | The end of this chapter |  | 0 |
| `until.part` |  | The end of this part |  | 0 |
| `until.book` |  | The end |  | 0 |
| `until.next` |  | The end of the next chapter |  | 0 |
| `until.minutes` |  | About 20 minutes from now |  | 0 |
| `until.none` |  | No stop, just the chapter |  | 0 |
| `details.title` |  | All details |  | 0 |
| `details.book` |  | This book |  | 0 |
| `details.books` |  | Every book |  | 0 |
| `details.months` |  | Month by month |  | 0 |
| `details.days` |  | Day by day |  | 0 |
| `details.total` |  | In total |  | 0 |
| `details.today` |  | Today |  | 0 |
| `details.elsewhere` |  | On other devices |  | 0 |
| `details.on_other` |  | On another device: {title} |  | 0 |
| `details.sitting` |  | This sitting |  | 0 |
| `details.time_pages` |  | {read_s:short}, {pages} pages / *pages = 1:* {read_s:short}, {pages} page |  | 0 |
| `details.time` |  | {read_s:short} |  | 0 |
| `details.days_read` |  | Days read |  | 0 |
| `details.a_day` |  | A day |  | 0 |
| `details.a_page` |  | A page |  | 0 |
| `details.pages` |  | Pages |  | 0 |
| `details.started` |  | Started |  | 0 |
| `details.last_read` |  | Last read |  | 0 |
| `details.date` |  | {day:date} |  | 0 |
| `details.weekday_date` |  | {day:weekday_short}, {day:date} |  | 0 |
| `details.month` |  | {month:month} {year} |  | 0 |
| `details.time_read` |  | Time |  | 0 |
| `details.time_left` |  | Time left |  | 0 |
| `details.about` |  | about {left_s:rough} |  | 0 |
| `details.done` |  | Done |  | 0 |
| `details.around` |  | around {day:date} |  | 0 |
| `details.fit` |  | For you |  | 15 |
| `details.evenings` |  | about {days} evenings / *days = 1:* about one evening |  | 15 |
| `details.some_days` |  | about {days} days / *days = 1:* about one day |  | 15 |
| `details.sentence` |  | Words in a sentence |  | 15 |
| `details.uncommon` |  | Uncommon words in 100 |  | 15 |
| `details.than` |  | {this}, in your last books {others} |  | 15 |
| `details.finished` |  | Finished |  | 0 |
| `details.beat` |  | Your pace through the book |  | 0 |
| `details.beat_save` |  | Save it as a picture |  | 0 |
| `details.marks` |  | Highlights and notes |  | 0 |
| `details.lookups` |  | Words looked up |  | 0 |
| `details.books_read` |  | Books |  | 0 |
| `details.books_finished` |  | Books finished |  | 0 |
| `details.font_size` |  | Font size |  | 0 |
| `details.battery` |  | A tenth of the battery |  | 0 |
| `details.foot` |  | Counted since {day:date}. A page counts for at most {minutes} minutes, so KOReader’s own statistics can differ. / *minutes = 1:* Counted since {day:date}. A page counts for at most {minutes} minute, so KOReader’s own statistics can differ. |  | 0 |
| `details.nothing` |  | Nothing has been recorded about this book. |  | 0 |
| `details.foot_books` |  | Tap a book for its details. |  | 0 |
| `details.foot_month` |  | Tap a day to see its sittings. |  | 0 |
| `menu.title` |  | Reading profile |  | 0 |
| `menu.open` |  | Open my profile |  | 0 |
| `menu.left_in_book` |  | Time left in this book |  | 0 |
| `menu.line_left` |  | Time left in the chapter: left |  | 0 |
| `menu.line_center` |  | Time left in the chapter: center |  | 0 |
| `menu.line_right` |  | Time left in the chapter: right |  | 0 |
| `menu.line_bar` |  | Time left in the chapter: status bar |  | 0 |
| `menu.line_off` |  | Time left in the chapter: off |  | 0 |
| `menu.line_no_room` |  | Time left in the chapter: no room in this book |  | 0 |
| `menu.left` |  | Under the text, left |  | 0 |
| `menu.center` |  | Under the text, center |  | 0 |
| `menu.right` |  | Under the text, right |  | 0 |
| `menu.status_bar` |  | In KOReader’s status bar |  | 0 |
| `menu.off` |  | Off |  | 0 |
| `menu.stops` |  | Also show good places to stop |  | 0 |
| `menu.touch` |  | Tap or long-press it for more |  | 0 |
| `menu.opening` |  | Show when I’ll finish, when I open a book |  | 0 |
| `menu.header` |  | In KOReader’s top bar |  | 0 |
| `menu.line_header` |  | Time left in the chapter: top bar |  | 0 |
| `menu.files` |  | Show my time on a long press on a book |  | 0 |
| `menu.history` |  | My reading history |  | 0 |
| `menu.elsewhere` |  | Count reading on other devices |  | 0 |
| `menu.record` |  | Record my reading |  | 0 |
| `menu.what` |  | What is recorded |  | 0 |
| `menu.models_back` |  | Use the built-in models |  | 0 |
| `menu.copy` |  | Copy my history to a file |  | 0 |
| `menu.copy_all` |  | Copy for backup |  | 0 |
| `menu.copy_safe` |  | Copy to share, without titles |  | 0 |
| `menu.csv` |  | Save as a spreadsheet |  | 0 |
| `menu.import` |  | Bring back a saved copy… |  | 0 |
| `menu.delete` |  | Delete a book’s history |  | 0 |
| `menu.this_book` |  | Delete this book’s history… |  | 0 |
| `menu.other_book` |  | Delete another book’s history… |  | 0 |
| `menu.everything` |  | Delete all history… |  | 0 |
| `action.open` |  | Reading profile: open my profile |  | 0 |
| `action.left` |  | Reading profile: time left in this book |  | 0 |
| `action.bar` |  | Reading profile: time left in the chapter, on/off |  | 0 |
| `action.book` |  | Reading profile: this book |  | 0 |
| `action.sittings` |  | Reading profile: my last sittings |  | 0 |
| `action.save` |  | Reading profile: save a copy of my history |  | 0 |
| `file.new` |  | About {left_s:rough} to read at your pace |  | 0 |
| `file.left` |  | About {left_s:rough} left at your pace |  | 0 |
| `file.done` |  | You finished it on {day:date} |  | 0 |
| `file.known` |  | Your history with this book |  | 0 |
| `file.ask` |  | How long will it take me? |  | 0 |
| `file.evenings` |  | That is about {days} evenings of your reading. / *days = 1:* That is about one evening of your reading. |  | 0 |
| `file.days` |  | That is about {days} days of your reading. / *days = 1:* That is about one day of your reading. |  | 0 |
| `file.rough` |  | Estimated from the text in the file and your reading speed. |  | 0 |
| `file.guess` |  | This is a first guess. It gets closer as you read on. |  | 0 |
| `file.unknown` |  | It isn’t known yet how long this book will take you. Read on for a few days. |  | 0 |
| `bar.on` |  | Time left in the chapter: shown |  | 0 |
| `bar.off` |  | Time left in the chapter: hidden |  | 0 |
| `left.early` |  | It’s too early to say how long this book will take. Read on for a few days. |  | 0 |
| `left.not_recorded` |  | Your reading isn’t being recorded, so the time left isn’t known. |  | 0 |
| `open.early` |  | Getting to know you |  | 0 |
| `open.early_s` |  | After a few days of reading, you’ll see here when you’ll finish. |  | 0 |
| `scene.break` |  | This scene began {pages} pages ago / *pages = 1:* This scene began {pages} page ago |  | 0 |
| `scene.net` |  | A scene began {pages} pages ago / *pages = 1:* A scene began {pages} page ago |  | 0 |
| `scene.chapter` |  | This chapter began {pages} pages ago / *pages = 1:* This chapter began {pages} page ago |  | 0 |
| `scene.s1` |  | Tap here to start from there. |  | 0 |
| `doze.big` |  | You may have drifted off around page {page:label} |  | 0 |
| `doze.s1` |  | Tap here to go back to it. |  | 0 |
| `home.learning` |  | Learning how you read |  | 0 |
| `home.learning_s` |  | Your first line will be here once you have read a little. |  | 0 |
| `home.open` |  | How do you read? |  | 0 |
| `home.open_s` |  | Tap to open your profile. |  | 0 |
| `home.continue` |  | Reading profile: continue |  | 0 |
| `home.continue_label` |  | Continue |  | 0 |
| `home.open_book` |  | Open your book |  | 0 |
| `home.chapter` |  | {left_s:length} to the end of the chapter |  | 0 |
| `home.fits` |  | Fits before you usually stop, around {at:clock}. |  | 0 |
| `home.whole` |  | About {left_s:rough} left in the book. |  | 0 |
| `home.finish` | 1 | Done around {day:date}. | later than tomorrow | 0 |
|  | 2 | Done in a day or two. | today or tomorrow | 0 |
|  | 3 | You could finish this weekend. | this weekend | 0 |
|  | 4 | You’ll likely finish this weekend. | likely this weekend | 0 |
| `home.your_week` |  | Reading profile: your week |  | 0 |
| `home.week_none` |  | Nothing read in the last 7 days |  | 0 |
| `home.seven` | 1 | In the last 7 days. |  | 0 |
|  | 2 | In the last 7 days, {today_s:length} of it today. | read today, and before | 0 |
| `home.your_shelf` |  | Reading profile: your shelf |  | 0 |
| `label.shelf` |  | Your shelf |  | 0 |
| `home.shelf_book` |  | From {from}% to {to}% |  | 0 |
| `home.shelf_books` |  | {books} books / *books = 1:* {books} book |  | 0 |
| `home.shelf_say` |  | In the last 7 days. |  | 0 |
| `home.quiz` |  | Reading profile: can you guess? |  | 0 |
| `home.quiz_label` |  | Can you guess? |  | 0 |
| `home.quiz_tap` |  | Tap your guess. |  | 0 |
| `home.quiz_month` |  | In the last 4 weeks. |  | 0 |
| `home.quiz_quarter` |  | In the last 3 months. |  | 0 |
| `quiz.weekday` |  | Which day do you read the most? |  | 0 |
| `quiz.band` |  | When do you read the most? |  | 0 |
| `quiz.longest_day` |  | When was your longest day of reading? |  | 0 |
| `quiz.most_book` |  | Which book got the most of your time? |  | 0 |
| `quiz.most_days` |  | Which book did you pick up on the most days? |  | 0 |
| `quiz.fastest` |  | Which book do you read the fastest? |  | 0 |
| `quiz.lookups` |  | In which book did you look up the most words? |  | 0 |
| `quiz.sitting` |  | How long do you usually read in one go? |  | 0 |
| `quiz.longest_sitting` |  | How long was your longest sitting? |  | 0 |
| `quiz.book_time` |  | How long have you spent with this book? |  | 0 |
| `quiz.reading_days` |  | On how many days did you read? |  | 0 |
| `quiz.pages_hour` |  | How many pages do you read in an hour? |  | 0 |
| `home.guess` |  | This is a first guess. |  | 0 |
| `home.no_book` |  | The time left will be here |  | 0 |
| `home.no_book_s` |  | Once you have read a little in an EPUB. |  | 0 |
| `home.headline` |  | Headline |  | 0 |
| `home.sentence` |  | Sentence |  | 0 |
| `ask.cancel` |  | Cancel |  | 0 |
| `ask.copy_first` |  | Copy first |  | 0 |
| `ask.delete` |  | Delete |  | 0 |
| `ask.stop` |  | Stop |  | 0 |
| `ask.ok` |  | OK |  | 0 |
| `ask.no_header` |  | KOReader’s top bar can’t be seen here, and the time left in the chapter is in it. In books such as EPUB it is called “Alt status bar”, in the menu at the bottom of the page. PDF files and continuous view have none. |  | 0 |
| `ask.not_now` |  | Not now |  | 0 |
| `ask.show` |  | Show |  | 0 |
| `ask.delete_all` |  | Delete your whole reading history, and what was learned about your speed? Your profile starts again. This can’t be undone. |  | 0 |
| `ask.delete_book` | 1 | Delete what was recorded about {title:in}? {read_s:length} on {days} days. This can’t be undone. / *days = 1:* Delete what was recorded about {title:in}? {read_s:length} on one day. This can’t be undone. | read on 1 day | 0 |
|  | 2 | Delete what was recorded about {title:in}? This can’t be undone. | no reading day | 0 |
| `ask.stop_recording` |  | Stop recording? The chapter time and your profile stop too. What was recorded so far is kept. |  | 0 |
| `ask.installed` |  | Reading profile is on. It notes when you read, which pages, and for how long. Never the text, the words you look up, or your notes. Everything stays on this device. |  | 0 |
| `ask.no_room` |  | No room under the text for your chapter time. Make the bottom margin a little larger, or show it in the status bar. |  | 0 |
| `ask.no_margin` |  | This kind of book has no margin for your chapter time. Show it in the status bar? |  | 0 |
| `ask.no_page` |  | In continuous view there is no margin for your chapter time. Show it in the status bar? |  | 0 |
| `ask.use_bar` |  | Status bar |  | 0 |
| `ask.bar_is_off` |  | The status bar is off, so your chapter time can’t show. Turn it on? |  | 0 |
| `ask.turn_on` |  | Turn on |  | 0 |
| `ask.hidden_bar` |  | Your chapter time is ready, but the status bar is showing something else. Show it now? |  | 0 |
| `import.looking` |  | Looking at the copy: {percent}% |  | 0 |
| `import.starting` |  | Bringing back your history. A long one takes some minutes. |  | 0 |
| `import.writing` |  | Bringing back your history: {percent}%. A long one takes some minutes. |  | 0 |
| `import.saving` |  | Almost there. |  | 0 |
| `import.ask` |  | Bring this copy back? |  | 0 |
| `import.replace` |  | Replace the history on this device with this copy? |  | 0 |
| `import.replace_ok` |  | Replace |  | 0 |
| `import.gone` | 1 | What was recorded here goes away: {read_s:length}, on {days} days. It is saved as a file first. / *days = 1:* What was recorded here goes away: {read_s:length}, on {days} day. It is saved as a file first. |  | 0 |
|  | 2 | What was recorded here goes away: {read_s:length} of reading. It is saved as a file first. | no reading day | 0 |
|  | 3 | What was recorded here goes away: less than a minute of reading. It is saved as a file first. | under a minute | 0 |
| `import.back` |  | Your history is back. |  | 0 |
| `import.kept` |  | What was here before is kept in this file: |  | 0 |
| `import.books` |  | {books} books / *books = 1:* {books} book |  | 0 |
| `import.days` |  | {days} days with reading / *days = 1:* {days} day with reading |  | 0 |
| `import.dates` | 1 | From {first_day:date} to {last_day:date} |  | 0 |
|  | 2 | On {first_day:date} | only one day | 0 |
| `import.unsure` |  | An older version made this copy. If its last part is missing, that can’t be seen. |  | 0 |
| `import.ok` |  | Bring it back |  | 0 |
| `import.cancel` |  | Cancel |  | 0 |
| `import.done` |  | Your history is back, with {days} days of reading. Your profile catches up over the next minutes. / *days = 1:* Your history is back, with {days} day of reading. Your profile catches up over the next minutes. |  | 0 |
| `import.cancelled` |  | Cancelled. Nothing was brought back. |  | 0 |
| `import.error.nothing` |  | There is no reading in this copy, so nothing was brought back. |  | 0 |
| `import.error.share_safe` |  | This copy was made to share, without titles. Only a copy for backup can be brought back. |  | 0 |
| `import.error.not_a_backup` |  | This isn’t a saved copy of a reading history. |  | 0 |
| `import.error.newer_version` |  | This copy was made by a newer version of the plugin. Please update the plugin here first. |  | 0 |
| `import.error.broken` |  | This copy is damaged. Nothing was brought back. |  | 0 |
| `import.error.cut_off` |  | The last part of this copy is missing. Nothing was brought back. |  | 0 |
| `import.error.cannot_read` |  | This copy can’t be read. Nothing was brought back. |  | 0 |
| `import.error.changed` |  | This copy changed while it was read. Nothing was brought back. |  | 0 |
| `import.error.not_kept` |  | What was recorded here couldn’t be saved as a file, so nothing was replaced. Is there enough free space? |  | 0 |
| `import.error.too_much` |  | There is too much reading here by now for a copy to take its place. To bring one back, delete all history first. |  | 0 |
| `import.error.meanwhile` |  | Something was recorded here in the meantime. Nothing was brought back. Please try again. |  | 0 |
| `import.error.full` |  | There isn’t enough free space on this device. Nothing was brought back. |  | 0 |
| `import.error.busy` |  | The reading history is in use right now. Please try again in a moment. |  | 0 |
| `import.error.other` |  | That didn’t work. Nothing was brought back. |  | 0 |
| `what.kept` |  | Kept, on this device only |  | 0 |
| `what.kept1` |  | When you read, by this device’s clock and time zone, and how long each page was open. |  | 0 |
| `what.kept2` |  | What a book says about itself: title, author, series, tags and list of chapters. Your rating, too. |  | 0 |
| `what.kept3` |  | Which page it was, and how many words, sentences and pictures are on it. Never the words. |  | 0 |
| `what.kept4` |  | That you looked something up, highlighted or wrote a note. Never the word or the note. |  | 0 |
| `what.kept5` |  | Light, battery, Wi-Fi on or off, font and screen settings, and the model of the device. |  | 0 |
| `what.never` |  | Never kept |  | 0 |
| `what.never1` |  | The book’s text. Pictures of pages. Where in the world you are. |  | 0 |
| `what.sent` |  | Never sent |  | 0 |
| `what.sent1` |  | The plugin does not use the network. |  | 0 |
| `title.none` |  | this book |  | 0 |
| `title.none_object` |  | this book |  | 0 |
| `title.none_of` |  | this book |  | 0 |
| `title.none_with` |  | this book |  | 0 |
| `title.none_in` |  | this book |  | 0 |
| `title.start` |  | This book |  | 0 |
| `title.unnamed` |  | a book without a title |  | 0 |
| `title.unnamed_object` |  | a book without a title |  | 0 |
| `title.unnamed_of` |  | a book without a title |  | 0 |
| `title.unnamed_with` |  | a book without a title |  | 0 |
| `title.unnamed_in` |  | a book without a title |  | 0 |
| `title.unnamed_start` |  | A book without a title |  | 0 |
| `title.other` |  | another book |  | 0 |
<!-- /phrases -->
