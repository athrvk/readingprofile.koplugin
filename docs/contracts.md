[← Design](design.md)

# Contracts

What every module may rely on, so that parts built separately fit together. `design.md` is the authority. The profile page has a file of its own, [contracts-profile.md](contracts-profile.md): its words, sums, screens, texts and constants.

A builder who finds a gap here stops and reports it, rather than choosing alone.

## General rules

- **Seconds everywhere**, as Lua numbers, unless a name ends in `_ms` or `_min`. A wall-clock moment is Unix time in seconds, in a column or field ending in `ts`, with `utc_offset_min` beside it (minutes east of UTC, so UTC+2 is 120). The exceptions, without an offset, are `updated_ts` and the `created_ts` value in `meta`.
- **Two clocks, never mixed.** Every `t` argument is the *boot clock*: `time.to_s(time.boottime_or_realtime_coarse())`. KOReader's raw time values are fixed-point integers, so convert first. All durations come from `t`. The wall clock only fills `*ts` fields.
- **No pure module reads a clock**, logs, or opens a file.
- **NULL is `nil`.** A missing fact is NULL, never 0, "" or -1. Zero means "measured, and it was zero".
- **Flags are the numbers 0 and 1** in every row, never booleans: KOReader's SQLite wrapper refuses to bind a boolean. The result of `learning()` and the arguments `covered`, `learning` and `share_safe` are real booleans.
- **Enums** are the lower-case strings in `schema.enums`. SQLite does not check them. A writer never invents a value; a reader treats an unknown one as NULL.
- **Bad input never raises** in a pure module, with one exception: `constants`. Each section says what comes back instead. NaN and infinity count as missing. A negative number where only a positive one makes sense counts as 0.
- **Private data** never goes into a log line, an error text or a `value`: no titles, paths, looked-up words, selections or notes.
- **Modules are plain tables of functions**; objects come from `new()` or `open()`. No module changes a table it was given.

## Reading unit

Speed is counted in **units**: a word, or a character in a script written without spaces.

`units = words + cjk_chars`

- `words` and `cjk_chars` never overlap. Mixed text simply adds both. One NULL part counts as 0; if both are NULL, the units are NULL.
- 240 words a minute, 900 words a minute, 1,000 words and 2,000 words in the design all mean units.
- These hold **units**, despite their names: `total_words`, `word_offset`, `words_left`, `pace_s_per_word`, `words` in a TOC item, `words` in `classify.sittings` and in an observation, and every `words` argument of a model. `page_view.words` alone holds plain words.
- This rule is fixed, not tunable: sums in this unit are stored and can't be recomputed once a book is gone.
- `classify.units(counts)` is the only implementation. It takes a `page_view` row or the result of `textstats.count`.
- `cjk_chars` counts letters of Han, Hiragana, Katakana, Thai, Lao, Khmer, Myanmar and Tibetan. Korean uses spaces, so Hangul counts as words. The exact ranges are under `textstats`.

## Constants

`readingprofile_constants.lua` holds every *(tune)* number of the design and the working limits of stage 1.

- `constants.defaults`: the table. `constants.with(overrides)`: a full copy with some values changed. Reading or writing an unknown name is an error in both, and `with` also raises on an unknown name or a value that isn't a finite number.
- **How modules receive it:** as a last, optional argument named `C`. Inside, `C = C or constants.defaults`. Objects keep the table given to `new` or `open`. Never copy a constant into a file-level local: the replay tool could no longer change it.
- The values of the speed model that the design doesn't give are starting guesses. T7 may ask for other values, not other names.

| Constant | Value | Meaning |
|---|---|---|
| `SITTING_GAP_S` | 600 | Time away that ends a sitting |
| `PAUSE_CAP_MAX_S`, `PAUSE_CAP_FACTOR`, `PAUSE_CAP_FLOOR_FACTOR` | 300, 4, 2 | Pause cap: `max(2 × expected, min(300 s, 4 × expected))` |
| `LEARNING_SLOW_WPM` | 80 | Slowest reader the pause cap allows for while learning |
| `UNCERTAIN_MIN_S`, `UNCERTAIN_FACTOR` | 60, 3 | Uncertain page: `max(60 s, 3 × time still expected)` |
| `UNCERTAIN_WEIGHT` | 0.1 | What an uncertain page teaches, against 1 |
| `MAX_READING_WPM` | 900 | Words a minute; faster is flipping |
| `MAX_READING_CPM` | 2500 | The same for characters of scripts written without spaces. Higher, because Thai and its like count every letter, and people read around 860 letters a minute |
| `TURN_COST_S` | 1 | Fixed cost per page turn |
| `SLEEP_INPUT_GUARD_S` | 2 | Input this shortly before a sleep belongs to the sleep |
| `FIRST_SPEED_WPM`, `FIRST_SPEED_SD` | 240, 0.4 | Start of the first book ever, and its spread (log scale) |
| `NEW_BOOK_PRIOR_WORDS` | 2000 | Weight of the usual speed in a new book |
| `LEARNING_WORDS`, `LEARNING_TURNS` | 1000, 5 | End of "Learning your reading speed": both are needed |
| `SPEED_NOISE_SD`, `SPEED_NOISE_WORDS` | 0.35, 250 | Spread of one page of 250 units |
| `SPEED_DRIFT_SD` | 0.02 | Drift of the level per 1,000 units |
| `SPEED_OUTLIER_SD` | 2.5 | Beyond this, down-weight |
| `ODD_PAGE_SD` | 2.25 | Further off than this many deviations of the reader's own scatter, a page is odd: left open or skimmed |
| `ODD_SLOW_WORDS`, `ODD_FAST_WORDS` | 1000, 10000 | Units of odd pages in a row, slow or fast, before they teach anything; at twice as many they count in full |
| `RANGE_SD` | 1.55 | Half-width of the range, set so that it holds about 80% for the simulated readers; 1.28 would do if pages scattered independently |
| `LATENESS_RATE` | 0.03 | Share of each error that enters the running averages: lateness, scatter, change of pace |
| `ROUGH_RATIO`, `ROUGH_S` | 1.5, 900 | Beyond both the time is said roughly: `high_s / low_s`, and `high_s - low_s` |
| `UNKNOWN_RATIO` | 3 | Beyond this `high_s / low_s` there is no time, only `learning` |
| `FLUSH_EVERY_VIEWS`, `PERF_EVERY_VIEWS` | 20, 20 | Page views per flush, and per `perf` row |
| `BUFFER_MAX_ROWS` | 1000 | Rows kept while the database can't be written |
| `CLOCK_JUMP_S` | 60 | Wall clock against boot clock |
| `COUNT_BUDGET_MS`, `SLICE_MS` | 50, 50 | Counting one page; one slice of background work |
| `STOP_REST_S` | 600 | A good place to stop is only named if the chapter takes this long after it |
| `MAX_ERRORS` | 5 | Errors in a row before the recorder turns itself off |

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

### How the definitions become numbers

- **Page time** = `awake_s - covered_s`, at least 0. Every speed uses page time. Turn cost is not taken off here; the speed model does that.
- **Expected** = the clean time expected for the page, turn cost included: `m:expected_page_s(book_id, units)`. If the `expected_s` given to `classify` is nil, `classify` itself uses `units × 60 / FIRST_SPEED_WPM + TURN_COST_S`; callers just pass what they have.
- **Time still expected** = `max(0, expected - (awake_before_sleep_s - idle_before_sleep_s))`.
- **Pause cap** = `max(PAUSE_CAP_FLOOR_FACTOR × e, min(PAUSE_CAP_MAX_S, PAUSE_CAP_FACTOR × e))`. `e` is *expected*; while `learning`, it is at least `units × 60 / LEARNING_SLOW_WPM + TURN_COST_S`. Only the cap uses this larger value, not *time still expected*.
- **Away**, between two page views: from the end of one (`start_ts + total_s`) to the start of the next, negative counted as 0. Within a view: `longest_sleep_s`.
- **"No layout change on the way"** in *Read page*: `layout_changed = 0` on that view.
- **Progress** in the design (the furthest place read) is worked out from the rows. The column `progress` is something else: where the page **starts**, as a fraction of the document, 0 to 1. In page mode `(page - 1) / page_count`; in scroll mode the scroll position over the document height, in a PDF the pages above the top of the screen, with parts, over `page_count`.

## Schema, version 4

`readingprofile_schema.lua` is the source for names, order, types, enums and share-safe rules. Below is what the columns mean. *NULL* says when a column is empty; other columns are filled whenever KOReader gives the fact.

- **Ids** are positive integers, unique per install and never reused. `install_id` plus `id` identifies a row across devices.
- References (`book_id`, `layout_id`, `page_view_id`) are plain numbers without a SQLite constraint. After a crash, a `page_view_id` may point to a view that was never written: readers must accept that.
- **JSON columns** (`schema.json_columns`) are Lua tables in every row passed between modules, JSON text in SQLite, and plain JSON arrays or objects in the export. Only the store converts.
- **Untyped columns** (`value`) keep numbers as numbers and text as text.
- `schema.migrations[n]` is the list of SQL statements that takes version n to n + 1. Version 2 added `page_view.chapter_pages_left`; older rows have NULL there. Version 3 added `prediction.source`, `prediction.p_stop` and `book.imported`, and renamed `page_view.ink_grid`, always NULL until then, to `ink_summary`. Version 4 added `page_view.page_share`.
- No statement may contain a semicolon, not even in a comment: KOReader's wrapper splits there.

### `meta`

`key`, `value`. Keys: `schema_version`, `install_id` (32 random hex digits), `plugin_version`, `feature_version`, `created_ts`, `imported_ts` (when a saved copy took the place of what was here; missing otherwise), and `wal_failed` and `no_wal` where WAL was refused (see the store). The store keeps the plugin and feature versions current at every open.

### `book`

| Column | Meaning |
|---|---|
| `id` | |
| `md5` | KOReader's partial checksum. Required |
| `title`, `authors`, `series`, `keywords` | As KOReader gives them; several authors or keywords stay separated by newlines |
| `series_index` | Number in the series |
| `language` | As the book states it, e.g. `en-US` |
| `text_language` | The language the models use: first part only, lower case, from `language.of`. NULL if unknown |
| `format` | File extension, lower case |
| `cre_dom_version` | The current one; a change also gets a `book_event`, because positions depend on it. NULL for documents without reflow |
| `total_words` | Units outside hidden sections. NULL until counted |
| `main_end_xp` | Where the main text ends, detected. NULL in stage 1 |
| `user_end_xp` | The same, set by the reader. NULL until then |
| `first_seen_xp`, `first_seen_progress`, `first_seen_ts`, `first_seen_utc_offset_min` | Place and time when the plugin first saw the book. Never changed later |
| `file_mtime`, `file_size` | Of the book file; Unix seconds and bytes |
| `rating` | 1 to 5 stars. NULL without a rating |
| `imported` | 1: came from a saved copy, see the import. NULL: first seen on this device |

### `book_event`

`id`, `book_id`, `ts`, `utc_offset_min`, `kind`, `value`.

| `kind` | `value` |
|---|---|
| `open`, `close` | NULL |
| `status` | `reading`, `complete` or `abandoned`, written when it changes |
| `end_reached` | NULL. KOReader reported the end of the book |
| `dom_version` | The new `cre_dom_version`, when it differs from the one stored |
| `highlights`, `notes` | The book's count now, written on close if it differs from the last such row; a first count of 0 is not written |

### `toc_snapshot`

`id`, `book_id`, `ts`, `utc_offset_min`, `toc_hash`, `ignored_levels`, `items_json`.

- `items_json`: array of `{ depth, title, xp, page, words }` in book order. `xp` is absent in documents without reflow; `page` is KOReader's page at that moment. `words` is units from this item to the **next item of any depth**, or to the end, without hidden sections, so items add up. Absent until counted.
- `ignored_levels`: array of depths, ascending; `[]` when none.
- `toc_hash`: MD5 in hex, worked out by the recorder, of the ignored levels and every item's depth, title and `xp` (or `page` if there is no `xp`). `words` is not part of it. A new row only when it differs from the book's latest. A book without a TOC gets a row with `[]`.
- `words` are filled later in the same row, through `s:update`.

### `layout`

One row per distinct combination. `id`, then:

| Column | Meaning |
|---|---|
| `hash` | MD5 in hex of all columns after this one, in schema order, joined by the byte 0x1F; numbers as `%.14g`, NULL as an empty string. The store computes it. Made-up files may use any unique text |
| `font_face`, `font_size`, `font_weight` | KOReader's settings; the weight is `font_base_weight` |
| `word_spacing` | KOReader's pair as text, e.g. `95,75` |
| `hyphenation` | Name of the hyphenation dictionary, or `off` |
| `embedded_styles` | 1 if the book's own styles are used, else 0 |
| `line_spacing` | Percent |
| `margins` | `left,top,right,bottom` in KOReader's setting units |
| `view_mode` | `page` or `scroll` |
| `visible_pages` | 1 or 2 |
| `rotation` | KOReader's rotation mode, 0 to 3 |
| `screen_w`, `screen_h`, `dpi` | Pixels as currently rotated; dots per inch |
| `device_model` | KOReader's `Device.model` |

Columns that don't apply to a document (the font of a PDF) are NULL.

### `page_view`

One row per stay on a page, written when the page is left. "Page" is everything on screen: two pages in two-page mode.

**Place**

| Column | Meaning |
|---|---|
| `id` | Reserved with `s:new_id` when the view opens, because events refer to it |
| `book_id`, `layout_id` | The layout at the start of the view |
| `start_ts`, `utc_offset_min` | Wall clock when the page appeared |
| `page`, `page_count` | KOReader's numbers: first page on screen, whole document |
| `page_label` | The printed page. NULL if the book has none |
| `start_xp`, `end_xp` | First text on screen, and first text **after** it. `end_xp` is NULL at the end of the document; both are NULL without reflow |
| `progress` | See above |
| `word_offset` | Units before `start_xp`, without hidden sections. NULL until the book is counted |
| `chapter_pages_left` | Pages to the end of the chapter, 0 if it ends in view: `ReaderToc:getChapterPagesLeft(page, true)`. When it is NULL: [contracts-profile.md](contracts-profile.md#the-column) |
| `page_share` | Scroll mode: how much of this view was new on the screen, in pages, such as 0.5. 0: nothing that isn't in another view. NULL in page mode, where it is a page. Also NULL in scroll views from before version 4, which so count as whole pages. The last column of the table |

**Time**, all from the boot clock

| Column | Meaning |
|---|---|
| `total_s` | `awake_s + asleep_s`, always |
| `awake_s`, `asleep_s` | |
| `covered_s` | Awake time with something on top. Never more than `awake_s` |
| `sleep_count`, `longest_sleep_s` | 0 and NULL without a sleep |
| `idle_before_sleep_s` | The **longest** untouched stretch right before any sleep on this page. NULL without a sleep |
| `awake_before_sleep_s` | Awake time on the page up to that same sleep, the idle stretch included |
| `sleep_cause`, `wake_cause` | `button`, `cover`, `software` or `unknown`, of the **last** sleep. NULL without a sleep |
| `suspend_setting_s`, `charging_at_sleep` | At the last sleep: KOReader's auto-suspend time (0 = off), and 0 or 1. NULL without a sleep or if unknown |

The page keeps a summary. Each sleep on its own is in `reader_event`.

**Movement**

| Column | Meaning |
|---|---|
| `entered_by`, `left_by` | `forward`, `back`, `jump`, `open`, `close`, `sleep`, `rerender` |
| `turn_method` | How the turn that **ended** this view was made: `tap`, `swipe`, `key`, `auto`. NULL if KOReader doesn't show it, or the view didn't end by `forward`, `back` or `jump` |
| `touched` | 1 if there was input during the view, the one that turned the page included. 0 on a view left `forward` means an automatic turn, and then `pageview` itself writes `turn_method = auto` |
| `layout_changed` | 1 if the text was laid out again during the view, for any reason |

- `left_by` of a view equals `entered_by` of the next one, as long as the book stays open.
- `forward` and `back`: the page next to the last one, in reading order, skipping hidden sections. Any other page is a `jump`. `rerender`: same place, laid out again.
- `open` and `close`: the document. `left_by = sleep`: the view was closed while the device was asleep, with no wake. `entered_by = sleep` is reserved and not written in stage 1. A sleep and a wake on the same page do **not** split the view.

**Text counts**

- `counted`: 1 when the text was counted, 0 when counting was deferred. With 0, all counts from `textstats` are NULL. A page known to have no text is `counted = 1` with zeros.
- `words`, `chars`, `sentences`, `paragraphs`, `wl_hist`, `sl_hist`, `quotes`, `digits`, `punct`, `capitals`, `cjk_chars`, `uncommon_words`: from `textstats.count`, defined below.
- `images`, `tables`: how many are on the page. NULL if unknown. They come from the recorder, not from `textstats`.
- `ink_summary`: only for pages without a text layer: 20 bytes about the lines on the page, their number, height and gaps, never a picture of it. Always NULL: the module that was to fill it didn't earn its place (design.md, "The models"). Before version 3 there was `ink_grid`, which was never written.
- `feature_version`: `textstats.FEATURE_VERSION`, also when `counted` is 0.

### `reader_event`

`id`, `book_id`, `page_view_id` (both NULL when no page is open), `ts`, `utc_offset_min`, `kind`, `value`, `duration_s`, `idle_s`.

`ts` is when it began. `duration_s` is how long it stayed open, awake time only; NULL if it has no length or the end wasn't seen. A row that has a duration is added once that is known. `idle_s` is only for `sleep`.

| `kind` | `value` | `duration_s` |
|---|---|---|
| `dictionary`, `wikipedia`, `translate` | NULL. Never the word | open time |
| `highlight` | Length in characters | NULL |
| `note` | NULL. Never the text | open time of the editor |
| `bookmark` | 1 added, 0 removed | NULL |
| `menu_top`, `menu_bottom`, `toc`, `search`, `footnote`, `overlay` | NULL | open time |
| `link` | `internal` or `external` | NULL |
| `status_bar`, `night_mode`, `charging`, `wifi` | 1 on, 0 off | NULL |
| `frontlight` | KOReader's brightness level; 0 = off | NULL |
| `warmth` | KOReader's warmth, 0 to 100 | NULL |
| `battery` | Whole percent | NULL |
| `room_light` | As the device reports it | NULL |
| `sleep` | Cause; `idle_s` = seconds untouched before it | NULL |
| `wake` | Cause | seconds asleep; `ts` is the moment of waking |

- Surroundings are written once at open and then on change. `frontlight` and `warmth`: at open, at wake, at most once per page view. `room_light`: at open and wake only.
- A menu, dictionary or other window left open until the device sleeps counts as untouched time too, so such a page may be `uncertain`. That is accepted.
- A link that opens a footnote popup is a `footnote` only. `overlay` is anything on top without its own kind.
- The `sleep` row is written at suspend, before the flush, so it survives a battery that dies during the sleep.

### `coverage`

`id`, `ts`, `utc_offset_min`, `kind`, `value`.

| `kind` | `value` |
|---|---|
| `app_start`, `app_stop`, `plugin_on`, `plugin_off` | NULL |
| `recorder_error` | A short fixed code for the place, such as `flush`, `count_page`, `corrupt_file` or `rows_dropped`. Never the raw error message, which can hold a path |
| `clock_jump` | Seconds the wall clock moved against the boot clock; positive = forward |

Bringing back a copy that is at least a day old writes a `plugin_off` with the moment it was made, so that the days since then count as not recorded.

### `prediction`

| Column | Meaning |
|---|---|
| `id`, `ts`, `utc_offset_min`, `book_id`, `page_view_id` | When and where it was shown |
| `kind` | `chapter_eta`: our line changed. `koreader_chapter`: KOReader's estimate at a chapter start. `stop`: a good place to stop was named, one row for each place in a layout |
| `model_version` | The model's `VERSION`, e.g. `speed-2` |
| `weights_version` | Of the model file in use. NULL when none was used: the built-in values |
| `target_xp` | The end that is predicted. NULL = end of the document, or no reflow |
| `words_left`, `pages_left` | Units and page turns to that end, the page in view included (KOReader's own number leaves it out) |
| `pace_s_per_word` | `mid_s / words_left` |
| `low_s`, `mid_s`, `high_s` | From `m:predict`, minus the time already spent on the page. That is 0 at a page turn, not after a wake |
| `sitting_elapsed_s`, `usual_sitting_s` | Awake time in the current sitting, the current view included; after a sleep on a page it starts again at the wake. `usual_sitting_s` is NULL |
| `shown_key` | `learning`, `left`, `last_page`, `none`; for `stop`: `left`, or `here` if it is on the page in view. Versions before also wrote `ends_at`, `short`, `long_ends_at`, `long_left` |
| `shown_value` | `minutes` for `left`. In old rows also for `long_left` and `short`, and a clock time for `ends_at` and `long_ends_at`. Else NULL |
| `shown_text` | The exact text, translated. NULL if none |
| `visible` | 1 if the text was on screen and not cut, else 0 |
| `koreader_avg_time`, `koreader_pages_left` | Seconds per page and pages left. Only for `koreader_chapter`, where our own estimate columns are filled too if there is one; the `shown_*` columns are NULL there |
| `source` | `NAME` of the model whose estimate was shown, e.g. `speed`. NULL in rows from before version 3 |
| `p_stop` | The chance, 0 to 1, that the sitting ends before the chapter does. NULL: nobody said. It is only written down, never shown |

### `perf`

`id`, `ts`, `utc_offset_min`, `kind`, `value_ms` (the median), `worst_ms`, `value`.

| `kind` | `value_ms`, `worst_ms` | `value` |
|---|---|---|
| `count_page`, `flush` | yes | NULL |
| `flush_durable` | yes | NULL. The flushes that wait for the disk, apart from the plain ones |
| `model_update` | yes | The model's `NAME`; one row per model |
| `count_chapter` | time in total, longest slice | units counted |
| `db_bytes` | NULL | bytes, once a day |
| `versions` | NULL | text, on change: `koreader=…,firmware=…,plugin=…` |

At most one row of `count_page`, of `flush`, of `flush_durable` and of each `model_update` per `PERF_EVERY_VIEWS` page views.

### `model_state`

`key`, `model_version`, `weights_version`, `json`, `updated_ts`. The key of a model is its `NAME`. `model_version` and `weights_version` repeat what is inside the state, so the two can be read without decoding it; `weights_version` is NULL for the built-in values. States that don't belong to a model have NULL in both. Not exported.

## Export: JSON Lines, format 1

- UTF-8, one object per line, each line ended by `\n`, no byte order mark. Written in chunks.
- **Header**, line 1: `type` = `header`, `format` = 1, `schema` = 4, `install_id`, `plugin_version`, `exported_ts`, `share_safe` (a real `true` or `false`), `rows` = `{ [table] = how many follow }`: without it nobody would notice a file that was cut off after a whole line. Older and made-up files may lack it. Made-up files add `truth`. Readers ignore header fields they don't know, and refuse a `format` above 1.
- **`truth`** in made-up files: `{ reader = <kind>, clean_wpm = <units a minute> }` and any further fields named after what they hold. A page read without any disturbance lasts `units × 60 / clean_wpm + TURN_COST_S` on average.
- **Rows:** `type` is the table name, the other keys are its columns. Tables in the order of `schema.export_order`, rows by `id`.
- **NULL columns are left out.** A missing key means NULL, and a reader treats an explicit `null` the same way. So a decoded row equals the row that was given to `s:add`, plus `id` and `type`.
- `meta` and `model_state` are not exported.

**Share-safe.** `schema.share_safe` gives a rule for **every** column. A column without one is left out, so a new column can't leak by being forgotten.

| Rule | Result |
|---|---|
| `keep` | As it is |
| `drop` | The column is left out |
| `hash` | MD5 in hex of a salt followed by the value. The salt is 16 random bytes, new for every export and never stored |
| `day` | Midnight that began the local day, written as if it were UTC: `floor((ts + 60 × offset) / 86400) × 86400`, with the offset of the same row (for `book.first_seen_ts`: `first_seen_utc_offset_min`) |
| `round` | Rounded to 2 decimals. An exact fraction would give the page count back |

In the header, `install_id` is hashed with the same salt and `exported_ts` follows `day`. Every column that holds a position, a page number or a count of text is dropped, and so are the chapter list, whose shape alone can name a book, and `pace_s_per_word`, which would give `words_left` back. Also dropped: the file date and size, the UTC offset, the shown text, `coverage.value` and `perf.value`. The two progress columns are rounded. What remains can still hint at a book's length, because there is one row per page view.

## Model files, format 1

Trained weights and starting values, separate from the code. `readingprofile_models.lua` reads them. One is shipped, for `stops`; the plugin works without any.

**Data only.** A file is never passed to `load`, `loadstring`, `loadfile`, `dofile` or `require`, and never turned into code or a format string. It is read as bytes, in this order:

| Part | Content |
|---|---|
| Line 1 | `RPMODEL 1 <checksum>` and `\n`. `1` is the format. The checksum is SHA-256, 64 lower-case hex digits |
| Line 2 | The header: one JSON object, read with `jsonl.decode`, and `\n` |
| The rest | The tensors' numbers, back to back in the order of the header, nothing between or after |

**The checksum covers every byte after the first line break**, to the end of the file: header and tensors. It is checked before the header is parsed. It finds damage; it is not a signature and doesn't prove who made the file.

**Header.** All fields are required unless marked. Unknown fields are ignored.

| Field | |
|---|---|
| `format` | 1, the same as in line 1 |
| `model` | The `NAME` of the module it is for: `[a-z][a-z0-9_]*`, at most 32 characters |
| `weights_version` | Integer from 1 to 2^53 - 1. Higher is newer. Never reused for different content |
| `feature_version` | The `textstats.FEATURE_VERSION` it was made with |
| `languages` | Array of language codes, first part only, lower case (`en`), or `["*"]` for all; `*` stands alone. At least one |
| `credits` | Array of texts: training data and authors, as their licences ask. May be `[]` if no data was used |
| `licence` | SPDX identifier of the file's own licence |
| `params` | Object, name = finite number. May be empty, also written as `[]`. Of a name that is there twice the last one counts |
| `tensors` | Array of `{ name, dtype, shape, scale }`. May be empty. `dtype` is `f32` (little-endian) or `i8` (signed bytes). `scale` is required for `i8`, a finite number above 0, and not allowed for `f32`: the value is number × scale. `shape` is an array of 1 to 4 positive integers, last one fastest |
| `created` | Optional, `YYYY-MM-DD`. For people only |

Names of params and tensors follow the rule for `model`, with at most 64 characters, and are unique in their list.

**Limits**, checked before the memory is used. A file beyond any of them is refused.

| | |
|---|---|
| Whole file | 1 MiB |
| Header line | 16 KiB |
| Params, tensors | 256, 64 |
| Numbers in all tensors | 1,000,000 |

**A file is usable** only if all of this holds: size and format are right; the checksum matches; the header is complete and valid; the tensors fill the rest of the file exactly; every number is finite; `feature_version` equals `textstats.FEATURE_VERSION`; and the model's own `check` accepts it. **The plugin version is never looked at**, and the file doesn't hold one. Any other file is ignored, and the one in use stays.

- If a model changes so that its old weights no longer fit, and names and shapes don't show it, the model gets a new `NAME`.
- Languages don't make a file unusable. They say for which books it may be used: a book in another language, or without one, gets the built-in values unless the file says `*`. That choice is the caller's.
- Of several usable files for one model, the highest `weights_version` is the candidate; at the same version, the one shipped with the plugin. Whether a candidate is then used is decided by the trial on the reader's history.
- The file name has no meaning. By custom it is `<model>-<weights_version>.rpmodel`.

**`params`, the Lua table** that the loader makes and every model takes:

```lua
{ model = "speed", weights_version = 3, feature_version = 1, languages = { "*" },
  params = { [name] = number },
  credits = { "..." }, licence = "CC-BY-SA-4.0",
  tensors = { [name] = { shape = { 64, 8 }, data = d, scale = nil } } }   -- d[0] .. d[n-1], row by row
```

`data` is indexed from 0 and may be an FFI array.

**Where they lie:** `models/` in the plugin's folder, and `readingprofile/models/` in KOReader's data folder for the reader's own. The plugin makes neither. Files for `stops` lie in `text/` inside of both. They have nothing to do with the reader, so the shelf and the trial below aren't for them: `readingprofile_ahead.lua` reads them once per run, when the first English book asks, and takes the highest `weights_version` that fits.

**From a new file to one in use.** The recorder looks at both folders when it opens the history. New files are checked, and then tried, a slice at a time, while a book is open and nothing else is left to do. `readingprofile_trial.lua` reads the saved history with the values in use and with the new ones. One reader's history can't tell files apart that differ by 1 or 2%, so the new one is taken unless its loss is more than 2% higher. That isn't "better", and is never called so. So that 2% can't add up from file to file, it must also be within 2% of a base that stays: for a file of the reader's own the shipped one, unless that was worse here, else the built-in values; for a shipped one the built-in values. The base reads the history beside the other two, unless it is the one in use. Its panel has learned every page by then and goes on from there. A trial that a restart cuts off begins anew.

**While the files in use are read** (a few slices at the start) there is no model: the line waits, pages are recorded, and are learned from afterwards. The values in the code never stand in, because the state belongs to the weights and would be thrown away.

**`model_state.models`** is the loader's: names, sizes, times and checksums of the files in both folders, and the results of the trials. Nothing about books. Not exported. Not written as long as there is no file.

### The shape of every model module

```lua
model.NAME                                     -- string, the name used in files, tables and reports
model.VERSION                                  -- string, "<NAME>-<n>"; raised when the code or the state changes meaning
model.check(params) -> true | nil, err         -- are these weights for this code? never raises
model.new(state, params, C) -> m, discarded    -- each argument may be nil
m:update(obs)
m:predict(...) -> result
m:state() -> table                             -- JSON-safe
```

- **`params` nil means built-in values**, and those alone must give a working model. `check` refuses an unknown or missing name, a wrong shape, and a value outside what the model can use. `new` with params that `check` refuses uses the built-in values, as if they were nil.
- **The weights never change on the device.** What is learned about the reader lives only in the state. A state never contains a copy of the weights.
- **The state belongs to one model version and one weights version.** It holds `model_version` (= `VERSION`) and `weights_version` (absent for the built-in values). `new` compares both with its own. If either differs, or the state is damaged, it is thrown away: the model starts fresh and `discarded` is true. Otherwise `discarded` is false, also when `state` is nil.
- **After `discarded`, the caller relearns** from the saved history: `s:rows("page_view", ...)` in slices, `classify.observation`, `m:update`. Rows come by `id`, which on one device is the order they were read in. New pages read meanwhile are only stored, and relearning goes on until it has reached them. Until that is done nothing is shown from this model, and `learning` is not shown either, because this is not the first book. The old state is overwritten only when the relearned one is complete, so a restart in between simply begins again.
- `predict` has its own arguments per kind of model. A model for the chapter time uses those of `speedmodel`; that is what the replay tool calls.
- Rule-based modules without weights (`classify`, `eta`, `pageview`) are not models and don't have this shape.

## Modules

### `readingprofile_textstats.lua`

```lua
textstats.FEATURE_VERSION                 -- integer, 1; raised when any count changes meaning
textstats.count(text, lang, visit) -> counts   -- lang optional: the book's language, any form. visit: only for tools/wordlist.lua
textstats.set_common_words(lang, set)     -- set = { [word] = true }, in the spelling of step 2 below; nil, or anything but a table, removes it
```

`counts` always has every field below; only `uncommon_words` can be nil. `nil`, a non-string or "" gives zeros. A byte that isn't valid UTF-8 is treated as a space.

Every code point has one class, the first that fits:

1. **Space:** U+0000–0020, 007F–00A0, 1680, 2000–200A, 2028, 2029, 202F, 205F, 3000. Controls are in here.
2. **Invisible:** U+00AD, 061C, 200B–200F, 202A–202E, 2060–206F, FE00–FE0F, FEFF, E0100–E01EF. Ignored everywhere: they neither count nor split a word.
3. **Quote:** `"` `“` `”` `„` `‟` `«` `»` `‹` `›` `「` `」` `『` `』` `'` `‘` `’` `‚`.
4. **Punctuation:** other ASCII punctuation (all of it, `$` and `+` included), `¡` `§` `¿` `·`, U+2010–2027, 2030–205E, `،` `؛` `؟` `۔` `।` `॥`, Hebrew U+05BE, 05C0, 05C3, 05C6; U+2E00–2E7F, 3001–3003, 3008–3011, 3014–301F, 30FB, FE10–FE1F, FE30–FE6F, FF01–FF0F, FF1A–FF20, FF3B–FF40, FF5B–FF65.
5. **Symbol:** the rest of U+00A1–00BF except `ª` `µ` `º`; U+00D7, 00F7, 2070–2BFF, 3004, 3006, 3012–3013, 3020–3040, 3200–33FF, E000–F8FF, FFE0–FFEE, FFFC–FFFD, 1F000–1FAFF.
6. **Letter without spaces** (`cjk_chars`): Thai U+0E01–0E30, 0E32–0E33, 0E40–0E46; Lao 0E81–0EB0, 0EB2–0EB3, 0EBD, 0EC0–0EC6, 0EDC–0EDF; Tibetan 0F40–0F6C; Myanmar 1000–102A, 103F, 1050–1055; Khmer 1780–17B3; 3005, 3007; kana 3041–3096, 30A1–30FA, 309D–309F, 30FC–30FF, 31F0–31FF, FF66–FF9D; Han 3400–4DBF, 4E00–9FFF, F900–FAFF, 20000–323AF.
7. **Mark of those scripts:** everything else in U+0E00–0FFF, 1000–109F and 1780–17FF, and the kana voice marks U+3099–309C and FF9E–FF9F. Counts in `chars` only, and doesn't split anything.
8. **Digit:** 0–9, U+0660–0669, 06F0–06F9, 0966–096F, FF10–FF19.
9. **Combining mark:** the marks of the Latin, Greek, Cyrillic, Hebrew, Arabic and Devanagari blocks; the exact ranges are in the module. The vowel signs of other Indian scripts count as letters: word counts are right, word lengths too high.
10. **Letter:** everything else.

In a book in Greek (`lang` is `el`), three characters have another class: `;` and U+037E (the Greek question mark) are punctuation that ends a sentence like `?`, and U+0387 (the Greek semicolon) is punctuation. Elsewhere `;` is punctuation that ends nothing, and the other two are letters.

The counts:

- `words`: a word is a longest run of letters, digits and combining marks. A run without a letter or digit isn't a word. An apostrophe (`'` or U+2019) or hyphen (`-`, U+05BE, U+2010, U+2011) between two of them belongs to the word, and so does `.` or `,` between two digits: these are *joiners*. So `don't`, `well-known` and `1,000.5` are one word each. A letter without spaces ends a word and is never part of one.
- `cjk_chars`: letters without spaces.
- `chars`: every code point that isn't a space or invisible.
- `wl_hist`: 16 numbers. A word's length is its letters and digits. Bucket 1 to 15 = that length, bucket 16 = 16 or more. Adds up to `words`.
- `sentences`: a sentence ends at `.` `!` `?` `…` `؟` `۔` if a space or the end of the text follows (skipped in between: closing brackets, every quote except the ones that only open (U+201A, 201E, 201F, 300C, 300E), and footnote numbers, which are digits in square brackets or superscript digits), always at `।` `。` `！` `？`, Khmer U+17D4–17D5, Myanmar U+104B and Tibetan U+0F0D–0F0E, at a paragraph end, and at the end of the text. A piece without a unit isn't a sentence. Abbreviations such as "Mr." are not handled; that is accepted.
- `sl_hist`: 8 numbers, sentence length in words plus `cjk_chars`: 1–5, 6–10, 11–15, 16–20, 21–30, 31–40, 41–60, 61 and more. Adds up to `sentences`.
- `paragraphs`: blocks between line breaks (one or more `\n`) that hold at least one word or letter without spaces.
- `quotes`, `punct`: code points of those classes, joiners excluded. `digits`: code points of that class.
- `capitals`: A–Z, U+00C0–00DE except 00D7, Greek U+0391–03A9, Cyrillic U+0400–042F. Other alphabets are not counted.

**Common words.** `lang` is matched by its first part in lower case (`en-US` → `en`), here and in `set_common_words`. Without a `lang`, or a list for it, `uncommon_words` is nil. Otherwise it is the number of words **not** in the list, after these steps:

1. Skip words that contain a digit, and words that start with a capital but not a sentence (mostly names). In German, nouns have a capital too, so there only words with a digit are skipped. Outside English, these capitals mark a name as well, though they aren't in `capitals`: those of U+0100–017F, `Ș` `Ț`, Greek ones with accents, and `Ґ`. Outside English and Ukrainian, so does a capital right after an apostrophe (`l'Europe`).
2. Write the word in one way:
   - All languages: lower the case of A–Z, U+00C0–00DE, Greek U+0391–03A9 and Cyrillic U+0400–042F, write U+2019 as `'` and U+2010 and U+2011 as `-`, and drop a final `'s`.
   - All but English: lower the case of the other capitals of step 1, too. Put a letter and its loose accents (U+0300–036F) together as one character; an accent without such a character is dropped.
   - Turkish: `I` becomes `ı`, `İ` becomes `i`. Greek: no accents or breathings, and `ς` becomes `σ`. Russian: `ё` becomes `е`. Hindi: no nukta. Ukrainian: U+02BC becomes `'`.
3. A word with a hyphen is common if it is in the list, or if all its parts are. The same goes for a word with an apostrophe (`l'homme`), except in English and Ukrainian, where the apostrophe belongs to the word.

`visit(parts, capital, first_in_sentence, first, last)` is called for every word without a digit, also without a list. `parts`: the word in the spelling of step 2, split as in step 3. `capital`: it starts with a capital that can mark a name (step 1). `first`, `last`: its bytes in `text`. It changes no count.

Accepted limits: the number in `[12]` still counts as a word; `[1,2]` hides the sentence end; speech such as "Go!" he said counts as two sentences.

The lists are `data/common_words_<lang>.txt`, for 19 languages: one word per line in the spelling of step 2, sorted; lines starting with `#` are comments, and there can be more than one ([sources](wordlist.md)). Norwegian is `nb`. The recorder loads a list once, when a book in that language is first opened. A missing file just means no list.

There is no stemming: the list holds the inflected forms. Letters without spaces are never in this count.

### `readingprofile_language.lua`

```lua
language.of(stated, text) -> lang|nil     -- text: a page of the book, or nil
```

Gives the first part of the stated language in lower case (`en-US` → `en`, three-letter codes such as `eng` and `hin` to their two-letter form). If most letters of `text` are in a script that this language isn't written in, or nothing is stated, the script decides: Devanagari `hi`, Hangul `ko`, kana `ja`, Han without kana `zh`, Greek `el`, Hebrew `he`, Arabic `ar`, Cyrillic `ru`, Thai `th`, and so on for scripts with one main language. Latin text without a stated language, or with a stated language of another script, gives nil. A text with under 50 letters decides nothing.

### `readingprofile_pageview.lua`

Measures, and decides nothing. One object follows one open document.

```lua
pv = pageview.new(C)
pv:open(page, t) -> row|nil            -- a row only if a view was still open
pv:input(t, covered)
pv:cover(t, covered)
pv:suspend(t, info) -> { cause, idle_s }|nil
pv:resume(t, cause) -> { cause, asleep_s }|nil
pv:layout_changed(t)
pv:update(fields)
pv:elapsed(t) -> { awake_s, since_wake }|nil
pv:turn(page, t, turn_method) -> row|nil
pv:close(t, left_by) -> row|nil        -- left_by defaults to "close"
```

`page` describes the page that appears:

| Field | |
|---|---|
| `id`, `book_id`, `layout_id`, `start_ts`, `utc_offset_min`, `page`, `page_count`, `page_label`, `start_xp`, `end_xp`, `progress`, `word_offset`, `images`, `tables`, `ink_summary`, `feature_version`, `chapter_pages_left` | Copied to the row unchanged |
| `entered_by` | Also becomes `left_by` of the view that ends |
| `stats` | The result of `textstats.count`, copied into the count columns, `counted = 1`. nil: `counted = 0` |

`info` = `{ cause, suspend_setting_s, charging }`, with `charging` a boolean, 0/1 or nil. A missing or unknown cause becomes `unknown`.

A **row** is a new table whose keys are all `page_view` columns, NULLs absent.

- **Time.** Every call with a `t` adds `max(0, t - previous t)` to awake or asleep time and then remembers `t`. A clock that runs backwards costs one interval and never gives a negative duration.
- **`input`** runs *before* KOReader handles the input, because that is when its hook fires. So `covered` describes the time **since the previous call**, which is added to `covered_s` if it is true. It is also the state for the time that follows, until the next `input` or `cover`.
- **`cover`** corrects that state once the input has been handled: call it with whether something is on top now. The time before it is counted by the old state. It is not input: `touched` and idle time stay.
- `turn`, `suspend`, `layout_changed` and `close` count the time before them by the current state. The state survives a sleep; a new page starts uncovered.
- **Sleep and its own input.** On several devices KOReader fires the input hook just before the sleep itself. So at `suspend`, input from the last `SLEEP_INPUT_GUARD_S` seconds is taken back: it doesn't set `touched`, and idle time runs on through it. `idle_s` is awake time since the latest of: the last input before those seconds, the start of the view, the last wake.
- **While asleep,** `input` and `cover` change nothing but the clock, `suspend` is ignored (nil), `update` and `layout_changed` work.
- `resume` without a sleep is ignored (nil).
- `turn` or `open` while asleep: the time counts as asleep, `wake_cause = unknown`. `close` while asleep: the same, but `wake_cause` is NULL and `left_by = sleep`, whatever was asked for.
- **`layout_changed`** only sets the flag. The recorder calls it as soon as it knows, then `turn` with `entered_by = rerender` when the new layout is on screen. The new view starts with the flag at 0.
- **`update`** fills in facts about the open view that came later: `stats`, `images`, `tables`, `ink_summary`, `page_label`, `word_offset`. Other fields are ignored.
- **`elapsed`** only looks: it changes nothing, not even the remembered `t`. `awake_s` is awake time in the open view so far. After a sleep longer than `SITTING_GAP_S` it counts from that wake instead, and `since_wake` is `true`; else `false`.
- `turn` without an open view acts as `open`. Every other call without an open view does nothing and returns nil.

### `readingprofile_classify.lua`

```lua
classify.units(counts) -> units|nil
classify.page(row, expected_s, C, learning) -> { kind, weight }
classify.observation(row, expected_s, C, learning) -> obs|nil
classify.sittings(rows, gap_s, C) -> { { first, last, start_ts, awake_s, words } ... }
```

Results are tables with named fields: `{ kind = "read", weight = 1 }`.

`learning` is the model's `m:learning()` from before the page, nil for a model without it.

**`page`**: the first rule that fits wins.

| # | Rule | `kind` | `weight` |
|---|---|---|---|
| 1 | The row is not a table or lacks `awake_s`, or `layout_changed = 1` | `dropped` | 0 |
| 2 | `touched = 0` and `left_by = forward` | `auto` | 0 |
| 3 | `entered_by` is not `forward` or `open`, or `left_by` is not `forward` | `dropped` | 0 |
| 4 | `counted` is not 1 | `dropped` | 0 |
| 5 | units = 0 | `nontext` | 0 |
| 6 | page time is 0 or below `classify.fastest_s(row, C)` = `60 × (words / MAX_READING_WPM + cjk_chars / MAX_READING_CPM)` | `flip` | 0 |
| 7 | `idle_before_sleep_s` above `max(UNCERTAIN_MIN_S, UNCERTAIN_FACTOR × time still expected)` | `uncertain` | `UNCERTAIN_WEIGHT`, or 0 if page time is above the pause cap |
| 8 | page time above the pause cap | `pause` | 0 |
| 9 | otherwise | `read` | 1 |

**`observation`** is what a speed model learns from, for the device and the replay tool alike. It is nil unless the kind is `read`, `uncertain` or `pause`.

| Field | |
|---|---|
| `book_id`, `kind`, `weight` | `weight` is for clean speed |
| `words` | Units |
| `clean_s` | Page time, turn cost included. nil if page time is above the pause cap, whatever the kind |
| `session_s` | `min(awake_s + asleep_s, pause cap)`, turn cost included. Menus and short sleeps count, since the chapter line gives a time on the wall. `asleep_s` is left out if one sleep was longer than `SITTING_GAP_S`: that ended the sitting. Never below `clean_s` |
| `session_weight` | 1 for `read` and `pause`, `UNCERTAIN_WEIGHT` for `uncertain` |

`uncertain` comes before `pause` on purpose: otherwise a page left until the device slept would count as an ordinary pause and slow the session pace at full weight. Example: 75 s expected, 10 s awake, then 480 s untouched, then sleep. Time still expected is 65 s, so the limit is 195 s and the page is `uncertain`. Page time, 490 s, is above the cap of 300 s: `weight = 0`, `clean_s = nil`, `session_s = 300`, `session_weight = 0.1`.

**`sittings`** takes rows of any books in time order. `gap_s` defaults to `SITTING_GAP_S`. A new sitting starts when the time away is **more than** `gap_s`. A sleep longer than that inside a view ends the sitting too: that view belongs to the sitting it began in, and the next view starts a new one. `first` and `last` are positions in `rows`; `start_ts` is that of the first; `awake_s` is the plain sum, without a cap; `words` is units. No rows: an empty list. `covered_s` above `gap_s`, such as a clock left on screen for a night, does the same, and doesn't count in the sitting's `awake_s`.

### `readingprofile_speedmodel.lua`

A model module as described above. `NAME` = `speed`, `VERSION` = `speed-2`.

```lua
m, discarded = speedmodel.new(state, params, C)
m:update(obs)
m:predict(book_id, words, pages) -> { mid_s, low_s, high_s }
m:set_language(book_id, lang)               -- before the book's first use; lang = book.text_language or nil
m:expected_page_s(book_id, words) -> seconds
m:clean_wpm(book_id) -> wpm, low, high
m:learning(book_id) -> boolean
m:state() -> table
```

- **Params:** a file for this model gives exactly these, and no tensors: `first_speed_wpm`, `first_speed_sd`, `new_book_prior_words`, `speed_noise_sd`, `speed_noise_words`, `speed_drift_sd`, `speed_outlier_sd`, `range_sd`, `lateness_rate`. Each replaces the constant of the same name; all must be above 0, `lateness_rate` and `speed_noise_sd` at most 1. Without params the values come from `C`. `TURN_COST_S` and the learning limits always come from `C`, as other modules share them.
- `predict` gives session pace plus `pages × TURN_COST_S` (`pages` defaults to 0), with the learned lateness included. `0 <= low_s <= mid_s <= high_s`.
- `expected_page_s` gives clean pace for one page plus one `TURN_COST_S`. It is the `expected_s` of `classify`, taken **before** the page updates the model.
- The model takes `TURN_COST_S` off `clean_s` and `session_s` itself, but never more than nine tenths of the value.
- **Odd pages** teach the speed nothing until enough of them came in a row in one book, all slow or all fast (`ODD_SLOW_WORDS`, `ODD_FAST_WORDS`; a page counts as at most `SPEED_NOISE_WORDS`). Then the book takes their pace, or a much harder book would never be learned. A page that isn't odd takes two back. Odd = more than `ODD_PAGE_SD` deviations of the reader's own scatter from the book's pace *and* the usual one, and at first also from a typical reader's. Pages over the pause cap go by the same rule, at reduced weight, as "at least this slow". While odd pages wait, `low_s` or `high_s` reaches toward their pace. For the lateness a row of them is one interruption.
- An unknown or nil `book_id` gives the reader's usual speed. `clean_wpm` is in units a minute.
- **One usual speed per language.** `set_language` says which one a book belongs to; books without a language share one of their own. A book read in one language never moves the usual speed, or the learning, of another. The state keeps the language of each book, so the call may be repeated freely; a changed language moves the book to the other group.
- **Start of a language:** its typical speed, from the table in the module (`FIRST_SPEED_WPM` if it isn't there), moved partway toward the reader's ratio to typical in the languages already learned. A model file may set typical speeds with optional params `first_speed_wpm_<lang>`.
- `learning(book_id)` is true until observations of kind `read` in the book's language add up to `LEARNING_WORDS` units in at least `LEARNING_TURNS` pages, over all books in that language. Once false it stays false, also through `state()`. Everywhere in this file, `m:learning()` means this call with the page's book.
- Words nil or 0 in `predict` give zeros, whatever `pages` is. Zeros mean "no estimate": the caller passes `mid_s = nil` on to `eta`. Pages without text (`nontext`) are the business of `readingprofile_pagetime.lua`.
- `update(nil)` and unusable observations change nothing.
- `state()` holds only numbers, strings, booleans and tables of them, plus `model_version` and `weights_version`. **Keys are strings or 1..n**: use `tostring(book_id)`, as JSON has no number keys.

### `readingprofile_panel.lua`

All models behind one door; the recorder knows no other. Its header has the calls. It holds the speed model, whose time it doesn't change, the ranges, the page time, and the session end.

- `panel.KEYS` are the rows of `model_state` that are made from the pages. The recorder deletes `recorder.LEARNED`, the same and the tally, with every book.
- **`upto`** in the state is the id of the last page view learned. Rows with a higher id at the start are learned then: the model had failed, or KOReader ended before its files were read. A state from before the panel has none, and counts as complete.
- **A page that raises** ends the model for this run, as always; its state in the file stays. The page's id goes into `passed_over`, for this version of the speed model, so that it costs that page and not every start.
- **The ranges** change `low_s` and `high_s` of `all` and `rest`, never `mid_s`. Their state, the open questions included, is `ranges` in the panel's own state, so both always know the same pages. They are judged on what the speed model said at the time: a state without them, as from before they existed, means that everything is learned again, once. If they raise, the speed model's own range is used until KOReader starts again; then all is learned again. If that breaks them, too (`ranges_broke` = 2), they start from nothing at the next start, and nobody waits.
- `prediction.source` is the `NAME` of the member whose guess is shown: `pagetime` if no page left has text, else `speed`. `words_left` is 0 then, and `pace_s_per_word` NULL whenever pages without text are in the time.
- **Pages without text** (`left.blank`) take the page time, the others the speed model's; both times and their ranges are added up. A quarter of the chapter or less has no say in whether its time is still being learned; plates that are so few count only once their time is known.
- **Sittings** are told apart by the rule of `classify.sittings`, row by row. The open one is in the panel's state. If only the session end has to learn again, that is done apart (`needs_sittings`), and the line doesn't wait.
- **Members besides speed** may be missing or raise: they are left out until KOReader starts again, `p.off` says why, the log has one line, and no time changes.
- A member that needs a model file goes into `panel.takes_files`.

### `readingprofile_pagetime.lua`

How long pages without text take in one book: the mean of its last 20, each held within a third and 2.5 times their median, and at most 15 minutes. In scroll mode parts are put together until they make a page. `NAME` = `pagetime`, `VERSION` = `pagetime-1`. No params.

- `learn(row)` → true for a page view of kind `nontext` without `start_xp`, so never in an e-book: the caller gives it to no other model. Under 3 seconds, or asleep on the page: nothing is learned. With `page_share` the seconds are those that a whole page would take at that rate, so half a page in 2 seconds counts as a page in 4.
- `predict(book_id, pages)` → `{ mid_s, low_s, high_s }`, `learning` (fewer than five pages known).
- Its state is `pagetime` in the panel's own. Without one everything is learned again, once; if it raised, it begins with nothing.
- **Weak spots:** a book with many blank leaves between its pages (they aren't counted, but are among those left: too late), several pages in a row left open for minutes, and an uneven book. Meant to hold 80 %, the range held 75 to 83 % on the scans it was tuned on and 57 to 72 % on eight others.
- A PDF whose first pages have no text and are slow to ask (`COUNT_BUDGET_MS`) counts as a scan throughout; comic files are never asked, nor is a DjVu: broken text in one makes KOReader fail with a later page. So does a PDF with fewer than 35 words, or twice as many letters of a script without spaces, on most of nine places in its middle, a few stray words: asked one after the other each time it is opened, before anything is counted. Three that are slow and have no text at all are enough.

### `readingprofile_ranges.lua`

Makes "80 % sure" true for this reader: a factor for each end of the range, separately for about 5, 15, 30 and 60 minutes ahead. `NAME` = `ranges`, `VERSION` = `ranges-1`. No params; its header says how it learns.

- `fit(mid_s, low_s, high_s)` → `low_s`, `high_s`. What isn't a range comes back as it was.
- `learn(row, units, pace, answer)`: every finished page view, by id, **before** any model has learned from it. `units` = those of the observation, nil if the page wasn't read.
- **What it holds, and what it doesn't.** The gate was: 80 % ± 5 at each length, for every kind of made-up reader. Over all readers it was met (people2/test, scored once: 79, 79, 79 and 81 % at 5, 15, 30 and 60 minutes). **By kind it was missed, and most clearly for two:**

| Truth in range, before → now | 5 min | 15 | 30 | 60 |
|---|---|---|---|---|
| Students (3 readers) | 75 → 75 % | 66 → **70 %** | 58 → **64 %** | 73 → 81 % |
| Young readers (1) | 76 → 78 % | 68 → **73 %** | 62 → 77 % | 39 → **58 %** |

  So for students the range is 5 and 12 points short at 15 and 30 minutes, for the young reader 2 and 17 points at 15 and 60. Also outside: other scripts 86 and 89 % at 30 and 60 minutes, bilingual readers 88 % at 60: too careful. The range is up to 15 % wider for students and up to 30 % for the young reader; the limit was 15 %. It is in use all the same, by decision, because nearly every kind came nearer to 80 %.
- At 60 minutes little is learned, as few sittings last that long.

### `readingprofile_sessionend.lua`

The chance that the sitting ends before a stretch of time is over, from the lengths of the last 60 sittings. `NAME` = `sessionend`, `VERSION` = `sessionend-1`.

- `update({ elapsed_s })`: a sitting is over. On the wall, from the start of its first page to the last sign of life on its last one.
- `predict({ elapsed_s, left_s })` → 0.01 to 0.99, or nil. The recorder asks with the time from the start of the sitting to the start of the open page, and what the chapter takes from there.
- Written to `prediction.p_stop`, and shown nowhere.

### `readingprofile_models.lua`, `readingprofile_trial.lua`, `readingprofile_nn.lua`

See "Model files" above, and their headers. `models` never raises for what is in a file, and only `slice()` reads one. `nn` runs small nets from the tensors of a file; nothing uses it.

### `readingprofile_goal.lua`, `readingprofile_card.lua`

`card` is what a tap and a long press on the line open; `goal` is the place chosen there. Their calls stand at the top of the files. Settings: `touch` (false: the line can’t be touched) and `goal` (`kind`, `xp` of what comes right behind it, `is_start`, `book`, `day`). While the line counts down to a place, the chapter’s time is still worked out and logged, with `visible` = 0: nobody saw it. The countdown itself isn’t logged.

### `readingprofile_fit.lua`, `readingprofile_sampler.lua`, `readingprofile_tonight.lua`

`fit` and `tonight` are pure and work on the snapshot of the tally; `sampler` counts a few pages of a new book for `fit`. The rules: `docs/contracts-profile.md`. `opening` owns the sampler of the open book (`waiting.sampler`), and `profile.read` puts what `fit` makes of it into `parts.fit`.

### `readingprofile_stops.lua`, `readingprofile_ahead.lua`

`stops` is pure: paragraphs in, a score for each gap out. `NAME` = `stops`, `VERSION` = `stops-1`. Its facts are part of what the net was trained with; `tests/logic/stops.lua` holds scores from the training code. The list of words is a tensor of bytes, one word a line, a dash as byte 1. `ahead` reads the chapter's text from KOReader, a slice at a time, and gives the next place with its page. An error in it switches it off for the book and is no error of the line. While KOReader lays a book out in parts after a change of its look, `ahead` waits.

A `stop` row has `model_version`, `weights_version` (NULL for a printed break), `words_left` and `pages_left` to the place, `mid_s`, and what was shown. Older versions of the plugin pass over it.

### `readingprofile_eta.lua`

```lua
eta.chapter_line(a, C) -> { key, minutes|nil, about|nil }
-- a = { mid_s|nil, low_s|nil, high_s|nil, learning, is_last_page }
```

`mid_s` is nil if there is no estimate, and always when what is left to the target is unknown or nothing. Without a next chapter the caller passes the estimate to the end of the book.

1. `learning` true: key `learning`.
2. `mid_s` missing, zero, negative or above 24 hours: key `none`.
3. `is_last_page` true: key `last_page`, else `left`. Both have `minutes`: `mid_s` rounded to 1 minute up to an hour, to 5 up to three hours, to 30 above; at least 1. Halves round up.
4. With `low_s` and `high_s`, and not on the last page: if they are further apart than both `ROUGH_RATIO` and `ROUGH_S`, `left` has `about = true` and rounder minutes: steps of 5 up to an hour, 15 up to two, 30 above. Beyond `UNKNOWN_RATIO` as well, the key is `learning`.

A rough time is logged like any `left`: its minutes in `shown_value`, its words in `shown_text`. So it is a promise too.

`is_last_page` means: a next chapter exists, this one ends within the pages in view, and nothing of it spills onto the next page. Never at the end of the book, where end notes may follow, nor where the chapter also begins. Two pages side by side: not if the next chapter begins on the right-hand page.

### `readingprofile_jsonl.lua`

```lua
jsonl.encode(tbl) -> string | nil, err
jsonl.decode(line) -> tbl | nil, err
jsonl.null                                -- stands for null inside arrays
```

- **Order:** `type` first, other keys sorted by byte, so the same table always gives the same line.
- **Arrays:** a table with keys 1..n only. An empty table is `[]`. Mixed keys, or number keys that aren't 1..n: `nil, err`.
- **Numbers:** whole numbers below 2^53 without a point; others as `%.14g`, or `%.17g` where that doesn't read back exactly. NaN and infinity become `null`. An int64 from SQLite is accepted and written as a whole number.
- **null:** in an object, a decoded `null` is an absent key. In an array it is `jsonl.null`, which encodes back to `null`.
- **Strings:** `"`, `\` and control characters are escaped, other UTF-8 is written as it is, broken UTF-8 bytes become U+FFFD. `\u` escapes and surrogate pairs are decoded. A line break never appears inside a line.
- `decode` accepts spaces around the value and refuses anything after it. The value is an object or an array; anything else gives `nil, err`. It never runs the text as code. Nesting deeper than 32 levels is refused, by `encode` too, and so are numbers too large for a double. Broken UTF-8 is repaired here as well.
- An empty table can't say whether it was a list or an object. That only matters for the empty `params` of a model file: the loader accepts `[]` there.

### `readingprofile_store.lua`

```lua
store.open(path, sqlite_module, opts) -> s | nil, err
s:book(md5, props) -> book_id
s:layout(props) -> layout_id
s:toc(book_id, props) -> toc_id              -- props = { ts, utc_offset_min, toc_hash, ignored_levels, items_json }
s:new_id(table_name) -> id
s:add(table_name, row) -> row_id | nil, err
s:update(table_name, id, fields) -> ok, err
s:toc_hash(book_id) -> toc_hash | nil           -- of its latest list
s:last_book_event(book_id, kind) -> value | nil
s:find_book(checksum) -> book_id | nil     only looks
s:rows(table_name, after_id, limit) -> list | nil, err
s:flush(durable) -> ok, err                  -- durable: wait until it is safe on the disk
s:set_state(key, tbl) / s:get_state(key) -> tbl | nil
s:export_jsonl(path, opts) -> ok, err, rows
s:close()
```

`opts` of `open` = `{ C, plugin_version, feature_version, now, wal }`; `now() -> ts, utc_offset_min` defaults to the system clock. **No call raises.** Failures come back as `nil` or `false` with a text.

- **Ids are given at once,** in memory, also while the database is locked. `new_id` reserves one for a row that is added later with that `id`. On open, counting continues above the highest id ever used: from `sqlite_sequence`, and for `page_view` also from the `page_view_id` columns of `reader_event` and `prediction`, so an id reserved before a crash is never given to another row.
- `add` checks columns against `schema.tables`: an unknown table or column gives `nil, err`, and nothing is stored. It makes `true` and `false` into 1 and 0, NaN and infinity into NULL, and encodes JSON columns.
- `update` changes a row that is buffered or already written, in order with the other writes.
- **`book`:** a known `md5` is updated. Absent fields stay as they are, `false` clears a field to NULL, and `first_seen_*` count only when the book is new.
- **`layout`** returns the existing id for the same hash. **`toc`** returns the book's latest id if the hash is the same.
- **`rows`** flushes what is buffered if it can, then gives at most `limit` rows with an `id` above `after_id`, by `id`, decoded as they were added.
- **Failing writes:** the batch stays buffered. Above `BUFFER_MAX_ROWS` the oldest rows go first, but never `book`, `layout` or model state. If the database works and one row alone is refused, that row is dropped, so it can't block the rest. Both leave a `recorder_error`. A `book` or `layout` row is never dropped alone, or its pages would go to another book: see `out_of_step`.
- **`flush` and `close` can also give `other_file`** (another file is in its place; a removed one is simply made again) **or `out_of_step`** (another program used the same ids). The store can't go on then: close every handle, open again and add book and layout anew. The rows still waiting are given up, noted as `rows_dropped`. `false, "closed"` from `close` means the rows were not written.
- **Journal:** with `wal` true (the recorder passes `Device:canUseWAL()`), WAL with `synchronous = NORMAL`: a plain flush doesn't wait for the disk. A crash of KOReader loses nothing that was flushed; a power cut can lose the rows since the last durable flush, but can't damage the file. `flush(true)` and `close` write everything into the main file and wait for it. Without `wal`, or if the file system refuses it, TRUNCATE with `synchronous = FULL`. `readonly` is a refusal too if the folder can be written. `meta` holds `wal_failed` after one refused open, empty once it works again, and `no_wal` after two in a row, each with the plugin version that tried; the next version tries again. The file and its `-wal`, `-shm` and `-journal` belong together: whatever is moved or checked, all of them are.
- **Reading back:** the wrapper returns integers as int64; the store turns every number into a Lua number before anyone sees it.
- **A corrupt file** is moved aside and a new one started, with a new `install_id`. If it was in use, ids go on instead of starting over, because the recorder still holds old ones. Error texts of `open`: `busy` (try again later), `readonly` (the folder can't be written; try again later), `newer_version`, `not_a_history`, `log_unusable` (rows sit in a `-wal` that can't be read; also from `flush`; try again later); in all five the file is left untouched.
- `set_state` is written with the next flush. It copies `model_version` and `weights_version` from the table into their columns if they are there. `get_state` returns the table as it was given and judges nothing: throwing away a state that no longer fits is `model.new`'s job.
- `export_jsonl` flushes first.

### Recorder notes

For `readingprofile_recorder.lua`, from KOReader's source:

- **Input** is a touch, a key or a page-turn button: `Gesture`, `KeyPress`, `KeyRepeat` and `KeyRelease` as they pass `UIManager.event_handlers.__default__`. KOReader's `InputEvent` hook also fires for power, cover and charger events and some devices send those every minute, so it isn't used. Turns made by the auto-turn plugin are no input.
- **When nothing can be saved,** two failures in a row, the menu says so and its tick is off, until a save works. Recording can be switched off all the same.
- On a device without a boot clock KOReader falls back to the wall clock; a jump then costs one interval.
- For each input: `pv:input(t, covered)` in the hook, then `pv:cover(t, covered)` in the next UI tick.
- **Time in the sitting:** read `e = pv:elapsed(t)` right **before** `pv:turn` or `pv:close`. If `e.since_wake`, the count becomes `e.awake_s`, because everything earlier belongs to the old sitting; otherwise add `e.awake_s`. Set it to 0 when the time away between two views is above `SITTING_GAP_S`.
- **Always open the history through one constant path, and hold exactly one handle.** `get_state` giving `nil, err` isn't "no state yet": never overwrite the state after it.
- **Language:** the first counted page gives a first answer, `language.of(stated, text)`, or the one saved before. Unless both agree, three pages at 30, 50 and 70 % of the book are looked at in the next moments of rest, one at a time, and `language.settled(saved, stated, their text)` decides once for this opening: the front pages of a book are often in another language. `book.text_language` is set with `update` when it is decided, and the page on screen is counted again if the answer changed. A saved language stays while a third of the letters fit it, so a book in two languages doesn't change with every opening. Then load `data/common_words_<lang>.txt`, once, if there is one (`no` and `nn` use `nb`), and pass the language to `textstats.count`. The first page is counted again if the list came after it.
- **The recorder feeds the model from the start:** it owns `speedmodel` with its state (`set_state`), so that T8 only has to show something. Without a working model it records all the same.
- **Scroll mode** (`readingprofile_scroll.lua`): the text counts of a view and its `page_share` cover only what wasn't on screen before. After a jump, a new layout or the opening of the book that is the whole screen. `start_xp`, `end_xp` and `progress` describe the whole screen as always. So every piece of text is counted once while someone scrolls through it, and speeds come out as in page mode.
  - A view begins when a third of the screen has changed since the last one began. Smaller steps add up. Half screens always are views, though KOReader cuts them short where a page ends.
  - It is looked at when the page rests: not while a finger moves it or it glides on (`UIManager.currently_scrolling`).
  - More than a screen in one go is a `jump`. Back, and on again to where one had been: `page_share` 0 and `counted` 0. So nothing is learned twice. What was on screen for less than 2 seconds before somebody went back is new again.
  - In a PDF a part of a page has that part of its words, in their order. A view with a page of text and one without, each more than a tenth of it, isn't counted: nobody knows which of them took the time.
- **A lock screen by another plugin,** such as a clock, may take the button without a `Suspend`. If the device's `intoScreenSaver` returns without one and a new window covers the screen, that counts as suspend; when the window is gone, as resume.
- **A window that covers the page for longer than `SITTING_GAP_S` without any input,** such as a clock that opened by itself, ends the sitting like a long sleep does: the time in the sitting starts again when the page is back. The row stays as it is, with the time in `covered_s`.
- **Errors switch off as little as possible:** the part for this document (counting, contents, light and so on), then recording until the next book is opened, never longer. The menu shows whether recording really runs.
- **Switched off or deleted in KOReader's Plugin management:** KOReader calls `stopPlugin()`, and goes on making the plugin for every view until it is restarted. What was measured is saved as at the end of KOReader, with an `app_stop`; after that nothing is written or shown. The switch for recording keeps its value. No `plugin_off`: nobody would write the `plugin_on` after it.
- `expected_s = nil` means "no estimate". Never pass 0 for that.
- An update for the same page and layout is not a turn.
- Suspend: `pv:suspend`, add the `sleep` row, then a durable flush **after the next paint**, because on some devices the sleep picture isn't on screen yet; on Resume if it didn't come to that. Resume: `pv:resume`, add the `wake` row.
- On leaving a page: add the returned row, then `classify.observation` with `expected_page_s` and `learning()` from before, then `m:update`.

### Made-up people

`tools/people.lua` holds 100 made-up readers, described in [people.md](people.md). `tools/peoplesim.lua` turns them into export files, `<id>.jsonl`; two people who share a device get one file. What really happened goes into a second file, `truth/<id>.truth.jsonl`, one line per page view: `{ id, person, expected_s, read_s, other_s, what }` with the noise-free time this person needs for the page, the time really spent reading it, everything else, and a list of what happened. Models never see it. At each chapter start reached by a forward turn, the history holds a `prediction` row with the estimate KOReader's statistics plugin would give (`tools/koreader_statistics.lua`, tested beside the real plugin). Models are judged on time on the wall, as in the replay.

People marked `test` are only for judging finished models: no setting, constant or idea may be chosen by looking at their results.

### Replay notes

- Rows go in order of `start_ts`, then `id` (on the device, relearning goes by `id` alone). `observation`, `expected_page_s` and `learning()` are used exactly as on the device.
- An estimate to a chapter end is scored against wall-clock time until the page after that end appears, and only if it was reached in the same sitting.
- A chapter end counts as reached only if the text before it was read, not flipped past or jumped over. Predictions made on a flipped page aren't scored. `--set` changes the models, never the questions, the scoring or the baseline.
- Plain LuaJIT has no SQLite. Reading a `.sqlite3` file needs KOReader's LuaJIT, started in its folder; JSON Lines files need nothing.

## Tests

```sh
luajit tests/test_logic.lua [spec ...]
cd "$KOREADER_DIR" && KO_HOME=$(mktemp -d) ./luajit /full/path/tests/test_plugin.lua [spec ...]
KOREADER_DIR=/path/to/koreader sh tests/check_all.sh
```

- A spec file returns `{ ["what it proves"] = function() ... end }`. `assert_eq(got, want, msg)` compares tables by content; also `assert_near(got, want, tolerance, msg)` and `assert_error(fn, pattern, msg)`. `TEST_ROOT` is the repository folder.
- A spec is a file name without `.lua`, or a path. Plugin modules are loaded fresh for each spec file.
- Plugin specs run without the user interface. They get `G_defaults`, `G_reader_settings` and an empty data folder.
- `check_all.sh` also refuses stray globals, a missing SPDX line, and a pure module that loads anything but other pure modules, `bit` and `ffi`. `os`, `io` and `print` are not available to pure modules. A new pure module is added to the list in that script.
